create or replace function private.calculate_delivery_settlement_split(
  p_product_subtotal numeric,
  p_delivery_charge numeric,
  p_partner_payable numeric,
  p_product_commission_rate numeric
)
returns jsonb
language plpgsql
immutable
security invoker
set search_path = ''
as $function$
declare
  v_product_commission numeric(12,2);
  v_seller_net numeric(12,2);
  v_delivery_commission numeric(12,2);
  v_gross numeric(12,2);
begin
  if p_product_subtotal is null or p_product_subtotal <= 0
     or p_delivery_charge is null or p_delivery_charge < 0
     or p_partner_payable is null or p_partner_payable < 0
     or p_partner_payable > p_delivery_charge
     or p_product_commission_rate is null
     or p_product_commission_rate < 0
     or p_product_commission_rate >= 100 then
    raise exception 'INVALID_DELIVERY_SETTLEMENT_INPUT'
      using errcode = '22023';
  end if;

  v_product_commission := round(p_product_subtotal * p_product_commission_rate / 100, 2);
  v_seller_net := p_product_subtotal - v_product_commission;
  v_delivery_commission := p_delivery_charge - p_partner_payable;
  v_gross := p_product_subtotal + p_delivery_charge;

  if v_seller_net <= 0
     or p_product_subtotal <> v_seller_net + v_product_commission
     or p_delivery_charge <> p_partner_payable + v_delivery_commission
     or v_gross <> v_seller_net + v_product_commission
                    + p_partner_payable + v_delivery_commission then
    raise exception 'DELIVERY_SETTLEMENT_SPLIT_NOT_BALANCED'
      using errcode = '23514';
  end if;

  return jsonb_build_object(
    'product_subtotal', p_product_subtotal,
    'delivery_charge', p_delivery_charge,
    'gross_amount', v_gross,
    'product_commission_rate', p_product_commission_rate,
    'product_commission_amount', v_product_commission,
    'seller_net_amount', v_seller_net,
    'partner_payable_amount', p_partner_payable,
    'delivery_commission_amount', v_delivery_commission
  );
end;
$function$;

revoke all on function private.calculate_delivery_settlement_split(numeric,numeric,numeric,numeric) from public;
revoke all on function private.calculate_delivery_settlement_split(numeric,numeric,numeric,numeric) from anon, authenticated;
grant execute on function private.calculate_delivery_settlement_split(numeric,numeric,numeric,numeric) to service_role;

comment on function private.calculate_delivery_settlement_split(numeric,numeric,numeric,numeric)
is 'Pure validated calculator for delivery-inclusive payment settlement; does not write ledger, wallet, payment, or journal records.';
