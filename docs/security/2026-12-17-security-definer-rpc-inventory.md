# SECURITY DEFINER RPC Inventory — 2026-12-17

## Scope and method

Read-only audit of `public` schema functions that are both:
- marked `SECURITY DEFINER`; and
- executable by the `authenticated` role.

The live catalog returned 80 functions. This is an inventory and first-pass static review, not a full penetration test. No grants, functions, policies, or data were changed.

## Inventory results

| Check | Result |
|---|---:|
| Authenticated-callable SECURITY DEFINER functions | 80 |
| Also executable by `anon` | 1 |
| Functions with no function-level `search_path` setting | 0 |
| Admin-prefixed functions | 11 |
| Seller-prefixed functions | 58 |
| Customer-prefixed functions | 4 |

All 80 functions have a function-level `search_path = ''` setting. The single anonymous-executable function is `public.get_public_product_availability(bigint[])`; its definition and intended public storefront contract were separately reviewed in this audit series.

## Admin RPC review

The 11 `admin_*` functions were inspected at definition level. The reviewed definitions consistently:
- reject a null `auth.uid()`;
- verify that the caller exists in `public.admins`;
- use an empty function search path and schema-qualified database objects.

Additional controls observed in the reviewed admin RPCs include:
- bounded pagination for commission history and exception-review history;
- validation of commission currency/rate and recording of commission changes;
- sandbox-only restrictions for provider and provider-method status changes;
- row locking and pending-state checks for withdrawal review;
- exception-queue membership checks and an audit-log write for payment exception review notes.

These controls are positive evidence, but the admin functions still need runtime negative tests using a non-admin authenticated account and a real admin test account in a non-production environment.

## Seller and customer RPC screening

The catalog scan found `auth.uid()` references in all authenticated-callable SECURITY DEFINER functions except the explicitly public product-availability RPC. Selected seller functions were inspected in detail:

- `request_seller_withdrawal`: checks authentication, locks the store, verifies that the caller is its owner, validates positive amount/currency/account details, uses a request key for retry protection, and calculates available balance after pending/approved withdrawal reservations.
- `seller_initialize_product_stock`: verifies authentication and product ownership, requires an active default location, and delegates stock changes to the inventory adjustment RPCs.
- `seller_invite_store_member`: verifies the caller is the store owner, validates allowed roles, and prevents self-invitation.
- `seller_update_store_member`: verifies store ownership and membership association, prevents owner self-modification, and restricts role values/actions.
- `seller_update_order_status`: restricts the transition to `accepted`, checks `orders.manage`, and deliberately rejects the legacy path because acceptance must use the inventory-reservation RPC.
- `accept_store_invitation`: updates only an invitation matching both the caller's user ID and the supplied store ID.

The broader seller/customer set was screened for function-level search-path configuration and authentication references, but each individual body and each underlying helper's authorization semantics have not yet been fully reviewed. A text match for `auth.uid()` is not proof that every object access is correctly scoped.

## Permission posture

The earlier table-grant review found no direct `anon` or `authenticated` SELECT/INSERT grants on the selected finance tables (`payments`, `payment_attempts`, `payment_commission_snapshots`, `chart_of_accounts`, `journal_entries`, `journal_lines`, `financial_audit_logs`, and `azampay_callback_events`). This supports keeping those records behind trusted server-side functions.

Do not revoke authenticated EXECUTE globally. Many of these RPCs are intended application entry points and have in-function authorization checks. Any permission change must be based on the exact function signature, caller contract, and dependency review.

## Remaining review work

1. Inspect the remaining seller/customer RPC bodies in logical groups, including their helper functions and store permission checks.
2. Verify every admin RPC with non-admin denial tests in a disposable environment.
3. Review the one public anonymous RPC as a deliberate public API and preserve its bounded input and minimal output.
4. Reconcile the Security Advisor's 80-function warning against the documented intended access model; do not suppress warnings until each entry is classified.
5. Keep the separate `payment_settlement` journal constraint migration pending until it can be created with the Supabase CLI workflow and validated outside production.

## Safety statement

This was a read-only catalog and function-definition inspection. No production data, permissions, policies, schema, payment, wallet, or journal entries were modified.
