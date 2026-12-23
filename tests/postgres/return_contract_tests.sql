-- SQL-level contract checks against the ephemeral fixture, never production.
INSERT INTO private.store_permissions VALUES
('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000002',true,true);
INSERT INTO private.deliveries VALUES
('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001',101,'returned');
INSERT INTO private.allocations VALUES
('40000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001',101,5);
INSERT INTO private.delivery_items VALUES
('50000000-0000-0000-0000-000000000005','30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001',101,'40000000-0000-0000-0000-000000000004',5);
INSERT INTO private.inventory_balances(store_id,allocation_id,on_hand_units,reserved_units,blocked_units)
VALUES ('10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000004',10,2,1);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false);

DO $$
DECLARE v_id uuid; v_again uuid; v_count integer; v_available bigint; v_blocked bigint;
BEGIN
  v_id := private.inspect_delivery_return(
    '10000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000003',
    '50000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000004',
    '60000000-0000-0000-0000-000000000006',2,1,1);
  v_again := private.inspect_delivery_return(
    '10000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000003',
    '50000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000004',
    '60000000-0000-0000-0000-000000000006',2,1,1);
  IF v_id <> v_again THEN RAISE EXCEPTION 'idempotent replay returned a different event'; END IF;
  BEGIN
    PERFORM private.inspect_delivery_return(
      '10000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000003',
      '50000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000004',
      '60000000-0000-0000-0000-000000000006',1,1,1);
    RAISE EXCEPTION 'changed payload unexpectedly accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%idempotency payload mismatch%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM private.inspect_delivery_return(
      '10000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000003',
      '50000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000004',
      '70000000-0000-0000-0000-000000000007',1,0,0);
    RAISE EXCEPTION 'over-inspection unexpectedly accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%inspection exceeds delivered quantity%' THEN RAISE; END IF;
  END;
END $$;

DO $$
BEGIN
  IF has_table_privilege('authenticated','private.return_events','SELECT') THEN
    RAISE EXCEPTION 'authenticated role can read private return events directly';
  END IF;
  IF NOT has_function_privilege('authenticated',
    'private.inspect_delivery_return(uuid,uuid,uuid,uuid,uuid,bigint,bigint,bigint)','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated role cannot execute inspection RPC';
  END IF;
END $;
RESET ROLE;

DO $
DECLARE v_count integer; v_available bigint; v_blocked bigint;
BEGIN
  SELECT count(*) INTO v_count FROM private.return_events;
  IF v_count <> 1 THEN RAISE EXCEPTION 'duplicate event on replay'; END IF;
  SELECT available_units,blocked_units INTO v_available,v_blocked
  FROM private.inventory_balances
  WHERE store_id='10000000-0000-0000-0000-000000000001'
    AND allocation_id='40000000-0000-0000-0000-000000000004';
  IF v_available <> 10 OR v_blocked <> 2 THEN
    RAISE EXCEPTION 'stock disposition incorrect: available %, blocked %',v_available,v_blocked;
  END IF;
END $;
