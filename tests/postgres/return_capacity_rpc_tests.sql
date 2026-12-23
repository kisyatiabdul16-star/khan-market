-- Runtime checks for the exact draft RPCs on a disposable minimal schema.
INSERT INTO public.orders(id,store_id,status) VALUES
 (101,'10000000-0000-0000-0000-000000000001','completed'),
 (102,'10000000-0000-0000-0000-000000000001','completed'),
 (103,'10000000-0000-0000-0000-000000000001','completed');
INSERT INTO public.order_items(id,order_id,product_name_snapshot) VALUES
 (1001,101,'Returned product'),(1002,102,'Cancelled assignment'),(1003,103,'Delivered assignment');
INSERT INTO public.order_item_inventory_allocations(id,order_id,store_id,order_item_id,fulfilled_quantity) VALUES
 ('40000000-0000-0000-0000-000000000004',101,'10000000-0000-0000-0000-000000000001',1001,5),
 ('40000000-0000-0000-0000-000000000005',102,'10000000-0000-0000-0000-000000000001',1002,4),
 ('40000000-0000-0000-0000-000000000006',103,'10000000-0000-0000-0000-000000000001',1003,5);

INSERT INTO private.order_deliveries(id,order_id,store_id,status) VALUES
 ('50000000-0000-0000-0000-000000000005',101,'10000000-0000-0000-0000-000000000001','returned'),
 ('50000000-0000-0000-0000-000000000006',102,'10000000-0000-0000-0000-000000000001','cancelled'),
 ('50000000-0000-0000-0000-000000000007',103,'10000000-0000-0000-0000-000000000001','delivered');
INSERT INTO private.order_delivery_items(delivery_id,order_id,store_id,allocation_id,quantity) VALUES
 ('50000000-0000-0000-0000-000000000005',101,'10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000004',5),
 ('50000000-0000-0000-0000-000000000006',102,'10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000005',2),
 ('50000000-0000-0000-0000-000000000007',103,'10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000006',3);

-- Initial state: returned delivery is still fully assigned; no return has been inspected.
SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false);
DO $$
DECLARE v_count integer;
BEGIN
 SELECT count(*) INTO v_count FROM public.seller_get_delivery_candidates('10000000-0000-0000-0000-000000000001')
 WHERE allocation_id='40000000-0000-0000-0000-000000000004';
 IF v_count<>0 THEN RAISE EXCEPTION 'returned delivery without inspection must not be a candidate'; END IF;
 BEGIN
  PERFORM public.seller_create_order_delivery(
   '10000000-0000-0000-0000-000000000001',101,
   '[{"allocation_id":"40000000-0000-0000-0000-000000000004","quantity":1}]'::jsonb,
   '60000000-0000-0000-0000-000000000001');
  RAISE EXCEPTION 'create RPC accepted capacity before return inspection';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE '%DELIVERY_QUANTITY_EXCEEDS_ELIGIBLE_DISPATCH_QUANTITY%' THEN RAISE; END IF;
 END;
END $$;

-- Fixture owner seeds two inspected-good units; production users cannot write this table directly.
INSERT INTO private.order_delivery_return_inspections(store_id,order_id,allocation_id,good_quantity)
VALUES('10000000-0000-0000-0000-000000000001',101,'40000000-0000-0000-0000-000000000004',2);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','20000000-0000-0000-0000-000000000002',false);
DO $$
DECLARE v_count integer; v_assigned bigint; v_available bigint;
BEGIN
 SELECT assigned_quantity,available_quantity INTO v_assigned,v_available
 FROM public.seller_get_delivery_candidates('10000000-0000-0000-0000-000000000001')
 WHERE allocation_id='40000000-0000-0000-0000-000000000004';
 IF v_assigned<>5 OR v_available<>2 THEN
  RAISE EXCEPTION 'returned assignment/verified good capacity mismatch: assigned %, available %',v_assigned,v_available;
 END IF;

 PERFORM public.seller_create_order_delivery(
  '10000000-0000-0000-0000-000000000001',101,
  '[{"allocation_id":"40000000-0000-0000-0000-000000000004","quantity":2}]'::jsonb,
  '60000000-0000-0000-0000-000000000002');

 SELECT count(*) INTO v_count FROM public.seller_get_delivery_candidates('10000000-0000-0000-0000-000000000001')
 WHERE allocation_id='40000000-0000-0000-0000-000000000004';
 IF v_count<>0 THEN RAISE EXCEPTION 'candidate still shows capacity after exact re-dispatch'; END IF;
 BEGIN
  PERFORM public.seller_create_order_delivery(
   '10000000-0000-0000-0000-000000000001',101,
   '[{"allocation_id":"40000000-0000-0000-0000-000000000004","quantity":1}]'::jsonb,
   '60000000-0000-0000-0000-000000000003');
  RAISE EXCEPTION 'create RPC accepted more than candidate capacity';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE '%DELIVERY_QUANTITY_EXCEEDS_ELIGIBLE_DISPATCH_QUANTITY%' THEN RAISE; END IF;
 END;

 SELECT assigned_quantity,available_quantity INTO v_assigned,v_available
 FROM public.seller_get_delivery_candidates('10000000-0000-0000-0000-000000000001')
 WHERE allocation_id='40000000-0000-0000-0000-000000000005';
 IF v_assigned<>0 OR v_available<>4 THEN
  RAISE EXCEPTION 'cancelled delivery should release assignment: assigned %, available %',v_assigned,v_available;
 END IF;

 SELECT assigned_quantity,available_quantity INTO v_assigned,v_available
 FROM public.seller_get_delivery_candidates('10000000-0000-0000-0000-000000000001')
 WHERE allocation_id='40000000-0000-0000-0000-000000000006';
 IF v_assigned<>3 OR v_available<>2 THEN
  RAISE EXCEPTION 'delivered delivery must remain assigned: assigned %, available %',v_assigned,v_available;
 END IF;
END $$;
RESET ROLE;
