-- Scale-oriented foreign-key indexes and consolidated inventory read policies.
-- Applied to Supabase project idkeuyhlzhpqugbpntxk on 2026-12-13.
-- Inventory owners are included by private.store_has_permission(..., 'inventory.view'),
-- so the member policy preserves owner access while avoiding duplicate permissive SELECT checks.

create index if not exists order_deliveries_created_by_idx on private.order_deliveries (created_by);
create index if not exists order_deliveries_partner_store_idx on private.order_deliveries (partner_id, store_id);
create index if not exists store_role_permissions_permission_idx on private.store_role_permissions (permission_key);
create index if not exists chart_of_accounts_parent_account_idx on public.chart_of_accounts (parent_account_id);
create index if not exists journal_entries_reversal_of_idx on public.journal_entries (reversal_of);
create index if not exists order_stock_release_events_released_by_idx on public.order_stock_release_events (released_by);
create index if not exists order_stock_release_events_store_idx on public.order_stock_release_events (store_id);
create index if not exists order_stock_release_items_product_idx on public.order_stock_release_items (product_id);
create index if not exists orders_customer_idx on public.orders (customer_id);
create index if not exists orders_store_idx on public.orders (store_id);
create index if not exists payment_provider_capabilities_method_mapping_idx on public.payment_provider_capabilities (provider_id, method_id, environment);
create index if not exists payment_provider_methods_method_idx on public.payment_provider_methods (method_id);
create index if not exists payments_customer_idx on public.payments (customer_id);
create index if not exists payments_store_idx on public.payments (store_id);
create index if not exists product_images_product_idx on public.product_images (product_id);
create index if not exists seller_stock_adjustments_product_idx on public.seller_stock_adjustments (product_id);
create index if not exists seller_stock_adjustments_product_store_idx on public.seller_stock_adjustments (product_id, store_id);
create index if not exists seller_stock_adjustments_store_idx on public.seller_stock_adjustments (store_id);
create index if not exists seller_stock_adjustments_user_idx on public.seller_stock_adjustments (user_id);
create index if not exists seller_support_tickets_user_idx on public.seller_support_tickets (user_id);
create index if not exists store_members_invited_by_idx on public.store_members (invited_by);
create index if not exists stores_owner_idx on public.stores (owner_id);
create index if not exists wallet_transactions_store_idx on public.wallet_transactions (store_id);
create index if not exists withdrawal_requests_paid_by_idx on public.withdrawal_requests (paid_by);
create index if not exists withdrawal_requests_reviewed_by_idx on public.withdrawal_requests (reviewed_by);
create index if not exists withdrawal_requests_store_idx on public.withdrawal_requests (store_id);

drop policy if exists "Sellers can view own inventory alert events" on public.inventory_alert_events;
drop policy if exists "Sellers can view own inventory alert states" on public.inventory_alert_states;
drop policy if exists "Owners can view own inventory balances" on public.inventory_balances;
drop policy if exists "Owners can view own inventory locations" on public.inventory_locations;
drop policy if exists "Owners can view own inventory movements" on public.inventory_movements;
drop policy if exists dispatch_items_seller_select on public.inventory_transfer_dispatch_items;
drop policy if exists dispatches_seller_select on public.inventory_transfer_dispatches;
drop policy if exists "Sellers can view own inventory transfer items" on public.inventory_transfer_items;
drop policy if exists receipt_items_seller_select on public.inventory_transfer_receipt_items;
drop policy if exists receipts_seller_select on public.inventory_transfer_receipts;
drop policy if exists "Sellers can view own inventory transfers" on public.inventory_transfers;
