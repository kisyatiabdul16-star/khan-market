-- Cover high-volume inventory/order foreign keys and store-scoped joins.
-- Keep these as ordinary indexes; no existing ledger or allocation rows are changed.

CREATE INDEX IF NOT EXISTS inventory_balances_store_location_fk_idx
  ON public.inventory_balances (store_id, location_id);

CREATE INDEX IF NOT EXISTS inventory_movements_created_by_fk_idx
  ON public.inventory_movements (created_by);

CREATE INDEX IF NOT EXISTS order_inventory_operations_created_by_fk_idx
  ON public.order_inventory_operations (created_by);

CREATE INDEX IF NOT EXISTS order_item_allocations_order_item_fk_idx
  ON public.order_item_inventory_allocations (order_item_id, order_id);

CREATE INDEX IF NOT EXISTS order_item_allocations_order_store_fk_idx
  ON public.order_item_inventory_allocations (order_id, store_id);

CREATE INDEX IF NOT EXISTS allocation_events_allocation_fk_idx
  ON public.order_inventory_allocation_events (allocation_id, order_id, store_id);

CREATE INDEX IF NOT EXISTS allocation_events_operation_fk_idx
  ON public.order_inventory_allocation_events (operation_id, store_id);

CREATE INDEX IF NOT EXISTS allocation_events_performed_by_fk_idx
  ON public.order_inventory_allocation_events (performed_by);
