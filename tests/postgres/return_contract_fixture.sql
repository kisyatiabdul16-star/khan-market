-- Ephemeral PostgreSQL contract fixture only. NOT a production migration.
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE anon NOLOGIN;
CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE FUNCTION auth.uid() RETURNS uuid
LANGUAGE sql STABLE
SET search_path = ''
AS $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;

CREATE TABLE private.store_permissions (
  store_id uuid NOT NULL,
  actor_id uuid NOT NULL,
  can_inspect boolean NOT NULL DEFAULT false,
  can_restock boolean NOT NULL DEFAULT false,
  PRIMARY KEY (store_id, actor_id)
);
CREATE TABLE private.deliveries (
  id uuid PRIMARY KEY, store_id uuid NOT NULL, order_id bigint NOT NULL,
  status text NOT NULL CHECK (status IN ('in_transit','returned','delivered','cancelled'))
);
CREATE TABLE private.allocations (
  id uuid PRIMARY KEY, store_id uuid NOT NULL, order_id bigint NOT NULL,
  fulfilled_quantity bigint NOT NULL CHECK (fulfilled_quantity >= 0)
);
CREATE TABLE private.delivery_items (
  id uuid PRIMARY KEY, delivery_id uuid NOT NULL REFERENCES private.deliveries(id),
  store_id uuid NOT NULL, order_id bigint NOT NULL,
  allocation_id uuid NOT NULL REFERENCES private.allocations(id),
  quantity bigint NOT NULL CHECK (quantity > 0)
);
CREATE TABLE private.inventory_balances (
  store_id uuid NOT NULL, allocation_id uuid NOT NULL,
  on_hand_units bigint NOT NULL CHECK (on_hand_units >= 0),
  reserved_units bigint NOT NULL DEFAULT 0 CHECK (reserved_units >= 0),
  blocked_units bigint NOT NULL DEFAULT 0 CHECK (blocked_units >= 0),
  available_units bigint GENERATED ALWAYS AS (on_hand_units-reserved_units-blocked_units) STORED,
  PRIMARY KEY (store_id, allocation_id),
  CHECK (reserved_units + blocked_units <= on_hand_units)
);
CREATE TABLE private.return_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  store_id uuid NOT NULL, request_id uuid NOT NULL,
  delivery_id uuid NOT NULL, delivery_item_id uuid NOT NULL,
  allocation_id uuid NOT NULL, good_quantity bigint NOT NULL,
  damaged_quantity bigint NOT NULL, lost_quantity bigint NOT NULL,
  payload_hash text NOT NULL, actor_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (store_id, request_id),
  CHECK (good_quantity >= 0 AND damaged_quantity >= 0 AND lost_quantity >= 0),
  CHECK (good_quantity + damaged_quantity + lost_quantity > 0)
);
CREATE INDEX return_events_item_idx ON private.return_events(store_id, delivery_item_id, created_at);
CREATE INDEX return_events_allocation_idx ON private.return_events(store_id, allocation_id, delivery_item_id);

CREATE TABLE private.inventory_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  store_id uuid NOT NULL, request_id uuid NOT NULL,
  allocation_id uuid NOT NULL, movement_type text NOT NULL CHECK (movement_type IN ('return')),
  on_hand_before bigint NOT NULL, on_hand_delta bigint NOT NULL, on_hand_after bigint NOT NULL,
  blocked_before bigint NOT NULL, blocked_delta bigint NOT NULL, blocked_after bigint NOT NULL,
  UNIQUE (store_id, request_id),
  CHECK (on_hand_after = on_hand_before + on_hand_delta),
  CHECK (blocked_after = blocked_before + blocked_delta)
);
CREATE FUNCTION private.reject_movement_mutation() RETURNS trigger
LANGUAGE plpgsql SET search_path = ''
AS $$ BEGIN RAISE EXCEPTION 'inventory movements are append-only'; END $$;
CREATE TRIGGER inventory_movements_append_only
BEFORE UPDATE OR DELETE ON private.inventory_movements
FOR EACH ROW EXECUTE FUNCTION private.reject_movement_mutation();

ALTER TABLE private.return_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.return_events, private.inventory_movements, private.inventory_balances,
  private.deliveries, private.delivery_items, private.allocations, private.store_permissions
  FROM PUBLIC, anon, authenticated;

CREATE FUNCTION private.inspect_delivery_return(
  p_store_id uuid, p_delivery_id uuid, p_delivery_item_id uuid,
  p_allocation_id uuid, p_request_id uuid,
  p_good bigint, p_damaged bigint, p_lost bigint
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_hash text;
  v_existing private.return_events%ROWTYPE;
  v_event_id uuid;
  v_delivery_status text;
  v_item_quantity bigint;
  v_already bigint;
  v_balance private.inventory_balances%ROWTYPE;
  v_on_delta bigint := p_good + p_damaged;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'authentication required'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.store_permissions sp
    WHERE sp.store_id=p_store_id AND sp.actor_id=v_actor
      AND sp.can_inspect AND sp.can_restock
  ) THEN RAISE EXCEPTION 'return permission denied'; END IF;
  IF p_good < 0 OR p_damaged < 0 OR p_lost < 0
     OR p_good + p_damaged + p_lost <= 0 THEN
    RAISE EXCEPTION 'invalid inspection quantities';
  END IF;
  v_hash := md5(concat_ws('|',p_store_id,p_delivery_id,p_delivery_item_id,p_allocation_id,p_good,p_damaged,p_lost));

  PERFORM pg_advisory_xact_lock(hashtextextended(p_store_id::text || p_request_id::text,0));
  SELECT * INTO v_existing FROM private.return_events
   WHERE store_id=p_store_id AND request_id=p_request_id;
  IF FOUND THEN
    IF v_existing.payload_hash <> v_hash THEN RAISE EXCEPTION 'idempotency payload mismatch'; END IF;
    RETURN v_existing.id;
  END IF;

  SELECT d.status INTO v_delivery_status
  FROM private.deliveries d
  WHERE d.id=p_delivery_id AND d.store_id=p_store_id
  FOR UPDATE;
  IF NOT FOUND OR v_delivery_status <> 'returned' THEN
    RAISE EXCEPTION 'delivery not returned or outside store';
  END IF;
  SELECT di.quantity INTO v_item_quantity
  FROM private.delivery_items di
  WHERE di.id=p_delivery_item_id AND di.delivery_id=p_delivery_id
    AND di.store_id=p_store_id AND di.allocation_id=p_allocation_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'delivery item scope mismatch'; END IF;
  PERFORM 1 FROM private.allocations a
   WHERE a.id=p_allocation_id AND a.store_id=p_store_id
     AND a.order_id=(SELECT d.order_id FROM private.deliveries d WHERE d.id=p_delivery_id)
   FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'allocation scope mismatch'; END IF;

  SELECT coalesce(sum(e.good_quantity+e.damaged_quantity+e.lost_quantity),0)
  INTO v_already FROM private.return_events e
  WHERE e.store_id=p_store_id AND e.delivery_item_id=p_delivery_item_id;
  IF v_already + p_good+p_damaged+p_lost > v_item_quantity THEN
    RAISE EXCEPTION 'inspection exceeds delivered quantity';
  END IF;

  SELECT * INTO v_balance FROM private.inventory_balances b
  WHERE b.store_id=p_store_id AND b.allocation_id=p_allocation_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'inventory balance missing'; END IF;

  INSERT INTO private.return_events(store_id,request_id,delivery_id,delivery_item_id,
    allocation_id,good_quantity,damaged_quantity,lost_quantity,payload_hash,actor_id)
  VALUES(p_store_id,p_request_id,p_delivery_id,p_delivery_item_id,p_allocation_id,
    p_good,p_damaged,p_lost,v_hash,v_actor)
  RETURNING id INTO v_event_id;

  UPDATE private.inventory_balances
  SET on_hand_units=on_hand_units+v_on_delta,
      blocked_units=blocked_units+p_damaged
  WHERE store_id=p_store_id AND allocation_id=p_allocation_id;

  INSERT INTO private.inventory_movements(store_id,request_id,allocation_id,movement_type,
    on_hand_before,on_hand_delta,on_hand_after,blocked_before,blocked_delta,blocked_after)
  VALUES(p_store_id,p_request_id,p_allocation_id,'return',
    v_balance.on_hand_units,v_on_delta,v_balance.on_hand_units+v_on_delta,
    v_balance.blocked_units,p_damaged,v_balance.blocked_units+p_damaged);
  RETURN v_event_id;
END $$;

REVOKE ALL ON FUNCTION private.inspect_delivery_return(uuid,uuid,uuid,uuid,uuid,bigint,bigint,bigint) FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.inspect_delivery_return(uuid,uuid,uuid,uuid,uuid,bigint,bigint,bigint) TO authenticated;
