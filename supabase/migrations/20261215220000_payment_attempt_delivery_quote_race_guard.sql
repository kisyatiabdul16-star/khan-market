-- Serialize payment-attempt creation against customer delivery quote creation.
-- Both paths lock the same order row, closing the quote/payment race window.
create or replace function private.guard_payment_attempt_delivery_quote()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order_id bigint;
begin
  v_order_id := new.order_id;

  if v_order_id is null then
    raise exception 'PAYMENT_ATTEMPT_ORDER_REQUIRED';
  end if;

  perform 1
  from public.orders o
  where o.id = v_order_id
  for update;

  if not found then
    raise exception 'PAYMENT_ATTEMPT_ORDER_NOT_FOUND';
  end if;

  if exists (
    select 1
    from private.order_checkout_delivery_quotes q
    where q.order_id = v_order_id
  ) then
    raise exception 'DELIVERY_PAYMENT_SPLIT_NOT_READY'
      using errcode = '55000';
  end if;

  return new;
end;
$function$;

drop trigger if exists payment_attempt_delivery_quote_guard on public.payment_attempts;

create trigger payment_attempt_delivery_quote_guard
before insert or update of order_id
on public.payment_attempts
for each row
execute function private.guard_payment_attempt_delivery_quote();

revoke all on function private.guard_payment_attempt_delivery_quote() from public, anon, authenticated;
grant execute on function private.guard_payment_attempt_delivery_quote() to service_role;
