-- Disposable fixture for compiling and exercising the exact return-capacity RPC draft.
-- TEST ONLY. This is not a copy of the complete Supabase database.
DO $r$ BEGIN CREATE ROLE authenticated NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $r$;
DO $r$ BEGIN CREATE ROLE anon NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $r$;
CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS private;

CREATE FUNCTION auth.uid() RETURNS uuid
LANGUAGE sql STABLE SET search_path=''
AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;

CREATE TABLE public.orders(
 id bigint PRIMARY KEY, store_id uuid NOT NULL, status text NOT NULL
);
CREATE TABLE public.order_items(
 id bigint PRIMARY KEY, order_id bigint NOT NULL, product_name_snapshot text NOT NULL
);
CREATE TABLE public.order_item_inventory_allocations(
 id uuid PRIMARY KEY, order_id bigint NOT NULL, store_id uuid NOT NULL,
 order_item_id bigint NOT NULL, fulfilled_quantity bigint NOT NULL CHECK(fulfilled_quantity>=0),
 UNIQUE(id,order_id,store_id),
 FOREIGN KEY(order_id) REFERENCES public.orders(id),
 FOREIGN KEY(order_item_id) REFERENCES public.order_items(id)
);
CREATE TABLE private.store_delivery_partners(
 id uuid PRIMARY KEY, store_id uuid NOT NULL, is_active boolean NOT NULL
);
CREATE TABLE private.order_deliveries(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), order_id bigint NOT NULL, store_id uuid NOT NULL,
 partner_id uuid, status text NOT NULL, tracking_reference text, tracking_url text,
 driver_name text, driver_phone text, dispatch_note text,
 estimated_delivery_at timestamptz, created_by uuid
);
CREATE TABLE private.order_delivery_items(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), delivery_id uuid NOT NULL,
 order_id bigint NOT NULL, store_id uuid NOT NULL, allocation_id uuid NOT NULL,
 quantity bigint NOT NULL CHECK(quantity>0)
);
CREATE TABLE private.order_delivery_events(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), delivery_id uuid NOT NULL,
 order_id bigint NOT NULL, store_id uuid NOT NULL, request_id uuid NOT NULL,
 event_type text NOT NULL, to_status text, note text, performed_by uuid, metadata jsonb,
 UNIQUE(store_id,request_id)
);
CREATE TABLE private.order_delivery_return_inspections(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), store_id uuid NOT NULL,
 order_id bigint NOT NULL, allocation_id uuid NOT NULL,
 good_quantity bigint NOT NULL CHECK(good_quantity>=0),
 UNIQUE(store_id,id)
);
CREATE FUNCTION private.store_has_permission(p_store_id uuid,p_permission text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$ SELECT auth.uid() IS NOT NULL AND p_store_id IS NOT NULL
 AND p_permission='delivery.manage' $$;

INSERT INTO auth.users(id) SELECT '20000000-0000-0000-0000-000000000002'
WHERE to_regclass('auth.users') IS NULL;
