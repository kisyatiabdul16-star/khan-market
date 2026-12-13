-- Permission-checked delivery creation RPC.
-- Delivery starts only after order fulfillment has consumed reserved stock.
create or replace function public.seller_create_order_delivery(
  p_store_id uuid,
  p_order_id bigint,
  p_items jsonb,
  p_request_id uuid,
  p_partner_id uuid default null,
  p_tracking_reference text default null,
  p_tracking_url text default null,
  p_driver_name text default null,
  p_driver_phone text default null,
  p_dispatch_note text default null,
  p_estimated_delivery_at timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_delivery_id uuid;
  v_order_status text;
  v_hash text;
  v_existing_hash text;
  v_existing_delivery uuid;
  v_item jsonb;
  v_allocation_id uuid;
  v_quantity bigint;
  v_fulfilled bigint;
  v_already_assigned bigint;
  v_count integer := 0;
begin
  if v_actor is null then
    raise exception 'AUTHENTICATION_REQUIRED';
  end if;
  if p_request_id is null or p_store_id is null or p_order_id is null then
    raise exception 'DELIVERY_REQUIRED_FIELDS_MISSING';
  end if;
  if not private.store_has_permission(p_store_id, 'delivery.manage') then
    raise exception 'DELIVERY_MANAGE_PERMISSION_REQUIRED';
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'DELIVERY_ITEMS_REQUIRED';
  end if;
  if p_tracking_url is not null and p_tracking_url !~ '^https://' then
    raise exception 'TRACKING_URL_MUST_USE_HTTPS';
  end if;
  if length(coalesce(p_tracking_reference,'')) > 160
     or length(coalesce(p_driver_name,'')) > 120
     or length(coalesce(p_driver_phone,'')) > 40
     or length(coalesce(p_dispatch_note,'')) > 1000 then
    raise exception 'DELIVERY_FIELD_TOO_LONG';
  end if;

  v_hash := md5(jsonb_build_object(
    'store_id',p_store_id,'order_id',p_order_id,'items',p_items,
    'partner_id',p_partner_id,'tracking_reference',p_tracking_reference,
    'tracking_url',p_tracking_url,'driver_name',p_driver_name,
    'driver_phone',p_driver_phone,'dispatch_note',p_dispatch_note,
    'estimated_delivery_at',p_estimated_delivery_at
  )::text);

  perform pg_advisory_xact_lock(hashtextextended(p_store_id::text || ':' || p_request_id::text, 0));

  select e.delivery_id, e.metadata->>'payload_hash'
    into v_existing_delivery, v_existing_hash
  from private.order_delivery_events e
  where e.store_id = p_store_id and e.request_id = p_request_id;

  if v_existing_delivery is not null then
    if v_existing_hash is distinct from v_hash then
      raise exception 'DELIVERY_REQUEST_ID_PAYLOAD_MISMATCH';
    end if;
    return v_existing_delivery;
  end if;

  select o.status into v_order_status
  from public.orders o
  where o.id = p_order_id and o.store_id = p_store_id
  for update;

  if not found then
    raise exception 'ORDER_NOT_FOUND_FOR_STORE';
  end if;
  if v_order_status <> 'completed' then
    raise exception 'ORDER_MUST_BE_COMPLETED_BEFORE_DELIVERY';
  end if;

  if p_partner_id is not null and not exists (
    select 1 from private.store_delivery_partners p
    where p.id = p_partner_id and p.store_id = p_store_id and p.is_active
  ) then
    raise exception 'DELIVERY_PARTNER_NOT_ACTIVE_FOR_STORE';
  end if;

  -- Lock all requested allocations in deterministic UUID order before checking quantities.
  for v_item in
    select value from jsonb_array_elements(p_items)
    order by (value->>'allocation_id')::uuid
  loop
    v_count := v_count + 1;
    if coalesce(v_item->>'allocation_id','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]*$' then
      raise exception 'DELIVERY_ITEM_INVALID';
    end if;
    v_allocation_id := (v_item->>'allocation_id')::uuid;
    v_quantity := (v_item->>'quantity')::bigint;

    if exists (
      select 1 from jsonb_array_elements(p_items) x
      where x->>'allocation_id' = v_allocation_id::text
      group by x->>'allocation_id' having count(*) > 1
    ) then
      raise exception 'DUPLICATE_DELIVERY_ALLOCATION';
    end if;

    select a.fulfilled_quantity into v_fulfilled
    from public.order_item_inventory_allocations a
    where a.id = v_allocation_id and a.order_id = p_order_id and a.store_id = p_store_id
    for update;

    if not found or v_fulfilled <= 0 then
      raise exception 'DELIVERY_ALLOCATION_NOT_FULFILLED';
    end if;

    select coalesce(sum(di.quantity),0) into v_already_assigned
    from private.order_delivery_items di
    join private.order_deliveries d on d.id = di.delivery_id
    where di.allocation_id = v_allocation_id
      and di.order_id = p_order_id and di.store_id = p_store_id
      and d.status not in ('cancelled','returned');

    if v_already_assigned + v_quantity > v_fulfilled then
      raise exception 'DELIVERY_QUANTITY_EXCEEDS_FULFILLED_QUANTITY';
    end if;
  end loop;

  insert into private.order_deliveries (
    order_id,store_id,partner_id,status,tracking_reference,tracking_url,
    driver_name,driver_phone,dispatch_note,estimated_delivery_at,created_by
  ) values (
    p_order_id,p_store_id,p_partner_id,
    case when p_partner_id is null then 'planned' else 'assigned' end,
    nullif(btrim(p_tracking_reference),''),nullif(btrim(p_tracking_url),''),
    nullif(btrim(p_driver_name),''),nullif(btrim(p_driver_phone),''),
    nullif(btrim(p_dispatch_note),''),p_estimated_delivery_at,v_actor
  ) returning id into v_delivery_id;

  insert into private.order_delivery_items(delivery_id,order_id,store_id,allocation_id,quantity)
  select v_delivery_id,p_order_id,p_store_id,
         (value->>'allocation_id')::uuid,(value->>'quantity')::bigint
  from jsonb_array_elements(p_items);

  insert into private.order_delivery_events(
    delivery_id,order_id,store_id,request_id,event_type,to_status,
    note,performed_by,metadata
  ) values (
    v_delivery_id,p_order_id,p_store_id,p_request_id,'delivery_created',
    case when p_partner_id is null then 'planned' else 'assigned' end,
    nullif(btrim(p_dispatch_note),''),v_actor,
    jsonb_build_object('payload_hash',v_hash,'item_count',v_count)
  );

  return v_delivery_id;
end;
$$;

revoke all on function public.seller_create_order_delivery(uuid,bigint,jsonb,uuid,uuid,text,text,text,text,text,timestamptz) from public, anon;
grant execute on function public.seller_create_order_delivery(uuid,bigint,jsonb,uuid,uuid,text,text,text,text,text,timestamptz) to authenticated;
