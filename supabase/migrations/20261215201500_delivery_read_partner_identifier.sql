do $migration$
declare
  v_definition text;
  v_updated text;
begin
  select pg_get_functiondef(p.oid)
    into v_definition
  from pg_proc p
  join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public'
    and p.proname='seller_get_order_deliveries'
    and pg_get_function_identity_arguments(p.oid)='p_store_id uuid, p_order_id bigint';

  if v_definition is null then
    raise exception 'SELLER_DELIVERY_READ_FUNCTION_NOT_FOUND';
  end if;

  v_updated := replace(
    v_definition,
    '''partner_name'',p.display_name,',
    '''partner_name'',p.display_name,
      ''partner_id'',d.partner_id,'
  );

  if v_updated = v_definition then
    if position('''partner_id'',d.partner_id' in v_definition) > 0 then
      return;
    end if;
    raise exception 'SELLER_DELIVERY_READ_PATCH_ANCHOR_NOT_FOUND';
  end if;

  execute v_updated;
end;
$migration$;