-- Disposable minimal schema for the return-inspection/restock migration draft.
-- NOT a production schema dump. All data is synthetic and created in CI only.
DO $roles$
BEGIN
  CREATE ROLE authenticated NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END
$roles$;
DO $roles$
BEGIN
  CREATE ROLE anon NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END
$roles$;
DO $roles$
BEGIN
  CREATE ROLE service_role NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS private;
CREATE TABLE auth.users(id uuid PRIMARY KEY);

CREATE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE SET search_path = ''
AS $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;

CREATE TABLE public.stores(
  id uuid PRIMARY KEY,
  owner_id uuid NOT NULL REFERENCES auth.users(id)
);
CREATE TABLE public.orders(
  id bigint PRIMARY KEY,
  store_id uuid NOT NULL REFERENCES public.stores(id),
  status text NOT NULL,
  UNIQUE(id,store_id)
);
CREATE TABLE public.order_items(
  id uuid PRIMARY KEY,
  order_id bigint NOT NULL REFERENCES public.orders(id),
  product_name_snapshot text NOT NULL,
  UNIQUE(id,order_id)
);
CREATE TABLE public.products(
  id bigint PRIMARY KEY,
  store_id uuid NOT NULL REFERENCES public.stores(id),
  UNIQUE(store_id,id)
);
CREATE TABLE public.inventory_locations(
  id uuid PRIMARY KEY,
  store_id uuid NOT NULL REFERENCES public.stores(id),
  UNIQUE(store_id,id)
);
CREATE TABLE public.order_item_inventory_allocations(
  id uuid PRIMARY KEY,
  order_item_id uuid NOT NULL,
  order_id bigint NOT NULL,
  store_id uuid NOT NULL,
  location_id uuid NOT NULL,
  product_id bigint NOT NULL,
  allocated_quantity bigint NOT NULL CHECK(allocated_quantity>0),
  released_quantity bigint NOT NULL DEFAULT 0 CHECK(released_quantity>=0),
  fulfilled_quantity bigint NOT NULL DEFAULT 0 CHECK(fulfilled_quantity>=0),
  UNIQUE(id,order_id,store_id),
  FOREIGN KEY(order_item_id,order_id) REFERENCES public.order_items(id,order_id),
  FOREIGN KEY(order_id,store_id) REFERENCES public.orders(id,store_id),
  FOREIGN KEY(store_id,location_id) REFERENCES public.inventory_locations(store_id,id),
  FOREIGN KEY(store_id,product_id) REFERENCES public.products(store_id,id),
  CHECK(released_quantity+fulfilled_quantity<=allocated_quantity)
);
CREATE TABLE private.store_delivery_partners(
  id uuid PRIMARY KEY,
  store_id uuid NOT NULL REFERENCES public.stores(id),
  is_active boolean NOT NULL DEFAULT true,
  UNIQUE(id,store_id)
);
CREATE TABLE private.order_deliveries(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id bigint NOT NULL,
  store_id uuid NOT NULL,
  partner_id uuid,
  status text NOT NULL CHECK(status IN ('planned','assigned','handed_over','in_transit','out_for_delivery','delivered','delivery_failed','returned','cancelled')),
  tracking_reference text,
  tracking_url text,
  driver_name text,
  driver_phone text,
  dispatch_note text,
  estimated_delivery_at timestamptz,
  handed_over_at timestamptz,
  delivered_at timestamptz,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(id,order_id,store_id),
  FOREIGN KEY(order_id,store_id) REFERENCES public.orders(id,store_id),
  FOREIGN KEY(partner_id,store_id) REFERENCES private.store_delivery_partners(id,store_id)
);
CREATE TABLE private.order_delivery_items(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  delivery_id uuid NOT NULL,
  order_id bigint NOT NULL,
  store_id uuid NOT NULL,
  allocation_id uuid NOT NULL,
  quantity bigint NOT NULL CHECK(quantity>0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(delivery_id,allocation_id),
  FOREIGN KEY(delivery_id,order_id,store_id) REFERENCES private.order_deliveries(id,order_id,store_id),
  FOREIGN KEY(allocation_id,order_id,store_id) REFERENCES public.order_item_inventory_allocations(id,order_id,store_id)
);

CREATE TABLE private.order_delivery_events(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  delivery_id uuid NOT NULL,
  order_id bigint NOT NULL,
  store_id uuid NOT NULL,
  request_id uuid NOT NULL,
  event_type text NOT NULL,
  from_status text,
  to_status text,
  note text,
  location_label text,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  performed_by uuid REFERENCES auth.users(id),
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(store_id,request_id),
  FOREIGN KEY(delivery_id,order_id,store_id) REFERENCES private.order_deliveries(id,order_id,store_id)
);

CREATE TABLE public.inventory_balances(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  store_id uuid NOT NULL,
  location_id uuid NOT NULL,
  product_id bigint NOT NULL,
  on_hand_units bigint NOT NULL DEFAULT 0,
  reserved_units bigint NOT NULL DEFAULT 0,
  blocked_units bigint NOT NULL DEFAULT 0,
  available_units bigint GENERATED ALWAYS AS ((on_hand_units-reserved_units)-blocked_units) STORED,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(location_id,product_id),
  FOREIGN KEY(store_id,location_id) REFERENCES public.inventory_locations(store_id,id),
  FOREIGN KEY(store_id,product_id) REFERENCES public.products(store_id,id),
  CHECK(on_hand_units>=0 AND reserved_units>=0 AND blocked_units>=0),
  CHECK(reserved_units+blocked_units<=on_hand_units)
);
CREATE TABLE public.inventory_movements(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  store_id uuid NOT NULL,
  location_id uuid NOT NULL,
  product_id bigint NOT NULL,
  movement_type text NOT NULL CHECK(movement_type IN ('opening','receipt','adjustment','reservation','reservation_release','transfer_out','transfer_in','block','unblock','damage','return','fulfillment','loss','sale')),
  on_hand_delta bigint NOT NULL DEFAULT 0,
  reserved_delta bigint NOT NULL DEFAULT 0,
  blocked_delta bigint NOT NULL DEFAULT 0,
  on_hand_before bigint NOT NULL,
  on_hand_after bigint NOT NULL,
  reserved_before bigint NOT NULL,
  reserved_after bigint NOT NULL,
  blocked_before bigint NOT NULL,
  blocked_after bigint NOT NULL,
  request_id uuid NOT NULL,
  reference_type text,
  reference_id text,
  description text,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(store_id,request_id),
  FOREIGN KEY(store_id,location_id) REFERENCES public.inventory_locations(store_id,id),
  FOREIGN KEY(store_id,product_id) REFERENCES public.products(store_id,id),
  CHECK(on_hand_after=on_hand_before+on_hand_delta),
  CHECK(reserved_after=reserved_before+reserved_delta),
  CHECK(blocked_after=blocked_before+blocked_delta),
  CHECK(on_hand_before>=0 AND on_hand_after>=0 AND reserved_before>=0 AND reserved_after>=0 AND blocked_before>=0 AND blocked_after>=0),
  CHECK(reserved_before+blocked_before<=on_hand_before AND reserved_after+blocked_after<=on_hand_after),
  CHECK(on_hand_delta<>0 OR reserved_delta<>0 OR blocked_delta<>0 OR movement_type IN ('opening','adjustment','loss'))
);
CREATE FUNCTION public.reject_inventory_movement_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path=''
AS $$ BEGIN RAISE EXCEPTION 'INVENTORY_MOVEMENT_APPEND_ONLY' USING ERRCODE='55000'; END $$;
CREATE TRIGGER inventory_movements_append_only
BEFORE UPDATE OR DELETE ON public.inventory_movements
FOR EACH ROW EXECUTE FUNCTION public.reject_inventory_movement_mutation();

CREATE TABLE private.store_permission_catalog(
  permission_key text PRIMARY KEY,
  description text NOT NULL,
  is_active boolean NOT NULL DEFAULT true
);
CREATE TABLE private.store_role_permissions(
  role_name text NOT NULL,
  permission_key text NOT NULL REFERENCES private.store_permission_catalog(permission_key),
  PRIMARY KEY(role_name,permission_key)
);
CREATE TABLE public.store_members(
  store_id uuid NOT NULL REFERENCES public.stores(id),
  user_id uuid NOT NULL REFERENCES auth.users(id),
  role text NOT NULL,
  status text NOT NULL,
  PRIMARY KEY(store_id,user_id)
);
INSERT INTO private.store_permission_catalog(permission_key,description,is_active)
VALUES ('delivery.manage','Manage delivery assignments',true);
INSERT INTO private.store_role_permissions(role_name,permission_key)
VALUES ('inventory_manager','delivery.manage');

CREATE FUNCTION private.store_has_permission(p_store_id uuid,p_permission text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
  SELECT CASE
    WHEN auth.uid() IS NULL OR p_store_id IS NULL OR p_permission IS NULL THEN false
    WHEN NOT EXISTS(SELECT 1 FROM private.store_permission_catalog pc WHERE pc.permission_key=p_permission AND pc.is_active) THEN false
    WHEN EXISTS(SELECT 1 FROM public.stores s WHERE s.id=p_store_id AND s.owner_id=auth.uid()) THEN true
    ELSE EXISTS(
      SELECT 1 FROM public.store_members m
      JOIN private.store_role_permissions rp ON rp.role_name=m.role
      JOIN private.store_permission_catalog pc ON pc.permission_key=rp.permission_key
      WHERE m.store_id=p_store_id AND m.user_id=auth.uid() AND m.status='active'
        AND rp.permission_key=p_permission AND pc.is_active
    )
  END
$$;

CREATE FUNCTION private.prevent_permission_audit_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path=''
AS $$ BEGIN RAISE EXCEPTION 'APPEND_ONLY_TABLE_MUTATION_PROHIBITED' USING ERRCODE='55000'; END $$;
