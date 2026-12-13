-- Private proof-of-delivery evidence storage and verified delivery completion.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('khan-delivery-proofs','khan-delivery-proofs',false,5242880,array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict(id) do update set public=false,file_size_limit=5242880,allowed_mime_types=excluded.allowed_mime_types;

alter table private.order_delivery_proofs
  add column if not exists witness_name text,
  add column if not exists witness_contact text;

alter table private.order_delivery_proofs
  add constraint order_delivery_proofs_witness_name_check
  check (witness_name is null or (length(btrim(witness_name)) between 2 and 120));

create or replace function public.can_upload_delivery_proof(p_store_id uuid,p_delivery_id uuid)
returns boolean
language sql
stable
security definer
set search_path=''
as $$
  select auth.uid() is not null
    and private.store_has_permission(p_store_id,'delivery.proof.record')
    and exists(
      select 1 from private.order_deliveries d
      where d.id=p_delivery_id and d.store_id=p_store_id
        and d.status in ('in_transit','out_for_delivery','delivery_failed')
    );
$$;
revoke all on function public.can_upload_delivery_proof(uuid,uuid) from public,anon;
grant execute on function public.can_upload_delivery_proof(uuid,uuid) to authenticated;

drop policy if exists khan_delivery_proofs_upload on storage.objects;
create policy khan_delivery_proofs_upload
on storage.objects for insert to authenticated
with check (
  bucket_id='khan-delivery-proofs'
  and name ~ '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}/[A-Za-z0-9._-]{1,120}$'
  and public.can_upload_delivery_proof(split_part(name,'/',1)::uuid,split_part(name,'/',2)::uuid)
);

drop policy if exists khan_delivery_proofs_manager_read on storage.objects;
create policy khan_delivery_proofs_manager_read
on storage.objects for select to authenticated
using (
  bucket_id='khan-delivery-proofs'
  and name ~ '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}/[A-Za-z0-9._-]{1,120}$'
  and private.store_has_permission(split_part(name,'/',1)::uuid,'delivery.proof.view')
  and exists(
    select 1 from private.order_deliveries d
    where d.id=split_part(name,'/',2)::uuid and d.store_id=split_part(name,'/',1)::uuid
  )
);

drop policy if exists khan_delivery_proofs_no_update on storage.objects;
create policy khan_delivery_proofs_no_update
on storage.objects for update to authenticated
using(false) with check(false);

drop policy if exists khan_delivery_proofs_no_delete on storage.objects;
create policy khan_delivery_proofs_no_delete
on storage.objects for delete to authenticated
using(false);

create or replace function public.seller_record_order_delivery_proof(
  p_delivery_id uuid,
  p_request_id uuid,
  p_recipient_name text,
  p_recipient_relationship text,
  p_confirmation_method text,
  p_evidence_object_path text default null,
  p_confirmation_reference text default null,
  p_witness_name text default null,
  p_witness_contact text default null
)
returns uuid
language plpgsql
security definer
set search_path=''
as $$
declare
  v_actor uuid:=auth.uid();
  v_store_id uuid;
  v_order_id bigint;
  v_old_status text;
  v_proof_id uuid;
  v_hash text;
  v_existing_hash text;
  v_existing_proof uuid;
  v_mime text;
  v_size bigint;
begin
  if v_actor is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_delivery_id is null or p_request_id is null then raise exception 'DELIVERY_REQUIRED_FIELDS_MISSING'; end if;
  if length(btrim(coalesce(p_recipient_name,''))) not between 2 and 120 then raise exception 'RECIPIENT_NAME_INVALID'; end if;
  if p_confirmation_method not in ('signature','photo','manual_witness') then
    raise exception 'UNSUPPORTED_DELIVERY_CONFIRMATION_METHOD';
  end if;
  if length(coalesce(p_recipient_relationship,''))>80 or length(coalesce(p_confirmation_reference,''))>160
     or length(coalesce(p_witness_name,''))>120 or length(coalesce(p_witness_contact,''))>40 then
    raise exception 'DELIVERY_PROOF_FIELD_TOO_LONG';
  end if;

  select d.store_id,d.order_id,d.status into v_store_id,v_order_id,v_old_status
  from private.order_deliveries d where d.id=p_delivery_id for update;
  if not found then raise exception 'DELIVERY_NOT_FOUND'; end if;
  if not private.store_has_permission(v_store_id,'delivery.proof.record') then
    raise exception 'DELIVERY_PROOF_RECORD_PERMISSION_REQUIRED';
  end if;
  if v_old_status not in ('in_transit','out_for_delivery','delivery_failed') then
    raise exception 'DELIVERY_NOT_READY_FOR_PROOF';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_store_id::text||':'||p_request_id::text,0));
  v_hash:=md5(jsonb_build_object('delivery_id',p_delivery_id,'recipient',p_recipient_name,
    'relationship',p_recipient_relationship,'method',p_confirmation_method,
    'path',p_evidence_object_path,'reference',p_confirmation_reference,
    'witness',p_witness_name,'witness_contact',p_witness_contact)::text);

  select e.metadata->>'payload_hash' into v_existing_hash
  from private.order_delivery_events e
  where e.store_id=v_store_id and e.request_id=p_request_id;
  if v_existing_hash is not null then
    if v_existing_hash is distinct from v_hash then raise exception 'DELIVERY_REQUEST_ID_PAYLOAD_MISMATCH'; end if;
    select id into v_existing_proof from private.order_delivery_proofs where delivery_id=p_delivery_id;
    return v_existing_proof;
  end if;

  if p_confirmation_method in ('signature','photo') then
    if p_evidence_object_path is null
       or p_evidence_object_path !~ ('^'||v_store_id::text||'/'||p_delivery_id::text||'/[A-Za-z0-9._-]{1,120}$') then
      raise exception 'DELIVERY_EVIDENCE_PATH_INVALID';
    end if;
    select (o.metadata->>'mimetype'),nullif(o.metadata->>'size','')::bigint
      into v_mime,v_size
    from storage.objects o
    where o.bucket_id='khan-delivery-proofs' and o.name=p_evidence_object_path;
    if not found then raise exception 'DELIVERY_EVIDENCE_OBJECT_NOT_FOUND'; end if;
    if v_size is null or v_size<=0 or v_size>5242880 then raise exception 'DELIVERY_EVIDENCE_SIZE_INVALID'; end if;
    if (p_confirmation_method='photo' and v_mime not in ('image/jpeg','image/png','image/webp'))
       or (p_confirmation_method='signature' and v_mime not in ('image/png','image/jpeg')) then
      raise exception 'DELIVERY_EVIDENCE_MIME_INVALID';
    end if;
  elsif p_evidence_object_path is not null then
    raise exception 'MANUAL_WITNESS_MUST_NOT_ATTACH_FILE';
  end if;

  if p_confirmation_method='manual_witness' and length(btrim(coalesce(p_witness_name,'')))<2 then
    raise exception 'WITNESS_NAME_REQUIRED';
  end if;

  insert into private.order_delivery_proofs(
    delivery_id,order_id,store_id,recipient_name,recipient_relationship,
    confirmation_method,evidence_object_path,confirmation_reference,
    witness_name,witness_contact,recorded_by
  ) values(
    p_delivery_id,v_order_id,v_store_id,btrim(p_recipient_name),
    nullif(btrim(p_recipient_relationship),''),p_confirmation_method,
    p_evidence_object_path,nullif(btrim(p_confirmation_reference),''),
    nullif(btrim(p_witness_name),''),nullif(btrim(p_witness_contact),''),v_actor
  ) returning id into v_proof_id;

  update private.order_deliveries
  set status='delivered',delivered_at=now(),updated_at=now()
  where id=p_delivery_id;

  insert into private.order_delivery_events(
    delivery_id,order_id,store_id,request_id,event_type,from_status,to_status,
    performed_by,metadata
  ) values(
    p_delivery_id,v_order_id,v_store_id,p_request_id,'proof_recorded',
    v_old_status,'delivered',v_actor,
    jsonb_build_object('payload_hash',v_hash,'proof_id',v_proof_id,
      'confirmation_method',p_confirmation_method,'evidence_attached',p_evidence_object_path is not null)
  );
  return v_proof_id;
end;
$$;
revoke all on function public.seller_record_order_delivery_proof(uuid,uuid,text,text,text,text,text,text,text) from public,anon;
grant execute on function public.seller_record_order_delivery_proof(uuid,uuid,text,text,text,text,text,text,text) to authenticated;
