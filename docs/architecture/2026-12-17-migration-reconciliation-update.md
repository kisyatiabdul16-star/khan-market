# Migration History Reconciliation Update — 2026-12-17

## Scope

Read-only reconciliation of the known local/hosted migration-history drift for project `idkeuyhlzhpqugbpntxk`. No database DDL, migration repair, deployment, payment, inventory, order, or wallet mutation was performed.

## Verified hosted-only migration effects

### `20261213081713 seller_delivery_status_idempotency_scope_fix`

- The hosted migration history contains this version/name.
- The current live `public.seller_update_order_delivery_status(uuid,text,uuid,text,text)` scopes idempotency lookup by both `store_id` and `request_id`.
- The live function also reads the tenant key, obtains the store-scoped advisory lock before locking the delivery row, rechecks the locked row's store ID, and rejects a store change.
- The repository contains `20261213130000_seller_delivery_status_request_lock_order.sql`, whose function definition matches these current live lock-order and tenant-recheck protections.
- The earlier `20261213085000_seller_delivery_status_rpc.sql` contains store-scoped idempotency but predates the later lock-order hardening.
- This is evidence of overlapping/current effects, **not proof that the exact original SQL for hosted version 20261213081713 has been recovered**. Do not mark this migration repaired until the original source or an explicitly approved reconstruction is established.

### `20261213100005 index_business_ecosystem_foreign_key_paths`

- The hosted migration history contains this version/name.
- All 26 index names listed in local `20261213103000_ecosystem_fk_indexes_and_inventory_rls_consolidation.sql` were found in the live catalog with the expected indexed columns.
- This confirms the relevant index effects exist. It does not prove that all 26 belong to hosted version 20261213100005, nor recover its exact original statement set.

### `20261213100042 consolidate_inventory_read_policies`

- The hosted migration history contains this version/name.
- All 11 expected consolidated SELECT policies are present on the 11 inventory tables.
- Each policy targets `authenticated` and uses `private.store_has_permission(store_id, 'inventory.view'::text)`.
- RLS is enabled on all 11 tables.
- The local combined file `20261213103000_ecosystem_fk_indexes_and_inventory_rls_consolidation.sql` drops the previous policy names but does not contain the 11 new `CREATE POLICY` statements. Therefore it is not a complete source replacement for the hosted policy migration.

## Previously unmatched local migrations

The following local files have matching live effects in the current catalog/function definitions:

- `20261216011500_strengthen_delivery_settlement_retry_reconciliation.sql`: the live `settle_verified_payment_v2` contains the retry checks for seller wallet entries, exact journal account allocation, delivery snapshot consistency, and the unique partner payable ledger entry.
- `20261216013000_allow_delivery_quote_payment_attempts.sql`: the live `private.guard_payment_attempt_delivery_quote()` locks the order and permits an attempt when a checkout delivery quote already exists.
- `20261216014500_serialize_delivery_quote_and_payment_attempt.sql`: the live `private.guard_checkout_delivery_quote_payment_attempt()` locks the order and rejects quote creation when an active/successful payment attempt exists; the associated trigger is present.
- These observations support that the principal function/trigger effects are live. They do not replace a statement-by-statement comparison of every statement in each migration.

## Safe next actions

1. Preserve the current freeze on `supabase db push`.
2. Recover or explicitly reconstruct the original source for hosted versions `20261213081713`, `20261213100005`, and `20261213100042`, with each reconstructed file clearly labelled as recovered from live catalog rather than original authoring source.
3. Compare every statement in local `20261213103000` against hosted index and policy effects, including its legacy-policy drops.
4. Compare every statement of the three local delivery/payment migrations against live definitions, triggers, grants, and dependencies.
5. Only after the source/effect map is complete, prepare a reviewed `supabase migration repair` bookkeeping plan. Repair does not apply SQL.
6. Separately prepare the journal constraint migration for `payment_settlement`; test on a disposable/local database and inspect a remote dry-run before any hosted apply.

## Explicit non-actions

- No `supabase migration repair`, `db push`, `apply_migration`, or schema DDL.
- No changes to RLS, permissions, functions, triggers, provider configuration, secrets, or payment state.
- No payment initiation or settlement.
- No changes to products, inventory, orders, or wallet balances.


## Additional live preflight checks

- The three payment/delivery functions retain an empty `search_path`.
- `settle_verified_payment_v2` is `SECURITY DEFINER` and its live EXECUTE ACL is limited to `postgres` and `service_role`.
- `private.guard_payment_attempt_delivery_quote()` is `SECURITY DEFINER`, has an empty `search_path`, and its live EXECUTE ACL is limited to `postgres` and `service_role`.
- `private.guard_checkout_delivery_quote_payment_attempt()` is `SECURITY INVOKER`, has an empty `search_path`, and its live EXECUTE ACL is limited to `postgres` and `service_role`.
- The trigger `order_checkout_delivery_quote_payment_guard` is present on `private.order_checkout_delivery_quotes` and invokes the checkout-quote guard before insert. The append-only update/delete trigger is also present.
- The live `journal_entries_source_type_check` still allows only `payment`, `commission`, `refund`, `withdrawal`, and `adjustment`; it does not allow `payment_settlement`. This remains a confirmed settlement blocker.
- Current live row counts remain zero for `payments`, `payment_attempts`, `wallet_transactions`, `journal_entries`, and `journal_lines`.

These checks were read-only. No settlement attempt or provider call was made.
