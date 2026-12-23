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
DECLARE v_id uuid; v_again uuid;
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
      '70000000-0000-0000-0000-000000000007',2,0,0);
    RAISE EXCEPTION 'over-inspection unexpectedly accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%inspection exceeds delivered quantity%' THEN RAISE; END IF;
  END;
END $$;
RESET ROLE;

DO $$
DECLARE v_count integer; v_available bigint; v_blocked bigint;
BEGIN
  SELECT count(*) INTO v_count FROM private.return_events;
  IF v_count <> 1 THEN RAISE EXCEPTION 'duplicate event on replay'; END IF;
  SELECT available_units,blocked_units INTO v_available,v_blocked
  FROM private.inventory_balances
  WHERE store_id='10000000-0000-0000-0000-000000000001'
    AND allocation_id='40000000-0000-0000-0000-000000000004';
  IF v_available <> 9 OR v_blocked <> 2 THEN
    RAISE EXCEPTION 'stock disposition incorrect: available %, blocked %',v_available,v_blocked;
  END IF;
  IF has_table_privilege('authenticated','private.return_events','SELECT') THEN
    RAISE EXCEPTION 'authenticated role can read private return events directly';
  END IF;
  IF NOT has_function_privilege('authenticated',
    'private.inspect_delivery_return(uuid,uuid,uuid,uuid,uuid,bigint,bigint,bigint)','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated role cannot execute inspection RPC';
  END IF;
END $$;

-- Permission denial and transactional rollback checks.
CREATE FUNCTION private.fail_return_movement_insert() RETURNS trigger
LANGUAGE plpgsql SET search_path = ''
AS $$ BEGIN RAISE EXCEPTION 'forced movement write failure'; END $$;
CREATE TRIGGER force_return_movement_failure
BEFORE INSERT ON private.inventory_movements
FOR EACH ROW EXECUTE FUNCTION private.fail_return_movement_insert();

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false);
DO $$
DECLARE v_count integer; v_on_hand bigint;
BEGIN
  BEGIN
    PERFORM private.inspect_delivery_return(
      '10000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000003',
      '50000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000004',
      '80000000-0000-0000-0000-000000000008',1,0,0);
    RAISE EXCEPTION 'forced movement failure unexpectedly succeeded';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%forced movement write failure%' THEN RAISE; END IF;
  END;
END $$;
RESET ROLE;
DROP TRIGGER force_return_movement_failure ON private.inventory_movements;
DROP FUNCTION private.fail_return_movement_insert();

DO $$
DECLARE v_count integer; v_on_hand bigint;
BEGIN
  SELECT count(*) INTO v_count FROM private.return_events
  WHERE request_id='80000000-0000-0000-0000-000000000008';
  IF v_count <> 0 THEN RAISE EXCEPTION 'return event survived failed movement transaction'; END IF;
  SELECT on_hand_units INTO v_on_hand FROM private.inventory_balances
  WHERE store_id='10000000-0000-0000-0000-000000000001'
    AND allocation_id='40000000-0000-0000-0000-000000000004';
  IF v_on_hand <> 13 THEN RAISE EXCEPTION 'stock changed despite failed movement: %',v_on_hand; END IF;
END $$;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','90000000-0000-0000-0000-000000000009',false);
DO $$
BEGIN
  BEGIN
    PERFORM private.inspect_delivery_return(
      '10000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000003',
      '50000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000004',
      '90000000-0000-0000-0000-000000000010',1,0,0);
    RAISE EXCEPTION 'unauthorized actor unexpectedly inspected return';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%return permission denied%' THEN RAISE; END IF;
  END;
END $$;
RESET ROLE;

DO $$
BEGIN
  BEGIN
    UPDATE private.inventory_movements SET on_hand_delta=999
    WHERE request_id='60000000-0000-0000-0000-000000000006';
    RAISE EXCEPTION 'append-only movement unexpectedly updated';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%inventory movements are append-only%' THEN RAISE; END IF;
  END;
  BEGIN
    UPDATE private.inventory_balances SET available_units=999
    WHERE store_id='10000000-0000-0000-0000-000000000001'
      AND allocation_id='40000000-0000-0000-0000-000000000004';
    RAISE EXCEPTION 'generated available_units unexpectedly writable';
  EXCEPTION WHEN generated_always THEN
    NULL;
  END;
END $$;
