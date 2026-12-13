ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS archived_at timestamptz;

CREATE INDEX IF NOT EXISTS idx_products_active_store_created
  ON public.products (store_id, created_at DESC)
  WHERE archived_at IS NULL;

CREATE OR REPLACE VIEW public.products_with_store AS
SELECT
  p.id,
  p."Name" AS product_name,
  p."Price" AS price,
  p.image_url,
  p.store_id,
  s.store_name,
  s.location,
  p.stock,
  p.category,
  p.discount_percentage,
  s.is_open
FROM public.products p
LEFT JOIN public.stores s ON s.id = p.store_id
WHERE p.archived_at IS NULL;

ALTER VIEW public.products_with_store SET (security_invoker = true);
GRANT SELECT ON public.products_with_store TO anon, authenticated;
