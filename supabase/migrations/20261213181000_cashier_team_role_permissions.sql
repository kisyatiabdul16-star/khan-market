BEGIN;

-- Cashiers need a limited product/stock view for checkout, but no inventory adjustment permission.
INSERT INTO private.store_role_permissions(role_name, permission_key)
VALUES ('cashier','inventory.view')
ON CONFLICT (role_name, permission_key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.seller_invite_store_member(
  p_store_id uuid,
  p_email text,
  p_role text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_user_id uuid;
  v_member_id uuid;
  v_existing_status text;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING errcode = '28000';
  END IF;
  IF p_store_id IS NULL OR p_email IS NULL OR length(btrim(p_email)) < 5
     OR position('@' in btrim(p_email)) < 2 THEN
    RAISE EXCEPTION 'A valid account email is required' USING errcode = '22023';
  END IF;
  IF p_role NOT IN ('inventory_manager', 'warehouse_staff', 'auditor', 'cashier') THEN
    RAISE EXCEPTION 'Unsupported store role' USING errcode = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.stores s
    WHERE s.id = p_store_id AND s.owner_id = v_actor
  ) THEN
    RAISE EXCEPTION 'Only the store owner can invite team members' USING errcode = '42501';
  END IF;

  SELECT u.id INTO v_user_id
  FROM auth.users u
  WHERE lower(u.email) = lower(btrim(p_email))
  LIMIT 1;

  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'No Khan Market account matches that email. Ask the person to create an account first.' USING errcode = 'P0002';
  END IF;
  IF v_user_id = v_actor THEN
    RAISE EXCEPTION 'The store owner cannot be added as a team member' USING errcode = '22023';
  END IF;

  SELECT m.id, m.status INTO v_member_id, v_existing_status
  FROM public.store_members m
  WHERE m.store_id = p_store_id AND m.user_id = v_user_id
  FOR UPDATE;

  IF v_existing_status = 'active' THEN
    RAISE EXCEPTION 'This account is already an active team member' USING errcode = '23505';
  END IF;

  IF v_member_id IS NULL THEN
    INSERT INTO public.store_members
      (store_id, user_id, role, status, invited_by, invited_at, accepted_at, created_at, updated_at)
    VALUES
      (p_store_id, v_user_id, p_role, 'invited', v_actor, now(), null, now(), now())
    RETURNING id INTO v_member_id;
  ELSE
    UPDATE public.store_members
    SET role = p_role, status = 'invited', invited_by = v_actor,
        invited_at = now(), accepted_at = null, updated_at = now()
    WHERE id = v_member_id;
  END IF;
  RETURN v_member_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_update_store_member(
  p_store_id uuid,
  p_member_id uuid,
  p_action text,
  p_role text DEFAULT NULL::text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_member public.store_members%ROWTYPE;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING errcode = '28000';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.stores s
    WHERE s.id = p_store_id AND s.owner_id = v_actor
  ) THEN
    RAISE EXCEPTION 'Only the store owner can manage team members' USING errcode = '42501';
  END IF;

  SELECT * INTO v_member
  FROM public.store_members m
  WHERE m.id = p_member_id AND m.store_id = p_store_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Team member not found in this store' USING errcode = 'P0002';
  END IF;
  IF v_member.user_id = v_actor THEN
    RAISE EXCEPTION 'The store owner cannot modify their own membership' USING errcode = '22023';
  END IF;

  IF p_action = 'set_role' THEN
    IF p_role NOT IN ('inventory_manager', 'warehouse_staff', 'auditor', 'cashier') THEN
      RAISE EXCEPTION 'Unsupported store role' USING errcode = '22023';
    END IF;
    UPDATE public.store_members
    SET role = p_role, updated_at = now()
    WHERE id = p_member_id;
  ELSIF p_action = 'suspend' THEN
    UPDATE public.store_members
    SET status = 'suspended', updated_at = now()
    WHERE id = p_member_id AND status <> 'suspended';
  ELSIF p_action = 'reactivate' THEN
    IF v_member.status <> 'suspended' THEN
      RAISE EXCEPTION 'Only suspended memberships can be reactivated' USING errcode = '22023';
    END IF;
    UPDATE public.store_members
    SET status = 'active', accepted_at = coalesce(accepted_at, now()), updated_at = now()
    WHERE id = p_member_id;
  ELSE
    RAISE EXCEPTION 'Unsupported team management action' USING errcode = '22023';
  END IF;
  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_invite_store_member(uuid,text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_update_store_member(uuid,uuid,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_invite_store_member(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_update_store_member(uuid,uuid,text,text) TO authenticated;

COMMIT;
