CREATE OR REPLACE FUNCTION public.seller_complete_order_with_inventory_fulfillment(p_order_id bigint, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_store_id uuid;
  v_status text;
  v_owner_id uuid;
  v_existing public.order_inventory_operations%ROWTYPE;
  v_operation_id uuid;
  v_allocation record;
  v_balance record;
  v_quantity bigint;
  v_fulfilled_allocations integer := 0;
  v_fulfilled_total bigint := 0;
  v_payload jsonb;
  v_result jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;
  IF p_order_id IS NULL OR p_order_id <= 0 OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'INVALID_FULFILLMENT_REQUEST' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('order-fulfill:' || p_order_id::text, 0)
  );

  SELECT o.store_id, o.status, s.owner_id
    INTO v_store_id, v_status, v_owner_id
  FROM public.orders o
  JOIN public.stores s ON s.id = o.store_id
  WHERE o.id = p_order_id
  FOR UPDATE OF o;

  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;
  IF v_owner_id IS DISTINCT FROM v_user_id THEN
    RAISE EXCEPTION 'STORE_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_payload := pg_catalog.jsonb_build_object(
    'order_id', p_order_id, 'operation', 'fulfill'
  );

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_store_id::text || ':' || p_request_id::text, 0)
  );

  SELECT * INTO v_existing
  FROM public.order_inventory_operations op
  WHERE op.store_id = v_store_id AND op.request_id = p_request_id;

  IF FOUND THEN
    IF v_existing.operation_type <> 'fulfill'
       OR v_existing.request_payload IS DISTINCT FROM v_payload THEN
      RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD'
        USING ERRCODE = '22023';
    END IF;
    RETURN v_existing.result || pg_catalog.jsonb_build_object('replayed', true);
  END IF;

  IF v_status = 'completed' THEN
    SELECT * INTO v_existing
    FROM public.order_inventory_operations op
    WHERE op.store_id = v_store_id
      AND op.operation_type = 'fulfill'
      AND op.request_payload->>'order_id' = p_order_id::text
      AND op.result->>'status' = 'completed'
    ORDER BY op.created_at DESC
    LIMIT 1;

    IF FOUND THEN
      RETURN v_existing.result || pg_catalog.jsonb_build_object('replayed', true);
    END IF;
    RAISE EXCEPTION 'ORDER_ALREADY_COMPLETED_WITHOUT_FULFILLMENT_RECORD'
      USING ERRCODE = '55000';
  END IF;

  IF v_status <> 'accepted' THEN
    RAISE EXCEPTION 'ORDER_NOT_ACCEPTED' USING ERRCODE = '55000';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.order_item_inventory_allocations a
    WHERE a.order_id = p_order_id AND a.store_id = v_store_id
      AND a.allocated_quantity > a.released_quantity + a.fulfilled_quantity
  ) THEN
    RAISE EXCEPTION 'ORDER_HAS_NO_ACTIVE_INVENTORY_RESERVATION'
      USING ERRCODE = '55000';
  END IF;

  INSERT INTO public.order_inventory_operations (
    store_id, request_id, operation_type, request_payload, result, created_by
  )
  VALUES (
    v_store_id, p_request_id, 'fulfill', v_payload,
    pg_catalog.jsonb_build_object('status', 'processing'), v_user_id
  )
  RETURNING id INTO v_operation_id;

  FOR v_allocation IN
    SELECT a.id, a.location_id, a.product_id,
           a.allocated_quantity, a.released_quantity, a.fulfilled_quantity
    FROM public.order_item_inventory_allocations a
    WHERE a.order_id = p_order_id AND a.store_id = v_store_id
    ORDER BY a.product_id, a.location_id, a.id
    FOR UPDATE
  LOOP
    v_quantity := v_allocation.allocated_quantity
      - v_allocation.released_quantity
      - v_allocation.fulfilled_quantity;

    IF v_quantity <= 0 THEN
      CONTINUE;
    END IF;

    SELECT b.id, b.on_hand_units, b.reserved_units, b.blocked_units
      INTO v_balance
    FROM public.inventory_balances b
    WHERE b.store_id = v_store_id
      AND b.location_id = v_allocation.location_id
      AND b.product_id = v_allocation.product_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'INVENTORY_BALANCE_NOT_FOUND: product %',
        v_allocation.product_id
        USING ERRCODE = '23514';
    END IF;

    IF v_balance.on_hand_units < v_quantity
       OR v_balance.reserved_units < v_quantity THEN
      RAISE EXCEPTION 'INVENTORY_RESERVATION_RECONCILIATION_FAILED: product %',
        v_allocation.product_id
        USING ERRCODE = '23514';
    END IF;

    UPDATE public.inventory_balances b
    SET on_hand_units = b.on_hand_units - v_quantity,
        reserved_units = b.reserved_units - v_quantity,
        updated_at = pg_catalog.now()
    WHERE b.id = v_balance.id;

    INSERT INTO public.inventory_movements (
      store_id, location_id, product_id, movement_type,
      on_hand_delta, reserved_delta, blocked_delta,
      on_hand_before, on_hand_after, reserved_before, reserved_after,
      blocked_before, blocked_after, request_id,
      reference_type, reference_id, description, created_by
    )
    VALUES (
      v_store_id, v_allocation.location_id, v_allocation.product_id,
      'fulfillment', -v_quantity, -v_quantity, 0,
      v_balance.on_hand_units, v_balance.on_hand_units - v_quantity,
      v_balance.reserved_units, v_balance.reserved_units - v_quantity,
      v_balance.blocked_units, v_balance.blocked_units,
      gen_random_uuid(), 'order_fulfillment', p_order_id::text,
      'Order fulfillment #' || p_order_id::text, v_user_id
    );

    UPDATE public.order_item_inventory_allocations a
    SET fulfilled_quantity = a.fulfilled_quantity + v_quantity,
        updated_at = pg_catalog.now()
    WHERE a.id = v_allocation.id;

    INSERT INTO public.order_inventory_allocation_events (
      allocation_id, order_id, store_id, operation_id,
      event_type, quantity, performed_by
    )
    VALUES (
      v_allocation.id, p_order_id, v_store_id, v_operation_id,
      'fulfilled', v_quantity, v_user_id
    );

    v_fulfilled_allocations := v_fulfilled_allocations + 1;
    v_fulfilled_total := v_fulfilled_total + v_quantity;
  END LOOP;

  IF v_fulfilled_allocations = 0 THEN
    RAISE EXCEPTION 'NO_REMAINING_INVENTORY_TO_FULFILL'
      USING ERRCODE = '55000';
  END IF;

  UPDATE public.orders
  SET status = 'completed'
  WHERE id = p_order_id AND store_id = v_store_id AND status = 'accepted';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_STATUS_CHANGED_DURING_FULFILLMENT'
      USING ERRCODE = '40001';
  END IF;

  v_result := pg_catalog.jsonb_build_object(
    'success', true, 'order_id', p_order_id, 'store_id', v_store_id,
    'status', 'completed', 'fulfilled_allocations', v_fulfilled_allocations,
    'fulfilled_units', v_fulfilled_total, 'replayed', false
  );

  UPDATE public.order_inventory_operations
  SET result = v_result
  WHERE id = v_operation_id;

  RETURN v_result;
END;
$function$
;
REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint, uuid)
  TO authenticated;
