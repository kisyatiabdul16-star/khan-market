#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=khan_return_inspection}"

run_inspection() {
  local request_id="$1"
  psql -v ON_ERROR_STOP=1 <<SQL
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
SELECT public.seller_inspect_order_delivery_return(
  '60000000-0000-0000-0000-000000000002',
  '$request_id',2,0,0,'Concurrent inspection race'
);
SQL
}

set +e
run_inspection "70000000-0000-0000-0000-000000000008" >/tmp/return-inspection-race-a.log 2>&1 &
pid_a=$!
run_inspection "70000000-0000-0000-0000-000000000009" >/tmp/return-inspection-race-b.log 2>&1 &
pid_b=$!
wait "$pid_a"
status_a=$?
wait "$pid_b"
status_b=$?
set -e

if [[ "$status_a" -eq 0 && "$status_b" -ne 0 ]]; then
  :
elif [[ "$status_b" -eq 0 && "$status_a" -ne 0 ]]; then
  :
else
  echo "Expected exactly one concurrent inspection to succeed; got statuses $status_a and $status_b"
  cat /tmp/return-inspection-race-a.log
  cat /tmp/return-inspection-race-b.log
  exit 1
fi

event_count=$(psql -v ON_ERROR_STOP=1 -Atc "SELECT count(*) FROM private.order_delivery_return_inspections WHERE delivery_item_id='60000000-0000-0000-0000-000000000002'")
good_total=$(psql -v ON_ERROR_STOP=1 -Atc "SELECT coalesce(sum(good_quantity),0) FROM private.order_delivery_return_inspections WHERE delivery_item_id='60000000-0000-0000-0000-000000000002'")
on_hand=$(psql -v ON_ERROR_STOP=1 -Atc "SELECT on_hand_units FROM public.inventory_balances WHERE product_id=5001")

if [[ "$event_count" != "1" || "$good_total" != "2" || "$on_hand" != "15" ]]; then
  echo "Race reconciliation failed: events=$event_count good=$good_total on_hand=$on_hand"
  cat /tmp/return-inspection-race-a.log
  cat /tmp/return-inspection-race-b.log
  exit 1
fi

echo "PASS: exactly one inspection posted; inspected good=2; on_hand=15."
