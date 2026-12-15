create or replace function private.prevent_delivery_pricing_rule_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  raise exception 'DELIVERY_PRICING_RULES_CANNOT_BE_DELETED';
end;
$function$;

drop trigger if exists delivery_pricing_rule_no_delete on private.delivery_pricing_rules;
create trigger delivery_pricing_rule_no_delete
before delete on private.delivery_pricing_rules
for each row execute function private.prevent_delivery_pricing_rule_delete();
