CREATE TABLE IF NOT EXISTS private.checkout_idempotency (
  customer_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  request_id uuid NOT NULL,
  request_fingerprint text NOT NULL,
  result jsonb,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (customer_id, request_id),
  CONSTRAINT checkout_idempotency_fingerprint_check CHECK (request_fingerprint ~ '^[0-9a-f]{32}$')
);
ALTER TABLE private.checkout_idempotency ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.checkout_idempotency FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.release_order_inventory_reservations(p_order_id bigint, p_store_id uuid, p_release_reason text, p_actor uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_operation_id uuid;
  v_request_id uuid := pg_catalog.gen_random_uuid();
  v_allocation record;
  v_balance record;
  v_quantity bigint;
  v_count integer := 0;
  v_total bigint := 0;
  v_payload jsonb;
  v_result jsonb;
BEGIN
  IF p_order_id IS NULL OR p_store_id IS NULL OR p_actor IS NULL
     OR p_release_reason NOT IN ('cancelled','rejected','expired') THEN
    RAISE EXCEPTION 'INVALID_INVENTORY_RELEASE_REQUEST' USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.order_item_inventory_allocations a
    WHERE a.order_id=p_order_id AND a.store_id=p_store_id
      AND a.allocated_quantity>a.released_quantity+a.fulfilled_quantity
  ) THEN
    RETURN pg_catalog.jsonb_build_object('success',true,'released_allocations',0,'released_units',0);
  END IF;

  v_payload:=pg_catalog.jsonb_build_object(
    'order_id',p_order_id,'operation','release','reason',p_release_reason
  );
  INSERT INTO public.order_inventory_operations(
    store_id,request_id,operation_type,request_payload,result,created_by
  ) VALUES (
    p_store_id,v_request_id,'release',v_payload,
    pg_catalog.jsonb_build_object('status','processing'),p_actor
  ) RETURNING id INTO v_operation_id;

  FOR v_allocation IN
    SELECT a.id,a.location_id,a.product_id,a.allocated_quantity,
           a.released_quantity,a.fulfilled_quantity
    FROM public.order_item_inventory_allocations a
    WHERE a.order_id=p_order_id AND a.store_id=p_store_id
    ORDER BY a.product_id,a.location_id,a.id
    FOR UPDATE
  LOOP
    v_quantity:=v_allocation.allocated_quantity-v_allocation.released_quantity-v_allocation.fulfilled_quantity;
    IF v_quantity<=0 THEN CONTINUE; END IF;

    SELECT b.id,b.on_hand_units,b.reserved_units,b.blocked_units
      INTO v_balance
    FROM public.inventory_balances b
    WHERE b.store_id=p_store_id AND b.location_id=v_allocation.location_id
      AND b.product_id=v_allocation.product_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'INVENTORY_BALANCE_NOT_FOUND_DURING_RELEASE: product %',
        v_allocation.product_id USING ERRCODE='23514';
    END IF;
    IF v_balance.reserved_units<v_quantity THEN
      RAISE EXCEPTION 'INVENTORY_RESERVATION_RECONCILIATION_FAILED_DURING_RELEASE: product %',
        v_allocation.product_id USING ERRCODE='23514';
    END IF;

    UPDATE public.inventory_balances b
    SET reserved_units=b.reserved_units-v_quantity,updated_at=pg_catalog.now()
    WHERE b.id=v_balance.id;

    INSERT INTO public.inventory_movements(
      store_id,location_id,product_id,movement_type,
      on_hand_delta,reserved_delta,blocked_delta,
      on_hand_before,on_hand_after,reserved_before,reserved_after,
      blocked_before,blocked_after,request_id,reference_type,reference_id,
      description,created_by
    ) VALUES (
      p_store_id,v_allocation.location_id,v_allocation.product_id,'reservation_release',
      0,-v_quantity,0,
      v_balance.on_hand_units,v_balance.on_hand_units,
      v_balance.reserved_units,v_balance.reserved_units-v_quantity,
      v_balance.blocked_units,v_balance.blocked_units,
      pg_catalog.gen_random_uuid(),
      CASE WHEN p_release_reason='rejected' THEN 'order_rejection'
           WHEN p_release_reason='expired' THEN 'order_expiration'
           ELSE 'order_cancellation' END,
      p_order_id::text,'Order inventory reservation release #'||p_order_id::text,p_actor
    );

    UPDATE public.order_item_inventory_allocations a
    SET released_quantity=a.released_quantity+v_quantity,updated_at=pg_catalog.now()
    WHERE a.id=v_allocation.id;

    INSERT INTO public.order_inventory_allocation_events(
      allocation_id,order_id,store_id,operation_id,event_type,quantity,performed_by
    ) VALUES (
      v_allocation.id,p_order_id,p_store_id,v_operation_id,'released',v_quantity,p_actor
    );

    v_count:=v_count+1;
    v_total:=v_total+v_quantity;
  END LOOP;

  v_result:=pg_catalog.jsonb_build_object(
    'success',true,'order_id',p_order_id,'store_id',p_store_id,
    'status',p_release_reason,'released_allocations',v_count,'released_units',v_total
  );
  UPDATE public.order_inventory_operations SET result=v_result WHERE id=v_operation_id;
  RETURN v_result;
END;
$function$
;
REVOKE ALL ON FUNCTION private.release_order_inventory_reservations(bigint,uuid,text,uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_market_orders_with_inventory(p_customer_name text, p_customer_phone text, p_delivery_address text, p_items jsonb, p_checkout_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid:=auth.uid();
  v_fingerprint text;
  v_saved_fingerprint text;
  v_saved_result jsonb;
  v_legacy_result jsonb;
  v_result jsonb;
  v_item jsonb;
  v_input record;
  v_candidate_store_id uuid;
  v_store_id uuid;
  v_store_is_open boolean;
  v_archived_at timestamptz;
  v_order_status text;
  v_locked_store_ids uuid[]:=ARRAY[]::uuid[];
  v_sellable_stock numeric;
  v_order_id bigint;
  v_operation_id uuid;
  v_order_item record;
  v_balance record;
  v_allocation_id uuid;
  v_remaining bigint;
  v_take bigint;
  v_allocation_count integer;
  v_reserved_total bigint;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501'; END IF;
  IF p_checkout_request_id IS NULL THEN RAISE EXCEPTION 'CHECKOUT_REQUEST_ID_REQUIRED' USING ERRCODE='22023'; END IF;
  IF p_customer_name IS NULL OR pg_catalog.btrim(p_customer_name)=''
     OR p_customer_phone IS NULL OR pg_catalog.btrim(p_customer_phone)=''
     OR p_delivery_address IS NULL OR pg_catalog.btrim(p_delivery_address)='' THEN
    RAISE EXCEPTION 'CUSTOMER_DETAILS_REQUIRED' USING ERRCODE='22023';
  END IF;
  IF p_items IS NULL OR pg_catalog.jsonb_typeof(p_items) IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_array_length(p_items)=0 THEN
    RAISE EXCEPTION 'CART_EMPTY_OR_INVALID' USING ERRCODE='22023';
  END IF;

  FOR v_item IN SELECT value FROM pg_catalog.jsonb_array_elements(p_items) AS x(value)
  LOOP
    IF pg_catalog.jsonb_typeof(v_item) IS DISTINCT FROM 'object'
       OR pg_catalog.jsonb_typeof(v_item->'product_id') IS DISTINCT FROM 'number'
       OR pg_catalog.jsonb_typeof(v_item->'quantity') IS DISTINCT FROM 'number'
       OR (v_item->>'product_id') !~ '^[1-9][0-9]*$'
       OR (v_item->>'quantity') !~ '^[1-9][0-9]*$'
       OR (v_item->>'product_id')::numeric>9223372036854775807
       OR (v_item->>'quantity')::numeric>2147483647 THEN
      RAISE EXCEPTION 'INVALID_CART_ITEM';
    END IF;
  END LOOP;

  IF EXISTS(
    SELECT 1 FROM (
      SELECT (x.value->>'product_id')::bigint product_id,
             sum((x.value->>'quantity')::numeric) quantity
      FROM pg_catalog.jsonb_array_elements(p_items) AS x(value)
      GROUP BY (x.value->>'product_id')::bigint
    ) q WHERE q.quantity>2147483647
  ) THEN RAISE EXCEPTION 'CART_QUANTITY_OVERFLOW'; END IF;

  v_fingerprint:=pg_catalog.md5(pg_catalog.jsonb_build_object(
    'customer_name',pg_catalog.btrim(p_customer_name),
    'customer_phone',pg_catalog.btrim(p_customer_phone),
    'delivery_address',pg_catalog.btrim(p_delivery_address),
    'items',p_items
  )::text);

  INSERT INTO private.checkout_idempotency(customer_id,request_id,request_fingerprint)
  VALUES(v_user_id,p_checkout_request_id,v_fingerprint)
  ON CONFLICT(customer_id,request_id) DO NOTHING;

  SELECT c.request_fingerprint,c.result INTO v_saved_fingerprint,v_saved_result
  FROM private.checkout_idempotency c
  WHERE c.customer_id=v_user_id AND c.request_id=p_checkout_request_id
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'CHECKOUT_IDEMPOTENCY_RECORD_UNAVAILABLE'; END IF;
  IF v_saved_fingerprint IS DISTINCT FROM v_fingerprint THEN
    RAISE EXCEPTION 'CHECKOUT_REQUEST_ID_REUSED_WITH_DIFFERENT_PAYLOAD' USING ERRCODE='22023';
  END IF;
  IF v_saved_result IS NOT NULL THEN
    RETURN v_saved_result||pg_catalog.jsonb_build_object('replayed',true);
  END IF;

  FOR v_candidate_store_id IN
    SELECT DISTINCT p.store_id
    FROM public.products p
    JOIN (
      SELECT DISTINCT (x.value->>'product_id')::bigint product_id
      FROM pg_catalog.jsonb_array_elements(p_items) AS x(value)
    ) cart ON cart.product_id=p.id
    WHERE p.store_id IS NOT NULL
    ORDER BY p.store_id
  LOOP
    SELECT s.is_open INTO v_store_is_open
    FROM public.stores s WHERE s.id=v_candidate_store_id FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STORE_NOT_FOUND: %',v_candidate_store_id; END IF;
    IF v_store_is_open IS DISTINCT FROM TRUE THEN RAISE EXCEPTION 'STORE_CLOSED: %',v_candidate_store_id; END IF;
    v_locked_store_ids:=pg_catalog.array_append(v_locked_store_ids,v_candidate_store_id);
  END LOOP;

  FOR v_input IN
    SELECT DISTINCT (x.value->>'product_id')::bigint product_id
    FROM pg_catalog.jsonb_array_elements(p_items) AS x(value)
    ORDER BY (x.value->>'product_id')::bigint
  LOOP
    SELECT p.store_id,p.archived_at INTO v_store_id,v_archived_at
    FROM public.products p WHERE p.id=v_input.product_id FOR UPDATE;
    IF NOT FOUND OR v_store_id IS NULL OR NOT(v_store_id=ANY(v_locked_store_ids)) THEN
      RAISE EXCEPTION 'PRODUCT_NOT_FOUND: %',v_input.product_id;
    END IF;
    IF v_archived_at IS NOT NULL THEN RAISE EXCEPTION 'PRODUCT_NOT_AVAILABLE: %',v_input.product_id; END IF;

    IF NOT EXISTS(
      SELECT 1 FROM public.inventory_locations l
      WHERE l.store_id=v_store_id AND l.is_active=true AND l.fulfillment_enabled=true
    ) THEN
      RAISE EXCEPTION 'FULFILLMENT_LOCATION_NOT_CONFIGURED: store %',v_store_id USING ERRCODE='55000';
    END IF;

    PERFORM 1
    FROM public.inventory_balances b
    JOIN public.inventory_locations l ON l.id=b.location_id AND l.store_id=b.store_id
    WHERE b.store_id=v_store_id AND b.product_id=v_input.product_id
      AND l.is_active=true AND l.fulfillment_enabled=true
    ORDER BY l.fulfillment_priority,l.is_default DESC,l.created_at,l.id
    FOR UPDATE OF b;

    SELECT COALESCE(sum(b.available_units),0)::numeric INTO v_sellable_stock
    FROM public.inventory_balances b
    JOIN public.inventory_locations l ON l.id=b.location_id AND l.store_id=b.store_id
    WHERE b.store_id=v_store_id AND b.product_id=v_input.product_id
      AND l.is_active=true AND l.fulfillment_enabled=true;

    IF v_sellable_stock>2147483647 THEN
      RAISE EXCEPTION 'SELLABLE_STOCK_EXCEEDS_LEGACY_PROJECTION_LIMIT: %',v_input.product_id;
    END IF;
    UPDATE public.products p SET stock=v_sellable_stock::integer
    WHERE p.id=v_input.product_id AND p.store_id=v_store_id;
  END LOOP;

  v_legacy_result:=public.create_market_orders(
    p_customer_name,p_customer_phone,p_delivery_address,p_items
  );
  IF v_legacy_result->>'success' IS DISTINCT FROM 'true'
     OR pg_catalog.jsonb_typeof(v_legacy_result->'order_ids') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'CHECKOUT_ORDER_CREATION_FAILED';
  END IF;

  FOR v_order_id IN
    SELECT value::bigint FROM pg_catalog.jsonb_array_elements_text(v_legacy_result->'order_ids') ids(value)
  LOOP
    SELECT o.store_id,o.status INTO v_store_id,v_order_status
    FROM public.orders o WHERE o.id=v_order_id AND o.customer_id=v_user_id FOR UPDATE;
    IF NOT FOUND OR v_store_id IS NULL OR v_order_status<>'pending' THEN
      RAISE EXCEPTION 'CHECKOUT_ORDER_STATE_INVALID: %',v_order_id;
    END IF;

    INSERT INTO public.order_inventory_operations(
      store_id,request_id,operation_type,request_payload,result,created_by
    ) VALUES(
      v_store_id,p_checkout_request_id,'reserve',
      pg_catalog.jsonb_build_object('order_id',v_order_id,'operation','reserve','source','checkout'),
      pg_catalog.jsonb_build_object('status','processing'),v_user_id
    ) RETURNING id INTO v_operation_id;

    v_allocation_count:=0;
    v_reserved_total:=0;

    FOR v_order_item IN
      SELECT oi.id order_item_id,
             COALESCE(oi.product_id,oi.product_id_snapshot) product_id,
             oi.product_id_snapshot,oi.quantity
      FROM public.order_items oi WHERE oi.order_id=v_order_id
      ORDER BY COALESCE(oi.product_id,oi.product_id_snapshot),oi.line_number
    LOOP
      v_remaining:=v_order_item.quantity;
      WHILE v_remaining>0 LOOP
        SELECT b.id balance_id,b.location_id,b.product_id,
               b.on_hand_units,b.reserved_units,b.blocked_units,b.available_units
          INTO v_balance
        FROM public.inventory_balances b
        JOIN public.inventory_locations l ON l.id=b.location_id AND l.store_id=b.store_id
        WHERE b.store_id=v_store_id AND b.product_id=v_order_item.product_id
          AND l.is_active=true AND l.fulfillment_enabled=true
          AND b.available_units>0
        ORDER BY l.fulfillment_priority,l.is_default DESC,l.created_at,l.id
        LIMIT 1 FOR UPDATE OF b;

        IF NOT FOUND THEN
          RAISE EXCEPTION 'INSUFFICIENT_FULFILLMENT_STOCK: product % requires % more units',
            v_order_item.product_id,v_remaining USING ERRCODE='23514';
        END IF;

        v_take:=LEAST(v_remaining,v_balance.available_units);
        UPDATE public.inventory_balances b
        SET reserved_units=b.reserved_units+v_take,updated_at=pg_catalog.now()
        WHERE b.id=v_balance.balance_id;

        INSERT INTO public.inventory_movements(
          store_id,location_id,product_id,movement_type,
          on_hand_delta,reserved_delta,blocked_delta,
          on_hand_before,on_hand_after,reserved_before,reserved_after,
          blocked_before,blocked_after,request_id,reference_type,reference_id,
          description,created_by
        ) VALUES(
          v_store_id,v_balance.location_id,v_order_item.product_id,'reservation',
          0,v_take,0,
          v_balance.on_hand_units,v_balance.on_hand_units,
          v_balance.reserved_units,v_balance.reserved_units+v_take,
          v_balance.blocked_units,v_balance.blocked_units,
          pg_catalog.gen_random_uuid(),'order_reservation',v_order_id::text,
          'Checkout inventory reservation #'||v_order_id::text,v_user_id
        );

        INSERT INTO public.order_item_inventory_allocations(
          order_item_id,order_id,store_id,location_id,
          product_id,product_id_snapshot,allocated_quantity
        ) VALUES(
          v_order_item.order_item_id,v_order_id,v_store_id,v_balance.location_id,
          v_order_item.product_id,v_order_item.product_id_snapshot,v_take
        ) RETURNING id INTO v_allocation_id;

        INSERT INTO public.order_inventory_allocation_events(
          allocation_id,order_id,store_id,operation_id,event_type,quantity,performed_by
        ) VALUES(
          v_allocation_id,v_order_id,v_store_id,v_operation_id,'reserved',v_take,v_user_id
        );

        v_remaining:=v_remaining-v_take;
        v_allocation_count:=v_allocation_count+1;
        v_reserved_total:=v_reserved_total+v_take;
      END LOOP;
    END LOOP;

    UPDATE public.order_inventory_operations
    SET result=pg_catalog.jsonb_build_object(
      'success',true,'order_id',v_order_id,'store_id',v_store_id,
      'status','pending','allocation_count',v_allocation_count,
      'reserved_units',v_reserved_total,'source','checkout'
    ) WHERE id=v_operation_id;
  END LOOP;

  v_result:=v_legacy_result||pg_catalog.jsonb_build_object('inventory_reserved',true,'replayed',false);
  UPDATE private.checkout_idempotency c SET result=v_result
  WHERE c.customer_id=v_user_id AND c.request_id=p_checkout_request_id;
  RETURN v_result;
END;
$function$
;
REVOKE ALL ON FUNCTION public.create_market_orders_with_inventory(text,text,text,jsonb,uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_market_orders_with_inventory(text,text,text,jsonb,uuid)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.seller_reserve_order_inventory(p_order_id bigint, p_request_id uuid)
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

  -- Checkout may already have reserved the complete order atomically.
  -- In that case acceptance changes status only; it must never reserve twice.
  IF EXISTS (
    SELECT 1 FROM public.order_item_inventory_allocations a
    WHERE a.order_id = p_order_id AND a.store_id = v_store_id
      AND a.allocated_quantity > a.released_quantity + a.fulfilled_quantity
  ) THEN
    IF EXISTS (
      SELECT 1
      FROM public.order_items oi
      LEFT JOIN (
        SELECT a.order_item_id, sum(a.allocated_quantity)::bigint AS allocated
        FROM public.order_item_inventory_allocations a
        WHERE a.order_id = p_order_id AND a.store_id = v_store_id
        GROUP BY a.order_item_id
      ) a ON a.order_item_id = oi.id
      WHERE oi.order_id = p_order_id
        AND COALESCE(a.allocated, 0) <> oi.quantity
    ) THEN
      RAISE EXCEPTION 'ORDER_RESERVATION_INCOMPLETE' USING ERRCODE = '55000';
    END IF;

    IF v_status = 'pending' THEN
      UPDATE public.orders
      SET status = 'accepted'
      WHERE id = p_order_id AND store_id = v_store_id AND status = 'pending';
      IF NOT FOUND THEN
        RAISE EXCEPTION 'ORDER_STATUS_CHANGED_DURING_ACCEPTANCE'
          USING ERRCODE = '40001';
      END IF;
      v_status := 'accepted';
    ELSIF v_status <> 'accepted' THEN
      RAISE EXCEPTION 'ORDER_NOT_PENDING' USING ERRCODE = '55000';
    END IF;

    SELECT count(*)::integer, COALESCE(sum(a.allocated_quantity),0)::bigint
    INTO v_allocations, v_reserved_total
    FROM public.order_item_inventory_allocations a
    WHERE a.order_id = p_order_id AND a.store_id = v_store_id;

    RETURN pg_catalog.jsonb_build_object(
      'success', true, 'order_id', p_order_id, 'store_id', v_store_id,
      'status', v_status, 'allocation_count', v_allocations,
      'reserved_units', v_reserved_total, 'replayed', true,
      'reservation_source', 'checkout'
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

  -- Accept only after every order line has been fully reserved.
  UPDATE public.orders
  SET status = 'accepted'
  WHERE id = p_order_id AND store_id = v_store_id AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_STATUS_CHANGED_DURING_RESERVATION'
      USING ERRCODE = '40001';
  END IF;

  v_result := pg_catalog.jsonb_build_object(
    'success', true,
    'order_id', p_order_id,
    'store_id', v_store_id,
    'status', 'accepted',
    'allocation_count', v_allocations,
    'reserved_units', v_reserved_total,
    'replayed', false
  );

  UPDATE public.order_inventory_operations
  SET result = v_result
  WHERE id = v_operation_id;

  RETURN v_result;
END;
$function$
;
REVOKE ALL ON FUNCTION public.seller_reserve_order_inventory(bigint,uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_reserve_order_inventory(bigint,uuid)
  TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.customer_cancel_order_with_stock_release(p_order_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid;
    v_order public.orders%ROWTYPE;
    v_item record;
    v_stock bigint;
    v_released_count integer := 0;
BEGIN
    v_user_id := auth.uid();

    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'AUTHENTICATION_REQUIRED';
    END IF;

    IF p_order_id IS NULL OR p_order_id <= 0 THEN
        RAISE EXCEPTION 'INVALID_ORDER_ID';
    END IF;

    SELECT *
    INTO v_order
    FROM public.orders
    WHERE id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'ORDER_NOT_FOUND';
    END IF;

    IF v_order.customer_id IS NULL
       OR v_order.customer_id <> v_user_id THEN
        RAISE EXCEPTION 'NOT_ORDER_CUSTOMER';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.order_stock_release_events
        WHERE order_id = p_order_id
          AND release_reason = 'cancelled'
    ) THEN
        SELECT COUNT(*)
        INTO v_released_count
        FROM public.order_stock_release_items
        WHERE order_id = p_order_id;

        IF v_order.status <> 'cancelled' THEN
            RAISE EXCEPTION 'CANCELLATION_STATE_INCONSISTENT';
        END IF;

        RETURN jsonb_build_object(
            'success', true,
            'replayed', true,
            'order_id', p_order_id,
            'status', 'cancelled',
            'released_products', v_released_count
        );
    END IF;

    IF v_order.status <> 'pending' THEN
        RAISE EXCEPTION 'ORDER_NOT_PENDING';
    END IF;

    IF v_order.store_id IS NULL THEN
        RAISE EXCEPTION 'ORDER_STORE_REQUIRED';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.order_stock_release_events
        WHERE order_id = p_order_id
    ) THEN
        RAISE EXCEPTION 'STOCK_ALREADY_RELEASED';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.payments p
        WHERE p.order_id = p_order_id
          AND p.status NOT IN ('failed', 'cancelled')
    ) THEN
        RAISE EXCEPTION 'PAYMENT_REQUIRES_RESOLUTION';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.payment_attempts a
        WHERE a.order_id = p_order_id
          AND a.status NOT IN ('failed', 'cancelled', 'expired')
    ) THEN
        RAISE EXCEPTION 'PAYMENT_ATTEMPT_REQUIRES_RESOLUTION';
    END IF;

    IF jsonb_typeof(v_order.order_items) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'INVALID_ORDER_ITEMS';
    END IF;

    IF jsonb_array_length(v_order.order_items) = 0 THEN
        RAISE EXCEPTION 'INVALID_ORDER_ITEMS';
    END IF;

    -- Validate and lock all products in deterministic order.
    FOR v_item IN
        SELECT
            (x.item->>'product_id')::bigint AS product_id,
            SUM((x.item->>'quantity')::bigint) AS quantity
        FROM jsonb_array_elements(v_order.order_items) AS x(item)
        GROUP BY (x.item->>'product_id')::bigint
        ORDER BY (x.item->>'product_id')::bigint
    LOOP
        IF v_item.product_id IS NULL
           OR v_item.product_id <= 0
           OR v_item.quantity IS NULL
           OR v_item.quantity <= 0 THEN
            RAISE EXCEPTION 'INVALID_ORDER_ITEM';
        END IF;

        SELECT stock::bigint
        INTO v_stock
        FROM public.products
        WHERE id = v_item.product_id
          AND store_id = v_order.store_id
        FOR UPDATE;

        IF NOT FOUND OR v_stock IS NULL OR v_stock < 0 THEN
            RAISE EXCEPTION 'PRODUCT_STOCK_INVALID: %',
                v_item.product_id;
        END IF;

        -- Prevent INTEGER overflow before recording the release.
        IF v_stock::numeric + v_item.quantity::numeric > 2147483647 THEN
            RAISE EXCEPTION 'STOCK_RELEASE_OVERFLOW: %',
                v_item.product_id;
        END IF;
    END LOOP;

    INSERT INTO public.order_stock_release_events (
        order_id,
        store_id,
        release_reason,
        released_by
    )
    VALUES (
        p_order_id,
        v_order.store_id,
        'cancelled',
        v_user_id
    );

    PERFORM private.release_order_inventory_reservations(
        p_order_id, v_order.store_id, 'cancelled', v_user_id
    );

    FOR v_item IN
        SELECT
            (x.item->>'product_id')::bigint AS product_id,
            SUM((x.item->>'quantity')::bigint) AS quantity
        FROM jsonb_array_elements(v_order.order_items) AS x(item)
        GROUP BY (x.item->>'product_id')::bigint
        ORDER BY (x.item->>'product_id')::bigint
    LOOP
        SELECT stock::bigint
        INTO v_stock
        FROM public.products
        WHERE id = v_item.product_id
          AND store_id = v_order.store_id
        FOR UPDATE;

        UPDATE public.products
        SET stock = v_stock + v_item.quantity
        WHERE id = v_item.product_id
          AND store_id = v_order.store_id;

        INSERT INTO public.order_stock_release_items (
            order_id,
            product_id,
            quantity,
            stock_before,
            stock_after
        )
        VALUES (
            p_order_id,
            v_item.product_id,
            v_item.quantity,
            v_stock,
            v_stock + v_item.quantity
        );

        v_released_count := v_released_count + 1;
    END LOOP;

    UPDATE public.orders
    SET status = 'cancelled'
    WHERE id = p_order_id;

    RETURN jsonb_build_object(
        'success', true,
        'replayed', false,
        'order_id', p_order_id,
        'status', 'cancelled',
        'released_products', v_released_count
    );
END;
$function$
;
REVOKE ALL ON FUNCTION public.customer_cancel_order_with_stock_release(bigint)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.customer_cancel_order_with_stock_release(bigint)
  TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.seller_reject_order_with_stock_release(p_order_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid;
  v_order public.orders%ROWTYPE;
  v_item record;
  v_stock bigint;
  v_released_count integer := 0;
BEGIN
  v_user_id := auth.uid();

  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED';
  END IF;

  IF p_order_id IS NULL OR p_order_id <= 0 THEN
    RAISE EXCEPTION 'INVALID_ORDER_ID';
  END IF;

  SELECT *
  INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.stores s
    WHERE s.id = v_order.store_id
      AND s.owner_id = v_user_id
  ) THEN
    RAISE EXCEPTION 'NOT_STORE_OWNER';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.order_stock_release_events
    WHERE order_id = p_order_id
      AND release_reason = 'rejected'
  ) THEN
    SELECT COUNT(*)
    INTO v_released_count
    FROM public.order_stock_release_items
    WHERE order_id = p_order_id;

    RETURN jsonb_build_object(
      'success', true,
      'replayed', true,
      'order_id', p_order_id,
      'status', v_order.status,
      'released_products', v_released_count
    );
  END IF;

  IF v_order.status <> 'pending' THEN
    RAISE EXCEPTION 'ORDER_NOT_PENDING';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.payments p
    WHERE p.order_id = p_order_id
      AND p.status IN ('pending', 'processing', 'succeeded', 'disputed')
  ) THEN
    RAISE EXCEPTION 'PAYMENT_REQUIRES_RESOLUTION';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.payment_attempts a
    WHERE a.order_id = p_order_id
      AND a.status IN ('created', 'initiating', 'pending', 'succeeded')
  ) THEN
    RAISE EXCEPTION 'PAYMENT_ATTEMPT_REQUIRES_RESOLUTION';
  END IF;

  IF jsonb_typeof(v_order.order_items) IS DISTINCT FROM 'array'
     OR jsonb_array_length(v_order.order_items) = 0 THEN
    RAISE EXCEPTION 'INVALID_ORDER_ITEMS';
  END IF;

  -- Validate and lock all products in deterministic order.
  FOR v_item IN
    SELECT
      (x.item->>'product_id')::bigint AS product_id,
      SUM((x.item->>'quantity')::bigint) AS quantity
    FROM jsonb_array_elements(v_order.order_items) AS x(item)
    GROUP BY (x.item->>'product_id')::bigint
    ORDER BY (x.item->>'product_id')::bigint
  LOOP
    IF v_item.product_id IS NULL OR v_item.product_id <= 0
       OR v_item.quantity IS NULL OR v_item.quantity <= 0 THEN
      RAISE EXCEPTION 'INVALID_ORDER_ITEM';
    END IF;

    SELECT stock::bigint
    INTO v_stock
    FROM public.products
    WHERE id = v_item.product_id
      AND store_id = v_order.store_id
    FOR UPDATE;

    IF NOT FOUND OR v_stock IS NULL OR v_stock < 0 THEN
      RAISE EXCEPTION 'PRODUCT_STOCK_INVALID: %', v_item.product_id;
    END IF;

    -- Prevent INTEGER overflow before recording the release.
    IF v_stock::numeric + v_item.quantity::numeric > 2147483647 THEN
      RAISE EXCEPTION 'STOCK_RELEASE_OVERFLOW: %', v_item.product_id;
    END IF;
  END LOOP;

  INSERT INTO public.order_stock_release_events (
    order_id, store_id, release_reason, released_by
  )
  VALUES (
    p_order_id, v_order.store_id, 'rejected', v_user_id
  );

  PERFORM private.release_order_inventory_reservations(
    p_order_id, v_order.store_id, 'rejected', v_user_id
  );

  FOR v_item IN
    SELECT
      (x.item->>'product_id')::bigint AS product_id,
      SUM((x.item->>'quantity')::bigint) AS quantity
    FROM jsonb_array_elements(v_order.order_items) AS x(item)
    GROUP BY (x.item->>'product_id')::bigint
    ORDER BY (x.item->>'product_id')::bigint
  LOOP
    SELECT stock::bigint
    INTO v_stock
    FROM public.products
    WHERE id = v_item.product_id
      AND store_id = v_order.store_id
    FOR UPDATE;

    UPDATE public.products
    SET stock = v_stock + v_item.quantity
    WHERE id = v_item.product_id
      AND store_id = v_order.store_id;

    INSERT INTO public.order_stock_release_items (
      order_id, product_id, quantity, stock_before, stock_after
    )
    VALUES (
      p_order_id,
      v_item.product_id,
      v_item.quantity,
      v_stock,
      v_stock + v_item.quantity
    );

    v_released_count := v_released_count + 1;
  END LOOP;

  UPDATE public.orders
  SET status = 'rejected'
  WHERE id = p_order_id;

  RETURN jsonb_build_object(
    'success', true,
    'replayed', false,
    'order_id', p_order_id,
    'status', 'rejected',
    'released_products', v_released_count
  );
END;
$function$
;
REVOKE ALL ON FUNCTION public.seller_reject_order_with_stock_release(bigint)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_reject_order_with_stock_release(bigint)
  TO authenticated, service_role;
