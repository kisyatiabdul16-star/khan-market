-- Public catalog availability must come from Inventory Engine balances.
-- Only a minimal state is returned; no quantities or location identifiers are exposed.

create or replace function public.get_public_product_availability(
  p_product_ids bigint[]
)
returns table (
  product_id bigint,
  availability text
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
  if p_product_ids is null or cardinality(p_product_ids) = 0 then
    return;
  end if;

  if cardinality(p_product_ids) > 100 then
    raise exception using
      errcode = '22023',
      message = 'TOO_MANY_PRODUCT_IDS';
  end if;

  if exists (
    select 1
    from unnest(p_product_ids) as requested_id(product_id)
    where requested_id.product_id is null
  ) then
    raise exception using
      errcode = '22023',
      message = 'INVALID_PRODUCT_IDS';
  end if;

  return query
  with requested_products as (
    select distinct requested_id.product_id
    from unnest(p_product_ids) as requested_id(product_id)
  ),
  eligible_locations as (
    select location.id, location.store_id
    from public.inventory_locations as location
    where location.is_active is true
      and location.fulfillment_enabled is true
  ),
  product_balances as (
    select
      product.id as product_id,
      count(location.id) as eligible_location_count,
      count(balance.id) as balance_row_count,
      count(balance.available_units) as known_available_count,
      coalesce(sum(balance.available_units), 0) as total_available
    from requested_products as requested
    join public.products as product
      on product.id = requested.product_id
     and product.archived_at is null
     and product.is_published is true
    left join eligible_locations as location
      on location.store_id = product.store_id
    left join public.inventory_balances as balance
      on balance.store_id = product.store_id
     and balance.location_id = location.id
     and balance.product_id = product.id
    group by product.id
  )
  select
    balances.product_id,
    case
      when balances.eligible_location_count = 0 then 'unknown'
      when balances.balance_row_count <> balances.eligible_location_count then 'unknown'
      when balances.known_available_count <> balances.eligible_location_count then 'unknown'
      when balances.total_available > 0 then 'available'
      else 'out_of_stock'
    end::text
  from product_balances as balances;
end;
$function$;

revoke all on function public.get_public_product_availability(bigint[]) from public;
grant execute on function public.get_public_product_availability(bigint[]) to anon, authenticated;

-- Preserve the legacy view column for compatibility, but never publish its
-- stale stock value. The marketplace uses the RPC above for availability.
create or replace view public.products_with_store
with (security_invoker = true)
as
select
  product.id,
  product."Name" as product_name,
  product."Price" as price,
  product.image_url,
  product.store_id,
  store.store_name,
  store.location,
  null::integer as stock,
  product.category,
  product.discount_percentage,
  store.is_open,
  product.currency
from public.products as product
left join public.stores as store
  on store.id = product.store_id
where product.archived_at is null
  and product.is_published is true;
