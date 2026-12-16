create policy "Admins can view all stores"
on public.stores
for select
to authenticated
using (
  exists (
    select 1
    from public.admins a
    where a.user_id = (select auth.uid())
  )
);

create policy "Admins can view all products"
on public.products
for select
to authenticated
using (
  exists (
    select 1
    from public.admins a
    where a.user_id = (select auth.uid())
  )
);

create policy "Admins can view all support tickets"
on public.seller_support_tickets
for select
to authenticated
using (
  exists (
    select 1
    from public.admins a
    where a.user_id = (select auth.uid())
  )
);

alter function public.admin_list_stores(integer) security invoker;
alter function public.admin_list_support_tickets(integer) security invoker;

comment on policy "Admins can view all stores" on public.stores is
'Allows only authenticated users with a matching public.admins row to read all stores.';
comment on policy "Admins can view all products" on public.products is
'Allows only authenticated users with a matching public.admins row to read products for admin management and counts.';
comment on policy "Admins can view all support tickets" on public.seller_support_tickets is
'Allows only authenticated users with a matching public.admins row to read support tickets.';
