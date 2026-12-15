-- Delivery pricing foundation: immutable rule terms and per-delivery quote snapshots.
-- Collection and partner settlement are intentionally separate future steps.

create table private.delivery_pricing_rules (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete restrict,
  partner_id uuid null,
  rule_name text not null,
  currency text not null,
  customer_charge numeric(12,2) not null,
  partner_payable numeric(12,2) not null,
  platform_commission numeric(12,2) not null,
  version integer not null default 1,
  is_active boolean not null default true,
  request_id uuid not null,
  payload_hash text not null,
  created_by uuid null references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint delivery_pricing_rules_partner_store_fk
    foreign key (partner_id, store_id)
    references private.store_delivery_partners(id, store_id) on delete restrict,
  constraint delivery_pricing_rules_id_store_unique unique (id, store_id),
  constraint delivery_pricing_rules_request_unique unique (store_id, request_id),
  constraint delivery_pricing_rules_name_version_unique unique (store_id, rule_name, version),
  constraint delivery_pricing_rules_name_check
    check (length(btrim(rule_name)) between 2 and 120),
  constraint delivery_pricing_rules_currency_check
    check (currency ~ '^[A-Z]{3}$'),
  constraint delivery_pricing_rules_amounts_nonnegative
    check (customer_charge >= 0 and partner_payable >= 0 and platform_commission >= 0),
  constraint delivery_pricing_rules_split_balances
    check (customer_charge = partner_payable + platform_commission),
  constraint delivery_pricing_rules_version_positive check (version > 0)
);

create index delivery_pricing_rules_store_active_idx
  on private.delivery_pricing_rules(store_id, currency, is_active, created_at desc);
create index delivery_pricing_rules_partner_store_idx
  on private.delivery_pricing_rules(partner_id, store_id);

create table private.order_delivery_financial_snapshots (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null,
  order_id bigint not null,
  store_id uuid not null,
  pricing_rule_id uuid not null,
  pricing_rule_version integer not null,
  rule_name text not null,
  partner_id uuid null,
  currency text not null,
  customer_charge numeric(12,2) not null,
  partner_payable numeric(12,2) not null,
  platform_commission numeric(12,2) not null,
  request_id uuid not null,
  payload_hash text not null,
  created_by uuid null references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint order_delivery_financial_snapshots_delivery_fk
    foreign key (delivery_id, order_id, store_id)
    references private.order_deliveries(id, order_id, store_id) on delete restrict,
  constraint order_delivery_financial_snapshots_rule_fk
    foreign key (pricing_rule_id, store_id)
    references private.delivery_pricing_rules(id, store_id) on delete restrict,
  constraint order_delivery_financial_snapshots_partner_fk
    foreign key (partner_id, store_id)
    references private.store_delivery_partners(id, store_id) on delete restrict,
  constraint order_delivery_financial_snapshots_one_per_delivery unique (delivery_id),
  constraint order_delivery_financial_snapshots_request_unique unique (store_id, request_id),
  constraint order_delivery_financial_snapshots_currency_check check (currency ~ '^[A-Z]{3}$'),
  constraint order_delivery_financial_snapshots_amounts_nonnegative
    check (customer_charge >= 0 and partner_payable >= 0 and platform_commission >= 0),
  constraint order_delivery_financial_snapshots_split_balances
    check (customer_charge = partner_payable + platform_commission),
  constraint order_delivery_financial_snapshots_rule_version_positive check (pricing_rule_version > 0)
);

create index order_delivery_financial_snapshots_store_created_idx
  on private.order_delivery_financial_snapshots(store_id, created_at desc);
create index order_delivery_financial_snapshots_partner_idx
  on private.order_delivery_financial_snapshots(partner_id, store_id);

alter table private.delivery_pricing_rules enable row level security;
alter table private.order_delivery_financial_snapshots enable row level security;
revoke all on private.delivery_pricing_rules from public, anon, authenticated;
revoke all on private.order_delivery_financial_snapshots from public, anon, authenticated;
grant all on private.delivery_pricing_rules to service_role;
grant all on private.order_delivery_financial_snapshots to service_role;

create or replace function public.seller_create_delivery_pricing_rule(
  p_store_id uuid,
  p_request_id uuid,
  p_rule_name text,
  p_currency text,
  p_customer_charge numeric,
  p_partner_payable numeric,
  p_platform_commission numeric,
  p_partner_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_rule_id uuid;
  v_hash text;
  v_existing_hash text;
begin
  if v_actor is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_store_id is null or p_request_id is null then
    raise exception 'DELIVERY_PRICING_REQUIRED_FIELDS_MISSING';
  end if;
  if not private.store_has_permission(p_store_id, 'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;
  if length(btrim(coalesce(p_rule_name,''))) not between 2 and 120 then
    raise exception 'DELIVERY_PRICING_RULE_NAME_INVALID';
  end if;
  if p_currency is null or upper(btrim(p_currency)) !~ '^[A-Z]{3}$' then
    raise exception 'DELIVERY_PRICING_CURRENCY_INVALID';
  end if;
  if p_customer_charge is null or p_partner_payable is null or p_platform_commission is null
     or p_customer_charge < 0 or p_partner_payable < 0 or p_platform_commission < 0
     or round(p_customer_charge,2) <> p_customer_charge
     or round(p_partner_payable,2) <> p_partner_payable
     or round(p_platform_commission,2) <> p_platform_commission
     or p_customer_charge <> p_partner_payable + p_platform_commission then
    raise exception 'DELIVERY_PRICING_SPLIT_INVALID';
  end if;
  if p_partner_id is not null and not exists (
    select 1 from private.store_delivery_partners p
    where p.id=p_partner_id and p.store_id=p_store_id and p.is_active
  ) then
    raise exception 'DELIVERY_PARTNER_NOT_ACTIVE_FOR_STORE';
  end if;

  v_hash := md5(jsonb_build_object(
    'store_id',p_store_id,'rule_name',btrim(p_rule_name),
    'currency',upper(btrim(p_currency)),
    'customer_charge',p_customer_charge,
    'partner_payable',p_partner_payable,
    'platform_commission',p_platform_commission,
    'partner_id',p_partner_id
  )::text);

  perform pg_advisory_xact_lock(hashtextextended(p_store_id::text || ':' || p_request_id::text,0));
  select r.id,r.payload_hash into v_rule_id,v_existing_hash
  from private.delivery_pricing_rules r
  where r.store_id=p_store_id and r.request_id=p_request_id;

  if v_rule_id is not null then
    if v_existing_hash is distinct from v_hash then
      raise exception 'DELIVERY_PRICING_REQUEST_ID_PAYLOAD_MISMATCH';
    end if;
    return v_rule_id;
  end if;

  insert into private.delivery_pricing_rules(
    store_id,partner_id,rule_name,currency,customer_charge,
    partner_payable,platform_commission,request_id,payload_hash,created_by
  ) values (
    p_store_id,p_partner_id,btrim(p_rule_name),upper(btrim(p_currency)),
    p_customer_charge,p_partner_payable,p_platform_commission,
    p_request_id,v_hash,v_actor
  ) returning id into v_rule_id;

  return v_rule_id;
end;
$function$;

create or replace function public.seller_quote_order_delivery(
  p_store_id uuid,
  p_delivery_id uuid,
  p_rule_id uuid,
  p_request_id uuid
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_order_id bigint;
  v_delivery_partner_id uuid;
  v_delivery_status text;
  v_order_currency text;
  v_rule private.delivery_pricing_rules%rowtype;
  v_snapshot_id uuid;
  v_hash text;
  v_existing_hash text;
begin
  if v_actor is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_store_id is null or p_delivery_id is null or p_rule_id is null or p_request_id is null then
    raise exception 'DELIVERY_QUOTE_REQUIRED_FIELDS_MISSING';
  end if;
  if not private.store_has_permission(p_store_id, 'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;

  v_hash := md5(jsonb_build_object(
    'store_id',p_store_id,'delivery_id',p_delivery_id,'rule_id',p_rule_id
  )::text);

  perform pg_advisory_xact_lock(hashtextextended(p_store_id::text || ':' || p_request_id::text,0));
  select s.id,s.payload_hash into v_snapshot_id,v_existing_hash
  from private.order_delivery_financial_snapshots s
  where s.store_id=p_store_id and s.request_id=p_request_id;

  if v_snapshot_id is not null then
    if v_existing_hash is distinct from v_hash then
      raise exception 'DELIVERY_QUOTE_REQUEST_ID_PAYLOAD_MISMATCH';
    end if;
    return v_snapshot_id;
  end if;

  select d.order_id,d.partner_id,d.status,o.currency
    into v_order_id,v_delivery_partner_id,v_delivery_status,v_order_currency
  from private.order_deliveries d
  join public.orders o on o.id=d.order_id and o.store_id=d.store_id
  where d.id=p_delivery_id and d.store_id=p_store_id
  for update of d;

  if not found then raise exception 'DELIVERY_NOT_FOUND_FOR_STORE'; end if;
  if v_delivery_status not in ('planned','assigned') then
    raise exception 'DELIVERY_QUOTE_MUST_BE_SET_BEFORE_HANDOVER';
  end if;

  select * into v_rule
  from private.delivery_pricing_rules r
  where r.id=p_rule_id and r.store_id=p_store_id and r.is_active
  for share;

  if not found then raise exception 'DELIVERY_PRICING_RULE_NOT_ACTIVE'; end if;
  if v_rule.currency is distinct from upper(v_order_currency) then
    raise exception 'DELIVERY_PRICING_CURRENCY_ORDER_MISMATCH';
  end if;
  if v_rule.partner_id is not null and v_rule.partner_id is distinct from v_delivery_partner_id then
    raise exception 'DELIVERY_PRICING_PARTNER_MISMATCH';
  end if;

  if exists (
    select 1 from private.order_delivery_financial_snapshots s
    where s.delivery_id=p_delivery_id
  ) then
    raise exception 'DELIVERY_FINANCIAL_QUOTE_ALREADY_EXISTS';
  end if;

  insert into private.order_delivery_financial_snapshots(
    delivery_id,order_id,store_id,pricing_rule_id,pricing_rule_version,
    rule_name,partner_id,currency,customer_charge,partner_payable,
    platform_commission,request_id,payload_hash,created_by
  ) values (
    p_delivery_id,v_order_id,p_store_id,v_rule.id,v_rule.version,
    v_rule.rule_name,v_delivery_partner_id,v_rule.currency,
    v_rule.customer_charge,v_rule.partner_payable,v_rule.platform_commission,
    p_request_id,v_hash,v_actor
  ) returning id into v_snapshot_id;

  return v_snapshot_id;
end;
$function$;

revoke all on function public.seller_create_delivery_pricing_rule(uuid,uuid,text,text,numeric,numeric,numeric,uuid) from public, anon;
revoke all on function public.seller_quote_order_delivery(uuid,uuid,uuid,uuid) from public, anon;
grant execute on function public.seller_create_delivery_pricing_rule(uuid,uuid,text,text,numeric,numeric,numeric,uuid) to authenticated;
grant execute on function public.seller_quote_order_delivery(uuid,uuid,uuid,uuid) to authenticated;

comment on table private.delivery_pricing_rules is
  'Store-scoped, configurable delivery price splits. Values are immutable after creation; create a new named/versioned rule for changed terms.';
comment on table private.order_delivery_financial_snapshots is
  'Immutable per-delivery quote snapshot. This records quoted terms only; it does not prove collection or partner settlement.';
