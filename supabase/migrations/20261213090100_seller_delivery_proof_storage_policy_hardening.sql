-- Keep Storage policies independent of direct access to private delivery tables.
create or replace function public.can_view_delivery_proof(p_store_id uuid,p_delivery_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
  select auth.uid() is not null
    and private.store_has_permission(p_store_id,'delivery.proof.view')
    and exists(select 1 from private.order_deliveries d where d.id=p_delivery_id and d.store_id=p_store_id);
$$;
revoke all on function public.can_view_delivery_proof(uuid,uuid) from public,anon;
grant execute on function public.can_view_delivery_proof(uuid,uuid) to authenticated;

drop policy if exists khan_delivery_proofs_manager_read on storage.objects;
create policy khan_delivery_proofs_manager_read on storage.objects for select to authenticated
using (
  bucket_id='khan-delivery-proofs'
  and name ~ '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}/[A-Za-z0-9._-]{1,120}$'
  and public.can_view_delivery_proof(split_part(name,'/',1)::uuid,split_part(name,'/',2)::uuid)
);
