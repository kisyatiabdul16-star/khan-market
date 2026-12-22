# Supplier Receipt Cost-Layer Valuation — Isolated Model

**Status:** model and design only; no database schema or data changes  
**Branch:** `audit/cogs-control-transfer-isolated`

## Live-system constraints verified read-only

- PO header stores purchase currency; PO item stores purchase unit price and optional line total.
- Posted supplier receipt item stores received, accepted-good, accepted-damaged and rejected quantities.
- Current supplier receipt posting updates physical inventory quantities and immutable movement rows, but does not persist acquisition cost, FX, landed cost, or FIFO layer IDs.
- Posted receipt and receipt-item rows are protected by immutability triggers.
- Inventory movement rows are append-only and quantity-only.
- Current receipt RPC inserts a receipt movement for accepted-good + accepted-damaged quantity, then a separate damage movement for the blocked damaged portion. Consequently, a future FIFO process must not derive sellable quantity from the receipt movement quantity alone.
- Existing inventory balance and movement RLS is permission-based for authenticated store members. Receipt valuation additions must preserve tenant ownership and not expose private supplier cost details to unrelated stores.
- The existing journal is not yet suitable for seller COGS posting: its current source types and missing store attribution must be resolved before any seller journal integration.

## Cost-layer rule

Create saleable FIFO quantity only for accepted-good units.

Let:
- (Q_g) = accepted-good quantity
- (Q_d) = accepted-damaged quantity
- (Q_r) = rejected quantity
- (P) = purchase unit price in purchase currency
- (L) = landed cost allocated to accepted goods (excluding rejected goods)
- (F) = verified FX rate into seller functional currency

The quantity reconciliation gate is:

[
Q_{received}=Q_g+Q_d+Q_r
]

For the isolated arithmetic model, landed cost is allocated evenly across accepted units (Q_g+Q_d). The good-stock layer quantity is (Q_g), and its unit cost is:

[
C_{good}=operatorname{round}_{currency}left((P+rac{L}{Q_g+Q_d})Fight)
]

The damaged accepted units are valued separately in a blocked/damaged valuation bucket. They are never included in saleable FIFO quantity until a verified quality reclassification. Rejected quantities receive no inventory cost layer.

**Policy caveat:** equal per-unit landed-cost allocation is only a baseline model. Production policy must support an explicit allocation basis (quantity, weight, volume, value, or direct attribution) and capture freight, duties, non-recoverable taxes, discounts, rebates, and FX source/time. This model does not choose that accounting policy for the business.

## Model tests added

`tests/accounting/test_receipt_cost_layer_model.py` covers:
1. Only accepted-good quantity enters sellable FIFO.
2. Accepted-damaged units are excluded from sellable FIFO.
3. Rejected units do not receive landed-cost allocation.
4. Foreign currency is converted into functional currency using a supplied FX rate.
5. Receipt quantity mismatch is rejected.
6. Zero/invalid FX is rejected.
7. An all-damaged receipt creates no sellable layer.

**Local result: 7/7 PASS.** This is a pure Python arithmetic model, not a PostgreSQL or Supabase integration test.

## Required production design before implementation

1. Persist immutable receipt valuation snapshots and FIFO cost layers, keyed by store/product/location/receipt item.
2. Split accepted-good and accepted-damaged valuation; add a controlled damaged-to-good reclassification event.
3. Define FX source, timestamp, functional currency, rounding precision, and landed-cost allocation policy.
4. Make supplier receipt posting and layer creation atomic; identical request replay must not create a second layer.
5. Reconcile posted receipt quantity, inventory movements, good FIFO quantity, damaged blocked quantity, and total carrying value.
6. Add concurrency, rollback, idempotency, RLS, cross-store isolation, and reversal tests on an already available free/non-production environment.

## Gate

- Read-only live schema/function inspection: **PASS**
- Isolated receipt valuation model: **7/7 PASS**
- Live cost-layer integration: **NOT IMPLEMENTED**
- Production migration: **NOT AUTHORIZED / NONE APPLIED**
