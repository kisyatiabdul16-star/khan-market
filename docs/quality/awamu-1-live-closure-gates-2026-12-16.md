# Awamu ya 1 — Live closure gate review

**Review date:** 2026-12-16  
**Project:** Khan Market  
**Database project:** `idkeuyhlzhpqugbpntxk` (main Khan Market; not the separate Khan Digital project)  
**Branch reviewed:** `main`  
**Review type:** Live read-only reconciliation, deployed-function privilege metadata, migration inventory, and existing E2E evidence review.

## Executive decision

**Awamu ya 1 is not yet closed.** The normalized inventory ledger and warehouse-transfer lifecycle currently reconcile cleanly. POS, procurement/supplier receiving, and transfer workflows have prior database-level rollback E2E evidence. The main remaining acceptance blocker is the order-to-inventory lifecycle: the live database currently has no order allocation, fulfillment task, allocation event, or order inventory operation rows, so the reservation, release, fulfillment, retry, and concurrency paths have not been proven against a real authenticated session.

No production rows, inventory, order, transfer, supplier receipt, policy, function, payment setting, or schema were changed during this review.

## Live read-only checks

| Check | Current result | Status |
|---|---:|---|
| Inventory balance rows | 11 | Observed |
| Available = on-hand − reserved − blocked violations | 0 | PASS |
| Negative inventory balance rows | 0 | PASS |
| Ledger movement delta vs every balance row | 0 mismatches | PASS |
| Transfer records | 15 | Observed |
| Received transfers | 10 | Observed |
| Cancelled transfers | 5 | Observed |
| Open/requested/approved/in-transit/partial transfers | 0 | PASS |
| Transfer item vs dispatch shipped totals | 0 mismatches | PASS |
| Transfer item vs receipt good/damaged/lost totals | 0 mismatches | PASS |
| Dispatch item vs transfer-out ledger | 0 mismatches | PASS |
| Good receipt / damage block / loss audit movement gaps | 0 | PASS |
| Order inventory allocations | 0 | NOT PROVEN |
| Order fulfillment tasks | 0 | NOT PROVEN |
| Order allocation events | 0 | NOT PROVEN |
| Order inventory operation/idempotency rows | 0 | NOT PROVEN |
| Purchase orders | 0 | No live fixture |
| Supplier goods receipts | 0 | No live fixture |

The transfer exception check joins each receipt line to its **receipt ID** and product ID. Historical loss entries are audit-only zero-delta movements because source stock was already deducted at dispatch; they must not cause a second stock deduction.

## Deployed order lifecycle RPC metadata

The following deployed RPCs were found executable by `authenticated` and not executable by `anon`. Each reviewed function is `SECURITY DEFINER` with an empty `search_path`:

- `create_market_orders_with_inventory(text,text,text,jsonb,uuid)`
- `seller_reserve_order_inventory(bigint,uuid)`
- `seller_complete_order_with_inventory_fulfillment(bigint,uuid)`
- `seller_update_fulfillment_task(uuid,text,uuid,bigint)`
- `customer_cancel_accepted_order_with_inventory_release(bigint,uuid)`
- `seller_reject_order_with_stock_release(bigint)`
- `seller_create_inventory_transfer(...)`
- `seller_dispatch_inventory_transfer(...)`
- `seller_receive_inventory_transfer(...)`
- `seller_post_supplier_goods_receipt(uuid,uuid)`

This is privilege metadata and static-definition evidence, **not** proof that the order lifecycle works end-to-end for real signed-in roles.

## Existing rollback E2E evidence

The existing `docs/quality/awamu-1-e2e-verification-2026-12-14.md` records passing transaction-rollback simulations for:
- POS cash sale, idempotent close, cash reconciliation, and fail-closed TZS stock guard;
- purchase order submission/approval, supplier receipt inspection, partial and final receipt posting, and replay protection;
- transfer create/submit/approve/dispatch/receive, damaged/lost accounting, partial receipt, cancellation and idempotency.

These tests rolled back their fixtures. Empty live POS/procurement/order lifecycle tables therefore do not mean the workflows were runtime-tested with retained production records.

## Required closure work

### A. Authenticated order lifecycle — BLOCKING

Run through the actual application with separately signed-in accounts and owner-approved internal test stock. Do not use the published Abas store Abaya listing or any other live-looking product as a test fixture.

Required positive and negative cases:
1. Checkout creates order + all reservations + ledger/allocation events atomically.
2. Same checkout request replay returns the original result without duplicate order or movement; same key with changed payload is rejected.
3. Insufficient stock rolls the entire checkout back; no partial order, allocation, or reservation remains.
4. Seller reservation replay is idempotent; a different request cannot reserve the same stock twice.
5. Fulfillment task sequence is enforced: pending → picking → picked → packing → packed → ready_for_dispatch.
6. Fulfillment completion deducts on-hand and reserved together once; replay does not deduct twice.
7. Customer cancellation of an accepted order releases remaining reservations once, without changing on-hand.
8. Seller rejection of an eligible pending order releases any reservation once.
9. Payment/payment-attempt states that require resolution block cancellation/rejection rather than silently releasing inventory.
10. Concurrent checkout/reservation attempts against limited stock never oversell and leave no orphan reservation.
11. Cross-store and cross-account attempts are denied.

The live SQL execution context does not provide an authenticated user session. Do not impersonate a customer or seller by setting JWT claims as a database administrator. Use real browser sessions and actual account permissions for these acceptance tests.

### B. Existing order history — SAFE HANDLING

The owner previously classified the existing pending orders as test history, not real customer demand. Keep them unchanged. Do not auto-cancel, reserve stock for, or alter their status as part of this work.

### C. POS / legacy stock prerequisite

The prior POS verification found one TZS test product blocked by `LEGACY_STOCK_RECONCILIATION_REQUIRED` while a pending legacy marketplace order and NULL legacy stock projection exist. Keep this fail-closed guard. Reconcile the legacy test order/stock projection through an approved workflow before expecting that specific product to complete a TZS POS sale.

### D. Browser role acceptance — BLOCKING

Run the integrated deployed site with:
- seller owner;
- permitted inventory/warehouse member;
- cashier;
- customer A and customer B;
- admin-only account;
- unrelated authenticated account.

Verify navigation, language changes, responsive layout, all core actions, loading/empty/error states, and authorization boundaries. Specifically prove customer A cannot read customer B's orders; a store member cannot cross stores or exceed permissions; a non-admin cannot obtain admin data by manually calling RPCs; and an admin-only account can reach the admin workspace without being a seller.

### E. Auth and security — BLOCKING

- Enable Supabase Auth **Leaked Password Protection** in the Auth settings, then rerun security checks. This is an owner-side Auth setting and was not changed here.
- Review the single anon-executable SECURITY DEFINER function `get_public_product_availability(bigint[])` and preserve it only if its published-product-only output remains intentionally public and bounded.
- Review authenticated-executable SECURITY DEFINER RPCs individually. The linter's 77 warnings are not, by themselves, a reason for blanket revocation; intended RPC workflows must remain functional and each function must enforce actor, store, permission, and object ownership.
- Review the linter's multiple permissive policy warnings on orders, stores, and withdrawal requests without broadening or weakening RLS.
- Do not grant direct browser SELECT on payment/payment-attempt tables to make dashboards work.

## Separate launch gate: payment verification

The payment provider verification/settlement path remains a separate production launch blocker. The currently deployed verification function was previously reviewed as a placeholder, and the callback does not itself prove provider-side payment verification. Do not mark payments as settled from browser input or an unverified callback. Production payment acceptance requires the official provider contract, trusted server-to-server verification of amount/currency/reference/environment, and tested idempotent server-side settlement.

## Final status

- **Inventory balance and movement ledger:** reconciled.
- **Warehouse transfer lifecycle:** reconciled; no outstanding transfer states.
- **POS / procurement / supplier receiving:** prior rollback E2E simulations pass; live operational fixtures remain absent.
- **Order allocation / release / fulfillment:** deployed code and grants reviewed, but authenticated E2E acceptance is still open.
- **Browser role acceptance and Auth security setting:** open.
- **Payment settlement:** separate production launch gate remains open.

Do not declare the whole Awamu ya 1 complete until the blocking authenticated order lifecycle, browser role acceptance, and Auth security checks above have passed with recorded evidence.
