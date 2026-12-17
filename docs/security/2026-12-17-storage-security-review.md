# Supabase Storage Security Review — 2026-12-17

## Scope and safety

Read-only inspection of the live project's Storage buckets, `storage.objects` RLS policies, table grants, and delivery-proof authorization helper functions.

No bucket configuration, policy, grant, object, or user data was changed. No upload/delete tests were run.

## Bucket inventory

| Bucket | Public | Size limit | MIME allowlist |
|---|---:|---:|---|
| `khan-delivery-proofs` | No | 5 MiB | JPEG, PNG, WebP |
| `product-images` | Yes | Not set | Not set |
| `profile-photos` | Yes | Not set | Not set |

## Delivery proof bucket

The `khan-delivery-proofs` bucket is private and has a 5 MiB limit with JPEG/PNG/WebP MIME restrictions.

Its object policies are scoped to authenticated users:
- Upload requires the object name to match `store_uuid/delivery_uuid/filename`, then calls `can_upload_delivery_proof`.
- Read requires the same path shape, then calls `can_view_delivery_proof`.
- Delete requires the same path shape, then calls `can_delete_unattached_delivery_proof`.
- Update is explicitly denied.

The helper definitions add important database checks:
- Upload requires an authenticated actor, `delivery.proof.record` permission for the store, and a delivery belonging to that store in `in_transit`, `out_for_delivery`, or `delivery_failed`.
- View requires `delivery.proof.view` permission and a delivery belonging to the store.
- Delete requires `delivery.proof.record`, an eligible delivery state, an exact store/delivery object path, and no existing proof row referencing that object.

This is a good least-privilege pattern. The private bucket prevents public object access by default, and the helper functions avoid trusting the path alone as authorization.

## Product image bucket

The `product-images` bucket is public. Its authenticated object policies require the first folder segment to equal the caller's `auth.uid()` for upload, list/select, and delete.

Observations:
- Public bucket status means product image files are intended to be publicly retrievable by URL; that is appropriate only for images meant to be public catalogue content.
- The bucket currently has no configured file-size limit or MIME allowlist. This is a configuration hardening gap and may permit unnecessarily large or unexpected file types, subject to Storage service limits.
- There is no UPDATE policy for this bucket. Existing SELECT and INSERT policies do not authorize object replacement through upsert; Supabase Storage upsert requires INSERT, SELECT, and UPDATE. Therefore uploads with `upsert: true` are expected to fail unless an UPDATE policy is added.
- Do not add UPDATE broadly. If replacement is required, scope both `USING` and `WITH CHECK` to the same bucket and caller-owned folder, and test that a user cannot replace another user's object.

## Profile photo bucket

The `profile-photos` bucket is public and has no configured size or MIME allowlist.

Authenticated upload, update, and delete policies constrain the first folder segment to `auth.uid()`. The update policy has both `USING` and `WITH CHECK` with the same owner-folder condition, which prevents moving an object into another user's folder through an update.

Public status means profile photo URLs are publicly accessible. Confirm that this is the intended product privacy model; if profile photos should be private, the bucket should not be public and delivery should use authorized access or signed URLs.

## Table grants and RLS

`storage.objects` has RLS enabled. The `anon` role has table-level SELECT/INSERT grants, but no anonymous policies were present in the inspected policy list. The policies listed for these three buckets target `authenticated`.

The table-level grant alone does not grant access to rows when RLS has no matching policy. Public bucket file retrieval is a separate intentional public-read behavior.

## Recommended follow-up (not applied)

1. Set a deliberate maximum file size and MIME allowlist for `product-images` and `profile-photos`; choose limits compatible with the actual image-processing/upload workflow.
2. Decide whether `profile-photos` should be public. Do not assume public profile images are acceptable for every future account type.
3. If product image replacement is needed, add a narrowly scoped UPDATE policy matching the existing owner-folder rule; otherwise keep replacement disabled and have the client upload a new unique object name.
4. Test delivery proof access with two stores: Store A must not upload, read, or delete Store B's delivery proof. Also test that an attached proof cannot be deleted through the orphan-cleanup policy.
5. Test uploads with invalid path, unsupported MIME type, oversized file, and unauthenticated session.
6. Verify application upload code uses unique request/object names and does not rely on unsupported upsert behavior for product images.

## Current assessment

- Delivery proof bucket: strong static policy design; runtime negative tests remain outstanding.
- Product images: owner-folder policies present; public access is intentional but size/MIME hardening is missing, and object replacement is not authorized.
- Profile photos: owner-folder write controls present; public visibility and missing size/MIME limits need product-level confirmation.
- This is a static configuration review, not a penetration test.
