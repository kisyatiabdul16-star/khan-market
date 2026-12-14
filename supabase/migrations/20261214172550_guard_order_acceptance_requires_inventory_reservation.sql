create or replace function public.seller_update_order_status(
  p_order_id bigint,
  p_new_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_store_id uuid;
begin
  if v_user_id is null then
    raise exception 'AUTHENTICATION_REQUIRED' using errcode = '42501';
  end if;

  if p_order_id is null or p_order_id <= 0 then
    raise exception 'INVALID_ORDER_ID' using errcode = '22023';
  end if;

  if p_new_status is distinct from 'accepted' then
    raise exception 'UNSUPPORTED_ORDER_STATUS_TRANSITION' using errcode = '55000';
  end if;

  select o.store_id
    into v_store_id
  from public.orders o
  where o.id = p_order_id
  for update;

  if not found or v_store_id is null then
    raise exception 'ORDER_NOT_FOUND' using errcode = 'P0002';
  end if;

  if not private.store_has_permission(v_store_id, 'orders.manage') then
    raise exception 'ORDER_ACCESS_DENIED' using errcode = '42501';
  end if;

  raise exception 'ORDER_ACCEPTANCE_REQUIRES_INVENTORY_RESERVATION_RPC'
    using errcode = '55000';
end;
$function$;

revoke all on function public.seller_update_order_status(bigint, text) from public, anon;
grant execute on function public.seller_update_order_status(bigint, text) to authenticated;
