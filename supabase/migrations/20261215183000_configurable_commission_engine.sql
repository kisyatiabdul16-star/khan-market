-- Configurable commission engine with immutable per-payment calculation snapshots.
-- TZS remains at the existing 5% rate until an administrator changes it.
CREATE TABLE IF NOT EXISTS public.commission_config (
  currency text PRIMARY KEY CHECK (currency ~ '^[A-Z]{3}$'),
  rate_percent numeric(7,4) NOT NULL CHECK (rate_percent >= 0 AND rate_percent <= 100),
  version bigint NOT NULL DEFAULT 1 CHECK (version > 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid NULL REFERENCES auth.users(id)
);
CREATE TABLE IF NOT EXISTS public.commission_config_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  old_rate_percent numeric(7,4),
  new_rate_percent numeric(7,4) NOT NULL CHECK (new_rate_percent >= 0 AND new_rate_percent <= 100),
  old_version bigint,
  new_version bigint NOT NULL,
  changed_by uuid NOT NULL REFERENCES auth.users(id),
  changed_at timestamptz NOT NULL DEFAULT now(),
  reason text NULL CHECK (reason IS NULL OR length(reason) <= 500)
);
CREATE TABLE IF NOT EXISTS public.payment_commission_snapshots (
  payment_id uuid PRIMARY KEY REFERENCES public.payments(id),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  gross_amount numeric(14,2) NOT NULL CHECK (gross_amount > 0),
  rate_percent numeric(7,4) NOT NULL CHECK (rate_percent >= 0 AND rate_percent <= 100),
  commission_amount numeric(14,2) NOT NULL CHECK (commission_amount >= 0),
  seller_net_amount numeric(14,2) NOT NULL CHECK (seller_net_amount >= 0),
  config_version bigint NOT NULL CHECK (config_version > 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (gross_amount = commission_amount + seller_net_amount)
);
INSERT INTO public.commission_config(currency, rate_percent)
VALUES ('TZS', 5.0000) ON CONFLICT (currency) DO NOTHING;
ALTER TABLE public.commission_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commission_config_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_commission_snapshots ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.commission_config FROM anon, authenticated;
REVOKE ALL ON public.commission_config_history FROM anon, authenticated;
REVOKE ALL ON public.payment_commission_snapshots FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.commission_config TO service_role;
GRANT SELECT, INSERT ON public.commission_config_history TO service_role;
GRANT SELECT, INSERT ON public.payment_commission_snapshots TO service_role;

CREATE OR REPLACE FUNCTION public.admin_set_commission_rate(p_currency text,p_rate_percent numeric,p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_currency text := upper(btrim(p_currency)); v_old public.commission_config%ROWTYPE; v_new_version bigint;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.admins a WHERE a.user_id=auth.uid()) THEN
  RAISE EXCEPTION 'Not authorized' USING ERRCODE='42501';
 END IF;
 IF v_currency IS NULL OR v_currency !~ '^[A-Z]{3}$' OR p_rate_percent IS NULL
    OR p_rate_percent<0 OR p_rate_percent>100 OR (p_reason IS NOT NULL AND length(btrim(p_reason))>500) THEN
  RAISE EXCEPTION 'Invalid commission configuration';
 END IF;
 SELECT * INTO v_old FROM public.commission_config WHERE currency=v_currency FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Commission currency is not configured'; END IF;
 IF v_old.rate_percent=p_rate_percent THEN
  RETURN jsonb_build_object('success',true,'changed',false,'currency',v_currency,'rate_percent',v_old.rate_percent,'version',v_old.version);
 END IF;
 v_new_version:=v_old.version+1;
 UPDATE public.commission_config SET rate_percent=p_rate_percent,version=v_new_version,updated_at=now(),updated_by=auth.uid()
 WHERE currency=v_currency;
 INSERT INTO public.commission_config_history(currency,old_rate_percent,new_rate_percent,old_version,new_version,changed_by,reason)
 VALUES(v_currency,v_old.rate_percent,p_rate_percent,v_old.version,v_new_version,auth.uid(),NULLIF(btrim(p_reason),''));
 RETURN jsonb_build_object('success',true,'changed',true,'currency',v_currency,'old_rate_percent',v_old.rate_percent,'rate_percent',p_rate_percent,'version',v_new_version);
END;
$function$;
REVOKE ALL ON FUNCTION public.admin_set_commission_rate(text,numeric,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_set_commission_rate(text,numeric,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_get_commission_config()
RETURNS TABLE(currency text,rate_percent numeric,version bigint,updated_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.admins a WHERE a.user_id=auth.uid()) THEN
  RAISE EXCEPTION 'Not authorized' USING ERRCODE='42501';
 END IF;
 RETURN QUERY SELECT c.currency,c.rate_percent::numeric,c.version,c.updated_at FROM public.commission_config c ORDER BY c.currency;
END;
$function$;
REVOKE ALL ON FUNCTION public.admin_get_commission_config() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_get_commission_config() TO authenticated;

-- Transform the existing settlement function in place so all existing validation,
-- locking, journal posting and wallet idempotency checks remain intact.
DO $migration$
DECLARE v_def text;
BEGIN
 SELECT pg_get_functiondef('public.settle_verified_payment_v2(uuid,uuid,text,jsonb)'::regprocedure) INTO v_def;
 IF position('payment_commission_snapshots' in v_def)>0 THEN RAISE NOTICE 'Already migrated'; RETURN; END IF;
 v_def:=replace(v_def,'    v_commission numeric(12,2);','    v_commission numeric(12,2);' || chr(10) || '    v_commission_rate numeric(7,4);' || chr(10) || '    v_commission_version bigint;' || chr(10) || '    v_snapshot public.payment_commission_snapshots%ROWTYPE;');
 v_def:=replace(v_def,'v_commission := ROUND(v_payment.amount * 0.05, 2);',
 'SELECT rate_percent,version INTO v_commission_rate,v_commission_version FROM public.commission_config WHERE currency=v_payment.currency FOR SHARE;' || chr(10) ||
 '    IF NOT FOUND THEN RAISE EXCEPTION ''Commission configuration missing for currency.''; END IF;' || chr(10) ||
 '    v_commission := ROUND(v_payment.amount * v_commission_rate / 100, 2);');
 v_def:=replace(v_def,'IF v_payment.status = ''succeeded'' THEN',
 'IF v_payment.status = ''succeeded'' THEN' || chr(10) ||
 '        SELECT * INTO v_snapshot FROM public.payment_commission_snapshots WHERE payment_id=v_payment.id;' || chr(10) ||
 '        IF NOT FOUND THEN RAISE EXCEPTION ''Existing commission snapshot is missing.''; END IF;' || chr(10) ||
 '        v_commission := v_snapshot.commission_amount;' || chr(10) ||
 '        v_seller_net := v_snapshot.seller_net_amount;');
 v_def:=replace(v_def,'-- 11. Create unique settlement journal.',
 '-- Persist immutable commission calculation.' || chr(10) ||
 '    INSERT INTO public.payment_commission_snapshots(payment_id,currency,gross_amount,rate_percent,commission_amount,seller_net_amount,config_version)' || chr(10) ||
 '    VALUES(v_payment.id,v_payment.currency,v_payment.amount,v_commission_rate,v_commission,v_seller_net,v_commission_version);' || chr(10) ||
 '    -- 11. Create unique settlement journal.');
 v_def:=replace(v_def,'''Khan Market 5% commission''','''Khan Market commission at '' || v_commission_rate::text || ''%''');
 IF position('v_commission_rate numeric(7,4)' in v_def)=0
    OR position('Existing commission snapshot is missing' in v_def)=0
    OR position('Persist immutable commission calculation' in v_def)=0 THEN
  RAISE EXCEPTION 'Settlement transformation validation failed';
 END IF;
 EXECUTE v_def;
END;
$migration$;
