-- Migration: block cancelled supplier goods receipt posting
-- Applied to live Supabase project idkeuyhlzhpqugbpntxk.
-- Preserves same-key posted replay; rejects non-draft states before side effects.
CREATE OR REPLACE FUNCTION public.seller_post_supplier_goods_receipt(p_receipt_id uuid, p_request_id uuid)
 RETURNS TABLE(receipt_id uuid, receipt_status text, replayed boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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

    -- Read source identifiers without a row lock, then lock PO before receipt.
    -- This preserves the established lock order and avoids deadlocks.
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

    -- Preserve idempotent replay for an already-posted receipt using the same key.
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

    -- Only draft receipts may enter the inventory-posting lifecycle.
    -- This rejects cancelled receipts before any inventory or PO side effects.
    IF v_status <> 'draft' THEN
        RAISE EXCEPTION 'SUPPLIER_GOODS_RECEIPT_NOT_DRAFT';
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
$function$

