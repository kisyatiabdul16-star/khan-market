-- Cover the composite partner/store foreign key on the append-only partner event log.
create index if not exists store_delivery_partner_events_partner_store_fk_idx
  on private.store_delivery_partner_events (partner_id,store_id);
