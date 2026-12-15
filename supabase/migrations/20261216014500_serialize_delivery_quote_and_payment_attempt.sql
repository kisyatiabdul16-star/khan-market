-- Serialize delivery quote creation against payment-attempt creation.
-- Both trigger paths lock the same order row before checking the opposite record.
create or replace function private.guard_checkout_delivery_quote_payment_attempt()
returns trigger
language plpgsql
set search_path to ''
as $function$
declare
  v_order_id bigint;
begin
  v_order_id := new.order_id;

  if v_order_id is null then
    raise exception 'DELIVERY_QUOTE_ORDER_REQUIRED';
  end if;

  perform 1
  from public.orders o
  where o.id = v_order_id
  for update;

  if not found then
    raise exception 'DELIVERY_QUOTE_ORDER_NOT_FOUND';
  end if;

  if exists (
    select 1
    from public.payment_attempts pa
    where pa.order_id = v_order_id
      and pa.status in ('created','initiating','pending','succeeded')
  ) then
    raise exception 'PAYMENT_ATTEMPT_ALREADY_EXISTS';
  end if;

  return new;
end;
$function$;

revoke all on function private.guard_checkout_delivery_quote_payment_attempt() from public, anon, authenticated;
grant execute on function private.guard_checkout_delivery_quote_payment_attempt() to service_role;
