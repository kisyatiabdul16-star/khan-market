-- Cover both composite foreign keys on inventory transfer receipt lines.
create index if not exists inventory_transfer_receipt_items_dispatch_fk_idx
  on public.inventory_transfer_receipt_items (store_id, dispatch_item_id, transfer_id, product_id);
create index if not exists inventory_transfer_receipt_items_header_transfer_fk_idx
  on public.inventory_transfer_receipt_items (store_id, receipt_id, transfer_id);
