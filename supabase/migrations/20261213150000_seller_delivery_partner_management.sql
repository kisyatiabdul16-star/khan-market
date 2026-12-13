-- Store-scoped manual delivery partner registry with append-only change events.
create table private.store_delivery_partner_events (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null,
  partner_id uuid not null,
  request_id uuid not null,
  event_type text not null check (event_type in (
    'partner_created','partner_updated','partner_activated','partner_deactivated'
  )),
  payload_hash text not null,
  performed_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint store_delivery_partner_events_partner_fk
    foreign key (partner_id,store_id)
    references private.store_delivery_partners(id,store_id) on delete restrict,
  constraint store_delivery_partner_events_request_unique unique (store_id,request_id)
);

create index store_delivery_partner_events_partner_idx
  on private.store_delivery_partner_events (store_id,partner_id,created_at desc);
create index store_delivery_partner_events_performed_by_idx
  on private.store_delivery_partner_events (performed_by);

alter table private.store_delivery_partner_events enable row level security;
revoke all on table private.store_delivery_partner_events from public,anon,authenticated,service_role;

create trigger store_delivery_partner_events_append_only
before update or delete or truncate on private.store_delivery_partner_events
for each statement execute function private.prevent_permission_audit_mutation();

create or replace function public.seller_get_delivery_partners(p_store_id uuid)
returns table (
  id uuid,
  display_name text,
  contact_name text,
  contact_phone text,
  tracking_url_template text,
  is_active boolean,
  created_at timestamptz,
  updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path=''
as $$
begin
  if auth.uid() is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_store_id is null or not private.store_has_permission(p_store_id,'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;

  return query
  select p.id,p.display_name,p.contact_name,p.contact_phone,
         p.tracking_url_template,p.is_active,p.created_at,p.updated_at
  from private.store_delivery_partners p
  where p.store_id=p_store_id
  order by p.is_active desc,p.display_name asc,p.created_at desc;
end;
$$;
revoke all on function public.seller_get_delivery_partners(uuid) from public,anon;
grant execute on function public.seller_get_delivery_partners(uuid) to authenticated;

create or replace function public.seller_create_delivery_partner(
  p_store_id uuid,
  p_request_id uuid,
  p_display_name text,
  p_contact_name text default null,
  p_contact_phone text default null,
  p_tracking_url_template text default null
)
returns uuid
language plpgsql
security definer
set search_path=''
as $$
declare
  v_actor uuid:=auth.uid();
  v_partner_id uuid;
  v_hash text;
  v_existing_hash text;
  v_existing_partner uuid;
begin
  if v_actor is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_store_id is null or p_request_id is null then raise exception 'DELIVERY_PARTNER_REQUIRED_FIELDS_MISSING'; end if;
  if not private.store_has_permission(p_store_id,'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;
  if length(btrim(coalesce(p_display_name,''))) not between 2 and 120 then
    raise exception 'DELIVERY_PARTNER_NAME_INVALID';
  end if;
  if length(coalesce(p_contact_name,''))>120 or length(coalesce(p_contact_phone,''))>40
     or length(coalesce(p_tracking_url_template,''))>500 then
    raise exception 'DELIVERY_PARTNER_FIELD_TOO_LONG';
  end if;
  if nullif(btrim(p_tracking_url_template),'') is not null
     and btrim(p_tracking_url_template) !~ '^https://' then
    raise exception 'DELIVERY_PARTNER_TRACKING_URL_MUST_USE_HTTPS';
  end if;

  v_hash:=md5(jsonb_build_object(
    'store_id',p_store_id,'display_name',btrim(p_display_name),
    'contact_name',nullif(btrim(p_contact_name),''),'contact_phone',nullif(btrim(p_contact_phone),''),
    'tracking_url_template',nullif(btrim(p_tracking_url_template),'')
  )::text);
  perform pg_advisory_xact_lock(hashtextextended(p_store_id::text||':'||p_request_id::text,0));

  select e.partner_id,e.payload_hash into v_existing_partner,v_existing_hash
  from private.store_delivery_partner_events e
  where e.store_id=p_store_id and e.request_id=p_request_id;
  if v_existing_partner is not null then
    if v_existing_hash is distinct from v_hash then
      raise exception 'DELIVERY_PARTNER_REQUEST_ID_PAYLOAD_MISMATCH';
    end if;
    return v_existing_partner;
  end if;

  insert into private.store_delivery_partners(
    store_id,display_name,partner_type,contact_name,contact_phone,
    tracking_url_template,is_active,created_by
  ) values (
    p_store_id,btrim(p_display_name),'manual',nullif(btrim(p_contact_name),''),
    nullif(btrim(p_contact_phone),''),nullif(btrim(p_tracking_url_template),''),true,v_actor
  ) returning id into v_partner_id;

  insert into private.store_delivery_partner_events(
    store_id,partner_id,request_id,event_type,payload_hash,performed_by
  ) values(p_store_id,v_partner_id,p_request_id,'partner_created',v_hash,v_actor);

  return v_partner_id;
end;
$$;
revoke all on function public.seller_create_delivery_partner(uuid,uuid,text,text,text,text) from public,anon;
grant execute on function public.seller_create_delivery_partner(uuid,uuid,text,text,text,text) to authenticated;

create or replace function public.seller_update_delivery_partner(
  p_store_id uuid,
  p_partner_id uuid,
  p_request_id uuid,
  p_display_name text,
  p_contact_name text default null,
  p_contact_phone text default null,
  p_tracking_url_template text default null,
  p_is_active boolean default true
)
returns uuid
language plpgsql
security definer
set search_path=''
as $$
declare
  v_actor uuid:=auth.uid();
  v_existing_hash text;
  v_hash text;
  v_existing_partner uuid;
  v_locked_partner uuid;
  v_old_active boolean;
  v_event_type text;
begin
  if v_actor is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_store_id is null or p_partner_id is null or p_request_id is null or p_is_active is null then
    raise exception 'DELIVERY_PARTNER_REQUIRED_FIELDS_MISSING';
  end if;
  if not private.store_has_permission(p_store_id,'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;
  if length(btrim(coalesce(p_display_name,''))) not between 2 and 120 then
    raise exception 'DELIVERY_PARTNER_NAME_INVALID';
  end if;
  if length(coalesce(p_contact_name,''))>120 or length(coalesce(p_contact_phone,''))>40
     or length(coalesce(p_tracking_url_template,''))>500 then
    raise exception 'DELIVERY_PARTNER_FIELD_TOO_LONG';
  end if;
  if nullif(btrim(p_tracking_url_template),'') is not null
     and btrim(p_tracking_url_template) !~ '^https://' then
    raise exception 'DELIVERY_PARTNER_TRACKING_URL_MUST_USE_HTTPS';
  end if;

  v_hash:=md5(jsonb_build_object(
    'store_id',p_store_id,'partner_id',p_partner_id,'display_name',btrim(p_display_name),
    'contact_name',nullif(btrim(p_contact_name),''),'contact_phone',nullif(btrim(p_contact_phone),''),
    'tracking_url_template',nullif(btrim(p_tracking_url_template),''),'is_active',p_is_active
  )::text);

  perform pg_advisory_xact_lock(hashtextextended(p_store_id::text||':'||p_request_id::text,0));
  select e.partner_id,e.payload_hash into v_existing_partner,v_existing_hash
  from private.store_delivery_partner_events e
  where e.store_id=p_store_id and e.request_id=p_request_id;
  if v_existing_partner is not null then
    if v_existing_hash is distinct from v_hash then
      raise exception 'DELIVERY_PARTNER_REQUEST_ID_PAYLOAD_MISMATCH';
    end if;
    return v_existing_partner;
  end if;

  select p.id,p.is_active into v_locked_partner,v_old_active
  from private.store_delivery_partners p
  where p.id=p_partner_id and p.store_id=p_store_id
  for update;
  if not found then raise exception 'DELIVERY_PARTNER_NOT_FOUND'; end if;

  update private.store_delivery_partners
  set display_name=btrim(p_display_name),
      contact_name=nullif(btrim(p_contact_name),''),
      contact_phone=nullif(btrim(p_contact_phone),''),
      tracking_url_template=nullif(btrim(p_tracking_url_template),''),
      is_active=p_is_active,
      updated_at=now()
  where id=p_partner_id and store_id=p_store_id;

  v_event_type:=case
    when v_old_active is distinct from p_is_active and p_is_active then 'partner_activated'
    when v_old_active is distinct from p_is_active and not p_is_active then 'partner_deactivated'
    else 'partner_updated'
  end;

  insert into private.store_delivery_partner_events(
    store_id,partner_id,request_id,event_type,payload_hash,performed_by
  ) values(p_store_id,p_partner_id,p_request_id,v_event_type,v_hash,v_actor);

  return p_partner_id;
end;
$$;
revoke all on function public.seller_update_delivery_partner(uuid,uuid,uuid,text,text,text,text,boolean) from public,anon;
grant execute on function public.seller_update_delivery_partner(uuid,uuid,uuid,text,text,text,text,boolean) to authenticated;
