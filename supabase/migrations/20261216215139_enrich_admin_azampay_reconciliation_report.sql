-- Reconstructed from the deployed Supabase function definition and ACL.
-- Original migration source was absent from the repository.
-- This restores the applied migration timestamp for clean-history reproducibility.

CREATE OR REPLACE FUNCTION public.admin_get_azampay_reconciliation_report()
RETURNS TABLE(
  issue_type text,
  exception_id uuid,
  attempt_id uuid,
  payment_id uuid,
  external_reference text,
  attempt_status text,
  payment_status text,
  callback_status text,
  verification_status text,
  provider_transaction_id text,
  error_message text,
  waiting_duration interval,
  detected_at timestamp with time zone
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.admins a WHERE a.user_id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT
    'STALE_ATTEMPT'::text,
    s.attempt_id,
    s.attempt_id,
    s.payment_id,
    s.provider_reference,
    s.attempt_status,
    p.status::text,
    NULL::text,
    NULL::text,
    NULL::text,
    NULL::text,
    s.waiting_duration,
    s.created_at + interval '5 minutes'
  FROM public.azampay_stale_payment_attempts s
  LEFT JOIN public.payments p ON p.id = s.payment_id

  UNION ALL

  SELECT
    'CALLBACK_REVIEW'::text,
    e.id,
    NULL::uuid,
    e.payment_id,
    e.external_reference,
    NULL::text,
    NULL::text,
    e.processing_status,
    e.verification_status,
    e.provider_transaction_id,
    e.error_message,
    NULL::interval,
    e.received_at
  FROM public.azampay_callback_review_queue e

  ORDER BY 13 DESC NULLS LAST;
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_get_azampay_reconciliation_report() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_get_azampay_reconciliation_report() TO authenticated, service_role;
