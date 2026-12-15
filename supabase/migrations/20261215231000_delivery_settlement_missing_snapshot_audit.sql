create or replace view private.delivery_settlement_missing_snapshots
with (security_invoker = true)
as
select
  p.id as payment_id,
  p.order_id,
  p.store_id,
  p.currency,
  p.amount as verified_payment_amount,
  o.total_amount as product_subtotal,
  q.id as checkout_delivery_quote_id,
  q.partner_id,
  q.customer_charge as delivery_charge,
  q.partner_payable,
  q.platform_commission,
  p.verified_at,
  p.verification_source,
  p.provider_transaction_id
from public.payments p
join public.orders o on o.id = p.order_id
join private.order_checkout_delivery_quotes q
  on q.order_id = p.order_id
 and q.store_id = p.store_id
left join private.payment_delivery_settlement_snapshots s
  on s.payment_id = p.id
where p.status = 'succeeded'
  and s.id is null;

revoke all on private.delivery_settlement_missing_snapshots from public, anon, authenticated;
grant select on private.delivery_settlement_missing_snapshots to service_role;

comment on view private.delivery_settlement_missing_snapshots is
  'Service-only exception queue for verified successful payments with a checkout delivery quote but no immutable delivery settlement allocation snapshot.';
