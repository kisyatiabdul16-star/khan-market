-- Integration tests for docs/accounting/drafts/return-inspection-restock-migration.sql.
-- Run only against the disposable return-inspection-restock database.
INSERT INTO auth.users(id) VALUES
 ('00000000-0000-0000-0000-000000000001'),
 ('00000000-0000-0000-0000-000000000002'),
 ('00000000-0000-0000-0000-000000000003'),
 ('00000000-0000-0000-0000-000000000004');

INSERT INTO public.stores(id,owner_id)
VALUES('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001');
INSERT INTO public.store_members(store_id,user_id,role,status) VALUES
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','inventory_manager','active'),
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000003','warehouse_staff','active');

INSERT INTO public.inventory_locations(id,store_id) VALUES
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001');
INSERT INTO public.products(id,store_id) VALUES
 (5001,'10000000-0000-0000-0000-000000000001'),
 (5002,'10000000-0000-0000-0000-000000000001');

INSERT INTO public.orders(id,store_id,status) VALUES
 (101,'10000000-0000-0000-0000-000000000001','completed'),
 (102,'10000000-0000-0000-0000-000000000001','completed'),
 (103,'10000000-0000-0000-0000-000000000001','completed');
INSERT INTO public.order_items(id,order_id,product_name_snapshot) VALUES
 ('30000000-0000-0000-0000-000000000001',101,'Return item A'),
 ('30000000-0000-0000-0000-000000000002',102,'Return item B'),
 ('30000000-0000-0000-0000-000000000003',103,'Return item C');

INSERT INTO public.order_item_inventory_allocations(
 id,order_item_id,order_id,store_id,location_id,product_id,allocated_quantity,released_quantity,fulfilled_quantity
) VALUES
 ('40000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',101,'10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5001,8,0,8),
 ('40000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000002',102,'10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5002,2,0,2),
 ('40000000-0000-0000-0000-000000000003','30000000-0000-0000-0000-000000000003',103,'10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5002,2,0,2);

INSERT INTO private.order_deliveries(id,order_id,store_id,status) VALUES
 ('50000000-0000-0000-0000-000000000001',101,'10000000-0000-0000-0000-000000000001','returned'),
 ('50000000-0000-0000-0000-000000000002',101,'10000000-0000-0000-0000-000000000001','returned'),
 ('50000000-0000-0000-0000-000000000003',102,'10000000-0000-0000-0000-000000000001','returned'),
 ('50000000-0000-0000-0000-000000000004',103,'10000000-0000-0000-0000-000000000001','delivered');

INSERT INTO private.order_delivery_items(id,delivery_id,order_id,store_id,allocation_id,quantity) VALUES
 ('60000000-0000-0000-0000-000000000001','50000000-0000-0000-0000-000000000001',101,'10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001',5),
 ('60000000-0000-0000-0000-000000000002','50000000-0000-0000-0000-000000000002',101,'10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001',3),
 ('60000000-0000-0000-0000-000000000003','50000000-0000-0000-0000-000000000003',102,'10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000002',2),
 ('60000000-0000-0000-0000-000000000004','50000000-0000-0000-0000-000000000004',103,'10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000003',2);

INSERT INTO public.inventory_balances(store_id,location_id,product_id,on_hand_units,reserved_units,blocked_units) VALUES
 ('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5001,10,2,1),
 ('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5002,4,0,0);

-- Inventory manager can atomically inspect a returned item and post the corresponding movement.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
DO $$
DECLARE v_result jsonb; v_assigned bigint; v_available bigint; v_count integer;
BEGIN
  v_result := public.seller_inspect_order_delivery_return(
    '60000000-0000-0000-0000-000000000001',
    '70000000-0000-0000-0000-000000000001',2,1,1,'Partial return: one damaged, one missing'
  );
  IF (v_result->>'replayed')::boolean IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'first return inspection unexpectedly replayed';
  END IF;

  -- Null item payload must fail closed instead of creating an empty delivery.
  BEGIN
    PERFORM public.seller_create_order_delivery(
      '10000000-0000-0000-0000-000000000001',101,NULL,
      '70000000-0000-0000-0000-000000000012'
    );
    RAISE EXCEPTION 'delivery create accepted a null item payload' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'DELIVERY_ITEMS_REQUIRED' THEN RAISE; END IF;
  END;

  -- Candidate calculation restores only the two verified-good units, not damaged/lost.
  SELECT assigned_quantity,available_quantity INTO v_assigned,v_available
  FROM public.seller_get_delivery_candidates('10000000-0000-0000-0000-000000000001')
  WHERE allocation_id='40000000-0000-0000-0000-000000000001';
  IF v_assigned<>8 OR v_available<>2 THEN
    RAISE EXCEPTION 'return-aware candidate capacity mismatch: assigned %, available %',v_assigned,v_available;
  END IF;

  -- The authoritative create RPC accepts exactly the two verified-good units.
  PERFORM public.seller_create_order_delivery(
    '10000000-0000-0000-0000-000000000001',101,
    '[{"allocation_id":"40000000-0000-0000-0000-000000000001","quantity":2}]'::jsonb,
    '70000000-0000-0000-0000-000000000010'
  );
  SELECT count(*) INTO v_count
  FROM public.seller_get_delivery_candidates('10000000-0000-0000-0000-000000000001')
  WHERE allocation_id='40000000-0000-0000-0000-000000000001';
  IF v_count<>0 THEN RAISE EXCEPTION 'candidate still exposes capacity after exact redispatch'; END IF;

  BEGIN
    PERFORM public.seller_create_order_delivery(
      '10000000-0000-0000-0000-000000000001',101,
      '[{"allocation_id":"40000000-0000-0000-0000-000000000001","quantity":1}]'::jsonb,
      '70000000-0000-0000-0000-000000000011'
    );
    RAISE EXCEPTION 'delivery create accepted quantity above verified return capacity' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'DELIVERY_QUANTITY_EXCEEDS_ELIGIBLE_DISPATCH_QUANTITY' THEN RAISE; END IF;
  END;

  v_result := public.seller_inspect_order_delivery_return(
    '60000000-0000-0000-0000-000000000001',
    '70000000-0000-0000-0000-000000000001',2,1,1,'Partial return: one damaged, one missing'
  );
  IF (v_result->>'replayed')::boolean IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'exact replay did not return replayed=true';
  END IF;

  BEGIN
    PERFORM public.seller_inspect_order_delivery_return(
      '60000000-0000-0000-0000-000000000001',
      '70000000-0000-0000-0000-000000000001',1,1,0,'Changed payload'
    );
    RAISE EXCEPTION 'changed payload was accepted' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  BEGIN
    PERFORM public.seller_inspect_order_delivery_return(
      '60000000-0000-0000-0000-000000000001',
      '70000000-0000-0000-0000-000000000002',2,0,0,'Over inspection'
    );
    RAISE EXCEPTION 'over-inspection was accepted' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  -- Lost-only final unit is evidence only: no stock movement is created.
  v_result := public.seller_inspect_order_delivery_return(
    '60000000-0000-0000-0000-000000000001',
    '70000000-0000-0000-0000-000000000003',0,0,1,'Final unit reported lost'
  );
  IF v_result->>'inventory_movement_id' IS NOT NULL THEN
    RAISE EXCEPTION 'lost-only inspection must not create a stock movement';
  END IF;

  -- A delivery that is not in returned status cannot be inspected.
  BEGIN
    PERFORM public.seller_inspect_order_delivery_return(
      '60000000-0000-0000-0000-000000000004',
      '70000000-0000-0000-0000-000000000004',1,0,0,'Not actually returned'
    );
    RAISE EXCEPTION 'non-returned delivery was accepted' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
END $$;
RESET ROLE;

-- Warehouse staff are not granted either posting permission in the atomic V1 flow.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
DO $$
BEGIN
  BEGIN
    PERFORM public.seller_inspect_order_delivery_return(
      '60000000-0000-0000-0000-000000000001',
      '70000000-0000-0000-0000-000000000005',0,0,1,'Unauthorized warehouse user'
    );
    RAISE EXCEPTION 'warehouse_staff unexpectedly received atomic restock access' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;

  BEGIN
    EXECUTE 'SELECT count(*) FROM private.order_delivery_return_inspections';
    RAISE EXCEPTION 'authenticated role read private return table directly' USING ERRCODE='P0001';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    EXECUTE 'INSERT INTO private.order_delivery_return_inspections(store_id,order_id,delivery_id,delivery_item_id,allocation_id,request_id,payload_hash,performed_by) VALUES (''10000000-0000-0000-0000-000000000001'',101,''50000000-0000-0000-0000-000000000001'',''60000000-0000-0000-0000-000000000001'',''40000000-0000-0000-0000-000000000001'',''70000000-0000-0000-0000-000000000006'',''00000000000000000000000000000000'',''00000000-0000-0000-0000-000000000003'')';
    RAISE EXCEPTION 'authenticated role inserted private return event directly' USING ERRCODE='P0001';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

-- A failed movement insert must roll back both the balance change and inspection event.
CREATE FUNCTION public.fail_return_movement_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path=''
AS $$ BEGIN
  IF NEW.reference_type='delivery_return_inspection' THEN
    RAISE EXCEPTION 'FORCED_RETURN_MOVEMENT_FAILURE' USING ERRCODE='P0001';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER fail_return_movement_insert
BEFORE INSERT ON public.inventory_movements
FOR EACH ROW EXECUTE FUNCTION public.fail_return_movement_insert();

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
DO $$
BEGIN
  BEGIN
    PERFORM public.seller_inspect_order_delivery_return(
      '60000000-0000-0000-0000-000000000003',
      '70000000-0000-0000-0000-000000000007',1,0,0,'This movement must fail'
    );
    RAISE EXCEPTION 'forced movement failure did not abort inspection' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'FORCED_RETURN_MOVEMENT_FAILURE' THEN RAISE; END IF;
  END;
END $$;
RESET ROLE;
DROP TRIGGER fail_return_movement_insert ON public.inventory_movements;
DROP FUNCTION public.fail_return_movement_insert();

-- Append-only return evidence cannot be updated or deleted, even by the table owner.
DO $$
BEGIN
  BEGIN
    UPDATE private.order_delivery_return_inspections
    SET note='tampered'
    WHERE store_id='10000000-0000-0000-0000-000000000001'
      AND request_id='70000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'return event update was not blocked' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    DELETE FROM private.order_delivery_return_inspections
    WHERE store_id='10000000-0000-0000-0000-000000000001'
      AND request_id='70000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'return event delete was not blocked' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
END $$;

-- Exact expected balances and ledgers after successful return posting.
DO $$
DECLARE v_on_hand bigint; v_reserved bigint; v_blocked bigint; v_available bigint;
        v_movement_count bigint; v_event_count bigint; v_fulfilled bigint;
BEGIN
  SELECT on_hand_units,reserved_units,blocked_units,available_units
    INTO v_on_hand,v_reserved,v_blocked,v_available
  FROM public.inventory_balances WHERE product_id=5001;
  IF (v_on_hand,v_reserved,v_blocked,v_available) IS DISTINCT FROM (13::bigint,2::bigint,2::bigint,9::bigint) THEN
    RAISE EXCEPTION 'unexpected return stock balances: on_hand %, reserved %, blocked %, available %',
      v_on_hand,v_reserved,v_blocked,v_available;
  END IF;

  SELECT count(*) INTO v_movement_count FROM public.inventory_movements
  WHERE store_id='10000000-0000-0000-0000-000000000001'
    AND request_id='70000000-0000-0000-0000-000000000001';
  IF v_movement_count<>1 THEN RAISE EXCEPTION 'idempotent replay wrote % movements',v_movement_count; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.inventory_movements
    WHERE request_id='70000000-0000-0000-0000-000000000001'
      AND movement_type='return' AND on_hand_delta=3 AND reserved_delta=0 AND blocked_delta=1
      AND on_hand_before=10 AND on_hand_after=13
      AND reserved_before=2 AND reserved_after=2
      AND blocked_before=1 AND blocked_after=2
  ) THEN RAISE EXCEPTION 'return movement deltas do not reconcile'; END IF;

  SELECT count(*) INTO v_event_count FROM private.order_delivery_return_inspections
  WHERE store_id='10000000-0000-0000-0000-000000000001'
    AND delivery_item_id='60000000-0000-0000-0000-000000000001';
  IF v_event_count<>2 THEN RAISE EXCEPTION 'expected two immutable inspection events (stock + lost-only), got %',v_event_count; END IF;

  SELECT fulfilled_quantity INTO v_fulfilled FROM public.order_item_inventory_allocations
  WHERE id='40000000-0000-0000-0000-000000000001';
  IF v_fulfilled<>8 THEN RAISE EXCEPTION 'original fulfilled quantity was modified: %',v_fulfilled; END IF;

  IF EXISTS (
    SELECT 1 FROM private.order_delivery_return_inspections
    WHERE delivery_item_id='60000000-0000-0000-0000-000000000003'
  ) THEN RAISE EXCEPTION 'failed movement left a return inspection event behind'; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.inventory_balances
    WHERE product_id=5002 AND on_hand_units=4 AND blocked_units=0 AND available_units=4
  ) THEN RAISE EXCEPTION 'failed movement did not roll back stock balance'; END IF;
END $$;
