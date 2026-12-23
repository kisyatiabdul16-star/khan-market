#!/usr/bin/env bash
set -euo pipefail
export PGPASSWORD="${PGPASSWORD:-postgres}"
DB_ARGS=(-h localhost -U postgres -d khan_contract_test -X -v ON_ERROR_STOP=1)

psql "${DB_ARGS[@]}" <<'SQL'
INSERT INTO private.deliveries VALUES
('31000000-0000-0000-0000-000000000031','10000000-0000-0000-0000-000000000001',202,'returned');
INSERT INTO private.allocations VALUES
('41000000-0000-0000-0000-000000000041','10000000-0000-0000-0000-000000000001',202,5);
INSERT INTO private.delivery_items VALUES
('51000000-0000-0000-0000-000000000051','31000000-0000-0000-0000-000000000031','10000000-0000-0000-0000-000000000001',202,'41000000-0000-0000-0000-000000000041',5);
INSERT INTO private.inventory_balances(store_id,allocation_id,on_hand_units,reserved_units,blocked_units)
VALUES ('10000000-0000-0000-0000-000000000001','41000000-0000-0000-0000-000000000041',0,0,0);
SQL

call_a="SET ROLE authenticated; SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false); SELECT private.inspect_delivery_return('10000000-0000-0000-0000-000000000001','31000000-0000-0000-0000-000000000031','51000000-0000-0000-0000-000000000051','41000000-0000-0000-0000-000000000041','61000000-0000-0000-0000-000000000061',3,0,0);"
call_b="SET ROLE authenticated; SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false); SELECT private.inspect_delivery_return('10000000-0000-0000-0000-000000000001','31000000-0000-0000-0000-000000000031','51000000-0000-0000-0000-000000000051','41000000-0000-0000-0000-000000000041','62000000-0000-0000-0000-000000000062',3,0,0);"

set +e
psql "${DB_ARGS[@]}" -c "$call_a" >/tmp/return-race-a.log 2>&1 &
pid_a=$!
psql "${DB_ARGS[@]}" -c "$call_b" >/tmp/return-race-b.log 2>&1 &
pid_b=$!
wait "$pid_a"; status_a=$?
wait "$pid_b"; status_b=$?
set -e

if [[ "$status_a" -eq 0 && "$status_b" -eq 0 ]] || [[ "$status_a" -ne 0 && "$status_b" -ne 0 ]]; then
  cat /tmp/return-race-a.log /tmp/return-race-b.log
  echo "Expected exactly one concurrent inspection to succeed."
  exit 1
fi

psql "${DB_ARGS[@]}" <<'SQL'
DO $$
DECLARE v_events integer; v_units bigint; v_on_hand bigint;
BEGIN
  SELECT count(*), coalesce(sum(good_quantity+damaged_quantity+lost_quantity),0)
  INTO v_events,v_units
  FROM private.return_events
  WHERE delivery_item_id='51000000-0000-0000-0000-000000000051';
  SELECT on_hand_units INTO v_on_hand FROM private.inventory_balances
  WHERE store_id='10000000-0000-0000-0000-000000000001'
    AND allocation_id='41000000-0000-0000-0000-000000000041';
  IF v_events <> 1 OR v_units <> 3 OR v_on_hand <> 3 THEN
    RAISE EXCEPTION 'concurrency cap failed: events %, inspected %, stock %',v_events,v_units,v_on_hand;
  END IF;
END $$;
SQL
echo "PASS: concurrent return inspections serialize; only one request within item cap commits."
