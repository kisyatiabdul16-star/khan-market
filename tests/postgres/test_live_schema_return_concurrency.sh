#!/usr/bin/env bash
set -euo pipefail
export PGPASSWORD="${PGPASSWORD:-postgres}"
DB_ARGS=(-h localhost -U postgres -d khan_live_schema_contract -X -v ON_ERROR_STOP=1)

psql "${DB_ARGS[@]}" <<'SQL'
INSERT INTO private.order_deliveries(id,order_id,store_id,status) VALUES
('81000000-0000-0000-0000-000000000081',101,'10000000-0000-0000-0000-000000000001','returned');
INSERT INTO private.order_delivery_items(id,delivery_id,order_id,store_id,allocation_id,quantity) VALUES
('82000000-0000-0000-0000-000000000082',
 '81000000-0000-0000-0000-000000000081',101,
 '10000000-0000-0000-0000-000000000001',
 '40000000-0000-0000-0000-000000000004',5);
SQL

call_a="SET ROLE authenticated; SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false); SELECT public.seller_inspect_order_delivery_return('81000000-0000-0000-0000-000000000081','82000000-0000-0000-0000-000000000082','83000000-0000-0000-0000-000000000083',3,0,0);"
call_b="SET ROLE authenticated; SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false); SELECT public.seller_inspect_order_delivery_return('81000000-0000-0000-0000-000000000081','82000000-0000-0000-0000-000000000082','84000000-0000-0000-0000-000000000084',3,0,0);"

set +e
psql "${DB_ARGS[@]}" -c "$call_a" >/tmp/live-return-race-a.log 2>&1 &
pid_a=$!
psql "${DB_ARGS[@]}" -c "$call_b" >/tmp/live-return-race-b.log 2>&1 &
pid_b=$!
wait "$pid_a"; status_a=$?
wait "$pid_b"; status_b=$?
set -e

if [[ "$status_a" -eq 0 && "$status_b" -eq 0 ]] || [[ "$status_a" -ne 0 && "$status_b" -ne 0 ]]; then
 cat /tmp/live-return-race-a.log /tmp/live-return-race-b.log
 echo "Expected exactly one concurrent live-schema-compatible inspection to succeed."
 exit 1
fi

psql "${DB_ARGS[@]}" <<'SQL'
DO $$
DECLARE v_events integer; v_units bigint; v_on_hand bigint;
BEGIN
 SELECT count(*),coalesce(sum(good_quantity+damaged_quantity+lost_quantity),0)
 INTO v_events,v_units FROM private.order_delivery_return_inspections
 WHERE delivery_item_id='82000000-0000-0000-0000-000000000082';
 SELECT on_hand_units INTO v_on_hand FROM public.inventory_balances
 WHERE id='60000000-0000-0000-0000-000000000006';
 IF v_events<>1 OR v_units<>3 OR v_on_hand<>16 THEN
  RAISE EXCEPTION 'live-schema concurrency cap failed: events %, inspected %, on_hand %',
   v_events,v_units,v_on_hand;
 END IF;
END $$;
SQL
echo "PASS: live-schema-compatible concurrent return inspections serialize at the delivery item cap."
