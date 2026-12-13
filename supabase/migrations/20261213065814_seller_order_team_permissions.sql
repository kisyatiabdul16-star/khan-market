begin;

insert into private.store_permission_catalog (permission_key, description, is_active)
values
  ('orders.view', 'View store orders and customer fulfillment details', true),
  ('orders.manage', 'Accept, reject and fulfill store orders', true)
on conflict (permission_key) do update
set description = excluded.description, is_active = true;

-- Full customer order details are intentionally limited to inventory managers.
-- Warehouse staff and auditors do not receive orders.view because the current
-- orders row contains customer name, phone and delivery address.
insert into private.store_role_permissions (role_name, permission_key)
values
  ('inventory_manager', 'orders.view'),
  ('inventory_manager', 'orders.manage')
on conflict (role_name, permission_key) do nothing;

drop policy if exists "Sellers can view orders for their own stores" on public.orders;
create policy "Store members with orders.view can view orders"
on public.orders for select to authenticated
using (private.store_has_permission(store_id, 'orders.view'));

drop policy if exists "Sellers can update orders for their own stores" on public.orders;
create policy "Store members with orders.manage can update orders"
on public.orders for update to authenticated
using (private.store_has_permission(store_id, 'orders.manage'))
with check (private.store_has_permission(store_id, 'orders.manage'));

do $migration$
declare
  v_def text;
  v_old text;
begin
  select pg_get_functiondef('public.seller_reserve_order_inventory(bigint,uuid)'::regprocedure)
    into v_def;
  v_old := v_def;
  v_def := replace(v_def,
    'IF v_owner_id IS DISTINCT FROM v_user_id THEN',
    'IF NOT private.store_has_permission(v_store_id, ''orders.manage'') THEN');
  if v_def = v_old then raise exception 'Could not safely update seller_reserve_order_inventory authorization'; end if;
  execute v_def;

  select pg_get_functiondef('public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)'::regprocedure)
    into v_def;
  v_old := v_def;
  v_def := replace(v_def,
    'IF v_owner_id IS DISTINCT FROM v_user_id THEN',
    'IF NOT private.store_has_permission(v_store_id, ''orders.manage'') THEN');
  if v_def = v_old then raise exception 'Could not safely update seller_complete_order_with_inventory_fulfillment authorization'; end if;
  execute v_def;

  select pg_get_functiondef('public.seller_reject_order_with_stock_release(bigint)'::regprocedure)
    into v_def;
  v_old := v_def;
  v_def := replace(v_def,
    'AND s.owner_id = v_user_id',
    'AND private.store_has_permission(s.id, ''orders.manage'')');
  if v_def = v_old then raise exception 'Could not safely update seller_reject_order_with_stock_release authorization'; end if;
  execute v_def;

  select pg_get_functiondef('public.seller_update_order_status(bigint,text)'::regprocedure)
    into v_def;
  v_old := v_def;
  v_def := replace(v_def,
    'AND s.owner_id = v_user_id',
    'AND private.store_has_permission(s.id, ''orders.manage'')');
  if v_def = v_old then raise exception 'Could not safely update seller_update_order_status authorization'; end if;
  execute v_def;
end
$migration$;

commit;
