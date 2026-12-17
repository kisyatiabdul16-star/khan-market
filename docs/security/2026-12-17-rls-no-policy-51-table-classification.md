# RLS Enabled Without Policies — 51-Table Classification — 2026-12-17

## Executive result

Supabase Security Advisor reports 51 tables with RLS enabled and no policies. A read-only catalog audit confirmed the 51 application tables are exactly:
- 29 tables in `private`
- 22 tables in `public`

For all 51 tables, neither `anon` nor `authenticated` has direct table-level SELECT, INSERT, UPDATE, or DELETE privileges. Therefore the absence of policies does not currently create direct Data API table access for these two API roles.

No policies, grants, table settings, or data were changed.

## Schema breakdown

| Schema | Tables with RLS and no policies | Direct anon/authenticated table privileges |
|---|---:|---|
| `private` | 29 | None |
| `public` | 22 | None |
| **Total** | **51** | **None on these 51 tables** |

The 29 private tables include operational data such as POS/cash sessions, checkout idempotency, delivery records and proofs, delivery partner ledger/snapshots, procurement and purchase orders, supplier receipts, and store permission catalog/audit tables.

The 22 public tables include payment and financial records, provider configuration, commission configuration/history, journal entries/lines, fulfillment and stock-release records, and AzamPay callback events.

## Interpretation

### 1. These 51 findings are currently INFO, not a demonstrated exposure

RLS is enabled, and no policies means the API roles have no row policy that would allow rows through RLS. More importantly, catalog privilege checks confirm `anon` and `authenticated` have no direct table privileges on these 51 tables.

Do not create blanket policies simply to silence the advisor. That could expose financial, customer, delivery, procurement, or audit data.

### 2. The private schema is not a reason to add user-facing policies

The `private` schema has USAGE granted to `authenticated`, but the 29 tables themselves have no direct table privileges for `anon` or `authenticated`. The schema is intended for backend implementation details. Existing privileged RPCs can access these tables after performing their own authorization checks.

Keep these tables without client table grants unless a documented product requirement proves otherwise. Do not expose them through direct REST table access as a shortcut.

### 3. Public schema does not mean public table access

The 22 tables in `public` have RLS enabled but no direct table privileges for `anon` or `authenticated`. Their presence in the exposed schema does not by itself grant table access. Public schema USAGE and table-level privileges are separate.

For seller/customer workflows, continue using narrowly scoped RPCs and safe views rather than granting broad direct table access.

## Separate platform-owned findings

The broader catalog scan also found RLS-enabled, no-policy relations outside the 51 Advisor findings:
- 16 tables in `auth`: Supabase Auth internal tables; API roles had no direct table privileges.
- 1 table in `realtime`: `realtime.messages`, where anon/authenticated table privileges exist, but there are no RLS policies. Do not add a permissive policy without a concrete Realtime authorization design.
- 9 tables in `storage`: six have API-role table privileges. These are Storage-managed internal tables and are not part of the 51 application-table Advisor finding. Storage object access is separately controlled by `storage.objects` policies and Storage API behavior. Do not add policies to Storage internal tables as an attempt to clear the Advisor.

These platform-owned relations need platform-specific review, not application-wide blanket policies.

## Recommended action

1. Keep the 51 application tables RLS-enabled and without direct client table grants for now.
2. Review every `SECURITY DEFINER` RPC that reads/writes these tables for explicit authentication, store/customer ownership, role/permission checks, and input validation. The earlier RPC audit is a static first pass; negative cross-store tests remain outstanding.
3. For any future direct table access requirement, design a table-specific policy with ownership/role conditions and both `USING` and `WITH CHECK` for UPDATE. Grant only the required SQL privileges after review.
4. Re-run Security Advisor after changes and compare findings; do not optimize for zero lints at the cost of weakening access control.

## Verification limits

The audit used PostgreSQL catalogs for RLS flags, policy counts, table privileges, and schema USAGE. It did not perform HTTP requests using real anon/authenticated JWTs, inspect every RPC dependency, or test every application screen. Runtime IDOR tests using two independent stores and customer accounts are still required.

## Change statement

Read-only audit only. No production schema, grants, policies, or rows were changed.
