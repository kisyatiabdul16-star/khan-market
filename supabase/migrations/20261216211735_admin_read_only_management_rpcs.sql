create or replace function public.admin_list_stores(p_limit integer default 50)
returns table (
  store_id uuid,
  store_name text,
  owner_id uuid,
  phone text,
  location text,
  is_open boolean,
  created_at timestamptz,
  published_product_count bigint,
  total_product_count bigint
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 100);
begin
  if auth.uid() is null
     or not exists (
       select 1 from public.admins a where a.user_id = auth.uid()
     ) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;

  return query
  select
    s.id,
    s.store_name,
    s.owner_id,
    s.phone,
    s.location,
    s.is_open,
    s.created_at,
    count(p.id) filter (where p.archived_at is null and p.is_published is true),
    count(p.id)
  from public.stores s
  left join public.products p on p.store_id = s.id
  group by s.id, s.store_name, s.owner_id, s.phone, s.location, s.is_open, s.created_at
  order by s.created_at desc
  limit v_limit;
end;
$function$;

revoke all on function public.admin_list_stores(integer) from public, anon;
grant execute on function public.admin_list_stores(integer) to authenticated;

comment on function public.admin_list_stores(integer) is
'Admin-only read endpoint for store overview. Requires an authenticated user present in public.admins. Returns store contact/location and product counts only.';

create or replace function public.admin_list_support_tickets(p_limit integer default 50)
returns table (
  ticket_id uuid,
  user_id uuid,
  category text,
  subject text,
  message text,
  status text,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 100);
begin
  if auth.uid() is null
     or not exists (
       select 1 from public.admins a where a.user_id = auth.uid()
     ) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;

  return query
  select
    t.id,
    t.user_id,
    t.category,
    t.subject,
    t.message,
    t.status,
    t.created_at
  from public.seller_support_tickets t
  order by t.created_at desc
  limit v_limit;
end;
$function$;

revoke all on function public.admin_list_support_tickets(integer) from public, anon;
grant execute on function public.admin_list_support_tickets(integer) to authenticated;

comment on function public.admin_list_support_tickets(integer) is
'Admin-only read endpoint for seller support tickets. Requires an authenticated user present in public.admins. Read-only; ticket status changes are not exposed by this function.';
