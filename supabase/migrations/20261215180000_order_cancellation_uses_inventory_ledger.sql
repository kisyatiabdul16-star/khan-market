-- Keep order cancellation and rejection on the unified inventory ledger.
-- Legacy products.stock is not authoritative and may be NULL after inventory normalization.
-- Releasing a reservation increases available_units; it never increments on_hand_units.

CREATE OR REPLACE FUNCTION public.customer_cancel_accepted_order_with_inventory_release(p_order_id bigint, p_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_order public.orders%ROWTYPE;
  v_existing public.order_inventory_operations%ROWTYPE;
  v_operation_id uuid;
  v_allocation record;
  v_balance record;
  v_product record;
  v_quantity bigint;
  v_released_allocations integer := 0;
  v_released_total bigint := 0;
  v_payload jsonb;
  v_result jsonb;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501'; END IF;
  IF p_order_id IS NULL OR p_order_id<=0 OR p_request_id IS NULL THEN RAISE EXCEPTION 'INVALID_CANCELLATION_REQUEST' USING ERRCODE='22023'; END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('order-cancel:'||p_order_id::text,0));
  SELECT * INTO v_order FROM public.orders o WHERE o.id=p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE='P0002'; END IF;
  IF v_order.customer_id IS DISTINCT FROM v_user_id THEN RAISE EXCEPTION 'NOT_ORDER_CUSTOMER' USING ERRCODE='42501'; END IF;
  v_payload:=pg_catalog.jsonb_build_object('order_id',p_order_id,'operation','release');
  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_order.store_id::text||':'||p_request_id::text,0));
  SELECT * INTO v_existing FROM public.order_inventory_operations op WHERE op.store_id=v_order.store_id AND op.request_id=p_request_id;
  IF FOUND THEN
    IF v_existing.operation_type<>'release' OR v_existing.request_payload IS DISTINCT FROM v_payload THEN
      RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD' USING ERRCODE='22023';
    END IF;
    RETURN v_existing.result||pg_catalog.jsonb_build_object('replayed',true);
  END IF;
  IF v_order.status='cancelled' AND EXISTS(SELECT 1 FROM public.order_stock_release_events e WHERE e.order_id=p_order_id AND e.release_reason='cancelled') THEN
    RETURN pg_catalog.jsonb_build_object('success',true,'order_id',p_order_id,'status','cancelled','replayed',true);
  END IF;
  IF v_order.status<>'accepted' THEN RAISE EXCEPTION 'ORDER_NOT_ACCEPTED' USING ERRCODE='55000'; END IF;
  IF EXISTS(SELECT 1 FROM public.payments p WHERE p.order_id=p_order_id AND p.status NOT IN ('failed','cancelled')) THEN RAISE EXCEPTION 'PAYMENT_REQUIRES_RESOLUTION' USING ERRCODE='55000'; END IF;
  IF EXISTS(SELECT 1 FROM public.payment_attempts a WHERE a.order_id=p_order_id AND a.status NOT IN ('failed','cancelled','expired')) THEN RAISE EXCEPTION 'PAYMENT_ATTEMPT_REQUIRES_RESOLUTION' USING ERRCODE='55000'; END IF;
  IF EXISTS(SELECT 1 FROM public.order_stock_release_events e WHERE e.order_id=p_order_id) THEN RAISE EXCEPTION 'STOCK_ALREADY_RELEASED' USING ERRCODE='55000'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.order_item_inventory_allocations a WHERE a.order_id=p_order_id AND a.store_id=v_order.store_id AND a.allocated_quantity>a.released_quantity+a.fulfilled_quantity) THEN
    RAISE EXCEPTION 'ORDER_HAS_NO_ACTIVE_INVENTORY_RESERVATION' USING ERRCODE='55000';
  END IF;
  INSERT INTO public.order_inventory_operations(store_id,request_id,operation_type,request_payload,result,created_by)
  VALUES(v_order.store_id,p_request_id,'release',v_payload,pg_catalog.jsonb_build_object('status','processing'),v_user_id)
  RETURNING id INTO v_operation_id;
  INSERT INTO public.order_stock_release_events(order_id,store_id,release_reason,released_by)
  VALUES(p_order_id,v_order.store_id,'cancelled',v_user_id);

  FOR v_allocation IN
    SELECT a.id,a.location_id,a.product_id,a.allocated_quantity,a.released_quantity,a.fulfilled_quantity
    FROM public.order_item_inventory_allocations a
    WHERE a.order_id=p_order_id AND a.store_id=v_order.store_id
    ORDER BY a.product_id,a.location_id,a.id FOR UPDATE
  LOOP
    v_quantity:=v_allocation.allocated_quantity-v_allocation.released_quantity-v_allocation.fulfilled_quantity;
    IF v_quantity<=0 THEN CONTINUE; END IF;
    SELECT b.id,b.on_hand_units,b.reserved_units,b.blocked_units INTO v_balance
    FROM public.inventory_balances b
    WHERE b.store_id=v_order.store_id AND b.location_id=v_allocation.location_id AND b.product_id=v_allocation.product_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVENTORY_BALANCE_NOT_FOUND: product %',v_allocation.product_id USING ERRCODE='23514'; END IF;
    IF v_balance.reserved_units<v_quantity THEN RAISE EXCEPTION 'INVENTORY_RESERVATION_RECONCILIATION_FAILED: product %',v_allocation.product_id USING ERRCODE='23514'; END IF;
    UPDATE public.inventory_balances b SET reserved_units=b.reserved_units-v_quantity,updated_at=pg_catalog.now() WHERE b.id=v_balance.id;
    INSERT INTO public.inventory_movements(store_id,location_id,product_id,movement_type,on_hand_delta,reserved_delta,blocked_delta,on_hand_before,on_hand_after,reserved_before,reserved_after,blocked_before,blocked_after,request_id,reference_type,reference_id,description,created_by)
    VALUES(v_order.store_id,v_allocation.location_id,v_allocation.product_id,'reservation_release',0,-v_quantity,0,
      v_balance.on_hand_units,v_balance.on_hand_units,v_balance.reserved_units,v_balance.reserved_units-v_quantity,
      v_balance.blocked_units,v_balance.blocked_units,pg_catalog.gen_random_uuid(),'order_cancellation',p_order_id::text,
      'Accepted order cancellation #'||p_order_id::text,v_user_id);
    UPDATE public.order_item_inventory_allocations a SET released_quantity=a.released_quantity+v_quantity,updated_at=pg_catalog.now() WHERE a.id=v_allocation.id;
    INSERT INTO public.order_inventory_allocation_events(allocation_id,order_id,store_id,operation_id,event_type,quantity,performed_by)
    VALUES(v_allocation.id,p_order_id,v_order.store_id,v_operation_id,'released',v_quantity,v_user_id);
    v_released_allocations:=v_released_allocations+1;
    v_released_total:=v_released_total+v_quantity;
  END LOOP;

  -- Preserve the legacy audit projection using available stock, not on-hand stock.
  FOR v_product IN
    SELECT a.product_id,pg_catalog.sum(e.quantity)::bigint AS quantity
    FROM public.order_inventory_allocation_events e
    JOIN public.order_item_inventory_allocations a ON a.id=e.allocation_id
    WHERE e.operation_id=v_operation_id AND e.event_type='released'
    GROUP BY a.product_id ORDER BY a.product_id
  LOOP
    SELECT COALESCE(pg_catalog.sum(b.available_units),0)::bigint INTO v_quantity
    FROM public.inventory_balances b WHERE b.store_id=v_order.store_id AND b.product_id=v_product.product_id;
    INSERT INTO public.order_stock_release_items(order_id,product_id,quantity,stock_before,stock_after)
    VALUES(p_order_id,v_product.product_id,v_product.quantity,v_quantity-v_product.quantity,v_quantity);
  END LOOP;

  UPDATE public.orders SET status='cancelled' WHERE id=p_order_id AND store_id=v_order.store_id AND status='accepted';
  IF NOT FOUND THEN RAISE EXCEPTION 'ORDER_STATUS_CHANGED_DURING_CANCELLATION' USING ERRCODE='40001'; END IF;
  v_result:=pg_catalog.jsonb_build_object('success',true,'order_id',p_order_id,'store_id',v_order.store_id,'status','cancelled','released_allocations',v_released_allocations,'released_units',v_released_total,'replayed',false);
  UPDATE public.order_inventory_operations SET result=v_result WHERE id=v_operation_id;
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.customer_cancel_order_with_stock_release(p_order_id bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE v_user_id uuid:=auth.uid(); v_order public.orders%ROWTYPE; v_product record; v_available bigint; v_released_count integer:=0; v_release jsonb;
BEGIN
 IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
 IF p_order_id IS NULL OR p_order_id<=0 THEN RAISE EXCEPTION 'INVALID_ORDER_ID'; END IF;
 SELECT * INTO v_order FROM public.orders WHERE id=p_order_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORDER_NOT_FOUND'; END IF;
 IF v_order.customer_id IS NULL OR v_order.customer_id<>v_user_id THEN RAISE EXCEPTION 'NOT_ORDER_CUSTOMER'; END IF;
 IF EXISTS(SELECT 1 FROM public.order_stock_release_events WHERE order_id=p_order_id AND release_reason='cancelled') THEN
   IF v_order.status<>'cancelled' THEN RAISE EXCEPTION 'CANCELLATION_STATE_INCONSISTENT'; END IF;
   SELECT count(*) INTO v_released_count FROM public.order_stock_release_items WHERE order_id=p_order_id;
   RETURN pg_catalog.jsonb_build_object('success',true,'replayed',true,'order_id',p_order_id,'status','cancelled','released_products',v_released_count);
 END IF;
 IF v_order.status<>'pending' THEN RAISE EXCEPTION 'ORDER_NOT_PENDING'; END IF;
 IF v_order.store_id IS NULL THEN RAISE EXCEPTION 'ORDER_STORE_REQUIRED'; END IF;
 IF EXISTS(SELECT 1 FROM public.order_stock_release_events WHERE order_id=p_order_id) THEN RAISE EXCEPTION 'STOCK_ALREADY_RELEASED'; END IF;
 IF EXISTS(SELECT 1 FROM public.payments p WHERE p.order_id=p_order_id AND p.status NOT IN ('failed','cancelled')) THEN RAISE EXCEPTION 'PAYMENT_REQUIRES_RESOLUTION'; END IF;
 IF EXISTS(SELECT 1 FROM public.payment_attempts a WHERE a.order_id=p_order_id AND a.status NOT IN ('failed','cancelled','expired')) THEN RAISE EXCEPTION 'PAYMENT_ATTEMPT_REQUIRES_RESOLUTION'; END IF;
 IF jsonb_typeof(v_order.order_items) IS DISTINCT FROM 'array' OR jsonb_array_length(v_order.order_items)=0 THEN RAISE EXCEPTION 'INVALID_ORDER_ITEMS'; END IF;
 INSERT INTO public.order_stock_release_events(order_id,store_id,release_reason,released_by) VALUES(p_order_id,v_order.store_id,'cancelled',v_user_id);
 v_release:=private.release_order_inventory_reservations(p_order_id,v_order.store_id,'cancelled',v_user_id);
 FOR v_product IN
   SELECT a.product_id,pg_catalog.sum(e.quantity)::bigint AS quantity
   FROM public.order_inventory_allocation_events e
   JOIN public.order_item_inventory_allocations a ON a.id=e.allocation_id
   WHERE e.order_id=p_order_id AND e.event_type='released' AND e.performed_by=v_user_id AND e.created_at>=pg_catalog.transaction_timestamp()
   GROUP BY a.product_id ORDER BY a.product_id
 LOOP
   SELECT COALESCE(pg_catalog.sum(b.available_units),0)::bigint INTO v_available FROM public.inventory_balances b WHERE b.store_id=v_order.store_id AND b.product_id=v_product.product_id;
   INSERT INTO public.order_stock_release_items(order_id,product_id,quantity,stock_before,stock_after)
   VALUES(p_order_id,v_product.product_id,v_product.quantity,v_available-v_product.quantity,v_available);
   v_released_count:=v_released_count+1;
 END LOOP;
 UPDATE public.orders SET status='cancelled' WHERE id=p_order_id AND status='pending';
 IF NOT FOUND THEN RAISE EXCEPTION 'ORDER_STATUS_CHANGED_DURING_CANCELLATION'; END IF;
 RETURN pg_catalog.jsonb_build_object('success',true,'replayed',false,'order_id',p_order_id,'status','cancelled','released_products',v_released_count,'released_units',COALESCE((v_release->>'released_units')::bigint,0));
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_reject_order_with_stock_release(p_order_id bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE v_user_id uuid:=auth.uid(); v_order public.orders%ROWTYPE; v_product record; v_available bigint; v_released_count integer:=0; v_release jsonb;
BEGIN
 IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
 IF p_order_id IS NULL OR p_order_id<=0 THEN RAISE EXCEPTION 'INVALID_ORDER_ID'; END IF;
 SELECT * INTO v_order FROM public.orders WHERE id=p_order_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ORDER_NOT_FOUND'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.stores s WHERE s.id=v_order.store_id AND private.store_has_permission(s.id,'orders.manage')) THEN RAISE EXCEPTION 'NOT_STORE_OWNER'; END IF;
 IF EXISTS(SELECT 1 FROM public.order_stock_release_events WHERE order_id=p_order_id AND release_reason='rejected') THEN
   SELECT count(*) INTO v_released_count FROM public.order_stock_release_items WHERE order_id=p_order_id;
   RETURN pg_catalog.jsonb_build_object('success',true,'replayed',true,'order_id',p_order_id,'status',v_order.status,'released_products',v_released_count);
 END IF;
 IF v_order.status<>'pending' THEN RAISE EXCEPTION 'ORDER_NOT_PENDING'; END IF;
 IF EXISTS(SELECT 1 FROM public.payments p WHERE p.order_id=p_order_id AND p.status IN ('pending','processing','succeeded','disputed')) THEN RAISE EXCEPTION 'PAYMENT_REQUIRES_RESOLUTION'; END IF;
 IF EXISTS(SELECT 1 FROM public.payment_attempts a WHERE a.order_id=p_order_id AND a.status IN ('created','initiating','pending','succeeded')) THEN RAISE EXCEPTION 'PAYMENT_ATTEMPT_REQUIRES_RESOLUTION'; END IF;
 IF jsonb_typeof(v_order.order_items) IS DISTINCT FROM 'array' OR jsonb_array_length(v_order.order_items)=0 THEN RAISE EXCEPTION 'INVALID_ORDER_ITEMS'; END IF;
 INSERT INTO public.order_stock_release_events(order_id,store_id,release_reason,released_by) VALUES(p_order_id,v_order.store_id,'rejected',v_user_id);
 v_release:=private.release_order_inventory_reservations(p_order_id,v_order.store_id,'rejected',v_user_id);
 FOR v_product IN
   SELECT a.product_id,pg_catalog.sum(e.quantity)::bigint AS quantity
   FROM public.order_inventory_allocation_events e
   JOIN public.order_item_inventory_allocations a ON a.id=e.allocation_id
   WHERE e.order_id=p_order_id AND e.event_type='released' AND e.performed_by=v_user_id AND e.created_at>=pg_catalog.transaction_timestamp()
   GROUP BY a.product_id ORDER BY a.product_id
 LOOP
   SELECT COALESCE(pg_catalog.sum(b.available_units),0)::bigint INTO v_available FROM public.inventory_balances b WHERE b.store_id=v_order.store_id AND b.product_id=v_product.product_id;
   INSERT INTO public.order_stock_release_items(order_id,product_id,quantity,stock_before,stock_after)
   VALUES(p_order_id,v_product.product_id,v_product.quantity,v_available-v_product.quantity,v_available);
   v_released_count:=v_released_count+1;
 END LOOP;
 UPDATE public.orders SET status='rejected' WHERE id=p_order_id AND status='pending';
 IF NOT FOUND THEN RAISE EXCEPTION 'ORDER_STATUS_CHANGED_DURING_REJECTION'; END IF;
 RETURN pg_catalog.jsonb_build_object('success',true,'replayed',false,'order_id',p_order_id,'status','rejected','released_products',v_released_count,'released_units',COALESCE((v_release->>'released_units')::bigint,0));
END;
$function$;
