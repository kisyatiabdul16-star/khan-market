-- Immutable per-payment allocation snapshot for delivery-inclusive settlements.
-- This table is a ledger contract only; settlement must write it before enabling
-- delivery-inclusive payment initiation.
create table private.payment_delivery_settlement_snapshots (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null references public.payments(id) on delete restrict,
  order_id bigint not null references public.orders(id) on delete restrict,
  store_id uuid not null references public.stores(id) on delete restrict,
  checkout_delivery_quote_id uuid not null
    references private.order_checkout_delivery_quotes(id) on delete restrict,
  partner_id uuid not null references private.store_delivery_partners(id) on delete restrict,
  currency text not null,
  product_subtotal numeric(12,2) not null,
  delivery_charge numeric(12,2) not null,
  gross_amount numeric(12,2) not null,
  product_commission_rate numeric(7,4) not null,
  product_commission_config_version bigint not null,
  product_commission_amount numeric(12,2) not null,
  seller_net_amount numeric(12,2) not null,
  partner_payable_amount numeric(12,2) not null,
  delivery_commission_amount numeric(12,2) not null,
  created_at timestamptz not null default now(),
  constraint payment_delivery_settlement_payment_unique unique(payment_id),
  constraint payment_delivery_settlement_quote_unique unique(checkout_delivery_quote_id),
  constraint payment_delivery_settlement_currency check(currency ~ '^[A-Z]{3}$'),
  constraint payment_delivery_settlement_amounts_nonnegative check (
    product_subtotal > 0 and delivery_charge >= 0 and gross_amount > 0
    and product_commission_amount >= 0 and seller_net_amount > 0
    and partner_payable_amount >= 0 and delivery_commission_amount >= 0
  ),
  constraint payment_delivery_settlement_rates check (
    product_commission_rate >= 0 and product_commission_rate < 100
    and product_commission_config_version > 0
  ),
  constraint payment_delivery_settlement_gross_balances check (
    gross_amount = product_subtotal + delivery_charge
  ),
  constraint payment_delivery_settlement_delivery_balances check (
    delivery_charge = partner_payable_amount + delivery_commission_amount
  ),
  constraint payment_delivery_settlement_product_balances check (
    product_subtotal = seller_net_amount + product_commission_amount
  ),
  constraint payment_delivery_settlement_total_balances check (
    gross_amount = seller_net_amount + product_commission_amount
      + partner_payable_amount + delivery_commission_amount
  )
);

create index payment_delivery_settlement_store_created_idx
  on private.payment_delivery_settlement_snapshots(store_id, created_at desc);
create index payment_delivery_settlement_partner_idx
  on private.payment_delivery_settlement_snapshots(partner_id, created_at desc);

alter table private.payment_delivery_settlement_snapshots enable row level security;
revoke all on private.payment_delivery_settlement_snapshots from public, anon, authenticated;
grant all on private.payment_delivery_settlement_snapshots to service_role;

create or replace function private.prevent_payment_delivery_settlement_snapshot_mutation()
returns trigger
language plpgsql
set search_path to ''
as $function$
begin
  raise exception 'PAYMENT_DELIVERY_SETTLEMENT_SNAPSHOTS_APPEND_ONLY';
end;
$function$;

create trigger payment_delivery_settlement_snapshots_append_only
before update or delete on private.payment_delivery_settlement_snapshots
for each row execute function private.prevent_payment_delivery_settlement_snapshot_mutation();

comment on table private.payment_delivery_settlement_snapshots is
  'Immutable allocation snapshot for a verified delivery-inclusive payment: seller proceeds, partner payable, and Khan product/delivery commissions. Not proof of settlement until written by the verified payment settlement RPC.';
