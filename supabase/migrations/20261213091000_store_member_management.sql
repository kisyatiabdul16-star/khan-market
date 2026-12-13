create or replace function public.seller_invite_store_member(
  p_store_id uuid,
  p_email text,
  p_role text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_user_id uuid;
  v_member_id uuid;
  v_existing_status text;
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_store_id is null or p_email is null or length(btrim(p_email)) < 5
     or position('@' in btrim(p_email)) < 2 then
    raise exception 'A valid account email is required' using errcode = '22023';
  end if;
  if p_role not in ('inventory_manager', 'warehouse_staff', 'auditor') then
    raise exception 'Unsupported store role' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.stores s
    where s.id = p_store_id and s.owner_id = v_actor
  ) then
    raise exception 'Only the store owner can invite team members' using errcode = '42501';
  end if;

  select u.id into v_user_id
  from auth.users u
  where lower(u.email) = lower(btrim(p_email))
  limit 1;

  if v_user_id is null then
    raise exception 'No Khan Market account matches that email. Ask the person to create an account first.' using errcode = 'P0002';
  end if;
  if v_user_id = v_actor then
    raise exception 'The store owner cannot be added as a team member' using errcode = '22023';
  end if;

  select m.id, m.status into v_member_id, v_existing_status
  from public.store_members m
  where m.store_id = p_store_id and m.user_id = v_user_id
  for update;

  if v_existing_status = 'active' then
    raise exception 'This account is already an active team member' using errcode = '23505';
  end if;

  if v_member_id is null then
    insert into public.store_members
      (store_id, user_id, role, status, invited_by, invited_at, accepted_at, created_at, updated_at)
    values
      (p_store_id, v_user_id, p_role, 'invited', v_actor, now(), null, now(), now())
    returning id into v_member_id;
  else
    update public.store_members
    set role = p_role,
        status = 'invited',
        invited_by = v_actor,
        invited_at = now(),
        accepted_at = null,
        updated_at = now()
    where id = v_member_id;
  end if;

  return v_member_id;
end;
$function$;

create or replace function public.seller_update_store_member(
  p_store_id uuid,
  p_member_id uuid,
  p_action text,
  p_role text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_member public.store_members%rowtype;
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if not exists (
    select 1 from public.stores s
    where s.id = p_store_id and s.owner_id = v_actor
  ) then
    raise exception 'Only the store owner can manage team members' using errcode = '42501';
  end if;

  select * into v_member
  from public.store_members m
  where m.id = p_member_id and m.store_id = p_store_id
  for update;

  if not found then
    raise exception 'Team member not found in this store' using errcode = 'P0002';
  end if;
  if v_member.user_id = v_actor then
    raise exception 'The store owner cannot modify their own membership' using errcode = '22023';
  end if;

  if p_action = 'set_role' then
    if p_role not in ('inventory_manager', 'warehouse_staff', 'auditor') then
      raise exception 'Unsupported store role' using errcode = '22023';
    end if;
    update public.store_members
    set role = p_role, updated_at = now()
    where id = p_member_id;
  elsif p_action = 'suspend' then
    update public.store_members
    set status = 'suspended', updated_at = now()
    where id = p_member_id and status <> 'suspended';
  elsif p_action = 'reactivate' then
    if v_member.status <> 'suspended' then
      raise exception 'Only suspended memberships can be reactivated' using errcode = '22023';
    end if;
    update public.store_members
    set status = 'active', accepted_at = coalesce(accepted_at, now()), updated_at = now()
    where id = p_member_id;
  else
    raise exception 'Unsupported team management action' using errcode = '22023';
  end if;

  return true;
end;
$function$;

create or replace function public.accept_store_invitation(p_store_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  update public.store_members
  set status = 'active', accepted_at = now(), updated_at = now()
  where store_id = p_store_id
    and user_id = v_actor
    and status = 'invited';

  if not found then
    raise exception 'No pending invitation exists for this account and store' using errcode = 'P0002';
  end if;

  return true;
end;
$function$;

revoke all on function public.seller_invite_store_member(uuid, text, text) from public, anon;
revoke all on function public.seller_update_store_member(uuid, uuid, text, text) from public, anon;
revoke all on function public.accept_store_invitation(uuid) from public, anon;
grant execute on function public.seller_invite_store_member(uuid, text, text) to authenticated;
grant execute on function public.seller_update_store_member(uuid, uuid, text, text) to authenticated;
grant execute on function public.accept_store_invitation(uuid) to authenticated;

comment on function public.seller_invite_store_member(uuid, text, text) is
'Owner-only invitation for an existing Khan Market account; invitation remains pending until the invited user accepts.';
comment on function public.seller_update_store_member(uuid, uuid, text, text) is
'Owner-only role and membership status management; membership rows are retained for auditability.';
comment on function public.accept_store_invitation(uuid) is
'Allows only the invited authenticated account to accept its own pending store invitation.';
