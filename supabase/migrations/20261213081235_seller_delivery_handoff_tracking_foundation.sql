-- Seller Delivery Handoff & Tracking foundation.
-- Private tables are accessed only through permission-checked RPCs.
create table private.store_delivery_partners (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete restrict,
  display_name text not null check (length(btrim(display_name)) between 2 and 120),
  partner_type text not null default 'manual' check (partner_type in ('manual', 'integrated')),
  contact_name text,
  contact_phone text,
  tracking_url_template text check (tracking_url_template is null or tracking_url_template ~ '^https://'),
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint store_delivery_partners_id_store_unique unique (id, store_id)
);

create table private.order_deliveries (
  id uuid primary key default gen_random_uuid(),
  order_id bigint not null,
  store_id uuid not null,
  partner_id uuid,
  status text not null default 'planned' check (status in (
    'planned', 'assigned', 'handed_over', 'in_transit',
    'out_for_delivery', 'delivered', 'delivery_failed', 'returned', 'cancelled'
  )),
  tracking_reference text,
  tracking_url text check (tracking_url is null or tracking_url ~ '^https://'),
  driver_name text,
  driver_phone text,
  dispatch_note text,
  estimated_delivery_at timestamptz,
  handed_over_at timestamptz,
  delivered_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint order_deliveries_order_store_fk foreign key (order_id, store_id)
    references public.orders(id, store_id) on delete restrict,
  constraint order_deliveries_partner_store_fk foreign key (partner_id, store_id)
    references private.store_delivery_partners(id, store_id) on delete restrict,
  constraint order_deliveries_id_order_store_unique unique (id, order_id, store_id)
);

create table private.order_delivery_items (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null,
  order_id bigint not null,
  store_id uuid not null,
  allocation_id uuid not null,
  quantity bigint not null check (quantity > 0),
  created_at timestamptz not null default now(),
  constraint order_delivery_items_delivery_fk foreign key (delivery_id, order_id, store_id)
    references private.order_deliveries(id, order_id, store_id) on delete restrict,
  constraint order_delivery_items_allocation_fk foreign key (allocation_id, order_id, store_id)
    references public.order_item_inventory_allocations(id, order_id, store_id) on delete restrict,
  constraint order_delivery_items_delivery_allocation_unique unique (delivery_id, allocation_id)
);

create table private.order_delivery_events (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null,
  order_id bigint not null,
  store_id uuid not null,
  request_id uuid not null,
  event_type text not null check (event_type in (
    'delivery_created', 'partner_assigned', 'handed_over', 'in_transit',
    'out_for_delivery', 'delivered', 'delivery_failed', 'returned',
    'cancelled', 'note_added', 'proof_recorded'
  )),
  from_status text,
  to_status text,
  note text,
  location_label text,
  occurred_at timestamptz not null default now(),
  performed_by uuid references auth.users(id) on delete set null,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now(),
  constraint order_delivery_events_delivery_fk foreign key (delivery_id, order_id, store_id)
    references private.order_deliveries(id, order_id, store_id) on delete restrict,
  constraint order_delivery_events_request_unique unique (store_id, request_id)
);

create table private.order_delivery_proofs (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null,
  order_id bigint not null,
  store_id uuid not null,
  recipient_name text not null check (length(btrim(recipient_name)) between 2 and 120),
  recipient_relationship text,
  confirmation_method text not null check (confirmation_method in (
    'recipient_pin', 'signature', 'photo', 'manual_witness'
  )),
  evidence_object_path text,
  confirmation_reference text,
  delivered_at timestamptz not null default now(),
  recorded_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint order_delivery_proofs_delivery_fk foreign key (delivery_id, order_id, store_id)
    references private.order_deliveries(id, order_id, store_id) on delete restrict,
  constraint order_delivery_proofs_one_per_delivery unique (delivery_id),
  constraint order_delivery_proofs_evidence_path_safe check (
    evidence_object_path is null or (
      evidence_object_path !~ '^/' and evidence_object_path !~ '(^|/)\.\.(/|$)'
      and length(evidence_object_path) <= 500
    )
  )
);

create index order_deliveries_store_status_idx on private.order_deliveries (store_id, status, created_at desc);
create index order_deliveries_order_idx on private.order_deliveries (order_id, store_id);
create index order_delivery_items_allocation_idx on private.order_delivery_items (allocation_id, order_id, store_id);
create index order_delivery_events_delivery_time_idx on private.order_delivery_events (delivery_id, occurred_at desc);
create index order_delivery_proofs_store_idx on private.order_delivery_proofs (store_id, delivered_at desc);

alter table private.store_delivery_partners enable row level security;
alter table private.order_deliveries enable row level security;
alter table private.order_delivery_items enable row level security;
alter table private.order_delivery_events enable row level security;
alter table private.order_delivery_proofs enable row level security;

revoke all on table private.store_delivery_partners, private.order_deliveries,
  private.order_delivery_items, private.order_delivery_events, private.order_delivery_proofs
from public, anon, authenticated, service_role;

create trigger order_delivery_events_append_only
before update or delete or truncate on private.order_delivery_events
for each statement execute function private.prevent_permission_audit_mutation();

create trigger order_delivery_proofs_append_only
before update or delete or truncate on private.order_delivery_proofs
for each statement execute function private.prevent_permission_audit_mutation();

insert into private.store_permission_catalog (permission_key, description, is_active)
values
  ('delivery.view', 'View delivery assignments, tracking and handoff status', true),
  ('delivery.manage', 'Create and manage store delivery assignments and partners', true),
  ('delivery.handoff', 'Record delivery handoff and carrier status updates', true),
  ('delivery.proof.record', 'Record recipient confirmation and proof of delivery', true),
  ('delivery.proof.view', 'View sensitive proof of delivery records', true)
on conflict (permission_key) do update
set description = excluded.description, is_active = true;

insert into private.store_role_permissions (role_name, permission_key)
values
  ('inventory_manager', 'delivery.view'),
  ('warehouse_staff', 'delivery.view'),
  ('inventory_manager', 'delivery.manage'),
  ('inventory_manager', 'delivery.handoff'),
  ('warehouse_staff', 'delivery.handoff'),
  ('inventory_manager', 'delivery.proof.record'),
  ('warehouse_staff', 'delivery.proof.record'),
  ('inventory_manager', 'delivery.proof.view')
on conflict (role_name, permission_key) do nothing;
