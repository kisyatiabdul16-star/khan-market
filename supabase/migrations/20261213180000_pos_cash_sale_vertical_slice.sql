BEGIN;

-- POS introduces a cashier role without granting warehouse or auditor sales access.
ALTER TABLE public.store_members
    DROP CONSTRAINT IF EXISTS store_members_role_check;
ALTER TABLE public.store_members
    ADD CONSTRAINT store_members_role_check
    CHECK (role = ANY (ARRAY[
        'inventory_manager'::text,
        'warehouse_staff'::text,
        'auditor'::text,
        'cashier'::text
    ]));

INSERT INTO private.store_permission_catalog(permission_key, description, is_active)
VALUES
 ('sales.view', 'View store POS sales and receipts', TRUE),
 ('sales.create', 'Create POS cash sale drafts', TRUE),
 ('sales.complete', 'Complete POS cash sales and consume stock', TRUE),
 ('sales.cancel_draft', 'Cancel an uncompleted POS sale draft', TRUE),
 ('cash_session.view', 'View own or authorized cash sessions', TRUE),
 ('cash_session.open', 'Open a store cash drawer session', TRUE),
 ('cash_session.close', 'Close and reconcile a store cash drawer session', TRUE)
ON CONFLICT (permission_key) DO UPDATE
SET description = EXCLUDED.description, is_active = TRUE;

INSERT INTO private.store_role_permissions(role_name, permission_key)
VALUES
 ('cashier','sales.view'),
 ('cashier','sales.create'),
 ('cashier','sales.complete'),
 ('cashier','sales.cancel_draft'),
 ('cashier','cash_session.view'),
 ('cashier','cash_session.open'),
 ('cashier','cash_session.close'),
 ('inventory_manager','sales.view'),
 ('inventory_manager','sales.create'),
 ('inventory_manager','sales.complete'),
 ('inventory_manager','sales.cancel_draft'),
 ('inventory_manager','cash_session.view'),
 ('inventory_manager','cash_session.open'),
 ('inventory_manager','cash_session.close'),
 ('auditor','sales.view'),
 ('auditor','cash_session.view')
ON CONFLICT (role_name, permission_key) DO NOTHING;

ALTER TABLE public.inventory_movements
    DROP CONSTRAINT IF EXISTS inventory_movements_movement_type_check;
ALTER TABLE public.inventory_movements
    ADD CONSTRAINT inventory_movements_movement_type_check
    CHECK (movement_type = ANY (ARRAY[
      'opening'::text,'receipt'::text,'adjustment'::text,'reservation'::text,
      'reservation_release'::text,'transfer_out'::text,'transfer_in'::text,
      'block'::text,'unblock'::text,'damage'::text,'return'::text,
      'fulfillment'::text,'loss'::text,'sale'::text
    ]));

-- A drawer is scoped to one store and one inventory location.
CREATE TABLE private.cash_drawers (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
    location_id uuid NOT NULL,
    drawer_name text NOT NULL,
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    is_active boolean NOT NULL DEFAULT TRUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT cash_drawers_location_fk
      FOREIGN KEY (store_id, location_id)
      REFERENCES public.inventory_locations(store_id, id) ON DELETE RESTRICT,
    CONSTRAINT cash_drawers_name_unique UNIQUE(store_id, location_id, drawer_name, currency),
    CONSTRAINT cash_drawers_id_store_unique UNIQUE(id, store_id, location_id, currency),
    CONSTRAINT cash_drawers_name_nonempty CHECK (length(btrim(drawer_name)) BETWEEN 1 AND 80)
);

CREATE TABLE private.cash_sessions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
    drawer_id uuid NOT NULL,
    location_id uuid NOT NULL,
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    opened_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    open_request_id uuid NOT NULL,
    open_payload_hash text NOT NULL,
    opened_at timestamptz NOT NULL DEFAULT now(),
    opening_float numeric(18,2) NOT NULL CHECK (opening_float >= 0),
    status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed')),
    closed_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    closed_at timestamptz,
    closing_count numeric(18,2),
    expected_cash numeric(18,2),
    variance numeric(18,2),
    close_request_id uuid,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT cash_sessions_drawer_fk
      FOREIGN KEY (drawer_id, store_id, location_id, currency)
      REFERENCES private.cash_drawers(id, store_id, location_id, currency) ON DELETE RESTRICT,
    CONSTRAINT cash_sessions_close_state CHECK (
      (status = 'open' AND closed_by IS NULL AND closed_at IS NULL
        AND closing_count IS NULL AND expected_cash IS NULL AND variance IS NULL
        AND close_request_id IS NULL)
      OR
      (status = 'closed' AND closed_by IS NOT NULL AND closed_at IS NOT NULL
        AND closing_count IS NOT NULL AND expected_cash IS NOT NULL AND variance IS NOT NULL
        AND close_request_id IS NOT NULL)
    ),
    CONSTRAINT cash_sessions_id_store_unique UNIQUE(id, store_id, location_id, currency),
    CONSTRAINT cash_sessions_id_store_pair_unique UNIQUE(id, store_id),
    CONSTRAINT cash_sessions_open_request_unique UNIQUE(store_id, open_request_id)
);
CREATE UNIQUE INDEX cash_sessions_one_open_per_drawer
ON private.cash_sessions(drawer_id) WHERE status = 'open';
CREATE INDEX cash_sessions_store_opened_idx
ON private.cash_sessions(store_id, opened_at DESC);

CREATE TABLE private.business_sales (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
    location_id uuid NOT NULL,
    cash_session_id uuid NOT NULL,
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','completed','voided')),
    subtotal numeric(18,2) NOT NULL CHECK (subtotal >= 0),
    total_amount numeric(18,2) NOT NULL CHECK (total_amount >= 0),
    receipt_number text,
    create_request_id uuid NOT NULL,
    create_payload_hash text NOT NULL,
    complete_request_id uuid,
    completion_payload_hash text,
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT now(),
    completed_at timestamptz,
    cancel_request_id uuid,
    cancellation_reason text,
    cancelled_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    cancelled_at timestamptz,
    CONSTRAINT business_sales_session_fk
      FOREIGN KEY (cash_session_id, store_id, location_id, currency)
      REFERENCES private.cash_sessions(id, store_id, location_id, currency) ON DELETE RESTRICT,
    CONSTRAINT business_sales_create_request_unique UNIQUE(store_id, create_request_id),
    CONSTRAINT business_sales_complete_request_unique UNIQUE(store_id, complete_request_id),
    CONSTRAINT business_sales_cancel_request_unique UNIQUE(store_id, cancel_request_id),
    CONSTRAINT business_sales_receipt_unique UNIQUE(store_id, receipt_number),
    CONSTRAINT business_sales_completed_state CHECK (
      (status = 'draft' AND receipt_number IS NULL AND complete_request_id IS NULL
        AND completion_payload_hash IS NULL AND completed_at IS NULL)
      OR
      (status = 'completed' AND receipt_number IS NOT NULL AND complete_request_id IS NOT NULL
        AND completion_payload_hash IS NOT NULL AND completed_at IS NOT NULL)
      OR status = 'voided'
    ),
    CONSTRAINT business_sales_id_store_unique UNIQUE(id, store_id)
);
CREATE INDEX business_sales_store_created_idx
ON private.business_sales(store_id, created_at DESC);

CREATE TABLE private.business_sale_lines (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    sale_id uuid NOT NULL,
    store_id uuid NOT NULL,
    product_id bigint NOT NULL,
    product_name_snapshot text NOT NULL,
    quantity bigint NOT NULL CHECK (quantity > 0),
    unit_price numeric(18,2) NOT NULL CHECK (unit_price >= 0),
    line_total numeric(18,2) NOT NULL CHECK (line_total >= 0),
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT business_sale_lines_sale_fk
      FOREIGN KEY (sale_id, store_id)
      REFERENCES private.business_sales(id, store_id) ON DELETE RESTRICT,
    CONSTRAINT business_sale_lines_product_fk
      FOREIGN KEY (store_id, product_id)
      REFERENCES public.products(store_id, id) ON DELETE RESTRICT,
    CONSTRAINT business_sale_lines_sale_product_unique UNIQUE(sale_id, product_id),
    CONSTRAINT business_sale_lines_id_sale_unique UNIQUE(id, sale_id),
    CONSTRAINT business_sale_lines_total_check CHECK (line_total = round(unit_price * quantity, 2))
);

CREATE TABLE private.sale_tenders (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    sale_id uuid NOT NULL,
    store_id uuid NOT NULL,
    cash_session_id uuid NOT NULL,
    tender_type text NOT NULL DEFAULT 'cash' CHECK (tender_type = 'cash'),
    amount_received numeric(18,2) NOT NULL CHECK (amount_received >= 0),
    change_given numeric(18,2) NOT NULL CHECK (change_given >= 0),
    net_amount numeric(18,2) NOT NULL CHECK (net_amount >= 0),
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    request_id uuid NOT NULL,
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT sale_tenders_sale_fk
      FOREIGN KEY (sale_id, store_id)
      REFERENCES private.business_sales(id, store_id) ON DELETE RESTRICT,
    CONSTRAINT sale_tenders_session_fk
      FOREIGN KEY (cash_session_id, store_id)
      REFERENCES private.cash_sessions(id, store_id) ON DELETE RESTRICT,
    CONSTRAINT sale_tenders_sale_unique UNIQUE(sale_id),
    CONSTRAINT sale_tenders_request_unique UNIQUE(store_id, request_id),
    CONSTRAINT sale_tenders_arithmetic CHECK (amount_received - change_given = net_amount)
);

CREATE TABLE private.cash_session_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id uuid NOT NULL,
    cash_session_id uuid NOT NULL,
    event_type text NOT NULL CHECK (event_type IN ('opened','sale_completed','closed')),
    reference_type text,
    reference_id text,
    amount numeric(18,2),
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    payload jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT cash_session_events_session_fk
      FOREIGN KEY (cash_session_id, store_id)
      REFERENCES private.cash_sessions(id, store_id) ON DELETE RESTRICT
);
CREATE INDEX cash_session_events_session_idx
ON private.cash_session_events(cash_session_id, created_at);

CREATE TABLE private.business_sale_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    store_id uuid NOT NULL,
    sale_id uuid NOT NULL,
    event_type text NOT NULL CHECK (event_type IN ('created','completed','cancelled')),
    payload jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT business_sale_events_sale_fk
      FOREIGN KEY (sale_id, store_id)
      REFERENCES private.business_sales(id, store_id) ON DELETE RESTRICT
);
CREATE INDEX business_sale_events_sale_idx
ON private.business_sale_events(sale_id, created_at);

-- Private tables have no direct Data API access. RPCs are the only interface.
ALTER TABLE private.cash_drawers ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.cash_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.business_sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.business_sale_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.sale_tenders ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.cash_session_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.business_sale_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON private.cash_drawers, private.cash_sessions, private.business_sales,
 private.business_sale_lines, private.sale_tenders, private.cash_session_events,
 private.business_sale_events FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.reject_pos_event_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  RAISE EXCEPTION 'POS_EVENT_IS_APPEND_ONLY';
END;
$function$;
REVOKE ALL ON FUNCTION private.reject_pos_event_mutation() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER business_sale_events_append_only
BEFORE UPDATE OR DELETE ON private.business_sale_events
FOR EACH ROW EXECUTE FUNCTION private.reject_pos_event_mutation();
CREATE TRIGGER cash_session_events_append_only
BEFORE UPDATE OR DELETE ON private.cash_session_events
FOR EACH ROW EXECUTE FUNCTION private.reject_pos_event_mutation();
CREATE TRIGGER sale_tenders_append_only
BEFORE UPDATE OR DELETE ON private.sale_tenders
FOR EACH ROW EXECUTE FUNCTION private.reject_pos_event_mutation();

CREATE OR REPLACE FUNCTION public.seller_open_cash_session(
  p_store_id uuid,
  p_location_id uuid,
  p_currency text,
  p_opening_float numeric,
  p_drawer_name text,
  p_request_id uuid
)
RETURNS TABLE(cash_session_id uuid, drawer_id uuid, status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_drawer uuid;
  v_session uuid;
  v_existing private.cash_sessions%ROWTYPE;
  v_hash text;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_store_id IS NULL OR p_location_id IS NULL OR p_currency IS NULL
     OR p_opening_float IS NULL OR p_opening_float < 0
     OR p_currency !~ '^[A-Z]{3}$' OR p_request_id IS NULL
     OR p_drawer_name IS NULL OR length(btrim(p_drawer_name)) NOT BETWEEN 1 AND 80
  THEN RAISE EXCEPTION 'INVALID_CASH_SESSION_INPUT'; END IF;

  IF NOT private.store_has_permission(p_store_id,'cash_session.open') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  v_hash := md5(p_store_id::text || ':' || p_location_id::text || ':' ||
    p_currency || ':' || p_opening_float::text || ':' || btrim(p_drawer_name));
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_store_id::text || ':' || p_request_id::text,0)
  );
  SELECT * INTO v_existing FROM private.cash_sessions s
  WHERE s.store_id=p_store_id AND s.open_request_id=p_request_id;
  IF FOUND THEN
    IF v_existing.opened_by<>v_user OR v_existing.location_id<>p_location_id
       OR v_existing.currency<>p_currency OR v_existing.opening_float<>p_opening_float
       OR v_existing.open_payload_hash<>v_hash THEN
      RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD';
    END IF;
    RETURN QUERY SELECT v_existing.id,v_existing.drawer_id,v_existing.status;
    RETURN;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.inventory_locations l
    WHERE l.id=p_location_id AND l.store_id=p_store_id AND l.is_active
  ) THEN RAISE EXCEPTION 'ACTIVE_LOCATION_REQUIRED'; END IF;

  INSERT INTO private.cash_drawers(store_id,location_id,drawer_name,currency)
  VALUES(p_store_id,p_location_id,btrim(p_drawer_name),p_currency)
  ON CONFLICT(store_id,location_id,drawer_name,currency) DO NOTHING;
  SELECT d.id INTO v_drawer FROM private.cash_drawers d
  WHERE d.store_id=p_store_id AND d.location_id=p_location_id
    AND d.drawer_name=btrim(p_drawer_name) AND d.currency=p_currency
    AND d.is_active;
  IF v_drawer IS NULL THEN RAISE EXCEPTION 'CASH_DRAWER_INACTIVE'; END IF;

  IF EXISTS (SELECT 1 FROM private.cash_sessions s
             WHERE s.drawer_id=v_drawer AND s.status='open') THEN
    RAISE EXCEPTION 'CASH_DRAWER_ALREADY_OPEN';
  END IF;

  INSERT INTO private.cash_sessions(store_id,drawer_id,location_id,currency,opened_by,open_request_id,open_payload_hash,opening_float)
  VALUES(p_store_id,v_drawer,p_location_id,p_currency,v_user,p_request_id,v_hash,p_opening_float)
  RETURNING id INTO v_session;

  INSERT INTO private.cash_session_events(store_id,cash_session_id,event_type,amount,currency,payload,created_by)
  VALUES(p_store_id,v_session,'opened',p_opening_float,p_currency,
         jsonb_build_object('drawer_name',btrim(p_drawer_name)),v_user);

  RETURN QUERY SELECT v_session,v_drawer,'open'::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_create_pos_sale(
  p_cash_session_id uuid,
  p_lines jsonb,
  p_request_id uuid
)
RETURNS TABLE(sale_id uuid, status text, subtotal numeric, currency text, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_session private.cash_sessions%ROWTYPE;
  v_sale uuid;
  v_hash text;
  v_line record;
  v_product public.products%ROWTYPE;
  v_unit numeric(18,2);
  v_line_total numeric(18,2);
  v_total numeric(18,2) := 0;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_cash_session_id IS NULL OR p_request_id IS NULL OR p_lines IS NULL THEN
    RAISE EXCEPTION 'INVALID_POS_SALE_INPUT';
  END IF;
  IF jsonb_typeof(p_lines) <> 'array' THEN RAISE EXCEPTION 'POS_LINES_MUST_BE_ARRAY'; END IF;
  IF jsonb_array_length(p_lines) < 1 OR jsonb_array_length(p_lines) > 100 THEN
    RAISE EXCEPTION 'POS_LINE_COUNT_OUT_OF_RANGE';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_lines) x(value)
    WHERE jsonb_typeof(x.value) <> 'object'
       OR coalesce(jsonb_typeof(x.value->'product_id'),'null') <> 'number'
       OR coalesce(jsonb_typeof(x.value->'quantity'),'null') <> 'number'
       OR coalesce(x.value->>'product_id','') !~ '^[1-9][0-9]*

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=p_cash_session_id FOR SHARE;
  IF NOT FOUND OR v_session.opened_by<>v_user OR v_session.status<>'open' THEN
    RAISE EXCEPTION 'OWN_OPEN_CASH_SESSION_REQUIRED';
  END IF;
  IF NOT private.store_has_permission(v_session.store_id,'sales.create') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  v_hash := md5(v_session.id::text || ':' || p_lines::text);
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_session.store_id::text || ':' || p_request_id::text,0)
  );
  SELECT s.id,s.create_payload_hash INTO v_sale,v_hash
  FROM private.business_sales s
  WHERE s.store_id=v_session.store_id AND s.create_request_id=p_request_id;
  IF FOUND THEN
    IF v_hash IS DISTINCT FROM md5(v_session.id::text || ':' || p_lines::text) THEN
      RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD';
    END IF;
    RETURN QUERY SELECT s.id,s.status,s.total_amount,s.currency,TRUE
      FROM private.business_sales s WHERE s.id=v_sale;
    RETURN;
  END IF;
  v_hash := md5(v_session.id::text || ':' || p_lines::text);

  INSERT INTO private.business_sales(store_id,location_id,cash_session_id,currency,
    subtotal,total_amount,create_request_id,create_payload_hash,created_by)
  VALUES(v_session.store_id,v_session.location_id,v_session.id,v_session.currency,
    0,0,p_request_id,v_hash,v_user)
  RETURNING id INTO v_sale;

  FOR v_line IN
    SELECT (x.value->>'product_id')::bigint AS product_id,
           sum((x.value->>'quantity')::bigint)::bigint AS quantity
    FROM jsonb_array_elements(p_lines) x(value)
    GROUP BY (x.value->>'product_id')::bigint
    ORDER BY (x.value->>'product_id')::bigint
  LOOP
    IF v_line.product_id IS NULL OR v_line.quantity IS NULL OR v_line.quantity<=0 THEN
      RAISE EXCEPTION 'INVALID_POS_SALE_LINE';
    END IF;
    SELECT p.* INTO v_product
    FROM public.products p
    WHERE p.id=v_line.product_id AND p.store_id=v_session.store_id
      AND p.archived_at IS NULL
    FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ACTIVE_STORE_PRODUCT_REQUIRED'; END IF;
    IF v_product."Price" IS NULL OR v_product."Price"<0 OR v_product.currency<>v_session.currency
       OR v_product.discount_percentage<0 OR v_product.discount_percentage>100
    THEN RAISE EXCEPTION 'PRODUCT_PRICE_OR_CURRENCY_INVALID'; END IF;

    v_unit := round(v_product."Price" * (1 - v_product.discount_percentage/100),2);
    v_line_total := round(v_unit * v_line.quantity,2);
    INSERT INTO private.business_sale_lines(sale_id,store_id,product_id,
      product_name_snapshot,quantity,unit_price,line_total,currency)
    VALUES(v_sale,v_session.store_id,v_product.id,coalesce(v_product."Name",'Product'),
      v_line.quantity,v_unit,v_line_total,v_session.currency);
    v_total := v_total + v_line_total;
  END LOOP;

  UPDATE private.business_sales s SET subtotal=v_total,total_amount=v_total
  WHERE s.id=v_sale;
  INSERT INTO private.business_sale_events(store_id,sale_id,event_type,payload,created_by)
  VALUES(v_session.store_id,v_sale,'created',
    jsonb_build_object('line_count',(SELECT count(*) FROM private.business_sale_lines l WHERE l.sale_id=v_sale),
                       'total',v_total,'currency',v_session.currency),v_user);

  RETURN QUERY SELECT v_sale,'draft'::text,v_total,v_session.currency,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_complete_pos_cash_sale(
  p_sale_id uuid,
  p_cash_received numeric,
  p_request_id uuid
)
RETURNS TABLE(sale_id uuid, receipt_number text, total_amount numeric,
  change_given numeric, currency text, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_sale private.business_sales%ROWTYPE;
  v_session private.cash_sessions%ROWTYPE;
  v_hash text;
  v_change numeric(18,2);
  v_balance public.inventory_balances%ROWTYPE;
  v_qty bigint;
  v_product bigint;
  v_request uuid;
  v_receipt text;
  v_line record;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_sale_id IS NULL OR p_request_id IS NULL OR p_cash_received IS NULL
     OR p_cash_received<0 OR p_cash_received<>round(p_cash_received,2)
  THEN RAISE EXCEPTION 'INVALID_POS_COMPLETION_INPUT'; END IF;

  SELECT * INTO v_sale FROM private.business_sales s WHERE s.id=p_sale_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'POS_SALE_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_sale.store_id,'sales.complete') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;
  v_hash := md5(v_sale.id::text || ':' || p_cash_received::text);
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_sale.store_id::text || ':' || p_request_id::text,0)
  );

  IF v_sale.status='completed' THEN
    IF v_sale.complete_request_id<>p_request_id
       OR v_sale.completion_payload_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'POS_SALE_ALREADY_COMPLETED_OR_IDEMPOTENCY_MISMATCH';
    END IF;
    RETURN QUERY SELECT v_sale.id,v_sale.receipt_number,v_sale.total_amount,
      (SELECT t.change_given FROM private.sale_tenders t WHERE t.sale_id=v_sale.id),
      v_sale.currency,TRUE;
    RETURN;
  END IF;
  IF v_sale.status<>'draft' THEN RAISE EXCEPTION 'POS_SALE_NOT_COMPLETABLE'; END IF;

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=v_sale.cash_session_id FOR UPDATE;
  IF NOT FOUND OR v_session.status<>'open' OR v_session.opened_by<>v_user
     OR v_session.store_id<>v_sale.store_id OR v_session.location_id<>v_sale.location_id
     OR v_session.currency<>v_sale.currency
  THEN RAISE EXCEPTION 'OWN_OPEN_CASH_SESSION_REQUIRED'; END IF;
  IF p_cash_received<v_sale.total_amount THEN RAISE EXCEPTION 'INSUFFICIENT_CASH_RECEIVED'; END IF;
  v_change := p_cash_received-v_sale.total_amount;

  -- Lock stock rows in stable product order to prevent deadlocks and overselling.
  FOR v_line IN
    SELECT l.product_id,sum(l.quantity)::bigint AS quantity
    FROM private.business_sale_lines l
    WHERE l.sale_id=v_sale.id
    GROUP BY l.product_id
    ORDER BY l.product_id
  LOOP
    SELECT * INTO v_balance
    FROM public.inventory_balances b
    WHERE b.store_id=v_sale.store_id AND b.location_id=v_sale.location_id
      AND b.product_id=v_line.product_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVENTORY_BALANCE_NOT_INITIALIZED'; END IF;
    IF v_balance.available_units IS NULL OR v_balance.available_units<v_line.quantity
       OR v_balance.on_hand_units<v_line.quantity
    THEN RAISE EXCEPTION 'INSUFFICIENT_AVAILABLE_STOCK'; END IF;

    UPDATE public.inventory_balances
    SET on_hand_units=on_hand_units-v_line.quantity,updated_at=pg_catalog.now()
    WHERE id=v_balance.id;

    v_request := md5(v_sale.id::text || ':' || v_line.product_id::text)::uuid;
    INSERT INTO public.inventory_movements(
      store_id,location_id,product_id,movement_type,
      on_hand_delta,reserved_delta,blocked_delta,
      on_hand_before,on_hand_after,reserved_before,reserved_after,
      blocked_before,blocked_after,request_id,reference_type,reference_id,
      description,created_by
    )
    VALUES(
      v_sale.store_id,v_sale.location_id,v_line.product_id,'sale',
      -v_line.quantity,0,0,
      v_balance.on_hand_units,v_balance.on_hand_units-v_line.quantity,
      v_balance.reserved_units,v_balance.reserved_units,
      v_balance.blocked_units,v_balance.blocked_units,
      v_request,'business_sale',v_sale.id::text,
      'POS cash sale ' || v_sale.id::text,v_user
    );
  END LOOP;

  v_receipt := 'KM-POS-' || to_char(pg_catalog.now() AT TIME ZONE 'UTC','YYYYMMDD') || '-' ||
    upper(substr(replace(v_sale.id::text,'-',''),1,12));

  INSERT INTO private.sale_tenders(sale_id,store_id,cash_session_id,
    amount_received,change_given,net_amount,currency,request_id,created_by)
  VALUES(v_sale.id,v_sale.store_id,v_sale.cash_session_id,
    p_cash_received,v_change,v_sale.total_amount,v_sale.currency,p_request_id,v_user);

  INSERT INTO private.cash_session_events(store_id,cash_session_id,event_type,
    reference_type,reference_id,amount,currency,payload,created_by)
  VALUES(v_sale.store_id,v_sale.cash_session_id,'sale_completed',
    'business_sale',v_sale.id::text,v_sale.total_amount,v_sale.currency,
    jsonb_build_object('cash_received',p_cash_received,'change_given',v_change),v_user);

  UPDATE private.business_sales SET status='completed',receipt_number=v_receipt,
    complete_request_id=p_request_id,completion_payload_hash=v_hash,completed_at=pg_catalog.now()
  WHERE id=v_sale.id;

  INSERT INTO private.business_sale_events(store_id,sale_id,event_type,payload,created_by)
  VALUES(v_sale.store_id,v_sale.id,'completed',
    jsonb_build_object('receipt_number',v_receipt,'total',v_sale.total_amount,
      'cash_received',p_cash_received,'change_given',v_change,'currency',v_sale.currency),v_user);

  RETURN QUERY SELECT v_sale.id,v_receipt,v_sale.total_amount,v_change,v_sale.currency,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_cancel_pos_sale_draft(
  p_sale_id uuid, p_request_id uuid, p_reason text
)
RETURNS TABLE(sale_id uuid, status text, replayed boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_sale private.business_sales%ROWTYPE;
  v_owner uuid;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_sale_id IS NULL OR p_request_id IS NULL OR p_reason IS NULL
     OR length(btrim(p_reason)) NOT BETWEEN 1 AND 300
  THEN RAISE EXCEPTION 'INVALID_POS_CANCELLATION_INPUT'; END IF;
  SELECT * INTO v_sale FROM private.business_sales s WHERE s.id=p_sale_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'POS_SALE_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_sale.store_id,'sales.cancel_draft') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;
  SELECT s.owner_id INTO v_owner FROM public.stores s WHERE s.id=v_sale.store_id;
  IF v_sale.created_by<>v_user AND v_owner<>v_user THEN
    RAISE EXCEPTION 'ONLY_CREATOR_OR_STORE_OWNER_CAN_CANCEL_DRAFT';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_sale.store_id::text || ':' || p_request_id::text,0)
  );
  IF v_sale.status='voided' THEN
    IF v_sale.cancel_request_id<>p_request_id OR v_sale.cancellation_reason<>btrim(p_reason)
    THEN RAISE EXCEPTION 'POS_DRAFT_ALREADY_CANCELLED_OR_IDEMPOTENCY_MISMATCH'; END IF;
    RETURN QUERY SELECT v_sale.id,'voided'::text,TRUE;
    RETURN;
  END IF;
  IF v_sale.status<>'draft' THEN RAISE EXCEPTION 'ONLY_DRAFT_SALES_CAN_BE_CANCELLED'; END IF;
  UPDATE private.business_sales SET status='voided',cancel_request_id=p_request_id,
    cancellation_reason=btrim(p_reason),cancelled_by=v_user,cancelled_at=pg_catalog.now()
  WHERE id=v_sale.id;
  INSERT INTO private.business_sale_events(store_id,sale_id,event_type,payload,created_by)
  VALUES(v_sale.store_id,v_sale.id,'cancelled',jsonb_build_object('reason',btrim(p_reason)),v_user);
  RETURN QUERY SELECT v_sale.id,'voided'::text,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_close_cash_session(
  p_cash_session_id uuid,
  p_closing_count numeric,
  p_request_id uuid
)
RETURNS TABLE(cash_session_id uuid, expected_cash numeric, closing_count numeric, variance numeric, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_session private.cash_sessions%ROWTYPE;
  v_expected numeric(18,2);
  v_variance numeric(18,2);
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_cash_session_id IS NULL OR p_request_id IS NULL OR p_closing_count IS NULL
     OR p_closing_count<0 OR p_closing_count<>round(p_closing_count,2)
  THEN RAISE EXCEPTION 'INVALID_CASH_SESSION_CLOSE_INPUT'; END IF;

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=p_cash_session_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'CASH_SESSION_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_session.store_id,'cash_session.close') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  IF v_session.status='closed' THEN
    IF v_session.closed_by<>v_user OR v_session.close_request_id<>p_request_id
       OR v_session.closing_count<>p_closing_count THEN
      RAISE EXCEPTION 'CASH_SESSION_ALREADY_CLOSED_OR_IDEMPOTENCY_MISMATCH';
    END IF;
    RETURN QUERY SELECT v_session.id,v_session.expected_cash,v_session.closing_count,v_session.variance,TRUE;
    RETURN;
  END IF;
  IF v_session.opened_by<>v_user THEN RAISE EXCEPTION 'OWN_CASH_SESSION_REQUIRED'; END IF;
  IF EXISTS (SELECT 1 FROM private.business_sales s WHERE s.cash_session_id=v_session.id AND s.status='draft') THEN
    RAISE EXCEPTION 'OPEN_DRAFT_SALES_PREVENT_SESSION_CLOSE';
  END IF;

  SELECT v_session.opening_float + coalesce(sum(t.net_amount),0)
  INTO v_expected
  FROM private.cash_sessions s
  LEFT JOIN private.sale_tenders t ON t.cash_session_id=s.id
  WHERE s.id=v_session.id
  GROUP BY s.opening_float;

  v_variance := p_closing_count-v_expected;
  UPDATE private.cash_sessions SET status='closed',closed_by=v_user,closed_at=pg_catalog.now(),
    closing_count=p_closing_count,expected_cash=v_expected,variance=v_variance,
    close_request_id=p_request_id
  WHERE id=v_session.id;

  INSERT INTO private.cash_session_events(store_id,cash_session_id,event_type,
    amount,currency,payload,created_by)
  VALUES(v_session.store_id,v_session.id,'closed',p_closing_count,v_session.currency,
    jsonb_build_object('expected_cash',v_expected,'variance',v_variance),v_user);

  RETURN QUERY SELECT v_session.id,v_expected,p_closing_count,v_variance,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_get_pos_receipt(p_sale_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_store uuid;
  v_result jsonb;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  SELECT s.store_id INTO v_store FROM private.business_sales s WHERE s.id=p_sale_id;
  IF v_store IS NULL OR NOT private.store_has_permission(v_store,'sales.view') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;
  SELECT jsonb_build_object(
    'sale_id',s.id,'receipt_number',s.receipt_number,'status',s.status,
    'currency',s.currency,'subtotal',s.subtotal,'total_amount',s.total_amount,
    'created_at',s.created_at,'completed_at',s.completed_at,
    'lines',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'product_name',l.product_name_snapshot,'quantity',l.quantity,
      'unit_price',l.unit_price,'line_total',l.line_total,'currency',l.currency
    ) ORDER BY l.created_at,l.id) FROM private.business_sale_lines l WHERE l.sale_id=s.id),'[]'::jsonb),
    'tender', (SELECT jsonb_build_object('type',t.tender_type,'amount_received',t.amount_received,
      'change_given',t.change_given,'net_amount',t.net_amount,'currency',t.currency)
      FROM private.sale_tenders t WHERE t.sale_id=s.id)
  ) INTO v_result
  FROM private.business_sales s WHERE s.id=p_sale_id AND s.status='completed';
  IF v_result IS NULL THEN RAISE EXCEPTION 'COMPLETED_POS_RECEIPT_NOT_FOUND'; END IF;
  RETURN v_result;
END;
$function$;

-- Function ACL: authenticated users can call commands; each function checks its own permission.
REVOKE ALL ON FUNCTION public.seller_open_cash_session(uuid,uuid,text,numeric,text,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_create_pos_sale(uuid,jsonb,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_complete_pos_cash_sale(uuid,numeric,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_cancel_pos_sale_draft(uuid,uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_close_cash_session(uuid,numeric,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_get_pos_receipt(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_open_cash_session(uuid,uuid,text,numeric,text,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_create_pos_sale(uuid,jsonb,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_complete_pos_cash_sale(uuid,numeric,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_cancel_pos_sale_draft(uuid,uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_close_cash_session(uuid,numeric,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_get_pos_receipt(uuid) TO authenticated;

COMMIT;

       OR coalesce(x.value->>'quantity','') !~ '^[1-9][0-9]*

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=p_cash_session_id FOR SHARE;
  IF NOT FOUND OR v_session.opened_by<>v_user OR v_session.status<>'open' THEN
    RAISE EXCEPTION 'OWN_OPEN_CASH_SESSION_REQUIRED';
  END IF;
  IF NOT private.store_has_permission(v_session.store_id,'sales.create') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  v_hash := md5(v_session.id::text || ':' || p_lines::text);
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_session.store_id::text || ':' || p_request_id::text,0)
  );
  SELECT s.id,s.create_payload_hash INTO v_sale,v_hash
  FROM private.business_sales s
  WHERE s.store_id=v_session.store_id AND s.create_request_id=p_request_id;
  IF FOUND THEN
    IF v_hash IS DISTINCT FROM md5(v_session.id::text || ':' || p_lines::text) THEN
      RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD';
    END IF;
    RETURN QUERY SELECT s.id,s.status,s.total_amount,s.currency,TRUE
      FROM private.business_sales s WHERE s.id=v_sale;
    RETURN;
  END IF;
  v_hash := md5(v_session.id::text || ':' || p_lines::text);

  INSERT INTO private.business_sales(store_id,location_id,cash_session_id,currency,
    subtotal,total_amount,create_request_id,create_payload_hash,created_by)
  VALUES(v_session.store_id,v_session.location_id,v_session.id,v_session.currency,
    0,0,p_request_id,v_hash,v_user)
  RETURNING id INTO v_sale;

  FOR v_line IN
    SELECT (x.value->>'product_id')::bigint AS product_id,
           sum((x.value->>'quantity')::bigint)::bigint AS quantity
    FROM jsonb_array_elements(p_lines) x(value)
    GROUP BY (x.value->>'product_id')::bigint
    ORDER BY (x.value->>'product_id')::bigint
  LOOP
    IF v_line.product_id IS NULL OR v_line.quantity IS NULL OR v_line.quantity<=0 THEN
      RAISE EXCEPTION 'INVALID_POS_SALE_LINE';
    END IF;
    SELECT p.* INTO v_product
    FROM public.products p
    WHERE p.id=v_line.product_id AND p.store_id=v_session.store_id
      AND p.archived_at IS NULL
    FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ACTIVE_STORE_PRODUCT_REQUIRED'; END IF;
    IF v_product."Price" IS NULL OR v_product."Price"<0 OR v_product.currency<>v_session.currency
       OR v_product.discount_percentage<0 OR v_product.discount_percentage>100
    THEN RAISE EXCEPTION 'PRODUCT_PRICE_OR_CURRENCY_INVALID'; END IF;

    v_unit := round(v_product."Price" * (1 - v_product.discount_percentage/100),2);
    v_line_total := round(v_unit * v_line.quantity,2);
    INSERT INTO private.business_sale_lines(sale_id,store_id,product_id,
      product_name_snapshot,quantity,unit_price,line_total,currency)
    VALUES(v_sale,v_session.store_id,v_product.id,coalesce(v_product."Name",'Product'),
      v_line.quantity,v_unit,v_line_total,v_session.currency);
    v_total := v_total + v_line_total;
  END LOOP;

  UPDATE private.business_sales s SET subtotal=v_total,total_amount=v_total
  WHERE s.id=v_sale;
  INSERT INTO private.business_sale_events(store_id,sale_id,event_type,payload,created_by)
  VALUES(v_session.store_id,v_sale,'created',
    jsonb_build_object('line_count',(SELECT count(*) FROM private.business_sale_lines l WHERE l.sale_id=v_sale),
                       'total',v_total,'currency',v_session.currency),v_user);

  RETURN QUERY SELECT v_sale,'draft'::text,v_total,v_session.currency,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_complete_pos_cash_sale(
  p_sale_id uuid,
  p_cash_received numeric,
  p_request_id uuid
)
RETURNS TABLE(sale_id uuid, receipt_number text, total_amount numeric,
  change_given numeric, currency text, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_sale private.business_sales%ROWTYPE;
  v_session private.cash_sessions%ROWTYPE;
  v_hash text;
  v_change numeric(18,2);
  v_balance public.inventory_balances%ROWTYPE;
  v_qty bigint;
  v_product bigint;
  v_request uuid;
  v_receipt text;
  v_line record;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_sale_id IS NULL OR p_request_id IS NULL OR p_cash_received IS NULL
     OR p_cash_received<0 OR p_cash_received<>round(p_cash_received,2)
  THEN RAISE EXCEPTION 'INVALID_POS_COMPLETION_INPUT'; END IF;

  SELECT * INTO v_sale FROM private.business_sales s WHERE s.id=p_sale_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'POS_SALE_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_sale.store_id,'sales.complete') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;
  v_hash := md5(v_sale.id::text || ':' || p_cash_received::text);
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_sale.store_id::text || ':' || p_request_id::text,0)
  );

  IF v_sale.status='completed' THEN
    IF v_sale.complete_request_id<>p_request_id
       OR v_sale.completion_payload_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'POS_SALE_ALREADY_COMPLETED_OR_IDEMPOTENCY_MISMATCH';
    END IF;
    RETURN QUERY SELECT v_sale.id,v_sale.receipt_number,v_sale.total_amount,
      (SELECT t.change_given FROM private.sale_tenders t WHERE t.sale_id=v_sale.id),
      v_sale.currency,TRUE;
    RETURN;
  END IF;
  IF v_sale.status<>'draft' THEN RAISE EXCEPTION 'POS_SALE_NOT_COMPLETABLE'; END IF;

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=v_sale.cash_session_id FOR UPDATE;
  IF NOT FOUND OR v_session.status<>'open' OR v_session.opened_by<>v_user
     OR v_session.store_id<>v_sale.store_id OR v_session.location_id<>v_sale.location_id
     OR v_session.currency<>v_sale.currency
  THEN RAISE EXCEPTION 'OWN_OPEN_CASH_SESSION_REQUIRED'; END IF;
  IF p_cash_received<v_sale.total_amount THEN RAISE EXCEPTION 'INSUFFICIENT_CASH_RECEIVED'; END IF;
  v_change := p_cash_received-v_sale.total_amount;

  -- Lock stock rows in stable product order to prevent deadlocks and overselling.
  FOR v_line IN
    SELECT l.product_id,sum(l.quantity)::bigint AS quantity
    FROM private.business_sale_lines l
    WHERE l.sale_id=v_sale.id
    GROUP BY l.product_id
    ORDER BY l.product_id
  LOOP
    SELECT * INTO v_balance
    FROM public.inventory_balances b
    WHERE b.store_id=v_sale.store_id AND b.location_id=v_sale.location_id
      AND b.product_id=v_line.product_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVENTORY_BALANCE_NOT_INITIALIZED'; END IF;
    IF v_balance.available_units IS NULL OR v_balance.available_units<v_line.quantity
       OR v_balance.on_hand_units<v_line.quantity
    THEN RAISE EXCEPTION 'INSUFFICIENT_AVAILABLE_STOCK'; END IF;

    UPDATE public.inventory_balances
    SET on_hand_units=on_hand_units-v_line.quantity,updated_at=pg_catalog.now()
    WHERE id=v_balance.id;

    v_request := md5(v_sale.id::text || ':' || v_line.product_id::text)::uuid;
    INSERT INTO public.inventory_movements(
      store_id,location_id,product_id,movement_type,
      on_hand_delta,reserved_delta,blocked_delta,
      on_hand_before,on_hand_after,reserved_before,reserved_after,
      blocked_before,blocked_after,request_id,reference_type,reference_id,
      description,created_by
    )
    VALUES(
      v_sale.store_id,v_sale.location_id,v_line.product_id,'sale',
      -v_line.quantity,0,0,
      v_balance.on_hand_units,v_balance.on_hand_units-v_line.quantity,
      v_balance.reserved_units,v_balance.reserved_units,
      v_balance.blocked_units,v_balance.blocked_units,
      v_request,'business_sale',v_sale.id::text,
      'POS cash sale ' || v_sale.id::text,v_user
    );
  END LOOP;

  v_receipt := 'KM-POS-' || to_char(pg_catalog.now() AT TIME ZONE 'UTC','YYYYMMDD') || '-' ||
    upper(substr(replace(v_sale.id::text,'-',''),1,8));

  INSERT INTO private.sale_tenders(sale_id,store_id,cash_session_id,
    amount_received,change_given,net_amount,currency,request_id,created_by)
  VALUES(v_sale.id,v_sale.store_id,v_sale.cash_session_id,
    p_cash_received,v_change,v_sale.total_amount,v_sale.currency,p_request_id,v_user);

  INSERT INTO private.cash_session_events(store_id,cash_session_id,event_type,
    reference_type,reference_id,amount,currency,payload,created_by)
  VALUES(v_sale.store_id,v_sale.cash_session_id,'sale_completed',
    'business_sale',v_sale.id::text,v_sale.total_amount,v_sale.currency,
    jsonb_build_object('cash_received',p_cash_received,'change_given',v_change),v_user);

  UPDATE private.business_sales SET status='completed',receipt_number=v_receipt,
    complete_request_id=p_request_id,completion_payload_hash=v_hash,completed_at=pg_catalog.now()
  WHERE id=v_sale.id;

  INSERT INTO private.business_sale_events(store_id,sale_id,event_type,payload,created_by)
  VALUES(v_sale.store_id,v_sale.id,'completed',
    jsonb_build_object('receipt_number',v_receipt,'total',v_sale.total_amount,
      'cash_received',p_cash_received,'change_given',v_change,'currency',v_sale.currency),v_user);

  RETURN QUERY SELECT v_sale.id,v_receipt,v_sale.total_amount,v_change,v_sale.currency,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_close_cash_session(
  p_cash_session_id uuid,
  p_closing_count numeric,
  p_request_id uuid
)
RETURNS TABLE(cash_session_id uuid, expected_cash numeric, closing_count numeric, variance numeric, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_session private.cash_sessions%ROWTYPE;
  v_expected numeric(18,2);
  v_variance numeric(18,2);
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_cash_session_id IS NULL OR p_request_id IS NULL OR p_closing_count IS NULL
     OR p_closing_count<0 OR p_closing_count<>round(p_closing_count,2)
  THEN RAISE EXCEPTION 'INVALID_CASH_SESSION_CLOSE_INPUT'; END IF;

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=p_cash_session_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'CASH_SESSION_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_session.store_id,'cash_session.close') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  IF v_session.status='closed' THEN
    IF v_session.closed_by<>v_user OR v_session.close_request_id<>p_request_id
       OR v_session.closing_count<>p_closing_count THEN
      RAISE EXCEPTION 'CASH_SESSION_ALREADY_CLOSED_OR_IDEMPOTENCY_MISMATCH';
    END IF;
    RETURN QUERY SELECT v_session.id,v_session.expected_cash,v_session.closing_count,v_session.variance,TRUE;
    RETURN;
  END IF;
  IF v_session.opened_by<>v_user THEN RAISE EXCEPTION 'OWN_CASH_SESSION_REQUIRED'; END IF;
  IF EXISTS (SELECT 1 FROM private.business_sales s WHERE s.cash_session_id=v_session.id AND s.status='draft') THEN
    RAISE EXCEPTION 'OPEN_DRAFT_SALES_PREVENT_SESSION_CLOSE';
  END IF;

  SELECT v_session.opening_float + coalesce(sum(t.net_amount),0)
  INTO v_expected
  FROM private.cash_sessions s
  LEFT JOIN private.sale_tenders t ON t.cash_session_id=s.id
  WHERE s.id=v_session.id
  GROUP BY s.opening_float;

  v_variance := p_closing_count-v_expected;
  UPDATE private.cash_sessions SET status='closed',closed_by=v_user,closed_at=pg_catalog.now(),
    closing_count=p_closing_count,expected_cash=v_expected,variance=v_variance,
    close_request_id=p_request_id
  WHERE id=v_session.id;

  INSERT INTO private.cash_session_events(store_id,cash_session_id,event_type,
    amount,currency,payload,created_by)
  VALUES(v_session.store_id,v_session.id,'closed',p_closing_count,v_session.currency,
    jsonb_build_object('expected_cash',v_expected,'variance',v_variance),v_user);

  RETURN QUERY SELECT v_session.id,v_expected,p_closing_count,v_variance,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_get_pos_receipt(p_sale_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_store uuid;
  v_result jsonb;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  SELECT s.store_id INTO v_store FROM private.business_sales s WHERE s.id=p_sale_id;
  IF v_store IS NULL OR NOT private.store_has_permission(v_store,'sales.view') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;
  SELECT jsonb_build_object(
    'sale_id',s.id,'receipt_number',s.receipt_number,'status',s.status,
    'currency',s.currency,'subtotal',s.subtotal,'total_amount',s.total_amount,
    'created_at',s.created_at,'completed_at',s.completed_at,
    'lines',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'product_name',l.product_name_snapshot,'quantity',l.quantity,
      'unit_price',l.unit_price,'line_total',l.line_total,'currency',l.currency
    ) ORDER BY l.created_at,l.id) FROM private.business_sale_lines l WHERE l.sale_id=s.id),'[]'::jsonb),
    'tender', (SELECT jsonb_build_object('type',t.tender_type,'amount_received',t.amount_received,
      'change_given',t.change_given,'net_amount',t.net_amount,'currency',t.currency)
      FROM private.sale_tenders t WHERE t.sale_id=s.id)
  ) INTO v_result
  FROM private.business_sales s WHERE s.id=p_sale_id AND s.status='completed';
  IF v_result IS NULL THEN RAISE EXCEPTION 'COMPLETED_POS_RECEIPT_NOT_FOUND'; END IF;
  RETURN v_result;
END;
$function$;

-- Function ACL: authenticated users can call commands; each function checks its own permission.
REVOKE ALL ON FUNCTION public.seller_open_cash_session(uuid,uuid,text,numeric,text,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_create_pos_sale(uuid,jsonb,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_complete_pos_cash_sale(uuid,numeric,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_close_cash_session(uuid,numeric,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_get_pos_receipt(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_open_cash_session(uuid,uuid,text,numeric,text,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_create_pos_sale(uuid,jsonb,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_complete_pos_cash_sale(uuid,numeric,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_close_cash_session(uuid,numeric,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_get_pos_receipt(uuid) TO authenticated;

COMMIT;

  ) THEN RAISE EXCEPTION 'INVALID_POS_SALE_LINE'; END IF;

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=p_cash_session_id FOR SHARE;
  IF NOT FOUND OR v_session.opened_by<>v_user OR v_session.status<>'open' THEN
    RAISE EXCEPTION 'OWN_OPEN_CASH_SESSION_REQUIRED';
  END IF;
  IF NOT private.store_has_permission(v_session.store_id,'sales.create') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  v_hash := md5(v_session.id::text || ':' || p_lines::text);
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_session.store_id::text || ':' || p_request_id::text,0)
  );
  SELECT s.id,s.create_payload_hash INTO v_sale,v_hash
  FROM private.business_sales s
  WHERE s.store_id=v_session.store_id AND s.create_request_id=p_request_id;
  IF FOUND THEN
    IF v_hash IS DISTINCT FROM md5(v_session.id::text || ':' || p_lines::text) THEN
      RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED_WITH_DIFFERENT_PAYLOAD';
    END IF;
    RETURN QUERY SELECT s.id,s.status,s.total_amount,s.currency,TRUE
      FROM private.business_sales s WHERE s.id=v_sale;
    RETURN;
  END IF;
  v_hash := md5(v_session.id::text || ':' || p_lines::text);

  INSERT INTO private.business_sales(store_id,location_id,cash_session_id,currency,
    subtotal,total_amount,create_request_id,create_payload_hash,created_by)
  VALUES(v_session.store_id,v_session.location_id,v_session.id,v_session.currency,
    0,0,p_request_id,v_hash,v_user)
  RETURNING id INTO v_sale;

  FOR v_line IN
    SELECT (x.value->>'product_id')::bigint AS product_id,
           sum((x.value->>'quantity')::bigint)::bigint AS quantity
    FROM jsonb_array_elements(p_lines) x(value)
    GROUP BY (x.value->>'product_id')::bigint
    ORDER BY (x.value->>'product_id')::bigint
  LOOP
    IF v_line.product_id IS NULL OR v_line.quantity IS NULL OR v_line.quantity<=0 THEN
      RAISE EXCEPTION 'INVALID_POS_SALE_LINE';
    END IF;
    SELECT p.* INTO v_product
    FROM public.products p
    WHERE p.id=v_line.product_id AND p.store_id=v_session.store_id
      AND p.archived_at IS NULL
    FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ACTIVE_STORE_PRODUCT_REQUIRED'; END IF;
    IF v_product."Price" IS NULL OR v_product."Price"<0 OR v_product.currency<>v_session.currency
       OR v_product.discount_percentage<0 OR v_product.discount_percentage>100
    THEN RAISE EXCEPTION 'PRODUCT_PRICE_OR_CURRENCY_INVALID'; END IF;

    v_unit := round(v_product."Price" * (1 - v_product.discount_percentage/100),2);
    v_line_total := round(v_unit * v_line.quantity,2);
    INSERT INTO private.business_sale_lines(sale_id,store_id,product_id,
      product_name_snapshot,quantity,unit_price,line_total,currency)
    VALUES(v_sale,v_session.store_id,v_product.id,coalesce(v_product."Name",'Product'),
      v_line.quantity,v_unit,v_line_total,v_session.currency);
    v_total := v_total + v_line_total;
  END LOOP;

  UPDATE private.business_sales s SET subtotal=v_total,total_amount=v_total
  WHERE s.id=v_sale;
  INSERT INTO private.business_sale_events(store_id,sale_id,event_type,payload,created_by)
  VALUES(v_session.store_id,v_sale,'created',
    jsonb_build_object('line_count',(SELECT count(*) FROM private.business_sale_lines l WHERE l.sale_id=v_sale),
                       'total',v_total,'currency',v_session.currency),v_user);

  RETURN QUERY SELECT v_sale,'draft'::text,v_total,v_session.currency,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_complete_pos_cash_sale(
  p_sale_id uuid,
  p_cash_received numeric,
  p_request_id uuid
)
RETURNS TABLE(sale_id uuid, receipt_number text, total_amount numeric,
  change_given numeric, currency text, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_sale private.business_sales%ROWTYPE;
  v_session private.cash_sessions%ROWTYPE;
  v_hash text;
  v_change numeric(18,2);
  v_balance public.inventory_balances%ROWTYPE;
  v_qty bigint;
  v_product bigint;
  v_request uuid;
  v_receipt text;
  v_line record;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_sale_id IS NULL OR p_request_id IS NULL OR p_cash_received IS NULL
     OR p_cash_received<0 OR p_cash_received<>round(p_cash_received,2)
  THEN RAISE EXCEPTION 'INVALID_POS_COMPLETION_INPUT'; END IF;

  SELECT * INTO v_sale FROM private.business_sales s WHERE s.id=p_sale_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'POS_SALE_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_sale.store_id,'sales.complete') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;
  v_hash := md5(v_sale.id::text || ':' || p_cash_received::text);
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_sale.store_id::text || ':' || p_request_id::text,0)
  );

  IF v_sale.status='completed' THEN
    IF v_sale.complete_request_id<>p_request_id
       OR v_sale.completion_payload_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'POS_SALE_ALREADY_COMPLETED_OR_IDEMPOTENCY_MISMATCH';
    END IF;
    RETURN QUERY SELECT v_sale.id,v_sale.receipt_number,v_sale.total_amount,
      (SELECT t.change_given FROM private.sale_tenders t WHERE t.sale_id=v_sale.id),
      v_sale.currency,TRUE;
    RETURN;
  END IF;
  IF v_sale.status<>'draft' THEN RAISE EXCEPTION 'POS_SALE_NOT_COMPLETABLE'; END IF;

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=v_sale.cash_session_id FOR UPDATE;
  IF NOT FOUND OR v_session.status<>'open' OR v_session.opened_by<>v_user
     OR v_session.store_id<>v_sale.store_id OR v_session.location_id<>v_sale.location_id
     OR v_session.currency<>v_sale.currency
  THEN RAISE EXCEPTION 'OWN_OPEN_CASH_SESSION_REQUIRED'; END IF;
  IF p_cash_received<v_sale.total_amount THEN RAISE EXCEPTION 'INSUFFICIENT_CASH_RECEIVED'; END IF;
  v_change := p_cash_received-v_sale.total_amount;

  -- Lock stock rows in stable product order to prevent deadlocks and overselling.
  FOR v_line IN
    SELECT l.product_id,sum(l.quantity)::bigint AS quantity
    FROM private.business_sale_lines l
    WHERE l.sale_id=v_sale.id
    GROUP BY l.product_id
    ORDER BY l.product_id
  LOOP
    SELECT * INTO v_balance
    FROM public.inventory_balances b
    WHERE b.store_id=v_sale.store_id AND b.location_id=v_sale.location_id
      AND b.product_id=v_line.product_id
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVENTORY_BALANCE_NOT_INITIALIZED'; END IF;
    IF v_balance.available_units IS NULL OR v_balance.available_units<v_line.quantity
       OR v_balance.on_hand_units<v_line.quantity
    THEN RAISE EXCEPTION 'INSUFFICIENT_AVAILABLE_STOCK'; END IF;

    UPDATE public.inventory_balances
    SET on_hand_units=on_hand_units-v_line.quantity,updated_at=pg_catalog.now()
    WHERE id=v_balance.id;

    v_request := md5(v_sale.id::text || ':' || v_line.product_id::text)::uuid;
    INSERT INTO public.inventory_movements(
      store_id,location_id,product_id,movement_type,
      on_hand_delta,reserved_delta,blocked_delta,
      on_hand_before,on_hand_after,reserved_before,reserved_after,
      blocked_before,blocked_after,request_id,reference_type,reference_id,
      description,created_by
    )
    VALUES(
      v_sale.store_id,v_sale.location_id,v_line.product_id,'sale',
      -v_line.quantity,0,0,
      v_balance.on_hand_units,v_balance.on_hand_units-v_line.quantity,
      v_balance.reserved_units,v_balance.reserved_units,
      v_balance.blocked_units,v_balance.blocked_units,
      v_request,'business_sale',v_sale.id::text,
      'POS cash sale ' || v_sale.id::text,v_user
    );
  END LOOP;

  v_receipt := 'KM-POS-' || to_char(pg_catalog.now() AT TIME ZONE 'UTC','YYYYMMDD') || '-' ||
    upper(substr(replace(v_sale.id::text,'-',''),1,8));

  INSERT INTO private.sale_tenders(sale_id,store_id,cash_session_id,
    amount_received,change_given,net_amount,currency,request_id,created_by)
  VALUES(v_sale.id,v_sale.store_id,v_sale.cash_session_id,
    p_cash_received,v_change,v_sale.total_amount,v_sale.currency,p_request_id,v_user);

  INSERT INTO private.cash_session_events(store_id,cash_session_id,event_type,
    reference_type,reference_id,amount,currency,payload,created_by)
  VALUES(v_sale.store_id,v_sale.cash_session_id,'sale_completed',
    'business_sale',v_sale.id::text,v_sale.total_amount,v_sale.currency,
    jsonb_build_object('cash_received',p_cash_received,'change_given',v_change),v_user);

  UPDATE private.business_sales SET status='completed',receipt_number=v_receipt,
    complete_request_id=p_request_id,completion_payload_hash=v_hash,completed_at=pg_catalog.now()
  WHERE id=v_sale.id;

  INSERT INTO private.business_sale_events(store_id,sale_id,event_type,payload,created_by)
  VALUES(v_sale.store_id,v_sale.id,'completed',
    jsonb_build_object('receipt_number',v_receipt,'total',v_sale.total_amount,
      'cash_received',p_cash_received,'change_given',v_change,'currency',v_sale.currency),v_user);

  RETURN QUERY SELECT v_sale.id,v_receipt,v_sale.total_amount,v_change,v_sale.currency,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_close_cash_session(
  p_cash_session_id uuid,
  p_closing_count numeric,
  p_request_id uuid
)
RETURNS TABLE(cash_session_id uuid, expected_cash numeric, closing_count numeric, variance numeric, replayed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_session private.cash_sessions%ROWTYPE;
  v_expected numeric(18,2);
  v_variance numeric(18,2);
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  IF p_cash_session_id IS NULL OR p_request_id IS NULL OR p_closing_count IS NULL
     OR p_closing_count<0 OR p_closing_count<>round(p_closing_count,2)
  THEN RAISE EXCEPTION 'INVALID_CASH_SESSION_CLOSE_INPUT'; END IF;

  SELECT * INTO v_session FROM private.cash_sessions s
  WHERE s.id=p_cash_session_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'CASH_SESSION_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_session.store_id,'cash_session.close') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;

  IF v_session.status='closed' THEN
    IF v_session.closed_by<>v_user OR v_session.close_request_id<>p_request_id
       OR v_session.closing_count<>p_closing_count THEN
      RAISE EXCEPTION 'CASH_SESSION_ALREADY_CLOSED_OR_IDEMPOTENCY_MISMATCH';
    END IF;
    RETURN QUERY SELECT v_session.id,v_session.expected_cash,v_session.closing_count,v_session.variance,TRUE;
    RETURN;
  END IF;
  IF v_session.opened_by<>v_user THEN RAISE EXCEPTION 'OWN_CASH_SESSION_REQUIRED'; END IF;
  IF EXISTS (SELECT 1 FROM private.business_sales s WHERE s.cash_session_id=v_session.id AND s.status='draft') THEN
    RAISE EXCEPTION 'OPEN_DRAFT_SALES_PREVENT_SESSION_CLOSE';
  END IF;

  SELECT v_session.opening_float + coalesce(sum(t.net_amount),0)
  INTO v_expected
  FROM private.cash_sessions s
  LEFT JOIN private.sale_tenders t ON t.cash_session_id=s.id
  WHERE s.id=v_session.id
  GROUP BY s.opening_float;

  v_variance := p_closing_count-v_expected;
  UPDATE private.cash_sessions SET status='closed',closed_by=v_user,closed_at=pg_catalog.now(),
    closing_count=p_closing_count,expected_cash=v_expected,variance=v_variance,
    close_request_id=p_request_id
  WHERE id=v_session.id;

  INSERT INTO private.cash_session_events(store_id,cash_session_id,event_type,
    amount,currency,payload,created_by)
  VALUES(v_session.store_id,v_session.id,'closed',p_closing_count,v_session.currency,
    jsonb_build_object('expected_cash',v_expected,'variance',v_variance),v_user);

  RETURN QUERY SELECT v_session.id,v_expected,p_closing_count,v_variance,FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.seller_get_pos_receipt(p_sale_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_store uuid;
  v_result jsonb;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED'; END IF;
  SELECT s.store_id INTO v_store FROM private.business_sales s WHERE s.id=p_sale_id;
  IF v_store IS NULL OR NOT private.store_has_permission(v_store,'sales.view') THEN
    RAISE EXCEPTION 'STORE_ACCESS_DENIED';
  END IF;
  SELECT jsonb_build_object(
    'sale_id',s.id,'receipt_number',s.receipt_number,'status',s.status,
    'currency',s.currency,'subtotal',s.subtotal,'total_amount',s.total_amount,
    'created_at',s.created_at,'completed_at',s.completed_at,
    'lines',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'product_name',l.product_name_snapshot,'quantity',l.quantity,
      'unit_price',l.unit_price,'line_total',l.line_total,'currency',l.currency
    ) ORDER BY l.created_at,l.id) FROM private.business_sale_lines l WHERE l.sale_id=s.id),'[]'::jsonb),
    'tender', (SELECT jsonb_build_object('type',t.tender_type,'amount_received',t.amount_received,
      'change_given',t.change_given,'net_amount',t.net_amount,'currency',t.currency)
      FROM private.sale_tenders t WHERE t.sale_id=s.id)
  ) INTO v_result
  FROM private.business_sales s WHERE s.id=p_sale_id AND s.status='completed';
  IF v_result IS NULL THEN RAISE EXCEPTION 'COMPLETED_POS_RECEIPT_NOT_FOUND'; END IF;
  RETURN v_result;
END;
$function$;

-- Function ACL: authenticated users can call commands; each function checks its own permission.
REVOKE ALL ON FUNCTION public.seller_open_cash_session(uuid,uuid,text,numeric,text,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_create_pos_sale(uuid,jsonb,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_complete_pos_cash_sale(uuid,numeric,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_close_cash_session(uuid,numeric,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.seller_get_pos_receipt(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_open_cash_session(uuid,uuid,text,numeric,text,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_create_pos_sale(uuid,jsonb,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_complete_pos_cash_sale(uuid,numeric,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_close_cash_session(uuid,numeric,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.seller_get_pos_receipt(uuid) TO authenticated;

COMMIT;
