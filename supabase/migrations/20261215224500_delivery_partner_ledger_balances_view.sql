create or replace view private.delivery_partner_ledger_balances
with (security_invoker = true)
as
select
  l.store_id,
  l.partner_id,
  l.currency,
  coalesce(sum(case
    when l.entry_type in ('payable_credit','adjustment_credit') then l.amount
    when l.entry_type in ('payout_debit','reversal_debit','adjustment_debit') then -l.amount
    else 0
  end),0)::numeric(14,2) as ledger_balance,
  coalesce(sum(l.amount) filter(where l.entry_type='payable_credit'),0)::numeric(14,2) as total_payable_credits,
  coalesce(sum(l.amount) filter(where l.entry_type='payout_debit'),0)::numeric(14,2) as total_payouts,
  coalesce(sum(l.amount) filter(where l.entry_type='reversal_debit'),0)::numeric(14,2) as total_reversals,
  max(l.created_at) as last_activity_at
from private.delivery_partner_ledger_entries l
group by l.store_id,l.partner_id,l.currency;

revoke all on private.delivery_partner_ledger_balances from public,anon,authenticated;
grant select on private.delivery_partner_ledger_balances to service_role;
