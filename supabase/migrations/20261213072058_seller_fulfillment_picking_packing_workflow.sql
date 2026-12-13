-- Warehouse task state machine. Reserved stock is deducted only by the existing order fulfillment RPC.
insert into private.store_permission_catalog(permission_key,description,is_active)
values('orders.fulfillment_process','Advance privacy-safe warehouse picking and packing tasks',true)
on conflict(permission_key) do update set description=excluded.description,is_active=true;
insert into private.store_role_permissions(role_name,permission_key)
values('warehouse_staff','orders.fulfillment_process'),('inventory_manager','orders.fulfillment_process')
on conflict do nothing;

create table public.order_fulfillment_tasks(
 id uuid primary key default gen_random_uuid(),
 allocation_id uuid not null unique,
 order_id bigint not null,
 store_id uuid not null,
 status text not null default 'pending' check(status in('pending','picking','picked','packing','packed','ready_for_dispatch')),
 picked_quantity bigint not null default 0 check(picked_quantity>=0),
 packed_quantity bigint not null default 0 check(packed_quantity>=0 and packed_quantity<=picked_quantity),
 assigned_to uuid references auth.users(id) on delete set null,
 started_picking_at timestamptz,picked_at timestamptz,started_packing_at timestamptz,packed_at timestamptz,ready_at timestamptz,
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 constraint fulfillment_task_allocation_fk foreign key(allocation_id,order_id,store_id)
 references public.order_item_inventory_allocations(id,order_id,store_id) on delete restrict
);
create index order_fulfillment_tasks_store_status_idx on public.order_fulfillment_tasks(store_id,status,updated_at);
alter table public.order_fulfillment_tasks enable row level security;
revoke all on public.order_fulfillment_tasks from public,anon,authenticated;

create table public.order_fulfillment_task_events(
 id uuid primary key default gen_random_uuid(),
 task_id uuid not null references public.order_fulfillment_tasks(id) on delete restrict,
 allocation_id uuid not null,order_id bigint not null,store_id uuid not null,request_id uuid not null,
 action text not null check(action in('start_picking','confirm_picked','start_packing','confirm_packed','ready_for_dispatch')),
 request_payload jsonb not null check(jsonb_typeof(request_payload)='object'),
 result jsonb not null check(jsonb_typeof(result)='object'),
 performed_by uuid references auth.users(id) on delete set null,created_at timestamptz not null default now(),
 constraint fulfillment_task_events_request_unique unique(store_id,request_id)
);
create index order_fulfillment_task_events_order_idx on public.order_fulfillment_task_events(order_id,created_at);
alter table public.order_fulfillment_task_events enable row level security;
revoke all on public.order_fulfillment_task_events from public,anon,authenticated;

create or replace function public.prevent_fulfillment_task_event_mutation()
returns trigger language plpgsql set search_path=''
as $$ begin raise exception 'FULFILLMENT_TASK_EVENTS_ARE_APPEND_ONLY' using errcode='55000'; end; $$;
revoke all on function public.prevent_fulfillment_task_event_mutation() from public,anon,authenticated;
create trigger order_fulfillment_task_events_append_only before update or delete
on public.order_fulfillment_task_events for each row execute function public.prevent_fulfillment_task_event_mutation();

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
 insert into public.order_fulfillment_tasks(allocation_id,order_id,store_id) values(p_allocation_id,v_order_id,v_store_id) on conflict(allocation_id) do nothing;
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
end; $$;
revoke all on function public.seller_update_fulfillment_task(uuid,text,uuid,bigint) from public,anon;
grant execute on function public.seller_update_fulfillment_task(uuid,text,uuid,bigint) to authenticated;
comment on function public.seller_update_fulfillment_task(uuid,text,uuid,bigint) is
'Warehouse task state machine. Picking and packing never change inventory balances; existing order fulfillment performs the single stock deduction.';
