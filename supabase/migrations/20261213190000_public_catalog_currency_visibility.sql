-- Expose each product's original currency to the public catalog.
-- Preserve security_invoker so the view remains subject to caller RLS policies.
create or replace view public.products_with_store
with (security_invoker = true)
as
select
  p.id,
  p."Name" as product_name,
  p."Price" as price,
  p.image_url,
  p.store_id,
  s.store_name,
  s.location,
  p.stock,
  p.category,
  p.discount_percentage,
  s.is_open,
  p.currency
from public.products p
left join public.stores s on s.id = p.store_id
where p.archived_at is null;
