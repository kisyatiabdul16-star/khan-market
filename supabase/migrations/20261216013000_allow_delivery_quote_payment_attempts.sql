-- Keep payment-attempt creation serialized with checkout delivery quote creation,
-- but allow attempts for an already-created quote now that delivery-inclusive
-- settlement is implemented. Quote creation still locks the same order row and
-- rejects quotes when an active/successful payment attempt already exists.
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

  -- Deliberately do not reject an existing checkout delivery quote here:
  -- the payment initiation and settlement paths now support its full charge.
  return new;
end;
$function$;

revoke all on function private.guard_payment_attempt_delivery_quote() from public, anon, authenticated;
grant execute on function private.guard_payment_attempt_delivery_quote() to service_role;
