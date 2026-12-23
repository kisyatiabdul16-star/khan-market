#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=khan_seller_fifo}"

run_issue() {
  local order_id="$1"
  local request_id="$2"
  psql -v ON_ERROR_STOP=1 <<SQL
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
SELECT public.seller_complete_order_with_inventory_fulfillment('$order_id','$request_id');
SQL
}

set +e
run_issue "103" "70000000-0000-0000-0000-000000000003" >/tmp/seller-fifo-race-a.log 2>&1 &
pid_a=$!
run_issue "104" "70000000-0000-0000-0000-000000000004" >/tmp/seller-fifo-race-b.log 2>&1 &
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
  echo "Expected one FIFO dispatch issue to win the final-layer race; statuses $status_a / $status_b"
  cat /tmp/seller-fifo-race-a.log
  cat /tmp/seller-fifo-race-b.log
  exit 1
fi

journal_count=$(psql -v ON_ERROR_STOP=1 -Atc "SELECT count(*) FROM private.seller_journal_entries WHERE source_type='dispatch_issue' AND source_id IN ('60000000-0000-0000-0000-000000000003','60000000-0000-0000-0000-000000000004')")
allocation_count=$(psql -v ON_ERROR_STOP=1 -Atc "SELECT count(*) FROM private.inventory_cost_allocations WHERE dispatch_operation_id IN ('60000000-0000-0000-0000-000000000003','60000000-0000-0000-0000-000000000004')")
fulfillment_calls=$(psql -v ON_ERROR_STOP=1 -Atc "SELECT count(*) FROM public.fulfillment_stub_calls WHERE request_id IN ('70000000-0000-0000-0000-000000000003','70000000-0000-0000-0000-000000000004')")
remaining_qty=$(psql -v ON_ERROR_STOP=1 -Atc "SELECT remaining_quantity FROM private.inventory_cost_layer_balances WHERE cost_layer_id='80000000-0000-0000-0000-000000000003'")
remaining_value=$(psql -v ON_ERROR_STOP=1 -Atc "SELECT remaining_value FROM private.inventory_cost_layer_balances WHERE cost_layer_id='80000000-0000-0000-0000-000000000003'")

if [[ "$journal_count" != "1" || "$allocation_count" != "1" || "$fulfillment_calls" != "1" || "$remaining_qty" != "1" || "$remaining_value" != "50.000000" ]]; then
  echo "FIFO race reconciliation failed: journals=$journal_count allocations=$allocation_count fulfillment_calls=$fulfillment_calls qty=$remaining_qty value=$remaining_value"
  cat /tmp/seller-fifo-race-a.log
  cat /tmp/seller-fifo-race-b.log
  exit 1
fi

echo "PASS: one dispatch consumed the final FIFO units; one failed atomically; remaining qty=1 value=50."
