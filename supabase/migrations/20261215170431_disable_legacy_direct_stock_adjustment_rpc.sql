-- Prevent authenticated clients from changing the legacy products.stock projection directly.
-- Seller dashboard stock adjustments use seller_adjust_inventory_stock; initial stock setup
-- continues through seller_initialize_product_stock, which invokes this helper internally.
REVOKE EXECUTE ON FUNCTION public.seller_adjust_product_stock(bigint, text, bigint, uuid) FROM authenticated;
