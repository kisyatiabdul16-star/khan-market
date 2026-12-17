# Khan Market — migration reconciliation addendum (2026-12-17)

This addendum supersedes one count in the earlier checkpoint. It records a fresh read-only query of the hosted migration history and live catalog.

## Correction: live inventory policy count
The previous checkpoint described 11 live replacement inventory policies. The latest query found **12** SELECT policies across the inventory-related tables:
- 11 policies on the tables covered by the combined migration's 11 DROP POLICY statements.
- An additional `inventory_transfer_cancellation_events_view` policy on `public.inventory_transfer_cancellation_events`.

All 12 target only the `authenticated` role and use:
`private.store_has_permission(store_id, 'inventory.view')`

The extra cancellation-events policy is not among the 11 policy drops in the combined migration file. It must be preserved and its source/migration ownership identified; do not assume it belongs to the 2026-12-13 10:00:42 hosted migration.

## Hosted migration versions confirmed directly
The live `supabase_migrations.schema_migrations` table confirms these exact records:
- `20261213081713 / seller_delivery_status_idempotency_scope_fix`
- `20261213100005 / index_business_ecosystem_foreign_key_paths`
- `20261213100042 / consolidate_inventory_read_policies`

It also confirms 81 total records in the hosted history.

## Settlement constraint reconfirmed
The live `public.journal_entries_source_type_check` still allows only:
`payment, commission, refund, withdrawal, adjustment`

It does **not** allow `payment_settlement`. The payment/attempt constraints remain in place, including the requirement that a succeeded payment carry verified_at, verification_source, and provider_transaction_id. No payments, attempts, wallet rows, or journal entries were created by this read-only check.

## Reconciliation status
- 26 expected ecosystem foreign-key indexes: confirmed present in live catalog.
- 11 replacement inventory SELECT policies from the combined migration: confirmed present.
- 1 additional inventory cancellation-events SELECT policy: confirmed present; ownership still needs attribution.
- Three hosted-only migration source mappings: still unresolved at the exact file/version level.
- Three local 2026-12-16 migration effects: key live behavior was previously confirmed, but full statement-by-statement comparison remains outstanding.
- Settlement constraint defect: confirmed still present.

## Next safe steps
1. Attribute the additional cancellation-events policy to its original migration and retain it.
2. Recover exact source for the two hosted migrations covering index paths and inventory read policy consolidation, or create clearly labelled reconstructed snapshots (not falsely labelled as original migration source).
3. Reconcile the 2026-12-16 files statement-by-statement.
4. Only then propose history-only migration repair and a remote dry-run review.
5. Separately, create the settlement constraint fix using the Supabase CLI in a real repository checkout, test it against a disposable database, and review the hosted dry-run before any approved production application.

## Safety
No schema or data was changed. No migration repair, db push, payment initiation, settlement, provider activation, or Edge Function deployment occurred.
