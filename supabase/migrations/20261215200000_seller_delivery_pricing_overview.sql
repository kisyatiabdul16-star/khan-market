create or replace function public.seller_get_delivery_pricing_overview(p_store_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_result jsonb;
begin
  if auth.uid() is null then
    raise exception 'AUTHENTICATION_REQUIRED';
  end if;
  if p_store_id is null or not private.store_has_permission(p_store_id, 'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;

  select jsonb_build_object(
    'rules', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'id', r.id,
          'partner_id', r.partner_id,
          'partner_name', p.display_name,
          'rule_name', r.rule_name,
          'currency', r.currency,
          'customer_charge', r.customer_charge,
          'partner_payable', r.partner_payable,
          'platform_commission', r.platform_commission,
          'version', r.version,
          'is_active', r.is_active,
          'created_at', r.created_at
        ) order by r.is_active desc, r.created_at desc, r.rule_name
      )
      from private.delivery_pricing_rules r
      left join private.store_delivery_partners p
        on p.id = r.partner_id and p.store_id = r.store_id
      where r.store_id = p_store_id
    ), '[]'::jsonb),
    'quotes', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'snapshot_id', s.id,
          'delivery_id', s.delivery_id,
          'order_id', s.order_id,
          'delivery_status', d.status,
          'partner_id', s.partner_id,
          'partner_name', p.display_name,
          'pricing_rule_id', s.pricing_rule_id,
          'pricing_rule_version', s.pricing_rule_version,
          'rule_name', s.rule_name,
          'currency', s.currency,
          'customer_charge', s.customer_charge,
          'partner_payable', s.partner_payable,
          'platform_commission', s.platform_commission,
          'quoted_at', s.created_at
        ) order by s.created_at desc
      )
      from private.order_delivery_financial_snapshots s
      join private.order_deliveries d
        on d.id = s.delivery_id and d.store_id = s.store_id
      left join private.store_delivery_partners p
        on p.id = s.partner_id and p.store_id = s.store_id
      where s.store_id = p_store_id
    ), '[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$function$;

revoke all on function public.seller_get_delivery_pricing_overview(uuid) from public, anon;
grant execute on function public.seller_get_delivery_pricing_overview(uuid) to authenticated;
