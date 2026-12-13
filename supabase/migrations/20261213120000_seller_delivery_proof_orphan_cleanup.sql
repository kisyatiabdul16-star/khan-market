-- Permit deletion only for uploaded delivery evidence that was never attached to a proof.
-- Linked proof evidence remains immutable, including after delivery completion.
create or replace function public.can_delete_unattached_delivery_proof(
  p_store_id uuid,
  p_delivery_id uuid,
  p_object_name text
)
returns boolean
language sql
stable
security definer
set search_path=''
as $$
  select auth.uid() is not null
    and p_store_id is not null
    and p_delivery_id is not null
    and p_object_name is not null
    and p_object_name ~ ('^'||p_store_id::text||'/'||p_delivery_id::text||'/[A-Za-z0-9._-]{1,120}$')
    and private.store_has_permission(p_store_id,'delivery.proof.record')
    and exists (
      select 1
      from private.order_deliveries d
      where d.id=p_delivery_id
        and d.store_id=p_store_id
        and d.status in ('in_transit','out_for_delivery','delivery_failed')
    )
    and not exists (
      select 1
      from private.order_delivery_proofs p
      where p.delivery_id=p_delivery_id
        and p.store_id=p_store_id
        and p.evidence_object_path=p_object_name
    );
$$;

revoke all on function public.can_delete_unattached_delivery_proof(uuid,uuid,text) from public,anon;
grant execute on function public.can_delete_unattached_delivery_proof(uuid,uuid,text) to authenticated;

drop policy if exists khan_delivery_proofs_no_delete on storage.objects;
drop policy if exists khan_delivery_proofs_orphan_cleanup on storage.objects;
create policy khan_delivery_proofs_orphan_cleanup
on storage.objects for delete to authenticated
using (
  bucket_id='khan-delivery-proofs'
  and name ~ '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}/[A-Za-z0-9._-]{1,120}$'
  and public.can_delete_unattached_delivery_proof(
    split_part(name,'/',1)::uuid,
    split_part(name,'/',2)::uuid,
    name
  )
);
