# Khan Market — Current Schema Integration Audit for Per-Dispatch COGS

**Audit date:** 2026-12-22  
**Scope:** read-only inspection of the existing hosted Khan Market schema and routines  
**Safety:** no data writes, DDL, migration, RPC invocation, paid branch, or production change was performed.

## Executive result

**Integration readiness: BLOCKED — design only.**

The existing platform has useful foundations (inventory balances and immutable movements, order allocations, delivery records/events/proofs, chart of accounts, journal entries/lines, and a balanced-posting validator). However, the current accounting and fulfillment contracts do not yet support safe per-dispatch COGS. The feature must be adapted to the existing schema, not bolted on by treating delivery status as accounting evidence.

## 0. Live migration history checkpoint

The hosted project's migration history was read successfully. It includes the existing procurement sequence:
- `20261213103548_procurement_supplier_po_foundation`;
- `20261213104010_supplier_goods_receipt_inventory_posting`;
- `20261213104212_procurement_detail_reads_and_receipt_cancellation`;
- `20261216193547_block_cancelled_supplier_receipt_posting`.

The history also includes the fulfillment, delivery handoff/status/proof, and payment/delivery settlement migrations. This confirms the live migration ledger has these feature checkpoints; it does **not** recover or verify the matching SQL source files in the GitHub branch. GitHub code search on the default branch did not return the migration source files. No migration was applied during this audit.

## 1. Confirmed existing foundations

- Inventory: `public.inventory_balances`, `public.inventory_movements`, and location records.
- Order reservation/fulfillment: `public.order_item_inventory_allocations`, `public.order_inventory_operations`, and allocation events.
- Delivery: `private.order_deliveries`, `private.order_delivery_items`, `private.order_delivery_events`, and delivery proofs.
- Accounting: `public.chart_of_accounts`, `public.journal_entries`, and `public.journal_lines`.
- Existing journal posting validator requires at least two lines, positive debit and credit totals, and exact debit/credit equality. Posted journal entries and their lines are protected from mutation.
- Existing journal entries have a unique idempotency key.

## 2. Blocking schema/routine mismatches

### A. Fulfillment currently removes physical stock before delivery handoff

The current `seller_complete_order_with_inventory_fulfillment` routine:
- reduces `inventory_balances.on_hand_units` and `reserved_units`;
- writes an immutable `inventory_movements` row with movement type `fulfillment`;
- increments allocation `fulfilled_quantity`;
- marks the order `completed`.

The current `seller_create_order_delivery` routine only accepts orders already marked `completed`, and it assigns delivery item quantities against already-fulfilled allocation quantities.

**Implication:** the current flow treats fulfillment completion as stock leaving on-hand before the delivery handoff. A new dispatch handler must not deduct the same stock again. The accounting design must define whether the existing fulfillment movement is the physical custody boundary or whether delivery handoff is a later custody transfer, and reconcile the gap explicitly.

### B. Delivery events do not yet provide a per-item accepted/delivered quantity ledger

- `private.order_delivery_items` stores delivery, allocation, and planned quantity.
- `private.order_delivery_events` stores status transitions and metadata.
- `seller_update_order_delivery_status` records a delivery-level status event and timestamp; it does not post accounting or record per-item accepted/delivered quantities.
- The allowed `handed_over` transition records the handoff timestamp, but the function does not itself verify the contract's control-transfer policy or attach recipient acceptance evidence.
- Partial/mixed outcomes need item-level quantity slices; a single delivery-level status is insufficient for good/damaged/lost/returned quantities.

**Implication:** status `handed_over` or `delivered` must not be used alone to recognize revenue or COGS. The future design needs immutable, idempotent quantity-slice evidence tied to delivery item/allocation.

### C. Procurement captures purchase prices, but the receipt-to-inventory cost bridge is missing

The existing procurement foundation includes:
- `private.purchase_orders.currency`;
- `private.purchase_order_items.unit_price` and `line_total`;
- supplier receipt item quantities for accepted-good, accepted-damaged, and rejected units.

The inspected `seller_post_supplier_goods_receipt` routine posts accepted quantities into `inventory_balances` and `inventory_movements`, and blocks accepted-damaged quantities. It does not persist unit acquisition cost, currency, landed-cost allocation, or a FIFO cost layer onto the inventory movement or a valuation ledger.

**Implication:** purchase order unit price is a possible source input, not a proven carrying cost. The valuation policy must define which accepted quantities receive cost, how freight/tax/discounts/FX are allocated, and how receipt cost is snapshotted before sales dispatch can consume it.

### C. The current chart of accounts has no inventory/COGS/sales accounts

The currently seeded system accounts include payment clearing, cash/bank, seller funds payable, delivery partner payable, customer refunds payable, marketplace commission revenue, delivery commission revenue, and payment processing expense.

No system account was found for:
- Inventory asset;
- Inventory in Transit asset;
- Cost of Goods Sold;
- Seller/product sales revenue;
- delivery damage/loss expense or carrier claim receivable.

**Implication:** the accounting policy and account ownership model must be defined before a COGS journal can be posted. Do not assume marketplace commission revenue is seller product revenue.

### D. Current journal entry contract is marketplace-settlement oriented

The live `journal_entries.source_type` check permits only:
`payment`, `commission`, `refund`, `withdrawal`, and `adjustment`.

The inspected `journal_entries` columns do not include a `store_id` tenant key. `chart_of_accounts` is a global account catalog with globally unique account codes and system keys.

The current `post_journal_entry(uuid)` routine only locks a draft entry and changes its status to posted; the posting trigger performs the balance check. It does not create source accounting lines or resolve store ownership.

**Implication:** do not write seller-level COGS into this journal without resolving tenant attribution, ownership of inventory and revenue, account mapping, source-type compatibility, and access control. The current journal may be intended for platform-level payment/commission flows, not a seller subledger.

## 3. Safe target flow using the existing concepts

1. Preserve the current reservation and fulfillment controls; do not deduct stock a second time.
2. Establish an explicit custody boundary for the current fulfillment movement and delivery handoff.
3. At actual dispatch/handoff, create an immutable dispatch record and exact allocation quantity slices. The record must reference the existing fulfillment movement and delivery item.
4. Store a contract-policy snapshot: control transfers at carrier acceptance or verified customer receipt.
5. Store immutable item-level outcome events: accepted, good delivered, damaged, lost, returned, and still in transit; validate that quantities reconcile to the dispatched quantity.
6. Allocate cost per dispatch from a defined cost valuation source. The live schema inspected so far did not expose FIFO cost layers, receipt-cost snapshots, or immutable per-dispatch cost allocations.
7. Only after account ownership and tenant-safe journal architecture are resolved, post Inventory to Inventory in Transit at handoff where appropriate, then Inventory in Transit to COGS on control transfer. Damage/loss follows a separate write-off/claim path.
8. Use unique event/idempotency keys and one transaction for quantity-slice state, cost allocation, stock/accounting references, and journal posting.

## 4. Required next gates (no production changes)

- Recover and compare the repository migration source against the live migration history; GitHub code search did not return usable migration source matches during this audit.
- Determine whether accounting is platform-wide, seller-owned, or a dual subledger; do not assume from current global chart/journal tables.
- Inspect procurement receipt posting and product-cost data to decide the source of carrying cost and valuation method.
- Design item-level delivery outcome records and contract evidence using existing delivery proof/events without overloading status labels.
- Write an isolated SQL migration draft and tests in GitHub only; do not apply it to the hosted project.
- Only run database integration tests if a no-cost non-production environment already exists and can be used safely. Do not provision paid branches without explicit approval.

## 5. Release decision

**Current schema audit: PASS (read-only inspection completed).**  
**Per-dispatch COGS integration: BLOCKED / NOT READY.**  
**Production database: unchanged.**
