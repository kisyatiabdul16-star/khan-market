create or replace view private.delivery_settlement_reconciliation
with (security_invoker = true)
as
with snapshot_ledger as (
  select
    s.payment_id,
    count(l.id) filter (where l.entry_type = 'payable_credit') as payable_credit_count,
    coalesce(sum(l.amount) filter (where l.entry_type = 'payable_credit'), 0)::numeric(12,2) as payable_credit_amount
  from private.payment_delivery_settlement_snapshots s
  left join private.delivery_partner_ledger_entries l
    on l.settlement_snapshot_id = s.id
   and l.payment_id = s.payment_id
   and l.partner_id = s.partner_id
   and l.store_id = s.store_id
   and l.currency = s.currency
  group by s.payment_id
),
journal_totals as (
  select
    je.source_reference as payment_id,
    je.status as journal_status,
    coalesce(sum(jl.debit_amount), 0)::numeric(12,2) as journal_debits,
    coalesce(sum(jl.credit_amount), 0)::numeric(12,2) as journal_credits,
    coalesce(sum(jl.credit_amount) filter (where coa.system_key = 'seller_payable'), 0)::numeric(12,2) as seller_payable_credit,
    coalesce(sum(jl.credit_amount) filter (where coa.system_key = 'commission_revenue'), 0)::numeric(12,2) as product_commission_credit,
    coalesce(sum(jl.credit_amount) filter (where coa.system_key = 'delivery_payable'), 0)::numeric(12,2) as delivery_payable_credit,
    coalesce(sum(jl.credit_amount) filter (where coa.system_key = 'delivery_commission_revenue'), 0)::numeric(12,2) as delivery_commission_credit
  from public.journal_entries je
  left join public.journal_lines jl on jl.journal_entry_id = je.id
  left join public.chart_of_accounts coa on coa.id = jl.account_id
  where je.source_type = 'payment_settlement'
  group by je.source_reference, je.status
),
wallet_totals as (
  select
    payment_id,
    coalesce(sum(amount) filter (where transaction_type = 'sale_credit'), 0)::numeric(12,2) as seller_sale_credit,
    coalesce(sum(amount) filter (where transaction_type = 'commission_debit'), 0)::numeric(12,2) as seller_commission_debit
  from public.wallet_transactions
  where payment_id is not null
  group by payment_id
)
select
  s.id as settlement_snapshot_id,
  s.payment_id,
  s.order_id,
  s.store_id,
  s.partner_id,
  s.currency,
  s.gross_amount,
  s.product_subtotal,
  s.delivery_charge,
  s.seller_net_amount,
  s.product_commission_amount,
  s.partner_payable_amount,
  s.delivery_commission_amount,
  coalesce(sl.payable_credit_count, 0) as partner_payable_credit_count,
  coalesce(sl.payable_credit_amount, 0)::numeric(12,2) as partner_payable_credit_amount,
  jt.journal_status,
  coalesce(jt.journal_debits, 0)::numeric(12,2) as journal_debits,
  coalesce(jt.journal_credits, 0)::numeric(12,2) as journal_credits,
  coalesce(jt.seller_payable_credit, 0)::numeric(12,2) as journal_seller_payable_credit,
  coalesce(jt.product_commission_credit, 0)::numeric(12,2) as journal_product_commission_credit,
  coalesce(jt.delivery_payable_credit, 0)::numeric(12,2) as journal_delivery_payable_credit,
  coalesce(jt.delivery_commission_credit, 0)::numeric(12,2) as journal_delivery_commission_credit,
  coalesce(wt.seller_sale_credit, 0)::numeric(12,2) as wallet_sale_credit,
  coalesce(wt.seller_commission_debit, 0)::numeric(12,2) as wallet_commission_debit,
  (
    coalesce(sl.payable_credit_count, 0) = 1
    and coalesce(sl.payable_credit_amount, 0) = s.partner_payable_amount
    and jt.journal_status = 'posted'
    and coalesce(jt.journal_debits, 0) = s.gross_amount
    and coalesce(jt.journal_credits, 0) = s.gross_amount
    and coalesce(jt.seller_payable_credit, 0) = s.seller_net_amount
    and coalesce(jt.product_commission_credit, 0) = s.product_commission_amount
    and coalesce(jt.delivery_payable_credit, 0) = s.partner_payable_amount
    and coalesce(jt.delivery_commission_credit, 0) = s.delivery_commission_amount
    and coalesce(wt.seller_sale_credit, 0) = s.product_subtotal
    and coalesce(wt.seller_commission_debit, 0) = s.product_commission_amount
  ) as is_reconciled
from private.payment_delivery_settlement_snapshots s
left join snapshot_ledger sl on sl.payment_id = s.payment_id
left join journal_totals jt on jt.payment_id = s.payment_id::text
left join wallet_totals wt on wt.payment_id = s.payment_id;

revoke all on private.delivery_settlement_reconciliation from public, anon, authenticated;
grant select on private.delivery_settlement_reconciliation to service_role;

comment on view private.delivery_settlement_reconciliation is
  'Service-only audit view comparing immutable delivery settlement allocations against partner payable ledger, seller wallet and posted double-entry journal.';
