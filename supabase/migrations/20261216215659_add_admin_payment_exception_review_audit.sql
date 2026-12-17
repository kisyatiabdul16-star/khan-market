-- Reconstructed from the deployed Supabase function definitions and ACL.
-- Original migration source was absent from the repository.
-- This restores the applied migration timestamp for clean-history reproducibility.

CREATE OR REPLACE FUNCTION public.admin_record_payment_exception_review(
  p_issue_type text,
  p_exception_id uuid,
  p_notes text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_target_table text;
  v_log_id uuid;
BEGIN
  IF v_actor IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.admins a WHERE a.user_id = v_actor
  ) THEN
    RAISE EXCEPTION 'Not authorized' USING ERRCODE = '42501';
  END IF;

  IF p_exception_id IS NULL OR p_notes IS NULL
     OR char_length(btrim(p_notes)) < 10
     OR char_length(btrim(p_notes)) > 2000 THEN
    RAISE EXCEPTION 'A review note between 10 and 2000 characters is required'
      USING ERRCODE = '22023';
  END IF;

  IF p_issue_type = 'STALE_ATTEMPT' THEN
    v_target_table := 'payment_attempts';
    IF NOT EXISTS (
      SELECT 1 FROM public.azampay_stale_payment_attempts s
      WHERE s.attempt_id = p_exception_id
    ) THEN
      RAISE EXCEPTION 'Payment exception is no longer in the review queue'
        USING ERRCODE = 'P0002';
    END IF;
  ELSIF p_issue_type = 'CALLBACK_REVIEW' THEN
    v_target_table := 'azampay_callback_events';
    IF NOT EXISTS (
      SELECT 1 FROM public.azampay_callback_review_queue e
      WHERE e.id = p_exception_id
    ) THEN
      RAISE EXCEPTION 'Callback exception is no longer in the review queue'
        USING ERRCODE = 'P0002';
    END IF;
  ELSE
    RAISE EXCEPTION 'Unsupported payment exception type'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.financial_audit_logs(
    actor_id, action, target_table, target_id, details
  )
  VALUES (
    v_actor,
    'PAYMENT_EXCEPTION_REVIEW_NOTE_ADDED',
    v_target_table,
    p_exception_id,
    jsonb_build_object('issue_type', p_issue_type, 'notes', btrim(p_notes))
  )
  RETURNING id INTO v_log_id;

  RETURN v_log_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_list_payment_exception_reviews(
  p_limit integer DEFAULT 100
)
RETURNS TABLE(
  id uuid,
  actor_id uuid,
  target_table text,
  target_id uuid,
  details jsonb,
  created_at timestamp with time zone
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
  SELECT l.id, l.actor_id, l.target_table, l.target_id, l.details, l.created_at
  FROM public.financial_audit_logs l
  WHERE l.action = 'PAYMENT_EXCEPTION_REVIEW_NOTE_ADDED'
    AND l.target_table IN ('payment_attempts', 'azampay_callback_events')
  ORDER BY l.created_at DESC
  LIMIT LEAST(GREATEST(COALESCE(p_limit, 100), 1), 200);
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_record_payment_exception_review(text, uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.admin_list_payment_exception_reviews(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_record_payment_exception_review(text, uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_list_payment_exception_reviews(integer) TO authenticated, service_role;
