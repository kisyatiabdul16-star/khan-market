-- Cover the Seller Dashboard delivery, fulfillment and inventory-transfer foreign keys.
-- Keep existing query-specific indexes; these indexes support joins and parent-row delete/update checks.
create index if not exists order_delivery_events_delivery_fk_idx
  on private.order_delivery_events (delivery_id, order_id, store_id);
create index if not exists order_delivery_events_performed_by_idx
  on private.order_delivery_events (performed_by);

create index if not exists order_delivery_items_delivery_fk_idx
  on private.order_delivery_items (delivery_id, order_id, store_id);

create index if not exists order_delivery_proofs_delivery_fk_idx
  on private.order_delivery_proofs (delivery_id, order_id, store_id);
create index if not exists order_delivery_proofs_recorded_by_idx
  on private.order_delivery_proofs (recorded_by);

create index if not exists store_delivery_partners_store_id_idx
  on private.store_delivery_partners (store_id);
create index if not exists store_delivery_partners_created_by_idx
  on private.store_delivery_partners (created_by);

create index if not exists order_fulfillment_task_events_task_id_idx
  on public.order_fulfillment_task_events (task_id);
create index if not exists order_fulfillment_task_events_performed_by_idx
  on public.order_fulfillment_task_events (performed_by);

create index if not exists order_fulfillment_tasks_allocation_fk_idx
  on public.order_fulfillment_tasks (allocation_id, order_id, store_id);
create index if not exists order_fulfillment_tasks_assigned_to_idx
  on public.order_fulfillment_tasks (assigned_to);

create index if not exists inventory_transfers_approved_by_idx
  on public.inventory_transfers (approved_by);
create index if not exists inventory_transfers_destination_location_idx
  on public.inventory_transfers (store_id, destination_location_id);
create index if not exists inventory_transfers_received_by_idx
  on public.inventory_transfers (received_by);
create index if not exists inventory_transfers_requested_by_idx
  on public.inventory_transfers (requested_by);
create index if not exists inventory_transfers_shipped_by_idx
  on public.inventory_transfers (shipped_by);
create index if not exists inventory_transfers_source_location_idx
  on public.inventory_transfers (store_id, source_location_id);
create index if not exists inventory_transfers_submitted_by_idx
  on public.inventory_transfers (submitted_by);

create index if not exists inventory_transfer_dispatches_dispatched_by_idx
  on public.inventory_transfer_dispatches (dispatched_by);
create index if not exists inventory_transfer_items_transfer_store_idx
  on public.inventory_transfer_items (store_id, transfer_id);
create index if not exists inventory_transfer_dispatch_items_dispatch_store_idx
  on public.inventory_transfer_dispatch_items (store_id, dispatch_id);
create index if not exists inventory_transfer_receipts_received_by_idx
  on public.inventory_transfer_receipts (received_by);
