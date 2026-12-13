-- Return only fulfilled allocation quantities still eligible for dispatch.
create or replace function public.seller_get_delivery_candidates(p_store_id uuid)
returns table(
  order_id bigint,
  allocation_id uuid,
  product_name text,
  fulfilled_quantity bigint,
  assigned_quantity bigint,
  available_quantity bigint
)
language plpgsql
stable
security definer
set search_path=''
as $$
begin
  if auth.uid() is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_store_id is null or not private.store_has_permission(p_store_id,'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;

  return query
  select a.order_id,a.id,oi.product_name_snapshot,a.fulfilled_quantity,
    coalesce(sum(di.quantity) filter(where d.status not in ('cancelled','returned')),0)::bigint,
    greatest(a.fulfilled_quantity-coalesce(sum(di.quantity) filter(where d.status not in ('cancelled','returned')),0),0)::bigint
  from public.order_item_inventory_allocations a
  join public.orders o on o.id=a.order_id and o.store_id=a.store_id
  join public.order_items oi on oi.id=a.order_item_id and oi.order_id=a.order_id
  left join private.order_delivery_items di on di.allocation_id=a.id
  left join private.order_deliveries d on d.id=di.delivery_id
  where a.store_id=p_store_id and o.status='completed' and a.fulfilled_quantity>0
  group by a.order_id,a.id,oi.product_name_snapshot,a.fulfilled_quantity
  having a.fulfilled_quantity-coalesce(sum(di.quantity) filter(where d.status not in ('cancelled','returned')),0)>0
  order by a.order_id desc,a.id;
end;
$$;
revoke all on function public.seller_get_delivery_candidates(uuid) from public,anon;
grant execute on function public.seller_get_delivery_candidates(uuid) to authenticated;
