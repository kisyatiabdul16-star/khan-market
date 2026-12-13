BEGIN;

-- A cash session can have only one unfinished sale draft at a time.
CREATE UNIQUE INDEX IF NOT EXISTS business_sales_one_draft_per_session
ON private.business_sales(cash_session_id)
WHERE status='draft';

CREATE OR REPLACE FUNCTION public.seller_get_open_pos_draft(p_cash_session_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_session private.cash_sessions%ROWTYPE;
  v_result jsonb;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_cash_session_id IS NULL THEN RAISE EXCEPTION 'CASH_SESSION_REQUIRED'; END IF;
  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=p_cash_session_id AND s.opened_by=v_user AND s.status='open';
  IF NOT FOUND THEN RAISE EXCEPTION 'OWN_OPEN_CASH_SESSION_REQUIRED'; END IF;
  IF NOT private.store_has_permission(v_session.store_id,'sales.create') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  SELECT jsonb_build_object(
    'sale_id',s.id,
    'status',s.status,
    'subtotal',s.subtotal,
    'total_amount',s.total_amount,
    'currency',s.currency,
    'created_at',s.created_at,
    'lines',coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'product_id',l.product_id,
        'product_name',l.product_name_snapshot,
        'quantity',l.quantity,
        'unit_price',l.unit_price,
        'line_total',l.line_total,
        'currency',l.currency
      ) ORDER BY l.created_at,l.id)
      FROM private.business_sale_lines l WHERE l.sale_id=s.id
    ),'[]'::jsonb)
  ) INTO v_result
  FROM private.business_sales s
  WHERE s.cash_session_id=v_session.id AND s.status='draft'
  ORDER BY s.created_at DESC
  LIMIT 1;

  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_get_open_pos_draft(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_get_open_pos_draft(uuid) TO authenticated;

COMMIT;
