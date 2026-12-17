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

A second integrity weakness exists in `public.post_journal_entry(uuid)`: it locks a draft entry and changes its status to `posted`, but does not validate that journal lines exist, that debits equal credits, or set `posted_at`.

## Live facts verified

1. `settle_verified_payment_v2` is `SECURITY DEFINER`, has an empty `search_path`, and explicitly rejects callers unless `auth.role() = 'service_role'`.
2. `post_journal_entry` is `SECURITY DEFINER`, has an empty `search_path`, and its current EXECUTE privileges are limited to `postgres` and `service_role`; `anon` and `authenticated` cannot execute it.
3. `settle_verified_payment_v2` EXECUTE is likewise limited to `postgres` and `service_role`.
4. `journal_lines` already enforces non-negative debit/credit, positive line numbers, and exactly one positive side per line.
5. `journal_entries` has a unique idempotency key and a partial unique `(source_type, source_reference)` index.
6. The settlement function locks payment, attempt, order, and delivery quote rows; checks payment/attempt association, provider/deployment environment, amount/currency, commission snapshot and delivery allocation; then posts the journal before marking payment/attempt succeeded.
7. The already-settled branch performs substantial wallet, journal, and delivery-ledger reconciliation checks.
8. Migration history currently ends at `20261216215659_add_admin_payment_exception_review_audit`. Do not invent a migration version or insert a hand-named file into the migration history.

## Required migration scope

### A. Permit the settlement source type

The intended constraint definition must add exactly `payment_settlement` while preserving all existing allowed source types:

```sql
ALTER TABLE public.journal_entries
  DROP CONSTRAINT journal_entries_source_type_check;

ALTER TABLE public.journal_entries
  ADD CONSTRAINT journal_entries_source_type_check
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
  VALIDATE CONSTRAINT journal_entries_source_type_check;
```

Before applying, confirm the exact constraint still exists and re-check existing source types. This design does not rename or rewrite existing journal rows.

### B. Make journal posting enforce accounting invariants

Replace `public.post_journal_entry(uuid)` with a hardened implementation that:

1. Locks the target journal row using `FOR UPDATE`.
2. Fails if the entry does not exist or is not `draft`.
3. Counts journal lines and requires at least two.
4. Calculates total debits and credits from `public.journal_lines`.
5. Requires total debit to be positive and exactly equal to total credit.
6. Optionally confirms all referenced accounts remain active at posting time, if that is consistent with the accounting policy for historical entries.
7. Sets `status = 'posted'` and `posted_at = clock_timestamp()` in the same update.
8. Remains `SECURITY DEFINER` with `SET search_path TO ''`, fully schema-qualifies all objects, and preserves EXECUTE only for `postgres` and `service_role`.

Suggested function body (review against the exact deployed schema before generating the migration):

```sql
CREATE OR REPLACE FUNCTION public.post_journal_entry(p_journal_entry_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_status text;
  v_line_count bigint;
  v_debit numeric;
  v_credit numeric;
BEGIN
  SELECT status
    INTO v_status
    FROM public.journal_entries
   WHERE id = p_journal_entry_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Journal entry not found.';
  END IF;

  IF v_status <> 'draft' THEN
    RAISE EXCEPTION 'Only draft entries can be posted.';
  END IF;

  SELECT COUNT(*),
         COALESCE(SUM(debit_amount), 0),
         COALESCE(SUM(credit_amount), 0)
    INTO v_line_count, v_debit, v_credit
    FROM public.journal_lines
   WHERE journal_entry_id = p_journal_entry_id;

  IF v_line_count < 2 THEN
    RAISE EXCEPTION 'A journal entry requires at least two lines.';
  END IF;

  IF v_debit <= 0 OR v_debit <> v_credit THEN
    RAISE EXCEPTION 'Journal entry is not balanced.';
  END IF;

  UPDATE public.journal_entries
     SET status = 'posted',
         posted_at = clock_timestamp()
   WHERE id = p_journal_entry_id;
END;
$function$;
```

After replacement, explicitly re-assert the existing function ACL (revoke EXECUTE from `PUBLIC`, `anon`, and `authenticated`; grant only `service_role` and `postgres`) and verify it through `has_function_privilege`. The current live ACL is already restricted; the migration must preserve that property.

## Verification plan (read-only / sandbox first)

Before production rollout:
- Run the migration against a disposable branch/local database restored to the matching schema.
- Confirm the new constraint accepts `payment_settlement` and still rejects an arbitrary source type.
- Confirm a balanced two-or-more-line journal posts and receives non-null `posted_at`.
- Confirm an unbalanced journal, zero-value journal, one-line journal, and missing journal all raise errors and remain unposted.
- Confirm concurrent attempts to post the same draft cannot double-post it.
- Confirm `anon` and `authenticated` cannot execute the posting or settlement RPCs; `service_role` can execute them.
- Exercise settlement using provider sandbox evidence only; verify one payment, one attempt, one immutable commission snapshot, one seller sale credit, at most one commission debit, balanced journal, and correct delivery partner ledger.
- Re-run the already-settled idempotency path and confirm no duplicate wallet, journal, or delivery ledger entries.
- Run Supabase security and performance advisors after the migration.

## Rollback considerations

- The constraint can be restored to its previous allowed list only after confirming there are no `payment_settlement` journal rows. If any exist, dropping that allowed type will fail or require deleting valid accounting history; do not delete posted journals to force rollback.
- Reverting the posting function to its old implementation removes the new accounting guard and is not recommended. Prefer a forward-fix if the new implementation has an issue.
- Never delete or edit posted journal entries or wallet transactions as a rollback mechanism. Use explicit reversing entries through a separately designed, audited reversal workflow.

## Explicit non-actions

This is a design document only. No SQL DDL was executed, no migration file was created, no payment was initiated, no provider was activated, and no deployed Edge Function or secret was changed. The local Supabase CLI is not available in the current execution environment, so the required `supabase migration new` workflow could not be run here. The next implementation step must create a migration through the project CLI, inspect it, dry-run it, test it on a disposable database/branch, and only then seek approval for production application.
