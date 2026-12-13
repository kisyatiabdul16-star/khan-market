-- Enforce warehouse readiness before inventory can be consumed and an order completed.
create or replace function public.seller_complete_order_with_inventory_fulfillment(
  p_order_id bigint, p_request_id uuid
)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
  v_user_id uuid:=auth.uid(); v_store_id uuid; v_status text; v_owner_id uuid;
  v_existing public.order_inventory_operations%rowtype; v_operation_id uuid;
  v_allocation record; v_balance record; v_quantity bigint;
  v_fulfilled_allocations integer:=0; v_fulfilled_total bigint:=0;
  v_payload jsonb; v_result jsonb;
begin
  if v_user_id is null then raise exception 'AUTHENTICATION_REQUIRED' using errcode='42501'; end if;
  if p_order_id is null or p_order_id<=0 or p_request_id is null then
    raise exception 'INVALID_FULFILLMENT_REQUEST' using errcode='22023'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('order-fulfill:'||p_order_id::text,0));
  select o.store_id,o.status,s.owner_id into v_store_id,v_status,v_owner_id
  from public.orders o join public.stores s on s.id=o.store_id where o.id=p_order_id for update of o;
  if not found or v_store_id is null then raise exception 'ORDER_NOT_FOUND' using errcode='P0002'; end if;
  if not private.store_has_permission(v_store_id,'orders.manage') then
    raise exception 'STORE_PERMISSION_DENIED' using errcode='42501'; end if;
  v_payload:=pg_catalog.jsonb_build_object('order_id',p_order_id,'operation','fulfill');
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_store_id::text||':'||p_request_id::text,0));
  select * into v_existing from public.order_inventory_operations op
  where op.store_id=v_store_id and op.request_id=p_request_id;
  if found then
    if v_existing.operation_type<>'fulfill' or v_existing.request_payload is distinct from v_payload then
      raise exception 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD' using errcode='22023'; end if;
    return v_existing.result||pg_catalog.jsonb_build_object('replayed',true);
  end if;
  if v_status='completed' then
    select * into v_existing from public.order_inventory_operations op
    where op.store_id=v_store_id and op.operation_type='fulfill'
      and op.request_payload->>'order_id'=p_order_id::text and op.result->>'status'='completed'
    order by op.created_at desc limit 1;
    if found then return v_existing.result||pg_catalog.jsonb_build_object('replayed',true); end if;
    raise exception 'ORDER_ALREADY_COMPLETED_WITHOUT_FULFILLMENT_RECORD' using errcode='55000';
  end if;
  if v_status<>'accepted' then raise exception 'ORDER_NOT_ACCEPTED' using errcode='55000'; end if;
  if not exists(select 1 from public.order_item_inventory_allocations a
    where a.order_id=p_order_id and a.store_id=v_store_id
      and a.allocated_quantity>a.released_quantity+a.fulfilled_quantity) then
    raise exception 'ORDER_HAS_NO_ACTIVE_INVENTORY_RESERVATION' using errcode='55000'; end if;
  if exists(
    select 1 from public.order_item_inventory_allocations a
    left join public.order_fulfillment_tasks t on t.allocation_id=a.id
    where a.order_id=p_order_id and a.store_id=v_store_id
      and a.allocated_quantity>a.released_quantity+a.fulfilled_quantity
      and (t.id is null or t.status<>'ready_for_dispatch'
        or t.packed_quantity<>(a.allocated_quantity-a.released_quantity-a.fulfilled_quantity))
  ) then raise exception 'ORDER_FULFILLMENT_NOT_READY_FOR_DISPATCH' using errcode='55000'; end if;

  insert into public.order_inventory_operations(store_id,request_id,operation_type,request_payload,result,created_by)
  values(v_store_id,p_request_id,'fulfill',v_payload,pg_catalog.jsonb_build_object('status','processing'),v_user_id)
  returning id into v_operation_id;

  for v_allocation in
    select a.id,a.location_id,a.product_id,a.allocated_quantity,a.released_quantity,a.fulfilled_quantity
    from public.order_item_inventory_allocations a
    where a.order_id=p_order_id and a.store_id=v_store_id
    order by a.product_id,a.location_id,a.id for update
  loop
    v_quantity:=v_allocation.allocated_quantity-v_allocation.released_quantity-v_allocation.fulfilled_quantity;
    if v_quantity<=0 then continue; end if;
    select b.id,b.on_hand_units,b.reserved_units,b.blocked_units into v_balance
    from public.inventory_balances b where b.store_id=v_store_id
      and b.location_id=v_allocation.location_id and b.product_id=v_allocation.product_id for update;
    if not found then raise exception 'INVENTORY_BALANCE_NOT_FOUND: product %',v_allocation.product_id using errcode='23514'; end if;
    if v_balance.on_hand_units<v_quantity or v_balance.reserved_units<v_quantity then
      raise exception 'INVENTORY_RESERVATION_RECONCILIATION_FAILED: product %',v_allocation.product_id using errcode='23514'; end if;
    update public.inventory_balances b set on_hand_units=b.on_hand_units-v_quantity,
      reserved_units=b.reserved_units-v_quantity,updated_at=pg_catalog.now() where b.id=v_balance.id;
    insert into public.inventory_movements(store_id,location_id,product_id,movement_type,
      on_hand_delta,reserved_delta,blocked_delta,on_hand_before,on_hand_after,reserved_before,reserved_after,
      blocked_before,blocked_after,request_id,reference_type,reference_id,description,created_by)
    values(v_store_id,v_allocation.location_id,v_allocation.product_id,'fulfillment',-v_quantity,-v_quantity,0,
      v_balance.on_hand_units,v_balance.on_hand_units-v_quantity,v_balance.reserved_units,
      v_balance.reserved_units-v_quantity,v_balance.blocked_units,v_balance.blocked_units,
      gen_random_uuid(),'order_fulfillment',p_order_id::text,'Order fulfillment #'||p_order_id::text,v_user_id);
    update public.order_item_inventory_allocations a set fulfilled_quantity=a.fulfilled_quantity+v_quantity,
      updated_at=pg_catalog.now() where a.id=v_allocation.id;
    insert into public.order_inventory_allocation_events(allocation_id,order_id,store_id,operation_id,event_type,quantity,performed_by)
    values(v_allocation.id,p_order_id,v_store_id,v_operation_id,'fulfilled',v_quantity,v_user_id);
    v_fulfilled_allocations:=v_fulfilled_allocations+1; v_fulfilled_total:=v_fulfilled_total+v_quantity;
  end loop;
  if v_fulfilled_allocations=0 then raise exception 'NO_REMAINING_INVENTORY_TO_FULFILL' using errcode='55000'; end if;
  update public.orders set status='completed' where id=p_order_id and store_id=v_store_id and status='accepted';
  if not found then raise exception 'ORDER_STATUS_CHANGED_DURING_FULFILLMENT' using errcode='40001'; end if;
  v_result:=pg_catalog.jsonb_build_object('success',true,'order_id',p_order_id,'store_id',v_store_id,
    'status','completed','fulfilled_allocations',v_fulfilled_allocations,'fulfilled_units',v_fulfilled_total,'replayed',false);
  update public.order_inventory_operations set result=v_result where id=v_operation_id;
  return v_result;
end;
$function$;

-- Prevent the legacy status RPC from bypassing inventory fulfillment.
create or replace function public.seller_update_order_status(p_order_id bigint,p_new_status text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_user_id uuid:=auth.uid();v_store_id uuid;v_current_status text;
begin
  if v_user_id is null then raise exception 'AUTHENTICATION_REQUIRED' using errcode='42501'; end if;
  if p_order_id is null or p_order_id<=0 then raise exception 'INVALID_ORDER_ID' using errcode='22023'; end if;
  if p_new_status is distinct from 'accepted' then
    raise exception 'ORDER_COMPLETION_REQUIRES_FULFILLMENT_RPC' using errcode='55000'; end if;
  select o.store_id,o.status into v_store_id,v_current_status from public.orders o where o.id=p_order_id for update;
  if not found then raise exception 'ORDER_NOT_FOUND' using errcode='P0002'; end if;
  if not private.store_has_permission(v_store_id,'orders.manage') then
    raise exception 'ORDER_ACCESS_DENIED' using errcode='42501'; end if;
  if v_current_status='accepted' then
    return pg_catalog.jsonb_build_object('success',true,'order_id',p_order_id,'status',v_current_status,'replayed',true);
  end if;
  if v_current_status<>'pending' then raise exception 'INVALID_ORDER_TRANSITION' using errcode='55000'; end if;
  update public.orders set status='accepted' where id=p_order_id and store_id=v_store_id;
  return pg_catalog.jsonb_build_object('success',true,'order_id',p_order_id,'status','accepted','replayed',false);
end;
$function$;

-- Serialize idempotency keys across allocations in the same store.
create or replace function public.seller_update_fulfillment_task(
 p_allocation_id uuid,p_action text,p_request_id uuid,p_confirmed_quantity bigint default null
) returns jsonb language plpgsql security definer set search_path=''
as $$
declare
 v_actor uuid:=auth.uid();v_order_id bigint;v_store_id uuid;v_order_status text;v_outstanding bigint;
 v_task public.order_fulfillment_tasks%rowtype;v_existing public.order_fulfillment_task_events%rowtype;
 v_payload jsonb;v_result jsonb;
begin
 if v_actor is null then raise exception 'AUTHENTICATION_REQUIRED' using errcode='42501'; end if;
 if p_allocation_id is null or p_request_id is null or p_action not in
 ('start_picking','confirm_picked','start_packing','confirm_packed','ready_for_dispatch') then
 raise exception 'INVALID_FULFILLMENT_TASK_REQUEST' using errcode='22023'; end if;
 select a.order_id,a.store_id,a.allocated_quantity-a.released_quantity-a.fulfilled_quantity,o.status
 into v_order_id,v_store_id,v_outstanding,v_order_status
 from public.order_item_inventory_allocations a join public.orders o on o.id=a.order_id and o.store_id=a.store_id
 where a.id=p_allocation_id;
 if not found then raise exception 'FULFILLMENT_ALLOCATION_NOT_FOUND' using errcode='P0002'; end if;
 if not private.store_has_permission(v_store_id,'orders.fulfillment_process') then
  raise exception 'STORE_PERMISSION_DENIED' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('fulfillment-task:'||p_allocation_id::text,0));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_store_id::text||':'||p_request_id::text,0));
 v_payload:=pg_catalog.jsonb_build_object('allocation_id',p_allocation_id,'action',p_action,'confirmed_quantity',p_confirmed_quantity);
 select * into v_existing from public.order_fulfillment_task_events e where e.store_id=v_store_id and e.request_id=p_request_id;
 if found then
  if v_existing.allocation_id<>p_allocation_id or v_existing.action<>p_action or v_existing.request_payload is distinct from v_payload then
   raise exception 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD' using errcode='22023'; end if;
  return v_existing.result||pg_catalog.jsonb_build_object('replayed',true);
 end if;
 perform 1 from public.orders o where o.id=v_order_id and o.store_id=v_store_id for update;
 select a.allocated_quantity-a.released_quantity-a.fulfilled_quantity into v_outstanding
 from public.order_item_inventory_allocations a where a.id=p_allocation_id for update;
 select o.status into v_order_status from public.orders o where o.id=v_order_id and o.store_id=v_store_id;
 if v_order_status<>'accepted' then raise exception 'ORDER_NOT_ACCEPTED_FOR_FULFILLMENT' using errcode='55000'; end if;
 if v_outstanding<=0 then raise exception 'NO_OUTSTANDING_RESERVED_QUANTITY' using errcode='55000'; end if;
 insert into public.order_fulfillment_tasks(allocation_id,order_id,store_id)
 values(p_allocation_id,v_order_id,v_store_id) on conflict(allocation_id) do nothing;
 select * into v_task from public.order_fulfillment_tasks t where t.allocation_id=p_allocation_id for update;
 case p_action
 when 'start_picking' then
  if v_task.status<>'pending' then raise exception 'INVALID_TASK_TRANSITION: % -> picking',v_task.status using errcode='55000'; end if;
  update public.order_fulfillment_tasks set status='picking',assigned_to=v_actor,started_picking_at=now(),updated_at=now() where id=v_task.id;
 when 'confirm_picked' then
  if v_task.status<>'picking' or v_task.assigned_to is distinct from v_actor then raise exception 'PICKING_TASK_NOT_ASSIGNED_TO_ACTOR' using errcode='42501'; end if;
  if p_confirmed_quantity is null or p_confirmed_quantity<>v_outstanding then raise exception 'PICKED_QUANTITY_MUST_MATCH_RESERVED_OUTSTANDING_QUANTITY' using errcode='23514'; end if;
  update public.order_fulfillment_tasks set status='picked',picked_quantity=p_confirmed_quantity,picked_at=now(),updated_at=now() where id=v_task.id;
 when 'start_packing' then
  if v_task.status<>'picked' then raise exception 'INVALID_TASK_TRANSITION: % -> packing',v_task.status using errcode='55000'; end if;
  update public.order_fulfillment_tasks set status='packing',started_packing_at=now(),updated_at=now() where id=v_task.id;
 when 'confirm_packed' then
  if v_task.status<>'packing' then raise exception 'INVALID_TASK_TRANSITION: % -> packed',v_task.status using errcode='55000'; end if;
  update public.order_fulfillment_tasks set status='packed',packed_quantity=v_task.picked_quantity,packed_at=now(),updated_at=now() where id=v_task.id;
 when 'ready_for_dispatch' then
  if v_task.status<>'packed' or v_task.packed_quantity<>v_outstanding then raise exception 'TASK_MUST_BE_FULLY_PACKED_BEFORE_DISPATCH' using errcode='55000'; end if;
  update public.order_fulfillment_tasks set status='ready_for_dispatch',ready_at=now(),updated_at=now() where id=v_task.id;
 end case;
 select * into v_task from public.order_fulfillment_tasks t where t.id=v_task.id;
 v_result:=pg_catalog.jsonb_build_object('success',true,'task_id',v_task.id,'allocation_id',p_allocation_id,'order_id',v_order_id,
 'status',v_task.status,'picked_quantity',v_task.picked_quantity,'packed_quantity',v_task.packed_quantity,
 'outstanding_quantity',v_outstanding,'replayed',false);
 insert into public.order_fulfillment_task_events(task_id,allocation_id,order_id,store_id,request_id,action,request_payload,result,performed_by)
 values(v_task.id,p_allocation_id,v_order_id,v_store_id,p_request_id,p_action,v_payload,v_result,v_actor);
 return v_result;
end;
$$;
revoke all on function public.seller_update_fulfillment_task(uuid,text,uuid,bigint) from public,anon;
grant execute on function public.seller_update_fulfillment_task(uuid,text,uuid,bigint) to authenticated;
