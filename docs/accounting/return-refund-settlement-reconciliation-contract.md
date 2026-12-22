# Return, Refund, Reversal & Seller Settlement Reconciliation Contract

**Status:** isolated design and model verification only  
**Branch:** `audit/cogs-control-transfer-isolated`  
**Production impact:** none.

## 1. Scope

This checkpoint tightens the boundary between physical returns, commercial credit notes, seller-book reversals, and Khan platform seller-payable settlement. These are related events but not interchangeable.

- A physical return is not automatically a refund.
- A refund/credit note is not proof that goods physically returned.
- A post-control-transfer return reverses only the original recognized revenue and original FIFO COGS slice approved by the credit workflow.
- Returned goods remain quarantined/blocked until inspection confirms saleable condition.
- A pre-control-transfer failed delivery does not reverse revenue/COGS that was never recognized; it reconciles transit quantity and original carrying value.
- A platform seller-payable adjustment must not be posted again as seller gross revenue or COGS.

## 2. Immutable return linkage

Every return/credit event must reference:
- original order item and dispatch item;
- original control-transfer event, if one exists;
- original FIFO cost-allocation slice IDs and exact quantity/value being reversed;
- physical return receipt and quality outcome, if goods are physically returned;
- credit-note/refund source ID and currency/amount;
- tenant/store and inventory-owner snapshot;
- idempotency key and canonical payload hash.

The reversal must use original consumed FIFO slices, not current FIFO layers. A return may be financially accepted before the goods are physically received; in that case reverse the approved financial amounts but do not increase physical/on-hand or saleable inventory. If goods arrive damaged, quarantine them and do not restore saleable stock.

## 3. Return quantity and value rules

For each original dispatch slice:
- cumulative returned quantity cannot exceed control-transferred quantity;
- cumulative COGS reversal cannot exceed original COGS for the returned quantity;
- cumulative revenue/credit reversal cannot exceed original recognized revenue for that sale slice;
- exact original FIFO layer IDs, quantities, unit costs, and currency rounding are retained;
- partial returns reverse proportionally only when the approved credit-note policy says proportional; otherwise use explicit item-level credit amount;
- repeated identical event replay returns the stored result; same key with changed payload is rejected.

For each physical return:
- quantity received is recorded once;
- accepted-good quantity moves to saleable inventory only after quality approval;
- damaged/unsaleable quantity stays blocked/quarantined;
- no quality reclassification may invent quantity or alter original cost;
- financial credit and physical receipt reconcile independently, with visible pending exceptions when one side is missing.

## 4. Seller settlement bridge

For a settlement scope and currency, calculate the expected seller payable from explicit components:

`expected_net = gross_seller_sales - approved_sales_refunds - Khan_commission - delivery_fees - payment_fees - reserves + reserve_releases +/- approved_adjustments`

All components must be sourced, signed, tenant-scoped, currency-consistent, and linked to stable source IDs. Refunds must not be deducted twice if they are already reflected in gross sales. Reserves are liabilities/holds, not expenses; reserve release is a separate positive component. Adjustments require an approved reason and source record.

Reconciliation compares the calculated amount with the platform seller-payable ledger for the same seller, settlement batch, currency, and cutoff. It must report the difference; it must never insert an unexplained plug/balancing line. Any mismatch blocks settlement close or raises a visible exception.

The seller book may record gross sales and each seller-side deduction separately. The platform book records its own seller payable and fee revenue. The two books are linked through settlement references; neither book duplicates the other's revenue recognition.

## 5. Required integration tests before release

Run only in an already available, approved non-production database:
- partial return after transfer with exact original FIFO slices;
- refund issued before physical return and later receipt;
- physical return received without approved refund;
- damaged returned goods quarantined;
- duplicate and payload-mismatch replay;
- cumulative return quantity, COGS reversal, and revenue credit overrun;
- settlement with refunds, commission, delivery/payment fees, reserves and releases;
- duplicate source deduction and missing source ID rejection;
- cross-currency batch rejection or separately scoped currency conversion;
- mismatch between calculated seller payable and platform ledger;
- rollback, concurrent return processing, RLS, and seller isolation.

Pure model tests do not satisfy PostgreSQL/Supabase integration, RLS, or concurrency requirements.

## 6. Release gate

- Return/reversal arithmetic model: isolated only.
- Settlement component reconciliation model: isolated only.
- Live RPC/ledger integration: NOT IMPLEMENTED.
- Database migrations and production writes: NOT AUTHORIZED / NONE APPLIED.
- Production readiness: NO until policy decisions and integration matrix pass.
