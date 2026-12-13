CREATE OR REPLACE FUNCTION public.seller_initialize_product_stock(
  p_product_id bigint,
  p_quantity bigint,
  p_request_id uuid
)
RETURNS TABLE (
  movement_id uuid,
  stock_after bigint,
  replayed boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid;
  v_store_id uuid;
  v_location_id uuid;
BEGIN
  v_user_id := auth.uid();

  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'
      USING ERRCODE = '42501';
  END IF;

  IF p_product_id IS NULL OR p_request_id IS NULL
     OR p_quantity IS NULL OR p_quantity < 0 THEN
    RAISE EXCEPTION 'INVALID_INITIAL_STOCK'
      USING ERRCODE = '22023';
  END IF;

  SELECT p.store_id, il.id
    INTO v_store_id, v_location_id
  FROM public.products p
  JOIN public.stores s ON s.id = p.store_id
  JOIN public.inventory_locations il
    ON il.store_id = p.store_id
   AND il.is_default = true
   AND il.is_active = true
  WHERE p.id = p_product_id
    AND s.owner_id = v_user_id
  ORDER BY il.created_at
  LIMIT 1
  FOR SHARE OF p, s, il;

  IF v_store_id IS NULL OR v_location_id IS NULL THEN
    RAISE EXCEPTION 'PRODUCT_OR_DEFAULT_LOCATION_NOT_FOUND'
      USING ERRCODE = 'P0002';
  END IF;

  -- Keep the legacy stock projection synchronized while the marketplace
  -- order path still reads products.stock. Both writes roll back together.
  PERFORM public.seller_adjust_product_stock(
    p_product_id,
    'set',
    p_quantity,
    p_request_id
  );

  RETURN QUERY
  SELECT *
  FROM public.seller_adjust_inventory_stock(
    p_product_id,
    v_location_id,
    'set',
    p_quantity,
    p_request_id,
    'Initial stock setup from Seller Dashboard'
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_initialize_product_stock(bigint,bigint,uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.seller_initialize_product_stock(bigint,bigint,uuid)
  TO authenticated;
