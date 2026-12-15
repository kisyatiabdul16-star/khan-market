-- Retire the legacy checkout RPC that mutates products.stock without the normalized inventory ledger.
-- The current marketplace frontend uses create_market_orders_with_inventory instead.
REVOKE EXECUTE ON FUNCTION public.create_market_orders(text, text, text, jsonb) FROM authenticated;
