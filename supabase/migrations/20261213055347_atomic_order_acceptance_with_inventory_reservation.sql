CREATE OR REPLACE FUNCTION public.seller_reserve_order_inventory(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_store_id uuid;
  v_status text;
  v_owner_id uuid;
  v_existing public.order_inventory_operations%ROWTYPE;
  v_operation_id uuid;
  v_item record;
  v_balance record;
  v_remaining bigint;
  v_take bigint;
  v_allocations integer := 0;
  v_reserved_total bigint := 0;
  v_result jsonb;
  v_request_payload jsonb;
  v_before_reserved bigint;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;
  IF p_order_id IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'REQUIRED_PARAMETER_MISSING' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('order-reserve:' || p_order_id::text, 0)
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

  v_request_payload := pg_catalog.jsonb_build_object(
    'order_id', p_order_id, 'operation', 'reserve'
  );

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_store_id::text || ':' || p_request_id::text, 0)
  );

  SELECT * INTO v_existing
  FROM public.order_inventory_operations op
  WHERE op.store_id = v_store_id AND op.request_id = p_request_id;

  IF FOUND THEN
    IF v_existing.operation_type <> 'reserve'
       OR v_existing.request_payload IS DISTINCT FROM v_request_payload THEN
      RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD'
        USING ERRCODE = '22023';
    END IF;
    RETURN v_existing.result || pg_catalog.jsonb_build_object('replayed', true);
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.order_item_inventory_allocations a
    WHERE a.order_id = p_order_id AND a.store_id = v_store_id
      AND a.allocated_quantity > a.released_quantity + a.fulfilled_quantity
  ) THEN
    SELECT
      count(*)::integer,
      COALESCE(sum(a.allocated_quantity - a.released_quantity - a.fulfilled_quantity),0)::bigint
    INTO v_allocations, v_reserved_total
    FROM public.order_item_inventory_allocations a
    WHERE a.order_id = p_order_id AND a.store_id = v_store_id
      AND a.allocated_quantity > a.released_quantity + a.fulfilled_quantity;

    RETURN pg_catalog.jsonb_build_object(
      'success', true, 'order_id', p_order_id, 'store_id', v_store_id,
      'status', v_status, 'allocation_count', v_allocations,
      'reserved_units', v_reserved_total, 'replayed', true
    );
  END IF;

  IF v_status <> 'pending' THEN
    RAISE EXCEPTION 'ORDER_NOT_PENDING' USING ERRCODE = '55000';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.order_items oi WHERE oi.order_id = p_order_id
  ) THEN
    RAISE EXCEPTION 'ORDER_HAS_NO_NORMALIZED_ITEMS' USING ERRCODE = '55000';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.order_items oi
    LEFT JOIN public.products p
      ON p.id = COALESCE(oi.product_id, oi.product_id_snapshot)
     AND p.store_id = v_store_id
    WHERE oi.order_id = p_order_id AND p.id IS NULL
  ) THEN
    RAISE EXCEPTION 'ORDER_CONTAINS_UNAVAILABLE_PRODUCT_REFERENCE'
      USING ERRCODE = '55000';
  END IF;

  INSERT INTO public.order_inventory_operations (
    store_id, request_id, operation_type, request_payload, result, created_by
  )
  VALUES (
    v_store_id, p_request_id, 'reserve', v_request_payload,
    pg_catalog.jsonb_build_object('status', 'processing'), v_user_id
  )
  RETURNING id INTO v_operation_id;

  FOR v_item IN
    SELECT oi.id AS order_item_id,
           COALESCE(oi.product_id, oi.product_id_snapshot) AS resolved_product_id,
           oi.product_id_snapshot, oi.quantity, oi.line_number
    FROM public.order_items oi
    WHERE oi.order_id = p_order_id
    ORDER BY COALESCE(oi.product_id, oi.product_id_snapshot), oi.line_number
  LOOP
    v_remaining := v_item.quantity;
    WHILE v_remaining > 0 LOOP
      SELECT b.id AS balance_id, b.location_id, b.product_id,
             b.on_hand_units, b.reserved_units, b.blocked_units, b.available_units
        INTO v_balance
      FROM public.inventory_balances b
      JOIN public.inventory_locations l
        ON l.id = b.location_id AND l.store_id = b.store_id
      WHERE b.store_id = v_store_id
        AND b.product_id = v_item.resolved_product_id
        AND l.is_active = true
        AND l.fulfillment_enabled = true
        AND b.available_units > 0
      ORDER BY l.fulfillment_priority ASC, l.is_default DESC,
               l.created_at ASC, l.id ASC
      LIMIT 1
      FOR UPDATE OF b;

      IF NOT FOUND THEN
        RAISE EXCEPTION 'INSUFFICIENT_FULFILLMENT_STOCK: product % requires % more units',
          v_item.resolved_product_id, v_remaining
          USING ERRCODE = '23514';
      END IF;

      v_take := LEAST(v_remaining, v_balance.available_units);
      v_before_reserved := v_balance.reserved_units;

      UPDATE public.inventory_balances b
      SET reserved_units = b.reserved_units + v_take,
          updated_at = pg_catalog.now()
      WHERE b.id = v_balance.balance_id;

      INSERT INTO public.inventory_movements (
        store_id, location_id, product_id, movement_type,
        on_hand_delta, reserved_delta, blocked_delta,
        on_hand_before, on_hand_after, reserved_before, reserved_after,
        blocked_before, blocked_after, request_id,
        reference_type, reference_id, description, created_by
      )
      VALUES (
        v_store_id, v_balance.location_id, v_item.resolved_product_id,
        'reservation', 0, v_take, 0,
        v_balance.on_hand_units, v_balance.on_hand_units,
        v_before_reserved, v_before_reserved + v_take,
        v_balance.blocked_units, v_balance.blocked_units,
        gen_random_uuid(), 'order_reservation', p_order_id::text,
        'Order inventory reservation #' || p_order_id::text, v_user_id
      );

      INSERT INTO public.order_item_inventory_allocations (
        order_item_id, order_id, store_id, location_id,
        product_id, product_id_snapshot, allocated_quantity
      )
      VALUES (
        v_item.order_item_id, p_order_id, v_store_id, v_balance.location_id,
        v_item.resolved_product_id, v_item.product_id_snapshot, v_take
      )
      RETURNING id INTO v_existing.id;

      INSERT INTO public.order_inventory_allocation_events (
        allocation_id, order_id, store_id, operation_id,
        event_type, quantity, performed_by
      )
      VALUES (
        v_existing.id, p_order_id, v_store_id, v_operation_id,
        'reserved', v_take, v_user_id
      );

      v_remaining := v_remaining - v_take;
      v_allocations := v_allocations + 1;
      v_reserved_total := v_reserved_total + v_take;
    END LOOP;
  END LOOP;

  UPDATE public.orders
  SET status = 'accepted'
  WHERE id = p_order_id AND store_id = v_store_id AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_STATUS_CHANGED_DURING_RESERVATION'
      USING ERRCODE = '40001';
  END IF;

  v_result := pg_catalog.jsonb_build_object(
    'success', true, 'order_id', p_order_id, 'store_id', v_store_id,
    'status', 'accepted', 'allocation_count', v_allocations,
    'reserved_units', v_reserved_total, 'replayed', false
  );

  UPDATE public.order_inventory_operations
  SET result = v_result
  WHERE id = v_operation_id;

  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_reserve_order_inventory(bigint, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.seller_reserve_order_inventory(bigint, uuid)
  TO authenticated;
