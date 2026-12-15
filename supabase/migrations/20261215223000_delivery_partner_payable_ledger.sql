create table if not exists private.delivery_partner_ledger_entries (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  partner_id uuid not null,
  payment_id uuid references public.payments(id),
  order_id bigint references public.orders(id),
  settlement_snapshot_id uuid references private.payment_delivery_settlement_snapshots(id),
  entry_type text not null check (entry_type in (
    'payable_credit',
    'payout_debit',
    'reversal_debit',
    'adjustment_credit',
    'adjustment_debit'
  )),
  amount numeric(14,2) not null check (amount > 0),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  idempotency_key text not null check (length(btrim(idempotency_key)) between 1 and 200),
  description text,
  created_by uuid,
  created_at timestamptz not null default now(),
  constraint delivery_partner_ledger_partner_store_fk
    foreign key (partner_id,store_id)
    references private.store_delivery_partners(id,store_id),
  constraint delivery_partner_ledger_idempotency_unique
    unique (store_id,idempotency_key)
);

create unique index if not exists delivery_partner_ledger_payment_payable_unique
  on private.delivery_partner_ledger_entries(payment_id)
  where payment_id is not null and entry_type='payable_credit';

create index if not exists delivery_partner_ledger_partner_currency_idx
  on private.delivery_partner_ledger_entries(partner_id,currency,created_at desc);

create index if not exists delivery_partner_ledger_order_idx
  on private.delivery_partner_ledger_entries(order_id)
  where order_id is not null;

alter table private.delivery_partner_ledger_entries enable row level security;
revoke all on private.delivery_partner_ledger_entries from public,anon,authenticated;
grant select,insert on private.delivery_partner_ledger_entries to service_role;

create or replace function private.prevent_delivery_partner_ledger_mutation()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  raise exception 'DELIVERY_PARTNER_LEDGER_APPEND_ONLY'
    using errcode='55000';
end;
$function$;

drop trigger if exists delivery_partner_ledger_append_only
  on private.delivery_partner_ledger_entries;

create trigger delivery_partner_ledger_append_only
before update or delete on private.delivery_partner_ledger_entries
for each row execute function private.prevent_delivery_partner_ledger_mutation();

revoke all on function private.prevent_delivery_partner_ledger_mutation() from public,anon,authenticated;
grant execute on function private.prevent_delivery_partner_ledger_mutation() to service_role;
