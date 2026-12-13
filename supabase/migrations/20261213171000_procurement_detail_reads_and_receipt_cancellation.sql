-- Procurement detail reads and safe cancellation of unposted receiving drafts.
BEGIN;

ALTER TABLE private.supplier_goods_receipts
    DROP CONSTRAINT supplier_goods_receipts_status_check,
    ADD CONSTRAINT supplier_goods_receipts_status_check
        CHECK (status IN ('draft','posted','cancelled')),
    ADD COLUMN cancel_request_id uuid,
    ADD COLUMN cancellation_reason text,
    ADD COLUMN cancelled_by uuid REFERENCES auth.users(id),
    ADD COLUMN cancelled_at timestamptz,
    ADD CONSTRAINT supplier_goods_receipts_cancel_request_unique UNIQUE (store_id, cancel_request_id),
    ADD CONSTRAINT supplier_goods_receipts_cancellation_reason_length
        CHECK (cancellation_reason IS NULL OR pg_catalog.char_length(cancellation_reason) <= 500);

CREATE OR REPLACE FUNCTION public.seller_get_purchase_order(p_purchase_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_store_id uuid;
    v_result jsonb;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    SELECT po.store_id INTO v_store_id
    FROM private.purchase_orders po
    WHERE po.id = p_purchase_order_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'procurement.view') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'purchase_order', pg_catalog.jsonb_build_object(
            'id', po.id,
            'order_number', po.order_number,
            'status', po.status,
            'currency', po.currency,
            'notes', po.notes,
            'supplier_id', s.id,
            'supplier_name', s.supplier_name,
            'created_at', po.created_at,
            'submitted_at', po.submitted_at,
            'approved_at', po.approved_at
        ),
        'total_amount', COALESCE(pg_catalog.sum(i.line_total), 0),
        'items', COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'item_id', i.id,
                    'product_id', i.product_id,
                    'product_name', i.product_name_snapshot,
                    'unit', i.unit_snapshot,
                    'ordered_quantity', i.ordered_quantity,
                    'unit_price', i.unit_price,
                    'line_total', i.line_total,
                    'received_good_quantity', i.received_good_quantity,
                    'received_damaged_quantity', i.received_damaged_quantity,
                    'rejected_quantity', i.rejected_quantity
                ) ORDER BY i.created_at, i.id
            ) FILTER (WHERE i.id IS NOT NULL),
            '[]'::jsonb
        )
    )
    INTO v_result
    FROM private.purchase_orders po
    JOIN private.store_suppliers s
      ON s.store_id = po.store_id AND s.id = po.supplier_id
    LEFT JOIN private.purchase_order_items i
      ON i.store_id = po.store_id AND i.purchase_order_id = po.id
    WHERE po.id = p_purchase_order_id AND po.store_id = v_store_id
    GROUP BY po.id, s.id, s.supplier_name;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_get_supplier_goods_receipt(p_receipt_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_store_id uuid;
    v_result jsonb;
BEGIN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    SELECT r.store_id INTO v_store_id
    FROM private.supplier_goods_receipts r
    WHERE r.id = p_receipt_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'SUPPLIER_GOODS_RECEIPT_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'goods_receipt.view') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'receipt', pg_catalog.jsonb_build_object(
            'id', r.id,
            'receipt_number', r.receipt_number,
            'status', r.status,
            'order_number', po.order_number,
            'supplier_name', s.supplier_name,
            'location_id', r.location_id,
            'location_name', l.location_name,
            'receipt_reference', r.receipt_reference,
            'received_at', r.received_at,
            'posted_at', r.posted_at,
            'cancellation_reason', r.cancellation_reason
        ),
        'items', COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'item_id', ri.id,
                    'purchase_order_item_id', ri.purchase_order_item_id,
                    'product_id', ri.product_id,
                    'product_name', ri.product_name_snapshot,
                    'unit', ri.unit_snapshot,
                    'received_quantity', ri.received_quantity,
                    'accepted_good_quantity', ri.accepted_good_quantity,
                    'accepted_damaged_quantity', ri.accepted_damaged_quantity,
                    'rejected_quantity', ri.rejected_quantity,
                    'damage_reason', ri.damage_reason,
                    'rejection_reason', ri.rejection_reason
                ) ORDER BY ri.created_at, ri.id
            ) FILTER (WHERE ri.id IS NOT NULL),
            '[]'::jsonb
        )
    )
    INTO v_result
    FROM private.supplier_goods_receipts r
    JOIN private.purchase_orders po
      ON po.store_id = r.store_id AND po.id = r.purchase_order_id
    JOIN private.store_suppliers s
      ON s.store_id = po.store_id AND s.id = po.supplier_id
    JOIN public.inventory_locations l
      ON l.store_id = r.store_id AND l.id = r.location_id
    LEFT JOIN private.supplier_goods_receipt_items ri
      ON ri.store_id = r.store_id AND ri.receipt_id = r.id
    WHERE r.id = p_receipt_id AND r.store_id = v_store_id
    GROUP BY r.id, po.order_number, s.supplier_name, l.location_name;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_cancel_supplier_goods_receipt(
    p_receipt_id uuid,
    p_request_id uuid,
    p_reason text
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
    v_status text;
    v_existing_request uuid;
    v_existing_reason text;
    v_reason text := NULLIF(pg_catalog.btrim(p_reason), '');
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
    IF p_receipt_id IS NULL OR p_request_id IS NULL OR v_reason IS NULL
       OR pg_catalog.char_length(v_reason) > 500 THEN
        RAISE EXCEPTION 'INVALID_RECEIPT_CANCELLATION_PARAMETERS';
    END IF;

    SELECT r.store_id, r.purchase_order_id
    INTO v_store_id, v_po_id
    FROM private.supplier_goods_receipts r
    WHERE r.id = p_receipt_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'SUPPLIER_GOODS_RECEIPT_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'goods_receipt.receive') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_store_id::text || ':goods_receipt_cancel:' || p_request_id::text, 0)
    );

    PERFORM 1
    FROM private.purchase_orders po
    WHERE po.id = v_po_id AND po.store_id = v_store_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;

    SELECT r.status, r.cancel_request_id, r.cancellation_reason
    INTO v_status, v_existing_request, v_existing_reason
    FROM private.supplier_goods_receipts r
    WHERE r.id = p_receipt_id AND r.store_id = v_store_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'SUPPLIER_GOODS_RECEIPT_NOT_FOUND'; END IF;

    IF v_status = 'cancelled' THEN
        IF v_existing_request = p_request_id AND v_existing_reason = v_reason THEN
            RETURN QUERY SELECT p_receipt_id, 'cancelled'::text, true;
            RETURN;
        END IF;
        RAISE EXCEPTION 'SUPPLIER_RECEIPT_ALREADY_CANCELLED';
    END IF;
    IF v_status <> 'draft' THEN
        RAISE EXCEPTION 'ONLY_DRAFT_SUPPLIER_RECEIPTS_CAN_BE_CANCELLED';
    END IF;

    UPDATE private.supplier_goods_receipts
    SET status = 'cancelled',
        cancel_request_id = p_request_id,
        cancellation_reason = v_reason,
        cancelled_by = v_user_id,
        cancelled_at = pg_catalog.now()
    WHERE id = p_receipt_id AND store_id = v_store_id;

    RETURN QUERY SELECT p_receipt_id, 'cancelled'::text, false;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_get_purchase_order(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_get_supplier_goods_receipt(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_cancel_supplier_goods_receipt(uuid,uuid,text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.seller_get_purchase_order(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_get_supplier_goods_receipt(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_cancel_supplier_goods_receipt(uuid,uuid,text) TO authenticated;

COMMIT;
