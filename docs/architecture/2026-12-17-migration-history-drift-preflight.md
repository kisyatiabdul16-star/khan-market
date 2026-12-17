# Migration History Drift — Preflight Before Settlement Migration

**Date:** 2026-12-17  
**Status:** Read-only preflight; no migration repair or schema mutation performed  
**Project:** `idkeuyhlzhpqugbpntxk`

## Executive finding

Do not run `supabase db push` yet. The GitHub `main` migration directory and the hosted `supabase_migrations.schema_migrations` history are not a clean one-to-one match.

Live comparison:
- GitHub `supabase/migrations`: **82 SQL files**.
- Hosted Supabase migration history: **81 records**.
- **78** migration names match after normalizing the timestamp prefix and `.sql` suffix.
- Four local files do not have a matching hosted migration name.
- Three hosted migration names do not have a matching local file.

This is not proof that the SQL changes are absent or unapplied. The catalog contains several effects from unmatched local files, indicating that some schema changes were applied outside the standard filename/version workflow or recorded under another migration name.

## Local files without a matching hosted migration name

1. `20261213103000_ecosystem_fk_indexes_and_inventory_rls_consolidation.sql`
2. `20261216011500_strengthen_delivery_settlement_retry_reconciliation.sql`
3. `20261216013000_allow_delivery_quote_payment_attempts.sql`
4. `20261216014500_serialize_delivery_quote_and_payment_attempt.sql`

## Hosted migration records without a matching local file

1. `20261213081713 seller_delivery_status_idempotency_scope_fix`
2. `20261213100005 index_business_ecosystem_foreign_key_paths`
3. `20261213100042 consolidate_inventory_read_policies`

The local `20261213103000_ecosystem_fk_indexes_and_inventory_rls_consolidation.sql` appears to combine the two similarly named hosted index/policy migrations, but do not mark versions repaired until its complete SQL effects are reconciled with the live catalog and both hosted records.

## Live catalog cross-check for payment/delivery migrations

The following effects from three unmatched local files are present in the live database:

- `20261216011500_strengthen_delivery_settlement_retry_reconciliation.sql`: live `public.settle_verified_payment_v2` contains the exact retry-reconciliation checks for seller wallet entries, journal account allocation, delivery settlement snapshot ownership/amounts, and unique partner payable ledger entry.
- `20261216013000_allow_delivery_quote_payment_attempts.sql`: live `private.guard_payment_attempt_delivery_quote()` permits a payment attempt against an existing delivery quote while locking the order row.
- `20261216014500_serialize_delivery_quote_and_payment_attempt.sql`: live trigger `order_checkout_delivery_quote_payment_guard` invokes `private.guard_checkout_delivery_quote_payment_attempt()`, which locks the order and rejects quote creation if an active/successful payment attempt already exists.

These observations show schema effects are present, but do not establish which historical migration applied them or whether every statement in the corresponding file is represented.

## Settlement blocker remains

The live `journal_entries_source_type_check` still excludes `payment_settlement`, while `settle_verified_payment_v2` inserts `source_type='payment_settlement'`. This is a production settlement blocker. No payments or journal rows were created during this review.

The proposed constraint repair is documented in:
`docs/architecture/2026-12-17-settlement-accounting-integrity-migration-design.md`

## Safe recovery plan

1. Freeze migration pushes until the mismatch is reconciled.
2. Export and archive the full hosted migration history and the current local migration directory.
3. For each unmatched local file, compare every DDL statement with the live catalog, not only the headline function or trigger.
4. Recover the source SQL for each hosted-only migration from Git history, backups, or a verified schema reconstruction. In particular, recover `seller_delivery_status_idempotency_scope_fix`.
5. Build an explicit mapping of hosted version → exact source file → live schema effects.
6. Only after proof, use `supabase migration repair` for history bookkeeping where appropriate. Repair changes migration tracking only; it does not apply SQL.
7. Create the settlement constraint migration with the Supabase CLI in the repository, test locally, inspect `supabase db push --dry-run --remote`, and review the complete pending migration list before any hosted apply.
8. Apply only after the full migration plan has been reviewed and explicitly approved.

## Tooling limitation

The current working environment has no `supabase` CLI executable and no checked-out repository directory. Therefore this review did not create a migration filename, alter migration history, or apply the settlement constraint repair. Do not invent a timestamped migration filename as a substitute for `supabase migration new`.

## Non-actions

No SQL writes, migration repair, `db push`, payment initiation, wallet/journal mutation, provider activation, inventory/order mutation, or Edge Function deployment occurred.
