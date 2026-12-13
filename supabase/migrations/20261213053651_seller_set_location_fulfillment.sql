CREATE OR REPLACE FUNCTION public.seller_set_location_fulfillment(
  p_location_id uuid,
  p_enabled boolean,
  p_priority integer DEFAULT 100
)
RETURNS TABLE (
  location_id uuid,
  fulfillment_enabled boolean,
  fulfillment_priority integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_store_id uuid;
  v_is_active boolean;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'
      USING ERRCODE = '42501';
  END IF;

  IF p_location_id IS NULL
     OR p_enabled IS NULL
     OR p_priority IS NULL
     OR p_priority NOT BETWEEN 1 AND 10000 THEN
    RAISE EXCEPTION 'INVALID_FULFILLMENT_SETTINGS'
      USING ERRCODE = '22023';
  END IF;

  SELECT l.store_id, l.is_active
    INTO v_store_id, v_is_active
  FROM public.inventory_locations l
  WHERE l.id = p_location_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'LOCATION_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  IF NOT private.store_has_permission(
    v_store_id,
    'location.manage_fulfillment'
  ) THEN
    RAISE EXCEPTION 'STORE_PERMISSION_DENIED'
      USING ERRCODE = '42501';
  END IF;

  IF p_enabled AND NOT v_is_active THEN
    RAISE EXCEPTION 'INACTIVE_LOCATION_CANNOT_FULFILL'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.inventory_locations l
  SET fulfillment_enabled = p_enabled,
      fulfillment_priority = p_priority
  WHERE l.id = p_location_id;

  RETURN QUERY
  SELECT l.id, l.fulfillment_enabled, l.fulfillment_priority
  FROM public.inventory_locations l
  WHERE l.id = p_location_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_set_location_fulfillment(uuid,boolean,integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.seller_set_location_fulfillment(uuid,boolean,integer)
  TO authenticated;
