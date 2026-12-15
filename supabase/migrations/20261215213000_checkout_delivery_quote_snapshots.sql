-- Checkout-level delivery quote snapshot. This is intentionally separate from
-- execution snapshots because an order exists before a delivery record does.
CREATE TABLE private.order_checkout_delivery_quotes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id bigint NOT NULL UNIQUE REFERENCES public.orders(id) ON DELETE RESTRICT,
  store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
  customer_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  pricing_rule_id uuid NOT NULL,
  pricing_rule_version integer NOT NULL CHECK (pricing_rule_version > 0),
  rule_name text NOT NULL,
  partner_id uuid NOT NULL,
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  customer_charge numeric(14,2) NOT NULL CHECK (customer_charge >= 0),
  partner_payable numeric(14,2) NOT NULL CHECK (partner_payable >= 0),
  platform_commission numeric(14,2) NOT NULL CHECK (platform_commission >= 0),
  request_id uuid NOT NULL,
  payload_hash text NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT order_checkout_delivery_quote_balanced
    CHECK (customer_charge = partner_payable + platform_commission),
  CONSTRAINT order_checkout_delivery_quote_rule_fk
    FOREIGN KEY (pricing_rule_id, store_id)
    REFERENCES private.delivery_pricing_rules(id, store_id) ON DELETE RESTRICT,
  CONSTRAINT order_checkout_delivery_quote_partner_fk
    FOREIGN KEY (partner_id, store_id)
    REFERENCES private.store_delivery_partners(id, store_id) ON DELETE RESTRICT,
  CONSTRAINT order_checkout_delivery_quote_request_unique
    UNIQUE (store_id, request_id)
);

CREATE INDEX order_checkout_delivery_quotes_customer_order_idx
  ON private.order_checkout_delivery_quotes(customer_id, order_id, created_at DESC);

ALTER TABLE private.order_checkout_delivery_quotes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.order_checkout_delivery_quotes FROM PUBLIC, anon, authenticated;
GRANT ALL ON private.order_checkout_delivery_quotes TO service_role;

CREATE OR REPLACE FUNCTION private.prevent_order_checkout_delivery_quote_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'ORDER_CHECKOUT_DELIVERY_QUOTES_APPEND_ONLY';
END;
$$;

CREATE TRIGGER order_checkout_delivery_quotes_append_only
BEFORE UPDATE OR DELETE ON private.order_checkout_delivery_quotes
FOR EACH ROW EXECUTE FUNCTION private.prevent_order_checkout_delivery_quote_mutation();

CREATE OR REPLACE FUNCTION public.customer_get_order_delivery_options(p_order_id bigint)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_options jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id AND customer_id = auth.uid()
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND_OR_NOT_OWNED' USING ERRCODE = '42501';
  END IF;

  IF v_order.status <> 'pending' THEN
    RAISE EXCEPTION 'ORDER_NOT_ELIGIBLE_FOR_DELIVERY_QUOTE';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'rule_id', r.id,
    'rule_name', r.rule_name,
    'rule_version', r.version,
    'partner_id', r.partner_id,
    'partner_name', p.display_name,
    'currency', r.currency,
    'customer_charge', r.customer_charge,
    'partner_payable', r.partner_payable,
    'platform_commission', r.platform_commission
  ) ORDER BY r.customer_charge, r.rule_name), '[]'::jsonb)
  INTO v_options
  FROM private.delivery_pricing_rules r
  JOIN private.store_delivery_partners p
    ON p.id = r.partner_id AND p.store_id = r.store_id
  WHERE r.store_id = v_order.store_id
    AND r.currency = v_order.currency
    AND r.is_active = true
    AND p.is_active = true;

  RETURN jsonb_build_object(
    'order_id', v_order.id,
    'store_id', v_order.store_id,
    'currency', v_order.currency,
    'options', v_options
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.customer_quote_order_delivery(
  p_order_id bigint,
  p_rule_id uuid,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_rule private.delivery_pricing_rules%ROWTYPE;
  v_partner private.store_delivery_partners%ROWTYPE;
  v_existing private.order_checkout_delivery_quotes%ROWTYPE;
  v_hash text;
  v_quote_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '42501';
  END IF;
  IF p_order_id IS NULL OR p_rule_id IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'ORDER_RULE_AND_REQUEST_ID_REQUIRED' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id AND customer_id = auth.uid()
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND_OR_NOT_OWNED' USING ERRCODE = '42501';
  END IF;
  IF v_order.status <> 'pending' THEN
    RAISE EXCEPTION 'ORDER_NOT_ELIGIBLE_FOR_DELIVERY_QUOTE';
  END IF;

  SELECT * INTO v_rule
  FROM private.delivery_pricing_rules
  WHERE id = p_rule_id AND store_id = v_order.store_id
    AND is_active = true
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'DELIVERY_PRICING_RULE_NOT_AVAILABLE';
  END IF;
  IF v_rule.currency <> v_order.currency THEN
    RAISE EXCEPTION 'DELIVERY_CURRENCY_MISMATCH';
  END IF;

  SELECT * INTO v_partner
  FROM private.store_delivery_partners
  WHERE id = v_rule.partner_id AND store_id = v_order.store_id
    AND is_active = true
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'DELIVERY_PARTNER_NOT_AVAILABLE';
  END IF;

  v_hash := md5(jsonb_build_object(
    'order_id', v_order.id,
    'rule_id', v_rule.id,
    'rule_version', v_rule.version,
    'customer_charge', v_rule.customer_charge,
    'partner_payable', v_rule.partner_payable,
    'platform_commission', v_rule.platform_commission
  )::text);

  SELECT * INTO v_existing
  FROM private.order_checkout_delivery_quotes
  WHERE order_id = v_order.id
  FOR UPDATE;

  IF FOUND THEN
    IF v_existing.request_id = p_request_id
       AND v_existing.pricing_rule_id = p_rule_id
       AND v_existing.payload_hash = v_hash THEN
      RETURN jsonb_build_object(
        'success', true, 'already_quoted', true,
        'quote_id', v_existing.id, 'order_id', v_existing.order_id,
        'currency', v_existing.currency,
        'customer_charge', v_existing.customer_charge,
        'partner_payable', v_existing.partner_payable,
        'platform_commission', v_existing.platform_commission
      );
    END IF;
    RAISE EXCEPTION 'ORDER_DELIVERY_QUOTE_ALREADY_LOCKED';
  END IF;

  INSERT INTO private.order_checkout_delivery_quotes(
    order_id, store_id, customer_id, pricing_rule_id,
    pricing_rule_version, rule_name, partner_id, currency,
    customer_charge, partner_payable, platform_commission,
    request_id, payload_hash, created_by
  ) VALUES (
    v_order.id, v_order.store_id, v_order.customer_id, v_rule.id,
    v_rule.version, v_rule.rule_name, v_rule.partner_id, v_rule.currency,
    v_rule.customer_charge, v_rule.partner_payable, v_rule.platform_commission,
    p_request_id, v_hash, auth.uid()
  ) RETURNING id INTO v_quote_id;

  RETURN jsonb_build_object(
    'success', true, 'already_quoted', false,
    'quote_id', v_quote_id, 'order_id', v_order.id,
    'currency', v_rule.currency,
    'customer_charge', v_rule.customer_charge,
    'partner_payable', v_rule.partner_payable,
    'platform_commission', v_rule.platform_commission
  );
END;
$$;

REVOKE ALL ON FUNCTION public.customer_get_order_delivery_options(bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.customer_quote_order_delivery(bigint, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.customer_get_order_delivery_options(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.customer_quote_order_delivery(bigint, uuid, uuid) TO authenticated;
