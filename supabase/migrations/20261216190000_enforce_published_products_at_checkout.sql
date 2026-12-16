-- Prevent direct authenticated checkout of unpublished or archived products.
-- Patch the deployed checkout function definition at migration time so the
-- existing transaction, validation, idempotency and stock-allocation logic is
-- preserved without duplicating the entire function body.

DO $migration$
DECLARE
  v_definition text;
  v_original text;
BEGIN
  v_definition := pg_catalog.pg_get_functiondef(
    'public.create_market_orders_with_inventory(text,text,text,jsonb,uuid)'::regprocedure
  );
  v_original := v_definition;

  IF pg_catalog.strpos(v_definition, '  v_archived_at timestamptz;') = 0
     OR pg_catalog.strpos(v_definition, '    SELECT p.store_id,p.archived_at INTO v_store_id,v_archived_at') = 0
     OR pg_catalog.strpos(v_definition, '    IF v_archived_at IS NOT NULL THEN RAISE EXCEPTION') = 0 THEN
    RAISE EXCEPTION 'CHECKOUT_PUBLICATION_GUARD_PATCH_ANCHOR_MISMATCH';
  END IF;

  v_definition := pg_catalog.replace(
    v_definition,
    '  v_archived_at timestamptz;',
    '  v_archived_at timestamptz;
  v_is_published boolean;'
  );
  v_definition := pg_catalog.replace(
    v_definition,
    '    SELECT p.store_id,p.archived_at INTO v_store_id,v_archived_at',
    '    SELECT p.store_id,p.archived_at,p.is_published INTO v_store_id,v_archived_at,v_is_published'
  );
  v_definition := pg_catalog.replace(
    v_definition,
    '    IF v_archived_at IS NOT NULL THEN RAISE EXCEPTION',
    '    IF v_archived_at IS NOT NULL OR v_is_published IS DISTINCT FROM TRUE THEN RAISE EXCEPTION'
  );

  IF v_definition = v_original
     OR pg_catalog.strpos(v_definition, 'v_is_published boolean;') = 0
     OR pg_catalog.strpos(v_definition, 'p.is_published INTO v_store_id,v_archived_at,v_is_published') = 0
     OR pg_catalog.strpos(v_definition, 'v_is_published IS DISTINCT FROM TRUE') = 0 THEN
    RAISE EXCEPTION 'CHECKOUT_PUBLICATION_GUARD_PATCH_VALIDATION_FAILED';
  END IF;

  EXECUTE v_definition;
END
$migration$;
