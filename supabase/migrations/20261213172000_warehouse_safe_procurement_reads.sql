-- Narrow purchase-order reads for warehouse receiving roles.
BEGIN;

CREATE OR REPLACE FUNCTION public.seller_list_receivable_purchase_orders(p_store_id uuid)
RETURNS TABLE(
    purchase_order_id uuid,
    order_number text,
    order_status text,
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
    IF p_store_id IS NULL OR NOT private.store_has_permission(p_store_id, 'goods_receipt.receive') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;

    RETURN QUERY
    SELECT po.id, po.order_number, po.status, po.currency,
           COALESCE(pg_catalog.sum(i.line_total),0)::numeric,
           po.created_at, po.approved_at
    FROM private.purchase_orders po
    LEFT JOIN private.purchase_order_items i
      ON i.store_id = po.store_id AND i.purchase_order_id = po.id
    WHERE po.store_id = p_store_id
      AND po.status IN ('approved','partially_received')
    GROUP BY po.id, po.order_number, po.status, po.currency, po.created_at, po.approved_at
    ORDER BY po.approved_at DESC NULLS LAST, po.created_at DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_get_receivable_purchase_order(p_purchase_order_id uuid)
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
    WHERE po.id = p_purchase_order_id
      AND po.status IN ('approved','partially_received');
    IF NOT FOUND THEN RAISE EXCEPTION 'RECEIVABLE_PURCHASE_ORDER_NOT_FOUND'; END IF;
    IF NOT private.store_has_permission(v_store_id, 'goods_receipt.receive') THEN
        RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'purchase_order', pg_catalog.jsonb_build_object(
            'id', po.id,
            'order_number', po.order_number,
            'status', po.status,
            'currency', po.currency,
            'created_at', po.created_at,
            'approved_at', po.approved_at
        ),
        'items', COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'item_id', i.id,
                    'product_id', i.product_id,
                    'product_name', i.product_name_snapshot,
                    'unit', i.unit_snapshot,
                    'ordered_quantity', i.ordered_quantity,
                    'received_good_quantity', i.received_good_quantity,
                    'received_damaged_quantity', i.received_damaged_quantity,
                    'remaining_accepted_quantity',
                        i.ordered_quantity - i.received_good_quantity - i.received_damaged_quantity
                ) ORDER BY i.created_at, i.id
            ) FILTER (WHERE i.id IS NOT NULL),
            '[]'::jsonb
        )
    )
    INTO v_result
    FROM private.purchase_orders po
    LEFT JOIN private.purchase_order_items i
      ON i.store_id = po.store_id AND i.purchase_order_id = po.id
    WHERE po.id = p_purchase_order_id AND po.store_id = v_store_id
    GROUP BY po.id;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_list_receivable_purchase_orders(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_get_receivable_purchase_order(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.seller_list_receivable_purchase_orders(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_get_receivable_purchase_order(uuid) TO authenticated;

COMMIT;
