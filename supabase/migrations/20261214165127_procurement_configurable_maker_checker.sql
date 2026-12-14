ALTER TABLE private.purchase_orders
  ADD COLUMN IF NOT EXISTS submitted_by uuid;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'purchase_orders_submitted_by_fkey'
      AND conrelid = 'private.purchase_orders'::regclass
  ) THEN
    ALTER TABLE private.purchase_orders
      ADD CONSTRAINT purchase_orders_submitted_by_fkey
      FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE SET NULL;
  END IF;
END;
$$;

UPDATE private.purchase_orders
SET submitted_by = created_by
WHERE status IN ('submitted', 'approved', 'partially_received', 'received')
  AND submitted_by IS NULL;

CREATE INDEX IF NOT EXISTS purchase_orders_submitted_by_idx
  ON private.purchase_orders (store_id, submitted_by)
  WHERE submitted_by IS NOT NULL;

CREATE TABLE IF NOT EXISTS private.procurement_settings (
  store_id uuid PRIMARY KEY REFERENCES public.stores(id) ON DELETE CASCADE,
  require_separate_approver boolean NOT NULL DEFAULT false,
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

ALTER TABLE private.procurement_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.procurement_settings FROM PUBLIC, anon, authenticated;

COMMENT ON TABLE private.procurement_settings IS
  'Private per-store procurement controls. Absence of a row means the small-business default: self-approval is allowed.';
COMMENT ON COLUMN private.procurement_settings.require_separate_approver IS
  'When true, the user approving a submitted purchase order must differ from the user who submitted it.';

CREATE OR REPLACE FUNCTION public.seller_get_procurement_approval_policy(p_store_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_policy boolean;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_store_id IS NULL THEN RAISE EXCEPTION 'STORE_ID_REQUIRED'; END IF;
  IF NOT private.store_has_permission(p_store_id, 'procurement.manage') THEN
    RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
  END IF;
  SELECT ps.require_separate_approver INTO v_policy
  FROM private.procurement_settings ps WHERE ps.store_id = p_store_id;
  RETURN COALESCE(v_policy, false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_set_procurement_approval_policy(
  p_store_id uuid, p_require_separate_approver boolean
)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_owner_id uuid;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_store_id IS NULL OR p_require_separate_approver IS NULL THEN
    RAISE EXCEPTION 'INVALID_PROCUREMENT_POLICY_PARAMETERS';
  END IF;
  SELECT s.owner_id INTO v_owner_id
  FROM public.stores s WHERE s.id = p_store_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'STORE_NOT_FOUND'; END IF;
  IF v_owner_id IS DISTINCT FROM v_user_id THEN RAISE EXCEPTION 'STORE_OWNER_REQUIRED'; END IF;

  INSERT INTO private.procurement_settings (
    store_id, require_separate_approver, updated_by, created_at, updated_at
  ) VALUES (
    p_store_id, p_require_separate_approver, v_user_id, pg_catalog.now(), pg_catalog.now()
  )
  ON CONFLICT (store_id) DO UPDATE
  SET require_separate_approver = EXCLUDED.require_separate_approver,
      updated_by = EXCLUDED.updated_by,
      updated_at = pg_catalog.now();
  RETURN p_require_separate_approver;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_submit_purchase_order(p_purchase_order_id uuid)
RETURNS TABLE(purchase_order_id uuid, order_status text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_store_id uuid;
  v_status text;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_purchase_order_id IS NULL THEN RAISE EXCEPTION 'PURCHASE_ORDER_ID_REQUIRED'; END IF;
  SELECT po.store_id, po.status INTO v_store_id, v_status
  FROM private.purchase_orders po WHERE po.id = p_purchase_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_store_id, 'procurement.manage') THEN
    RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
  END IF;
  IF v_status <> 'draft' THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_DRAFT'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.purchase_order_items i
    WHERE i.store_id = v_store_id AND i.purchase_order_id = p_purchase_order_id
  ) THEN RAISE EXCEPTION 'PURCHASE_ORDER_HAS_NO_ITEMS'; END IF;

  UPDATE private.purchase_orders
  SET status = 'submitted', submitted_by = v_user_id, submitted_at = pg_catalog.now(),
      updated_by = v_user_id, updated_at = pg_catalog.now()
  WHERE id = p_purchase_order_id AND store_id = v_store_id;
  RETURN QUERY SELECT p_purchase_order_id, 'submitted'::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_approve_purchase_order(p_purchase_order_id uuid)
RETURNS TABLE(purchase_order_id uuid, order_status text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_store_id uuid;
  v_status text;
  v_submitted_by uuid;
  v_require_separate_approver boolean := false;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_purchase_order_id IS NULL THEN RAISE EXCEPTION 'PURCHASE_ORDER_ID_REQUIRED'; END IF;
  SELECT po.store_id, po.status, po.submitted_by
  INTO v_store_id, v_status, v_submitted_by
  FROM private.purchase_orders po WHERE po.id = p_purchase_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_store_id, 'procurement.approve') THEN
    RAISE EXCEPTION 'STORE_PERMISSION_DENIED';
  END IF;
  IF v_status <> 'submitted' THEN RAISE EXCEPTION 'PURCHASE_ORDER_NOT_SUBMITTED'; END IF;

  SELECT COALESCE(ps.require_separate_approver, false)
  INTO v_require_separate_approver
  FROM private.procurement_settings ps WHERE ps.store_id = v_store_id;
  IF v_require_separate_approver
     AND (v_submitted_by IS NULL OR v_submitted_by = v_user_id) THEN
    RAISE EXCEPTION 'PURCHASE_ORDER_SELF_APPROVAL_NOT_ALLOWED';
  END IF;

  UPDATE private.purchase_orders
  SET status = 'approved', approved_by = v_user_id, approved_at = pg_catalog.now(),
      updated_by = v_user_id, updated_at = pg_catalog.now()
  WHERE id = p_purchase_order_id AND store_id = v_store_id;
  RETURN QUERY SELECT p_purchase_order_id, 'approved'::text;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_get_procurement_approval_policy(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_set_procurement_approval_policy(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_get_procurement_approval_policy(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_set_procurement_approval_policy(uuid, boolean) TO authenticated;
REVOKE ALL ON FUNCTION public.seller_submit_purchase_order(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_approve_purchase_order(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_submit_purchase_order(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_approve_purchase_order(uuid) TO authenticated;
