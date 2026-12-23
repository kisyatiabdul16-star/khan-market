-- Integration tests for seller FIFO inventory-in-transit subledger prototype.
INSERT INTO auth.users(id) VALUES
 ('00000000-0000-0000-0000-000000000001'),
 ('00000000-0000-0000-0000-000000000002'),
 ('00000000-0000-0000-0000-000000000004');
INSERT INTO public.stores(id,owner_id) VALUES
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001'),
 ('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000004');
INSERT INTO public.store_members(store_id,user_id,role,status)
VALUES('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','inventory_manager','active');

INSERT INTO public.inventory_locations(id,store_id) VALUES
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001'),
 ('20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000002');
INSERT INTO public.products(id,store_id) VALUES
 (5001,'10000000-0000-0000-0000-000000000001'),
 (5002,'10000000-0000-0000-0000-000000000001'),
 (6001,'10000000-0000-0000-0000-000000000002');

INSERT INTO public.orders(id,store_id,status) VALUES
 (101,'10000000-0000-0000-0000-000000000001','completed'),
 (102,'10000000-0000-0000-0000-000000000001','completed'),
 (103,'10000000-0000-0000-0000-000000000001','completed'),
 (104,'10000000-0000-0000-0000-000000000001','completed'),
 (201,'10000000-0000-0000-0000-000000000002','completed');
INSERT INTO public.order_items(id,order_id) VALUES
 ('30000000-0000-0000-0000-000000000001',101),
 ('30000000-0000-0000-0000-000000000002',102),
 ('30000000-0000-0000-0000-000000000003',103),
 ('30000000-0000-0000-0000-000000000004',104),
 ('30000000-0000-0000-0000-000000000005',201);
INSERT INTO public.order_item_inventory_allocations(
 id,order_item_id,order_id,store_id,location_id,product_id,allocated_quantity,fulfilled_quantity
) VALUES
 ('40000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',101,'10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5001,7,7),
 ('40000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000002',102,'10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5001,4,4),
 ('40000000-0000-0000-0000-000000000003','30000000-0000-0000-0000-000000000003',103,'10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5002,2,2),
 ('40000000-0000-0000-0000-000000000004','30000000-0000-0000-0000-000000000004',104,'10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5002,2,2),
 ('40000000-0000-0000-0000-000000000005','30000000-0000-0000-0000-000000000005',201,'10000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000002',6001,1,1);

INSERT INTO public.order_inventory_operations(id,store_id,request_id,operation_type,request_payload,result,created_by) VALUES
 ('60000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','70000000-0000-0000-0000-000000000001','fulfill','{"order_id":101}'::jsonb,'{"status":"completed"}'::jsonb,'00000000-0000-0000-0000-000000000002'),
 ('60000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','70000000-0000-0000-0000-000000000002','fulfill','{"order_id":102}'::jsonb,'{"status":"completed"}'::jsonb,'00000000-0000-0000-0000-000000000002'),
 ('60000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','70000000-0000-0000-0000-000000000003','fulfill','{"order_id":103}'::jsonb,'{"status":"completed"}'::jsonb,'00000000-0000-0000-0000-000000000002'),
 ('60000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','70000000-0000-0000-0000-000000000004','fulfill','{"order_id":104}'::jsonb,'{"status":"completed"}'::jsonb,'00000000-0000-0000-0000-000000000002'),
 ('60000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000002','70000000-0000-0000-0000-000000000005','fulfill','{"order_id":201}'::jsonb,'{"status":"completed"}'::jsonb,'00000000-0000-0000-0000-000000000004');

INSERT INTO public.order_inventory_allocation_events(
 allocation_id,order_id,store_id,operation_id,event_type,quantity,performed_by
) VALUES
 ('40000000-0000-0000-0000-000000000001',101,'10000000-0000-0000-0000-000000000001','60000000-0000-0000-0000-000000000001','fulfilled',7,'00000000-0000-0000-0000-000000000002'),
 ('40000000-0000-0000-0000-000000000002',102,'10000000-0000-0000-0000-000000000001','60000000-0000-0000-0000-000000000002','fulfilled',4,'00000000-0000-0000-0000-000000000002'),
 ('40000000-0000-0000-0000-000000000003',103,'10000000-0000-0000-0000-000000000001','60000000-0000-0000-0000-000000000003','fulfilled',2,'00000000-0000-0000-0000-000000000002'),
 ('40000000-0000-0000-0000-000000000004',104,'10000000-0000-0000-0000-000000000001','60000000-0000-0000-0000-000000000004','fulfilled',2,'00000000-0000-0000-0000-000000000002'),
 ('40000000-0000-0000-0000-000000000005',201,'10000000-0000-0000-0000-000000000002','60000000-0000-0000-0000-000000000005','fulfilled',1,'00000000-0000-0000-0000-000000000004');

INSERT INTO private.seller_accounting_profiles(store_id,functional_currency,minor_unit_precision,valuation_method,inventory_ownership_mode,status,created_by)
VALUES('10000000-0000-0000-0000-000000000001','TZS',0,'FIFO','seller_owned_only','active','00000000-0000-0000-0000-000000000001');
INSERT INTO private.seller_ledger_accounts(store_id,semantic_key,account_code,account_name,account_type,normal_balance)
VALUES
 ('10000000-0000-0000-0000-000000000001','seller_inventory','1400','Seller Inventory','asset','debit'),
 ('10000000-0000-0000-0000-000000000001','seller_inventory_in_transit','1410','Seller Inventory in Transit','asset','debit');

INSERT INTO private.inventory_cost_layers(
 id,store_id,location_id,product_id,source_receipt_id,source_receipt_item_id,layer_kind,
 quantity_received,original_value,unit_cost,currency,purchase_currency,purchase_unit_price,
 fx_rate,fx_source,fx_captured_at,landed_cost_allocated,landed_cost_allocation_method,
 valuation_policy_version,received_at,created_by
) VALUES
 ('80000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5001,'90000000-0000-0000-0000-000000000001','91000000-0000-0000-0000-000000000001','saleable',5,500,100,'TZS','TZS',100,1,'same_currency',now(),0,'none','fifo_tzs_test_v1','2026-01-01','00000000-0000-0000-0000-000000000001'),
 ('80000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5001,'90000000-0000-0000-0000-000000000002','91000000-0000-0000-0000-000000000002','saleable',5,600,120,'TZS','TZS',120,1,'same_currency',now(),0,'none','fifo_tzs_test_v1','2026-01-02','00000000-0000-0000-0000-000000000001'),
 ('80000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',5002,'90000000-0000-0000-0000-000000000003','91000000-0000-0000-0000-000000000003','saleable',3,150,50,'TZS','TZS',50,1,'same_currency',now(),0,'none','fifo_tzs_test_v1','2026-01-03','00000000-0000-0000-0000-000000000001');
INSERT INTO private.inventory_cost_layer_balances(store_id,cost_layer_id,remaining_quantity,remaining_value) VALUES
 ('10000000-0000-0000-0000-000000000001','80000000-0000-0000-0000-000000000001',5,500),
 ('10000000-0000-0000-0000-000000000001','80000000-0000-0000-0000-000000000002',5,600),
 ('10000000-0000-0000-0000-000000000001','80000000-0000-0000-0000-000000000003',3,150);

INSERT INTO private.store_permission_catalog(permission_key,description,is_active)
VALUES('accounting.cost_layer.post','Post seller FIFO cost layers',true);
INSERT INTO private.store_role_permissions(role_name,permission_key)
VALUES('inventory_manager','accounting.cost_layer.post');

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
DO $$
DECLARE v_result jsonb; v_replay jsonb; v_count bigint; v_remaining bigint; v_value numeric;
BEGIN
  v_result:=public.seller_complete_order_with_inventory_fulfillment(
    101,'70000000-0000-0000-0000-000000000001'
  );
  IF (v_result #>> '{seller_inventory_issue,total_value}')::numeric<>740
     OR (v_result #>> '{seller_inventory_issue,replayed}')::boolean THEN
    RAISE EXCEPTION 'FIFO dispatch value/result incorrect: %',v_result;
  END IF;

  v_replay:=public.seller_complete_order_with_inventory_fulfillment(
    101,'70000000-0000-0000-0000-000000000001'
  );
  IF (v_replay #>> '{seller_inventory_issue,replayed}')::boolean IS DISTINCT FROM true
     OR (v_replay #>> '{seller_inventory_issue,journal_entry_id}')
        IS DISTINCT FROM (v_result #>> '{seller_inventory_issue,journal_entry_id}') THEN
    RAISE EXCEPTION 'exact seller dispatch replay did not return original journal';
  END IF;

  BEGIN
    PERFORM public.seller_complete_order_with_inventory_fulfillment(
      102,'70000000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'request ID from another order was accepted' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE 'P0002' THEN NULL;
  END;

  BEGIN
    PERFORM public.seller_complete_order_with_inventory_fulfillment(
      102,'70000000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'insufficient FIFO quantity was accepted' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE '23514' THEN NULL;
  END;
  SELECT count(*) INTO v_count FROM public.fulfillment_stub_calls
  WHERE order_id=102 AND request_id='70000000-0000-0000-0000-000000000002';
  IF v_count<>0 THEN
    RAISE EXCEPTION 'quantity fulfillment side effect was not rolled back when FIFO posting failed';
  END IF;

  BEGIN
    PERFORM public.seller_complete_order_with_inventory_fulfillment(
      201,'70000000-0000-0000-0000-000000000005'
    );
    RAISE EXCEPTION 'cross-store dispatch posting was accepted' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL;
  END;
END $$;
RESET ROLE;

DO $$
DECLARE v_remaining bigint; v_value numeric; v_allocations bigint; v_entries bigint;
        v_debit numeric; v_credit numeric;
BEGIN
  SELECT remaining_quantity,remaining_value INTO v_remaining,v_value
  FROM private.inventory_cost_layer_balances
  WHERE cost_layer_id='80000000-0000-0000-0000-000000000001';
  IF v_remaining<>0 OR v_value<>0 THEN RAISE EXCEPTION 'oldest FIFO layer was not consumed first'; END IF;

  SELECT remaining_quantity,remaining_value INTO v_remaining,v_value
  FROM private.inventory_cost_layer_balances
  WHERE cost_layer_id='80000000-0000-0000-0000-000000000002';
  IF v_remaining<>3 OR v_value<>360 THEN RAISE EXCEPTION 'second FIFO layer remaining balance mismatch'; END IF;

  SELECT count(*) INTO v_allocations FROM private.inventory_cost_allocations
  WHERE dispatch_operation_id='60000000-0000-0000-0000-000000000001';
  IF v_allocations<>2 THEN RAISE EXCEPTION 'expected two FIFO layer allocations, got %',v_allocations; END IF;

  SELECT count(*) INTO v_entries FROM private.seller_journal_entries
  WHERE source_type='dispatch_issue' AND source_id='60000000-0000-0000-0000-000000000001' AND status='posted';
  IF v_entries<>1 THEN RAISE EXCEPTION 'expected exactly one seller dispatch journal'; END IF;

  SELECT sum(debit_amount),sum(credit_amount) INTO v_debit,v_credit
  FROM private.seller_journal_lines
  WHERE journal_entry_id=(SELECT id FROM private.seller_journal_entries WHERE source_id='60000000-0000-0000-0000-000000000001');
  IF v_debit<>740 OR v_credit<>740 THEN RAISE EXCEPTION 'seller journal lines not balanced: debit %, credit %',v_debit,v_credit; END IF;

  SELECT total_debits,total_credits INTO v_debit,v_credit
  FROM private.seller_journal_entries WHERE source_id='60000000-0000-0000-0000-000000000001';
  IF v_debit<>740 OR v_credit<>740 THEN RAISE EXCEPTION 'seller journal header totals not balanced'; END IF;

  SELECT count(*) INTO v_allocations FROM private.inventory_cost_allocations
  WHERE dispatch_operation_id='60000000-0000-0000-0000-000000000002';
  IF v_allocations<>0 THEN RAISE EXCEPTION 'failed insufficient-FIFO attempt left partial allocations'; END IF;
  SELECT count(*) INTO v_entries FROM private.seller_journal_entries
  WHERE source_id='60000000-0000-0000-0000-000000000002';
  IF v_entries<>0 THEN RAISE EXCEPTION 'failed insufficient-FIFO attempt left a journal'; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.inventory_cost_allocation_balances b
    JOIN private.inventory_cost_allocations a ON a.id=b.allocation_id
    WHERE a.dispatch_operation_id='60000000-0000-0000-0000-000000000001'
      AND b.remaining_quantity=a.quantity AND b.remaining_value=a.allocated_value
  ) THEN RAISE EXCEPTION 'inventory-in-transit cost allocation balances missing'; END IF;
END $$;

-- Private seller tables cannot be read directly by authenticated clients.
SET ROLE authenticated;
DO $$
BEGIN
  BEGIN
    EXECUTE 'SELECT count(*) FROM private.inventory_cost_layers';
    RAISE EXCEPTION 'authenticated role read private cost layers directly' USING ERRCODE='P0001';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    EXECUTE 'SELECT public.seller_post_dispatch_inventory_issue(101,''70000000-0000-0000-0000-000000000001'')';
    RAISE EXCEPTION 'authenticated role directly called internal seller cost posting RPC' USING ERRCODE='P0001';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    EXECUTE 'SELECT public.seller_complete_order_with_inventory_fulfillment_quantity_only(101,''70000000-0000-0000-0000-000000000001'')';
    RAISE EXCEPTION 'authenticated role bypassed atomic fulfillment wrapper' USING ERRCODE='P0001';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    EXECUTE 'UPDATE private.inventory_cost_layers SET unit_cost=1 WHERE id=''80000000-0000-0000-0000-000000000001''';
    RAISE EXCEPTION 'authenticated role updated immutable cost layer' USING ERRCODE='P0001';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    EXECUTE 'UPDATE private.seller_journal_entries SET description=''tampered'' WHERE source_id=''60000000-0000-0000-0000-000000000001''';
    RAISE EXCEPTION 'authenticated role updated private seller journal' USING ERRCODE='P0001';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    EXECUTE 'DELETE FROM private.inventory_cost_allocations WHERE dispatch_operation_id=''60000000-0000-0000-0000-000000000001''';
    RAISE EXCEPTION 'authenticated role deleted immutable FIFO allocations' USING ERRCODE='P0001';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $;
RESET ROLE;

-- Private accounting rows are protected from direct client mutation by revoked table grants.
DO $
BEGIN
  BEGIN
    UPDATE private.inventory_cost_layers SET unit_cost=1
    WHERE id='80000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'cost layer update was not blocked' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'INVENTORY_COST_LAYER_IS_IMMUTABLE' THEN RAISE; END IF;
  END;
  BEGIN
    UPDATE private.seller_journal_entries SET description='tampered'
    WHERE source_id='60000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'posted seller journal update was not blocked' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'POSTED_SELLER_JOURNAL_IS_IMMUTABLE' THEN RAISE; END IF;
  END;
END $$;
