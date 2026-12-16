# Awamu ya 1 — Final Reconciliation & Exception Audit

Audit date: 2026-12-16  
Project: Khan Market  
Scope: Unified Inventory & Order Lifecycle (inventory balances, append-only movements, transfers, receipts, and order allocations)

## Executive result

The live database read-only reconciliation passed for the inventory ledger and transfer lifecycle checks below. No data repair or mutation was performed during this audit.

## Verified database results

- Inventory balances: 11 rows.
- Balance invariants: 0 rows with negative on-hand/reserved/blocked/available values, and 0 rows where available units differ from on-hand minus reserved minus blocked.
- Ledger-to-balance reconciliation: 0 mismatched store/location/product rows. For every current balance row, the sum of append-only movement deltas exactly matches on-hand, reserved, and blocked quantities.
- Transfers: 15 total — 10 received and 5 cancelled. No requested, approved, in-transit, or partially received transfers remain.
- Transfer item reconciliation: 0 mismatches between transfer-item shipped/received/damaged/lost quantities, dispatch-item totals, and receipt-item totals. Every shipped unit is accounted for as good, damaged, or lost.
- Dispatch ledger reconciliation: 0 mismatches. Each dispatch item has exactly one matching transfer-out movement with the exact shipped quantity.
- Receipt ledger reconciliation: good receipts, damage blocks, and loss records were inspected. The damaged receipt correctly adds the received physical quantity to on-hand and separately blocks the damaged unit from availability. Lost units have loss movements; no second on-hand deduction is expected because the full shipped quantity was already deducted at dispatch.
- Order inventory allocations: 0 allocation rows; 0 open allocated quantity.
- Order allocation events: 0 rows. This means this audit confirms there is no outstanding allocation, but does not prove the complete order allocation/reservation lifecycle through live order scenarios.
- Orders currently include 8 pending, 6 completed, 3 cancelled, and 7 rejected. A focused check found 8 pending orders (IDs 3, 4, 5, 6, 7, 8, 12, 28) with no inventory allocation. They date from 2026-10-28 through 2026-11-19 and are stale relative to this audit. The project owner confirmed on 2026-12-16 that all orders in this project to date are test orders, with no real customer orders. These eight are therefore classified as legacy test orders, not live customer orders. They remain unchanged to preserve test history; no automatic reservation, cancellation, or status change was made.

## Exception and history handling

Two historical lost-unit receipts have corresponding loss movements. One historical loss movement is explicitly documented as an audit backfill with zero stock delta because dispatch had already removed the shipped unit from source stock. This is intentional and must not be “repaired” by subtracting stock again.

The receipt with one good and one damaged unit has:
- transfer-in on-hand delta of +2,
- damage blocked delta of +1,
- resulting available increase of +1.

This is consistent with the receipt quantities and balance ledger.

## Remaining Awamu ya 1 acceptance work

The inventory/transfer reconciliation checks above are passing. Before declaring the entire Product & Inventory Lifecycle complete, run authenticated end-to-end order allocation scenarios that create real order allocations and verify:
1. reserve quantity and movement/event creation;
2. partial release and full release on cancellation;
3. fulfillment/deduction and idempotent retries;
4. concurrent allocation attempts against limited stock;
5. no negative available stock and no orphaned reservation after every terminal order state.

These scenarios were not executed as part of this read-only audit. Do not infer that they passed from the empty allocation tables. In addition, the eight stale pending test orders are classified as test data by the project owner and should remain isolated from any future production reporting. They do not represent real customer demand.

## Safety

- No inventory records, movements, transfers, receipts, or historical audit rows were changed.
- Do not delete or rewrite append-only movements.
- Do not create synthetic “repair” movements for the historical loss backfill.
- Any future reconciliation repair must be based on a separately reviewed discrepancy, an approved idempotent operation, and a matching audit trail.
