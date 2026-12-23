-- DRAFT ONLY — RETURN INSPECTION + INVENTORY RESTOCK
-- Generated from read-only inspection of the Khan Market Supabase schema.
-- NOT a production migration. Do not apply until disposable full-schema integration,
-- review of permission policy, and explicit production authorization.
BEGIN;

-- The composite FK below binds an inspection to the exact delivery item scope.
-- id is already unique, but PostgreSQL requires an exact unique referenced key.
ALTER TABLE private.order_delivery_items
  ADD CONSTRAINT order_delivery_items_return_scope_unique
  UNIQUE (id, delivery_id, order_id, store_id, allocation_id);

CREATE TABLE private.order_delivery_return_inspections (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL,
  order_id bigint NOT NULL,
  delivery_id uuid NOT NULL,
  delivery_item_id uuid NOT NULL,
  allocation_id uuid NOT NULL,
  good_quantity bigint NOT NULL DEFAULT 0,
  damaged_quantity bigint NOT NULL DEFAULT 0,
  lost_quantity bigint NOT NULL DEFAULT 0,
  request_id uuid NOT NULL,
  payload_hash text NOT NULL,
  inventory_movement_id uuid,
  note text,
  performed_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),

  CONSTRAINT order_delivery_return_inspections_store_fk
    FOREIGN KEY (store_id) REFERENCES public.stores(id) ON DELETE RESTRICT,
  CONSTRAINT order_delivery_return_inspections_delivery_fk
    FOREIGN KEY (delivery_id, order_id, store_id)
    REFERENCES private.order_deliveries(id, order_id, store_id) ON DELETE RESTRICT,
  CONSTRAINT order_delivery_return_inspections_item_fk
    FOREIGN KEY (delivery_item_id, delivery_id, order_id, store_id, allocation_id)
    REFERENCES private.order_delivery_items(id, delivery_id, order_id, store_id, allocation_id)
    ON DELETE RESTRICT,
  CONSTRAINT order_delivery_return_inspections_allocation_fk
    FOREIGN KEY (allocation_id, order_id, store_id)
    REFERENCES public.order_item_inventory_allocations(id, order_id, store_id)
    ON DELETE RESTRICT,
  CONSTRAINT order_delivery_return_inspections_movement_fk
    FOREIGN KEY (inventory_movement_id)
    REFERENCES public.inventory_movements(id) ON DELETE RESTRICT,
  CONSTRAINT order_delivery_return_inspections_request_unique
    UNIQUE (store_id, request_id),
  CONSTRAINT order_delivery_return_inspections_movement_unique
    UNIQUE (inventory_movement_id),
  CONSTRAINT order_delivery_return_inspections_quantities_nonnegative
    CHECK (good_quantity >= 0 AND damaged_quantity >= 0 AND lost_quantity >= 0),
  CONSTRAINT order_delivery_return_inspections_nonempty
    CHECK (good_quantity::numeric + damaged_quantity::numeric + lost_quantity::numeric > 0),
  CONSTRAINT order_delivery_return_inspections_payload_hash_check
    CHECK (payload_hash ~ '^[0-9a-f]{32}$'),
  CONSTRAINT order_delivery_return_inspections_note_length
    CHECK (note IS NULL OR pg_catalog.char_length(note) <= 1000)
);

CREATE INDEX order_delivery_return_inspections_item_time_idx
  ON private.order_delivery_return_inspections (store_id, delivery_item_id, created_at);
CREATE INDEX order_delivery_return_inspections_allocation_good_idx
  ON private.order_delivery_return_inspections (store_id, order_id, allocation_id)
  WHERE good_quantity > 0;
CREATE INDEX order_delivery_return_inspections_delivery_idx
  ON private.order_delivery_return_inspections (store_id, delivery_id, created_at DESC);

ALTER TABLE private.order_delivery_return_inspections ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.order_delivery_return_inspections
  FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER order_delivery_return_inspections_append_only
BEFORE UPDATE OR DELETE OR TRUNCATE
ON private.order_delivery_return_inspections
FOR EACH STATEMENT
EXECUTE FUNCTION private.prevent_permission_audit_mutation();

-- The first atomic release gives both capabilities only to inventory_manager.
-- Warehouse staff can record/observe handoff but cannot directly post inventory.
INSERT INTO private.store_permission_catalog(permission_key, description, is_active)
VALUES
  ('delivery.return.inspect', 'Inspect quantities and condition of physically returned delivery items', true),
  ('inventory.return.restock', 'Post verified returned units to the store inventory ledger', true)
ON CONFLICT (permission_key) DO UPDATE
SET description = EXCLUDED.description, is_active = true;

INSERT INTO private.store_role_permissions(role_name, permission_key)
VALUES
  ('inventory_manager', 'delivery.return.inspect'),
  ('inventory_manager', 'inventory.return.restock')
ON CONFLICT (role_name, permission_key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.seller_inspect_order_delivery_return(
  p_delivery_item_id uuid,
  p_request_id uuid,
  p_good_quantity bigint,
  p_damaged_quantity bigint,
  p_lost_quantity bigint,
  p_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_store_id uuid;
  v_order_id bigint;
  v_delivery_id uuid;
  v_allocation_id uuid;
  v_delivery_status text;
  v_item_quantity bigint;
  v_location_id uuid;
  v_product_id bigint;
  v_fulfilled_quantity bigint;
  v_prior_inspected numeric;
  v_requested_total numeric;
  v_new_on_hand numeric;
  v_new_blocked numeric;
  v_on_hand bigint;
  v_reserved bigint;
  v_blocked bigint;
  v_inspection_id uuid := pg_catalog.gen_random_uuid();
  v_movement_id uuid;
  v_payload_hash text;
  v_existing record;
  v_normalized_note text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;
  IF p_delivery_item_id IS NULL OR p_request_id IS NULL
     OR p_good_quantity IS NULL OR p_damaged_quantity IS NULL OR p_lost_quantity IS NULL
     OR p_good_quantity < 0 OR p_damaged_quantity < 0 OR p_lost_quantity < 0
     OR (p_good_quantity::numeric + p_damaged_quantity::numeric + p_lost_quantity::numeric) <= 0 THEN
    RAISE EXCEPTION 'INVALID_RETURN_INSPECTION_QUANTITIES' USING ERRCODE = '22023';
  END IF;
  IF pg_catalog.char_length(coalesce(p_note,'')) > 1000 THEN
    RAISE EXCEPTION 'RETURN_INSPECTION_NOTE_TOO_LONG' USING ERRCODE = '22023';
  END IF;
  v_normalized_note := NULLIF(pg_catalog.btrim(p_note), '');

  -- Resolve only the tenant/scope identifiers. They are never accepted from the caller.
  SELECT di.store_id, di.order_id, di.delivery_id, di.allocation_id
    INTO v_store_id, v_order_id, v_delivery_id, v_allocation_id
  FROM private.order_delivery_items di
  WHERE di.id = p_delivery_item_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'DELIVERY_ITEM_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.store_has_permission(v_store_id, 'delivery.return.inspect')
     OR NOT private.store_has_permission(v_store_id, 'inventory.return.restock') THEN
    RAISE EXCEPTION 'RETURN_INSPECTION_AND_RESTOCK_PERMISSION_REQUIRED'
      USING ERRCODE = '42501';
  END IF;

  v_payload_hash := pg_catalog.md5(pg_catalog.jsonb_build_object(
    'delivery_item_id', p_delivery_item_id,
    'good_quantity', p_good_quantity,
    'damaged_quantity', p_damaged_quantity,
    'lost_quantity', p_lost_quantity,
    'note', v_normalized_note
  )::text);

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      v_store_id::text || ':delivery_return_inspection:' || p_request_id::text, 0
    )
  );

  SELECT i.* INTO v_existing
  FROM private.order_delivery_return_inspections i
  WHERE i.store_id = v_store_id AND i.request_id = p_request_id;

  IF FOUND THEN
    IF v_existing.payload_hash IS DISTINCT FROM v_payload_hash
       OR v_existing.delivery_item_id IS DISTINCT FROM p_delivery_item_id THEN
      RAISE EXCEPTION 'RETURN_REQUEST_ID_PAYLOAD_MISMATCH' USING ERRCODE = '22023';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'success', true,
      'inspection_id', v_existing.id,
      'inventory_movement_id', v_existing.inventory_movement_id,
      'good_quantity', v_existing.good_quantity,
      'damaged_quantity', v_existing.damaged_quantity,
      'lost_quantity', v_existing.lost_quantity,
      'replayed', true
    );
  END IF;

  -- Lock order: delivery header -> delivery item -> allocation -> balance.
  SELECT d.status INTO v_delivery_status
  FROM private.order_deliveries d
  WHERE d.id = v_delivery_id AND d.order_id = v_order_id AND d.store_id = v_store_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'DELIVERY_SCOPE_NOT_FOUND' USING ERRCODE = 'P0002'; END IF;
  IF v_delivery_status <> 'returned' THEN
    RAISE EXCEPTION 'DELIVERY_MUST_BE_RETURNED_BEFORE_INSPECTION' USING ERRCODE = '55000';
  END IF;

  SELECT di.quantity INTO v_item_quantity
  FROM private.order_delivery_items di
  WHERE di.id = p_delivery_item_id
    AND di.delivery_id = v_delivery_id
    AND di.order_id = v_order_id
    AND di.store_id = v_store_id
    AND di.allocation_id = v_allocation_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'DELIVERY_ITEM_SCOPE_MISMATCH' USING ERRCODE = '23503'; END IF;

  SELECT a.location_id, a.product_id, a.fulfilled_quantity
    INTO v_location_id, v_product_id, v_fulfilled_quantity
  FROM public.order_item_inventory_allocations a
  WHERE a.id = v_allocation_id AND a.order_id = v_order_id AND a.store_id = v_store_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'DELIVERY_ALLOCATION_SCOPE_MISMATCH' USING ERRCODE = '23503'; END IF;

  SELECT coalesce(
    pg_catalog.sum(i.good_quantity::numeric + i.damaged_quantity::numeric + i.lost_quantity::numeric), 0
  )
  INTO v_prior_inspected
  FROM private.order_delivery_return_inspections i
  WHERE i.store_id = v_store_id AND i.delivery_item_id = p_delivery_item_id;

  v_requested_total := p_good_quantity::numeric + p_damaged_quantity::numeric + p_lost_quantity::numeric;
  IF v_prior_inspected + v_requested_total > v_item_quantity::numeric THEN
    RAISE EXCEPTION 'RETURN_INSPECTION_EXCEEDS_DELIVERY_ITEM_QUANTITY'
      USING ERRCODE = '22023';
  END IF;

  -- Lost-only returns are recorded without changing inventory or creating a zero-delta movement.
  IF p_good_quantity::numeric + p_damaged_quantity::numeric > 0 THEN
    IF EXISTS (
      SELECT 1 FROM public.inventory_movements m
      WHERE m.store_id = v_store_id AND m.request_id = p_request_id
    ) THEN
      RAISE EXCEPTION 'RETURN_REQUEST_ID_ALREADY_USED_BY_INVENTORY_MOVEMENT'
        USING ERRCODE = '22023';
    END IF;

    SELECT b.on_hand_units, b.reserved_units, b.blocked_units
      INTO v_on_hand, v_reserved, v_blocked
    FROM public.inventory_balances b
    WHERE b.store_id = v_store_id
      AND b.location_id = v_location_id
      AND b.product_id = v_product_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'RETURN_DESTINATION_INVENTORY_BALANCE_NOT_FOUND'
        USING ERRCODE = '23514';
    END IF;

    v_new_on_hand := v_on_hand::numeric + p_good_quantity::numeric + p_damaged_quantity::numeric;
    v_new_blocked := v_blocked::numeric + p_damaged_quantity::numeric;
    IF v_new_on_hand > 9223372036854775807 OR v_new_blocked > 9223372036854775807 THEN
      RAISE EXCEPTION 'RETURN_INVENTORY_STOCK_OVERFLOW' USING ERRCODE = '22003';
    END IF;
    IF v_reserved::numeric + v_new_blocked > v_new_on_hand THEN
      RAISE EXCEPTION 'RETURN_INVENTORY_ALLOCATION_INVARIANT_FAILED' USING ERRCODE = '23514';
    END IF;

    UPDATE public.inventory_balances b
    SET on_hand_units = v_new_on_hand::bigint,
        blocked_units = v_new_blocked::bigint,
        updated_at = pg_catalog.now()
    WHERE b.store_id = v_store_id
      AND b.location_id = v_location_id
      AND b.product_id = v_product_id;

    v_movement_id := pg_catalog.gen_random_uuid();
    INSERT INTO public.inventory_movements(
      id, store_id, location_id, product_id, movement_type,
      on_hand_delta, reserved_delta, blocked_delta,
      on_hand_before, on_hand_after,
      reserved_before, reserved_after,
      blocked_before, blocked_after,
      request_id, reference_type, reference_id, description, created_by
    )
    VALUES (
      v_movement_id, v_store_id, v_location_id, v_product_id, 'return',
      p_good_quantity + p_damaged_quantity, 0, p_damaged_quantity,
      v_on_hand, v_new_on_hand::bigint,
      v_reserved, v_reserved,
      v_blocked, v_new_blocked::bigint,
      p_request_id, 'delivery_return_inspection', v_inspection_id::text,
      'Return inspection: good=' || p_good_quantity::text
        || ', damaged=' || p_damaged_quantity::text
        || ', lost=' || p_lost_quantity::text,
      v_actor
    );
  END IF;

  INSERT INTO private.order_delivery_return_inspections(
    id, store_id, order_id, delivery_id, delivery_item_id, allocation_id,
    good_quantity, damaged_quantity, lost_quantity, request_id, payload_hash,
    inventory_movement_id, note, performed_by
  )
  VALUES (
    v_inspection_id, v_store_id, v_order_id, v_delivery_id, p_delivery_item_id, v_allocation_id,
    p_good_quantity, p_damaged_quantity, p_lost_quantity, p_request_id, v_payload_hash,
    v_movement_id, v_normalized_note, v_actor
  );

  RETURN pg_catalog.jsonb_build_object(
    'success', true,
    'inspection_id', v_inspection_id,
    'inventory_movement_id', v_movement_id,
    'good_quantity', p_good_quantity,
    'damaged_quantity', p_damaged_quantity,
    'lost_quantity', p_lost_quantity,
    'replayed', false
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_inspect_order_delivery_return(uuid,uuid,bigint,bigint,bigint,text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_inspect_order_delivery_return(uuid,uuid,bigint,bigint,bigint,text)
  TO authenticated;

COMMENT ON TABLE private.order_delivery_return_inspections IS
  'Append-only per-delivery-item return inspection evidence. Good/damaged/lost quantities are capped by delivered item quantity; stock posting is atomic with the return movement.';
COMMENT ON FUNCTION public.seller_inspect_order_delivery_return(uuid,uuid,bigint,bigint,bigint,text) IS
  'Atomically inspects one returned delivery item and posts only physically received good/damaged units to inventory; lost units are recorded without stock movement.';

COMMIT;
