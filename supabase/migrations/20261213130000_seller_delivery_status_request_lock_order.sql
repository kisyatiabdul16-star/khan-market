-- Serialize delivery status changes by store-scoped request key before locking the delivery row.
-- This matches delivery creation and proof recording, preventing lock-order inversion.
create or replace function public.seller_update_order_delivery_status(
  p_delivery_id uuid,
  p_new_status text,
  p_request_id uuid,
  p_note text default null,
  p_location_label text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_store_id uuid;
  v_locked_store_id uuid;
  v_order_id bigint;
  v_old_status text;
  v_existing_hash text;
  v_hash text;
  v_existing_status text;
begin
  if v_actor is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_delivery_id is null or p_request_id is null then
    raise exception 'DELIVERY_REQUIRED_FIELDS_MISSING';
  end if;
  if p_new_status is null or p_new_status not in (
    'handed_over','in_transit','out_for_delivery','delivery_failed','returned','cancelled'
  ) then
    raise exception 'DELIVERY_STATUS_NOT_ALLOWED';
  end if;
  if length(coalesce(p_note,''))>1000 or length(coalesce(p_location_label,''))>160 then
    raise exception 'DELIVERY_EVENT_FIELD_TOO_LONG';
  end if;

  -- Read the tenant key without taking a row lock, then acquire the common
  -- request lock before any delivery-row lock (same order as proof recording).
  select d.store_id into v_store_id
  from private.order_deliveries d
  where d.id=p_delivery_id;
  if not found then raise exception 'DELIVERY_NOT_FOUND'; end if;
  if not private.store_has_permission(v_store_id,'delivery.handoff') then
    raise exception 'DELIVERY_HANDOFF_PERMISSION_REQUIRED';
  end if;

  v_hash:=md5(jsonb_build_object(
    'delivery_id',p_delivery_id,'new_status',p_new_status,
    'note',p_note,'location',p_location_label
  )::text);

  perform pg_advisory_xact_lock(hashtextextended(v_store_id::text || ':' || p_request_id::text,0));

  select d.store_id,d.order_id,d.status
    into v_locked_store_id,v_order_id,v_old_status
  from private.order_deliveries d
  where d.id=p_delivery_id
  for update;
  if not found then raise exception 'DELIVERY_NOT_FOUND'; end if;
  if v_locked_store_id is distinct from v_store_id then
    raise exception 'DELIVERY_STORE_CHANGED';
  end if;

  select e.metadata->>'payload_hash',e.to_status
    into v_existing_hash,v_existing_status
  from private.order_delivery_events e
  where e.store_id=v_store_id and e.request_id=p_request_id;

  if v_existing_hash is not null then
    if v_existing_hash is distinct from v_hash then
      raise exception 'DELIVERY_REQUEST_ID_PAYLOAD_MISMATCH';
    end if;
    return v_existing_status;
  end if;

  if not (
    (p_new_status='handed_over' and v_old_status in ('planned','assigned')) or
    (p_new_status='in_transit' and v_old_status='handed_over') or
    (p_new_status='out_for_delivery' and v_old_status='in_transit') or
    (p_new_status='delivery_failed' and v_old_status in ('handed_over','in_transit','out_for_delivery')) or
    (p_new_status='returned' and v_old_status in ('delivery_failed','out_for_delivery')) or
    (p_new_status='cancelled' and v_old_status in ('planned','assigned'))
  ) then
    raise exception 'INVALID_DELIVERY_STATUS_TRANSITION';
  end if;

  update private.order_deliveries
  set status=p_new_status,
      handed_over_at=case when p_new_status='handed_over' then now() else handed_over_at end,
      updated_at=now()
  where id=p_delivery_id;

  insert into private.order_delivery_events(
    delivery_id,order_id,store_id,request_id,event_type,from_status,to_status,
    note,location_label,performed_by,metadata
  ) values (
    p_delivery_id,v_order_id,v_store_id,p_request_id,p_new_status,v_old_status,p_new_status,
    nullif(btrim(p_note),''),nullif(btrim(p_location_label),''),v_actor,
    jsonb_build_object('payload_hash',v_hash)
  );

  return p_new_status;
end;
$$;

revoke all on function public.seller_update_order_delivery_status(uuid,text,uuid,text,text) from public,anon;
grant execute on function public.seller_update_order_delivery_status(uuid,text,uuid,text,text) to authenticated;
