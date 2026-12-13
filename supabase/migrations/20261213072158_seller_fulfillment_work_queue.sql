create or replace function public.seller_get_fulfillment_work(p_store_id uuid)
returns table(
 order_id bigint,order_status text,order_created_at timestamptz,order_item_id uuid,product_name text,
 ordered_quantity bigint,location_id uuid,location_name text,allocated_quantity bigint,released_quantity bigint,
 fulfilled_quantity bigint,outstanding_quantity bigint,allocation_id uuid,task_id uuid,task_status text,
 picked_quantity bigint,packed_quantity bigint
)
language plpgsql stable security definer set search_path=''
as $$
begin
 if auth.uid() is null then raise exception 'AUTHENTICATION_REQUIRED' using errcode='42501'; end if;
 if p_store_id is null then raise exception 'STORE_REQUIRED' using errcode='22023'; end if;
 if not private.store_has_permission(p_store_id,'orders.fulfillment_view') then
  raise exception 'STORE_PERMISSION_DENIED' using errcode='42501';
 end if;
 return query
 select o.id,o.status,o.created_at,oi.id,oi.product_name_snapshot,oi.quantity,a.location_id,l.location_name,
        coalesce(a.allocated_quantity,0),coalesce(a.released_quantity,0),coalesce(a.fulfilled_quantity,0),
        greatest(coalesce(a.allocated_quantity,0)-coalesce(a.released_quantity,0)-coalesce(a.fulfilled_quantity,0),0),
        a.id,t.id,t.status,coalesce(t.picked_quantity,0),coalesce(t.packed_quantity,0)
 from public.orders o
 join public.order_items oi on oi.order_id=o.id
 left join public.order_item_inventory_allocations a on a.order_item_id=oi.id and a.order_id=o.id and a.store_id=o.store_id
 left join public.inventory_locations l on l.id=a.location_id and l.store_id=o.store_id
 left join public.order_fulfillment_tasks t on t.allocation_id=a.id
 where o.store_id=p_store_id and o.status not in('cancelled','rejected','completed')
   and (a.id is null or a.allocated_quantity>a.released_quantity+a.fulfilled_quantity)
 order by o.created_at asc,o.id asc,oi.line_number asc,l.location_name asc;
end;
$$;
revoke all on function public.seller_get_fulfillment_work(uuid) from public,anon;
grant execute on function public.seller_get_fulfillment_work(uuid) to authenticated;
comment on function public.seller_get_fulfillment_work(uuid) is
'Returns privacy-minimized fulfillment allocations and picking/packing task states to warehouse roles; excludes buyer identity, address and payment fields.';
