-- Minimal live-schema-compatible PostgreSQL fixture. TEST ONLY; never a production migration.
DO $role$
BEGIN
  CREATE ROLE authenticated NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END $role$;
DO $role$
BEGIN
  CREATE ROLE anon NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END $role$;
CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE TABLE auth.users(id uuid PRIMARY KEY);
CREATE FUNCTION auth.uid() RETURNS uuid
LANGUAGE sql STABLE SET search_path = ''
AS $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;

CREATE TABLE public.stores(id uuid PRIMARY KEY, owner_id uuid NOT NULL REFERENCES auth.users(id));
CREATE TABLE public.orders(id bigint NOT NULL, store_id uuid NOT NULL REFERENCES public.stores(id),
  status text NOT NULL, PRIMARY KEY(id), UNIQUE(id,store_id));
CREATE TABLE public.inventory_locations(id uuid PRIMARY KEY, store_id uuid NOT NULL REFERENCES public.stores(id),
  UNIQUE(store_id,id));
CREATE TABLE public.products(id bigint NOT NULL, store_id uuid NOT NULL REFERENCES public.stores(id),
  product_name text NOT NULL, PRIMARY KEY(id), UNIQUE(store_id,id));
CREATE TABLE public.order_item_inventory_allocations(
  id uuid PRIMARY KEY, order_id bigint NOT NULL, store_id uuid NOT NULL,
  location_id uuid NOT NULL, product_id bigint NOT NULL,
  allocated_quantity bigint NOT NULL CHECK(allocated_quantity>0),
  released_quantity bigint NOT NULL DEFAULT 0 CHECK(released_quantity>=0),
  fulfilled_quantity bigint NOT NULL DEFAULT 0 CHECK(fulfilled_quantity>=0),
  UNIQUE(id,order_id,store_id),
  FOREIGN KEY(order_id,store_id) REFERENCES public.orders(id,store_id),
  FOREIGN KEY(store_id,location_id) REFERENCES public.inventory_locations(store_id,id),
  FOREIGN KEY(store_id,product_id) REFERENCES public.products(store_id,id),
  CHECK(released_quantity+fulfilled_quantity<=allocated_quantity)
);
CREATE TABLE private.order_deliveries(
  id uuid PRIMARY KEY, order_id bigint NOT NULL, store_id uuid NOT NULL,
  status text NOT NULL CHECK(status IN ('planned','assigned','handed_over','in_transit',
    'out_for_delivery','delivered','delivery_failed','returned','cancelled')),
  UNIQUE(id,order_id,store_id),
  FOREIGN KEY(order_id,store_id) REFERENCES public.orders(id,store_id)
);
CREATE TABLE private.order_delivery_items(
  id uuid PRIMARY KEY, delivery_id uuid NOT NULL, order_id bigint NOT NULL,
  store_id uuid NOT NULL, allocation_id uuid NOT NULL, quantity bigint NOT NULL CHECK(quantity>0),
  UNIQUE(delivery_id,allocation_id),
  FOREIGN KEY(delivery_id,order_id,store_id)
    REFERENCES private.order_deliveries(id,order_id,store_id),
  FOREIGN KEY(allocation_id,order_id,store_id)
    REFERENCES public.order_item_inventory_allocations(id,order_id,store_id)
);
CREATE TABLE public.inventory_balances(
  id uuid PRIMARY KEY, store_id uuid NOT NULL, location_id uuid NOT NULL, product_id bigint NOT NULL,
  on_hand_units bigint NOT NULL CHECK(on_hand_units>=0),
  reserved_units bigint NOT NULL CHECK(reserved_units>=0),
  blocked_units bigint NOT NULL CHECK(blocked_units>=0),
  available_units bigint GENERATED ALWAYS AS (on_hand_units-reserved_units-blocked_units) STORED,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(location_id,product_id),
  FOREIGN KEY(store_id,location_id) REFERENCES public.inventory_locations(store_id,id),
  FOREIGN KEY(store_id,product_id) REFERENCES public.products(store_id,id),
  CHECK(reserved_units+blocked_units<=on_hand_units)
);
CREATE TABLE public.inventory_movements(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), store_id uuid NOT NULL,
  location_id uuid NOT NULL, product_id bigint NOT NULL,
  movement_type text NOT NULL CHECK(movement_type IN ('opening','receipt','adjustment',
    'reservation','reservation_release','transfer_out','transfer_in','block','unblock',
    'damage','return','fulfillment','loss','sale')),
  on_hand_delta bigint NOT NULL, reserved_delta bigint NOT NULL, blocked_delta bigint NOT NULL,
  on_hand_before bigint NOT NULL, on_hand_after bigint NOT NULL,
  reserved_before bigint NOT NULL, reserved_after bigint NOT NULL,
  blocked_before bigint NOT NULL, blocked_after bigint NOT NULL,
  request_id uuid NOT NULL, reference_type text, reference_id text, description text,
  created_by uuid REFERENCES auth.users(id), created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(store_id,request_id),
  FOREIGN KEY(store_id,location_id) REFERENCES public.inventory_locations(store_id,id),
  FOREIGN KEY(store_id,product_id) REFERENCES public.products(store_id,id),
  CHECK(on_hand_after=on_hand_before+on_hand_delta),
  CHECK(reserved_after=reserved_before+reserved_delta),
  CHECK(blocked_after=blocked_before+blocked_delta),
  CHECK((reserved_before+blocked_before)<=on_hand_before),
  CHECK((reserved_after+blocked_after)<=on_hand_after),
  CHECK(on_hand_before>=0 AND on_hand_after>=0 AND reserved_before>=0 AND reserved_after>=0
    AND blocked_before>=0 AND blocked_after>=0),
  CHECK(on_hand_delta<>0 OR reserved_delta<>0 OR blocked_delta<>0
    OR movement_type IN ('opening','adjustment','loss'))
);
CREATE FUNCTION private.reject_inventory_movement_mutation() RETURNS trigger
LANGUAGE plpgsql SET search_path=''
AS $$ BEGIN RAISE EXCEPTION 'inventory movements are append-only'; END $$;
CREATE TRIGGER inventory_movements_append_only BEFORE UPDATE OR DELETE
ON public.inventory_movements FOR EACH ROW EXECUTE FUNCTION private.reject_inventory_movement_mutation();

CREATE TABLE private.store_permission_catalog(
  permission_key text PRIMARY KEY, description text NOT NULL, is_active boolean NOT NULL DEFAULT true
);
CREATE TABLE private.store_role_permissions(
  role_name text NOT NULL, permission_key text NOT NULL REFERENCES private.store_permission_catalog(permission_key),
  PRIMARY KEY(role_name,permission_key)
);
CREATE TABLE public.store_members(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), store_id uuid NOT NULL REFERENCES public.stores(id),
  user_id uuid NOT NULL REFERENCES auth.users(id), role text NOT NULL, status text NOT NULL
);
INSERT INTO private.store_permission_catalog(permission_key,description) VALUES
('delivery.return.inspect','Inspect returned delivery quantities'),
('inventory.return.restock','Post inspected return quantities to inventory');

CREATE FUNCTION private.store_has_permission(p_store_id uuid,p_permission text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
SELECT CASE
 WHEN auth.uid() IS NULL OR p_store_id IS NULL OR p_permission IS NULL THEN FALSE
 WHEN NOT EXISTS(SELECT 1 FROM private.store_permission_catalog pc
   WHERE pc.permission_key=p_permission AND pc.is_active) THEN FALSE
 WHEN EXISTS(SELECT 1 FROM public.stores s WHERE s.id=p_store_id AND s.owner_id=auth.uid()) THEN TRUE
 ELSE EXISTS(
   SELECT 1 FROM public.store_members m
   JOIN private.store_role_permissions rp ON rp.role_name=m.role
   JOIN private.store_permission_catalog pc ON pc.permission_key=rp.permission_key
   WHERE m.store_id=p_store_id AND m.user_id=auth.uid() AND m.status='active'
     AND rp.permission_key=p_permission AND pc.is_active)
END
$$;

CREATE TABLE private.order_delivery_return_inspections(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  store_id uuid NOT NULL, delivery_id uuid NOT NULL, order_id bigint NOT NULL,
  delivery_item_id uuid NOT NULL, allocation_id uuid NOT NULL, request_id uuid NOT NULL,
  good_quantity bigint NOT NULL CHECK(good_quantity>=0),
  damaged_quantity bigint NOT NULL CHECK(damaged_quantity>=0),
  lost_quantity bigint NOT NULL CHECK(lost_quantity>=0),
  payload_hash text NOT NULL, inspected_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(store_id,request_id),
  FOREIGN KEY(delivery_id,order_id,store_id)
    REFERENCES private.order_deliveries(id,order_id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY(allocation_id,order_id,store_id)
    REFERENCES public.order_item_inventory_allocations(id,order_id,store_id) ON DELETE RESTRICT,
  FOREIGN KEY(delivery_item_id) REFERENCES private.order_delivery_items(id) ON DELETE RESTRICT,
  CHECK(good_quantity+damaged_quantity+lost_quantity>0)
);
CREATE INDEX return_inspections_item_idx
  ON private.order_delivery_return_inspections(store_id,delivery_item_id,created_at);
CREATE INDEX return_inspections_allocation_idx
  ON private.order_delivery_return_inspections(store_id,allocation_id,delivery_item_id);
ALTER TABLE private.order_delivery_return_inspections ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.order_delivery_return_inspections FROM PUBLIC,anon,authenticated;
REVOKE ALL ON public.inventory_balances,public.inventory_movements FROM anon,authenticated;

CREATE FUNCTION public.seller_inspect_order_delivery_return(
  p_delivery_id uuid,p_delivery_item_id uuid,p_request_id uuid,
  p_good_quantity bigint,p_damaged_quantity bigint,p_lost_quantity bigint
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE
  v_actor uuid:=auth.uid(); v_store_id uuid; v_order_id bigint; v_status text;
  v_allocation_id uuid; v_item_store uuid; v_item_order bigint; v_item_quantity bigint;
  v_location_id uuid; v_product_id bigint; v_already bigint;
  v_balance public.inventory_balances%ROWTYPE; v_existing private.order_delivery_return_inspections%ROWTYPE;
  v_hash text; v_event_id uuid; v_on_delta bigint;
BEGIN
  IF v_actor IS NULL THEN RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='42501'; END IF;
  IF p_delivery_id IS NULL OR p_delivery_item_id IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'RETURN_REQUIRED_FIELDS_MISSING' USING ERRCODE='22023';
  END IF;
  IF p_good_quantity<0 OR p_damaged_quantity<0 OR p_lost_quantity<0
    OR p_good_quantity+p_damaged_quantity+p_lost_quantity<=0 THEN
    RAISE EXCEPTION 'RETURN_QUANTITIES_INVALID' USING ERRCODE='22023';
  END IF;

  SELECT d.store_id,d.order_id,d.status INTO v_store_id,v_order_id,v_status
  FROM private.order_deliveries d WHERE d.id=p_delivery_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'DELIVERY_NOT_FOUND'; END IF;
  IF NOT private.store_has_permission(v_store_id,'delivery.return.inspect')
    OR NOT private.store_has_permission(v_store_id,'inventory.return.restock') THEN
    RAISE EXCEPTION 'RETURN_PERMISSION_DENIED' USING ERRCODE='42501';
  END IF;
  IF v_status<>'returned' THEN RAISE EXCEPTION 'DELIVERY_NOT_RETURNED'; END IF;

  v_hash:=md5(jsonb_build_object('delivery_id',p_delivery_id,'delivery_item_id',p_delivery_item_id,
    'good',p_good_quantity,'damaged',p_damaged_quantity,'lost',p_lost_quantity)::text);
  PERFORM pg_advisory_xact_lock(hashtextextended(v_store_id::text||':'||p_request_id::text,0));
  SELECT * INTO v_existing FROM private.order_delivery_return_inspections
  WHERE store_id=v_store_id AND request_id=p_request_id;
  IF FOUND THEN
    IF v_existing.payload_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'RETURN_REQUEST_ID_PAYLOAD_MISMATCH' USING ERRCODE='22023';
    END IF;
    RETURN jsonb_build_object('success',true,'inspection_id',v_existing.id,'replayed',true);
  END IF;

  SELECT di.allocation_id,di.store_id,di.order_id,di.quantity
  INTO v_allocation_id,v_item_store,v_item_order,v_item_quantity
  FROM private.order_delivery_items di
  WHERE di.id=p_delivery_item_id AND di.delivery_id=p_delivery_id
    AND di.store_id=v_store_id AND di.order_id=v_order_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'DELIVERY_ITEM_SCOPE_MISMATCH'; END IF;

  SELECT a.location_id,a.product_id INTO v_location_id,v_product_id
  FROM public.order_item_inventory_allocations a
  WHERE a.id=v_allocation_id AND a.order_id=v_order_id AND a.store_id=v_store_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ALLOCATION_SCOPE_MISMATCH'; END IF;

  SELECT coalesce(sum(i.good_quantity+i.damaged_quantity+i.lost_quantity),0)
  INTO v_already FROM private.order_delivery_return_inspections i
  WHERE i.store_id=v_store_id AND i.delivery_item_id=p_delivery_item_id;
  IF v_already+p_good_quantity+p_damaged_quantity+p_lost_quantity>v_item_quantity THEN
    RAISE EXCEPTION 'RETURN_INSPECTION_EXCEEDS_DELIVERY_QUANTITY' USING ERRCODE='22023';
  END IF;

  SELECT b.* INTO v_balance FROM public.inventory_balances b
  WHERE b.store_id=v_store_id AND b.location_id=v_location_id AND b.product_id=v_product_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'INVENTORY_BALANCE_NOT_FOUND'; END IF;

  v_on_delta:=p_good_quantity+p_damaged_quantity;
  INSERT INTO private.order_delivery_return_inspections(
    store_id,delivery_id,order_id,delivery_item_id,allocation_id,request_id,
    good_quantity,damaged_quantity,lost_quantity,payload_hash,inspected_by)
  VALUES(v_store_id,p_delivery_id,v_order_id,p_delivery_item_id,v_allocation_id,p_request_id,
    p_good_quantity,p_damaged_quantity,p_lost_quantity,v_hash,v_actor)
  RETURNING id INTO v_event_id;

  UPDATE public.inventory_balances
  SET on_hand_units=on_hand_units+v_on_delta,
      blocked_units=blocked_units+p_damaged_quantity,updated_at=now()
  WHERE id=v_balance.id;

  INSERT INTO public.inventory_movements(
    store_id,location_id,product_id,movement_type,on_hand_delta,reserved_delta,blocked_delta,
    on_hand_before,on_hand_after,reserved_before,reserved_after,blocked_before,blocked_after,
    request_id,reference_type,reference_id,description,created_by)
  VALUES(v_store_id,v_location_id,v_product_id,'return',v_on_delta,0,p_damaged_quantity,
    v_balance.on_hand_units,v_balance.on_hand_units+v_on_delta,
    v_balance.reserved_units,v_balance.reserved_units,
    v_balance.blocked_units,v_balance.blocked_units+p_damaged_quantity,
    p_request_id,'delivery_return_inspection',v_event_id::text,
    'Return inspection for delivery '||p_delivery_id::text,v_actor);

  RETURN jsonb_build_object('success',true,'inspection_id',v_event_id,'replayed',false,
    'good_quantity',p_good_quantity,'damaged_quantity',p_damaged_quantity,'lost_quantity',p_lost_quantity);
END $$;

REVOKE ALL ON FUNCTION public.seller_inspect_order_delivery_return(uuid,uuid,uuid,bigint,bigint,bigint)
FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.seller_inspect_order_delivery_return(uuid,uuid,uuid,bigint,bigint,bigint)
TO authenticated;
