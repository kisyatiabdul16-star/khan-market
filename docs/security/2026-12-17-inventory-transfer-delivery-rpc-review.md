# Inventory, Transfer, Fulfillment and Delivery RPC Review — 2026-12-17

## Scope

Read-only review of authenticated-callable `SECURITY DEFINER` functions in `public` related to inventory, stock, transfers, warehouses/locations, procurement, fulfillment, and delivery. The review included the central `private.store_has_permission(uuid,text)` helper and selected customer checkout/delivery functions.

No database objects, permissions, policies, rows, stock, orders, or delivery records were changed. No live mutation tests were run.

## Common authorization helper

`private.store_has_permission`:
- returns false when `auth.uid()`, store ID, or permission key is null;
- requires the permission key to exist and be active in `private.store_permission_catalog`;
- grants the store owner access;
- otherwise requires an active `store_members` row for the same store/user and a matching role-permission mapping in `private.store_role_permissions`.

This is a centralized owner/member permission check. Its correctness still depends on the accuracy of the role-permission catalog and active membership records.

## Reviewed RPC groups

### Inventory adjustment and opening stock

`seller_adjust_inventory_stock`:
- requires an authenticated actor and valid product/location/request parameters;
- verifies that product and location belong to the same store;
- checks `inventory.adjust` through the centralized helper;
- serializes request IDs with an advisory transaction lock;
- rejects reuse of an idempotency key with a different payload;
- locks the inventory balance, prevents removal beyond available stock, prevents setting stock below reserved plus blocked units, and records an immutable inventory movement.

`seller_initialize_product_stock`:
- requires authentication;
- selects the product only when its store owner is the current user;
- selects an active default location in that same store;
- invokes the legacy product-stock projection update and then the normalized inventory adjustment in the same transaction.

`seller_adjust_product_stock`:
- verifies that the current user owns the product's store;
- locks the product;
- checks request-key replay against actor, product, adjustment type, and quantity;
- updates the legacy `products.stock` projection and records an adjustment-history row.

The initialization path deliberately uses owner-only authorization, while ordinary inventory adjustments use the store permission model. Do not broaden the opening-stock RPC to all staff without reviewing the intended inventory opening-balance controls.

### Transfers and locations

The sampled transfer RPCs (`seller_create_inventory_transfer`, `seller_add_inventory_transfer_item`, `seller_submit_inventory_transfer`, `seller_approve_inventory_transfer`, `seller_dispatch_inventory_transfer`, `seller_receive_inventory_transfer`, and `seller_cancel_inventory_transfer`) all showed authentication and store permission checks in their definitions. They also lock relevant transfer/location/balance records and enforce status or idempotency checks in the inspected paths.

The location creation and fulfillment configuration RPCs use the store permission helper. The sampled transfer submit function verifies that both source and destination locations belong to the transfer's store and are active before submission.

This is a positive static-review result, not proof that every transfer transition is race-free under all concurrent workloads. Continue to run the previously defined concurrency, dispatch, receipt, damaged/lost, and reconciliation tests in a disposable environment.

### Fulfillment

`seller_update_fulfillment_task`:
- resolves the allocation and its store from the database rather than trusting a caller-supplied store ID;
- checks `orders.fulfillment_process`;
- locks the task/order/allocation path;
- validates the accepted order state and outstanding reserved quantity;
- restricts picking confirmation to the actor assigned to the task;
- enforces picked/packed/ready-for-dispatch state transitions;
- records an idempotent event.

`seller_complete_order_with_inventory_fulfillment` and `seller_reserve_order_inventory` also use store permission checks and row locks in the inspected catalog scan. Full line-by-line transition review remains outstanding.

### Delivery

The sampled delivery functions use `store_has_permission` with purpose-specific permissions such as `delivery.manage`, `delivery.handoff`, `delivery.proof.record`, and `delivery.proof.view`.

The proof-upload/view/delete eligibility helpers additionally require an authenticated actor and verify the delivery belongs to the supplied store. The delete helper requires the object path to match the store/delivery prefix and refuses deletion if a proof row already references that object.

`seller_update_order_delivery_status` resolves the store from the delivery record, checks the handoff permission, locks the delivery, validates allowed state transitions, and records a request-keyed event.

Customer delivery options and quotes are scoped to an order whose `customer_id` equals `auth.uid()`. The quote RPC locks the order, rejects quoting after a payment attempt/payment exists, verifies that the selected active rule and partner belong to the order's store, and stores a payload hash and request ID.

### Customer cancellation

The reviewed customer cancellation RPCs verify order ownership using `orders.customer_id = auth.uid()`, lock the order, and refuse cancellation when unresolved payment/payment-attempt states exist. The newer accepted-order cancellation path additionally uses a request ID, advisory locks, and allocation-level release accounting.

Guest orders with null `customer_id` cannot use these customer RPCs, which is preferable to treating a phone number as proof of ownership. A guest cancellation/refund path would need a separate verified claim mechanism.

## Findings and limitations

- No confirmed cross-store authorization bypass was identified in the sampled definitions.
- The common permission helper is explicit about owner versus active member permissions.
- Opening stock is intentionally owner-only in the inspected path.
- Customer delivery options and quote paths verify customer ownership.
- Several legacy and newer stock/order cancellation paths coexist. Their interactions and migration/deprecation plan need separate review to avoid clients calling an outdated lifecycle path.
- Static text inspection is not a substitute for adversarial tests using two independent seller accounts and a customer account. Test that Store A cannot read or mutate Store B's location, transfer, stock, fulfillment, delivery, partner, or proof records.
- Full review of all seller/customer RPC bodies and underlying helper functions remains in progress.

## Required next tests

1. Two-store IDOR tests for every store-scoped RPC: Store A actor supplies Store B's UUIDs and expects denial/no state change.
2. Role matrix tests for owner, inventory manager, warehouse staff, auditor, and unrelated seller.
3. Replay tests: same request ID/same payload must return the original result; same request ID/different payload must fail.
4. Concurrent stock adjustment, transfer dispatch/receipt, fulfillment and delivery status tests.
5. Verify storage policies call the proof eligibility helpers and enforce store/delivery path ownership; function-level helper checks alone do not prove bucket access is safe.
6. Verify old customer cancellation and legacy product-stock functions are either intentionally supported or no longer callable from the application.

## Safety statement

This was a read-only catalog and function-definition review. No production mutations or live workflow tests were performed.
