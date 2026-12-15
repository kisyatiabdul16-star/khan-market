-- Strengthen idempotent settlement retries by validating exact journal account allocation,
-- delivery snapshot ownership/amounts, and the unique partner payable ledger entry.
CREATE OR REPLACE FUNCTION public.settle_verified_payment_v2(p_payment_id uuid, p_attempt_id uuid, p_provider_transaction_id text, p_verification_metadata jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $settlement$
DECLARE
 v_payment public.payments%ROWTYPE;
 v_attempt public.payment_attempts%ROWTYPE;
 v_order public.orders%ROWTYPE;
 v_quote private.order_checkout_delivery_quotes%ROWTYPE;
 v_ds private.payment_delivery_settlement_snapshots%ROWTYPE;
 v_snapshot public.payment_commission_snapshots%ROWTYPE;
 v_provider_code text; v_provider_environment text; v_deployment_environment text; v_verification_source text;
 v_rate numeric(7,4); v_config_version bigint;
 v_product numeric(12,2); v_delivery numeric(12,2); v_gross numeric(12,2);
 v_commission numeric(12,2); v_seller_net numeric(12,2); v_partner numeric(12,2); v_delivery_commission numeric(12,2);
 v_split jsonb; v_has_delivery boolean := false;
 v_clearing uuid; v_seller uuid; v_commission_account uuid; v_delivery_payable uuid; v_delivery_commission_account uuid;
 v_journal uuid; v_journal_status text;
 v_sale_count bigint; v_commission_count bigint; v_sale_total numeric; v_commission_total numeric;
 v_debit numeric; v_credit numeric; v_partner_count bigint; v_partner_total numeric;
BEGIN
 IF COALESCE(auth.role(),'') <> 'service_role' THEN RAISE EXCEPTION 'Unauthorized settlement execution.'; END IF;
 IF p_payment_id IS NULL OR p_attempt_id IS NULL OR p_provider_transaction_id IS NULL
 OR btrim(p_provider_transaction_id)='' OR length(btrim(p_provider_transaction_id))>200
 OR p_verification_metadata IS NULL OR jsonb_typeof(p_verification_metadata)<>'object'
 THEN RAISE EXCEPTION 'Invalid settlement verification input.'; END IF;

 SELECT * INTO v_payment FROM public.payments WHERE id=p_payment_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found.'; END IF;
 SELECT * INTO v_attempt FROM public.payment_attempts WHERE id=p_attempt_id AND payment_id=p_payment_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Payment attempt does not match payment.'; END IF;
 IF v_payment.provider_reference IS NULL OR v_payment.provider_reference IS DISTINCT FROM v_attempt.provider_reference
 THEN RAISE EXCEPTION 'Payment attempt provider reference mismatch.'; END IF;

 SELECT pp.provider_code,pp.environment,ppd.environment INTO v_provider_code,v_provider_environment,v_deployment_environment
 FROM public.payment_provider_deployments ppd JOIN public.payment_providers pp ON pp.id=ppd.provider_id
 WHERE ppd.id=v_attempt.deployment_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Payment provider deployment not found.'; END IF;
 IF lower(v_provider_environment)<>lower(v_deployment_environment) THEN RAISE EXCEPTION 'Provider deployment environment mismatch.'; END IF;
 v_verification_source:=lower(btrim(v_provider_code))||':'||lower(btrim(v_deployment_environment));
 IF v_payment.currency<>'TZS' OR v_payment.amount<=0 THEN RAISE EXCEPTION 'Unsupported payment amount or currency.'; END IF;

 SELECT * INTO v_order FROM public.orders WHERE id=v_payment.order_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found.'; END IF;
 IF v_order.store_id IS NULL OR v_order.store_id<>v_payment.store_id THEN RAISE EXCEPTION 'Order and payment store mismatch.'; END IF;
 v_product:=v_order.total_amount;
 IF v_product<=0 THEN RAISE EXCEPTION 'Invalid product subtotal.'; END IF;

 SELECT * INTO v_quote FROM private.order_checkout_delivery_quotes
 WHERE order_id=v_order.id FOR UPDATE;
 v_has_delivery:=FOUND;
 v_delivery:=0; v_partner:=0; v_delivery_commission:=0;
 IF v_has_delivery THEN
   IF v_quote.store_id IS DISTINCT FROM v_order.store_id
      OR v_quote.customer_id IS DISTINCT FROM v_order.customer_id
      OR v_quote.currency IS DISTINCT FROM v_payment.currency
      OR v_quote.customer_charge<0 OR v_quote.partner_payable<0
      OR v_quote.platform_commission<0
      OR v_quote.customer_charge<>(v_quote.partner_payable+v_quote.platform_commission)
   THEN RAISE EXCEPTION 'Checkout delivery quote does not match order or has invalid split.'; END IF;
   v_delivery:=v_quote.customer_charge;
   v_partner:=v_quote.partner_payable;
   v_delivery_commission:=v_quote.platform_commission;
 END IF;
 v_gross:=v_product+v_delivery;
 IF v_payment.amount<>v_gross THEN RAISE EXCEPTION 'Payment amount does not match product and delivery total.'; END IF;

 SELECT rate_percent,version INTO v_rate,v_config_version
 FROM public.commission_config WHERE currency=v_payment.currency FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Commission configuration missing for currency.'; END IF;
 v_split:=private.calculate_delivery_settlement_split(v_product,v_delivery,v_partner,v_rate);
 v_commission:=(v_split->>'product_commission_amount')::numeric;
 v_seller_net:=(v_split->>'seller_net_amount')::numeric;
 IF (v_split->>'gross_amount')::numeric<>v_gross THEN RAISE EXCEPTION 'Settlement split gross mismatch.'; END IF;

 IF v_payment.status='succeeded' THEN
   IF v_payment.verification_source IS DISTINCT FROM v_verification_source
      OR v_payment.provider_transaction_id IS DISTINCT FROM btrim(p_provider_transaction_id)
   THEN RAISE EXCEPTION 'Settlement verification reference conflict.'; END IF;
   SELECT * INTO v_snapshot FROM public.payment_commission_snapshots WHERE payment_id=v_payment.id;
   IF NOT FOUND THEN RAISE EXCEPTION 'Existing commission snapshot is missing.'; END IF;
   IF v_snapshot.gross_amount<>v_product THEN RAISE EXCEPTION 'Existing product commission snapshot mismatch.'; END IF;
   v_commission:=v_snapshot.commission_amount; v_seller_net:=v_snapshot.seller_net_amount;
   SELECT id,status INTO v_journal,v_journal_status FROM public.journal_entries
   WHERE source_type='payment_settlement' AND source_reference=v_payment.id::text;
   IF NOT FOUND OR v_journal_status<>'posted' THEN RAISE EXCEPTION 'Posted settlement journal is missing.'; END IF;
   SELECT COUNT(*) FILTER(WHERE transaction_type='sale_credit'),
          COUNT(*) FILTER(WHERE transaction_type='commission_debit'),
          COALESCE(SUM(amount) FILTER(WHERE transaction_type='sale_credit'),0),
          COALESCE(SUM(amount) FILTER(WHERE transaction_type='commission_debit'),0)
   INTO v_sale_count,v_commission_count,v_sale_total,v_commission_total
   FROM public.wallet_transactions WHERE payment_id=v_payment.id;
   IF v_sale_count<>1 OR v_sale_total<>v_product OR v_commission_total<>v_commission
   THEN RAISE EXCEPTION 'Existing seller wallet settlement is inconsistent.'; END IF;
   IF (v_commission>0 AND v_commission_count<>1) OR (v_commission=0 AND v_commission_count<>0)
   THEN RAISE EXCEPTION 'Existing commission transaction is inconsistent.'; END IF;
   SELECT COALESCE(SUM(debit_amount),0),COALESCE(SUM(credit_amount),0) INTO v_debit,v_credit
   FROM public.journal_lines WHERE journal_entry_id=v_journal;
   IF v_debit<>v_gross OR v_credit<>v_gross THEN RAISE EXCEPTION 'Existing journal is not balanced to gross payment.'; END IF;
   IF (SELECT COALESCE(SUM(jl.debit_amount),0) FROM public.journal_lines jl JOIN public.chart_of_accounts coa ON coa.id=jl.account_id WHERE jl.journal_entry_id=v_journal AND coa.system_key='payment_clearing')<>v_gross
      OR (SELECT COALESCE(SUM(jl.credit_amount),0) FROM public.journal_lines jl JOIN public.chart_of_accounts coa ON coa.id=jl.account_id WHERE jl.journal_entry_id=v_journal AND coa.system_key='seller_payable')<>v_seller_net
      OR (SELECT COALESCE(SUM(jl.credit_amount),0) FROM public.journal_lines jl JOIN public.chart_of_accounts coa ON coa.id=jl.account_id WHERE jl.journal_entry_id=v_journal AND coa.system_key='commission_revenue')<>v_commission
      OR (SELECT COALESCE(SUM(jl.credit_amount),0) FROM public.journal_lines jl JOIN public.chart_of_accounts coa ON coa.id=jl.account_id WHERE jl.journal_entry_id=v_journal AND coa.system_key='delivery_payable')<>(CASE WHEN v_has_delivery THEN v_partner ELSE 0 END)
      OR (SELECT COALESCE(SUM(jl.credit_amount),0) FROM public.journal_lines jl JOIN public.chart_of_accounts coa ON coa.id=jl.account_id WHERE jl.journal_entry_id=v_journal AND coa.system_key='delivery_commission_revenue')<>(CASE WHEN v_has_delivery THEN v_delivery_commission ELSE 0 END)
   THEN RAISE EXCEPTION 'Existing journal account allocation is inconsistent.'; END IF;
   IF v_has_delivery THEN
     SELECT * INTO v_ds FROM private.payment_delivery_settlement_snapshots WHERE payment_id=v_payment.id;
     IF NOT FOUND OR v_ds.checkout_delivery_quote_id<>v_quote.id
       OR v_ds.order_id<>v_order.id OR v_ds.store_id<>v_payment.store_id
       OR v_ds.partner_id<>v_quote.partner_id OR v_ds.currency<>v_payment.currency
       OR v_ds.product_subtotal<>v_product OR v_ds.delivery_charge<>v_delivery
       OR v_ds.gross_amount<>v_gross OR v_ds.product_commission_amount<>v_commission
       OR v_ds.seller_net_amount<>v_seller_net OR v_ds.partner_payable_amount<>v_partner
       OR v_ds.delivery_commission_amount<>v_delivery_commission
     THEN RAISE EXCEPTION 'Existing delivery settlement snapshot is missing or inconsistent.'; END IF;
     SELECT COUNT(*),COALESCE(SUM(amount),0) INTO v_partner_count,v_partner_total
     FROM private.delivery_partner_ledger_entries
     WHERE payment_id=v_payment.id AND entry_type='payable_credit'
       AND store_id=v_payment.store_id AND partner_id=v_quote.partner_id
       AND order_id=v_order.id AND settlement_snapshot_id=v_ds.id
       AND amount=v_partner AND currency=v_payment.currency
       AND idempotency_key='delivery_payable:'||v_payment.id::text;
     IF v_partner_count<>1 OR v_partner_total<>v_partner
       OR (SELECT COUNT(*) FROM private.delivery_partner_ledger_entries WHERE payment_id=v_payment.id)<>1
     THEN RAISE EXCEPTION 'Existing partner payable ledger is inconsistent.'; END IF;
   ELSE
     IF EXISTS(SELECT 1 FROM private.payment_delivery_settlement_snapshots WHERE payment_id=v_payment.id)
       OR EXISTS(SELECT 1 FROM private.delivery_partner_ledger_entries WHERE payment_id=v_payment.id)
     THEN RAISE EXCEPTION 'Unexpected delivery settlement records for a no-delivery payment.'; END IF;
   END IF;
   IF v_attempt.status<>'succeeded' THEN
     IF v_attempt.status NOT IN ('initiating','pending') THEN RAISE EXCEPTION 'Attempt cannot be reconciled to succeeded.'; END IF;
     UPDATE public.payment_attempts SET status='succeeded' WHERE id=v_attempt.id;
   END IF;
   RETURN jsonb_build_object('success',true,'already_settled',true,'payment_id',v_payment.id,
     'attempt_id',v_attempt.id,'gross_amount',v_gross,'product_subtotal',v_product,
     'delivery_charge',v_delivery,'commission',v_commission,'seller_net',v_seller_net,
     'partner_payable',v_partner,'delivery_commission',v_delivery_commission,'journal_entry_id',v_journal);
 END IF;

 IF v_payment.status NOT IN ('pending','processing') THEN RAISE EXCEPTION 'Payment cannot be settled from current status.'; END IF;
 IF v_attempt.status NOT IN ('initiating','pending') THEN RAISE EXCEPTION 'Payment attempt cannot be settled from current status.'; END IF;
 IF v_payment.verification_source IS NOT NULL OR v_payment.provider_transaction_id IS NOT NULL
 THEN RAISE EXCEPTION 'Payment already contains verification evidence.'; END IF;

 SELECT id INTO v_clearing FROM public.chart_of_accounts WHERE system_key='payment_clearing' AND is_active;
 SELECT id INTO v_seller FROM public.chart_of_accounts WHERE system_key='seller_payable' AND is_active;
 SELECT id INTO v_commission_account FROM public.chart_of_accounts WHERE system_key='commission_revenue' AND is_active;
 IF v_has_delivery THEN
   SELECT id INTO v_delivery_payable FROM public.chart_of_accounts WHERE system_key='delivery_payable' AND is_active;
   SELECT id INTO v_delivery_commission_account FROM public.chart_of_accounts WHERE system_key='delivery_commission_revenue' AND is_active;
 END IF;
 IF v_clearing IS NULL OR v_seller IS NULL OR v_commission_account IS NULL
   OR (v_has_delivery AND (v_delivery_payable IS NULL OR v_delivery_commission_account IS NULL))
 THEN RAISE EXCEPTION 'Required accounting accounts are unavailable.'; END IF;

 INSERT INTO public.payment_commission_snapshots(payment_id,currency,gross_amount,rate_percent,commission_amount,seller_net_amount,config_version)
 VALUES(v_payment.id,v_payment.currency,v_product,v_rate,v_commission,v_seller_net,v_config_version);

 IF v_has_delivery THEN
   INSERT INTO private.payment_delivery_settlement_snapshots(
     payment_id,order_id,store_id,checkout_delivery_quote_id,partner_id,currency,
     product_subtotal,delivery_charge,gross_amount,product_commission_rate,
     product_commission_config_version,product_commission_amount,seller_net_amount,
     partner_payable_amount,delivery_commission_amount
   ) VALUES (
     v_payment.id,v_order.id,v_payment.store_id,v_quote.id,v_quote.partner_id,v_payment.currency,
     v_product,v_delivery,v_gross,v_rate,v_config_version,v_commission,v_seller_net,v_partner,v_delivery_commission
   ) RETURNING * INTO v_ds;
 END IF;

 INSERT INTO public.journal_entries(source_type,source_reference,description,currency,idempotency_key)
 VALUES('payment_settlement',v_payment.id::text,
   CASE WHEN v_has_delivery THEN 'Verified payment and delivery settlement' ELSE 'Verified payment settlement' END,
   v_payment.currency,'payment_settlement:'||v_payment.id::text)
 RETURNING id INTO v_journal;

 INSERT INTO public.wallet_transactions(store_id,payment_id,transaction_type,amount,currency,description)
 VALUES(v_payment.store_id,v_payment.id,'sale_credit',v_product,v_payment.currency,'Verified product subtotal');
 IF v_commission>0 THEN
   INSERT INTO public.wallet_transactions(store_id,payment_id,transaction_type,amount,currency,description)
   VALUES(v_payment.store_id,v_payment.id,'commission_debit',v_commission,v_payment.currency,
     'Khan Market product commission at '||v_rate::text||'%');
 END IF;

 INSERT INTO public.journal_lines(journal_entry_id,account_id,line_number,debit_amount,credit_amount,description)
 VALUES(v_journal,v_clearing,1,v_gross,0,'Verified gross customer payment'),
       (v_journal,v_seller,2,0,v_seller_net,'Seller net product proceeds');
 IF v_commission>0 THEN
   INSERT INTO public.journal_lines(journal_entry_id,account_id,line_number,debit_amount,credit_amount,description)
   VALUES(v_journal,v_commission_account,3,0,v_commission,'Marketplace product commission');
 END IF;
 IF v_has_delivery THEN
   IF v_partner>0 THEN
     INSERT INTO private.delivery_partner_ledger_entries(
       store_id,partner_id,payment_id,order_id,settlement_snapshot_id,entry_type,amount,currency,idempotency_key,description
     ) VALUES(v_payment.store_id,v_quote.partner_id,v_payment.id,v_order.id,v_ds.id,'payable_credit',v_partner,
       v_payment.currency,'delivery_payable:'||v_payment.id::text,'Verified delivery partner payable');
     INSERT INTO public.journal_lines(journal_entry_id,account_id,line_number,debit_amount,credit_amount,description)
     VALUES(v_journal,v_delivery_payable,4,0,v_partner,'Delivery partner payable');
   END IF;
   IF v_delivery_commission>0 THEN
     INSERT INTO public.journal_lines(journal_entry_id,account_id,line_number,debit_amount,credit_amount,description)
     VALUES(v_journal,v_delivery_commission_account,5,0,v_delivery_commission,'Delivery platform commission');
   END IF;
 END IF;

 PERFORM public.post_journal_entry(v_journal);
 UPDATE public.payments SET status='succeeded',verified_at=now(),verification_source=v_verification_source,
   provider_transaction_id=btrim(p_provider_transaction_id),
   verification_metadata=p_verification_metadata||jsonb_build_object('provider_code',v_provider_code,'environment',v_deployment_environment)
 WHERE id=v_payment.id;
 UPDATE public.payment_attempts SET status='succeeded' WHERE id=v_attempt.id;

 RETURN jsonb_build_object('success',true,'already_settled',false,'payment_id',v_payment.id,
   'attempt_id',v_attempt.id,'store_id',v_payment.store_id,'gross_amount',v_gross,
   'product_subtotal',v_product,'delivery_charge',v_delivery,'commission',v_commission,
   'seller_net',v_seller_net,'partner_payable',v_partner,'delivery_commission',v_delivery_commission,
   'verification_source',v_verification_source,'journal_entry_id',v_journal);
END;
$settlement$
