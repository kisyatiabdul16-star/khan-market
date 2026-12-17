# Supabase Advisor Review — 2026-12-17

## Scope

This review records a read-only inspection of the Khan Market Supabase project after the payment-settlement and refund-engine audit. No database schema, row, policy, function, or permission was changed.

Checks performed:
- Supabase Security Advisor and Performance Advisor.
- Function definition and ACL for `public.get_public_product_availability(bigint[])`.
- Table grants for selected payment, journal, audit, and wallet tables.

## Findings

### 1. Public product availability RPC

The Security Advisor reports one anonymous-executable `SECURITY DEFINER` function:

- `public.get_public_product_availability(bigint[])`
- `SECURITY DEFINER`, owner `postgres`, empty search path.
- EXECUTE is granted to `anon`, `authenticated`, and `service_role`.
- The function rejects null/empty input, limits requests to 100 product IDs, rejects null IDs, and only joins published, non-archived products.
- Its output is limited to product ID and a coarse availability value (`available`, `out_of_stock`, or `unknown`).

This appears intentionally public for storefront availability. Keep the public grant only while that public contract is intended. Any future change must preserve the bounded input, published-product filter, minimal output, and empty search path. Do not expose quantities, location identifiers, or internal stock rows.

### 2. Finance tables and direct access

The following selected tables have RLS enabled and no direct SELECT or INSERT privileges for `anon` or `authenticated`; `service_role` has the expected service access:

- `payments`
- `payment_attempts`
- `payment_commission_snapshots`
- `chart_of_accounts`
- `journal_entries`
- `journal_lines`
- `financial_audit_logs`
- `azampay_callback_events`

This supports keeping payment evidence and accounting ledgers behind trusted server-side functions rather than exposing them as direct client table APIs.

`wallet_transactions` is different: authenticated users have SELECT privilege, so its row-level policies are essential. The advisor did not report this table in the RLS-enabled-without-policy list. Do not remove or broaden those policies without a separate ownership and store-membership review.

### 3. Advisor warning: RLS enabled, no policies

The Security Advisor reports 51 tables with RLS enabled and no policies. This is not automatically a vulnerability: tables in the `private` schema and service-only financial tables may intentionally be inaccessible to browser roles. The selected finance-table grant check above confirms no direct anon/authenticated SELECT or INSERT for those listed tables.

Remaining work: review all 51 findings against schema exposure and role grants before suppressing or changing anything. Do not add broad policies merely to silence the advisor.

### 4. SECURITY DEFINER functions callable by authenticated users

The Advisor reports 80 authenticated-callable SECURITY DEFINER functions. Many are admin or seller RPCs and may be intentionally callable when the function body performs explicit actor, ownership, permission, and input checks. This review did not re-audit all 80 bodies.

Required follow-up:
- Inventory every flagged function and its EXECUTE ACL.
- Confirm each privileged function checks `auth.uid()` and the correct admin/store permission inside the function body.
- Confirm fixed `search_path` (prefer empty path with schema-qualified object references).
- Revoke EXECUTE from roles that do not need the RPC.
- Keep service-only settlement functions restricted to `service_role` and `postgres`.

Do not blindly revoke all authenticated EXECUTE grants: that would break legitimate guarded application RPCs.

### 5. Performance Advisor

The Performance Advisor reports multiple permissive policies on several tables and a number of currently unused indexes. These are review items, not automatic deletion instructions. In particular, unused indexes on recently introduced payment, journal, inventory, and delivery tables may simply reflect low transaction volume. Keep them until representative workload evidence supports a change.

## Relation to payment settlement

This advisor review does not resolve the separately identified settlement blocker: the journal-entry source-type constraint currently rejects `payment_settlement`, while settlement v2 attempts to write that source type. The repair remains pending a proper, reviewed migration and isolated validation. No production settlement test or payment transaction was run.

## Safe next steps

1. Create a formal Supabase migration using the installed Supabase CLI workflow; do not apply an ad-hoc production SQL patch.
2. Validate the migration against a disposable/local database and run the relevant settlement tests.
3. Re-run Security Advisor after any schema or RPC change.
4. Continue the full review of all 51 no-policy tables and 80 authenticated-callable SECURITY DEFINER functions, prioritizing exposed-schema finance and admin functions.
