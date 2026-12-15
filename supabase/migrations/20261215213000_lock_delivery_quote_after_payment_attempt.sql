-- Prevent delivery quote creation after a payment has been created or attempted.
-- A quote must be fixed before payment initiation to avoid changing payable totals mid-flight.
create or replace function public.customer_quote_order_delivery(
  p_order_id bigint,
  p_rule_id uuid,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
  v_rule private.delivery_pricing_rules%rowtype;
  v_partner private.store_delivery_partners%rowtype;
  v_existing private.order_checkout_delivery_quotes%rowtype;
  v_hash text;
  v_quote_id uuid;
begin
  if auth.uid() is null then
    raise exception 'AUTHENTICATION_REQUIRED' using errcode='42501';
  end if;

  if p_order_id is null or p_rule_id is null or p_request_id is null then
    raise exception 'ORDER_RULE_AND_REQUEST_ID_REQUIRED' using errcode='22023';
  end if;

  select * into v_order
  from public.orders
  where id=p_order_id and customer_id=auth.uid()
  for update;

  if not found then
    raise exception 'ORDER_NOT_FOUND_OR_NOT_OWNED' using errcode='42501';
  end if;

  if v_order.status <> 'pending' then
    raise exception 'ORDER_NOT_ELIGIBLE_FOR_DELIVERY_QUOTE';
  end if;

  -- Do not permit changing the payable amount after any payment workflow begins.
  if exists (
    select 1 from public.payment_attempts pa
    where pa.order_id=v_order.id
  ) or exists (
    select 1 from public.payments p
    where p.order_id=v_order.id
  ) then
    raise exception 'DELIVERY_QUOTE_LOCKED_AFTER_PAYMENT_ATTEMPT';
  end if;

  select * into v_rule
  from private.delivery_pricing_rules
  where id=p_rule_id and store_id=v_order.store_id and is_active=true
  for share;

  if not found then
    raise exception 'DELIVERY_PRICING_RULE_NOT_AVAILABLE';
  end if;

  if v_rule.currency <> v_order.currency then
    raise exception 'DELIVERY_CURRENCY_MISMATCH';
  end if;

  select * into v_partner
  from private.store_delivery_partners
  where id=v_rule.partner_id and store_id=v_order.store_id and is_active=true
  for share;

  if not found then
    raise exception 'DELIVERY_PARTNER_NOT_AVAILABLE';
  end if;

  v_hash := md5(jsonb_build_object(
    'order_id',v_order.id,
    'rule_id',v_rule.id,
    'rule_version',v_rule.version,
    'customer_charge',v_rule.customer_charge,
    'partner_payable',v_rule.partner_payable,
    'platform_commission',v_rule.platform_commission
  )::text);

  select * into v_existing
  from private.order_checkout_delivery_quotes
  where order_id=v_order.id
  for update;

  if found then
    if v_existing.request_id=p_request_id
       and v_existing.pricing_rule_id=p_rule_id
       and v_existing.payload_hash=v_hash then
      return jsonb_build_object(
        'success',true,'already_quoted',true,
        'quote_id',v_existing.id,'order_id',v_existing.order_id,
        'currency',v_existing.currency,
        'customer_charge',v_existing.customer_charge,
        'partner_payable',v_existing.partner_payable,
        'platform_commission',v_existing.platform_commission
      );
    end if;
    raise exception 'ORDER_DELIVERY_QUOTE_ALREADY_LOCKED';
  end if;

  insert into private.order_checkout_delivery_quotes(
    order_id,store_id,customer_id,pricing_rule_id,pricing_rule_version,rule_name,
    partner_id,currency,customer_charge,partner_payable,platform_commission,
    request_id,payload_hash,created_by
  ) values (
    v_order.id,v_order.store_id,v_order.customer_id,v_rule.id,v_rule.version,v_rule.rule_name,
    v_rule.partner_id,v_rule.currency,v_rule.customer_charge,v_rule.partner_payable,
    v_rule.platform_commission,p_request_id,v_hash,auth.uid()
  ) returning id into v_quote_id;

  return jsonb_build_object(
    'success',true,'already_quoted',false,
    'quote_id',v_quote_id,'order_id',v_order.id,'currency',v_rule.currency,
    'customer_charge',v_rule.customer_charge,
    'partner_payable',v_rule.partner_payable,
    'platform_commission',v_rule.platform_commission
  );
end;
$function$;

revoke all on function public.customer_quote_order_delivery(bigint,uuid,uuid) from public,anon;
grant execute on function public.customer_quote_order_delivery(bigint,uuid,uuid) to authenticated;
