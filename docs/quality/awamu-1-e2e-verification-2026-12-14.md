# Awamu ya 1 — End-to-end verification evidence

**Verification date:** 2026-12-14  
**Scope:** Unified Inventory & Order Lifecycle, POS, Procurement, Supplier Goods Receiving, and Warehouse Transfers.  
**Environment:** Supabase project connected to the Khan Market repository.  
**Test method:** Authenticated RPC calls under simulated JWT subject claims, wrapped in database transactions and rolled back. These are database-level E2E simulations, not authenticated browser acceptance tests.

## Results

### POS cash sale

- Opened a cash session and verified replay safety for the open request.
- Created a POS draft and verified create idempotency.
- Confirmed underpayment is rejected before any sale completion.
- Completed a USD cash sale: total 10.00, cash received 12.00, change 2.00.
- Verified the product's legacy stock projection and normalized inventory balance both decreased by one, with exactly one sale ledger movement.
- Verified completion idempotency and cash-session close reconciliation: opening float 100.00 + net tender 10.00 = expected cash 110.00, zero variance.
- Verified close idempotency.
- Entire test transaction rolled back. No cash session, sale, tender, drawer, stock update, or movement remained.

**Result: PASS (rollback simulation).**

### POS TZS fail-closed guard

- Tested the TZS Abaya product while a pending marketplace order exists and its legacy `products.stock` value is NULL.
- POS correctly rejected completion with `LEGACY_STOCK_RECONCILIATION_REQUIRED`.
- Verified no tender was created and the inventory balance and legacy stock value were unchanged.

**Result: PASS (safe rejection).**  
**Operational follow-up:** reconcile the pending marketplace order and legacy stock projection before expecting this particular product to complete a TZS POS sale. Do not bypass this guard.

### Procurement and Supplier Goods Receiving

- Created a supplier and a USD purchase order with one product line (quantity 4).
- Added the PO item, submitted the PO, and approved it.
- Recorded a receipt with 2 good, 1 damaged, and 1 rejected unit; damage and rejection reasons were required.
- Verified receipt creation idempotency and posting idempotency.
- Verified the PO became partially received; accepted good/damaged counters and rejected counter were distinct.
- Verified inventory posting added 3 physical units, blocked 1 damaged unit, and created separate receipt and damage ledger movements.
- Recorded and posted a second receipt for the replacement unit; verified the PO moved to received.
- Verified cumulative accepted quantity, blocked quantity, and three expected ledger movements.
- Verified a posted receipt cannot be updated.
- Entire test transaction rolled back. No supplier, PO, PO item, goods receipt, receipt item, stock update, or movement remained.

**Result: PASS (rollback simulation).**

### Warehouse Transfers

Full lifecycle:
- Created a transfer with two product lines, submitted as the owner, and approved by a different authorized user.
- Verified source reservation movements.
- Dispatched both lines and verified dispatch idempotency.
- Received one line as good plus damaged stock and the other as lost.
- Verified the transfer reached received, source stock and reservations reconciled, good/damaged stock entered the destination correctly, damaged units were blocked, and lost units produced an audit-only zero-delta movement.
- Verified receipt idempotency.

Cancellation:
- Created, submitted, and separately approved a second transfer.
- Cancelled it before dispatch.
- Verified the reservation was released, cancellation event reported the released quantity, and replaying the same cancellation request was idempotent.

Partial lifecycle:
- Dispatched one unit from a two-unit transfer and received it.
- Verified the transfer remained in transit while the remaining unit had not shipped.
- Dispatched the second unit, verified partially received, then received it as damaged.
- Verified cumulative status reached received and stock/blocked quantities reconciled.

All transfer E2E simulations rolled back without leaving test records or changing stock.

**Result: PASS (rollback simulations).**

## Database-wide reconciliation

- Existing transfers: 15 total — 9 received, 3 cancelled, 2 requested, 1 in transit.
- All 15 existing transfers passed dispatch-item, dispatch-ledger, receipt-ledger, damage-ledger, loss-movement, and status reconciliation.
- No `MISSING_LOSS_MOVEMENT` finding in the transfer audit.
- No settled/in-transit reservation reconciliation mismatches.
- No requested transfer had an outstanding reservation.
- Inventory balance invariant failures: 0.
- Negative inventory balance failures: 0.
- Inventory movement snapshot invariant failures: 0.
- Negative movement snapshot failures: 0.

The two old requested transfers have no dispatch or reservation movements. The in-transit transfer has a dispatch record and matching transfer-out ledger movement, but no receipt record yet. These existing records were not changed because their operational disposition must be confirmed; a receipt must not be fabricated.

## Security review

- No critical Supabase security findings were reported.
- The POS, procurement, goods-receipt, and transfer RPCs checked in this run are not executable by `anon`; they are executable by `authenticated`.
- These RPCs are SECURITY DEFINER with an empty search_path and perform authenticated-user and store-permission checks.
- Supabase still reports a generic authenticated SECURITY DEFINER lint warning across many public RPCs. This requires endpoint-by-endpoint review; mass revocation would break intended application workflows.
- The anonymous public product-availability RPC is intentionally exposed and remains a separate narrow public endpoint.
- Leaked Password Protection remains disabled in Supabase Auth and requires an owner-side dashboard setting.

## Remaining Phase 1 close criteria

1. Authenticated browser acceptance for owner, inventory manager, cashier, warehouse staff, and customer roles.
2. Reconcile the pending TZS marketplace order / legacy stock prerequisite before completing POS sale of the affected product.
3. Confirm the intended disposition of the two old requested transfers and the one in-transit test transfer. Do not mutate them without that confirmation.
4. Enable Supabase Auth Leaked Password Protection and rerun the security review.
5. Complete the final integrated browser regression and verify the deployed main branch.

## Overall conclusion

The database-level rollback E2E simulations for POS, Procurement, Goods Receiving, and Transfers passed. Inventory and transfer ledger reconciliation passed with zero invariant failures. **Awamu ya 1 is not yet declared closed** because authenticated browser acceptance and the listed operational/security follow-ups remain open.
