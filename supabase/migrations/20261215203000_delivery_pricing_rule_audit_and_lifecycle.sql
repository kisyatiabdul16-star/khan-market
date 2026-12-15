create table if not exists private.delivery_pricing_rule_events (
  id uuid primary key default gen_random_uuid(),
  pricing_rule_id uuid not null references private.delivery_pricing_rules(id) on delete restrict,
  store_id uuid not null,
  event_type text not null check (event_type in ('created','activated','deactivated')),
  actor_id uuid,
  before_state jsonb,
  after_state jsonb not null,
  created_at timestamptz not null default now(),
  constraint delivery_pricing_rule_events_store_rule_fk
    foreign key (pricing_rule_id, store_id)
    references private.delivery_pricing_rules(id, store_id)
);

create index if not exists delivery_pricing_rule_events_store_created_idx
  on private.delivery_pricing_rule_events(store_id, created_at desc);

alter table private.delivery_pricing_rule_events enable row level security;
revoke all on private.delivery_pricing_rule_events from public, anon, authenticated;
grant all on private.delivery_pricing_rule_events to service_role;

create or replace function private.guard_delivery_pricing_rule_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.id is distinct from old.id
     or new.store_id is distinct from old.store_id
     or new.partner_id is distinct from old.partner_id
     or new.rule_name is distinct from old.rule_name
     or new.currency is distinct from old.currency
     or new.customer_charge is distinct from old.customer_charge
     or new.partner_payable is distinct from old.partner_payable
     or new.platform_commission is distinct from old.platform_commission
     or new.version is distinct from old.version
     or new.request_id is distinct from old.request_id
     or new.payload_hash is distinct from old.payload_hash
     or new.created_by is distinct from old.created_by
     or new.created_at is distinct from old.created_at then
    raise exception 'DELIVERY_PRICING_RULE_TERMS_IMMUTABLE';
  end if;
  return new;
end;
$function$;

create or replace function private.log_delivery_pricing_rule_event()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_event_type text;
  v_before jsonb;
  v_after jsonb;
begin
  if tg_op = 'INSERT' then
    v_event_type := 'created';
    v_before := null;
  elsif tg_op = 'UPDATE' then
    if old.is_active is not distinct from new.is_active then
      return new;
    end if;
    v_event_type := case when new.is_active then 'activated' else 'deactivated' end;
    v_before := pg_catalog.jsonb_build_object('is_active',old.is_active);
  else
    raise exception 'DELIVERY_PRICING_RULE_EVENT_OPERATION_INVALID';
  end if;

  v_after := pg_catalog.jsonb_build_object(
    'id',new.id,'partner_id',new.partner_id,'rule_name',new.rule_name,
    'currency',new.currency,'customer_charge',new.customer_charge,
    'partner_payable',new.partner_payable,'platform_commission',new.platform_commission,
    'version',new.version,'is_active',new.is_active
  );

  insert into private.delivery_pricing_rule_events(
    pricing_rule_id,store_id,event_type,actor_id,before_state,after_state
  ) values (
    new.id,new.store_id,v_event_type,auth.uid(),v_before,v_after
  );
  return new;
end;
$function$;

create or replace function private.prevent_delivery_pricing_rule_event_mutation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  raise exception 'DELIVERY_PRICING_RULE_EVENTS_APPEND_ONLY';
end;
$function$;

drop trigger if exists delivery_pricing_rule_update_guard on private.delivery_pricing_rules;
create trigger delivery_pricing_rule_update_guard
before update on private.delivery_pricing_rules
for each row execute function private.guard_delivery_pricing_rule_update();

drop trigger if exists delivery_pricing_rule_event_log on private.delivery_pricing_rules;
create trigger delivery_pricing_rule_event_log
after insert or update on private.delivery_pricing_rules
for each row execute function private.log_delivery_pricing_rule_event();

drop trigger if exists delivery_pricing_rule_events_append_only on private.delivery_pricing_rule_events;
create trigger delivery_pricing_rule_events_append_only
before update or delete on private.delivery_pricing_rule_events
for each row execute function private.prevent_delivery_pricing_rule_event_mutation();

create or replace function public.seller_set_delivery_pricing_rule_active(
  p_rule_id uuid,
  p_is_active boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_store_id uuid;
  v_current boolean;
begin
  if v_actor is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_rule_id is null or p_is_active is null then
    raise exception 'DELIVERY_PRICING_RULE_STATUS_REQUIRED';
  end if;

  select r.store_id,r.is_active
    into v_store_id,v_current
  from private.delivery_pricing_rules r
  where r.id=p_rule_id
  for update;

  if not found then raise exception 'DELIVERY_PRICING_RULE_NOT_FOUND'; end if;
  if not private.store_has_permission(v_store_id,'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;

  if v_current is distinct from p_is_active then
    update private.delivery_pricing_rules
    set is_active=p_is_active
    where id=p_rule_id;
  end if;

  return pg_catalog.jsonb_build_object(
    'success',true,'rule_id',p_rule_id,'is_active',p_is_active,
    'changed',v_current is distinct from p_is_active
  );
end;
$function$;

revoke all on function public.seller_set_delivery_pricing_rule_active(uuid,boolean) from public,anon;
grant execute on function public.seller_set_delivery_pricing_rule_active(uuid,boolean) to authenticated;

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
  if auth.uid() is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_store_id is null or not private.store_has_permission(p_store_id,'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;

  select pg_catalog.jsonb_build_object(
    'rules',coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'id',r.id,'partner_id',r.partner_id,'partner_name',p.display_name,
        'rule_name',r.rule_name,'currency',r.currency,
        'customer_charge',r.customer_charge,'partner_payable',r.partner_payable,
        'platform_commission',r.platform_commission,'version',r.version,
        'is_active',r.is_active,'created_at',r.created_at
      ) order by r.is_active desc,r.created_at desc,r.rule_name)
      from private.delivery_pricing_rules r
      left join private.store_delivery_partners p on p.id=r.partner_id and p.store_id=r.store_id
      where r.store_id=p_store_id
    ),'[]'::jsonb),
    'quotes',coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'snapshot_id',s.id,'delivery_id',s.delivery_id,'order_id',s.order_id,
        'delivery_status',d.status,'partner_id',s.partner_id,'partner_name',p.display_name,
        'pricing_rule_id',s.pricing_rule_id,'pricing_rule_version',s.pricing_rule_version,
        'rule_name',s.rule_name,'currency',s.currency,'customer_charge',s.customer_charge,
        'partner_payable',s.partner_payable,'platform_commission',s.platform_commission,
        'quoted_at',s.created_at
      ) order by s.created_at desc)
      from private.order_delivery_financial_snapshots s
      join private.order_deliveries d on d.id=s.delivery_id and d.store_id=s.store_id
      left join private.store_delivery_partners p on p.id=s.partner_id and p.store_id=s.store_id
      where s.store_id=p_store_id
    ),'[]'::jsonb),
    'rule_events',coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'id',e.id,'pricing_rule_id',e.pricing_rule_id,'event_type',e.event_type,
        'actor_id',e.actor_id,'before_state',e.before_state,'after_state',e.after_state,
        'created_at',e.created_at
      ) order by e.created_at desc)
      from (
        select * from private.delivery_pricing_rule_events
        where store_id=p_store_id order by created_at desc limit 100
      ) e
    ),'[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$function$;

revoke all on function public.seller_get_delivery_pricing_overview(uuid) from public,anon;
grant execute on function public.seller_get_delivery_pricing_overview(uuid) to authenticated;
