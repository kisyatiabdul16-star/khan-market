-- Restrict delivery proof evidence to the image formats accepted by the Seller Dashboard.
-- Keep the bucket private and retain the existing 5 MiB per-object limit.
update storage.buckets
set allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp']::text[],
    file_size_limit = 5242880,
    public = false
where id = 'khan-delivery-proofs';

do $$
declare
  v_public boolean;
  v_limit bigint;
  v_mimes text[];
begin
  select public, file_size_limit, allowed_mime_types
    into v_public, v_limit, v_mimes
  from storage.buckets
  where id = 'khan-delivery-proofs';

  if not found then
    raise exception 'DELIVERY_PROOF_BUCKET_NOT_FOUND';
  end if;

  if v_public is distinct from false
     or v_limit is distinct from 5242880
     or v_mimes is distinct from array['image/jpeg', 'image/png', 'image/webp']::text[] then
    raise exception 'DELIVERY_PROOF_BUCKET_RESTRICTIONS_NOT_APPLIED';
  end if;
end;
$$;
