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


## Order lifecycle RPC and permission review (2026-12-16)

A read-only review of the deployed function definitions and execute grants was completed after the reconciliation:

- `seller_reserve_order_inventory(bigint, uuid)`: executable by `authenticated`, not by `anon`; SECURITY DEFINER with an empty search path. It requires a signed-in actor and the store's `orders.manage` permission, locks the order and balance rows, uses a store/request idempotency record, reserves only available fulfillment stock, writes reservation movements plus allocation events, and changes a pending order to accepted only after all order lines are fully reserved.
- `seller_complete_order_with_inventory_fulfillment(bigint, uuid)`: executable by `authenticated`, not by `anon`; SECURITY DEFINER with an empty search path. It requires `orders.manage`, an accepted order, active reservations, and every outstanding allocation's fulfillment task to be `ready_for_dispatch` with its packed quantity equal to the outstanding reserved quantity. It then deducts on-hand and reserved quantities together, writes fulfillment movements/events, and completes the order under a request idempotency key.
- `seller_update_fulfillment_task(uuid, text, uuid, bigint)`: executable by `authenticated`, not by `anon`; SECURITY DEFINER with an empty search path. It requires `orders.fulfillment_process` and enforces the task sequence: pending → picking → picked → packing → packed → ready_for_dispatch. Picked quantity must equal outstanding reserved quantity; ready-for-dispatch requires the full outstanding quantity to be packed.
- `create_market_orders_with_inventory(text, text, text, jsonb, uuid)` is the checkout path that creates the order and reserves stock atomically. It requires `auth.uid()`; the legacy `create_market_orders` helper is not a direct authenticated checkout route.

These are code/permission reviews, not execution tests. No authenticated session was available inside the SQL execution context (`auth.uid()` is null for direct SQL as postgres), so no attempt was made to impersonate a user, bypass RLS/permission checks, or mutate a test order. Live authenticated acceptance tests remain outstanding. The next test run must use a real signed-in seller session with `orders.manage` and `orders.fulfillment_process` permissions, plus a controlled test order and explicitly reserved test stock. It must cover reservation replay, insufficient-stock rollback, each fulfillment-task transition, fulfillment replay, and concurrent allocation against limited stock.

## Current decision

The inventory and transfer portion of Awamu ya 1 is reconciled. The deployed order lifecycle functions have passed a static definition and grant review, but the end-to-end order lifecycle is **not yet accepted** until the authenticated scenarios above pass. Existing test orders remain untouched.

## Cancellation and rejection release review (2026-12-16)

A second read-only review covered the deployed cancellation/rejection paths and current lifecycle table counts:

- `customer_cancel_accepted_order_with_inventory_release(bigint, uuid)` is executable by `authenticated` and `service_role`, not `anon`. It requires the signed-in user to be the order customer, only permits accepted-order cancellation, checks unresolved payment/payment-attempt states before releasing stock, locks the order and outstanding allocations/balances, decreases reserved units without changing on-hand, writes append-only `reservation_release` movements and allocation events, and uses a request idempotency key.
- `seller_reject_order_with_stock_release(bigint)` is executable by `authenticated` and `service_role`, not `anon`. It requires a signed-in actor with `orders.manage`, only permits pending-order rejection, blocks rejection while payment/payment-attempt states need resolution, invokes the private reservation-release helper, records release audit rows, and returns a replay result when a rejection release event already exists.
- Current live counts at this review: 24 orders, 0 inventory allocations, 0 fulfillment tasks, 0 allocation events, and 0 inventory operations. Therefore none of these lifecycle paths has yet produced an end-to-end execution record in this project database.
- The cancellation/rejection code review does not replace live authenticated tests. The release paths must still be tested against a controlled test reservation, including retry behavior and proof that available stock returns exactly once. A customer-cancel test must use the actual customer account; a seller-reject test must use a signed-in seller with the relevant permission.

No database rows or function definitions were changed during this review.

## Fulfillment constraints and release-scope review (2026-12-16)

Further read-only review of the deployed fulfillment task RPC, table constraints, indexes, and append-only triggers found:

- `seller_update_fulfillment_task(uuid, text, uuid, bigint)` requires `orders.fulfillment_process`, serializes changes per allocation, locks the order/allocation/task, and enforces the sequence `pending → picking → picked → packing → packed → ready_for_dispatch`. The picking actor must confirm the picked quantity exactly equals the currently outstanding reserved quantity. Packing cannot exceed picked quantity (also protected by a table CHECK constraint), and dispatch readiness requires packed quantity to equal outstanding reservation.
- Fulfillment task event idempotency is backed by a unique `(store_id, request_id)` index. Inventory operation idempotency is backed by a unique `(store_id, request_id)` constraint. Fulfillment tasks have a unique allocation constraint, preventing duplicate task rows for one allocation.
- Database constraints enforce nonnegative on-hand/reserved/blocked quantities and `reserved_units + blocked_units <= on_hand_units`; allocation accounting enforces `released_quantity + fulfilled_quantity <= allocated_quantity`. Allocation and fulfillment event tables have append-only update/delete protection; inventory movements also have append-only protection.
- The private `release_order_inventory_reservations(bigint, uuid, text, uuid)` helper releases the entire remaining outstanding quantity on each allocation. The reviewed public cancellation/rejection flows therefore support full release of outstanding reservations, not an independently requested partial-quantity release. No partial-release RPC was found in the deployed function inventory. Do not describe partial release as implemented until a separately authorized, idempotent partial-release contract is designed and tested.
- Checkout reserves stock inside the same transaction that creates the order and writes allocation/movement events. A failed stock allocation raises an exception so the transaction rolls back rather than leaving a partially reserved order. This was verified by static definition review, not by an authenticated runtime test.

These are schema and function-definition findings only. No test order, stock balance, order, allocation, task, event, or movement was inserted or modified. Authenticated end-to-end tests remain outstanding.


## Authenticated test readiness and safe fixture review (2026-12-16)

A read-only inventory of the current product/location data was performed to identify safe candidates for the outstanding authenticated lifecycle tests:

- `Abas store` has one published product, `Abaya`, with 5 available units at one location. This is a live-looking published listing and is **not** approved as a test fixture; do not reserve, order, or adjust it for engineering tests.
- `Abas store` also has unpublished internal test products, including `KM PERMISSION TEST 2026` with zero available units and a multicurrency test product with available stock at two locations. These are not suitable for a checkout reservation test without first confirming ownership, intended test use, and product/location eligibility.
- `khan electronics` has several unpublished/internal test products with available stock, including `TESTING PRODUCT` across two locations, `UNKNOWN STOCK TEST 2`, `TEST OPENING STOCK`, and `TEST INSERT SECURITY`. These appear more suitable for controlled engineering fixtures than the published Abaya listing, but they must not be mutated until an authenticated test owner and fixture are confirmed.
- The current RPC grant review confirms all six reviewed lifecycle entrypoints deny `anon` and grant `authenticated` plus `service_role`. This is a privilege check only; it does not prove the internal authorization predicates or transaction behavior at runtime.
- No authenticated JWT/session is available to the SQL review context. SQL Editor execution as the database administrator does not provide a real `auth.uid()`; using elevated SQL or `service_role` to imitate a customer/seller would bypass the exact authorization boundary these tests need to validate.
- No inventory/order rows were changed. Existing 24 test orders, balances, movements, products, and store records remain untouched.

### Next controlled test gate

Before running checkout → reservation → fulfillment → release tests, use two real signed-in test identities (customer and seller) through the application or a secure test client, and explicitly designate an unpublished internal product/location as a disposable fixture. Record the fixture's opening balance and restore it only through the supported inventory RPCs. Never use the published Abaya listing or a real merchant's stock for test execution.

The remaining acceptance suite is still: authenticated checkout reservation and idempotent retry; seller rejection release and customer cancellation release; fulfillment task progression and completion deduction; insufficient-stock rollback; concurrent checkout against constrained stock; and final proof of zero orphaned reservations/negative availability. These tests are **not passed** by this readiness review.


## Checkout publication eligibility hardening (2026-12-16)

A static comparison of the public availability function and authenticated checkout path identified an eligibility mismatch: `get_public_product_availability(bigint[])` only returns availability for products with `archived_at IS NULL` and `is_published IS TRUE`, while `create_market_orders_with_inventory(text,text,text,jsonb,uuid)` previously checked only that the product was not archived. This could allow a caller with a valid authenticated session to submit an unpublished product ID directly to checkout, despite the product being excluded from the public catalogue.

Remediation applied to the live Supabase project:

- The checkout function now loads `products.is_published` under the existing product-row lock.
- It rejects the product using the existing `PRODUCT_NOT_AVAILABLE` error when the product is archived **or** `is_published` is not true.
- Existing checkout validation, idempotency, store locking, inventory locking, reservation movements, allocations and transaction boundaries were preserved by patching the existing function definition rather than replacing its workflow.
- Post-migration read-only verification confirmed the publication guard is installed and the flag is loaded into the guard.
- The post-change database counts remained 24 orders, 0 inventory allocations and 0 inventory operations; no test orders or stock rows were created or changed.

The migration is committed to `main` at `supabase/migrations/20261216190000_enforce_published_products_at_checkout.sql` (commit `1f9a0fc1b9b2ac8c6bc85e36b051a56a56018b0d`). The migration file was fetched back from `main` and verified. No GitHub Actions workflow run was returned for this commit.

This is a verified code-path hardening change, **not** a substitute for authenticated runtime tests. The negative test (attempt checkout of an unpublished product) and positive test (checkout of a published product with available stock) still need to be run through a real authenticated customer session.


## Post-hardening checkout verification and Supabase advisor review (2026-12-16)

A read-only verification against the live database after migration `20261216190439` confirmed:

- Checkout function is still `SECURITY DEFINER` with an empty `search_path`.
- `anon` cannot execute the checkout RPC; `authenticated` can execute it.
- The function loads `is_published` and rejects both archived products and products whose publication flag is not true.
- Existing checkout safeguards remain present in the deployed definition: request-ID payload fingerprint mismatch rejection, insufficient fulfillment stock rejection, row locks on inventory balances, and allocation-event writes.
- Live data counts remain 24 orders, 0 allocations and 0 inventory operations. No order or inventory rows were created or changed by this review.

Supabase advisor snapshot after the DDL change:

- Health checks returned no warning findings.
- Security warnings include one intentionally public `get_public_product_availability(bigint[])` SECURITY DEFINER function, the Auth leaked-password protection setting being disabled, and 77 authenticated-callable SECURITY DEFINER functions. The latter is a broad lint category, not proof that all 77 are exploitable; each function's internal ownership/permission checks must be reviewed. The public availability RPC is intentionally exposed for catalogue availability and filters to published, non-archived products.
- Performance warnings include multiple permissive SELECT policies on `orders`, `stores`, and `withdrawal_requests`. These policies represent distinct access paths (admins, customers, store members/owners, and public store visibility); no policy was changed because consolidation without preserving all access cases could break seller/customer access.
- No broad privilege revokes, RLS policy changes, or Auth configuration changes were made.

Recommended follow-up outside this migration: enable leaked-password protection in Supabase Auth settings; perform a targeted review of SECURITY DEFINER functions by authorization predicate; and evaluate RLS policy consolidation with role-by-role regression tests. These are separate security work items and are not counted as Awamu 1 lifecycle acceptance tests.


## Targeted SECURITY DEFINER authorization review (2026-12-16)

This was a read-only static review of exposed public-schema SECURITY DEFINER functions callable by authenticated users, following the Supabase advisor warning. The advisor category is not itself proof of an exploitable vulnerability.

Findings:

- The checkout RPC remains authenticated-only (`anon` cannot execute; `authenticated` can), uses an empty search_path, and has explicit authentication, publication, store-open, stock, row-locking and idempotency guards.
- The admin-prefixed SECURITY DEFINER functions inspected explicitly check `auth.uid()` against `public.admins.user_id` before exposing admin data or performing admin mutations. No admin-prefixed function was found in this pass without an obvious admin-table/role check.
- `public.accept_store_invitation(uuid)` requires a signed-in actor and updates only a `store_members` row matching both the supplied store ID and the actor's own user ID, with status `invited`. It cannot activate another user's membership by changing the supplied store ID. A repeat call finds no pending invitation and fails rather than silently changing another row.
- `public.get_public_product_availability(bigint[])` is intentionally executable by anon and authenticated roles. It is STABLE, has an empty search_path, rejects more than 100 IDs and null IDs, and returns only availability labels for published, non-archived products at active fulfillment-enabled locations. It does not expose exact stock quantities, customer information, or internal ledger records.
- A heuristic scan found no other authenticated-callable SECURITY DEFINER function lacking an obvious `auth.uid()`, store permission, admin, or ownership check, except the intentionally public availability function. This is a screening result, not a formal proof: authorization can be enforced through helper functions and joins, and the remaining functions still require targeted review of their complete control flow and table access.

No grants, RLS policies, function definitions, or business rows were changed during this review. No authenticated E2E authorization tests were performed. The remaining review should prioritize money movement, withdrawal approval, payment settlement, customer order access, store membership, and inventory mutation functions, with positive and negative tests using real signed-in customer/seller/admin sessions.


## Money movement SECURITY DEFINER review (2026-12-16)

Read-only review of payout, withdrawal and payment-settlement entrypoints:

- `request_seller_withdrawal(uuid,numeric,text,text,text,uuid)` is executable by authenticated users but not anon. It requires `auth.uid()`, locks the requested store, verifies `stores.owner_id = auth.uid()`, validates the idempotency key/payload, calculates available balance from the wallet ledger and reserves pending/approved withdrawal amounts before inserting a pending request.
- `admin_review_withdrawal(uuid,text,text)` is authenticated-callable but checks the caller against `public.admins`, locks the request and only allows a pending request to be approved or rejected.
- `record_verified_withdrawal_payout(uuid,text,text,uuid)` is not executable by anon or authenticated roles; it is service_role-only. It checks the supplied paid-by UUID against `public.admins`, requires an approved request, locks the request, checks provider-reference reuse, posts the journal, writes one wallet withdrawal debit, and updates payout audit fields. Because the actor UUID is an argument and this is a service-role-only entrypoint, any invoking backend must derive/validate that UUID from trusted server-side authorization, never accept it from an untrusted client.
- `settle_verified_payment_v2(uuid,uuid,text,jsonb)` is service_role-only and also explicitly checks `auth.role()='service_role'`. It locks payment, attempt and order; verifies payment-attempt linkage, provider deployment/environment consistency, amount/currency and delivery quote split; snapshots commission; checks idempotent replay against wallet, journal and delivery partner ledger records; then marks payment and attempt succeeded only within this server-side settlement path.
- Legacy `settle_verified_payment(uuid,text)` is service_role-only by database grants, but its body does not independently assert the JWT role and uses the older, narrower provider-reference check. Do not expose it to clients or use it for new provider flows. Confirm no backend caller remains before considering a separate retirement migration; it was not changed in this review.
- `post_journal_entry(uuid)` is service_role-only and posts only draft journal entries under a row lock.

No payment, wallet, withdrawal, journal, privilege or function data was changed. These were static definition and execute-grant checks only; no live payout or payment settlement test was run. The AzamPay provider remains disabled pending verified callback/provider status integration and sandbox QA.


## Order access, reservation and fulfillment control review (2026-12-16)

Read-only static review of order-related SECURITY DEFINER functions and RLS policies:

- Order table RLS is enabled. Authenticated SELECT paths are separate permissive policies for the caller's own customer orders, admins, and store members with `orders.view`. UPDATE is restricted by `orders.manage` in both USING and WITH CHECK.
- `order_items` and `order_item_inventory_allocations` have SELECT policies that require a parent order row visible through the `orders` table. Because the subquery is subject to the caller's orders RLS, this ties line/allocation visibility to one of the permitted parent-order access paths. Fulfillment task and task-event tables have RLS enabled and no direct policies in this review; authenticated direct table access therefore remains closed, while controlled SECURITY DEFINER RPCs are the intended workflow.
- `seller_reserve_order_inventory(bigint,uuid)` requires authentication and `orders.manage`, serializes per order and request key, locks balances, prevents double reservation when checkout already allocated the complete order, verifies line quantities are fully covered, and accepts the order only after full reservation.
- `seller_reject_order_with_stock_release(bigint)` requires `orders.manage`, only rejects pending orders, blocks while payment/payment-attempt states require resolution, and uses the private release helper. A prior rejection release event returns a replay result rather than releasing twice.
- `customer_cancel_accepted_order_with_inventory_release(bigint,uuid)` requires the authenticated caller to be the order's customer, only cancels accepted orders, blocks unresolved payment states, locks order/allocation/balance rows, and writes release movements and allocation events.
- `seller_update_fulfillment_task(uuid,text,uuid,bigint)` requires `orders.fulfillment_process`; enforces the task sequence and actor assignment for picking; requires picked quantity to equal outstanding reservation; requires packing to match picked quantity; and uses request-key idempotency.
- `seller_complete_order_with_inventory_fulfillment(bigint,uuid)` requires `orders.manage`, only completes accepted orders with active reservations, requires every outstanding allocation's task to be `ready_for_dispatch` and fully packed, then atomically deducts on-hand and reserved stock, records fulfillment movements/events, and marks the order completed. Seller proceeds are not credited by this function; payment settlement remains a separate server-side flow.
- Legacy `seller_update_order_status(bigint,text)` cannot directly accept an order: it always raises `ORDER_ACCEPTANCE_REQUIRES_INVENTORY_RESERVATION_RPC` after permission validation. This prevents bypassing inventory reservation through the old status endpoint.

No RLS policies, function definitions, grants or business rows were changed. This is static code/policy review only. Authenticated customer/seller positive and negative tests are still outstanding; the database currently contains 24 historical test orders and no inventory allocations or fulfillment tasks.


## Fulfillment table constraints, grants and index review (2026-12-16)

Read-only database review:

- Allocation rows enforce positive allocated quantity, non-negative released/fulfilled quantities, and `released_quantity + fulfilled_quantity <= allocated_quantity`. Composite foreign keys bind each allocation to its exact order/store, order item, product/store and inventory location/store.
- Fulfillment tasks are unique per allocation; status is constrained to the defined workflow; picked and packed quantities are non-negative and packed cannot exceed picked. A composite foreign key binds task allocation/order/store. Task events restrict actions to the supported workflow and enforce unique `(store_id, request_id)` idempotency keys.
- Allocation events require positive quantities and supported event types, and bind to their allocation and operation. Inventory movements enforce before/after/delta arithmetic, non-negative balances, valid allocation limits, supported movement types and unique `(store_id, request_id)`.
- Append-only triggers were confirmed for inventory movements, allocation events and fulfillment task events. Fulfillment task state itself is mutable through the controlled workflow RPC; it is not an append-only table, while its event history is protected.
- Direct grants: anon has no table access on the reviewed tables. Authenticated has no direct INSERT/UPDATE/DELETE on them. Fulfillment task, task-event and operation tables have no direct authenticated SELECT grant. Authenticated SELECT is granted on allocations, allocation events and inventory movements but remains subject to each table's RLS policies.
- Supporting indexes exist for allocation-to-order/product/location lookups, fulfillment task status/assignment, task event order/task/request lookups, operation request/store history, allocation event history, and inventory movement product/location history.

No schema, grants, indexes, policies or rows were changed. Review is static; it does not replace authenticated runtime testing or query-plan/load testing.


## Order lifecycle exception audit (2026-12-16)

A further read-only audit checked the live order, allocation, fulfillment, operation, and inventory movement records for stuck lifecycle states, reservations left after terminal order states, completion without inventory deduction, and duplicate idempotency requests.

### Live findings

- Orders: 24 total — 8 pending, 6 completed, 3 cancelled, and 7 rejected. All 24 are historical test orders as confirmed by the project owner.
- Allocations: 0 rows; fulfillment tasks: 0 rows; fulfillment task events: 0 rows; allocation events: 0 rows; order inventory operations: 0 rows.
- All 24 historical orders have zero allocation rows, zero outstanding allocated quantity, and zero fulfillment task rows. The six historical completed orders therefore have no allocation-backed fulfillment record to reconcile. They are legacy test records, not evidence that the current inventory-managed completion path either passed or failed. Do not retroactively create stock deductions for them.
- No order-linked inventory movement references were found in the current ledger. The 11 reservation movements and one reservation-release movement all reference `inventory_transfer`, not orders. The one explicit release movement is for a cancelled transfer; transfer reconciliation separately confirms there are no remaining requested, approved, in-transit, or partially received transfers.
- Duplicate request-key checks returned zero duplicate groups for inventory movements, fulfillment task events, and allocation events. Order inventory operations currently contain zero rows, so there is no persisted order-operation request history to test for duplicate operation attempts.
- There are no fulfillment tasks in any intermediate status. This is an empty-table result, not proof that a live order can progress through picking, packing, and dispatch readiness.

### Exception classification

| Exception category | Result | Interpretation |
|---|---:|---|
| Orders stuck mid-fulfillment | 0 task rows | No active task to be stuck; runtime path remains untested |
| Cancelled orders with open allocation | 0 | No allocation exists on any historical order |
| Completed orders without allocation-backed deduction evidence | 6 historical completed orders | Legacy tests; cannot be used to validate the new lifecycle |
| Order reservation movements left unreconciled | 0 order-linked movement rows | Current reservations belong to transfers, not orders |
| Duplicate movement/event request keys | 0 duplicate groups | Database records show no duplicate keys in the checked tables |
| Persisted order-operation idempotency records | 0 | No runtime operation history exists |

### Decision and limitations

This audit found no live order-allocation exception because the order allocation/fulfillment tables are empty. It also found no duplicate idempotency-key groups in the populated movement/event tables. It does **not** establish that the order lifecycle works at runtime: checkout reservation, seller rejection release, customer cancellation release, task progression, fulfillment deduction, replay behavior, insufficient-stock rollback, and concurrency still require authenticated tests using a designated unpublished fixture and real customer/seller sessions.

No order, allocation, task, event, operation, balance, product, transfer, or movement rows were changed. All historical test orders remain untouched.


## Final lifecycle test fixture inventory (2026-12-16)

A read-only scan identified unpublished products with positive available inventory and checked their store, location eligibility, currency, and historical order references. No fixture was selected or mutated.

- `Abas store` product ID 23, `MULTICURRENCY TEST USD - DO NOT BUY`, is unpublished and unarchived. Its Main Location is active and fulfillment-enabled, with 4 on-hand, 1 blocked, 0 reserved, and 3 available units. It is USD-priced and has one historical test order reference. The separate Transfer Test Warehouse has 1 available unit but fulfillment is disabled. This is the only inspected candidate with positive stock at an active fulfillment-enabled location, but its USD currency and historical order reference make it unsuitable for a clean TZS checkout test without explicit owner approval and test design.
- `khan electronics` product IDs 21 (`UNKNOWN STOCK TEST 2`), 24 (`TEST OPENING STOCK`), and 25 (`TEST INSERT SECURITY`) are unpublished/unarchived TZS products with positive available stock (7, 7, and 5 units respectively) and no historical order-item references. Their Main Location is active but `fulfillment_enabled=false`, so they cannot currently serve as end-to-end fulfillment fixtures without a separately authorized location configuration change.
- Product ID 18 (`TESTING PRODUCT`) has 13 available units across Main Location and Test Warehouse, but both locations have fulfillment disabled and the product has 10 historical order-item references. It is not a clean fixture.
- The published `Abaya` listing remains excluded from test consideration.

No product, location, stock balance, order, or movement was changed. A valid end-to-end fixture still requires explicit confirmation of the store/product and a real customer and seller login session. Do not enable fulfillment on a location, publish a test product, or consume stock merely to make the test possible without the owner's approval.

## Live Supabase advisor and lifecycle RPC grant check (2026-12-16)

A live Supabase advisor snapshot was reviewed after the static lifecycle audit. The advisor reports:
- 51 RLS-enabled tables without policies. This includes private-schema operational tables and selected public tables; the warning is not by itself proof of exposure because grants and schema exposure must also be considered. These findings need a separate table-by-table exposure review before any policy changes.
- 1 anonymous-executable SECURITY DEFINER function: `public.get_public_product_availability(bigint[])`. This is the intentionally public availability lookup used by the storefront; it has an empty search_path. Its public result scope remains limited by the published/non-archived product filter.
- 77 authenticated-executable SECURITY DEFINER functions. This advisor category is a review signal, not automatically a vulnerability: each function must enforce its own authorization, and the previously reviewed order lifecycle RPCs have explicit actor/ownership/permission checks.

A direct live privilege/config query for the seven Awamu 1 lifecycle/availability RPCs confirmed:
- `create_market_orders_with_inventory`, `customer_cancel_accepted_order_with_inventory_release`, `seller_complete_order_with_inventory_fulfillment`, `seller_reject_order_with_stock_release`, `seller_reserve_order_inventory`, and `seller_update_fulfillment_task`: authenticated can execute; anon cannot.
- `get_public_product_availability`: anon and authenticated can execute, as intended for public storefront availability.
- All seven are SECURITY DEFINER and have `search_path=""`.

No grants, functions, policies, schema, or data were changed during this check. Advisor findings are not marked as resolved. Follow-up: inspect all 51 no-policy tables for schema exposure and role grants, and continue targeted review of the remaining authenticated SECURITY DEFINER functions. Do not broadly revoke EXECUTE or add blanket RLS policies based only on advisor counts.

## RLS advisor findings: effective table-grant exposure check (2026-12-16)

The 51 advisor findings were checked against effective table privileges, including inherited `PUBLIC` privileges:
- 29 RLS-enabled, policy-free tables in `private`: zero have any effective SELECT/INSERT/UPDATE/DELETE privilege for either `anon` or `authenticated`.
- 22 RLS-enabled, policy-free tables in `public`: zero have any effective SELECT/INSERT/UPDATE/DELETE privilege for either `anon` or `authenticated`.
- `anon` has no USAGE on schema `private`; `authenticated` has USAGE on `private` but still has no table privileges on these 29 tables. Both roles have USAGE on `public`, but neither has table privileges on the 22 public tables listed above.

This materially reduces the exposure concern for these 51 specific tables: the advisor warning is consistent with intentionally closed tables, not direct table access by anon/authenticated. The check does not establish whether every SECURITY DEFINER function that accesses them is correctly authorized; those functions still require targeted review. No schema, grant, policy, function, or row was changed.

## Candidate fixture access and activation prerequisites (2026-12-16)

A read-only recheck of product 24 (`TEST OPENING STOCK`) confirmed:
- Product currency TZS; unpublished; not archived.
- Its only balance is at `Main Location`, which is active but has `fulfillment_enabled=false`.
- Balance is 7 on-hand, 0 reserved, 0 blocked, 7 available.
- The product is therefore not currently eligible for public checkout, and its location is not eligible for fulfillment.

Relevant access policies:
- `inventory_locations` and `inventory_balances` SELECT are limited to authenticated users with `inventory.view`.
- Product public SELECT is governed by `private.can_view_product(store_id, archived_at, is_published)`.
- Product INSERT/UPDATE/DELETE policies shown in the current schema are owner-scoped through `stores.owner_id = auth.uid()`; no policy change was made.

To turn product 24 into a usable lifecycle test fixture would require at least two deliberate configuration changes: publish the product and enable fulfillment on Main Location (plus confirming seller/customer test sessions). The user has not yet explicitly approved these mutations. No changes were made to product visibility, location flags, stock, orders, or permissions. Continue read-only review until explicit approval is received.

## SECURITY DEFINER heuristic follow-up: public availability and delivery pricing triggers (2026-12-16)

A catalog-wide heuristic scan of SECURITY DEFINER functions executable by `authenticated` found:
- `public`: 77 functions; 76 definitions contain an obvious authorization-related signal (`auth.uid()`, `auth.role()`, store permission, admin, owner, or user ID); one does not: `get_public_product_availability(bigint[])`.
- `private`: 7 functions; four contain an obvious authorization-related signal and three do not. The three no-signal functions are trigger-only guards: `guard_delivery_pricing_rule_update()`, `prevent_delivery_pricing_rule_delete()`, and `prevent_delivery_pricing_rule_event_mutation()`. This is a heuristic, not a proof of authorization correctness.

Targeted definition review found:
- `get_public_product_availability` accepts at most 100 non-null product IDs, returns only published and non-archived products, and computes only an availability label from active, fulfillment-enabled locations and their balances. It returns no customer, seller, price, or balance quantity fields. Empty/malformed/oversized input is handled explicitly. The function has an empty search_path. Its anonymous execution is intentional for storefront availability.
- The three private SECURITY DEFINER functions are attached as database triggers to delivery pricing rule tables. They enforce immutable pricing terms, prevent deletion, and prevent mutation of append-only pricing-rule events. Their direct EXECUTE privilege is present for anon/authenticated, but PostgreSQL trigger-returning functions cannot be invoked as ordinary SQL functions; they can only run in trigger context. Their trigger attachments were confirmed on the expected private tables.
- No function definition, grant, trigger, schema, policy, or data was changed during this review.

Remaining limitation: the 76 public functions with an authorization-related signal have not all received full control-flow review. A keyword signal alone does not prove that the check protects the correct resource or happens before side effects. Continue targeted review by sensitive function families (money movement, inventory, order lifecycle, admin, and store membership); do not apply blanket revocations based on this heuristic.

## Withdrawal request authorization and idempotency review (2026-12-16)

Targeted review of the seller withdrawal request path found:
- `request_seller_withdrawal(...)` is SECURITY DEFINER with an empty search_path. It rejects missing authentication, validates store/request key/positive amount/currency/payment method/account reference, locks the target store row, and requires `stores.owner_id = auth.uid()`. A store member who is not the owner cannot request a withdrawal through this function.
- The store-row lock serializes concurrent withdrawal requests for the same store while the function calculates wallet ledger balance and reserves pending/approved withdrawals. It rejects requests exceeding the computed available balance.
- Retry handling compares the existing request's store, amount, currency, payment method, and account reference before returning the original request. A global partial unique index on non-null `request_key` prevents duplicate keys; reuse with a different payload is rejected. Same-store concurrency is additionally serialized by the store lock.
- `admin_review_withdrawal(...)` checks that the authenticated caller has a matching row in `public.admins`, locks the request, and permits only pending-to-approved/rejected decisions. The review writes `reviewed_by = auth.uid()`.
- RLS is enabled on `withdrawal_requests`, `wallet_transactions`, and `admins`. Anon has no SELECT grants. Authenticated has SELECT only; no direct INSERT/UPDATE/DELETE. Policies restrict admin rows to the caller's own admin record, wallet rows to the store owner, and withdrawal requests to either the owning store owner or an admin.
- This is a static authorization and schema review only. No withdrawal request, wallet transaction, admin record, grant, policy, function, or balance was changed. No runtime test was performed.

Follow-up controls before production payouts:
- Keep account payout references visible only to the owning seller and authorized admins, as the current RLS policy intends; review UI/logging so account details are not copied into broad application logs or analytics.
- Preserve server-side-only payout recording and verified payment settlement. Do not allow a browser client to mark a withdrawal paid or post wallet/journal entries.
- Add authenticated runtime tests for owner vs non-owner, admin vs non-admin, insufficient balance, duplicate request key with identical payload, and duplicate key with changed payload before enabling real withdrawals.

## Store membership, invitation, and role-permission review (2026-12-16)

Targeted static review of the team-management path found:
- `seller_invite_store_member` requires an authenticated actor and verifies that actor is the store owner. It accepts only the four supported roles (`inventory_manager`, `warehouse_staff`, `auditor`, `cashier`), resolves an existing Khan Market account by email, rejects inviting the owner, and creates or refreshes an invited membership. The unique key on `(store_id,user_id)` prevents duplicate membership rows.
- `accept_store_invitation` derives the actor from `auth.uid()` and activates only an invitation matching both the supplied store and the caller's own user ID, with status `invited`. It cannot accept another user's invitation.
- `seller_update_store_member` requires the authenticated store owner, locks the target membership within the supplied store, prevents the owner from modifying their own membership, restricts role changes to supported roles, and supports only `set_role`, `suspend`, and `reactivate`. Reactivation is limited to suspended memberships.
- All three RPCs are executable by authenticated and not anon. Each is SECURITY DEFINER with an empty search_path.
- `store_members` RLS is enabled. Its authenticated SELECT policy exposes a membership row to that member or the owner of its store. Direct mutation is not granted to authenticated; membership changes go through the owner-checked RPCs. The role column is NOT NULL and constrained to the four supported role values. Unique indexes cover `(store_id,user_id)` and `(store_id,id)`.
- `private.store_has_permission(store_id,permission)` returns false for missing auth or null inputs, rejects unknown/inactive permission keys, grants store owners all active catalog permissions, and grants team members only active permissions mapped to their role when their membership status is active. Anonymous users cannot use the private schema or execute this helper; authenticated users can execute it.
- The current role map gives `inventory_manager` broad operational permissions, including orders management, procurement approval, transfers, inventory adjustments, delivery management, sales completion, and cash-session operations. `warehouse_staff` has fulfillment/receiving/transfer/delivery duties; `cashier` has sales and cash-session duties; `auditor` has view-oriented audit/reporting permissions. This map is recorded for product-owner review, not declared incorrect: least-privilege expectations should be confirmed against actual store workflows before changing role assignments.

No membership, role, permission catalog, permission mapping, grants, policies, or user data were changed. No authenticated runtime test was performed. Remaining tests should cover owner/non-owner invitation and role updates, invited-user self-acceptance, cross-user acceptance rejection, suspended-member denial, and per-role allow/deny cases for sensitive operations.

## Procurement and supplier goods-receipt security review (2026-12-16)

### Reviewed controls that passed static inspection

- The 17 authenticated-callable procurement/supplier SECURITY DEFINER RPCs are not executable by anon and use an empty search_path.
- Supplier creation, purchase-order creation, item addition, submission, approval, listing and detail retrieval are scoped through store permissions. Supplier and purchase-order creation/item-addition use advisory transaction locks and request-key payload comparison for idempotent retries.
- Purchase-order item insertion locks the draft order, requires `procurement.manage`, verifies the product belongs to the same store and is not archived, and prevents duplicate product lines.
- Approval requires `procurement.approve`, only accepts submitted orders, and supports a configurable separate-approver rule that rejects self-approval when enabled.
- Receipt creation requires `goods_receipt.receive`, only accepts approved/partially received purchase orders, validates JSON item shape and integer quantities, requires received = good + damaged + rejected, requires reasons for damage/rejection, rejects duplicate PO lines, locks the PO and lines, checks remaining ordered quantities, and requires an active destination location.
- Receipt posting requires the distinct `goods_receipt.post` permission. It locks the purchase order before the receipt and inventory balances, writes receipt movements for accepted good + damaged quantities, separately blocks damaged stock, updates received quantities and purchase-order status, and uses a posting request key for replay protection.
- Private procurement and supplier tables have RLS enabled and no direct anon/authenticated table grants for SELECT/INSERT/UPDATE/DELETE. Access is through the permission-checked RPC layer.
- The receipt status constraint permits only `draft`, `posted`, and `cancelled`; cancellation RPC permits cancellation only while draft and records actor, time, request ID and reason.

### Finding: cancelled supplier receipts are not rejected by the posting RPC

Severity: **High — stock integrity / workflow bypass**

The live definition of `seller_post_supplier_goods_receipt(uuid,uuid)` handles `v_status = 'posted'` for idempotent replay and rejects a previously posted receipt with a different request key. However, after that branch it does not require `v_status = 'draft'`. It proceeds to the purchase-order readiness check and receipt-item inventory posting for any other status, including `cancelled`.

The cancellation RPC leaves the receipt in `cancelled` and the purchase order remains in its approved/partially received state. Therefore a caller with `goods_receipt.post` can potentially post a cancelled draft receipt, add its accepted quantities to inventory, create inventory movements, and update the PO receipt totals. This is a reachable state transition according to the reviewed function definitions; it has not been exercised with a runtime test.

Required remediation before production use: add an explicit guard after the posted/idempotent replay branch and before any inventory side effects, e.g. reject unless `v_status = 'draft'` with a stable error such as `SUPPLIER_GOODS_RECEIPT_NOT_DRAFT`. Preserve the existing posted replay behavior and lock order. Then test draft post, same-key replay, different-key replay rejection, cancelled receipt rejection with zero stock/ledger changes, and concurrent post/cancel serialization.

No database function, migration, receipt, purchase order, stock balance, inventory movement, grant, policy, or supplier data was changed during this review. The finding is documented and remains unresolved pending a controlled remediation.


## Procurement fixture and Auth security follow-up (2026-12-16)

A fresh read-only check after the supplier goods-receipt review found the procurement workflow currently has no live fixture data:

- Supplier records: 0.
- Purchase orders: 0.
- Supplier goods receipts: 0.
- Supplier goods receipt item rows: 0.

Therefore the cancelled-receipt posting gap cannot be validated against an existing controlled receipt in this project database. Do not create synthetic supplier, PO, or receipt records in production merely to exercise the fix. The runtime regression suite needs a separately approved disposable store/supplier/product/location fixture and a real authenticated seller session with the relevant receive/post permissions.

A fresh Supabase Security Advisor snapshot still reports Auth leaked-password protection disabled. This is an account-level security setting, not a database row or SQL migration. Recommended action: enable the leaked-password protection option in Supabase Auth password security settings, then re-check the Auth configuration. No Auth setting was changed in this review.

The advisor also continues to report RLS-enabled tables without policies and authenticated-callable SECURITY DEFINER functions. These remain review signals rather than automatic vulnerabilities: the earlier effective-grant review found no direct anon/authenticated table privileges on the 51 policy-free tables, and targeted SECURITY DEFINER review must continue function-family by function-family. Do not add blanket RLS policies or revoke broad RPC grants without preserving the intended permission-checked RPC architecture.

No database rows, functions, grants, policies, Auth settings, or inventory records were changed during this follow-up.


## Supplier goods receipt cancelled-posting guard — applied 2026-12-16

- Applied live migration: `20261216210000_block_cancelled_supplier_receipt_posting`.
- Function: `public.seller_post_supplier_goods_receipt(uuid,uuid)`.
- The existing same-request-key replay for an already-posted receipt remains unchanged.
- A receipt must now be `draft` before posting; any other non-posted state (including `cancelled`) raises `SUPPLIER_GOODS_RECEIPT_NOT_DRAFT` before PO item, inventory balance, movement, or receipt-posting writes.
- Preserved `SECURITY DEFINER`, empty `search_path`, existing authentication and `goods_receipt.post` permission checks, advisory idempotency lock, and PO-before-receipt lock order.
- Live verification: guard present; authenticated EXECUTE retained; anon EXECUTE false; SECURITY DEFINER and empty search_path retained.
- Data check after migration: supplier receipts 0, purchase orders 0, suppliers 0, inventory movements 48. No procurement fixtures or stock records were created or modified by this migration.
- Runtime regression tests are still pending because the production project has no supplier/PO/receipt fixture and no approved disposable authenticated test fixture. Required tests: draft posting, same-key replay, different-key rejection, cancelled receipt rejection with zero stock/ledger delta, and concurrent post/cancel serialization.
- Security Advisor still reports existing project-wide findings (RLS-enabled tables without policies, authenticated-callable SECURITY DEFINER RPCs, and disabled leaked-password protection). These were not changed by this targeted migration.


## Procurement lock-order and idempotency follow-up — 2026-12-16

Read-only review of the deployed receipt lifecycle functions and indexes:

- `seller_cancel_supplier_goods_receipt` and `seller_post_supplier_goods_receipt` both lock the parent purchase-order row before locking the receipt row. This serializes post-versus-cancel for the same receipt even though their advisory-lock namespaces differ (`goods_receipt_post` vs `goods_receipt_cancel`).
- Both paths re-read receipt status under `FOR UPDATE`; cancel accepts only `draft`, while post now accepts only `draft` (with the existing same-key posted replay handled first).
- Unique indexes exist for receipt creation request key, cancellation request key, posting request key, one draft receipt per PO, and one receipt item per PO line. PO creation and PO item request keys also have unique indexes.
- Receipt line and PO item lookup indexes are present.
- Static lock-order review did not identify a post/cancel race that bypasses the new status guard. This is code-path review only; concurrent authenticated runtime testing remains pending.
- No data or schema was changed during this follow-up.


## Supplier receipt input, cancellation, and read-path follow-up — 2026-12-16

A fresh read-only review of the deployed supplier receipt RPC family, table constraints, indexes, and effective EXECUTE privileges found:

- `seller_record_supplier_goods_receipt` requires a signed-in actor with `goods_receipt.receive`, validates a non-empty JSON array (maximum 100 lines), validates UUID and integer quantity formats and bigint bounds, enforces received = good + damaged + rejected, requires reasons for damaged/rejected quantities, rejects duplicate PO lines, checks accepted quantities against the remaining ordered quantity, and uses a normalized payload for idempotent replay comparison.
- Receipt creation locks the PO and its PO lines, requires an approved/partially received PO and active destination location, and prevents a second draft receipt for the same PO. The unique partial index `supplier_goods_receipts_one_draft_per_po_idx` backs this invariant.
- `seller_cancel_supplier_goods_receipt` requires `goods_receipt.receive`, a non-empty reason up to 500 characters, locks PO before receipt, permits only draft cancellation, and replays only when both the cancellation request key and reason match.
- `seller_get_supplier_goods_receipt` and `seller_list_supplier_goods_receipts` require authentication and `goods_receipt.view`; the detail result is scoped to the receipt's store and includes receipt and item snapshots.
- The four inspected RPCs are SECURITY DEFINER with an empty search_path; authenticated EXECUTE is retained and anon EXECUTE is false.
- Supporting unique constraints/indexes exist for receipt create/post/cancel request keys, one draft receipt per PO, one receipt line per PO item, PO request keys, and PO item request keys. Quantity and reason constraints are also present on receipt lines.
- Rejected quantities are tracked separately from accepted good/damaged quantities. The PO's received-completion calculation counts accepted good + damaged units, not rejected units; this permits rejected stock to be replaced by a later receipt rather than falsely closing the PO.

No function, table, index, constraint, grant, policy, receipt, purchase order, supplier, balance, or movement was changed during this follow-up. This remains static code/schema review, not authenticated runtime testing. Production procurement tables still have no safe fixture, so the draft/post/replay/cancel and concurrent post/cancel regression cases remain outstanding.


## Payment settlement and payout privileged-RPC follow-up — 2026-12-16

Read-only review of the live payment and payout privileged functions found:

- `settle_verified_payment_v2` is SECURITY DEFINER, uses an empty search_path, and is executable by `service_role` only (not anon or authenticated). It explicitly checks the active database role, locks the payment and matching attempt, checks provider/deployment environment consistency, validates the payment/order/store/currency/amount relationship, locks the checkout delivery quote, validates delivery split arithmetic, snapshots commission configuration, and posts seller/commission/delivery partner journal and wallet/partner-ledger entries atomically.
- Its already-succeeded replay path checks the existing verification source and provider transaction ID, commission snapshot, posted journal balance and account allocations, seller sale-credit/commission-debit totals, delivery settlement snapshot, partner payable ledger, and payment-attempt state before returning an idempotent success.
- `record_verified_withdrawal_payout` is also SECURITY DEFINER with an empty search_path and executable by `service_role` only. It validates the supplied admin identity against `public.admins`, locks the withdrawal request, permits payout only from approved state, prevents provider-reference reuse, posts the balanced journal, writes the wallet debit, and marks the request paid. Same-reference retries are accepted only when the journal and wallet debit already exist.
- `route_payment_provider` is SECURITY DEFINER with an empty search_path and service_role-only EXECUTE; it returns only enabled provider routes matching country, currency, direction, environment, and method.
- Legacy `settle_verified_payment(uuid,text)` remains executable by `service_role` only. Its body is an older, narrower settlement implementation (fixed 5% product commission and no current delivery settlement snapshot flow). The database permissions prevent browser roles from invoking it, but the live backend caller inventory was not available in this SQL review. Before retiring or revoking it, confirm no deployed backend still calls it; new integrations must use `settle_verified_payment_v2`.

This was static function and privilege review only. No payment, attempt, withdrawal, wallet, journal, provider configuration, grant, or function was changed. No authenticated or provider-backed payment runtime test was performed. Production verification must continue to use a controlled provider sandbox and service-side credentials; never simulate provider verification from a browser client.


## Deployed payment Edge Function caller trace — 2026-12-16

Read-only inspection of all five active Supabase Edge Functions (deployed source, not only repository search) establishes:

- `initiate-payment` version 9 calls only `payment_order_delivery_quote_guard` and `route_payment_provider` as database RPCs. It creates/initiates provider attempts; it does not call either settlement RPC.
- `azampay-callback` version 5 validates callback structure, matches the AzamPay attempt/deployment/payment and exact TZS amount, stores a sanitized callback event, and explicitly leaves verification as `not_verified`. It does not update payment status, credit seller wallet, post commission, or settle a journal. This is an intentional trust boundary, not proof of provider payment.
- `verify-payment` version 8 is currently a placeholder and returns HTTP 503 with `PAYMENT_PROVIDER_NOT_CONFIGURED`; it does not call a settlement RPC.
- `azampay-auth` version 7 and `azampay-payment-partners` version 1 only authenticate against AzamPay sandbox and/or retrieve provider partner information; neither settles a payment.
- No deployed active Edge Function source inspected contains a call to legacy `settle_verified_payment` or current `settle_verified_payment_v2`. Therefore no current deployed Edge Function caller of the legacy RPC was found. This does not exclude an external server, scheduled worker, or separately deployed backend outside the inspected Supabase project.
- The database's service_role-only execution boundary remains in place. Do not enable settlement from the callback handler or browser. A trusted verifier must independently verify provider evidence (including cryptographic/signature or provider server-to-server confirmation as required by AzamPay), then call `settle_verified_payment_v2` with the matching attempt and verified provider transaction ID.

**High-priority integration gap:** the currently deployed payment flow can initiate a sandbox payment and record an unverified callback, but the deployed verification endpoint is a 503 placeholder and no active Edge Function invokes settlement v2. Consequently, automated end-to-end payment verification and seller settlement are not complete yet. Do not describe payments as production-ready until a trusted verifier is implemented and sandbox positive/negative/replay tests pass.

No Edge Function, payment, attempt, callback event, wallet, journal, provider setting, secret, or database permission was changed in this inspection. This was deployed-source static review only.


## AzamPay verifier protocol research gate (2026-12-16)

A documentation-first check was performed before designing the missing trusted verifier:

- AzamPay's official developer landing page advertises REST APIs, a sandbox and developer documentation, but the linked legacy Redoc documentation host was not retrievable during this review. The official product pages describe hosted checkout and instant confirmation/webhook notifications, but do not expose enough protocol detail in the accessible page content to safely implement signature validation or a collection-status lookup.
- A third-party AzamPay integration reference describes an RSA callback signature and a public-key retrieval endpoint. This is not an official protocol source and has not been independently confirmed against AzamPay's current merchant documentation. It must **not** be treated as implementation authority or used to accept callbacks in production.
- A public third-party Dart SDK documents a Tanzania transaction-status operation specifically for disbursement transactions; that alone does not establish a supported collection-payment verification endpoint for Khan Market.
- Therefore no callback signature algorithm, signed-field canonicalization, public-key URL/cache policy, collection status endpoint, or response schema has been assumed or coded. Doing so from unofficial examples could create a false-positive payment settlement vulnerability.

### Required evidence before implementation

Obtain current AzamPay merchant/developer documentation or written confirmation from AzamPay support for:
1. The exact collection callback payload and mandatory signature/header fields.
2. The official signature algorithm, exact canonical message/field order and encoding, key-distribution endpoint, key rotation rules, and behavior when signature is absent or invalid.
3. Whether AzamPay offers a server-to-server **collection** transaction query; if yes, its endpoint, authentication, request identifier, response schema and final-success states.
4. Which provider transaction/reference fields are immutable and how sandbox vs production are distinguished.

Until that evidence is available, keep callback events unverified, keep `verify-payment` fail-closed, and do not call `settle_verified_payment_v2`. Once confirmed, implement the verifier server-side, compare provider-confirmed reference + amount + currency + environment against the locked local payment attempt, enforce replay/idempotency, then invoke the service_role-only settlement RPC. Required tests include valid success, invalid/missing signature, pending/failure, amount/reference/environment mismatch, duplicate callback, replay with changed transaction ID, and concurrent verification.

Research sources:
- Official AzamPay developer landing page: https://azampay.com/developers
- Official AzamPay checkout product page: https://azampay.com/products/checkout
- Third-party SDK protocol note (unverified; discovery lead only): https://borapesa.dev/docs/api/azampay/classes/AzamPayPaymentProvider/
- Third-party Dart SDK endpoint reference (disbursement status only; not proof of collection verification): https://pub.dev/documentation/azampay/latest/azampay/TanzaniaApi-class.html

No Edge Function, secret, payment, callback event, database function, provider setting, or payment record was changed. This is a protocol research gate, not payment verification implementation or production acceptance.


## AzamPay official-docs endpoint discovery and regional API distinction (2026-12-16)

A second documentation check found the official developer portal URL `https://developerdocs.azampay.co.tz/` referenced by a currently published third-party AzamPay SDK. The official AzamPay developer landing page also advertises REST APIs, sandbox access and product documentation. However, the developer portal itself could not be retrieved in this review, so its current OpenAPI schema and merchant-specific collection verification contract remain unconfirmed.

The SDK documentation distinguishes Tanzania and Rwanda API surfaces:
- Tanzania's documented `transactionStatus` endpoint is described as **disbursement** transaction status, not customer collection status.
- Rwanda exposes collection status operations, but those are Rwanda endpoints and cannot be assumed to apply to Tanzania.
- The SDK's public docs are third-party implementation material, not a substitute for the merchant's current official AzamPay contract.

This narrows the outstanding protocol question: Khan Market's Tanzania collection verifier must use the exact collection callback and verification contract confirmed for the project's AzamPay merchant account. Do not transplant Rwanda collection endpoints or Tanzania disbursement status into the Tanzania collection flow.

Sources:
- AzamPay official developer portal landing page: https://azampay.com/developers
- Official developer portal URL (referenced by SDK; inaccessible during this review): https://developerdocs.azampay.co.tz/
- Third-party SDK endpoint index and regional distinction: https://pub.dev/documentation/azampay/latest/
- Third-party Tanzania transaction-status endpoint classification: https://pub.dev/documentation/azampay/latest/azampay/TzTransactionStatusEndpoint-class.html

No application source, Edge Function, secret, provider setting, payment, or database object was changed. This is a documentation discovery and scope clarification only.


## Frontend acceptance gap audit — dashboards and currency UX (2026-12-16)

Read-only inspection of the current `index.html` on `main` (486,991 bytes; 316 unique element IDs) confirms the following frontend scope:

- A substantial Seller Dashboard exists, with navigation and panels for products, sales/analytics, wallet/withdrawals, locations/transfers, orders/fulfillment, delivery, procurement, POS, team management, profile/settings, notifications, and support. This is a UI/source presence finding; it does not prove every panel is wired correctly or has passed browser acceptance.
- The only dedicated admin-facing panel found in this page is the hidden `admin-commission-panel`, linked through `admin-commission-nav`. It supports commission configuration/history UI. No separate Admin Dashboard root, global admin navigation, or general admin operations dashboard was found in this frontend file.
- No dedicated Customer Dashboard root or customer account area was found in this frontend file. The public storefront/cart/checkout is not a substitute for a signed-in customer dashboard with order history, addresses, payment history, returns/disputes, and notifications.
- Currency-related UI is present in sales currency breakdowns, checkout totals grouped by currency, and currency selectors for commission, POS, procurement, and delivery pricing. The inspected frontend does not expose a general exchange-rate management/conversion workflow or a unified customer-facing currency preference/price-conversion experience. Displaying totals grouped by currency is not the same as currency conversion or multi-currency settlement.
- This is a source-level frontend inventory only. It does not assert that corresponding backend tables/RPCs are absent, and it does not change any user-facing source, database schema, records, payment settings, or deployed functions.

### Required Awamu ya 1 frontend close criteria

1. Build a dedicated Admin Dashboard with role-gated global overview, seller/customer management, order oversight, payment/settlement monitoring, withdrawals review, commission controls, disputes/refunds visibility, audit events, and system health. Every action must call an existing permission-checked backend path; do not add direct privileged table writes from the browser.
2. Build a dedicated Customer Dashboard with authenticated account/profile, addresses, order history/detail, payment status/history, cancellation/return/dispute entrypoints where supported, and notifications. Enforce customer ownership server-side and through RLS.
3. Complete Seller Dashboard browser acceptance for each major panel and permission tier; verify navigation, empty/loading/error states, responsive layout, and no cross-store data leakage.
4. Define the Phase 1 currency contract precisely: TZS as the initial settlement currency for Tanzania; currency code stored with every amount; no summing unlike currencies; any FX quote must store source, rate, timestamp, expiry, and rounding policy; ledger entries remain in their original currency. Do not imply automatic conversion unless a trusted FX source and conversion/settlement path are implemented and tested.
5. Add browser acceptance for admin, customer, seller-owner, and permitted store-member roles, including negative cross-account/cross-store access tests.

**Status:** Admin Dashboard and Customer Dashboard are not accepted as complete from the current frontend source. Currency-aware display exists in selected seller/checkout surfaces, but a complete global FX conversion experience is not established by this audit. These gaps remain within Awamu ya 1 scope; no dashboard or currency engine is marked complete solely from markup presence.


## Admin and customer backend capability audit (2026-12-16)

A read-only Supabase inspection was performed after the frontend dashboard inventory.

### Admin capabilities found
- The `public.admins` table maps an authenticated `user_id` to admin authorization. Its SELECT policy exposes only the signed-in user's own admin row.
- Admin RPCs exist for commission config/history, payment provider configuration/methods, commission rate changes, provider/method activation, and withdrawal review.
- The inspected admin read/write RPC definitions check `auth.uid()` against `public.admins`, use `SECURITY DEFINER`, and set an empty `search_path`.
- Orders have an admin SELECT policy based on membership in `public.admins`; withdrawal requests have a similar admin SELECT policy.
- These findings establish backend building blocks, not a complete Admin Dashboard. The current `index.html` still contains only the commission admin panel, not a global admin operations surface.
- An Admin Dashboard still needs safe read models/RPCs for platform overview, seller/customer management, order and payment monitoring, audit visibility, and supported dispute/refund workflows. Do not add browser-side direct writes to privileged tables.

### Customer capabilities and data model found
- `profiles` contains `id`, `full_name`, `phone`, `avatar_url`, and timestamps, with self-only SELECT/INSERT/UPDATE policies.
- `orders` contains `customer_id`, `store_id`, status, amount, currency, and delivery/contact snapshots. Customers have a self-only order SELECT policy.
- `order_items` SELECT policy delegates visibility through the parent order; the parent order RLS remains the access boundary.
- Customer RPCs exist for delivery options/quotes and accepted-order cancellation with inventory release. The inspected delivery-options RPC checks `auth.uid()` and requires the order's `customer_id` to match the caller.
- `seller_notifications` is currently user-scoped by `user_id`, but its name and existing UI are seller-oriented; it is not evidence of a complete customer notification center.
- No dedicated customer address-book table or customer dashboard root was found in the inspected public table inventory / current `index.html`. Order delivery address is a per-order snapshot, not a reusable address book.
- No explicit refund/dispute workflow tables or customer-facing refund/dispute RPCs were found in the inspected public table inventory and routine name scan. This should remain marked unsupported/unverified rather than exposed as a working dashboard action.

### Security and acceptance implications
1. Keep admin routes hidden unless the authenticated user is confirmed through the admin authorization path; hiding UI is not authorization. Every privileged operation must continue to enforce admin membership server-side.
2. Customer order history must rely on RLS/ownership and must never query or expose another customer's order IDs or contact details.
3. A customer dashboard can be assembled from the existing profile, orders, order items, payments (after checking payment RLS/grants), and supported customer RPCs. Address-book, refunds, disputes, and customer notifications require explicit backend design before UI promises are made.
4. Before acceptance, test with separate authenticated admin, customer A, customer B, seller owner, and store-member sessions. Verify customer A cannot read customer B's orders/payments and non-admins cannot call admin RPCs. Do not simulate identities with SQL/service_role.
5. This inspection was read-only. No schema, policies, functions, user records, payment settings, or deployed functions were changed.


### Customer payment-history access check (2026-12-16)
A focused RLS/grant inspection found:
- RLS is enabled on `payments` and `payment_attempts`.
- Neither table currently has an authenticated table grant in the inspected role grants, and no customer-facing SELECT policy was found for either table.
- This is a secure default for direct browser access, but it means a Customer Dashboard cannot yet load payment history by querying those tables directly as `authenticated`.
- Before exposing payment history, add a narrowly scoped customer read RPC or equivalent safe view that returns only the caller's own payment summary, validates `auth.uid()`, avoids exposing provider metadata/secrets/internal diagnostics, and is tested against cross-customer access. Keep provider attempts and raw callback metadata private.
- Do not grant broad SELECT on payments/payment_attempts merely to make the UI work.
- RLS is enabled on profiles, orders, order_items, admins, notifications, withdrawals and financial audit logs as well. The current grants/policies for the inspected customer-facing tables remain scoped by RLS, but authenticated role tests are still required.


## Four-language localization integrity audit (2026-12-16)

The main `index.html` was inspected directly after the latest localization fix.

### Current language contract
- Supported languages are `sw` (Kiswahili), `en` (English), `fr` (French), and `ar` (Arabic). This four-language set is retained; do not replace it with a two-language selector.
- The translation dictionaries contain the same 681 unique keys across all four languages.
- The dictionaries contain duplicate object keys: `orderPending`, `orderAccepted`, `orderCompleted`, `orderRejected`, `sellerNotificationsTitle`, and `unnamedProduct` occur more than once in each locale. Kiswahili also contains a duplicate `walletNotConnected`. JavaScript keeps the last value for duplicate keys; these should be reviewed and consolidated deliberately, not mass-rewritten without inspecting each context.
- The language setter updates `document.documentElement.lang`, sets RTL for Arabic, updates `data-i18n`, `data-i18n-placeholder`, `data-i18n-alt`, and `data-i18n-aria-label`, and refreshes several dynamic seller panels.
- The preference currently persists in browser `localStorage` under `khan-language`; it is not yet synced across devices through the Supabase profile. The `profiles` table currently has no `preferred_language`, `language`, or `locale` column. Do not add profile schema or an account-sync RPC until a migration is designed and approved.
- `index.html` now validates the saved browser value against `sw/en/fr/ar` and safely falls back to `sw` for missing or invalid values. This avoids a corrupted/stale localStorage value leaving the UI in an unsupported language state.
- Latest frontend commit: `13f00d637917a0c8e93f5c6ea7f47b8e5d9477d6`.

### Localization acceptance tests still required
1. Switch through all four languages and reload; confirm the selected language persists in the same browser.
2. Confirm Arabic sets page direction to RTL and other languages restore LTR.
3. Test every dashboard/panel after switching language, including dynamically rendered seller inventory, warehouse, procurement, POS, delivery, wallet, analytics, and admin components.
4. Check placeholders, alt text, aria labels, validation errors, modal text, notifications, empty states, and asynchronous loading/errors.
5. Compare rendered text, not only dictionary key counts; fallback-to-Swahili can hide untranslated labels.
6. Consolidate duplicate keys after reviewing their distinct contexts.
7. Cross-device/account language sync is a separate future change requiring a profile preference migration and authenticated read/write path; localStorage is currently device/browser scoped.

### Supabase security advisor snapshot (2026-12-16)
- Advisor reported 51 RLS-enabled tables without policies, including private-schema operational tables and selected public tables; many have no direct anon/authenticated grants. Treat these as review signals, not proof of exposure. Continue checking effective grants and intended service/RPC-only access before changing any policy.
- Advisor reported one anon-executable SECURITY DEFINER RPC, `get_public_product_availability(bigint[])`, which is intentionally public for storefront availability and has bounded/published-only output based on prior function review.
- Advisor reported 77 authenticated-executable SECURITY DEFINER functions. This is not automatically a vulnerability; each function must enforce its own authorization and argument/object ownership checks. Continue targeted review rather than blanket revokes.
- Auth leaked-password protection remains disabled and requires an account-level Supabase Auth setting change; it was not changed in this work.


## Dashboard access-boundary review (2026-12-16)

A read-only review of the current public frontend and live database authorization metadata was completed before implementing the missing dashboard surfaces.

### Current frontend evidence

- `index.html` contains the marketplace and a large seller workspace. The workspace navigation includes one administrator link, `admin-commission-nav`, and one admin panel, `admin-commission-panel`, for commission configuration/history.
- The commission panel is nested inside `#seller-info`, which is opened by the generic `#seller-toggle` button. That toggle invokes seller profile/store/product/order loaders; it is not a dedicated administrator entry point. An administrator who is not also a store member may therefore lack a clean, role-specific admin workspace entry point even though the commission RPC itself checks the admin allow-list.
- The current HTML includes a seller profile card and seller-oriented sections, but no distinct customer dashboard navigation/panel was found in the current page.
- The page loads the Supabase JS client and the monolithic inline marketplace/seller application; only `admin-commission.js` and `delivery-pricing.js` are loaded as separate application scripts. The customer dashboard should be added as a separately testable module rather than expanding the already large inline script.

### Live authorization evidence

- `public.admins` has a SELECT policy limited to `user_id = auth.uid()`. The existing `admin_get_commission_config()` and `admin_get_payment_configuration()` functions explicitly require a non-null `auth.uid()` and a matching `public.admins.user_id`.
- `public.profiles` has self-only SELECT, INSERT, and UPDATE policies. A customer dashboard can safely load the signed-in user's own profile through this policy; it must not broaden profile visibility for administrators or other customers without a separately designed support workflow.
- `public.orders` has separate SELECT policies for (a) the authenticated customer whose UUID equals `orders.customer_id`, (b) an administrator present in `public.admins`, and (c) store members with `orders.view`. UPDATE is restricted to store members with `orders.manage`.
- `public.order_items` has a parent-order visibility policy. It does not itself grant visibility to an order that the user cannot see.
- `public.payments` did not appear in the inspected policy listing. Do not expose payment rows by direct frontend SELECT until its RLS and grants are separately confirmed. Customer payment history should initially be derived from a narrowly scoped authenticated RPC or a verified policy path, exposing only safe customer fields and never provider secrets, verification metadata, or internal reconciliation data.
- `orders.customer_id` and `payments.customer_id` are nullable for legacy compatibility. A customer dashboard must scope orders to the signed-in UUID and must not infer ownership from matching name, phone, or delivery address.

### Required implementation sequence

1. Build a dedicated customer workspace entry point visible to a signed-in customer, using the existing Supabase session. Load only the user's own profile and orders under the current RLS policies. Display safe order fields, item snapshots, currency, status, and timestamps. Do not offer a status mutation from the customer UI except through existing customer-authorized RPCs.
2. Build a dedicated admin workspace entry point independent of seller/store membership. Gate the UI for usability only; every admin data operation must still be protected server-side by the existing `public.admins` check or an equally strict admin-only RPC. Start with safe overview counts and the existing commission/payment configuration read paths. Do not make direct privileged writes from the browser.
3. Inspect and explicitly verify `payments` RLS, grants, views, and RPC return fields before adding customer or admin payment history.
4. Keep dashboard queries bounded/paginated and avoid returning PII or payment-provider metadata beyond the user's need.
5. Run browser-level tests with one customer, one seller, one admin-only account, and one unrelated authenticated account. Verify customer A cannot see customer B's orders; seller access remains store-scoped; non-admin cannot open admin data even if they manually invoke RPCs; admin-only account can reach its panel without a seller store.
6. Do not create or alter production accounts or orders for these tests. Use existing authorized test identities and controlled fixtures only after their owner confirms they are safe.

### Decision

The current schema has enough identity and order ownership structure to support a customer dashboard without a new customer table. The admin allow-list and several protected admin RPCs already exist, but the admin workspace entry point and overview surface are incomplete. The payment-table access boundary is not yet proven for dashboard use. No frontend source, database schema, RLS policy, account, order, payment, or provider configuration was changed during this review.


### Payment-table fail-closed confirmation (2026-12-16)

A follow-up live catalog check confirms that RLS is enabled on `payments`, `payment_attempts`, and `payment_commission_snapshots`. No table-level privileges for either `anon` or `authenticated` were returned for these three tables, and no direct policies for `payments` were present in the inspected policy list. This is a closed direct-table access path, not a missing grant to work around. Keep it closed.

The existing admin read RPCs inspected (`admin_get_commission_config`, `admin_get_commission_history`, `admin_get_payment_configuration`, and `admin_get_provider_methods`) are executable by `authenticated`, not `anon`, and contain explicit administrator allow-list checks. This supports building admin UI around those protected RPCs, but it does not establish that a full admin overview, customer payment history, refunds, disputes, or payment reconciliation UI already exists.

Implementation constraint: do not grant direct SELECT on payment tables to the browser. If customer payment history is required in Awamu ya 1, design a narrowly scoped authenticated read RPC that checks `auth.uid()`, joins payments to orders owned by that user, returns only safe display fields, and excludes verification metadata/provider internals. Admin overview data should likewise be returned through bounded admin-only RPCs or other explicitly reviewed paths.


## Standalone Admin and Customer dashboard first implementation (2026-12-16)

The first separate dashboard surfaces have been committed to `main`:

- `admin-dashboard.html`: independent admin sign-in/workspace; confirms admin access by calling `admin_get_commission_config()` before showing the workspace; uses the existing admin RLS path for a bounded latest-orders list; uses `admin_get_payment_configuration()` for provider status and enabled-method counts; displays commission configuration. It does not expose payment rows, provider secrets, or privileged direct table writes.
- `customer-dashboard.html`: independent customer sign-in/workspace; loads only the profile with `profiles.id = auth.uid()` and orders with `orders.customer_id = auth.uid()`; shows bounded order history and basic order summaries; it does not attempt direct payment-table access or expose provider verification metadata.
- `index.html`: top-level navigation links to the two standalone pages, outside `#seller-info` and the Seller Dashboard markup.

Both standalone HTML files were fetched back from GitHub `main` after commit and statically checked for document structure, sign-in/sign-out handlers, and absence of `#seller-info` nesting. This is a source-level verification only. Browser execution, real authenticated customer/admin account checks, responsive visual QA, and end-to-end role-isolation tests are still pending. GitHub Pages deployment status for these commits has not been verified.

No database schema, RLS policy, table grant, payment record, order, account, or provider setting was changed for this first UI implementation. Existing admin commission write behavior remains in the legacy Seller Dashboard panel; this new standalone Admin page intentionally provides a safe read-only overview until its administrative write workflows are migrated and separately tested.


### Customer order item rendering correction (2026-12-16)

The customer dashboard order-item label renderer now prioritizes the normalized order snapshot field `product_name_snapshot`, then falls back to legacy JSON keys `product_name` and `name`; quantity is displayed when present. This aligns the UI with the inspected `public.order_items.product_name_snapshot` schema while preserving compatibility with legacy JSON payloads. Source-level change committed; browser rendering remains unverified.


### Dashboard RLS and count accuracy follow-up (2026-12-16)

- Confirmed `public.profiles` has RLS enabled and currently has no policies. The customer dashboard therefore no longer attempts a direct profile SELECT; it shows the authenticated email and, where present, the auth user's display-name metadata. Additional profile fields are explicitly deferred until a self-only policy or safe RPC is designed and approved. No RLS policy or grant was changed.
- Corrected the admin pending-order metric: it now uses a separate exact head/count query filtered by `status = 'pending'`, rather than counting pending rows only among the 30 recent orders shown in the list.
- These are source-level corrections committed to GitHub main. Live browser/session testing and Pages deployment verification remain outstanding.


### Standalone dashboard language support (2026-12-16)

- Added independent language selectors to both `admin-dashboard.html` and `customer-dashboard.html`.
- Both pages support the Khan Market shared language preference `khan-language`: Kiswahili (`sw`), English (`en`), French (`fr`), and Arabic (`ar`).
- Selection persists in localStorage and is shared between the two pages; the document language and text direction update, with RTL enabled for Arabic.
- Static labels, headings, navigation, login/access messages, dashboard metrics and common order statuses are translated. Admin and customer pages remain separate files and outside Seller Dashboard.
- This is a frontend source implementation. Browser language-switch testing, translation completeness review, and GitHub Pages deployment confirmation remain outstanding.
