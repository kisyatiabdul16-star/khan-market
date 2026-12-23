-- Integration checks against the live-schema-compatible fixture; never production.
INSERT INTO auth.users(id) VALUES
('20000000-0000-0000-0000-000000000002'),
('90000000-0000-0000-0000-000000000009');
INSERT INTO public.stores(id,owner_id) VALUES
('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000002');
INSERT INTO public.orders(id,store_id,status) VALUES
(101,'10000000-0000-0000-0000-000000000001','completed');
INSERT INTO public.inventory_locations(id,store_id) VALUES
('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001');
INSERT INTO public.products(id,store_id,product_name) VALUES
(1001,'10000000-0000-0000-0000-000000000001','Test item');
INSERT INTO public.order_item_inventory_allocations(
 id,order_id,store_id,location_id,product_id,allocated_quantity,released_quantity,fulfilled_quantity)
VALUES('40000000-0000-0000-0000-000000000004',101,
 '10000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000003',1001,5,0,5);
INSERT INTO private.order_deliveries(id,order_id,store_id,status) VALUES
('50000000-0000-0000-0000-000000000005',101,'10000000-0000-0000-0000-000000000001','returned');
INSERT INTO private.order_delivery_items(id,delivery_id,order_id,store_id,allocation_id,quantity) VALUES
('51000000-0000-0000-0000-000000000051',
 '50000000-0000-0000-0000-000000000005',101,
 '10000000-0000-0000-0000-000000000001',
 '40000000-0000-0000-0000-000000000004',5);
INSERT INTO public.inventory_balances(id,store_id,location_id,product_id,on_hand_units,reserved_units,blocked_units)
VALUES('60000000-0000-0000-0000-000000000006',
 '10000000-0000-0000-0000-000000000001',
 '30000000-0000-0000-0000-000000000003',1001,10,2,1);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false);
DO $$
DECLARE v_first jsonb; v_replay jsonb;
BEGIN
 v_first:=public.seller_inspect_order_delivery_return(
  '50000000-0000-0000-0000-000000000005',
  '51000000-0000-0000-0000-000000000051',
  '70000000-0000-0000-0000-000000000007',2,1,1);
 v_replay:=public.seller_inspect_order_delivery_return(
  '50000000-0000-0000-0000-000000000005',
  '51000000-0000-0000-0000-000000000051',
  '70000000-0000-0000-0000-000000000007',2,1,1);
 IF (v_first->>'inspection_id') IS DISTINCT FROM (v_replay->>'inspection_id')
   OR (v_replay->>'replayed')::boolean IS DISTINCT FROM true THEN
  RAISE EXCEPTION 'idempotent replay mismatch';
 END IF;
 BEGIN
  PERFORM public.seller_inspect_order_delivery_return(
   '50000000-0000-0000-0000-000000000005',
   '51000000-0000-0000-0000-000000000051',
   '70000000-0000-0000-0000-000000000007',1,1,1);
  RAISE EXCEPTION 'changed payload unexpectedly accepted';
 EXCEPTION WHEN SQLSTATE '22023' THEN
  IF SQLERRM NOT LIKE '%RETURN_REQUEST_ID_PAYLOAD_MISMATCH%' THEN RAISE; END IF;
 END;
 BEGIN
  PERFORM public.seller_inspect_order_delivery_return(
   '50000000-0000-0000-0000-000000000005',
   '51000000-0000-0000-0000-000000000051',
   '71000000-0000-0000-0000-000000000007',2,0,0);
  RAISE EXCEPTION 'over-inspection unexpectedly accepted';
 EXCEPTION WHEN SQLSTATE '22023' THEN
  IF SQLERRM NOT LIKE '%RETURN_INSPECTION_EXCEEDS_DELIVERY_QUANTITY%' THEN RAISE; END IF;
 END;
END $$;
RESET ROLE;

DO $$
DECLARE v_count integer; v_on bigint; v_blocked bigint; v_available bigint;
DECLARE v_movement public.inventory_movements%ROWTYPE;
BEGIN
 SELECT count(*) INTO v_count FROM private.order_delivery_return_inspections;
 IF v_count<>1 THEN RAISE EXCEPTION 'expected one return inspection event, got %',v_count; END IF;
 SELECT on_hand_units,blocked_units,available_units INTO v_on,v_blocked,v_available
 FROM public.inventory_balances WHERE id='60000000-0000-0000-0000-000000000006';
 IF v_on<>13 OR v_blocked<>2 OR v_available<>9 THEN
  RAISE EXCEPTION 'stock disposition wrong: on_hand %, blocked %, available %',v_on,v_blocked,v_available;
 END IF;
 SELECT * INTO v_movement FROM public.inventory_movements
 WHERE request_id='70000000-0000-0000-0000-000000000007';
 IF NOT FOUND OR v_movement.movement_type<>'return' OR v_movement.on_hand_delta<>3
  OR v_movement.blocked_delta<>1 OR v_movement.reserved_delta<>0 THEN
  RAISE EXCEPTION 'return movement ledger does not reconcile';
 END IF;
 IF has_table_privilege('authenticated','private.order_delivery_return_inspections','SELECT')
  OR has_table_privilege('authenticated','public.inventory_movements','SELECT') THEN
  RAISE EXCEPTION 'authenticated role has direct access to protected return/ledger tables';
 END IF;
END $$;

CREATE FUNCTION private.fail_return_movement_insert() RETURNS trigger
LANGUAGE plpgsql SET search_path=''
AS $$ BEGIN RAISE EXCEPTION 'forced movement write failure'; END $$;
CREATE TRIGGER force_return_movement_failure BEFORE INSERT ON public.inventory_movements
FOR EACH ROW EXECUTE FUNCTION private.fail_return_movement_insert();
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false);
DO $$
BEGIN
 BEGIN
  PERFORM public.seller_inspect_order_delivery_return(
   '50000000-0000-0000-0000-000000000005',
   '51000000-0000-0000-0000-000000000051',
   '72000000-0000-0000-0000-000000000007',1,0,0);
  RAISE EXCEPTION 'forced movement failure unexpectedly succeeded';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE '%forced movement write failure%' THEN RAISE; END IF;
 END;
END $$;
RESET ROLE;
DROP TRIGGER force_return_movement_failure ON public.inventory_movements;
DROP FUNCTION private.fail_return_movement_insert();
DO $$
DECLARE v_count integer; v_on bigint;
BEGIN
 SELECT count(*) INTO v_count FROM private.order_delivery_return_inspections
 WHERE request_id='72000000-0000-0000-0000-000000000007';
 SELECT on_hand_units INTO v_on FROM public.inventory_balances
 WHERE id='60000000-0000-0000-0000-000000000006';
 IF v_count<>0 OR v_on<>13 THEN
  RAISE EXCEPTION 'failed movement did not roll back event and balance';
 END IF;
END $$;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','90000000-0000-0000-0000-000000000009',false);
DO $$
BEGIN
 BEGIN
  PERFORM public.seller_inspect_order_delivery_return(
   '50000000-0000-0000-0000-000000000005',
   '51000000-0000-0000-0000-000000000051',
   '73000000-0000-0000-0000-000000000007',1,0,0);
  RAISE EXCEPTION 'unauthorized tenant actor unexpectedly inspected return';
 EXCEPTION WHEN SQLSTATE '42501' THEN
  IF SQLERRM NOT LIKE '%RETURN_PERMISSION_DENIED%' THEN RAISE; END IF;
 END;
END $$;
RESET ROLE;

DO $$
BEGIN
 BEGIN
  UPDATE public.inventory_movements SET on_hand_delta=999
  WHERE request_id='70000000-0000-0000-0000-000000000007';
  RAISE EXCEPTION 'append-only movement unexpectedly updated';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE '%inventory movements are append-only%' THEN RAISE; END IF;
 END;
END $$;

-- Capacity contract: returned deliveries remain assigned until inspected-good quantity is posted.
DO $$
DECLARE v_capacity bigint;
BEGIN
 SELECT greatest(a.fulfilled_quantity
   + coalesce((SELECT sum(i.good_quantity)
       FROM private.order_delivery_return_inspections i
       WHERE i.store_id=a.store_id AND i.allocation_id=a.id),0)
   - coalesce((SELECT sum(di.quantity)
       FROM private.order_delivery_items di
       JOIN private.order_deliveries d
         ON d.id=di.delivery_id AND d.order_id=di.order_id AND d.store_id=di.store_id
       WHERE di.store_id=a.store_id AND di.order_id=a.order_id
         AND di.allocation_id=a.id AND d.status<>'cancelled'),0),0)
 INTO v_capacity
 FROM public.order_item_inventory_allocations a
 WHERE a.id='40000000-0000-0000-0000-000000000004';
 IF v_capacity<>2 THEN
  RAISE EXCEPTION 'returned assignment capacity must count only verified good return units; got %',v_capacity;
 END IF;
END $$;

-- A delivery status alone is insufficient unless it is actually returned; historical fulfillment stays intact.
INSERT INTO private.order_deliveries(id,order_id,store_id,status) VALUES
('74000000-0000-0000-0000-000000000074',101,'10000000-0000-0000-0000-000000000001','planned');
INSERT INTO private.order_delivery_items(id,delivery_id,order_id,store_id,allocation_id,quantity) VALUES
('75000000-0000-0000-0000-000000000075',
 '74000000-0000-0000-0000-000000000074',101,
 '10000000-0000-0000-0000-000000000001',
 '40000000-0000-0000-0000-000000000004',1);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false);
DO $$
BEGIN
 BEGIN
  PERFORM public.seller_inspect_order_delivery_return(
   '74000000-0000-0000-0000-000000000074',
   '75000000-0000-0000-0000-000000000075',
   '76000000-0000-0000-0000-000000000076',1,0,0);
  RAISE EXCEPTION 'planned delivery unexpectedly accepted for return inspection';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE '%DELIVERY_NOT_RETURNED%' THEN RAISE; END IF;
 END;
END $$;
RESET ROLE;

DO $$
DECLARE v_fulfilled bigint; v_reserved bigint;
BEGIN
 SELECT fulfilled_quantity INTO v_fulfilled FROM public.order_item_inventory_allocations
 WHERE id='40000000-0000-0000-0000-000000000004';
 SELECT reserved_units INTO v_reserved FROM public.inventory_balances
 WHERE id='60000000-0000-0000-0000-000000000006';
 IF v_fulfilled<>5 OR v_reserved<>2 THEN
  RAISE EXCEPTION 'return inspection changed original fulfillment/reservation history';
 END IF;
 BEGIN
  UPDATE public.inventory_balances SET available_units=0
  WHERE id='60000000-0000-0000-0000-000000000006';
  RAISE EXCEPTION 'generated available_units unexpectedly writable';
 EXCEPTION WHEN generated_always THEN
  NULL;
 END;
END $$;

