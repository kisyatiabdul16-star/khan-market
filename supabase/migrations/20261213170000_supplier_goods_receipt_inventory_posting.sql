-- Khan Market Supplier Goods Receiving + Inventory Engine posting.
-- Draft receiving is separated from posting so warehouse counts do not change stock.
BEGIN;

ALTER TABLE private.purchase_order_items
    ADD COLUMN received_good_quantity bigint NOT NULL DEFAULT 0,
    ADD COLUMN received_damaged_quantity bigint NOT NULL DEFAULT 0,
    ADD COLUMN rejected_quantity bigint NOT NULL DEFAULT 0,
    ADD CONSTRAINT purchase_order_items_received_nonnegative
        CHECK (received_good_quantity >= 0 AND received_damaged_quantity >= 0 AND rejected_quantity >= 0),
    ADD CONSTRAINT purchase_order_items_accepted_not_over_ordered
        CHECK (received_good_quantity + received_damaged_quantity <= ordered_quantity),
    ADD CONSTRAINT purchase_order_items_store_po_id_unique
        UNIQUE (store_id, purchase_order_id, id);

CREATE TABLE private.supplier_goods_receipts (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE CASCADE,
    purchase_order_id uuid NOT NULL,
    location_id uuid NOT NULL,
    receipt_number text NOT NULL,
    status text NOT NULL DEFAULT 'draft',
    request_id uuid NOT NULL,
    request_payload jsonb NOT NULL,
    receipt_reference text,
    notes text,
    received_by uuid NOT NULL REFERENCES auth.users(id),
    received_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    posted_by uuid REFERENCES auth.users(id),
    posted_at timestamptz,
    post_request_id uuid,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT supplier_goods_receipts_status_check CHECK (status IN ('draft','posted')),
    CONSTRAINT supplier_goods_receipts_reference_length CHECK (receipt_reference IS NULL OR pg_catalog.char_length(receipt_reference) <= 120),
    CONSTRAINT supplier_goods_receipts_notes_length CHECK (notes IS NULL OR pg_catalog.char_length(notes) <= 2000),
    CONSTRAINT supplier_goods_receipts_store_id_id_unique UNIQUE (store_id, id),
    CONSTRAINT supplier_goods_receipts_number_unique UNIQUE (store_id, receipt_number),
    CONSTRAINT supplier_goods_receipts_request_unique UNIQUE (store_id, request_id),
    CONSTRAINT supplier_goods_receipts_post_request_unique UNIQUE (store_id, post_request_id),
    CONSTRAINT supplier_goods_receipts_po_fk FOREIGN KEY (store_id, purchase_order_id)
        REFERENCES private.purchase_orders(store_id, id),
    CONSTRAINT supplier_goods_receipts_location_fk FOREIGN KEY (store_id, location_id)
        REFERENCES public.inventory_locations(store_id, id)
);

CREATE TABLE private.supplier_goods_receipt_items (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    store_id uuid NOT NULL,
    receipt_id uuid NOT NULL,
    purchase_order_id uuid NOT NULL,
    purchase_order_item_id uuid NOT NULL,
    product_id bigint NOT NULL,
    product_name_snapshot text NOT NULL,
    unit_snapshot text NOT NULL,
    received_quantity bigint NOT NULL,
    accepted_good_quantity bigint NOT NULL,
    accepted_damaged_quantity bigint NOT NULL,
    rejected_quantity bigint NOT NULL,
    damage_reason text,
    rejection_reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT supplier_goods_receipt_items_quantities_check CHECK (
        received_quantity > 0
        AND accepted_good_quantity >= 0
        AND accepted_damaged_quantity >= 0
        AND rejected_quantity >= 0
        AND received_quantity = accepted_good_quantity + accepted_damaged_quantity + rejected_quantity
    ),
    CONSTRAINT supplier_goods_receipt_items_reason_check CHECK (
        (accepted_damaged_quantity = 0 OR NULLIF(pg_catalog.btrim(damage_reason), '') IS NOT NULL)
        AND (rejected_quantity = 0 OR NULLIF(pg_catalog.btrim(rejection_reason), '') IS NOT NULL)
    ),
    CONSTRAINT supplier_goods_receipt_items_store_id_id_unique UNIQUE (store_id, id),
    CONSTRAINT supplier_goods_receipt_items_line_unique UNIQUE (store_id, receipt_id, purchase_order_item_id),
    CONSTRAINT supplier_goods_receipt_items_receipt_fk FOREIGN KEY (store_id, receipt_id)
        REFERENCES private.supplier_goods_receipts(store_id, id) ON DELETE CASCADE,
    CONSTRAINT supplier_goods_receipt_items_po_line_fk FOREIGN KEY (store_id, purchase_order_id, purchase_order_item_id)
        REFERENCES private.purchase_order_items(store_id, purchase_order_id, id),
    CONSTRAINT supplier_goods_receipt_items_product_fk FOREIGN KEY (store_id, product_id)
        REFERENCES public.products(store_id, id)
);

CREATE INDEX supplier_goods_receipts_store_status_idx
    ON private.supplier_goods_receipts(store_id, status, received_at DESC);
CREATE UNIQUE INDEX supplier_goods_receipts_one_draft_per_po_idx
    ON private.supplier_goods_receipts(store_id, purchase_order_id)
    WHERE status = 'draft';
CREATE INDEX supplier_goods_receipt_items_receipt_idx
    ON private.supplier_goods_receipt_items(store_id, receipt_id);
CREATE INDEX supplier_goods_receipt_items_po_line_idx
    ON private.supplier_goods_receipt_items(store_id, purchase_order_id, purchase_order_item_id);

ALTER TABLE private.supplier_goods_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.supplier_goods_receipt_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.supplier_goods_receipts, private.supplier_goods_receipt_items
    FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.store_permission_catalog(permission_key, description, is_active)
VALUES
    ('goods_receipt.view', 'View supplier goods receipt records and inspection details', true),
    ('goods_receipt.receive', 'Record physical supplier delivery counts and condition', true),
    ('goods_receipt.post', 'Post accepted supplier goods into authoritative inventory', true)
ON CONFLICT (permission_key) DO UPDATE
SET description = EXCLUDED.description, is_active = true;

INSERT INTO private.store_role_permissions(role_name, permission_key)
VALUES
    ('inventory_manager', 'goods_receipt.view'),
    ('inventory_manager', 'goods_receipt.receive'),
    ('inventory_manager', 'goods_receipt.post'),
    ('warehouse_staff', 'goods_receipt.view'),
    ('warehouse_staff', 'goods_receipt.receive'),
    ('auditor', 'goods_receipt.view')
ON CONFLICT (role_name, permission_key) DO NOTHING;

CREATE OR REPLACE FUNCTION private.reject_posted_supplier_goods_receipt_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
    v_status text;
BEGIN
    IF TG_TABLE_NAME = 'supplier_goods_receipts' THEN
        IF OLD.status = 'posted' THEN
            RAISE EXCEPTION 'POSTED_SUPPLIER_GOODS_RECEIPT_IMMUTABLE';
        END IF;
        IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        SELECT r.status INTO v_status
        FROM private.supplier_goods_receipts r
        WHERE r.store_id = NEW.store_id AND r.id = NEW.receipt_id;
        IF v_status = 'posted' THEN
            RAISE EXCEPTION 'POSTED_SUPPLIER_GOODS_RECEIPT_IMMUTABLE';
        END IF;
        RETURN NEW;
    END IF;

    SELECT r.status INTO v_status
    FROM private.supplier_goods_receipts r
    WHERE r.store_id = OLD.store_id AND r.id = OLD.receipt_id;
    IF v_status = 'posted' THEN
        RAISE EXCEPTION 'POSTED_SUPPLIER_GOODS_RECEIPT_IMMUTABLE';
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER supplier_goods_receipts_immutable_after_post
BEFORE UPDATE OR DELETE ON private.supplier_goods_receipts
FOR EACH ROW EXECUTE FUNCTION private.reject_posted_supplier_goods_receipt_mutation();

CREATE TRIGGER supplier_goods_receipt_items_immutable_after_post
BEFORE INSERT OR UPDATE OR DELETE ON private.supplier_goods_receipt_items
FOR EACH ROW EXECUTE FUNCTION private.reject_posted_supplier_goods_receipt_mutation();

CREATE OR REPLACE FUNCTION public.seller_record_supplier_goods_receipt(
    p_purchase_order_id uuid,
    p_location_id uuid,
    p_request_id uuid,
    p_items jsonb,
    p_receipt_reference text,
    p_notes text
)
RETURNS TABLE(receipt_id uuid, receipt_number text, receipt_status text, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_store_id uuid;
    v_po_status text;
    v_location_active boolean;
    v_item jsonb;
    v_normalized jsonb;
    v_line_id uuid;
    v_received bigint;
    v_good bigint;
    v_damaged bigint;
    v_rejected bigint;
    v_damage_reason text;
    v_rejection_reason text;
    v_product_id bigint;
    v_product_name text;
    v_unit text;
    v_ordered bigint;
    v_prior_good bigint;
    v_prior_damaged bigint;
    v_existing private.supplier_goods_receipts%ROWTYPE;
    v_id uuid;
    v_number text;
    v_reference text := NULLIF(pg_catalog.btrim(p_receipt_reference), '');
    v_notes text := NULLIF(pg_catalog.btrim(p_notes), '');
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_purchase_order_id IS NULL OR p_location_id IS NULL OR p_request_id IS NULL
       OR p_items IS NULL OR pg_catalog.jsonb_typeof(p_items) <> 'array'
       OR pg_catalog.jsonb_array_length(p_items) = 0
       OR pg_catalog.jsonb_array_length(p_items) > 100 THEN
        RAISE EXCEPTION 'INVALID_SUPPLIER_RECEIPT_PARAMETERS';
    END IF;
    IF pg_catalog.char_length(COALESCE(v_reference,'')) > 120
       OR pg_catalog.char_length(COALESCE(v_notes,'')) > 2000 THEN
        RAISE EXCEPTION 'SUPPLIER_RECEIPT_TEXT_TOO_LONG';
    END IF;

    -- Validate and canonicalize the payload before using it as an idempotency fingerprint.
    FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_items) AS e(value)
    LOOP
        IF pg_catalog.jsonb_typeof(v_item) <> 'object'
           OR pg_catalog.jsonb_typeof(v_item->'purchase_order_item_id') IS DISTINCT FROM 'string'
           OR (v_item->>'purchase_order_item_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
           OR pg_catalog.jsonb_typeof(v_item->'received_quantity') IS DISTINCT FROM 'number'
           OR pg_catalog.jsonb_typeof(v_item->'accepted_good_quantity') IS DISTINCT FROM 'number'
           OR pg_catalog.jsonb_typeof(v_item->'accepted_damaged_quantity') IS DISTINCT FROM 'number'
           OR pg_catalog.jsonb_typeof(v_item->'rejected_quantity') IS DISTINCT FROM 'number'
           OR (v_item->>'received_quantity') !~ '^[1-9][0-9]*$'
           OR (v_item->>'accepted_good_quantity') !~ '^(0|[1-9][0-9]*)$'
           OR (v_item->>'accepted_damaged_quantity') !~ '^(0|[1-9][0-9]*)$'
           OR (v_item->>'rejected_quantity') !~ '^(0|[1-9][0-9]*)$' THEN
            RAISE EXCEPTION 'INVALID_SUPPLIER_RECEIPT_ITEM_FORMAT';
        END IF;
        IF (v_item->>'received_quantity')::numeric > 9223372036854775807
           OR (v_item->>'accepted_good_quantity')::numeric > 9223372036854775807
           OR (v_item->>'accepted_damaged_quantity')::numeric > 9223372036854775807
           OR (v_item->>'rejected_quantity')::numeric > 9223372036854775807 THEN
            RAISE EXCEPTION 'SUPPLIER_RECEIPT_QUANTITY_OVERFLOW';
        END IF;
        IF (v_item->>'received_quantity')::numeric <>
           (v_item->>'accepted_good_quantity')::numeric
           + (v_item->>'accepted_damaged_quantity')::numeric
           + (v_item->>'rejected_quantity')::numeric THEN
            RAISE EXCEPTION 'SUPPLIER_RECEIPT_QUANTITY_TOTAL_MISMATCH';
        END IF;
        IF (v_item->>'accepted_damaged_quantity')::bigint > 0
           AND NULLIF(pg_catalog.btrim(v_item->>'damage_reason'),'') IS NULL THEN
            RAISE EXCEPTION 'DAMAGE_REASON_REQUIRED';
        END IF;
        IF (v_item->>'rejected_quantity')::bigint > 0
           AND NULLIF(pg_catalog.btrim(v_item->>'rejection_reason'),'') IS NULL THEN
            RAISE EXCEPTION 'REJECTION_REASON_REQUIRED';
        END IF;
    END LOOP;

    IF (SELECT pg_catalog.count(*) FROM pg_catalog.jsonb_array_elements(p_items))
       <> (SELECT pg_catalog.count(DISTINCT (e.value->>'purchase_order_item_id')::uuid)
           FROM pg_catalog.jsonb_array_elements(p_items) AS e(value)) THEN
        RAISE EXCEPTION 'DUPLICATE_PURCHASE_ORDER_LINE_IN_RECEIPT';
    END IF;

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
            'purchase_order_item_id', (e.value->>'purchase_order_item_id')::uuid,
            'received_quantity', (e.value->>'received_quantity')::bigint,
            'accepted_good_quantity', (e.value->>'accepted_good_quantity')::bigint,
            'accepted_damaged_quantity', (e.value->>'accepted_damaged_quantity')::bigint,
            'rejected_quantity', (e.value->>'rejected_quantity')::bigint,
            'damage_reason', NULLIF(pg_catalog.btrim(e.value->>'damage_reason'),''),
            'rejection_reason', NULLIF(pg_catalog.btrim(e.value->>'rejection_reason'),'')
        ) ORDER BY (e.value->>'purchase_order_item_id')::uuid
    ) INTO v_normalized
    FROM pg_catalog.jsonb_array_elements(p_items) AS e(value);

    SELECT po.store_id, po.status INTO v_store_id, v_po_status
    FROM private.purchase_orders po
    WHERE po.id = p_purchase_order_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'goods_receipt.receive') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_store_id::text || ':' || p_request_id::text, 0)
    );

    SELECT r.* INTO v_existing
    FROM private.supplier_goods_receipts r
    WHERE r.store_id = v_store_id AND r.request_id = p_request_id
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.purchase_order_id IS DISTINCT FROM p_purchase_order_id
           OR v_existing.location_id IS DISTINCT FROM p_location_id
           OR v_existing.request_payload IS DISTINCT FROM v_normalized
           OR v_existing.receipt_reference IS DISTINCT FROM v_reference
           OR v_existing.notes IS DISTINCT FROM v_notes THEN
            RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD';
        END IF;
        RETURN QUERY SELECT v_existing.id, v_existing.receipt_number, v_existing.status, true;
        RETURN;
    END IF;

    IF v_po_status NOT IN ('approved','partially_received') THEN
        RAISE EXCEPTION 'PURCHASE_ORDER_NOT_READY_FOR_RECEIVING';
    END IF;

    SELECT l.is_active INTO v_location_active
    FROM public.inventory_locations l
    WHERE l.store_id = v_store_id AND l.id = p_location_id
    FOR SHARE;
    IF NOT FOUND OR v_location_active IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'DESTINATION_LOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.supplier_goods_receipts r
        WHERE r.store_id = v_store_id
          AND r.purchase_order_id = p_purchase_order_id
          AND r.status = 'draft'
    ) THEN
        RAISE EXCEPTION 'SUPPLIER_RECEIPT_DRAFT_ALREADY_EXISTS';
    END IF;

    -- Lock PO lines in product order and prevent accepted quantity from exceeding the ordered amount.
    FOR v_item IN
        SELECT e.value FROM pg_catalog.jsonb_array_elements(v_normalized) AS e(value)
        ORDER BY (e.value->>'purchase_order_item_id')::uuid
    LOOP
        v_line_id := (v_item->>'purchase_order_item_id')::uuid;
        v_good := (v_item->>'accepted_good_quantity')::bigint;
        v_damaged := (v_item->>'accepted_damaged_quantity')::bigint;

        SELECT i.product_id, i.product_name_snapshot, i.unit_snapshot,
               i.ordered_quantity, i.received_good_quantity, i.received_damaged_quantity
        INTO v_product_id, v_product_name, v_unit, v_ordered, v_prior_good, v_prior_damaged
        FROM private.purchase_order_items i
        WHERE i.store_id = v_store_id
          AND i.purchase_order_id = p_purchase_order_id
          AND i.id = v_line_id
        FOR UPDATE;
        IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_LINE_NOT_FOUND'; END IF;
        IF v_prior_good::numeric + v_prior_damaged::numeric + v_good::numeric + v_damaged::numeric
           > v_ordered::numeric THEN
            RAISE EXCEPTION 'SUPPLIER_RECEIPT_EXCEEDS_REMAINING_ORDER_QUANTITY';
        END IF;
    END LOOP;

    v_id := pg_catalog.gen_random_uuid();
    v_number := 'GRN-' || pg_catalog.upper(pg_catalog.substr(pg_catalog.replace(v_id::text,'-',''),1,12));

    INSERT INTO private.supplier_goods_receipts(
        id, store_id, purchase_order_id, location_id, receipt_number,
        request_id, request_payload, receipt_reference, notes, received_by
    )
    VALUES (
        v_id, v_store_id, p_purchase_order_id, p_location_id, v_number,
        p_request_id, v_normalized, v_reference, v_notes, v_user_id
    );

    FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(v_normalized) AS e(value)
    LOOP
        v_line_id := (v_item->>'purchase_order_item_id')::uuid;
        SELECT i.product_id, i.product_name_snapshot, i.unit_snapshot
        INTO v_product_id, v_product_name, v_unit
        FROM private.purchase_order_items i
        WHERE i.store_id = v_store_id
          AND i.purchase_order_id = p_purchase_order_id
          AND i.id = v_line_id;

        INSERT INTO private.supplier_goods_receipt_items(
            store_id, receipt_id, purchase_order_id, purchase_order_item_id,
            product_id, product_name_snapshot, unit_snapshot,
            received_quantity, accepted_good_quantity, accepted_damaged_quantity,
            rejected_quantity, damage_reason, rejection_reason
        )
        VALUES (
            v_store_id, v_id, p_purchase_order_id, v_line_id,
            v_product_id, v_product_name, v_unit,
            (v_item->>'received_quantity')::bigint,
            (v_item->>'accepted_good_quantity')::bigint,
            (v_item->>'accepted_damaged_quantity')::bigint,
            (v_item->>'rejected_quantity')::bigint,
            v_item->>'damage_reason', v_item->>'rejection_reason'
        );
    END LOOP;

    RETURN QUERY SELECT v_id, v_number, 'draft'::text, false;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_post_supplier_goods_receipt(
    p_receipt_id uuid,
    p_request_id uuid
)
RETURNS TABLE(receipt_id uuid, receipt_status text, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_store_id uuid;
    v_po_id uuid;
    v_location_id uuid;
    v_status text;
    v_po_status text;
    v_existing_post uuid;
    v_item record;
    v_on_hand bigint;
    v_reserved bigint;
    v_blocked bigint;
    v_accepted bigint;
    v_new_on_hand numeric;
    v_new_blocked numeric;
    v_all_received boolean;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_receipt_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'INVALID_RECEIPT_POST_PARAMETERS';
    END IF;

    -- Read the source identifiers without a row lock, then lock PO before receipt.
    -- This keeps lock ordering consistent with receipt creation and avoids deadlocks.
    SELECT r.store_id, r.purchase_order_id, r.location_id
    INTO v_store_id, v_po_id, v_location_id
    FROM private.supplier_goods_receipts r
    WHERE r.id = p_receipt_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'SUPPLIER_GOODS_RECEIPT_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'goods_receipt.post') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_store_id::text || ':goods_receipt_post:' || p_request_id::text, 0)
    );

    SELECT po.status INTO v_po_status
    FROM private.purchase_orders po
    WHERE po.id = v_po_id AND po.store_id = v_store_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;

    SELECT r.status INTO v_status
    FROM private.supplier_goods_receipts r
    WHERE r.id = p_receipt_id AND r.store_id = v_store_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'SUPPLIER_GOODS_RECEIPT_NOT_FOUND'; END IF;

    SELECT r.id INTO v_existing_post
    FROM private.supplier_goods_receipts r
    WHERE r.store_id = v_store_id AND r.post_request_id = p_request_id
    FOR UPDATE;
    IF FOUND AND v_existing_post <> p_receipt_id THEN
        RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_RECEIPT';
    END IF;
    IF v_status = 'posted' THEN
        IF EXISTS (
            SELECT 1 FROM private.supplier_goods_receipts r
            WHERE r.id = p_receipt_id AND r.store_id = v_store_id
              AND r.post_request_id = p_request_id
        ) THEN
            RETURN QUERY SELECT p_receipt_id, 'posted'::text, true;
            RETURN;
        END IF;
        RAISE EXCEPTION 'SUPPLIER_GOODS_RECEIPT_ALREADY_POSTED';
    END IF;
    IF v_po_status NOT IN ('approved','partially_received') THEN
        RAISE EXCEPTION 'PURCHASE_ORDER_NOT_READY_FOR_RECEIPT_POSTING';
    END IF;

    FOR v_item IN
        SELECT ri.*, i.ordered_quantity, i.received_good_quantity AS prior_good,
               i.received_damaged_quantity AS prior_damaged
        FROM private.supplier_goods_receipt_items ri
        JOIN private.purchase_order_items i
          ON i.store_id = ri.store_id
         AND i.purchase_order_id = ri.purchase_order_id
         AND i.id = ri.purchase_order_item_id
        WHERE ri.store_id = v_store_id
          AND ri.receipt_id = p_receipt_id
        ORDER BY ri.product_id, ri.purchase_order_item_id
    LOOP
        PERFORM 1
        FROM private.purchase_order_items i
        WHERE i.store_id = v_store_id
          AND i.purchase_order_id = v_po_id
          AND i.id = v_item.purchase_order_item_id
        FOR UPDATE;

        IF v_item.prior_good::numeric + v_item.prior_damaged::numeric
           + v_item.accepted_good_quantity::numeric + v_item.accepted_damaged_quantity::numeric
           > v_item.ordered_quantity::numeric THEN
            RAISE EXCEPTION 'SUPPLIER_RECEIPT_EXCEEDS_REMAINING_ORDER_QUANTITY';
        END IF;

        INSERT INTO public.inventory_balances(
            store_id, location_id, product_id, on_hand_units, reserved_units, blocked_units
        )
        VALUES (v_store_id, v_location_id, v_item.product_id, 0, 0, 0)
        ON CONFLICT (location_id, product_id) DO NOTHING;

        SELECT b.on_hand_units, b.reserved_units, b.blocked_units
        INTO v_on_hand, v_reserved, v_blocked
        FROM public.inventory_balances b
        WHERE b.store_id = v_store_id
          AND b.location_id = v_location_id
          AND b.product_id = v_item.product_id
        FOR UPDATE;
        IF NOT FOUND THEN RAISE EXCEPTION 'DESTINATION_INVENTORY_BALANCE_NOT_FOUND'; END IF;

        v_accepted := v_item.accepted_good_quantity + v_item.accepted_damaged_quantity;
        v_new_on_hand := v_on_hand::numeric + v_accepted::numeric;
        v_new_blocked := v_blocked::numeric + v_item.accepted_damaged_quantity::numeric;
        IF v_new_on_hand > 9223372036854775807 OR v_new_blocked > 9223372036854775807 THEN
            RAISE EXCEPTION 'SUPPLIER_RECEIPT_STOCK_OVERFLOW';
        END IF;
        IF v_reserved::numeric + v_new_blocked > v_new_on_hand THEN
            RAISE EXCEPTION 'INVALID_DESTINATION_STOCK_ALLOCATION';
        END IF;

        IF v_accepted > 0 THEN
            UPDATE public.inventory_balances
            SET on_hand_units = v_new_on_hand::bigint,
                blocked_units = v_new_blocked::bigint,
                updated_at = pg_catalog.now()
            WHERE store_id = v_store_id
              AND location_id = v_location_id
              AND product_id = v_item.product_id;

            INSERT INTO public.inventory_movements(
                store_id, location_id, product_id, movement_type,
                on_hand_delta, reserved_delta, blocked_delta,
                on_hand_before, on_hand_after,
                reserved_before, reserved_after,
                blocked_before, blocked_after,
                request_id, reference_type, reference_id, description, created_by
            )
            VALUES (
                v_store_id, v_location_id, v_item.product_id, 'receipt',
                v_accepted, 0, 0,
                v_on_hand, v_on_hand + v_accepted,
                v_reserved, v_reserved,
                v_blocked, v_blocked,
                pg_catalog.gen_random_uuid(), 'supplier_goods_receipt', p_receipt_id::text,
                'Accepted goods received from supplier', v_user_id
            );

            IF v_item.accepted_damaged_quantity > 0 THEN
                INSERT INTO public.inventory_movements(
                    store_id, location_id, product_id, movement_type,
                    on_hand_delta, reserved_delta, blocked_delta,
                    on_hand_before, on_hand_after,
                    reserved_before, reserved_after,
                    blocked_before, blocked_after,
                    request_id, reference_type, reference_id, description, created_by
                )
                VALUES (
                    v_store_id, v_location_id, v_item.product_id, 'damage',
                    0, 0, v_item.accepted_damaged_quantity,
                    v_on_hand + v_accepted, v_on_hand + v_accepted,
                    v_reserved, v_reserved,
                    v_blocked, v_new_blocked::bigint,
                    pg_catalog.gen_random_uuid(), 'supplier_goods_receipt', p_receipt_id::text,
                    'Supplier goods accepted as damaged and blocked', v_user_id
                );
            END IF;
        END IF;

        UPDATE private.purchase_order_items
        SET received_good_quantity = received_good_quantity + v_item.accepted_good_quantity,
            received_damaged_quantity = received_damaged_quantity + v_item.accepted_damaged_quantity,
            rejected_quantity = rejected_quantity + v_item.rejected_quantity
        WHERE store_id = v_store_id
          AND purchase_order_id = v_po_id
          AND id = v_item.purchase_order_item_id;
    END LOOP;

    SELECT NOT EXISTS (
        SELECT 1 FROM private.purchase_order_items i
        WHERE i.store_id = v_store_id
          AND i.purchase_order_id = v_po_id
          AND i.received_good_quantity + i.received_damaged_quantity < i.ordered_quantity
    ) INTO v_all_received;

    UPDATE private.purchase_orders
    SET status = CASE
            WHEN v_all_received THEN 'received'
            WHEN EXISTS (
                SELECT 1 FROM private.purchase_order_items i
                WHERE i.store_id = v_store_id AND i.purchase_order_id = v_po_id
                  AND (i.received_good_quantity + i.received_damaged_quantity) > 0
            ) THEN 'partially_received'
            ELSE 'approved'
        END,
        updated_by = v_user_id,
        updated_at = pg_catalog.now()
    WHERE id = v_po_id AND store_id = v_store_id;

    UPDATE private.supplier_goods_receipts
    SET status = 'posted',
        posted_by = v_user_id,
        posted_at = pg_catalog.now(),
        post_request_id = p_request_id
    WHERE id = p_receipt_id AND store_id = v_store_id;

    RETURN QUERY SELECT p_receipt_id, 'posted'::text, false;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_list_supplier_goods_receipts(p_store_id uuid)
RETURNS TABLE(
    receipt_id uuid,
    receipt_number text,
    receipt_status text,
    order_number text,
    supplier_name text,
    location_name text,
    item_count bigint,
    received_at timestamptz,
    posted_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_store_id IS NULL OR NOT private.store_has_permission(p_store_id, 'goods_receipt.view') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;
    RETURN QUERY
    SELECT r.id, r.receipt_number, r.status, po.order_number,
           s.supplier_name, l.location_name,
           COUNT(ri.id), r.received_at, r.posted_at
    FROM private.supplier_goods_receipts r
    JOIN private.purchase_orders po
      ON po.store_id = r.store_id AND po.id = r.purchase_order_id
    JOIN private.store_suppliers s
      ON s.store_id = po.store_id AND s.id = po.supplier_id
    JOIN public.inventory_locations l
      ON l.store_id = r.store_id AND l.id = r.location_id
    LEFT JOIN private.supplier_goods_receipt_items ri
      ON ri.store_id = r.store_id AND ri.receipt_id = r.id
    WHERE r.store_id = p_store_id
    GROUP BY r.id, r.receipt_number, r.status, po.order_number,
             s.supplier_name, l.location_name, r.received_at, r.posted_at
    ORDER BY r.received_at DESC;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_record_supplier_goods_receipt(uuid,uuid,uuid,jsonb,text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_post_supplier_goods_receipt(uuid,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_list_supplier_goods_receipts(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.seller_record_supplier_goods_receipt(uuid,uuid,uuid,jsonb,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_post_supplier_goods_receipt(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_list_supplier_goods_receipts(uuid) TO authenticated;

COMMENT ON TABLE private.supplier_goods_receipts IS
    'Supplier receiving inspection records. Draft records do not change stock; posting is a separate privileged command.';
COMMENT ON TABLE private.supplier_goods_receipt_items IS
    'Supplier receipt line inspection snapshots. Posted receipt lines are immutable.';

COMMIT;
