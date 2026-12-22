# Migration Source Recovery — Dispatch COGS Compatibility Checkpoint

**Date:** 2026-12-22  
**Branch:** `audit/cogs-control-transfer-isolated`  
**Mode:** GitHub source inspection + read-only Supabase migration/schema inspection  
**Writes to database:** none

## 1. Source files recovered from GitHub main

### `supabase/migrations/20261213055750_seller_complete_order_inventory_fulfillment.sql`

The source confirms the current fulfillment RPC:
- requires authenticated store owner;
- locks the order and request scope;
- uses an idempotent `order_inventory_operations` record;
- locks each active order inventory allocation and inventory balance;
- decrements both `on_hand_units` and `reserved_units`;
- appends an `inventory_movements` row with movement type `fulfillment`, reference type `order_fulfillment`, reference ID = order ID;
- increments allocation `fulfilled_quantity`;
- appends an allocation event of type `fulfilled`;
- marks the order `completed` in the same transaction.

**COGS implication:** by the time the existing delivery creation workflow accepts a completed order, stock has already left the on-hand balance. A dispatch accounting event must reference this fulfillment movement and must not decrement on-hand or reserved quantities again. If the goods are physically still in the seller's custody after the fulfillment step, the current movement name/semantics need clarification; do not infer physical carrier handoff from the order status.

### `supabase/migrations/20261213081235_seller_delivery_handoff_tracking_foundation.sql`

The source confirms:
- delivery records are private and tenant-scoped by `store_id`;
- delivery items reference existing inventory allocation IDs and carry planned quantities;
- delivery status events are append-only and idempotent by `(store_id, request_id)`;
- delivery proofs are one per delivery and support recipient name plus confirmation method;
- proof rows do not themselves carry per-item accepted/damaged/lost quantities;
- the event vocabulary includes delivery-level `handed_over`, `delivered`, `delivery_failed`, and `returned`.

**COGS implication:** the current delivery proof/status foundation can provide evidence references, but it cannot yet serve as a quantity-sliced accounting subledger for partial deliveries or mixed outcomes.

## 2. Migration sources not recovered

The live Supabase migration history contains:
- `20261213103548_procurement_supplier_po_foundation`;
- `20261213104010_supplier_goods_receipt_inventory_posting`;
- `20261213104212_procurement_detail_reads_and_receipt_cancellation`;
- `20261216193547_block_cancelled_supplier_receipt_posting`.

The corresponding files were not found at their expected conventional paths under `supabase/migrations/` in the connected GitHub repository. This is a source-recovery gap, not proof that the migrations were never authored. The live schema and function definitions remain the evidence for current behavior.

Other guessed delivery RPC migration filenames also did not resolve at those paths. Do not fabricate source files from the live function definition or claim a complete repository migration baseline.

## 2A. Additional live procurement and inventory findings

The read-only live schema/function inspection confirms:
- `private.purchase_order_items` contains `unit_price`, `line_total`, and the parent purchase order contains `currency`.
- `private.supplier_goods_receipt_items` contains `accepted_good_quantity`, `accepted_damaged_quantity`, and `rejected_quantity`, but no unit cost, landed cost, FX snapshot, or cost-layer reference.
- `public.inventory_movements` stores quantity deltas and before/after quantities only; it has no monetary cost/value columns.
- `public.inventory_movements.movement_type` currently allows `opening`, `receipt`, `adjustment`, `reservation`, `reservation_release`, `transfer_out`, `transfer_in`, `block`, `unblock`, `damage`, `return`, `fulfillment`, `loss`, and `sale`.
- The live `seller_post_supplier_goods_receipt` function increases on-hand by accepted-good plus accepted-damaged quantity, and increases blocked quantity by accepted-damaged quantity. It appends a `receipt` movement for the accepted total and a separate `damage` movement for the blocked portion. It updates PO received counters and receipt status atomically.
- Therefore FIFO cost layers must be created only for the accepted-good quantity. Accepted-damaged quantity must remain excluded from sellable FIFO cost until a verified reclassification event makes it saleable.
- The function currently has no monetary receipt valuation, journal posting, or cost-layer creation step.

**Important compatibility note:** the existing `receipt` movement records total accepted quantity including blocked damaged goods. A future valuation layer must explicitly split the quantities and must not infer saleable cost-layer quantity from the `receipt` movement alone.

## 3. Required design correction

The proposed flow must separate three concepts:
1. **Warehouse fulfillment / stock issue:** existing quantity decrement and immutable fulfillment movement.
2. **Carrier handoff / custody transition:** a delivery evidence event referencing the already-issued fulfillment quantities; no second physical stock decrement.
3. **Control transfer / revenue and COGS recognition:** driven by the snapshotted contract policy and verified quantity-slice evidence, not by order status alone.

For customer-receipt terms, the value can be classified into Inventory in Transit at the appropriate custody event only if the existing fulfillment movement is confirmed to represent physical dispatch from the seller-controlled stock location. If fulfillment occurs earlier than carrier handoff, the model needs a distinct staging/packed-stock location or an explicit custody state; do not pretend the goods are already with the carrier.

## 4. Safe next implementation sequence

1. Recover the missing procurement SQL source from the original authoring branch, backup, or repository history before changing supplier receipt posting.
2. Inspect supplier receipt tables and function definitions in full, then define the cost snapshot fields and valuation policy (FIFO, landed costs, tax, discounts, FX, functional currency).
3. Inspect the actual inventory movement and location model to decide how stock in staging and carrier custody is represented without duplicate quantity deductions.
4. Draft additive SQL changes in GitHub only, with no production apply.
5. Add isolated SQL tests only if an existing free/non-billable non-production database is already available. Do not create a paid branch.
6. Require concurrency, rollback, idempotency, RLS, cross-store isolation, quantity reconciliation, and journal balance tests before production authorization.

## 5. Gate

- Recovered fulfillment source: **PASS**
- Recovered delivery handoff foundation source: **PASS**
- Procurement migration source recovery: **BLOCKED**
- COGS integration: **NOT READY**
- Production database changes: **NONE**
