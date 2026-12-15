-- Require a positive partner payable for every delivery pricing rule and immutable checkout quote.
-- The partner ledger intentionally rejects zero-value entries; this guarantees
-- each successful delivery settlement can create exactly one payable credit.
begin;
alter table private.delivery_pricing_rules
  drop constraint if exists delivery_pricing_rules_partner_payable_positive;
alter table private.delivery_pricing_rules
  add constraint delivery_pricing_rules_partner_payable_positive
  check (partner_payable > 0);
alter table private.order_checkout_delivery_quotes
  drop constraint if exists order_checkout_delivery_quotes_partner_payable_positive;
alter table private.order_checkout_delivery_quotes
  add constraint order_checkout_delivery_quotes_partner_payable_positive
  check (partner_payable > 0);
comment on constraint delivery_pricing_rules_partner_payable_positive
  on private.delivery_pricing_rules is
  'A delivery quote must create a positive partner payable so verified settlement always creates exactly one payable ledger credit.';
comment on constraint order_checkout_delivery_quotes_partner_payable_positive
  on private.order_checkout_delivery_quotes is
  'A delivery quote must create a positive partner payable so verified settlement always creates exactly one payable ledger credit.';
commit;
