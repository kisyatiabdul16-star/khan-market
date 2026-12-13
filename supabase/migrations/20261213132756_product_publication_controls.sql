-- Add explicit marketplace publication state without deleting seller inventory.
alter table public.products
  add column if not exists is_published boolean not null default true;

-- Hide only the known internal fixtures from the public marketplace.
-- Keep every row, stock balance, movement and seller-side product record intact.
update public.products as p
set is_published = false
from (values
  (18::bigint, 'TESTING  PRODUCT'::text),
  (20::bigint, 'UNKNOWN STOCK TEST'::text),
  (21::bigint, 'UNKNOWN STOCK TEST 2'::text),
  (22::bigint, 'ARCHIVED - INTERNAL CONCURRENCY TEST - DO NOT BUY'::text),
  (23::bigint, 'MULTICURRENCY TEST USD - DO NOT BUY'::text),
  (24::bigint, 'TEST OPENING STOCK'::text),
  (25::bigint, 'TEST INSERT SECURITY'::text),
  (26::bigint, 'KM PERMISSION TEST 2026'::text)
) as fixtures(id, product_name)
where p.id = fixtures.id
  and p."Name" = fixtures.product_name;

create or replace function private.can_view_product(
  p_store_id uuid,
  p_archived_at timestamp with time zone,
  p_is_published boolean
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select
    (p_archived_at is null and p_is_published is true)
    or (
      auth.uid() is not null
      and private.store_has_permission(p_store_id, 'inventory.view')
    );
$function$;

revoke all on function private.can_view_product(uuid, timestamp with time zone, boolean) from public;
grant execute on function private.can_view_product(uuid, timestamp with time zone, boolean) to anon, authenticated;

drop policy if exists "Public can read active and authorized archived products" on public.products;
create policy "Public can read active and authorized archived products"
on public.products
for select
to anon, authenticated
using (private.can_view_product(store_id, archived_at, is_published));

drop policy if exists "Public can view stores with public products" on public.stores;
create policy "Public can view stores with public products"
on public.stores
for select
to anon, authenticated
using (
  exists (
    select 1 from public.products p
    where p.store_id = stores.id
      and p.archived_at is null
      and p.is_published is true
  )
);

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
where p.archived_at is null
  and p.is_published is true;
