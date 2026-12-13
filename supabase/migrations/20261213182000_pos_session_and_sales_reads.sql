BEGIN;

CREATE OR REPLACE FUNCTION public.seller_get_open_cash_session(p_store_id uuid)
RETURNS TABLE(
  cash_session_id uuid,
  drawer_id uuid,
  drawer_name text,
  location_id uuid,
  location_name text,
  currency text,
  opening_float numeric,
  opened_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_store_id IS NULL OR NOT private.store_has_permission(p_store_id,'cash_session.view') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;
  RETURN QUERY
  SELECT s.id,d.id,d.drawer_name,s.location_id,l.location_name,
         s.currency,s.opening_float,s.opened_at
  FROM private.cash_sessions s
  JOIN private.cash_drawers d ON d.id=s.drawer_id
  JOIN public.inventory_locations l ON l.id=s.location_id AND l.store_id=s.store_id
  WHERE s.store_id=p_store_id AND s.opened_by=v_user AND s.status='open'
  ORDER BY s.opened_at DESC
  LIMIT 1;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_list_pos_sales(
  p_store_id uuid,
  p_limit integer DEFAULT 30
)
RETURNS TABLE(
  sale_id uuid,
  receipt_number text,
  status text,
  total_amount numeric,
  currency text,
  created_at timestamptz,
  completed_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_role text;
  v_owner boolean;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_store_id IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'INVALID_POS_SALES_LIST_INPUT';
  END IF;
  IF NOT private.store_has_permission(p_store_id,'sales.view') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  SELECT s.owner_id=v_user INTO v_owner FROM public.stores s WHERE s.id=p_store_id;
  IF v_owner IS DISTINCT FROM TRUE THEN
    SELECT m.role INTO v_role FROM public.store_members m
    WHERE m.store_id=p_store_id AND m.user_id=v_user AND m.status='active';
  END IF;

  RETURN QUERY
  SELECT s.id,s.receipt_number,s.status,s.total_amount,s.currency,s.created_at,s.completed_at
  FROM private.business_sales s
  WHERE s.store_id=p_store_id
    AND (v_owner OR v_role IN ('inventory_manager','auditor') OR s.created_by=v_user)
  ORDER BY s.created_at DESC,s.id DESC
  LIMIT p_limit;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_get_open_cash_session(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_list_pos_sales(uuid,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_get_open_cash_session(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_list_pos_sales(uuid,integer) TO authenticated;

COMMIT;
