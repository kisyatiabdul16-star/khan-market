-- DRAFT ONLY — SELLER FIFO COST LAYERS + DISPATCH ISSUE SUBLEDGER PROTOTYPE
-- This prototype posts warehouse-issued carrying value to inventory-in-transit.
-- It does NOT recognize COGS: item-level carrier/customer control-transfer evidence is still required.
-- NOT a production migration. No live Supabase changes have been made.

BEGIN;

CREATE TABLE private.seller_accounting_profiles (
  store_id uuid PRIMARY KEY REFERENCES public.stores(id) ON DELETE RESTRICT,
  functional_currency text NOT NULL CHECK (functional_currency ~ '^[A-Z]{3}$'),
  minor_unit_precision smallint NOT NULL CHECK (minor_unit_precision BETWEEN 0 AND 4),
  valuation_method text NOT NULL DEFAULT 'FIFO' CHECK (valuation_method = 'FIFO'),
  inventory_ownership_mode text NOT NULL DEFAULT 'seller_owned_only'
    CHECK (inventory_ownership_mode = 'seller_owned_only'),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','active','suspended')),
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE private.seller_ledger_accounts (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
  semantic_key text NOT NULL,
  account_code text NOT NULL,
  account_name text NOT NULL,
  account_type text NOT NULL CHECK (account_type IN ('asset','liability','equity','revenue','contra_revenue','expense')),
  normal_balance text NOT NULL CHECK (normal_balance IN ('debit','credit')),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (store_id, id),
  UNIQUE (store_id, semantic_key),
  UNIQUE (store_id, account_code),
  CHECK (pg_catalog.length(pg_catalog.btrim(semantic_key)) > 0),
  CHECK (pg_catalog.length(pg_catalog.btrim(account_code)) > 0)
);

CREATE TABLE private.seller_journal_entries (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
  source_type text NOT NULL CHECK (source_type IN ('receipt','dispatch_issue','cogs','return','adjustment','reversal')),
  source_id uuid NOT NULL,
  idempotency_key uuid NOT NULL,
  payload_hash text NOT NULL CHECK (payload_hash ~ '^[0-9a-f]{32}$'),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','posted','void')),
  total_debits numeric(24,6) NOT NULL DEFAULT 0 CHECK (total_debits>=0),
  total_credits numeric(24,6) NOT NULL DEFAULT 0 CHECK (total_credits>=0),
  description text NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  posted_at timestamptz,
  reversal_of uuid,
  UNIQUE (store_id, id),
  UNIQUE (store_id, idempotency_key),
  UNIQUE (store_id, source_type, source_id),
  FOREIGN KEY (store_id, reversal_of)
    REFERENCES private.seller_journal_entries(store_id, id) ON DELETE RESTRICT,
  CHECK (status<>'posted' OR (total_debits>0 AND total_debits=total_credits AND posted_at IS NOT NULL))
);

CREATE TABLE private.seller_journal_lines (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL,
  journal_entry_id uuid NOT NULL,
  account_id uuid NOT NULL,
  line_number integer NOT NULL CHECK (line_number > 0),
  debit_amount numeric(24,6) NOT NULL DEFAULT 0 CHECK (debit_amount >= 0),
  credit_amount numeric(24,6) NOT NULL DEFAULT 0 CHECK (credit_amount >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  account_code_snapshot text NOT NULL,
  account_name_snapshot text NOT NULL,
  semantic_key_snapshot text NOT NULL,
  description text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (store_id, journal_entry_id)
    REFERENCES private.seller_journal_entries(store_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id, account_id)
    REFERENCES private.seller_ledger_accounts(store_id, id) ON DELETE RESTRICT,
  UNIQUE (journal_entry_id, line_number),
  CHECK (
    (debit_amount > 0 AND credit_amount = 0)
    OR (credit_amount > 0 AND debit_amount = 0)
  )
);

CREATE TABLE private.inventory_cost_layers (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
  location_id uuid NOT NULL,
  product_id bigint NOT NULL,
  source_receipt_id uuid NOT NULL,
  source_receipt_item_id uuid NOT NULL,
  layer_kind text NOT NULL CHECK (layer_kind IN ('saleable','damaged')),
  quantity_received bigint NOT NULL CHECK (quantity_received > 0),
  original_value numeric(24,6) NOT NULL CHECK (original_value >= 0),
  unit_cost numeric(24,8) NOT NULL CHECK (unit_cost >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  purchase_currency text NOT NULL CHECK (purchase_currency ~ '^[A-Z]{3}$'),
  purchase_unit_price numeric(24,8) NOT NULL CHECK (purchase_unit_price >= 0),
  fx_rate numeric(24,12) NOT NULL CHECK (fx_rate > 0),
  fx_source text NOT NULL,
  fx_captured_at timestamptz NOT NULL,
  landed_cost_allocated numeric(24,6) NOT NULL DEFAULT 0 CHECK (landed_cost_allocated >= 0),
  landed_cost_allocation_method text NOT NULL
    CHECK (landed_cost_allocation_method IN ('none','direct','quantity','value')),
  valuation_policy_version text NOT NULL,
  received_at timestamptz NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (store_id,id),
  UNIQUE (store_id,source_receipt_item_id,layer_kind),
  FOREIGN KEY (store_id,location_id)
    REFERENCES public.inventory_locations(store_id,id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id,product_id)
    REFERENCES public.products(store_id,id) ON DELETE RESTRICT,
  CHECK (original_value = pg_catalog.round(unit_cost * quantity_received, 6)),
  CHECK (pg_catalog.length(pg_catalog.btrim(fx_source)) > 0),
  CHECK (pg_catalog.length(pg_catalog.btrim(valuation_policy_version)) > 0),
  CHECK (
    (landed_cost_allocated=0 AND landed_cost_allocation_method='none')
    OR (landed_cost_allocated>0 AND landed_cost_allocation_method<>'none')
  )
);

CREATE TABLE private.inventory_cost_layer_balances (
  store_id uuid NOT NULL,
  cost_layer_id uuid NOT NULL,
  remaining_quantity bigint NOT NULL CHECK (remaining_quantity >= 0),
  remaining_value numeric(24,6) NOT NULL CHECK (remaining_value >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (cost_layer_id),
  FOREIGN KEY (store_id,cost_layer_id)
    REFERENCES private.inventory_cost_layers(store_id,id) ON DELETE RESTRICT
);

CREATE TABLE private.inventory_cost_allocations (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL,
  dispatch_operation_id uuid NOT NULL,
  order_id bigint NOT NULL,
  allocation_id uuid NOT NULL,
  cost_layer_id uuid NOT NULL,
  quantity bigint NOT NULL CHECK (quantity > 0),
  allocated_value numeric(24,6) NOT NULL CHECK (allocated_value >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  request_id uuid NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (dispatch_operation_id,store_id)
    REFERENCES public.order_inventory_operations(id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY (allocation_id,order_id,store_id)
    REFERENCES public.order_item_inventory_allocations(id,order_id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id,cost_layer_id)
    REFERENCES private.inventory_cost_layers(store_id,id) ON DELETE RESTRICT,
  UNIQUE (store_id,request_id,allocation_id,cost_layer_id),
  UNIQUE (id,store_id)
);

CREATE TABLE private.inventory_cost_allocation_balances (
  store_id uuid NOT NULL,
  allocation_id uuid NOT NULL,
  remaining_quantity bigint NOT NULL CHECK (remaining_quantity >= 0),
  remaining_value numeric(24,6) NOT NULL CHECK (remaining_value >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (allocation_id),
  FOREIGN KEY (allocation_id,store_id)
    REFERENCES private.inventory_cost_allocations(id,store_id) ON DELETE RESTRICT
);

ALTER TABLE private.seller_accounting_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_ledger_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_journal_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_layers ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_layer_balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_allocation_balances ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.seller_accounting_profiles, private.seller_ledger_accounts,
  private.seller_journal_entries, private.seller_journal_lines, private.inventory_cost_layers,
  private.inventory_cost_layer_balances, private.inventory_cost_allocations,
  private.inventory_cost_allocation_balances
FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.store_permission_catalog(permission_key,description,is_active)
VALUES ('accounting.cost_layer.post','Post seller-owned FIFO cost layers and dispatch inventory-in-transit value',true)
ON CONFLICT (permission_key) DO UPDATE SET description=EXCLUDED.description,is_active=true;
INSERT INTO private.store_role_permissions(role_name,permission_key)
VALUES ('inventory_manager','accounting.cost_layer.post')
ON CONFLICT (role_name,permission_key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.seller_post_dispatch_inventory_issue(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_store_id uuid;
  v_operation_id uuid;
  v_operation_request uuid;
  v_operation_type text;
  v_operation_result jsonb;
  v_currency text;
  v_precision smallint;
  v_profile_status text;
  v_ownership_mode text;
  v_valuation_method text;
  v_payload jsonb;
  v_payload_hash text;
  v_existing record;
  v_cost_allocation_id uuid;
  v_event record;
  v_layer record;
  v_remaining bigint;
  v_take bigint;
  v_take_value numeric(24,6);
  v_total_value numeric(24,6) := 0;
  v_entry_id uuid := pg_catalog.gen_random_uuid();
  v_inventory_account uuid;
  v_inventory_code text;
  v_inventory_name text;
  v_transit_account uuid;
  v_transit_code text;
  v_transit_name text;
  v_allocations jsonb := '[]'::jsonb;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501'; END IF;
  IF p_order_id IS NULL OR p_order_id<=0 OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'DISPATCH_COST_POST_PARAMETERS_REQUIRED' USING ERRCODE='22023';
  END IF;

  SELECT o.store_id INTO v_store_id
  FROM public.orders o
  WHERE o.id=p_order_id
  FOR SHARE;
  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT op.id,op.request_id,op.operation_type,op.result
    INTO v_operation_id,v_operation_request,v_operation_type,v_operation_result
  FROM public.order_inventory_operations op
  WHERE op.store_id=v_store_id AND op.request_id=p_request_id
    AND op.request_payload->>'order_id'=p_order_id::text
  FOR UPDATE;
  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_FOUND' USING ERRCODE='P0002';
  END IF;
  IF v_operation_type<>'fulfill' OR v_operation_request IS DISTINCT FROM p_request_id
     OR v_operation_result->>'status' IS DISTINCT FROM 'completed' THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_COMPLETED_OR_REQUEST_MISMATCH'
      USING ERRCODE='55000';
  END IF;
  IF NOT private.store_has_permission(v_store_id,'accounting.cost_layer.post') THEN
    RAISE EXCEPTION 'SELLER_COST_LAYER_POST_PERMISSION_REQUIRED' USING ERRCODE='42501';
  END IF;

  SELECT p.functional_currency,p.minor_unit_precision,p.status,
         p.inventory_ownership_mode,p.valuation_method
    INTO v_currency,v_precision,v_profile_status,v_ownership_mode,v_valuation_method
  FROM private.seller_accounting_profiles p
  WHERE p.store_id=v_store_id
  FOR SHARE;
  IF NOT FOUND OR v_profile_status<>'active'
     OR v_ownership_mode<>'seller_owned_only' OR v_valuation_method<>'FIFO' THEN
    RAISE EXCEPTION 'SELLER_ACCOUNTING_PROFILE_NOT_READY_FOR_FIFO'
      USING ERRCODE='55000';
  END IF;

  SELECT pg_catalog.jsonb_build_object(
    'operation_id',v_operation_id,
    'request_id',p_request_id,
    'allocations',pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'allocation_id',e.allocation_id,'order_id',e.order_id,'quantity',e.quantity
      ) ORDER BY e.allocation_id
    )
  ) INTO v_payload
  FROM public.order_inventory_allocation_events e
  WHERE e.operation_id=v_operation_id AND e.store_id=v_store_id
    AND e.event_type='fulfilled';
  IF pg_catalog.jsonb_typeof(v_payload->'allocations') IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_array_length(v_payload->'allocations')=0 THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_HAS_NO_FULFILLED_ALLOCATIONS'
      USING ERRCODE='55000';
  END IF;
  v_payload_hash:=pg_catalog.md5(v_payload::text);

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_store_id::text || ':seller_dispatch_issue:' || p_request_id::text,0)
  );

  SELECT e.id,e.payload_hash,e.status INTO v_existing
  FROM private.seller_journal_entries e
  WHERE e.store_id=v_store_id AND e.idempotency_key=p_request_id;
  IF FOUND THEN
    IF v_existing.payload_hash IS DISTINCT FROM v_payload_hash
       OR v_existing.status<>'posted' THEN
      RAISE EXCEPTION 'SELLER_DISPATCH_COST_IDEMPOTENCY_MISMATCH' USING ERRCODE='22023';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'success',true,'journal_entry_id',v_existing.id,'currency',v_currency,
      'total_value',(SELECT coalesce(sum(l.debit_amount),0)
                     FROM private.seller_journal_lines l
                     WHERE l.store_id=v_store_id AND l.journal_entry_id=v_existing.id),
      'replayed',true
    );
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.seller_journal_entries e
    WHERE e.store_id=v_store_id AND e.source_type='dispatch_issue'
      AND e.source_id=v_operation_id
  ) THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_ALREADY_COSTED_WITH_DIFFERENT_KEY'
      USING ERRCODE='22023';
  END IF;

  SELECT a.id,a.account_code,a.account_name
    INTO v_inventory_account,v_inventory_code,v_inventory_name
  FROM private.seller_ledger_accounts a
  WHERE a.store_id=v_store_id AND a.semantic_key='seller_inventory'
    AND a.account_type='asset' AND a.normal_balance='debit' AND a.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'SELLER_INVENTORY_ACCOUNT_MAPPING_MISSING' USING ERRCODE='55000'; END IF;

  SELECT a.id,a.account_code,a.account_name
    INTO v_transit_account,v_transit_code,v_transit_name
  FROM private.seller_ledger_accounts a
  WHERE a.store_id=v_store_id AND a.semantic_key='seller_inventory_in_transit'
    AND a.account_type='asset' AND a.normal_balance='debit' AND a.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'SELLER_INVENTORY_IN_TRANSIT_ACCOUNT_MAPPING_MISSING' USING ERRCODE='55000'; END IF;

  -- Stable order: product/location/allocation first, then FIFO layer received_at/id.
  FOR v_event IN
    SELECT e.allocation_id,e.order_id,e.quantity,a.location_id,a.product_id,a.fulfilled_quantity
    FROM public.order_inventory_allocation_events e
    JOIN public.order_item_inventory_allocations a
      ON a.id=e.allocation_id AND a.order_id=e.order_id AND a.store_id=e.store_id
    WHERE e.operation_id=v_operation_id AND e.store_id=v_store_id AND e.event_type='fulfilled'
    ORDER BY a.product_id,a.location_id,e.allocation_id
    FOR UPDATE OF a
  LOOP
    IF v_event.quantity<=0 OR v_event.quantity>v_event.fulfilled_quantity THEN
      RAISE EXCEPTION 'INVALID_FULFILLED_ALLOCATION_QUANTITY';
    END IF;
    v_remaining:=v_event.quantity;

    FOR v_layer IN
      SELECT l.id,l.unit_cost,l.currency,b.remaining_quantity,b.remaining_value
      FROM private.inventory_cost_layers l
      JOIN private.inventory_cost_layer_balances b
        ON b.cost_layer_id=l.id AND b.store_id=l.store_id
      WHERE l.store_id=v_store_id AND l.location_id=v_event.location_id
        AND l.product_id=v_event.product_id AND l.layer_kind='saleable'
        AND l.currency=v_currency AND b.remaining_quantity>0
      ORDER BY l.received_at,l.id
      FOR UPDATE OF b
    LOOP
      EXIT WHEN v_remaining=0;
      v_take:=least(v_remaining,v_layer.remaining_quantity);
      IF v_take=v_layer.remaining_quantity THEN
        v_take_value:=v_layer.remaining_value;
      ELSE
        v_take_value:=pg_catalog.round(
          v_layer.remaining_value * v_take::numeric / v_layer.remaining_quantity::numeric,
          v_precision
        );
      END IF;
      IF v_take_value<0 OR v_take_value>v_layer.remaining_value THEN
        RAISE EXCEPTION 'FIFO_LAYER_VALUE_ALLOCATION_INVALID' USING ERRCODE='23514';
      END IF;

      UPDATE private.inventory_cost_layer_balances b
      SET remaining_quantity=b.remaining_quantity-v_take,
          remaining_value=b.remaining_value-v_take_value,
          updated_at=pg_catalog.now()
      WHERE b.store_id=v_store_id AND b.cost_layer_id=v_layer.id;

      INSERT INTO private.inventory_cost_allocations(
        store_id,dispatch_operation_id,order_id,allocation_id,cost_layer_id,
        quantity,allocated_value,currency,request_id,created_by
      ) VALUES (
        v_store_id,v_operation_id,v_event.order_id,v_event.allocation_id,v_layer.id,
        v_take,v_take_value,v_currency,p_request_id,v_actor
      ) RETURNING id INTO v_cost_allocation_id;

      INSERT INTO private.inventory_cost_allocation_balances(
        store_id,allocation_id,remaining_quantity,remaining_value
      ) VALUES (v_store_id,v_cost_allocation_id,v_take,v_take_value);

      v_total_value:=v_total_value+v_take_value;
      v_remaining:=v_remaining-v_take;
      v_allocations:=v_allocations || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object(
          'allocation_id',v_event.allocation_id,'cost_layer_id',v_layer.id,
          'quantity',v_take,'allocated_value',v_take_value
        )
      );
    END LOOP;

    IF v_remaining>0 THEN
      RAISE EXCEPTION 'INSUFFICIENT_FIFO_COST_LAYER_QUANTITY: allocation %, remaining %',
        v_event.allocation_id,v_remaining USING ERRCODE='23514';
    END IF;
  END LOOP;

  IF v_total_value<=0 THEN
    RAISE EXCEPTION 'FIFO_DISPATCH_COST_MUST_BE_POSITIVE' USING ERRCODE='23514';
  END IF;

  INSERT INTO private.seller_journal_entries(
    id,store_id,source_type,source_id,idempotency_key,payload_hash,currency,
    status,description,created_by
  ) VALUES (
    v_entry_id,v_store_id,'dispatch_issue',v_operation_id,p_request_id,v_payload_hash,
    v_currency,'draft','Warehouse issue to seller inventory in transit',v_actor
  );

  INSERT INTO private.seller_journal_lines(
    store_id,journal_entry_id,account_id,line_number,debit_amount,credit_amount,currency,
    account_code_snapshot,account_name_snapshot,semantic_key_snapshot,description
  ) VALUES
    (v_store_id,v_entry_id,v_transit_account,1,v_total_value,0,v_currency,
     v_transit_code,v_transit_name,'seller_inventory_in_transit','Inventory in transit at FIFO carrying value'),
    (v_store_id,v_entry_id,v_inventory_account,2,0,v_total_value,v_currency,
     v_inventory_code,v_inventory_name,'seller_inventory','Reclassify seller inventory to in-transit');

  UPDATE private.seller_journal_entries
  SET status='posted',total_debits=v_total_value,total_credits=v_total_value,posted_at=pg_catalog.now()
  WHERE id=v_entry_id AND store_id=v_store_id AND status='draft';

  RETURN pg_catalog.jsonb_build_object(
    'success',true,'journal_entry_id',v_entry_id,'operation_id',v_operation_id,
    'currency',v_currency,'total_value',v_total_value,
    'allocations',v_allocations,'replayed',false
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_post_dispatch_inventory_issue(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- Preserve the existing client RPC name while making physical fulfillment and seller
-- value reclassification one database transaction. A cost-layer failure rolls back
-- the original quantity fulfillment as well.
ALTER FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  RENAME TO seller_complete_order_with_inventory_fulfillment_quantity_only;

CREATE OR REPLACE FUNCTION public.seller_complete_order_with_inventory_fulfillment(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $wrapper$
DECLARE
  v_fulfillment_result jsonb;
  v_cost_result jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501';
  END IF;

  v_fulfillment_result :=
    public.seller_complete_order_with_inventory_fulfillment_quantity_only(p_order_id,p_request_id);
  v_cost_result :=
    public.seller_post_dispatch_inventory_issue(p_order_id,p_request_id);

  RETURN v_fulfillment_result ||
    pg_catalog.jsonb_build_object('seller_inventory_issue',v_cost_result);
END;
$wrapper$;

REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment_quantity_only(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  TO authenticated;

COMMENT ON TABLE private.inventory_cost_layers IS
  'Immutable seller-owned FIFO receipt valuation layers. Only saleable layers may be issued to inventory-in-transit.';
COMMENT ON TABLE private.inventory_cost_allocations IS
  'Immutable exact FIFO slices issued from receipt cost layers to a fulfilled order allocation.';
COMMENT ON FUNCTION public.seller_post_dispatch_inventory_issue(bigint,uuid) IS
  'Reclassifies FIFO carrying value from seller inventory to inventory-in-transit after physical fulfillment. It does not recognize COGS or change physical stock quantities.';

COMMIT;),
  account_code_snapshot text NOT NULL,
  account_name_snapshot text NOT NULL,
  semantic_key_snapshot text NOT NULL,
  description text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (store_id, journal_entry_id)
    REFERENCES private.seller_journal_entries(store_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id, account_id)
    REFERENCES private.seller_ledger_accounts(store_id, id) ON DELETE RESTRICT,
  UNIQUE (journal_entry_id, line_number),
  CHECK (
    (debit_amount > 0 AND credit_amount = 0)
    OR (credit_amount > 0 AND debit_amount = 0)
  )
);

CREATE TABLE private.inventory_cost_layers (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
  location_id uuid NOT NULL,
  product_id bigint NOT NULL,
  source_receipt_id uuid NOT NULL,
  source_receipt_item_id uuid NOT NULL,
  layer_kind text NOT NULL CHECK (layer_kind IN ('saleable','damaged')),
  quantity_received bigint NOT NULL CHECK (quantity_received > 0),
  original_value numeric(24,6) NOT NULL CHECK (original_value >= 0),
  unit_cost numeric(24,8) NOT NULL CHECK (unit_cost >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  purchase_currency text NOT NULL CHECK (purchase_currency ~ '^[A-Z]{3}$'),
  purchase_unit_price numeric(24,8) NOT NULL CHECK (purchase_unit_price >= 0),
  fx_rate numeric(24,12) NOT NULL CHECK (fx_rate > 0),
  fx_source text NOT NULL,
  fx_captured_at timestamptz NOT NULL,
  landed_cost_allocated numeric(24,6) NOT NULL DEFAULT 0 CHECK (landed_cost_allocated >= 0),
  landed_cost_allocation_method text NOT NULL
    CHECK (landed_cost_allocation_method IN ('none','direct','quantity','value')),
  valuation_policy_version text NOT NULL,
  received_at timestamptz NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (store_id,id),
  UNIQUE (store_id,source_receipt_item_id,layer_kind),
  FOREIGN KEY (store_id,location_id)
    REFERENCES public.inventory_locations(store_id,id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id,product_id)
    REFERENCES public.products(store_id,id) ON DELETE RESTRICT,
  CHECK (original_value = pg_catalog.round(unit_cost * quantity_received, 6)),
  CHECK (pg_catalog.length(pg_catalog.btrim(fx_source)) > 0),
  CHECK (pg_catalog.length(pg_catalog.btrim(valuation_policy_version)) > 0),
  CHECK (
    (landed_cost_allocated=0 AND landed_cost_allocation_method='none')
    OR (landed_cost_allocated>0 AND landed_cost_allocation_method<>'none')
  )
);

CREATE TABLE private.inventory_cost_layer_balances (
  store_id uuid NOT NULL,
  cost_layer_id uuid NOT NULL,
  remaining_quantity bigint NOT NULL CHECK (remaining_quantity >= 0),
  remaining_value numeric(24,6) NOT NULL CHECK (remaining_value >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (cost_layer_id),
  FOREIGN KEY (store_id,cost_layer_id)
    REFERENCES private.inventory_cost_layers(store_id,id) ON DELETE RESTRICT
);

CREATE TABLE private.inventory_cost_allocations (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL,
  dispatch_operation_id uuid NOT NULL,
  order_id bigint NOT NULL,
  allocation_id uuid NOT NULL,
  cost_layer_id uuid NOT NULL,
  quantity bigint NOT NULL CHECK (quantity > 0),
  allocated_value numeric(24,6) NOT NULL CHECK (allocated_value >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  request_id uuid NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (dispatch_operation_id,store_id)
    REFERENCES public.order_inventory_operations(id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY (allocation_id,order_id,store_id)
    REFERENCES public.order_item_inventory_allocations(id,order_id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id,cost_layer_id)
    REFERENCES private.inventory_cost_layers(store_id,id) ON DELETE RESTRICT,
  UNIQUE (store_id,request_id,allocation_id,cost_layer_id),
  UNIQUE (id,store_id)
);

CREATE TABLE private.inventory_cost_allocation_balances (
  store_id uuid NOT NULL,
  allocation_id uuid NOT NULL,
  remaining_quantity bigint NOT NULL CHECK (remaining_quantity >= 0),
  remaining_value numeric(24,6) NOT NULL CHECK (remaining_value >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (allocation_id),
  FOREIGN KEY (allocation_id,store_id)
    REFERENCES private.inventory_cost_allocations(id,store_id) ON DELETE RESTRICT
);

ALTER TABLE private.seller_accounting_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_ledger_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_journal_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_layers ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_layer_balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_allocation_balances ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.seller_accounting_profiles, private.seller_ledger_accounts,
  private.seller_journal_entries, private.seller_journal_lines, private.inventory_cost_layers,
  private.inventory_cost_layer_balances, private.inventory_cost_allocations,
  private.inventory_cost_allocation_balances
FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.store_permission_catalog(permission_key,description,is_active)
VALUES ('accounting.cost_layer.post','Post seller-owned FIFO cost layers and dispatch inventory-in-transit value',true)
ON CONFLICT (permission_key) DO UPDATE SET description=EXCLUDED.description,is_active=true;
INSERT INTO private.store_role_permissions(role_name,permission_key)
VALUES ('inventory_manager','accounting.cost_layer.post')
ON CONFLICT (role_name,permission_key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.seller_post_dispatch_inventory_issue(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_store_id uuid;
  v_operation_id uuid;
  v_operation_request uuid;
  v_operation_type text;
  v_operation_result jsonb;
  v_currency text;
  v_precision smallint;
  v_profile_status text;
  v_ownership_mode text;
  v_valuation_method text;
  v_payload jsonb;
  v_payload_hash text;
  v_existing record;
  v_cost_allocation_id uuid;
  v_event record;
  v_layer record;
  v_remaining bigint;
  v_take bigint;
  v_take_value numeric(24,6);
  v_total_value numeric(24,6) := 0;
  v_entry_id uuid := pg_catalog.gen_random_uuid();
  v_inventory_account uuid;
  v_inventory_code text;
  v_inventory_name text;
  v_transit_account uuid;
  v_transit_code text;
  v_transit_name text;
  v_allocations jsonb := '[]'::jsonb;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501'; END IF;
  IF p_order_id IS NULL OR p_order_id<=0 OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'DISPATCH_COST_POST_PARAMETERS_REQUIRED' USING ERRCODE='22023';
  END IF;

  SELECT o.store_id INTO v_store_id
  FROM public.orders o
  WHERE o.id=p_order_id
  FOR SHARE;
  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT op.id,op.request_id,op.operation_type,op.result
    INTO v_operation_id,v_operation_request,v_operation_type,v_operation_result
  FROM public.order_inventory_operations op
  WHERE op.store_id=v_store_id AND op.request_id=p_request_id
    AND op.request_payload->>'order_id'=p_order_id::text
  FOR UPDATE;
  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_FOUND' USING ERRCODE='P0002';
  END IF;
  IF v_operation_type<>'fulfill' OR v_operation_request IS DISTINCT FROM p_request_id
     OR v_operation_result->>'status' IS DISTINCT FROM 'completed' THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_COMPLETED_OR_REQUEST_MISMATCH'
      USING ERRCODE='55000';
  END IF;
  IF NOT private.store_has_permission(v_store_id,'accounting.cost_layer.post') THEN
    RAISE EXCEPTION 'SELLER_COST_LAYER_POST_PERMISSION_REQUIRED' USING ERRCODE='42501';
  END IF;

  SELECT p.functional_currency,p.minor_unit_precision,p.status,
         p.inventory_ownership_mode,p.valuation_method
    INTO v_currency,v_precision,v_profile_status,v_ownership_mode,v_valuation_method
  FROM private.seller_accounting_profiles p
  WHERE p.store_id=v_store_id
  FOR SHARE;
  IF NOT FOUND OR v_profile_status<>'active'
     OR v_ownership_mode<>'seller_owned_only' OR v_valuation_method<>'FIFO' THEN
    RAISE EXCEPTION 'SELLER_ACCOUNTING_PROFILE_NOT_READY_FOR_FIFO'
      USING ERRCODE='55000';
  END IF;

  SELECT pg_catalog.jsonb_build_object(
    'operation_id',v_operation_id,
    'request_id',p_request_id,
    'allocations',pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'allocation_id',e.allocation_id,'order_id',e.order_id,'quantity',e.quantity
      ) ORDER BY e.allocation_id
    )
  ) INTO v_payload
  FROM public.order_inventory_allocation_events e
  WHERE e.operation_id=v_operation_id AND e.store_id=v_store_id
    AND e.event_type='fulfilled';
  IF pg_catalog.jsonb_typeof(v_payload->'allocations') IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_array_length(v_payload->'allocations')=0 THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_HAS_NO_FULFILLED_ALLOCATIONS'
      USING ERRCODE='55000';
  END IF;
  v_payload_hash:=pg_catalog.md5(v_payload::text);

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_store_id::text || ':seller_dispatch_issue:' || p_request_id::text,0)
  );

  SELECT e.id,e.payload_hash,e.status INTO v_existing
  FROM private.seller_journal_entries e
  WHERE e.store_id=v_store_id AND e.idempotency_key=p_request_id;
  IF FOUND THEN
    IF v_existing.payload_hash IS DISTINCT FROM v_payload_hash
       OR v_existing.status<>'posted' THEN
      RAISE EXCEPTION 'SELLER_DISPATCH_COST_IDEMPOTENCY_MISMATCH' USING ERRCODE='22023';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'success',true,'journal_entry_id',v_existing.id,'currency',v_currency,
      'total_value',(SELECT coalesce(sum(l.debit_amount),0)
                     FROM private.seller_journal_lines l
                     WHERE l.store_id=v_store_id AND l.journal_entry_id=v_existing.id),
      'replayed',true
    );
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.seller_journal_entries e
    WHERE e.store_id=v_store_id AND e.source_type='dispatch_issue'
      AND e.source_id=v_operation_id
  ) THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_ALREADY_COSTED_WITH_DIFFERENT_KEY'
      USING ERRCODE='22023';
  END IF;

  SELECT a.id,a.account_code,a.account_name
    INTO v_inventory_account,v_inventory_code,v_inventory_name
  FROM private.seller_ledger_accounts a
  WHERE a.store_id=v_store_id AND a.semantic_key='seller_inventory'
    AND a.account_type='asset' AND a.normal_balance='debit' AND a.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'SELLER_INVENTORY_ACCOUNT_MAPPING_MISSING' USING ERRCODE='55000'; END IF;

  SELECT a.id,a.account_code,a.account_name
    INTO v_transit_account,v_transit_code,v_transit_name
  FROM private.seller_ledger_accounts a
  WHERE a.store_id=v_store_id AND a.semantic_key='seller_inventory_in_transit'
    AND a.account_type='asset' AND a.normal_balance='debit' AND a.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'SELLER_INVENTORY_IN_TRANSIT_ACCOUNT_MAPPING_MISSING' USING ERRCODE='55000'; END IF;

  -- Stable order: product/location/allocation first, then FIFO layer received_at/id.
  FOR v_event IN
    SELECT e.allocation_id,e.order_id,e.quantity,a.location_id,a.product_id,a.fulfilled_quantity
    FROM public.order_inventory_allocation_events e
    JOIN public.order_item_inventory_allocations a
      ON a.id=e.allocation_id AND a.order_id=e.order_id AND a.store_id=e.store_id
    WHERE e.operation_id=v_operation_id AND e.store_id=v_store_id AND e.event_type='fulfilled'
    ORDER BY a.product_id,a.location_id,e.allocation_id
    FOR UPDATE OF a
  LOOP
    IF v_event.quantity<=0 OR v_event.quantity>v_event.fulfilled_quantity THEN
      RAISE EXCEPTION 'INVALID_FULFILLED_ALLOCATION_QUANTITY';
    END IF;
    v_remaining:=v_event.quantity;

    FOR v_layer IN
      SELECT l.id,l.unit_cost,l.currency,b.remaining_quantity,b.remaining_value
      FROM private.inventory_cost_layers l
      JOIN private.inventory_cost_layer_balances b
        ON b.cost_layer_id=l.id AND b.store_id=l.store_id
      WHERE l.store_id=v_store_id AND l.location_id=v_event.location_id
        AND l.product_id=v_event.product_id AND l.layer_kind='saleable'
        AND l.currency=v_currency AND b.remaining_quantity>0
      ORDER BY l.received_at,l.id
      FOR UPDATE OF b
    LOOP
      EXIT WHEN v_remaining=0;
      v_take:=least(v_remaining,v_layer.remaining_quantity);
      IF v_take=v_layer.remaining_quantity THEN
        v_take_value:=v_layer.remaining_value;
      ELSE
        v_take_value:=pg_catalog.round(
          v_layer.remaining_value * v_take::numeric / v_layer.remaining_quantity::numeric,
          v_precision
        );
      END IF;
      IF v_take_value<0 OR v_take_value>v_layer.remaining_value THEN
        RAISE EXCEPTION 'FIFO_LAYER_VALUE_ALLOCATION_INVALID' USING ERRCODE='23514';
      END IF;

      UPDATE private.inventory_cost_layer_balances b
      SET remaining_quantity=b.remaining_quantity-v_take,
          remaining_value=b.remaining_value-v_take_value,
          updated_at=pg_catalog.now()
      WHERE b.store_id=v_store_id AND b.cost_layer_id=v_layer.id;

      INSERT INTO private.inventory_cost_allocations(
        store_id,dispatch_operation_id,order_id,allocation_id,cost_layer_id,
        quantity,allocated_value,currency,request_id,created_by
      ) VALUES (
        v_store_id,v_operation_id,v_event.order_id,v_event.allocation_id,v_layer.id,
        v_take,v_take_value,v_currency,p_request_id,v_actor
      ) RETURNING id INTO v_cost_allocation_id;

      INSERT INTO private.inventory_cost_allocation_balances(
        store_id,allocation_id,remaining_quantity,remaining_value
      ) VALUES (v_store_id,v_cost_allocation_id,v_take,v_take_value);

      v_total_value:=v_total_value+v_take_value;
      v_remaining:=v_remaining-v_take;
      v_allocations:=v_allocations || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object(
          'allocation_id',v_event.allocation_id,'cost_layer_id',v_layer.id,
          'quantity',v_take,'allocated_value',v_take_value
        )
      );
    END LOOP;

    IF v_remaining>0 THEN
      RAISE EXCEPTION 'INSUFFICIENT_FIFO_COST_LAYER_QUANTITY: allocation %, remaining %',
        v_event.allocation_id,v_remaining USING ERRCODE='23514';
    END IF;
  END LOOP;

  IF v_total_value<=0 THEN
    RAISE EXCEPTION 'FIFO_DISPATCH_COST_MUST_BE_POSITIVE' USING ERRCODE='23514';
  END IF;

  INSERT INTO private.seller_journal_entries(
    id,store_id,source_type,source_id,idempotency_key,payload_hash,currency,
    status,description,created_by
  ) VALUES (
    v_entry_id,v_store_id,'dispatch_issue',v_operation_id,p_request_id,v_payload_hash,
    v_currency,'draft','Warehouse issue to seller inventory in transit',v_actor
  );

  INSERT INTO private.seller_journal_lines(
    store_id,journal_entry_id,account_id,line_number,debit_amount,credit_amount,currency,
    account_code_snapshot,account_name_snapshot,semantic_key_snapshot,description
  ) VALUES
    (v_store_id,v_entry_id,v_transit_account,1,v_total_value,0,v_currency,
     v_transit_code,v_transit_name,'seller_inventory_in_transit','Inventory in transit at FIFO carrying value'),
    (v_store_id,v_entry_id,v_inventory_account,2,0,v_total_value,v_currency,
     v_inventory_code,v_inventory_name,'seller_inventory','Reclassify seller inventory to in-transit');

  UPDATE private.seller_journal_entries
  SET status='posted',total_debits=v_total_value,total_credits=v_total_value,posted_at=pg_catalog.now()
  WHERE id=v_entry_id AND store_id=v_store_id AND status='draft';

  RETURN pg_catalog.jsonb_build_object(
    'success',true,'journal_entry_id',v_entry_id,'operation_id',v_operation_id,
    'currency',v_currency,'total_value',v_total_value,
    'allocations',v_allocations,'replayed',false
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_post_dispatch_inventory_issue(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- Preserve the existing client RPC name while making physical fulfillment and seller
-- value reclassification one database transaction. A cost-layer failure rolls back
-- the original quantity fulfillment as well.
ALTER FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  RENAME TO seller_complete_order_with_inventory_fulfillment_quantity_only;

CREATE OR REPLACE FUNCTION public.seller_complete_order_with_inventory_fulfillment(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $wrapper$
DECLARE
  v_fulfillment_result jsonb;
  v_cost_result jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501';
  END IF;

  v_fulfillment_result :=
    public.seller_complete_order_with_inventory_fulfillment_quantity_only(p_order_id,p_request_id);
  v_cost_result :=
    public.seller_post_dispatch_inventory_issue(p_order_id,p_request_id);

  RETURN v_fulfillment_result ||
    pg_catalog.jsonb_build_object('seller_inventory_issue',v_cost_result);
END;
$wrapper$;

REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment_quantity_only(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  TO authenticated;

COMMENT ON TABLE private.inventory_cost_layers IS
  'Immutable seller-owned FIFO receipt valuation layers. Only saleable layers may be issued to inventory-in-transit.';
COMMENT ON TABLE private.inventory_cost_allocations IS
  'Immutable exact FIFO slices issued from receipt cost layers to a fulfilled order allocation.';
COMMENT ON FUNCTION public.seller_post_dispatch_inventory_issue(bigint,uuid) IS
  'Reclassifies FIFO carrying value from seller inventory to inventory-in-transit after physical fulfillment. It does not recognize COGS or change physical stock quantities.';

COMMIT;),
  account_code_snapshot text NOT NULL,
  account_name_snapshot text NOT NULL,
  semantic_key_snapshot text NOT NULL,
  description text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (store_id, journal_entry_id)
    REFERENCES private.seller_journal_entries(store_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id, account_id)
    REFERENCES private.seller_ledger_accounts(store_id, id) ON DELETE RESTRICT,
  UNIQUE (journal_entry_id, line_number),
  CHECK (
    (debit_amount > 0 AND credit_amount = 0)
    OR (credit_amount > 0 AND debit_amount = 0)
  )
);

CREATE TABLE private.inventory_cost_layers (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
  location_id uuid NOT NULL,
  product_id bigint NOT NULL,
  source_receipt_id uuid NOT NULL,
  source_receipt_item_id uuid NOT NULL,
  layer_kind text NOT NULL CHECK (layer_kind IN ('saleable','damaged')),
  quantity_received bigint NOT NULL CHECK (quantity_received > 0),
  original_value numeric(24,6) NOT NULL CHECK (original_value >= 0),
  unit_cost numeric(24,8) NOT NULL CHECK (unit_cost >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  purchase_currency text NOT NULL CHECK (purchase_currency ~ '^[A-Z]{3}$'),
  purchase_unit_price numeric(24,8) NOT NULL CHECK (purchase_unit_price >= 0),
  fx_rate numeric(24,12) NOT NULL CHECK (fx_rate > 0),
  fx_source text NOT NULL,
  fx_captured_at timestamptz NOT NULL,
  landed_cost_allocated numeric(24,6) NOT NULL DEFAULT 0 CHECK (landed_cost_allocated >= 0),
  landed_cost_allocation_method text NOT NULL
    CHECK (landed_cost_allocation_method IN ('none','direct','quantity','value')),
  valuation_policy_version text NOT NULL,
  received_at timestamptz NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (store_id,id),
  UNIQUE (store_id,source_receipt_item_id,layer_kind),
  FOREIGN KEY (store_id,location_id)
    REFERENCES public.inventory_locations(store_id,id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id,product_id)
    REFERENCES public.products(store_id,id) ON DELETE RESTRICT,
  CHECK (original_value = pg_catalog.round(unit_cost * quantity_received, 6)),
  CHECK (pg_catalog.length(pg_catalog.btrim(fx_source)) > 0),
  CHECK (pg_catalog.length(pg_catalog.btrim(valuation_policy_version)) > 0),
  CHECK (
    (landed_cost_allocated=0 AND landed_cost_allocation_method='none')
    OR (landed_cost_allocated>0 AND landed_cost_allocation_method<>'none')
  )
);

CREATE TABLE private.inventory_cost_layer_balances (
  store_id uuid NOT NULL,
  cost_layer_id uuid NOT NULL,
  remaining_quantity bigint NOT NULL CHECK (remaining_quantity >= 0),
  remaining_value numeric(24,6) NOT NULL CHECK (remaining_value >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (cost_layer_id),
  FOREIGN KEY (store_id,cost_layer_id)
    REFERENCES private.inventory_cost_layers(store_id,id) ON DELETE RESTRICT
);

CREATE TABLE private.inventory_cost_allocations (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL,
  dispatch_operation_id uuid NOT NULL,
  order_id bigint NOT NULL,
  allocation_id uuid NOT NULL,
  cost_layer_id uuid NOT NULL,
  quantity bigint NOT NULL CHECK (quantity > 0),
  allocated_value numeric(24,6) NOT NULL CHECK (allocated_value >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  request_id uuid NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (dispatch_operation_id,store_id)
    REFERENCES public.order_inventory_operations(id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY (allocation_id,order_id,store_id)
    REFERENCES public.order_item_inventory_allocations(id,order_id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id,cost_layer_id)
    REFERENCES private.inventory_cost_layers(store_id,id) ON DELETE RESTRICT,
  UNIQUE (store_id,request_id,allocation_id,cost_layer_id),
  UNIQUE (id,store_id)
);

CREATE TABLE private.inventory_cost_allocation_balances (
  store_id uuid NOT NULL,
  allocation_id uuid NOT NULL,
  remaining_quantity bigint NOT NULL CHECK (remaining_quantity >= 0),
  remaining_value numeric(24,6) NOT NULL CHECK (remaining_value >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (allocation_id),
  FOREIGN KEY (allocation_id,store_id)
    REFERENCES private.inventory_cost_allocations(id,store_id) ON DELETE RESTRICT
);

ALTER TABLE private.seller_accounting_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_ledger_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_journal_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_layers ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_layer_balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_allocation_balances ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.seller_accounting_profiles, private.seller_ledger_accounts,
  private.seller_journal_entries, private.seller_journal_lines, private.inventory_cost_layers,
  private.inventory_cost_layer_balances, private.inventory_cost_allocations,
  private.inventory_cost_allocation_balances
FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.store_permission_catalog(permission_key,description,is_active)
VALUES ('accounting.cost_layer.post','Post seller-owned FIFO cost layers and dispatch inventory-in-transit value',true)
ON CONFLICT (permission_key) DO UPDATE SET description=EXCLUDED.description,is_active=true;
INSERT INTO private.store_role_permissions(role_name,permission_key)
VALUES ('inventory_manager','accounting.cost_layer.post')
ON CONFLICT (role_name,permission_key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.seller_post_dispatch_inventory_issue(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_store_id uuid;
  v_operation_id uuid;
  v_operation_request uuid;
  v_operation_type text;
  v_operation_result jsonb;
  v_currency text;
  v_precision smallint;
  v_profile_status text;
  v_ownership_mode text;
  v_valuation_method text;
  v_payload jsonb;
  v_payload_hash text;
  v_existing record;
  v_cost_allocation_id uuid;
  v_event record;
  v_layer record;
  v_remaining bigint;
  v_take bigint;
  v_take_value numeric(24,6);
  v_total_value numeric(24,6) := 0;
  v_entry_id uuid := pg_catalog.gen_random_uuid();
  v_inventory_account uuid;
  v_inventory_code text;
  v_inventory_name text;
  v_transit_account uuid;
  v_transit_code text;
  v_transit_name text;
  v_allocations jsonb := '[]'::jsonb;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501'; END IF;
  IF p_order_id IS NULL OR p_order_id<=0 OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'DISPATCH_COST_POST_PARAMETERS_REQUIRED' USING ERRCODE='22023';
  END IF;

  SELECT o.store_id INTO v_store_id
  FROM public.orders o
  WHERE o.id=p_order_id
  FOR SHARE;
  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT op.id,op.request_id,op.operation_type,op.result
    INTO v_operation_id,v_operation_request,v_operation_type,v_operation_result
  FROM public.order_inventory_operations op
  WHERE op.store_id=v_store_id AND op.request_id=p_request_id
    AND op.request_payload->>'order_id'=p_order_id::text
  FOR UPDATE;
  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_FOUND' USING ERRCODE='P0002';
  END IF;
  IF v_operation_type<>'fulfill' OR v_operation_request IS DISTINCT FROM p_request_id
     OR v_operation_result->>'status' IS DISTINCT FROM 'completed' THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_COMPLETED_OR_REQUEST_MISMATCH'
      USING ERRCODE='55000';
  END IF;
  IF NOT private.store_has_permission(v_store_id,'accounting.cost_layer.post') THEN
    RAISE EXCEPTION 'SELLER_COST_LAYER_POST_PERMISSION_REQUIRED' USING ERRCODE='42501';
  END IF;

  SELECT p.functional_currency,p.minor_unit_precision,p.status,
         p.inventory_ownership_mode,p.valuation_method
    INTO v_currency,v_precision,v_profile_status,v_ownership_mode,v_valuation_method
  FROM private.seller_accounting_profiles p
  WHERE p.store_id=v_store_id
  FOR SHARE;
  IF NOT FOUND OR v_profile_status<>'active'
     OR v_ownership_mode<>'seller_owned_only' OR v_valuation_method<>'FIFO' THEN
    RAISE EXCEPTION 'SELLER_ACCOUNTING_PROFILE_NOT_READY_FOR_FIFO'
      USING ERRCODE='55000';
  END IF;

  SELECT pg_catalog.jsonb_build_object(
    'operation_id',v_operation_id,
    'request_id',p_request_id,
    'allocations',pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'allocation_id',e.allocation_id,'order_id',e.order_id,'quantity',e.quantity
      ) ORDER BY e.allocation_id
    )
  ) INTO v_payload
  FROM public.order_inventory_allocation_events e
  WHERE e.operation_id=v_operation_id AND e.store_id=v_store_id
    AND e.event_type='fulfilled';
  IF pg_catalog.jsonb_typeof(v_payload->'allocations') IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_array_length(v_payload->'allocations')=0 THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_HAS_NO_FULFILLED_ALLOCATIONS'
      USING ERRCODE='55000';
  END IF;
  v_payload_hash:=pg_catalog.md5(v_payload::text);

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_store_id::text || ':seller_dispatch_issue:' || p_request_id::text,0)
  );

  SELECT e.id,e.payload_hash,e.status INTO v_existing
  FROM private.seller_journal_entries e
  WHERE e.store_id=v_store_id AND e.idempotency_key=p_request_id;
  IF FOUND THEN
    IF v_existing.payload_hash IS DISTINCT FROM v_payload_hash
       OR v_existing.status<>'posted' THEN
      RAISE EXCEPTION 'SELLER_DISPATCH_COST_IDEMPOTENCY_MISMATCH' USING ERRCODE='22023';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'success',true,'journal_entry_id',v_existing.id,'currency',v_currency,
      'total_value',(SELECT coalesce(sum(l.debit_amount),0)
                     FROM private.seller_journal_lines l
                     WHERE l.store_id=v_store_id AND l.journal_entry_id=v_existing.id),
      'replayed',true
    );
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.seller_journal_entries e
    WHERE e.store_id=v_store_id AND e.source_type='dispatch_issue'
      AND e.source_id=v_operation_id
  ) THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_ALREADY_COSTED_WITH_DIFFERENT_KEY'
      USING ERRCODE='22023';
  END IF;

  SELECT a.id,a.account_code,a.account_name
    INTO v_inventory_account,v_inventory_code,v_inventory_name
  FROM private.seller_ledger_accounts a
  WHERE a.store_id=v_store_id AND a.semantic_key='seller_inventory'
    AND a.account_type='asset' AND a.normal_balance='debit' AND a.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'SELLER_INVENTORY_ACCOUNT_MAPPING_MISSING' USING ERRCODE='55000'; END IF;

  SELECT a.id,a.account_code,a.account_name
    INTO v_transit_account,v_transit_code,v_transit_name
  FROM private.seller_ledger_accounts a
  WHERE a.store_id=v_store_id AND a.semantic_key='seller_inventory_in_transit'
    AND a.account_type='asset' AND a.normal_balance='debit' AND a.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'SELLER_INVENTORY_IN_TRANSIT_ACCOUNT_MAPPING_MISSING' USING ERRCODE='55000'; END IF;

  -- Stable order: product/location/allocation first, then FIFO layer received_at/id.
  FOR v_event IN
    SELECT e.allocation_id,e.order_id,e.quantity,a.location_id,a.product_id,a.fulfilled_quantity
    FROM public.order_inventory_allocation_events e
    JOIN public.order_item_inventory_allocations a
      ON a.id=e.allocation_id AND a.order_id=e.order_id AND a.store_id=e.store_id
    WHERE e.operation_id=v_operation_id AND e.store_id=v_store_id AND e.event_type='fulfilled'
    ORDER BY a.product_id,a.location_id,e.allocation_id
    FOR UPDATE OF a
  LOOP
    IF v_event.quantity<=0 OR v_event.quantity>v_event.fulfilled_quantity THEN
      RAISE EXCEPTION 'INVALID_FULFILLED_ALLOCATION_QUANTITY';
    END IF;
    v_remaining:=v_event.quantity;

    FOR v_layer IN
      SELECT l.id,l.unit_cost,l.currency,b.remaining_quantity,b.remaining_value
      FROM private.inventory_cost_layers l
      JOIN private.inventory_cost_layer_balances b
        ON b.cost_layer_id=l.id AND b.store_id=l.store_id
      WHERE l.store_id=v_store_id AND l.location_id=v_event.location_id
        AND l.product_id=v_event.product_id AND l.layer_kind='saleable'
        AND l.currency=v_currency AND b.remaining_quantity>0
      ORDER BY l.received_at,l.id
      FOR UPDATE OF b
    LOOP
      EXIT WHEN v_remaining=0;
      v_take:=least(v_remaining,v_layer.remaining_quantity);
      IF v_take=v_layer.remaining_quantity THEN
        v_take_value:=v_layer.remaining_value;
      ELSE
        v_take_value:=pg_catalog.round(
          v_layer.remaining_value * v_take::numeric / v_layer.remaining_quantity::numeric,
          v_precision
        );
      END IF;
      IF v_take_value<0 OR v_take_value>v_layer.remaining_value THEN
        RAISE EXCEPTION 'FIFO_LAYER_VALUE_ALLOCATION_INVALID' USING ERRCODE='23514';
      END IF;

      UPDATE private.inventory_cost_layer_balances b
      SET remaining_quantity=b.remaining_quantity-v_take,
          remaining_value=b.remaining_value-v_take_value,
          updated_at=pg_catalog.now()
      WHERE b.store_id=v_store_id AND b.cost_layer_id=v_layer.id;

      INSERT INTO private.inventory_cost_allocations(
        store_id,dispatch_operation_id,order_id,allocation_id,cost_layer_id,
        quantity,allocated_value,currency,request_id,created_by
      ) VALUES (
        v_store_id,v_operation_id,v_event.order_id,v_event.allocation_id,v_layer.id,
        v_take,v_take_value,v_currency,p_request_id,v_actor
      ) RETURNING id INTO v_cost_allocation_id;

      INSERT INTO private.inventory_cost_allocation_balances(
        store_id,allocation_id,remaining_quantity,remaining_value
      ) VALUES (v_store_id,v_cost_allocation_id,v_take,v_take_value);

      v_total_value:=v_total_value+v_take_value;
      v_remaining:=v_remaining-v_take;
      v_allocations:=v_allocations || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object(
          'allocation_id',v_event.allocation_id,'cost_layer_id',v_layer.id,
          'quantity',v_take,'allocated_value',v_take_value
        )
      );
    END LOOP;

    IF v_remaining>0 THEN
      RAISE EXCEPTION 'INSUFFICIENT_FIFO_COST_LAYER_QUANTITY: allocation %, remaining %',
        v_event.allocation_id,v_remaining USING ERRCODE='23514';
    END IF;
  END LOOP;

  IF v_total_value<=0 THEN
    RAISE EXCEPTION 'FIFO_DISPATCH_COST_MUST_BE_POSITIVE' USING ERRCODE='23514';
  END IF;

  INSERT INTO private.seller_journal_entries(
    id,store_id,source_type,source_id,idempotency_key,payload_hash,currency,
    status,description,created_by
  ) VALUES (
    v_entry_id,v_store_id,'dispatch_issue',v_operation_id,p_request_id,v_payload_hash,
    v_currency,'draft','Warehouse issue to seller inventory in transit',v_actor
  );

  INSERT INTO private.seller_journal_lines(
    store_id,journal_entry_id,account_id,line_number,debit_amount,credit_amount,currency,
    account_code_snapshot,account_name_snapshot,semantic_key_snapshot,description
  ) VALUES
    (v_store_id,v_entry_id,v_transit_account,1,v_total_value,0,v_currency,
     v_transit_code,v_transit_name,'seller_inventory_in_transit','Inventory in transit at FIFO carrying value'),
    (v_store_id,v_entry_id,v_inventory_account,2,0,v_total_value,v_currency,
     v_inventory_code,v_inventory_name,'seller_inventory','Reclassify seller inventory to in-transit');

  UPDATE private.seller_journal_entries
  SET status='posted',total_debits=v_total_value,total_credits=v_total_value,posted_at=pg_catalog.now()
  WHERE id=v_entry_id AND store_id=v_store_id AND status='draft';

  RETURN pg_catalog.jsonb_build_object(
    'success',true,'journal_entry_id',v_entry_id,'operation_id',v_operation_id,
    'currency',v_currency,'total_value',v_total_value,
    'allocations',v_allocations,'replayed',false
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_post_dispatch_inventory_issue(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- Preserve the existing client RPC name while making physical fulfillment and seller
-- value reclassification one database transaction. A cost-layer failure rolls back
-- the original quantity fulfillment as well.
ALTER FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  RENAME TO seller_complete_order_with_inventory_fulfillment_quantity_only;

CREATE OR REPLACE FUNCTION public.seller_complete_order_with_inventory_fulfillment(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $wrapper$
DECLARE
  v_fulfillment_result jsonb;
  v_cost_result jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501';
  END IF;

  v_fulfillment_result :=
    public.seller_complete_order_with_inventory_fulfillment_quantity_only(p_order_id,p_request_id);
  v_cost_result :=
    public.seller_post_dispatch_inventory_issue(p_order_id,p_request_id);

  RETURN v_fulfillment_result ||
    pg_catalog.jsonb_build_object('seller_inventory_issue',v_cost_result);
END;
$wrapper$;

REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment_quantity_only(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  TO authenticated;

COMMENT ON TABLE private.inventory_cost_layers IS
  'Immutable seller-owned FIFO receipt valuation layers. Only saleable layers may be issued to inventory-in-transit.';
COMMENT ON TABLE private.inventory_cost_allocations IS
  'Immutable exact FIFO slices issued from receipt cost layers to a fulfilled order allocation.';
COMMENT ON FUNCTION public.seller_post_dispatch_inventory_issue(bigint,uuid) IS
  'Reclassifies FIFO carrying value from seller inventory to inventory-in-transit after physical fulfillment. It does not recognize COGS or change physical stock quantities.';

COMMIT;),
  account_code_snapshot text NOT NULL,
  account_name_snapshot text NOT NULL,
  semantic_key_snapshot text NOT NULL,
  description text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (store_id, journal_entry_id)
    REFERENCES private.seller_journal_entries(store_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id, account_id)
    REFERENCES private.seller_ledger_accounts(store_id, id) ON DELETE RESTRICT,
  UNIQUE (journal_entry_id, line_number),
  CHECK (
    (debit_amount > 0 AND credit_amount = 0)
    OR (credit_amount > 0 AND debit_amount = 0)
  )
);

CREATE TABLE private.inventory_cost_layers (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL REFERENCES public.stores(id) ON DELETE RESTRICT,
  location_id uuid NOT NULL,
  product_id bigint NOT NULL,
  source_receipt_id uuid NOT NULL,
  source_receipt_item_id uuid NOT NULL,
  layer_kind text NOT NULL CHECK (layer_kind IN ('saleable','damaged')),
  quantity_received bigint NOT NULL CHECK (quantity_received > 0),
  original_value numeric(24,6) NOT NULL CHECK (original_value >= 0),
  unit_cost numeric(24,8) NOT NULL CHECK (unit_cost >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  purchase_currency text NOT NULL CHECK (purchase_currency ~ '^[A-Z]{3}$'),
  purchase_unit_price numeric(24,8) NOT NULL CHECK (purchase_unit_price >= 0),
  fx_rate numeric(24,12) NOT NULL CHECK (fx_rate > 0),
  fx_source text NOT NULL,
  fx_captured_at timestamptz NOT NULL,
  landed_cost_allocated numeric(24,6) NOT NULL DEFAULT 0 CHECK (landed_cost_allocated >= 0),
  landed_cost_allocation_method text NOT NULL
    CHECK (landed_cost_allocation_method IN ('none','direct','quantity','value')),
  valuation_policy_version text NOT NULL,
  received_at timestamptz NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (store_id,id),
  UNIQUE (store_id,source_receipt_item_id,layer_kind),
  FOREIGN KEY (store_id,location_id)
    REFERENCES public.inventory_locations(store_id,id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id,product_id)
    REFERENCES public.products(store_id,id) ON DELETE RESTRICT,
  CHECK (original_value = pg_catalog.round(unit_cost * quantity_received, 6)),
  CHECK (pg_catalog.length(pg_catalog.btrim(fx_source)) > 0),
  CHECK (pg_catalog.length(pg_catalog.btrim(valuation_policy_version)) > 0),
  CHECK (
    (landed_cost_allocated=0 AND landed_cost_allocation_method='none')
    OR (landed_cost_allocated>0 AND landed_cost_allocation_method<>'none')
  )
);

CREATE TABLE private.inventory_cost_layer_balances (
  store_id uuid NOT NULL,
  cost_layer_id uuid NOT NULL,
  remaining_quantity bigint NOT NULL CHECK (remaining_quantity >= 0),
  remaining_value numeric(24,6) NOT NULL CHECK (remaining_value >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (cost_layer_id),
  FOREIGN KEY (store_id,cost_layer_id)
    REFERENCES private.inventory_cost_layers(store_id,id) ON DELETE RESTRICT
);

CREATE TABLE private.inventory_cost_allocations (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  store_id uuid NOT NULL,
  dispatch_operation_id uuid NOT NULL,
  order_id bigint NOT NULL,
  allocation_id uuid NOT NULL,
  cost_layer_id uuid NOT NULL,
  quantity bigint NOT NULL CHECK (quantity > 0),
  allocated_value numeric(24,6) NOT NULL CHECK (allocated_value >= 0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  request_id uuid NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  FOREIGN KEY (dispatch_operation_id,store_id)
    REFERENCES public.order_inventory_operations(id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY (allocation_id,order_id,store_id)
    REFERENCES public.order_item_inventory_allocations(id,order_id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY (store_id,cost_layer_id)
    REFERENCES private.inventory_cost_layers(store_id,id) ON DELETE RESTRICT,
  UNIQUE (store_id,request_id,allocation_id,cost_layer_id),
  UNIQUE (id,store_id)
);

CREATE TABLE private.inventory_cost_allocation_balances (
  store_id uuid NOT NULL,
  allocation_id uuid NOT NULL,
  remaining_quantity bigint NOT NULL CHECK (remaining_quantity >= 0),
  remaining_value numeric(24,6) NOT NULL CHECK (remaining_value >= 0),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (allocation_id),
  FOREIGN KEY (allocation_id,store_id)
    REFERENCES private.inventory_cost_allocations(id,store_id) ON DELETE RESTRICT
);

ALTER TABLE private.seller_accounting_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_ledger_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.seller_journal_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_layers ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_layer_balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.inventory_cost_allocation_balances ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.seller_accounting_profiles, private.seller_ledger_accounts,
  private.seller_journal_entries, private.seller_journal_lines, private.inventory_cost_layers,
  private.inventory_cost_layer_balances, private.inventory_cost_allocations,
  private.inventory_cost_allocation_balances
FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.store_permission_catalog(permission_key,description,is_active)
VALUES ('accounting.cost_layer.post','Post seller-owned FIFO cost layers and dispatch inventory-in-transit value',true)
ON CONFLICT (permission_key) DO UPDATE SET description=EXCLUDED.description,is_active=true;
INSERT INTO private.store_role_permissions(role_name,permission_key)
VALUES ('inventory_manager','accounting.cost_layer.post')
ON CONFLICT (role_name,permission_key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.seller_post_dispatch_inventory_issue(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_store_id uuid;
  v_operation_id uuid;
  v_operation_request uuid;
  v_operation_type text;
  v_operation_result jsonb;
  v_currency text;
  v_precision smallint;
  v_profile_status text;
  v_ownership_mode text;
  v_valuation_method text;
  v_payload jsonb;
  v_payload_hash text;
  v_existing record;
  v_cost_allocation_id uuid;
  v_event record;
  v_layer record;
  v_remaining bigint;
  v_take bigint;
  v_take_value numeric(24,6);
  v_total_value numeric(24,6) := 0;
  v_entry_id uuid := pg_catalog.gen_random_uuid();
  v_inventory_account uuid;
  v_inventory_code text;
  v_inventory_name text;
  v_transit_account uuid;
  v_transit_code text;
  v_transit_name text;
  v_allocations jsonb := '[]'::jsonb;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501'; END IF;
  IF p_order_id IS NULL OR p_order_id<=0 OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'DISPATCH_COST_POST_PARAMETERS_REQUIRED' USING ERRCODE='22023';
  END IF;

  SELECT o.store_id INTO v_store_id
  FROM public.orders o
  WHERE o.id=p_order_id
  FOR SHARE;
  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'ORDER_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT op.id,op.request_id,op.operation_type,op.result
    INTO v_operation_id,v_operation_request,v_operation_type,v_operation_result
  FROM public.order_inventory_operations op
  WHERE op.store_id=v_store_id AND op.request_id=p_request_id
    AND op.request_payload->>'order_id'=p_order_id::text
  FOR UPDATE;
  IF NOT FOUND OR v_store_id IS NULL THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_FOUND' USING ERRCODE='P0002';
  END IF;
  IF v_operation_type<>'fulfill' OR v_operation_request IS DISTINCT FROM p_request_id
     OR v_operation_result->>'status' IS DISTINCT FROM 'completed' THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_COMPLETED_OR_REQUEST_MISMATCH'
      USING ERRCODE='55000';
  END IF;
  IF NOT private.store_has_permission(v_store_id,'accounting.cost_layer.post') THEN
    RAISE EXCEPTION 'SELLER_COST_LAYER_POST_PERMISSION_REQUIRED' USING ERRCODE='42501';
  END IF;

  SELECT p.functional_currency,p.minor_unit_precision,p.status,
         p.inventory_ownership_mode,p.valuation_method
    INTO v_currency,v_precision,v_profile_status,v_ownership_mode,v_valuation_method
  FROM private.seller_accounting_profiles p
  WHERE p.store_id=v_store_id
  FOR SHARE;
  IF NOT FOUND OR v_profile_status<>'active'
     OR v_ownership_mode<>'seller_owned_only' OR v_valuation_method<>'FIFO' THEN
    RAISE EXCEPTION 'SELLER_ACCOUNTING_PROFILE_NOT_READY_FOR_FIFO'
      USING ERRCODE='55000';
  END IF;

  SELECT pg_catalog.jsonb_build_object(
    'operation_id',v_operation_id,
    'request_id',p_request_id,
    'allocations',pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'allocation_id',e.allocation_id,'order_id',e.order_id,'quantity',e.quantity
      ) ORDER BY e.allocation_id
    )
  ) INTO v_payload
  FROM public.order_inventory_allocation_events e
  WHERE e.operation_id=v_operation_id AND e.store_id=v_store_id
    AND e.event_type='fulfilled';
  IF pg_catalog.jsonb_typeof(v_payload->'allocations') IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_array_length(v_payload->'allocations')=0 THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_HAS_NO_FULFILLED_ALLOCATIONS'
      USING ERRCODE='55000';
  END IF;
  v_payload_hash:=pg_catalog.md5(v_payload::text);

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_store_id::text || ':seller_dispatch_issue:' || p_request_id::text,0)
  );

  SELECT e.id,e.payload_hash,e.status INTO v_existing
  FROM private.seller_journal_entries e
  WHERE e.store_id=v_store_id AND e.idempotency_key=p_request_id;
  IF FOUND THEN
    IF v_existing.payload_hash IS DISTINCT FROM v_payload_hash
       OR v_existing.status<>'posted' THEN
      RAISE EXCEPTION 'SELLER_DISPATCH_COST_IDEMPOTENCY_MISMATCH' USING ERRCODE='22023';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'success',true,'journal_entry_id',v_existing.id,'currency',v_currency,
      'total_value',(SELECT coalesce(sum(l.debit_amount),0)
                     FROM private.seller_journal_lines l
                     WHERE l.store_id=v_store_id AND l.journal_entry_id=v_existing.id),
      'replayed',true
    );
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.seller_journal_entries e
    WHERE e.store_id=v_store_id AND e.source_type='dispatch_issue'
      AND e.source_id=v_operation_id
  ) THEN
    RAISE EXCEPTION 'FULFILLMENT_OPERATION_ALREADY_COSTED_WITH_DIFFERENT_KEY'
      USING ERRCODE='22023';
  END IF;

  SELECT a.id,a.account_code,a.account_name
    INTO v_inventory_account,v_inventory_code,v_inventory_name
  FROM private.seller_ledger_accounts a
  WHERE a.store_id=v_store_id AND a.semantic_key='seller_inventory'
    AND a.account_type='asset' AND a.normal_balance='debit' AND a.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'SELLER_INVENTORY_ACCOUNT_MAPPING_MISSING' USING ERRCODE='55000'; END IF;

  SELECT a.id,a.account_code,a.account_name
    INTO v_transit_account,v_transit_code,v_transit_name
  FROM private.seller_ledger_accounts a
  WHERE a.store_id=v_store_id AND a.semantic_key='seller_inventory_in_transit'
    AND a.account_type='asset' AND a.normal_balance='debit' AND a.is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'SELLER_INVENTORY_IN_TRANSIT_ACCOUNT_MAPPING_MISSING' USING ERRCODE='55000'; END IF;

  -- Stable order: product/location/allocation first, then FIFO layer received_at/id.
  FOR v_event IN
    SELECT e.allocation_id,e.order_id,e.quantity,a.location_id,a.product_id,a.fulfilled_quantity
    FROM public.order_inventory_allocation_events e
    JOIN public.order_item_inventory_allocations a
      ON a.id=e.allocation_id AND a.order_id=e.order_id AND a.store_id=e.store_id
    WHERE e.operation_id=v_operation_id AND e.store_id=v_store_id AND e.event_type='fulfilled'
    ORDER BY a.product_id,a.location_id,e.allocation_id
    FOR UPDATE OF a
  LOOP
    IF v_event.quantity<=0 OR v_event.quantity>v_event.fulfilled_quantity THEN
      RAISE EXCEPTION 'INVALID_FULFILLED_ALLOCATION_QUANTITY';
    END IF;
    v_remaining:=v_event.quantity;

    FOR v_layer IN
      SELECT l.id,l.unit_cost,l.currency,b.remaining_quantity,b.remaining_value
      FROM private.inventory_cost_layers l
      JOIN private.inventory_cost_layer_balances b
        ON b.cost_layer_id=l.id AND b.store_id=l.store_id
      WHERE l.store_id=v_store_id AND l.location_id=v_event.location_id
        AND l.product_id=v_event.product_id AND l.layer_kind='saleable'
        AND l.currency=v_currency AND b.remaining_quantity>0
      ORDER BY l.received_at,l.id
      FOR UPDATE OF b
    LOOP
      EXIT WHEN v_remaining=0;
      v_take:=least(v_remaining,v_layer.remaining_quantity);
      IF v_take=v_layer.remaining_quantity THEN
        v_take_value:=v_layer.remaining_value;
      ELSE
        v_take_value:=pg_catalog.round(
          v_layer.remaining_value * v_take::numeric / v_layer.remaining_quantity::numeric,
          v_precision
        );
      END IF;
      IF v_take_value<0 OR v_take_value>v_layer.remaining_value THEN
        RAISE EXCEPTION 'FIFO_LAYER_VALUE_ALLOCATION_INVALID' USING ERRCODE='23514';
      END IF;

      UPDATE private.inventory_cost_layer_balances b
      SET remaining_quantity=b.remaining_quantity-v_take,
          remaining_value=b.remaining_value-v_take_value,
          updated_at=pg_catalog.now()
      WHERE b.store_id=v_store_id AND b.cost_layer_id=v_layer.id;

      INSERT INTO private.inventory_cost_allocations(
        store_id,dispatch_operation_id,order_id,allocation_id,cost_layer_id,
        quantity,allocated_value,currency,request_id,created_by
      ) VALUES (
        v_store_id,v_operation_id,v_event.order_id,v_event.allocation_id,v_layer.id,
        v_take,v_take_value,v_currency,p_request_id,v_actor
      ) RETURNING id INTO v_cost_allocation_id;

      INSERT INTO private.inventory_cost_allocation_balances(
        store_id,allocation_id,remaining_quantity,remaining_value
      ) VALUES (v_store_id,v_cost_allocation_id,v_take,v_take_value);

      v_total_value:=v_total_value+v_take_value;
      v_remaining:=v_remaining-v_take;
      v_allocations:=v_allocations || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object(
          'allocation_id',v_event.allocation_id,'cost_layer_id',v_layer.id,
          'quantity',v_take,'allocated_value',v_take_value
        )
      );
    END LOOP;

    IF v_remaining>0 THEN
      RAISE EXCEPTION 'INSUFFICIENT_FIFO_COST_LAYER_QUANTITY: allocation %, remaining %',
        v_event.allocation_id,v_remaining USING ERRCODE='23514';
    END IF;
  END LOOP;

  IF v_total_value<=0 THEN
    RAISE EXCEPTION 'FIFO_DISPATCH_COST_MUST_BE_POSITIVE' USING ERRCODE='23514';
  END IF;

  INSERT INTO private.seller_journal_entries(
    id,store_id,source_type,source_id,idempotency_key,payload_hash,currency,
    status,description,created_by
  ) VALUES (
    v_entry_id,v_store_id,'dispatch_issue',v_operation_id,p_request_id,v_payload_hash,
    v_currency,'draft','Warehouse issue to seller inventory in transit',v_actor
  );

  INSERT INTO private.seller_journal_lines(
    store_id,journal_entry_id,account_id,line_number,debit_amount,credit_amount,currency,
    account_code_snapshot,account_name_snapshot,semantic_key_snapshot,description
  ) VALUES
    (v_store_id,v_entry_id,v_transit_account,1,v_total_value,0,v_currency,
     v_transit_code,v_transit_name,'seller_inventory_in_transit','Inventory in transit at FIFO carrying value'),
    (v_store_id,v_entry_id,v_inventory_account,2,0,v_total_value,v_currency,
     v_inventory_code,v_inventory_name,'seller_inventory','Reclassify seller inventory to in-transit');

  UPDATE private.seller_journal_entries
  SET status='posted',total_debits=v_total_value,total_credits=v_total_value,posted_at=pg_catalog.now()
  WHERE id=v_entry_id AND store_id=v_store_id AND status='draft';

  RETURN pg_catalog.jsonb_build_object(
    'success',true,'journal_entry_id',v_entry_id,'operation_id',v_operation_id,
    'currency',v_currency,'total_value',v_total_value,
    'allocations',v_allocations,'replayed',false
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.seller_post_dispatch_inventory_issue(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- Preserve the existing client RPC name while making physical fulfillment and seller
-- value reclassification one database transaction. A cost-layer failure rolls back
-- the original quantity fulfillment as well.
ALTER FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  RENAME TO seller_complete_order_with_inventory_fulfillment_quantity_only;

CREATE OR REPLACE FUNCTION public.seller_complete_order_with_inventory_fulfillment(
  p_order_id bigint,
  p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $wrapper$
DECLARE
  v_fulfillment_result jsonb;
  v_cost_result jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501';
  END IF;

  v_fulfillment_result :=
    public.seller_complete_order_with_inventory_fulfillment_quantity_only(p_order_id,p_request_id);
  v_cost_result :=
    public.seller_post_dispatch_inventory_issue(p_order_id,p_request_id);

  RETURN v_fulfillment_result ||
    pg_catalog.jsonb_build_object('seller_inventory_issue',v_cost_result);
END;
$wrapper$;

REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment_quantity_only(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_complete_order_with_inventory_fulfillment(bigint,uuid)
  TO authenticated;

COMMENT ON TABLE private.inventory_cost_layers IS
  'Immutable seller-owned FIFO receipt valuation layers. Only saleable layers may be issued to inventory-in-transit.';
COMMENT ON TABLE private.inventory_cost_allocations IS
  'Immutable exact FIFO slices issued from receipt cost layers to a fulfilled order allocation.';
COMMENT ON FUNCTION public.seller_post_dispatch_inventory_issue(bigint,uuid) IS
  'Reclassifies FIFO carrying value from seller inventory to inventory-in-transit after physical fulfillment. It does not recognize COGS or change physical stock quantities.';

COMMIT;