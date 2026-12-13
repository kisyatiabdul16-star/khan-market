BEGIN;

CREATE OR REPLACE FUNCTION public.seller_get_pos_receipt(p_sale_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_store uuid;
  v_created_by uuid;
  v_owner boolean;
  v_role text;
  v_result jsonb;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  SELECT s.store_id,s.created_by INTO v_store,v_created_by
  FROM private.business_sales s WHERE s.id=p_sale_id;
  IF v_store IS NULL OR NOT private.store_has_permission(v_store,'sales.view') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  SELECT st.owner_id=v_user INTO v_owner FROM public.stores st WHERE st.id=v_store;
  IF v_owner IS DISTINCT FROM TRUE THEN
    SELECT m.role INTO v_role FROM public.store_members m
    WHERE m.store_id=v_store AND m.user_id=v_user AND m.status='active';
  END IF;
  IF v_role='cashier' AND v_created_by<>v_user THEN
    RAISE EXCEPTION 'CASHIER_RECEIPT_ACCESS_DENIED';
  END IF;

  SELECT jsonb_build_object(
    'sale_id',s.id,'receipt_number',s.receipt_number,'status',s.status,
    'currency',s.currency,'subtotal',s.subtotal,'total_amount',s.total_amount,
    'created_at',s.created_at,'completed_at',s.completed_at,
    'lines',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'product_name',l.product_name_snapshot,'quantity',l.quantity,
      'unit_price',l.unit_price,'line_total',l.line_total,'currency',l.currency
    ) ORDER BY l.created_at,l.id) FROM private.business_sale_lines l WHERE l.sale_id=s.id),'[]'::jsonb),
    'tender', (SELECT jsonb_build_object('type',t.tender_type,'amount_received',t.amount_received,
      'change_given',t.change_given,'net_amount',t.net_amount,'currency',t.currency)
      FROM private.sale_tenders t WHERE t.sale_id=s.id)
  ) INTO v_result
  FROM private.business_sales s WHERE s.id=p_sale_id AND s.status='completed';
  IF v_result IS NULL THEN RAISE EXCEPTION 'COMPLETED_POS_RECEIPT_NOT_FOUND'; END IF;
  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_get_pos_receipt(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_get_pos_receipt(uuid) TO authenticated;

COMMIT;
