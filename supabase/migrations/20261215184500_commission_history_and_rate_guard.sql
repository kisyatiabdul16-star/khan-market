-- Keep seller proceeds strictly positive and expose bounded audit history to admins only.
ALTER TABLE public.commission_config
  DROP CONSTRAINT IF EXISTS commission_config_rate_percent_check;
ALTER TABLE public.commission_config
  ADD CONSTRAINT commission_config_rate_percent_check
  CHECK (rate_percent >= 0 AND rate_percent < 100);

CREATE OR REPLACE FUNCTION public.admin_set_commission_rate(p_currency text,p_rate_percent numeric,p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_currency text := upper(btrim(p_currency)); v_old public.commission_config%ROWTYPE; v_new_version bigint;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.admins a WHERE a.user_id=auth.uid()) THEN
  RAISE EXCEPTION 'Not authorized' USING ERRCODE='42501';
 END IF;
 IF v_currency IS NULL OR v_currency !~ '^[A-Z]{3}$' OR p_rate_percent IS NULL
    OR p_rate_percent<0 OR p_rate_percent>=100 OR (p_reason IS NOT NULL AND length(btrim(p_reason))>500) THEN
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

CREATE OR REPLACE FUNCTION public.admin_get_commission_history(p_currency text DEFAULT 'TZS',p_limit integer DEFAULT 25)
RETURNS TABLE(
 id uuid,currency text,old_rate_percent numeric,new_rate_percent numeric,
 old_version bigint,new_version bigint,changed_by uuid,changed_at timestamptz,reason text
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.admins a WHERE a.user_id=auth.uid()) THEN
  RAISE EXCEPTION 'Not authorized' USING ERRCODE='42501';
 END IF;
 IF p_currency IS NULL OR upper(btrim(p_currency)) !~ '^[A-Z]{3}$'
    OR p_limit IS NULL OR p_limit<1 OR p_limit>100 THEN
  RAISE EXCEPTION 'Invalid commission history query';
 END IF;
 RETURN QUERY
 SELECT h.id,h.currency,h.old_rate_percent::numeric,h.new_rate_percent::numeric,
        h.old_version,h.new_version,h.changed_by,h.changed_at,h.reason
 FROM public.commission_config_history h
 WHERE h.currency=upper(btrim(p_currency))
 ORDER BY h.changed_at DESC,h.id DESC
 LIMIT p_limit;
END;
$function$;
REVOKE ALL ON FUNCTION public.admin_get_commission_history(text,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_get_commission_history(text,integer) TO authenticated;
