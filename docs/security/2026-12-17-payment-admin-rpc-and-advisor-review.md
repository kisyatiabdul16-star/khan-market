# Payment Admin RPC and Database Advisor Review

**Date:** 2026-12-17  
**Status:** Read-only review — no database or provider settings changed  
**Project:** `idkeuyhlzhpqugbpntxk`

## Scope

Reviewed the live Supabase security advisor findings relevant to payments, withdrawals, wallets, journal accounting, and AzamPay. Retrieved the live function definitions for:

- `admin_get_azampay_reconciliation_report()`
- `admin_get_payment_configuration()`
- `admin_list_payment_exception_reviews(integer)`
- `admin_record_payment_exception_review(text,uuid,text)`
- `admin_review_withdrawal(uuid,text,text)`
- `admin_set_payment_provider_status(text,boolean)`
- `request_seller_withdrawal(uuid,numeric,text,text,text,uuid)`

## Findings

### 1. SECURITY DEFINER advisor warnings need contextual review, not blanket revocation

The security advisor reports 80 authenticated-callable SECURITY DEFINER functions and one anon-callable SECURITY DEFINER function across the database. The following payment/withdrawal functions appear in the authenticated-callable list:

- `admin_get_azampay_reconciliation_report()`
- `admin_get_payment_configuration()`
- `admin_list_payment_exception_reviews(integer)`
- `admin_record_payment_exception_review(text,uuid,text)`
- `admin_review_withdrawal(uuid,text,text)`
- `admin_set_payment_provider_status(text,boolean)`
- `request_seller_withdrawal(uuid,numeric,text,text,text,uuid)`

All seven inspected functions are `SECURITY DEFINER` with an empty `search_path` and have explicit in-function authorization checks. The admin RPCs require non-null `auth.uid()` and a matching row in `public.admins`. The seller withdrawal RPC requires an authenticated user and verifies that the user is the owner of the requested store. Therefore the advisor's authenticated-callable warning is not, by itself, proof of an authorization bypass. Continue to validate each function's ACL and body when functions are changed; do not blanket revoke intended RPCs.

### 2. Payment admin RPC checks

- Reconciliation report: requires an authenticated admin before returning stale-attempt and callback-review queue entries.
- Payment configuration read: requires an authenticated admin; returns provider name/code, environment, active state, and method counts. It does not return provider secrets.
- Exception review list: requires an authenticated admin and caps result limit to 1–200.
- Exception review note: requires an authenticated admin, a note length of 10–2000 characters, and confirms the exception still exists in the matching review queue before writing an audit log.
- Withdrawal review: requires an authenticated admin, locks the request row, and only allows pending requests to transition to approved/rejected.
- Provider activation: requires an authenticated admin and only updates provider rows whose environment is `sandbox`. This RPC cannot activate a production-environment provider.
- Seller withdrawal request: requires an authenticated user, locks the store row, checks `stores.owner_id = auth.uid()`, enforces idempotency by request key and payload equality, computes wallet ledger balance, reserves pending/approved withdrawals, and rejects requests exceeding available funds.

### 3. RLS advisor findings

The security advisor reports 51 RLS-enabled tables without policies. Payment-related examples include `payments`, `payment_attempts`, `payment_commission_snapshots`, `payment_provider_deployments`, `payment_providers`, `payment_provider_methods`, `payment_methods`, `payment_provider_capabilities`, `journal_entries`, `journal_lines`, `azampay_callback_events`, and private delivery settlement snapshots.

This finding must be interpreted with grants and access paths. Prior live ACL review found that these tables do not grant direct table CRUD to `anon` or `authenticated`; privileged access is intended to occur through narrowly scoped RPCs/service-role code. Do not add broad RLS policies merely to silence the advisor. Re-check grants, schema exposure, and function ACLs whenever the access model changes.

### 4. Relevant advisor totals

- `rls_enabled_no_policy`: 51 tables (INFO).
- `authenticated_security_definer_function_executable`: 80 functions (WARN).
- `anon_security_definer_function_executable`: 1 function (WARN): `public.get_public_product_availability(bigint[])`. This is a public catalog/availability endpoint and requires a separate review of its input bounds, data minimization, and intended public behavior.
- Performance advisor also reports five tables with multiple permissive SELECT policies. These are not part of the payment settlement blocker and should be reviewed separately rather than mixed into the settlement migration.

## Important unresolved settlement blocker

The settlement function inserts `journal_entries.source_type = 'payment_settlement'`, while the live check constraint currently excludes that value. This still blocks successful settlement. The dedicated migration design is tracked in:

`docs/architecture/2026-12-17-settlement-accounting-integrity-migration-design.md`

## Next actions

1. Keep the settlement source-type constraint migration as the immediate blocker.
2. Do not change the admin RPC grants solely to remove advisor warnings; the inspected functions enforce admin/owner authorization internally.
3. Separately review `get_public_product_availability(bigint[])` as an intentionally public SECURITY DEFINER RPC.
4. Review the 51 no-policy tables against actual grants and service-role-only access, not by adding blanket policies.
5. Run sandbox tests for admin denial, non-owner withdrawal denial, withdrawal idempotency, and sandbox-only provider activation before any production rollout.

## Non-actions

No SQL writes, migration application, payment, withdrawal, provider activation, secret access, or Edge Function deployment occurred during this review.
