insert into private.store_permission_catalog (permission_key, description, is_active)
values ('orders.fulfillment_view', 'View non-customer-identifying order item and inventory allocation data for fulfillment', true)
on conflict (permission_key) do update
set description = excluded.description, is_active = true;

insert into private.store_role_permissions (role_name, permission_key)
values
  ('warehouse_staff', 'orders.fulfillment_view'),
  ('inventory_manager', 'orders.fulfillment_view')
on conflict do nothing;

create or replace function public.seller_get_fulfillment_queue(p_store_id uuid)
returns table (
  order_id bigint,
  order_status text,
  order_created_at timestamptz,
  order_item_id uuid,
  product_name text,
  ordered_quantity bigint,
  location_id uuid,
  location_name text,
  allocated_quantity bigint,
  released_quantity bigint,
  fulfilled_quantity bigint,
  outstanding_quantity bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_store_id is null then
    raise exception 'Store is required' using errcode = '22023';
  end if;
  if not private.store_has_permission(p_store_id, 'orders.fulfillment_view') then
    raise exception 'You do not have permission to view fulfillment work for this store' using errcode = '42501';
  end if;

  return query
  select
    o.id,
    o.status,
    o.created_at,
    oi.id,
    oi.product_name_snapshot,
    oi.quantity,
    a.location_id,
    l.location_name,
    coalesce(a.allocated_quantity, 0),
    coalesce(a.released_quantity, 0),
    coalesce(a.fulfilled_quantity, 0),
    greatest(coalesce(a.allocated_quantity, 0) - coalesce(a.released_quantity, 0) - coalesce(a.fulfilled_quantity, 0), 0)
  from public.orders o
  join public.order_items oi on oi.order_id = o.id
  left join public.order_item_inventory_allocations a
    on a.order_item_id = oi.id
   and a.order_id = o.id
   and a.store_id = o.store_id
  left join public.inventory_locations l
    on l.id = a.location_id
   and l.store_id = o.store_id
  where o.store_id = p_store_id
    and o.status not in ('cancelled', 'rejected', 'completed')
  order by o.created_at asc, o.id asc, oi.line_number asc, l.location_name asc;
end;
$function$;

revoke all on function public.seller_get_fulfillment_queue(uuid) from public, anon;
grant execute on function public.seller_get_fulfillment_queue(uuid) to authenticated;

comment on function public.seller_get_fulfillment_queue(uuid) is
'Returns only non-PII order-item and stock-allocation fields for authorized fulfillment staff. Customer names, phone numbers, delivery addresses, customer IDs, order totals and payment data are deliberately excluded.';
