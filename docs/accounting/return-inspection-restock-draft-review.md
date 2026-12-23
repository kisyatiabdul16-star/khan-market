# Return inspection and restock SQL draft review

Date: 2026-12-23
Branch: `audit/cogs-control-transfer-isolated`

## Draft artifact

`docs/accounting/drafts/return-inspection-restock-migration.sql` implements a one-delivery-item-per-request atomic return inspection flow, based on read-only inspection of the connected Khan Market Supabase schema.

It is intentionally stored under `docs/accounting/drafts/`, not `supabase/migrations/`. It has not been applied to Supabase.

## Live-schema compatibility points used

- `private.order_delivery_items` uses UUID item IDs and carries `delivery_id`, `order_id`, `store_id`, `allocation_id`, and positive `quantity`.
- `public.order_item_inventory_allocations` carries `location_id`, `product_id`, `fulfilled_quantity`, and tenant-scoped unique key `(id, order_id, store_id)`.
- `public.inventory_balances` is keyed by store/location/product; `available_units` is generated and is never assigned.
- `public.inventory_movements` already accepts `movement_type='return'`, requires before/delta/after reconciliation, and has unique `(store_id, request_id)`.
- `private.store_has_permission(store_id, permission)` is tenant-aware; store owners pass once a permission catalogue entry is active, while members require explicit role grants.
- Existing delivery and allocation rows are never rewritten to fake fulfillment history.

## Atomic behavior

The RPC derives store/order/delivery/allocation/location/product from the locked delivery item and allocation rows; none of those identities are accepted from the caller.

Lock order:
1. Delivery header.
2. Delivery item.
3. Inventory allocation.
4. Inventory balance (only when good/damaged stock is physically received).

It then validates:
- authenticated actor and both return permissions;
- delivery status is exactly `returned`;
- idempotency key and payload hash;
- cumulative inspected quantity does not exceed the original delivery-item quantity;
- balance row exists and the stock invariants remain valid.

Posting:
- Good: increase on-hand; generated available increases.
- Damaged: increase on-hand and blocked by the same quantity; available does not increase.
- Lost: record evidence only; never increase stock.
- Lost-only inspections create no zero-delta inventory movement.
- Good/damaged inspections append one `return` movement with the same store-scoped request ID.
- The inspection event references the movement; any movement/event failure rolls the transaction back.
- Original allocation `fulfilled_quantity` and original fulfillment movement remain untouched.

## Permission decision in this atomic V1 draft

Two distinct permissions are created:
- `delivery.return.inspect`
- `inventory.return.restock`

Both are granted only to `inventory_manager` for this first atomic release. This is deliberate: the current RPC inspects and posts stock in one transaction, so granting inspect alone to `warehouse_staff` would be misleading; the function requires both permissions. A later warehouse-inspection / manager-approval workflow must be a separate two-step state machine, not a partial grant to this atomic RPC.

## Delivery capacity integration

The companion `return-capacity-rpc-patch.sql` replaces both:
- `public.seller_create_order_delivery`
- `public.seller_get_delivery_candidates`

Both use the same private helper and formula:

`greatest(fulfilled_quantity + verified_good_return_quantity - non_cancelled_assigned_quantity, 0)`

Returned and delivered assignments remain assigned. Only inspected-good units restore capacity. Creation locks the allocation and performs the authoritative check. The draft also rejects a NULL/non-array item payload.

## Disposable PostgreSQL tests added

- `tests/postgres/return_inspection_restock_fixture.sql`
- `tests/postgres/return_inspection_restock_tests.sql`
- `tests/postgres/test_return_inspection_restock_concurrency.sh`

Coverage includes:
- SQL compilation against the disposable live-schema-compatible subset;
- good/damaged/lost quantities and generated available balance;
- exact replay and changed-payload rejection;
- over-inspection cap;
- lost-only no-stock behavior;
- returned-status gate;
- warehouse-staff permission denial;
- direct table read/write denial;
- append-only evidence;
- movement failure rollback;
- candidate/create parity and exact re-dispatch;
- excess re-dispatch and NULL item payload rejection;
- concurrent inspection of the same delivery item.

## Verification results

<badge>CI PASS</badge> PostgreSQL 16 end-to-end disposable suite completed successfully on commit `15af1660e89170e383a971ad3b8f140499199146`:
- [PostgreSQL integration run 51366511580 — SUCCESS](https://github.com/kisyatiabdul16-star/khan-market/actions/runs/51366511580)
- [Static model and SQL-source contract run 51366511347 — SUCCESS](https://github.com/kisyatiabdul16-star/khan-market/actions/runs/51366511347)

The passing job executed both SQL drafts and all database-level assertions, including the concurrent same-item race. Exactly one concurrent inspection posted, with the accepted quantity and balance movement reconciled. Delivery candidate and create RPCs agreed after the return inspection; the exact eligible quantity was accepted and excess quantity was rejected.

The fixture is a focused compatibility subset, not a full pg_dump of the live database. A passing fixture run does not by itself prove production deployment safety.

## Release gate

**Production: NO-GO.** No live Supabase DDL/DML, migration, seller journal, merge to main, or paid branch has been executed or created. Before production, the draft still needs full-schema migration-chain review, migration/rollback rehearsal, live project backup confirmation, and explicit production authorization.
