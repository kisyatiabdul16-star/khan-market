# Khan Market — migration history reconciliation checkpoint (2026-12-17)

## Scope
Read-only comparison of GitHub `main`, hosted Supabase migration history, selected live catalog objects, and recovered Git commit history. No database writes, migration repair, DDL, deployment, provider activation, or payment activity was performed.

## Verified hosted migration history
Hosted migration history contains 81 records. The previously identified unmatched hosted entries remain:
- `20261213081713 seller_delivery_status_idempotency_scope_fix`
- `20261213100005 index_business_ecosystem_foreign_key_paths`
- `20261213100042 consolidate_inventory_read_policies`

The repository contains a combined local file:
`supabase/migrations/20261213103000_ecosystem_fk_indexes_and_inventory_rls_consolidation.sql`

## Important source mismatch discovered
The combined local migration file is 4,087 characters and contains:
- 26 `CREATE INDEX IF NOT EXISTS` statements.
- 11 `DROP POLICY IF EXISTS` statements.
- **No `CREATE POLICY` statements.**

The hosted database currently has 11 replacement SELECT policies on the 11 inventory tables. All are named `inventory_members_view_...` and use `private.store_has_permission(store_id, 'inventory.view')`.

The 26 index names declared in the local combined file were queried from the live catalog; all 26 exist with the expected indexed columns. This confirms those index effects, but it does not prove which hosted migration version applied each statement.

This means the combined local file cannot, by itself, be treated as a complete source replacement for both hosted migration records: its policy drops do not recreate the 11 live policies. The missing source for `consolidate_inventory_read_policies` must be recovered or reconstructed explicitly from the live catalog and reviewed before migration bookkeeping is repaired.

## Delivery status source recovery
GitHub commit `24a1067ec2fbab0ee25a9838b66645d6403fe12d` is the signed commit titled “Add secure seller delivery creation and status RPCs”. Its commit diff contains:
- `20261213084500_seller_delivery_creation_rpc.sql`
- `20261213085000_seller_delivery_status_rpc.sql`

The status RPC in that commit scopes request idempotency by `store_id`. The current live `public.seller_update_order_delivery_status(uuid,text,uuid,text,text)` also scopes by store, and includes an additional delivery-row lock/recheck (`v_locked_store_id`, `DELIVERY_STORE_CHANGED`) not present in that original commit version.

However, hosted history records a separate version `20261213081713 seller_delivery_status_idempotency_scope_fix`. The recovered commit is strong evidence for the intended store-scoped behavior, but its migration filename/version differs from the hosted record. It is not safe to declare an exact source-to-version match without the original SQL or an explicit, reviewed reconstruction.

## Payment/delivery migrations already present in live catalog
The three unmatched local files dated 2026-12-16 have corresponding live effects:
- `strengthen_delivery_settlement_retry_reconciliation`: live `settle_verified_payment_v2` includes retry checks for wallet totals, journal account allocation, delivery snapshot consistency, and partner payable ledger idempotency.
- `allow_delivery_quote_payment_attempts`: live `private.guard_payment_attempt_delivery_quote()` locks the order and no longer rejects an existing quote.
- `serialize_delivery_quote_and_payment_attempt`: the related checkout quote guard locks the same order and rejects quote creation when a qualifying payment attempt already exists.

These checks establish key live effects, not byte-for-byte equivalence of every statement in the migration files.

## Reconciliation decision
**Do not run `supabase db push` or `supabase migration repair` yet.**

Outstanding work:
1. Recover/reconstruct and review the complete source for hosted `consolidate_inventory_read_policies`, including all 11 replacement policies.
2. Recover the exact source/version mapping for `index_business_ecosystem_foreign_key_paths`; the local combined file proves the 26 live indexes exist but does not establish hosted migration ownership.
3. Map hosted `seller_delivery_status_idempotency_scope_fix` to its exact source or a documented reconstruction; retain the distinction between the original store-scoped commit and the later live lock-order hardening.
4. Reconcile the three 2026-12-16 local/hosted migration name mismatches statement-by-statement.
5. Only then prepare history-only repair instructions and review a remote dry-run.

## Safety boundary
No live schema, data, inventory, orders, wallets, payment configuration, or deployed Edge Function was changed during this checkpoint.
