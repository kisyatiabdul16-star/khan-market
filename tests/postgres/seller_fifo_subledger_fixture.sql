-- Disposable compatibility fixture for seller FIFO/subledger SQL prototype.
-- All values are synthetic; this is not a full live Supabase schema.
DO $r$ BEGIN CREATE ROLE authenticated NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $r$;
DO $r$ BEGIN CREATE ROLE anon NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $r$;
DO $r$ BEGIN CREATE ROLE service_role NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $r$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS private;
CREATE TABLE auth.users(id uuid PRIMARY KEY);
CREATE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE SET search_path=''
AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;

CREATE TABLE public.stores(id uuid PRIMARY KEY,owner_id uuid NOT NULL REFERENCES auth.users(id));
CREATE TABLE public.store_members(
 store_id uuid NOT NULL REFERENCES public.stores(id),
 user_id uuid NOT NULL REFERENCES auth.users(id),
 role text NOT NULL,
 status text NOT NULL,
 PRIMARY KEY(store_id,user_id)
);
CREATE TABLE private.store_permission_catalog(
 permission_key text PRIMARY KEY,description text NOT NULL,is_active boolean NOT NULL DEFAULT true
);
CREATE TABLE private.store_role_permissions(
 role_name text NOT NULL,
 permission_key text NOT NULL REFERENCES private.store_permission_catalog(permission_key),
 PRIMARY KEY(role_name,permission_key)
);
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

CREATE TABLE public.inventory_locations(
 id uuid PRIMARY KEY,store_id uuid NOT NULL REFERENCES public.stores(id),UNIQUE(store_id,id)
);
CREATE TABLE public.products(
 id bigint PRIMARY KEY,store_id uuid NOT NULL REFERENCES public.stores(id),UNIQUE(store_id,id)
);
CREATE TABLE public.orders(
 id bigint PRIMARY KEY,store_id uuid NOT NULL REFERENCES public.stores(id),status text NOT NULL,
 UNIQUE(id,store_id)
);
CREATE TABLE public.order_items(
 id uuid PRIMARY KEY,order_id bigint NOT NULL REFERENCES public.orders(id),UNIQUE(id,order_id)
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
CREATE TABLE public.order_inventory_operations(
 id uuid PRIMARY KEY,
 store_id uuid NOT NULL REFERENCES public.stores(id),
 request_id uuid NOT NULL,
 operation_type text NOT NULL CHECK(operation_type IN ('reserve','release','fulfill','expire')),
 request_payload jsonb NOT NULL CHECK(jsonb_typeof(request_payload)='object'),
 result jsonb NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(result)='object'),
 created_by uuid REFERENCES auth.users(id),
 created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(id,store_id),
 UNIQUE(store_id,request_id)
);
CREATE TABLE public.order_inventory_allocation_events(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 allocation_id uuid NOT NULL,
 order_id bigint NOT NULL,
 store_id uuid NOT NULL,
 operation_id uuid NOT NULL,
 event_type text NOT NULL CHECK(event_type IN ('reserved','released','fulfilled','expired')),
 quantity bigint NOT NULL CHECK(quantity>0),
 reference_id uuid,
 performed_by uuid REFERENCES auth.users(id),
 created_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(operation_id,store_id) REFERENCES public.order_inventory_operations(id,store_id),
 FOREIGN KEY(allocation_id,order_id,store_id) REFERENCES public.order_item_inventory_allocations(id,order_id,store_id)
);

CREATE TABLE public.fulfillment_stub_calls(
 order_id bigint NOT NULL,
 request_id uuid NOT NULL,
 PRIMARY KEY(order_id,request_id)
);
-- Test-only visibility for rollback assertions while exercising the authenticated wrapper.
GRANT SELECT ON public.fulfillment_stub_calls TO authenticated;
CREATE FUNCTION public.seller_complete_order_with_inventory_fulfillment(
 p_order_id bigint,p_request_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $$
DECLARE v_result jsonb;
BEGIN
 SELECT op.result INTO v_result
 FROM public.orders o
 JOIN public.order_inventory_operations op ON op.store_id=o.store_id
 WHERE o.id=p_order_id AND op.request_id=p_request_id
   AND op.request_payload->>'order_id'=p_order_id::text
   AND op.operation_type='fulfill';
 IF NOT FOUND THEN
  RAISE EXCEPTION 'FULFILLMENT_OPERATION_NOT_FOUND' USING ERRCODE='P0002';
 END IF;
 INSERT INTO public.fulfillment_stub_calls(order_id,request_id)
 VALUES(p_order_id,p_request_id)
 ON CONFLICT(order_id,request_id) DO NOTHING;
 RETURN v_result;
END;
$$;
