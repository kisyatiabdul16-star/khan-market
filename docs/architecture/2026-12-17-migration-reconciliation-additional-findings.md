# Khan Market — Migration Reconciliation: Additional Findings
**Date:** 2026-12-17  
**Scope:** Read-only review of GitHub `main` migration sources and hosted Supabase catalog/history.  
**Project:** `idkeuyhlzhpqugbpntxk`

## Safety status
No SQL DDL/DML was applied. No migration history was repaired. No migration was pushed. No provider/payment configuration or business data was changed.

## 1. Delivery status migration provenance
The hosted migration history contains `20261213081713 / seller_delivery_status_idempotency_scope_fix`.

GitHub history contains commit `24a1067ec2fbab0ee25a9838b66645d6403fe12d` ("Add secure seller delivery creation and status RPCs", committed 2026-12-13 08:17:30 UTC), which introduced:
- `supabase/migrations/20261213084500_seller_delivery_creation_rpc.sql`
- `supabase/migrations/20261213085000_seller_delivery_status_rpc.sql`

The repository status migration scopes request idempotency by `store_id`, consistent with the hosted migration's name and intent. However, its local timestamp/name do not match the hosted record. The current live `public.seller_update_order_delivery_status(uuid,text,uuid,text,text)` also contains the later lock-order/recheck behavior from local migration `20261213130000_seller_delivery_status_request_lock_order.sql` (`v_locked_store_id`, advisory lock before row lock, and `DELIVERY_STORE_CHANGED` check). This is strong evidence of lineage, but not a byte-for-byte recovery of the original hosted migration body. Do not mark these versions repaired until the complete migration effects and ordering are reconciled.

## 2. Extra inventory cancellation-events policy
Live catalog confirms:
- Table: `public.inventory_transfer_cancellation_events`
- Policy: `inventory_transfer_cancellation_events_view`
- Command: SELECT
- Role: `authenticated`
- Permissive: true
- USING: `private.store_has_permission(store_id, 'inventory.view')`

The current GitHub `supabase/migrations` directory and repository code search did not identify a source migration for this table/policy. The combined ecosystem migration `20261213103000_ecosystem_fk_indexes_and_inventory_rls_consolidation.sql` drops 11 named inventory read policies and does not mention this cancellation-events policy. Preserve this policy. Its source/provenance remains unresolved; do not infer that it belongs to either hosted inventory migration.

## 3. Duplicate local migration timestamps
The current GitHub migration directory contains three duplicate timestamp groups:
- `20261213140000_public_inventory_engine_availability.sql`
- `20261213140000_seller_dashboard_fk_indexes.sql`
- `20261215213000_checkout_delivery_quote_snapshots.sql`
- `20261215213000_lock_delivery_quote_after_payment_attempt.sql`
- `20261215220000_delivery_quote_payment_safety_guard.sql`
- `20261215220000_payment_attempt_delivery_quote_race_guard.sql`

Supabase migration history comparison uses timestamps to identify migrations. Duplicate local versions therefore create an additional ambiguity and must be resolved in source control before attempting migration repair or push. Do not simply rename timestamps without checking whether any of these migrations have corresponding hosted history records and preserving dependency order.

## 4. Required next steps
1. Freeze all hosted migration pushes and repairs.
2. Resolve duplicate local timestamps by mapping each file to hosted history and dependency order; use a newly generated unique timestamp only through `supabase migration new` if a new migration is needed.
3. Recover or formally document the missing source for `seller_delivery_status_idempotency_scope_fix`; compare the complete SQL effect with the 08:50 local status RPC and the 13:00 lock-order migration.
4. Trace the origin of `inventory_transfer_cancellation_events` and its SELECT policy from repository history/backups or verified schema source; preserve it meanwhile.
5. Reconcile all unmatched local and hosted versions against full catalog effects before considering `supabase migration repair`.
6. Only after source reconciliation, run `supabase migration list --remote` and `supabase db push --dry-run --remote` from a checked-out repository with the supported CLI. Review the complete pending list before any apply.

## 5. Current conclusion
Migration history is **not ready for repair or deployment**. The extra policy provenance and duplicate timestamps are additional blockers. The delivery status RPC lineage is partially explained, but the hosted migration source is not yet proven identical. Continue read-only reconciliation; do not mutate production.

## 6. Follow-up verification — lock-order migration timestamp mapping
A fresh read of hosted migration history confirms the remote record:
- `20261213083759 / seller_delivery_status_request_lock_order`

The current local source file:
- `supabase/migrations/20261213130000_seller_delivery_status_request_lock_order.sql`

contains the same function identity and lock-order behavior as the live `public.seller_update_order_delivery_status(uuid,text,uuid,text,text)`: it reads the tenant/store key without locking, obtains the store-scoped advisory request lock, then locks the delivery row, rechecks the store identity, and raises `DELIVERY_STORE_CHANGED` if it changed. This establishes a strong source-to-live-effect match for the lock-order migration, with a timestamp mismatch between the local filename and hosted history. It should be mapped to hosted version `20261213083759` for reconciliation; do not treat it as an additional unapplied local migration solely because the filename timestamp differs.

The hosted history also contains `20261213081713 / seller_delivery_status_idempotency_scope_fix`, which remains a separate record. This follow-up does not recover its exact source or prove the complete contents of that migration.

The live cancellation-events policy was re-queried and remains exactly one permissive SELECT policy for `authenticated`, with USING predicate `private.store_has_permission(store_id, 'inventory.view')`. A repository code search for both `inventory_transfer_cancellation_events` and `inventory_transfer_cancellation_events_view` returned no source match. Preserve the policy; provenance remains unresolved.