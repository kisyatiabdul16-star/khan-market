# Settlement Accounting Integrity — Migration Design

**Date:** 2026-12-17  
**Status:** Design only — NOT applied to Supabase  
**Project:** `idkeuyhlzhpqugbpntxk`

## Executive finding

The current verified-payment settlement path is blocked by a schema/function mismatch:

- `public.settle_verified_payment_v2(uuid,uuid,text,jsonb)` inserts a journal row with `source_type = 'payment_settlement'`.
- The live `journal_entries_source_type_check` currently permits only `payment`, `commission`, `refund`, `withdrawal`, and `adjustment`.
- Therefore the journal insert violates the check constraint. Because settlement runs inside one PostgreSQL function transaction, the exception aborts the transaction and rolls back the preceding snapshot/wallet/journal writes.
- Live inspection found zero rows in `public.payments` and zero succeeded payments; `journal_entries` also currently has zero rows by source type.

The posting RPC itself does not perform the balance calculation, but a database trigger already enforces it: `trg_validate_journal_posting` invokes `public.validate_journal_posting()` before INSERT or UPDATE on `journal_entries`. When an entry becomes `posted`, that trigger requires at least two lines, positive debit and credit totals, exact equality, and sets `posted_at`. Therefore the live database does have a journal-balance guard; the migration should preserve and test this trigger rather than duplicate it inside the RPC.

## Live facts verified

1. `settle_verified_payment_v2` is `SECURITY DEFINER`, has an empty `search_path`, and explicitly rejects callers unless `auth.role() = 'service_role'`.
2. `post_journal_entry` is `SECURITY DEFINER`, has an empty `search_path`, and its current EXECUTE privileges are limited to `postgres` and `service_role`; `anon` and `authenticated` cannot execute it.
3. `settle_verified_payment_v2` EXECUTE is likewise limited to `postgres` and `service_role`.
4. `journal_lines` already enforces non-negative debit/credit, positive line numbers, and exactly one positive side per line.
5. The `trg_validate_journal_posting` trigger is active BEFORE INSERT OR UPDATE on `journal_entries`. Its `SECURITY DEFINER` function uses an empty `search_path`, requires at least two journal lines, positive debit and credit totals, exact balance, and assigns `posted_at` when status becomes `posted`. The posting RPC relies on this trigger.
6. There are no current journal rows, no drafts, and no posted entries missing `posted_at`.
7. `journal_entries` has a unique idempotency key and a partial unique `(source_type, source_reference)` index.
8. The settlement function locks payment, attempt, order, and delivery quote rows; checks payment/attempt association, provider/deployment environment, amount/currency, commission snapshot and delivery allocation; then posts the journal before marking payment/attempt succeeded.
9. The already-settled branch performs substantial wallet, journal, and delivery-ledger reconciliation checks.
10. Migration history currently ends at `20261216215659_add_admin_payment_exception_review_audit`. Do not invent a migration version or insert a hand-named file into the migration history.

## Required migration scope

### A. Permit the settlement source type

The intended constraint definition must add exactly `payment_settlement` while preserving all existing allowed source types:

```sql
-- Add the widened rule first, so the old constraint remains active
-- until the replacement has been validated.
ALTER TABLE public.journal_entries
  ADD CONSTRAINT journal_entries_source_type_check_v2
  CHECK (
    source_type = ANY (
      ARRAY[
        'payment',
        'payment_settlement',
        'commission',
        'refund',
        'withdrawal',
        'adjustment'
      ]
    )
  ) NOT VALID;

ALTER TABLE public.journal_entries
  VALIDATE CONSTRAINT journal_entries_source_type_check_v2;

-- Swap names only after the replacement is valid.
ALTER TABLE public.journal_entries
  DROP CONSTRAINT journal_entries_source_type_check;

ALTER TABLE public.journal_entries
  RENAME CONSTRAINT journal_entries_source_type_check_v2
  TO journal_entries_source_type_check;
```

Before applying, confirm the exact constraint still exists and re-check existing source types. The replacement is added and validated before the old constraint is dropped, minimizing the interval without the original guard. This design does not rename or rewrite existing journal rows.

### B. Preserve the existing journal-posting guard

The live database already enforces journal balance through `trg_validate_journal_posting` and `public.validate_journal_posting()`. That trigger:

- Runs BEFORE INSERT OR UPDATE on `journal_entries`.
- Rejects updates to entries whose old status is `posted` or `void`.
- When `NEW.status = 'posted'`, requires at least two journal lines, a positive debit total, a positive credit total, and exact equality.
- Sets `NEW.posted_at := pg_catalog.now()`.

The `post_journal_entry(uuid)` RPC locks the journal row and only permits a transition from `draft`; the trigger supplies the balance validation and timestamp. Do not replace this with a duplicate balance implementation unless a separate review identifies a concrete gap. The migration must preserve the trigger and its function definition, empty `search_path`, and security-definer behavior.

## Verification plan (read-only / sandbox first)

Before production rollout:
- Run the migration against a disposable branch/local database restored to the matching schema.
- Confirm the new constraint accepts `payment_settlement` and still rejects an arbitrary source type.
- Confirm a balanced two-or-more-line journal posts and receives non-null `posted_at` through the existing trigger.
- Confirm an unbalanced journal, zero-value journal, one-line journal, and missing journal all raise errors and remain unposted.
- Confirm the trigger `trg_validate_journal_posting` remains attached and its function retains an empty `search_path`.
- Confirm concurrent attempts to post the same draft cannot double-post it.
- Confirm `anon` and `authenticated` cannot execute the posting or settlement RPCs; `service_role` can execute them.
- Exercise settlement using provider sandbox evidence only; verify one payment, one attempt, one immutable commission snapshot, one seller sale credit, at most one commission debit, balanced journal, and correct delivery partner ledger.
- Re-run the already-settled idempotency path and confirm no duplicate wallet, journal, or delivery ledger entries.
- Run Supabase security and performance advisors after the migration.

## Rollback considerations

- The constraint can be restored to its previous allowed list only after confirming there are no `payment_settlement` journal rows. If any exist, dropping that allowed type will fail or require deleting valid accounting history; do not delete posted journals to force rollback.
- The migration should not change `post_journal_entry` or `validate_journal_posting`; the existing trigger is part of the accounting integrity boundary. If later changes touch either, use a forward-fix and regression tests rather than removing the balance guard.
- Never delete or edit posted journal entries or wallet transactions as a rollback mechanism. Use explicit reversing entries through a separately designed, audited reversal workflow.

## Explicit non-actions

This is a design document only. No SQL DDL was executed, no migration file was created, no payment was initiated, no provider was activated, and no deployed Edge Function or secret was changed. The local Supabase CLI is not available in the current execution environment, so the required `supabase migration new` workflow could not be run here. The next implementation step must create a migration through the project CLI, inspect it, dry-run it, test it on a disposable database/branch, and only then seek approval for production application.
