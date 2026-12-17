# Public Availability and Checkout Orderability — Cross-Check

**Date:** 2026-12-17  
**Status:** Read-only verification — no database changes  
**Project:** `idkeuyhlzhpqugbpntxk`

## Question

The public product availability RPC reports coarse stock state but does not check `stores.is_open`. Does that allow a customer to place an order with a closed store or buy an unpublished/archived product?

## Live order-creation path reviewed

The active normalized checkout function is:

`public.create_market_orders_with_inventory(text,text,text,jsonb,uuid)`

It is `SECURITY DEFINER`, uses an empty search path, and EXECUTE is granted to `authenticated` and `service_role`, not `anon` or PostgreSQL `PUBLIC`.

The function checks, in order:

1. Authenticated customer identity and required checkout idempotency UUID.
2. Non-empty customer name, phone, and delivery address.
3. Cart JSON structure, positive integer product IDs/quantities, numeric bounds, and aggregate duplicate-quantity overflow.
4. Stable checkout idempotency fingerprint; same key with a different payload is rejected, while an exact replay returns the saved result.
5. Locks each involved store row in deterministic order and rejects a store unless `stores.is_open IS TRUE`.
6. Locks each requested product row and rejects missing products, products outside the locked store set, archived products, and products where `is_published IS DISTINCT FROM TRUE`.
7. Requires at least one active fulfillment-enabled inventory location per store.
8. Locks normalized inventory balance rows, derives sellable stock from `available_units`, and updates the legacy `products.stock` projection.
9. Calls the legacy order creation function, then reserves normalized inventory across eligible locations, writing inventory movements, allocations, and allocation events in the same transaction.
10. Saves the final checkout result for idempotent replay.

The legacy function `public.create_market_orders(text,text,text,jsonb)` is also `SECURITY DEFINER` with an empty search path, but its EXECUTE ACL is limited to `postgres` and `service_role`; it is not directly callable by `anon` or `authenticated`. The normalized checkout wrapper calls it as its privileged owner after enforcing the stronger published/archive and normalized inventory checks. The legacy function also checks store-open state.

## Conclusion

The fact that `get_public_product_availability` does not check `stores.is_open` is not a checkout authorization bypass in the reviewed path. Public availability means stock availability; orderability is independently enforced at checkout. Closed stores, unpublished products, archived products, missing fulfillment configuration, and insufficient normalized stock are rejected by the authenticated checkout wrapper.

The storefront should still display store-open state separately so customers do not mistake “stock available” for “store currently accepting orders.”

## Regression tests recommended

- Anonymous caller cannot execute `create_market_orders_with_inventory`.
- Authenticated customer cannot order while store is closed.
- Authenticated customer cannot order an unpublished product.
- Authenticated customer cannot order an archived product.
- Authenticated customer cannot order if no fulfillment-enabled location exists.
- Authenticated customer cannot exceed normalized `available_units`.
- Same checkout request ID + identical payload replays without duplicate order/reservation.
- Same checkout request ID + changed payload fails.
- Public availability may return stock state for a closed store, but checkout still rejects it.

## Non-actions

No test orders were created. No store, product, stock, order, payment, inventory, ACL, schema, migration, or Edge Function was changed.
