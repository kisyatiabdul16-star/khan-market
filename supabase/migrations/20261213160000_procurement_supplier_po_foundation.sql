-- Khan Market Procurement Foundation
-- Private supplier book + purchase-order draft/approval lifecycle.
-- Documentation/migration PR only: this file is not applied to production by this commit.

BEGIN;

CREATE TABLE private.store_suppliers (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE CASCADE,
    supplier_name text NOT NULL,
    phone text,
    whatsapp_phone text,
    email text,
    notes text,
    is_active boolean NOT NULL DEFAULT true,
    request_id uuid NOT NULL,
    created_by uuid NOT NULL REFERENCES auth.users(id),
    updated_by uuid NOT NULL REFERENCES auth.users(id),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT store_suppliers_name_not_empty CHECK (pg_catalog.length(pg_catalog.btrim(supplier_name)) > 0),
    CONSTRAINT store_suppliers_name_length CHECK (pg_catalog.char_length(supplier_name) <= 160),
    CONSTRAINT store_suppliers_phone_length CHECK (phone IS NULL OR pg_catalog.char_length(phone) <= 40),
    CONSTRAINT store_suppliers_whatsapp_length CHECK (whatsapp_phone IS NULL OR pg_catalog.char_length(whatsapp_phone) <= 40),
    CONSTRAINT store_suppliers_email_length CHECK (email IS NULL OR pg_catalog.char_length(email) <= 254),
    CONSTRAINT store_suppliers_notes_length CHECK (notes IS NULL OR pg_catalog.char_length(notes) <= 2000),
    CONSTRAINT store_suppliers_store_id_id_unique UNIQUE (store_id, id),
    CONSTRAINT store_suppliers_request_unique UNIQUE (store_id, request_id)
);

CREATE TABLE private.purchase_orders (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE CASCADE,
    supplier_id uuid NOT NULL,
    order_number text NOT NULL,
    status text NOT NULL DEFAULT 'draft',
    currency text NOT NULL DEFAULT 'TZS',
    notes text,
    request_id uuid NOT NULL,
    created_by uuid NOT NULL REFERENCES auth.users(id),
    updated_by uuid NOT NULL REFERENCES auth.users(id),
    approved_by uuid REFERENCES auth.users(id),
    submitted_at timestamptz,
    approved_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT purchase_orders_status_check CHECK (status IN ('draft','submitted','approved','rejected','cancelled','partially_received','received')),
    CONSTRAINT purchase_orders_currency_check CHECK (currency ~ '^[A-Z]{3}$'),
    CONSTRAINT purchase_orders_notes_length CHECK (notes IS NULL OR pg_catalog.char_length(notes) <= 2000),
    CONSTRAINT purchase_orders_store_id_id_unique UNIQUE (store_id, id),
    CONSTRAINT purchase_orders_number_unique UNIQUE (store_id, order_number),
    CONSTRAINT purchase_orders_request_unique UNIQUE (store_id, request_id),
    CONSTRAINT purchase_orders_supplier_fk FOREIGN KEY (store_id, supplier_id)
        REFERENCES private.store_suppliers(store_id, id)
);

CREATE TABLE private.purchase_order_items (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    store_id uuid NOT NULL,
    purchase_order_id uuid NOT NULL,
    product_id bigint NOT NULL,
    product_name_snapshot text NOT NULL,
    unit_snapshot text NOT NULL DEFAULT 'unit',
    ordered_quantity bigint NOT NULL,
    unit_price numeric(20,4) NOT NULL,
    line_total numeric(24,4) GENERATED ALWAYS AS (ordered_quantity::numeric * unit_price) STORED,
    request_id uuid NOT NULL,
    created_by uuid NOT NULL REFERENCES auth.users(id),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT purchase_order_items_quantity_check CHECK (ordered_quantity > 0),
    CONSTRAINT purchase_order_items_price_check CHECK (unit_price >= 0),
    CONSTRAINT purchase_order_items_product_name_check CHECK (pg_catalog.length(pg_catalog.btrim(product_name_snapshot)) > 0),
    CONSTRAINT purchase_order_items_unit_check CHECK (pg_catalog.length(pg_catalog.btrim(unit_snapshot)) BETWEEN 1 AND 40),
    CONSTRAINT purchase_order_items_store_id_id_unique UNIQUE (store_id, id),
    CONSTRAINT purchase_order_items_product_unique UNIQUE (store_id, purchase_order_id, product_id),
    CONSTRAINT purchase_order_items_request_unique UNIQUE (store_id, request_id),
    CONSTRAINT purchase_order_items_order_fk FOREIGN KEY (store_id, purchase_order_id)
        REFERENCES private.purchase_orders(store_id, id) ON DELETE CASCADE,
    CONSTRAINT purchase_order_items_product_fk FOREIGN KEY (store_id, product_id)
        REFERENCES public.products(store_id, id)
);

CREATE INDEX store_suppliers_store_active_idx
    ON private.store_suppliers(store_id, is_active, supplier_name);
CREATE INDEX purchase_orders_store_status_created_idx
    ON private.purchase_orders(store_id, status, created_at DESC);
CREATE INDEX purchase_order_items_order_idx
    ON private.purchase_order_items(store_id, purchase_order_id);

ALTER TABLE private.store_suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.purchase_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.purchase_order_items ENABLE ROW LEVEL SECURITY;

-- Private schema records are accessed only through permission-checked RPCs.
REVOKE ALL ON TABLE private.store_suppliers, private.purchase_orders, private.purchase_order_items
    FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.store_permission_catalog(permission_key, description, is_active)
VALUES
    ('procurement.view', 'View the store private supplier book and purchase orders', true),
    ('procurement.manage', 'Create and manage private suppliers and purchase order drafts', true),
    ('procurement.approve', 'Approve submitted purchase orders', true)
ON CONFLICT (permission_key) DO UPDATE
SET description = EXCLUDED.description,
    is_active = true;

INSERT INTO private.store_role_permissions(role_name, permission_key)
VALUES
    ('inventory_manager', 'procurement.view'),
    ('inventory_manager', 'procurement.manage'),
    ('inventory_manager', 'procurement.approve'),
    ('warehouse_staff', 'procurement.view'),
    ('auditor', 'procurement.view')
ON CONFLICT (role_name, permission_key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.seller_create_supplier(
    p_store_id uuid,
    p_request_id uuid,
    p_supplier_name text,
    p_phone text,
    p_whatsapp_phone text,
    p_email text,
    p_notes text
)
RETURNS TABLE(supplier_id uuid, supplier_name text, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_name text := NULLIF(pg_catalog.btrim(p_supplier_name), '');
    v_phone text := NULLIF(pg_catalog.btrim(p_phone), '');
    v_whatsapp text := NULLIF(pg_catalog.btrim(p_whatsapp_phone), '');
    v_email text := NULLIF(pg_catalog.btrim(p_email), '');
    v_notes text := NULLIF(pg_catalog.btrim(p_notes), '');
    v_existing private.store_suppliers%ROWTYPE;
    v_id uuid;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_store_id IS NULL OR p_request_id IS NULL OR v_name IS NULL THEN
        RAISE EXCEPTION 'INVALID_SUPPLIER_PARAMETERS';
    END IF;
    IF pg_catalog.char_length(v_name) > 160
       OR pg_catalog.char_length(COALESCE(v_phone,'')) > 40
       OR pg_catalog.char_length(COALESCE(v_whatsapp,'')) > 40
       OR pg_catalog.char_length(COALESCE(v_email,'')) > 254
       OR pg_catalog.char_length(COALESCE(v_notes,'')) > 2000 THEN
        RAISE EXCEPTION 'SUPPLIER_FIELD_TOO_LONG';
    END IF;
    IF NOT private.store_has_permission(p_store_id, 'procurement.manage') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_store_id::text || ':' || p_request_id::text, 0)
    );

    SELECT s.* INTO v_existing
    FROM private.store_suppliers s
    WHERE s.store_id = p_store_id AND s.request_id = p_request_id
    FOR UPDATE;

    IF FOUND THEN
        IF v_existing.supplier_name IS DISTINCT FROM v_name
           OR v_existing.phone IS DISTINCT FROM v_phone
           OR v_existing.whatsapp_phone IS DISTINCT FROM v_whatsapp
           OR v_existing.email IS DISTINCT FROM v_email
           OR v_existing.notes IS DISTINCT FROM v_notes THEN
            RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD';
        END IF;
        RETURN QUERY SELECT v_existing.id, v_existing.supplier_name, true;
        RETURN;
    END IF;

    INSERT INTO private.store_suppliers(
        store_id, supplier_name, phone, whatsapp_phone, email, notes,
        request_id, created_by, updated_by
    )
    VALUES (
        p_store_id, v_name, v_phone, v_whatsapp, v_email, v_notes,
        p_request_id, v_user_id, v_user_id
    )
    RETURNING id INTO v_id;

    RETURN QUERY SELECT v_id, v_name, false;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_list_suppliers(p_store_id uuid)
RETURNS TABLE(
    supplier_id uuid,
    supplier_name text,
    phone text,
    whatsapp_phone text,
    email text,
    notes text,
    is_active boolean,
    created_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_store_id IS NULL OR NOT private.store_has_permission(p_store_id, 'procurement.view') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;
    RETURN QUERY
    SELECT s.id, s.supplier_name, s.phone, s.whatsapp_phone, s.email,
           s.notes, s.is_active, s.created_at
    FROM private.store_suppliers s
    WHERE s.store_id = p_store_id
    ORDER BY s.is_active DESC, s.supplier_name, s.created_at DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_create_purchase_order(
    p_store_id uuid,
    p_supplier_id uuid,
    p_currency text,
    p_request_id uuid,
    p_notes text
)
RETURNS TABLE(purchase_order_id uuid, order_number text, order_status text, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_currency text := pg_catalog.upper(pg_catalog.btrim(p_currency));
    v_notes text := NULLIF(pg_catalog.btrim(p_notes), '');
    v_supplier_active boolean;
    v_existing private.purchase_orders%ROWTYPE;
    v_id uuid;
    v_number text;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_store_id IS NULL OR p_supplier_id IS NULL OR p_request_id IS NULL
       OR v_currency IS NULL OR v_currency !~ '^[A-Z]{3}$'
       OR pg_catalog.char_length(COALESCE(v_notes,'')) > 2000 THEN
        RAISE EXCEPTION 'INVALID_PURCHASE_ORDER_PARAMETERS';
    END IF;
    IF NOT private.store_has_permission(p_store_id, 'procurement.manage') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_store_id::text || ':' || p_request_id::text, 0)
    );

    SELECT po.* INTO v_existing
    FROM private.purchase_orders po
    WHERE po.store_id = p_store_id AND po.request_id = p_request_id
    FOR UPDATE;

    IF FOUND THEN
        IF v_existing.supplier_id IS DISTINCT FROM p_supplier_id
           OR v_existing.currency IS DISTINCT FROM v_currency
           OR v_existing.notes IS DISTINCT FROM v_notes THEN
            RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD';
        END IF;
        RETURN QUERY SELECT v_existing.id, v_existing.order_number, v_existing.status, true;
        RETURN;
    END IF;

    SELECT s.is_active INTO v_supplier_active
    FROM private.store_suppliers s
    WHERE s.store_id = p_store_id AND s.id = p_supplier_id
    FOR SHARE;
    IF NOT FOUND OR v_supplier_active IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'SUPPLIER_NOT_FOUND_OR_INACTIVE';
    END IF;

    v_id := pg_catalog.gen_random_uuid();
    v_number := 'PO-' || pg_catalog.upper(pg_catalog.substr(pg_catalog.replace(v_id::text,'-',''),1,12));

    INSERT INTO private.purchase_orders(
        id, store_id, supplier_id, order_number, currency, notes,
        request_id, created_by, updated_by
    )
    VALUES (
        v_id, p_store_id, p_supplier_id, v_number, v_currency, v_notes,
        p_request_id, v_user_id, v_user_id
    );

    RETURN QUERY SELECT v_id, v_number, 'draft'::text, false;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_add_purchase_order_item(
    p_purchase_order_id uuid,
    p_product_id bigint,
    p_ordered_quantity bigint,
    p_unit_price numeric,
    p_unit_snapshot text,
    p_request_id uuid
)
RETURNS TABLE(item_id uuid, line_total numeric, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_store_id uuid;
    v_status text;
    v_name text;
    v_unit text := COALESCE(NULLIF(pg_catalog.btrim(p_unit_snapshot), ''), 'unit');
    v_existing private.purchase_order_items%ROWTYPE;
    v_id uuid;
    v_total numeric;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_purchase_order_id IS NULL OR p_product_id IS NULL OR p_ordered_quantity IS NULL
       OR p_ordered_quantity <= 0 OR p_unit_price IS NULL OR p_unit_price < 0
       OR p_request_id IS NULL OR pg_catalog.char_length(v_unit) > 40 THEN
        RAISE EXCEPTION 'INVALID_PURCHASE_ORDER_ITEM_PARAMETERS';
    END IF;

    SELECT po.store_id, po.status INTO v_store_id, v_status
    FROM private.purchase_orders po
    WHERE po.id = p_purchase_order_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'procurement.manage') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;
    IF v_status <> 'draft' THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_DRAFT'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_store_id::text || ':' || p_request_id::text, 0)
    );

    SELECT i.* INTO v_existing
    FROM private.purchase_order_items i
    WHERE i.store_id = v_store_id AND i.request_id = p_request_id
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.purchase_order_id IS DISTINCT FROM p_purchase_order_id
           OR v_existing.product_id IS DISTINCT FROM p_product_id
           OR v_existing.ordered_quantity IS DISTINCT FROM p_ordered_quantity
           OR v_existing.unit_price IS DISTINCT FROM p_unit_price
           OR v_existing.unit_snapshot IS DISTINCT FROM v_unit THEN
            RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD';
        END IF;
        RETURN QUERY SELECT v_existing.id, v_existing.line_total, true;
        RETURN;
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.purchase_order_items i
        WHERE i.store_id = v_store_id
          AND i.purchase_order_id = p_purchase_order_id
          AND i.product_id = p_product_id
    ) THEN
        RAISE EXCEPTION 'PRODUCT_ALREADY_ON_PURCHASE_ORDER';
    END IF;

    SELECT COALESCE(NULLIF(pg_catalog.btrim(p."Name"), ''), 'Unnamed product')
    INTO v_name
    FROM public.products p
    WHERE p.store_id = v_store_id
      AND p.id = p_product_id
      AND p.archived_at IS NULL
    FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ACTIVE_PRODUCT_NOT_FOUND_IN_STORE'; END IF;

    INSERT INTO private.purchase_order_items(
        store_id, purchase_order_id, product_id, product_name_snapshot,
        unit_snapshot, ordered_quantity, unit_price, request_id, created_by
    )
    VALUES (
        v_store_id, p_purchase_order_id, p_product_id, v_name,
        v_unit, p_ordered_quantity, p_unit_price, p_request_id, v_user_id
    )
    RETURNING id, purchase_order_items.line_total INTO v_id, v_total;

    RETURN QUERY SELECT v_id, v_total, false;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_submit_purchase_order(p_purchase_order_id uuid)
RETURNS TABLE(purchase_order_id uuid, order_status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_store_id uuid;
    v_status text;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_purchase_order_id IS NULL THEN RAISE EXCEPTION 'PURCHASE_ORDER_ID_REQUIRED'; END IF;

    SELECT po.store_id, po.status INTO v_store_id, v_status
    FROM private.purchase_orders po
    WHERE po.id = p_purchase_order_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'procurement.manage') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;
    IF v_status <> 'draft' THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_DRAFT'; END IF;
    IF NOT EXISTS (
        SELECT 1 FROM private.purchase_order_items i
        WHERE i.store_id = v_store_id AND i.purchase_order_id = p_purchase_order_id
    ) THEN
        RAISE EXCEPTION 'PURCHASE_ORDER_HAS_NO_ITEMS';
    END IF;

    UPDATE private.purchase_orders
    SET status = 'submitted',
        submitted_at = pg_catalog.now(),
        updated_by = v_user_id,
        updated_at = pg_catalog.now()
    WHERE id = p_purchase_order_id AND store_id = v_store_id;

    RETURN QUERY SELECT p_purchase_order_id, 'submitted'::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_approve_purchase_order(p_purchase_order_id uuid)
RETURNS TABLE(purchase_order_id uuid, order_status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_store_id uuid;
    v_status text;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_purchase_order_id IS NULL THEN RAISE EXCEPTION 'PURCHASE_ORDER_ID_REQUIRED'; END IF;

    SELECT po.store_id, po.status INTO v_store_id, v_status
    FROM private.purchase_orders po
    WHERE po.id = p_purchase_order_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'procurement.approve') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;
    IF v_status <> 'submitted' THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_SUBMITTED'; END IF;

    UPDATE private.purchase_orders
    SET status = 'approved',
        approved_by = v_user_id,
        approved_at = pg_catalog.now(),
        updated_by = v_user_id,
        updated_at = pg_catalog.now()
    WHERE id = p_purchase_order_id AND store_id = v_store_id;

    RETURN QUERY SELECT p_purchase_order_id, 'approved'::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_list_purchase_orders(p_store_id uuid)
RETURNS TABLE(
    purchase_order_id uuid,
    order_number text,
    order_status text,
    supplier_name text,
    currency text,
    total_amount numeric,
    created_at timestamptz,
    approved_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_store_id IS NULL OR NOT private.store_has_permission(p_store_id, 'procurement.view') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;
    RETURN QUERY
    SELECT po.id, po.order_number, po.status, s.supplier_name, po.currency,
           COALESCE(SUM(i.line_total), 0)::numeric,
           po.created_at, po.approved_at
    FROM private.purchase_orders po
    JOIN private.store_suppliers s
      ON s.store_id = po.store_id AND s.id = po.supplier_id
    LEFT JOIN private.purchase_order_items i
      ON i.store_id = po.store_id AND i.purchase_order_id = po.id
    WHERE po.store_id = p_store_id
    GROUP BY po.id, po.order_number, po.status, s.supplier_name,
             po.currency, po.created_at, po.approved_at
    ORDER BY po.created_at DESC;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_create_supplier(uuid,uuid,text,text,text,text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_list_suppliers(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_create_purchase_order(uuid,uuid,text,uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_add_purchase_order_item(uuid,bigint,bigint,numeric,text,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_submit_purchase_order(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_approve_purchase_order(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_list_purchase_orders(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.seller_create_supplier(uuid,uuid,text,text,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_list_suppliers(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_create_purchase_order(uuid,uuid,text,uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_add_purchase_order_item(uuid,bigint,bigint,numeric,text,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_submit_purchase_order(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_approve_purchase_order(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_list_purchase_orders(uuid) TO authenticated;

COMMENT ON TABLE private.store_suppliers IS
    'Buyer-private supplier contacts; a phone number is not a verified supplier identity.';
COMMENT ON TABLE private.purchase_orders IS
    'Store-scoped purchase orders. Supplier payments and goods receiving are separate domains.';
COMMENT ON TABLE private.purchase_order_items IS
    'Draft PO lines with immutable product-name and unit-price snapshots; inventory is not changed here.';

COMMIT;
