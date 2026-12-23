-- DRAFT ONLY — NOT A DEPLOYABLE MIGRATION.
-- Depends on private.order_delivery_return_inspections being created and reviewed first.
-- This file has NOT been applied to Supabase. It replaces the two RPC definitions
-- only after the return-inspection event table and permissions are deployed/tested.
--
-- Capacity invariant:
-- available = greatest(fulfilled + verified_good_return - non_cancelled_assigned, 0)
-- Returned deliveries remain assigned. Only inspected-good quantities restore capacity.

CREATE OR REPLACE FUNCTION private.delivery_allocation_dispatch_capacity(
  p_store_id uuid,
  p_order_id bigint,
  p_allocation_id uuid,
  p_fulfilled_quantity bigint
)
RETURNS TABLE (
  assigned_quantity bigint,
  verified_good_return_quantity bigint,
  available_quantity bigint
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $capacity$
  WITH assigned AS (
    SELECT COALESCE(sum(di.quantity), 0)::bigint AS quantity
    FROM private.order_delivery_items di
    JOIN private.order_deliveries d
      ON d.id = di.delivery_id
     AND d.order_id = di.order_id
     AND d.store_id = di.store_id
    WHERE di.store_id = p_store_id
      AND di.order_id = p_order_id
      AND di.allocation_id = p_allocation_id
      AND d.status <> 'cancelled'
  ),
  inspected_good AS (
    SELECT COALESCE(sum(i.good_quantity), 0)::bigint AS quantity
    FROM private.order_delivery_return_inspections i
    WHERE i.store_id = p_store_id
      AND i.order_id = p_order_id
      AND i.allocation_id = p_allocation_id
  )
  SELECT
    assigned.quantity,
    inspected_good.quantity,
    greatest(p_fulfilled_quantity + inspected_good.quantity - assigned.quantity, 0)::bigint
  FROM assigned CROSS JOIN inspected_good;
$capacity$;

-- Internal helper: only SECURITY DEFINER RPC owners should invoke it.
REVOKE ALL ON FUNCTION private.delivery_allocation_dispatch_capacity(uuid,bigint,uuid,bigint)
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.seller_create_order_delivery(
  p_store_id uuid,
  p_order_id bigint,
  p_items jsonb,
  p_request_id uuid,
  p_partner_id uuid DEFAULT NULL,
  p_tracking_reference text DEFAULT NULL,
  p_tracking_url text DEFAULT NULL,
  p_driver_name text DEFAULT NULL,
  p_driver_phone text DEFAULT NULL,
  p_dispatch_note text DEFAULT NULL,
  p_estimated_delivery_at timestamptz DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_delivery_id uuid;
  v_order_status text;
  v_hash text;
  v_existing_hash text;
  v_existing_delivery uuid;
  v_item jsonb;
  v_allocation_id uuid;
  v_quantity bigint;
  v_fulfilled bigint;
  v_available bigint;
  v_count integer := 0;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_request_id IS NULL OR p_store_id IS NULL OR p_order_id IS NULL THEN
    RAISE EXCEPTION 'DELIVERY_REQUIRED_FIELDS_MISSING';
  END IF;
  IF NOT private.store_has_permission(p_store_id, 'delivery.manage') THEN
    RAISE EXCEPTION 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'DELIVERY_ITEMS_REQUIRED';
  END IF;
  IF p_tracking_url IS NOT NULL AND p_tracking_url !~ '^https://' THEN
    RAISE EXCEPTION 'TRACKING_URL_MUST_USE_HTTPS';
  END IF;
  IF length(coalesce(p_tracking_reference,'')) > 160
     OR length(coalesce(p_driver_name,'')) > 120
     OR length(coalesce(p_driver_phone,'')) > 40
     OR length(coalesce(p_dispatch_note,'')) > 1000 THEN
    RAISE EXCEPTION 'DELIVERY_FIELD_TOO_LONG';
  END IF;

  v_hash := md5(jsonb_build_object(
    'store_id',p_store_id,'order_id',p_order_id,'items',p_items,
    'partner_id',p_partner_id,'tracking_reference',p_tracking_reference,
    'tracking_url',p_tracking_url,'driver_name',p_driver_name,
    'driver_phone',p_driver_phone,'dispatch_note',p_dispatch_note,
    'estimated_delivery_at',p_estimated_delivery_at
  )::text);

  PERFORM pg_advisory_xact_lock(hashtextextended(p_store_id::text || ':' || p_request_id::text, 0));
  SELECT e.delivery_id, e.metadata->>'payload_hash'
    INTO v_existing_delivery, v_existing_hash
  FROM private.order_delivery_events e
  WHERE e.store_id = p_store_id AND e.request_id = p_request_id;

  IF v_existing_delivery IS NOT NULL THEN
    IF v_existing_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'DELIVERY_REQUEST_ID_PAYLOAD_MISMATCH';
    END IF;
    RETURN v_existing_delivery;
  END IF;

  SELECT o.status INTO v_order_status
  FROM public.orders o
  WHERE o.id = p_order_id AND o.store_id = p_store_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ORDER_NOT_FOUND_FOR_STORE'; END IF;
  IF v_order_status <> 'completed' THEN
    RAISE EXCEPTION 'ORDER_MUST_BE_COMPLETED_BEFORE_DELIVERY';
  END IF;

  IF p_partner_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM private.store_delivery_partners p
    WHERE p.id = p_partner_id AND p.store_id = p_store_id AND p.is_active
  ) THEN RAISE EXCEPTION 'DELIVERY_PARTNER_NOT_ACTIVE_FOR_STORE'; END IF;

  -- Lock allocations in deterministic order. Return inspection must lock the same
  -- allocation before it posts good-return quantity, serializing both operations.
  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_items)
    ORDER BY (value->>'allocation_id')::uuid
  LOOP
    v_count := v_count + 1;
    IF coalesce(v_item->>'allocation_id','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]*$' THEN
      RAISE EXCEPTION 'DELIVERY_ITEM_INVALID';
    END IF;
    v_allocation_id := (v_item->>'allocation_id')::uuid;
    v_quantity := (v_item->>'quantity')::bigint;

    IF EXISTS (
      SELECT 1 FROM jsonb_array_elements(p_items) x
      WHERE x->>'allocation_id' = v_allocation_id::text
      GROUP BY x->>'allocation_id' HAVING count(*) > 1
    ) THEN RAISE EXCEPTION 'DUPLICATE_DELIVERY_ALLOCATION'; END IF;

    SELECT a.fulfilled_quantity INTO v_fulfilled
    FROM public.order_item_inventory_allocations a
    WHERE a.id = v_allocation_id AND a.order_id = p_order_id AND a.store_id = p_store_id
    FOR UPDATE;
    IF NOT FOUND OR v_fulfilled <= 0 THEN
      RAISE EXCEPTION 'DELIVERY_ALLOCATION_NOT_FULFILLED';
    END IF;

    SELECT c.available_quantity INTO v_available
    FROM private.delivery_allocation_dispatch_capacity(
      p_store_id,p_order_id,v_allocation_id,v_fulfilled
    ) c;

    IF v_quantity > v_available THEN
      RAISE EXCEPTION 'DELIVERY_QUANTITY_EXCEEDS_ELIGIBLE_DISPATCH_QUANTITY';
    END IF;
  END LOOP;

  INSERT INTO private.order_deliveries (
    order_id,store_id,partner_id,status,tracking_reference,tracking_url,
    driver_name,driver_phone,dispatch_note,estimated_delivery_at,created_by
  ) VALUES (
    p_order_id,p_store_id,p_partner_id,
    CASE WHEN p_partner_id IS NULL THEN 'planned' ELSE 'assigned' END,
    nullif(btrim(p_tracking_reference),''),nullif(btrim(p_tracking_url),''),
    nullif(btrim(p_driver_name),''),nullif(btrim(p_driver_phone),''),
    nullif(btrim(p_dispatch_note),''),p_estimated_delivery_at,v_actor
  ) RETURNING id INTO v_delivery_id;

  INSERT INTO private.order_delivery_items(delivery_id,order_id,store_id,allocation_id,quantity)
  SELECT v_delivery_id,p_order_id,p_store_id,
         (value->>'allocation_id')::uuid,(value->>'quantity')::bigint
  FROM jsonb_array_elements(p_items);

  INSERT INTO private.order_delivery_events(
    delivery_id,order_id,store_id,request_id,event_type,to_status,
    note,performed_by,metadata
  ) VALUES (
    v_delivery_id,p_order_id,p_store_id,p_request_id,'delivery_created',
    CASE WHEN p_partner_id IS NULL THEN 'planned' ELSE 'assigned' END,
    nullif(btrim(p_dispatch_note),''),v_actor,
    jsonb_build_object('payload_hash',v_hash,'item_count',v_count)
  );
  RETURN v_delivery_id;
END;
$$;

REVOKE ALL ON FUNCTION public.seller_create_order_delivery(uuid,bigint,jsonb,uuid,uuid,text,text,text,text,text,timestamptz)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_create_order_delivery(uuid,bigint,jsonb,uuid,uuid,text,text,text,text,text,timestamptz)
TO authenticated;

CREATE OR REPLACE FUNCTION public.seller_get_delivery_candidates(p_store_id uuid)
RETURNS TABLE(
  order_id bigint,
  allocation_id uuid,
  product_name text,
  fulfilled_quantity bigint,
  assigned_quantity bigint,
  available_quantity bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_store_id IS NULL OR NOT private.store_has_permission(p_store_id,'delivery.manage') THEN
    RAISE EXCEPTION 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  END IF;

  RETURN QUERY
  SELECT a.order_id,a.id,oi.product_name_snapshot,a.fulfilled_quantity,
    capacity.assigned_quantity,capacity.available_quantity
  FROM public.order_item_inventory_allocations a
  JOIN public.orders o ON o.id=a.order_id AND o.store_id=a.store_id
  JOIN public.order_items oi ON oi.id=a.order_item_id AND oi.order_id=a.order_id
  CROSS JOIN LATERAL private.delivery_allocation_dispatch_capacity(
    a.store_id,a.order_id,a.id,a.fulfilled_quantity
  ) capacity
  WHERE a.store_id=p_store_id AND o.status='completed'
    AND a.fulfilled_quantity>0 AND capacity.available_quantity>0
  ORDER BY a.order_id DESC,a.id;
END;
$$;

REVOKE ALL ON FUNCTION public.seller_get_delivery_candidates(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_get_delivery_candidates(uuid) TO authenticated;
