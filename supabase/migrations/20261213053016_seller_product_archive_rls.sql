CREATE OR REPLACE FUNCTION private.can_view_product(
  p_store_id uuid,
  p_archived_at timestamptz
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT
    p_archived_at IS NULL
    OR (
      auth.uid() IS NOT NULL
      AND private.store_has_permission(p_store_id, 'inventory.view')
    );
$function$;

REVOKE ALL ON FUNCTION private.can_view_product(uuid,timestamptz)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.can_view_product(uuid,timestamptz)
  TO anon, authenticated;

DROP POLICY IF EXISTS "Public can read products" ON public.products;

CREATE POLICY "Public can read active and authorized archived products"
ON public.products
FOR SELECT
TO anon, authenticated
USING (private.can_view_product(store_id, archived_at));
