# Khan Market — Seller Subledger and Account Ownership Design

**Date:** 2026-12-22  
**Status:** design checkpoint only; not a migration  
**Branch:** `audit/cogs-control-transfer-isolated`  
**Safety:** derived from read-only schema inspection. No production data, schema, or RPC was changed.

## 1. Decision: separate seller books from the Khan platform general ledger

The live `public.chart_of_accounts` is a global catalog. The live `public.journal_entries` has no `store_id` and currently supports marketplace/payment source types, not seller inventory/COGS sources. Its seeded accounts are platform settlement accounts (payment clearing, cash/bank, seller funds payable, delivery partner payable, refunds payable, marketplace commission revenue, delivery commission revenue, payment processing expense).

**Do not add seller product revenue or seller COGS into the current platform journal as if it were the seller's own books.** That would blur ownership and could misstate Khan's revenue and assets.

Recommended model: two explicitly linked but separately owned accounting books.

1. **Seller subledger (seller-owned commercial book):** inventory asset, inventory in transit, seller product sales, COGS, sales returns, inventory damage/loss, supplier payable/receivable, and seller-specific adjustments. Every entry is scoped to a `store_id` and, where applicable, an inventory owner.
2. **Khan platform GL (platform book):** payment clearing, seller funds payable, commissions earned by Khan, delivery partner payable, refunds payable, and platform expenses. The existing global journal remains platform-owned unless a separate, approved accounting architecture changes that decision.

A seller may use Khan's platform settlement records to reconcile amounts due, but seller revenue and COGS must not be inferred from the platform's seller-payable liability.

## 2. Ownership rules before account mapping

The system must know who owns the goods and who owns the sale before choosing accounts.

| Commercial arrangement | Inventory asset owner | Product revenue / COGS book |
|---|---|---|
| Marketplace seller owns stock | Seller/store | Seller subledger |
| Khan buys and resells stock (principal) | Khan | Khan platform/merchant book, not seller subledger |
| Consignment stock | Contractually identified consignor until control changes | Recognize according to the actual principal/agent and control arrangement |
| Unknown / disputed ownership | Unresolved | Block automated accounting recognition |

A `store_id` is a tenant boundary, not proof that the store owns every product. The target model needs an explicit owner/merchant party reference or an immutable ownership snapshot on the receipt/stock layer.

## 3. Seller account catalog and mapping

Use stable semantic keys, not account names or numeric codes embedded in RPC logic. Proposed minimum seller-side keys:

| Semantic key | Type | Normal balance | Purpose |
|---|---|---|---|
| `seller_inventory` | asset | debit | Saleable stock at carrying cost |
| `seller_inventory_in_transit` | asset | debit | Stock issued from warehouse but not yet transferred to customer |
| `seller_sales_revenue` | revenue | credit | Seller's gross product revenue at control transfer |
| `seller_sales_returns` | contra_revenue | debit | Reversal for accepted customer returns after sale recognition |
| `seller_cogs` | expense | debit | Carrying cost of quantities whose control transferred |
| `seller_inventory_damage` | expense | debit | Damage/write-off not classified as sale COGS |
| `seller_inventory_loss` | expense | debit | Lost stock not classified as sale COGS |
| `seller_supplier_payable` | liability | credit | Supplier obligations, if seller accounting includes AP |
| `seller_carrier_claim_receivable` | asset | debit | Claim recognized only when recovery criteria are met |

These are semantic requirements, not approved account codes. Do not seed them into the current global chart as part of this design-only step.

Each seller mapping must be unique within its tenant and effective-dated. Enforce:
- `(store_id, semantic_key, effective_from)` uniqueness;
- one active mapping per `(store_id, semantic_key)` at a given effective time;
- account type and normal-balance compatibility;
- no cross-store mapping reads or writes;
- no client-supplied account IDs accepted without server-side ownership validation;
- immutable mapping snapshots on posted entries so later remapping cannot rewrite history.

System defaults may be templates, but each seller book must have explicit ownership and activation state. A missing, inactive, or incompatible mapping blocks posting and raises a reconcilable exception; never silently route seller COGS to Khan's commission or seller-payable account.

## 4. Event-to-ledger posting contract

All money values use integer minor units or fixed-precision numeric with an explicit currency; never binary floating point. Every source event is idempotent and tenant-scoped.

| Business event | Seller subledger | Platform GL |
|---|---|---|
| Supplier receipt accepted-good stock | Dr seller inventory; Cr supplier payable / receipt clearing | No seller stock entry |
| Warehouse fulfillment / stock issue, before control transfer | Dr inventory in transit; Cr inventory | No seller sale entry |
| Customer control transfer | Dr COGS; Cr inventory in transit; Dr settlement/receivable; Cr seller sales revenue (subject to the seller's sales/settlement policy) | Existing payment settlement flow records seller payable and Khan fees; avoid duplicating seller gross revenue |
| Damage before control transfer | Dr damage expense or claim asset (only if recognition criteria met); Cr inventory/in-transit | No sales COGS |
| Loss before control transfer | Dr loss expense or claim asset (only if recognition criteria met); Cr inventory/in-transit | No sales COGS |
| Accepted return after control transfer | Reverse/credit seller sales return and reverse COGS only for recoverable returned quantity; record returned stock to quarantine/blocked inventory until inspected | Platform refund/payable flow handled separately |
| Reclassification from blocked to saleable | Transfer value between blocked/quarantine and saleable inventory buckets; no new on-hand quantity | No platform revenue/expense |

**Important:** the exact debit/credit treatment for customer consideration and seller settlement depends on whether the seller subledger records a customer receivable, a marketplace clearing receivable, or a net settlement receivable. Define this policy once and reconcile it to the existing Khan seller-payable settlement entries. Do not create both a gross receivable and a net payable for the same sale without a clearing bridge.

The current fulfillment RPC already decreases physical `on_hand_units` and `reserved_units`. The future accounting transition must reclassify value to inventory-in-transit, not deduct physical quantity again. If the contractual control boundary is carrier acceptance, post COGS at verified carrier acceptance; if it is customer receipt, keep the value in transit until verified customer receipt. A delivery status string alone is insufficient evidence.

## 5. Posting envelope and atomicity

The future trusted posting operation should accept only:
- tenant/store ID derived and authorized server-side;
- immutable source event ID and source type;
- inventory owner / merchant party;
- currency and effective date;
- immutable control-transfer policy snapshot;
- exact item-level accepted/damaged/lost/returned quantity slices;
- exact FIFO cost-layer allocations;
- deterministic idempotency key and canonical payload hash.

In one database transaction it must:
1. lock the source dispatch and relevant allocation/cost-layer rows in a documented deterministic order;
2. validate tenant and inventory ownership;
3. validate quantity conservation and no over-consumption;
4. allocate FIFO value without consuming the same cost layer twice;
5. resolve active seller account mappings and snapshot account IDs/keys;
6. insert immutable seller journal header and balanced lines;
7. record source-to-journal and source-to-cost-allocation links with unique constraints;
8. update the source accounting state and post the journal;
9. return the stored result on an identical replay, and reject same key/different payload.

Any failure must roll back all steps. Posted records are append-only; corrections use reversal entries linked to the original, not updates/deletes.

## 6. Tenant isolation and privacy requirements

- Seller subledger rows carry `store_id`; composite foreign keys must prevent cross-tenant source, account mapping, journal, and cost-layer references.
- RLS applies to seller reads; seller clients cannot insert or post journal entries directly.
- Trusted server-side RPC/Edge Function performs authorization and posting; service-role use stays server-side and is never exposed to the browser.
- Supplier unit prices, landed cost, and margin data are private to the seller and authorized staff. Delivery partners see only fulfillment information required for delivery.
- Audit logs capture actor, operation, source, request key, payload hash, and timestamps without leaking secrets.
- Platform staff access is permissioned and auditable; support access is not blanket access to supplier costs.

## 7. Reconciliation invariants

A release candidate must enforce and test:

- For each dispatch item: dispatched quantity = accepted + damaged + lost + returned-to-seller + still-in-transit, using non-overlapping final outcome slices.
- For each source event: exactly one posted seller journal or a visible blocked/error state; never silent partial posting.
- For each journal: total debits = total credits, positive amounts, valid currency, and at least two lines.
- For each cost layer: remaining quantity/value never becomes negative; total consumed value never exceeds receipt valuation.
- For each dispatch: sum of FIFO allocations equals the COGS amount posted for the same recognized quantity.
- Damage/loss is never silently included in sale COGS.
- A replay with the same key and payload returns the same result; same key with a different payload is rejected.
- Seller A cannot read or mutate Seller B's journal, mappings, supplier cost, or cost allocations.
- Platform seller-payable and commission postings reconcile to the seller settlement statement without duplicating seller revenue.

## 8. Open decisions — must be explicit before SQL implementation

1. Is the first release strictly seller-owned marketplace inventory, or must it support Khan-owned principal inventory and consignment from day one?
2. Which seller subledger accounting basis is required: full double-entry books or a controlled inventory/COGS subledger reconciled to the seller settlement statement?
3. Which carrying-cost policy is approved: FIFO, weighted average, or seller-configurable by product/location? Existing isolated tests model FIFO only.
4. Which landed-cost allocation policy applies to freight, duty, tax, discounts, rebates, and FX differences?
5. Does seller sales revenue recognize gross product price before Khan commission, with commission recorded as a separate seller expense, or is another seller reporting policy required?
6. Which customer payment/marketplace clearing account bridges seller gross sales to the existing platform seller-payable ledger?

No assumptions should be silently converted into production behavior.

## 9. Release gate

**Seller/platform ownership boundary:** design decision documented.  
**Current global journal safe for seller COGS:** NO.  
**Seller subledger implementation:** NOT STARTED.  
**Migration / database integration:** NOT AUTHORIZED / NOT TESTED.  
**Production impact:** none.


## 10. Isolated mapping-contract tests

A standard-library Python model suite was added at `tests/accounting/test_seller_account_mapping_model.py` and executed locally.

**Result: 10/10 PASS.** Cases cover tenant-scoped mapping resolution, cross-tenant rejection, missing mapping fail-closed behavior, duplicate active mapping rejection, inactive account rejection, account type/normal-balance compatibility, and effective-date enforcement.

This is model-level evidence only. It does not test database constraints, RLS, SQL privileges, concurrent mapping edits, or actual seller journal posting. The release gate remains **NOT READY** until those checks run against an approved non-production database.
