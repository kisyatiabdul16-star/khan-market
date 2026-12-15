CREATE OR REPLACE FUNCTION public.payment_order_delivery_quote_guard(p_order_id bigint)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_quote private.order_checkout_delivery_quotes%ROWTYPE;
BEGIN
  IF COALESCE(auth.role(), '') <> 'service_role' THEN
    RAISE EXCEPTION 'SERVICE_ROLE_REQUIRED' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_quote
  FROM private.order_checkout_delivery_quotes
  WHERE order_id = p_order_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('has_delivery_quote', false);
  END IF;
  RETURN jsonb_build_object(
    'has_delivery_quote', true,
    'quote_id', v_quote.id,
    'currency', v_quote.currency,
    'customer_charge', v_quote.customer_charge
  );
END;
$$;
REVOKE ALL ON FUNCTION public.payment_order_delivery_quote_guard(bigint) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.payment_order_delivery_quote_guard(bigint) TO service_role;

CREATE OR REPLACE FUNCTION private.guard_checkout_delivery_quote_payment_attempt()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.payment_attempts pa
    WHERE pa.order_id = NEW.order_id
      AND pa.status IN ('created','initiating','pending','succeeded')
  ) THEN
    RAISE EXCEPTION 'PAYMENT_ATTEMPT_ALREADY_EXISTS';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER order_checkout_delivery_quote_payment_guard
BEFORE INSERT ON private.order_checkout_delivery_quotes
FOR EACH ROW EXECUTE FUNCTION private.guard_checkout_delivery_quote_payment_attempt();