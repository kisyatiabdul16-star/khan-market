-- Rollback-only integration QA for the Seller Delivery workflow.
-- Uses existing test fixtures in the Abas store and leaves no persistent rows or stock changes.
create temporary table if not exists seller_delivery_qa_results (
  test_name text primary key,
  passed boolean not null,
  detail text not null
) on commit preserve rows;
truncate table pg_temp.seller_delivery_qa_results;

do $qa$
declare
  v_store uuid := '054108a8-bd2c-4c4c-a58a-8928a1c37003';
  v_manager uuid;
  v_order bigint;
  v_item uuid;
  v_location uuid;
  v_product bigint;
  v_allocation uuid := gen_random_uuid();
  v_partner uuid;
  v_partner_retry uuid;
  v_partner_request uuid;
  v_partner_update_request uuid;
  v_delivery uuid;
  v_proof uuid;
  v_retry_status text;
  v_retry_proof uuid;
  v_request uuid;
  v_status text;
  v_rows jsonb;
  v_proof_json jsonb;
  v_before_movements bigint;
  v_after_movements bigint;
  v_overalloc_blocked boolean := false;
  v_status_mismatch_blocked boolean := false;
  v_proof_mismatch_blocked boolean := false;
  v_warehouse_proof_hidden boolean := false;
  v_warehouse_candidates_denied boolean := false;
  v_null_status_blocked boolean := false;
  v_partner_mismatch_blocked boolean := false;
  v_partner_update_mismatch_blocked boolean := false;
  v_partner_events_immutable boolean := false;
  v_partner_inactive_blocked boolean := false;
  v_warehouse_partners_denied boolean := false;
  v_error text;
begin
  begin
    select m.user_id into v_manager
    from public.store_members m
    where m.store_id=v_store and m.role='inventory_manager' and m.status='active'
    order by m.created_at limit 1;
    if v_manager is null then raise exception 'QA_ACTIVE_INVENTORY_MANAGER_NOT_FOUND'; end if;

    select o.id,oi.id,oi.product_id_snapshot,l.id
      into v_order,v_item,v_product,v_location
    from public.orders o
    join public.order_items oi on oi.order_id=o.id
    join public.products p on p.id=oi.product_id_snapshot and p.store_id=o.store_id
    join public.inventory_locations l on l.store_id=o.store_id and l.is_active
    where o.store_id=v_store and o.status='completed'
    order by o.id desc,oi.line_number,l.is_default desc
    limit 1;
    if v_order is null then raise exception 'QA_COMPLETED_ORDER_FIXTURE_NOT_FOUND'; end if;

    perform set_config('request.jwt.claim.sub',v_manager::text,true);
    perform set_config('request.jwt.claim.role','authenticated',true);

    select count(*) into v_before_movements
    from public.inventory_movements where store_id=v_store;

    insert into public.order_item_inventory_allocations(
      id,order_item_id,order_id,store_id,location_id,product_id,product_id_snapshot,
      allocated_quantity,released_quantity,fulfilled_quantity
    ) values (
      v_allocation,v_item,v_order,v_store,v_location,v_product,v_product,1,0,1
    );

    if not exists (
      select 1 from public.seller_get_delivery_candidates(v_store)
      where order_id=v_order and allocation_id=v_allocation and available_quantity=1
    ) then raise exception 'QA_DELIVERY_CANDIDATE_NOT_AVAILABLE'; end if;

    v_partner_request:=gen_random_uuid();
    v_partner:=public.seller_create_delivery_partner(
      v_store,v_partner_request,'QA Carrier','QA Contact','+255000000000',
      'https://carrier.example/track/{tracking_reference}'
    );
    v_partner_retry:=public.seller_create_delivery_partner(
      v_store,v_partner_request,'QA Carrier','QA Contact','+255000000000',
      'https://carrier.example/track/{tracking_reference}'
    );
    if v_partner is distinct from v_partner_retry then raise exception 'QA_PARTNER_CREATE_IDEMPOTENCY_FAILED'; end if;

    begin
      update private.store_delivery_partner_events
      set payload_hash='tampered'
      where store_id=v_store and partner_id=v_partner and request_id=v_partner_request;
    exception when others then
      v_partner_events_immutable:=true;
    end;
    if not v_partner_events_immutable then raise exception 'QA_PARTNER_EVENT_LOG_NOT_APPEND_ONLY'; end if;

    begin
      perform public.seller_create_delivery_partner(
        v_store,v_partner_request,'Different Carrier','QA Contact','+255000000000',
        'https://carrier.example/track/{tracking_reference}'
      );
    exception when others then
      v_partner_mismatch_blocked:=position('DELIVERY_PARTNER_REQUEST_ID_PAYLOAD_MISMATCH' in sqlerrm)>0;
    end;
    if not v_partner_mismatch_blocked then raise exception 'QA_PARTNER_CREATE_PAYLOAD_MISMATCH_NOT_BLOCKED'; end if;

    if not exists(select 1 from public.seller_get_delivery_partners(v_store) where id=v_partner and is_active) then
      raise exception 'QA_PARTNER_LIST_NOT_AVAILABLE_TO_MANAGER';
    end if;

    v_partner_update_request:=gen_random_uuid();
    perform public.seller_update_delivery_partner(
      v_store,v_partner,v_partner_update_request,'QA Carrier Updated','QA Contact',
      '+255000000000','https://carrier.example/track/{tracking_reference}',true
    );
    perform public.seller_update_delivery_partner(
      v_store,v_partner,v_partner_update_request,'QA Carrier Updated','QA Contact',
      '+255000000000','https://carrier.example/track/{tracking_reference}',true
    );
    begin
      perform public.seller_update_delivery_partner(
        v_store,v_partner,v_partner_update_request,'Conflicting Carrier Name','QA Contact',
        '+255000000000','https://carrier.example/track/{tracking_reference}',true
      );
    exception when others then
      v_partner_update_mismatch_blocked:=position('DELIVERY_PARTNER_REQUEST_ID_PAYLOAD_MISMATCH' in sqlerrm)>0;
    end;
    if not v_partner_update_mismatch_blocked then raise exception 'QA_PARTNER_UPDATE_PAYLOAD_MISMATCH_NOT_BLOCKED'; end if;
    if not exists(select 1 from public.seller_get_delivery_partners(v_store)
      where id=v_partner and display_name='QA Carrier Updated' and is_active) then
      raise exception 'QA_PARTNER_UPDATE_FAILED';
    end if;

    v_delivery:=public.seller_create_order_delivery(
      v_store,v_order,
      jsonb_build_array(jsonb_build_object('allocation_id',v_allocation,'quantity',1)),
      gen_random_uuid(),v_partner,'QA-TRACK-001','https://carrier.example/track/QA-TRACK-001',
      'QA Driver',null,'Rollback-only delivery QA',null
    );
    if (select status from private.order_deliveries where id=v_delivery)<>'assigned' then
      raise exception 'QA_PARTNER_DELIVERY_NOT_ASSIGNED';
    end if;

    perform public.seller_update_delivery_partner(
      v_store,v_partner,gen_random_uuid(),'QA Carrier Updated','QA Contact',
      '+255000000000','https://carrier.example/track/{tracking_reference}',false
    );
    begin
      perform public.seller_create_order_delivery(
        v_store,v_order,
        jsonb_build_array(jsonb_build_object('allocation_id',v_allocation,'quantity',1)),
        gen_random_uuid(),v_partner,null,null,null,null,'Inactive partner must be rejected',null
      );
    exception when others then
      v_partner_inactive_blocked:=position('DELIVERY_PARTNER_NOT_ACTIVE_FOR_STORE' in sqlerrm)>0;
    end;
    if not v_partner_inactive_blocked then raise exception 'QA_INACTIVE_PARTNER_NOT_BLOCKED'; end if;
    perform public.seller_update_delivery_partner(
      v_store,v_partner,gen_random_uuid(),'QA Carrier Updated','QA Contact',
      '+255000000000','https://carrier.example/track/{tracking_reference}',true
    );

    v_request:=gen_random_uuid();
    v_status:=public.seller_update_order_delivery_status(v_delivery,'handed_over',v_request,'QA handoff','Test warehouse');
    v_retry_status:=public.seller_update_order_delivery_status(v_delivery,'handed_over',v_request,'QA handoff','Test warehouse');
    if v_retry_status<>'handed_over' then raise exception 'QA_STATUS_IDEMPOTENCY_RETRY_FAILED'; end if;
    if v_status<>'handed_over' then raise exception 'QA_HANDOFF_TRANSITION_FAILED'; end if;

    begin
      perform public.seller_update_order_delivery_status(v_delivery,null,gen_random_uuid(),null,null);
    exception when others then
      v_null_status_blocked:=position('DELIVERY_STATUS_NOT_ALLOWED' in sqlerrm)>0;
    end;
    if not v_null_status_blocked then raise exception 'QA_NULL_DELIVERY_STATUS_NOT_BLOCKED'; end if;

    begin
      perform public.seller_update_order_delivery_status(v_delivery,'in_transit',v_request,'Different payload',null);
    exception when others then
      v_status_mismatch_blocked:=position('DELIVERY_REQUEST_ID_PAYLOAD_MISMATCH' in sqlerrm)>0;
    end;
    if not v_status_mismatch_blocked then raise exception 'QA_STATUS_IDEMPOTENCY_MISMATCH_NOT_BLOCKED'; end if;

    if public.seller_update_order_delivery_status(v_delivery,'in_transit',gen_random_uuid(),null,null)<>'in_transit' then
      raise exception 'QA_IN_TRANSIT_TRANSITION_FAILED';
    end if;
    if public.seller_update_order_delivery_status(v_delivery,'out_for_delivery',gen_random_uuid(),null,null)<>'out_for_delivery' then
      raise exception 'QA_OUT_FOR_DELIVERY_TRANSITION_FAILED';
    end if;

    v_request:=gen_random_uuid();
    v_proof:=public.seller_record_order_delivery_proof(
      v_delivery,v_request,'QA Recipient','Recipient','manual_witness',null,null,'QA Witness','+255000000000'
    );
    v_retry_proof:=public.seller_record_order_delivery_proof(
      v_delivery,v_request,'QA Recipient','Recipient','manual_witness',null,null,'QA Witness','+255000000000'
    );
    if v_proof is distinct from v_retry_proof then raise exception 'QA_PROOF_IDEMPOTENCY_FAILED'; end if;

    begin
      perform public.seller_record_order_delivery_proof(
        v_delivery,v_request,'Different Recipient','Recipient','manual_witness',null,null,'QA Witness','+255000000000'
      );
    exception when others then
      v_proof_mismatch_blocked:=position('DELIVERY_REQUEST_ID_PAYLOAD_MISMATCH' in sqlerrm)>0;
    end;
    if not v_proof_mismatch_blocked then raise exception 'QA_PROOF_IDEMPOTENCY_MISMATCH_NOT_BLOCKED'; end if;

    if (select status from private.order_deliveries where id=v_delivery)<>'delivered' then
      raise exception 'QA_PROOF_DID_NOT_COMPLETE_DELIVERY';
    end if;

    select elem->'proof' into v_proof_json
    from jsonb_array_elements(public.seller_get_order_deliveries(v_store,v_order)) elem
    where elem->>'id'=v_delivery::text;
    if coalesce(v_proof_json->>'recipient_name','')<>'QA Recipient' then
      raise exception 'QA_MANAGER_PROOF_VISIBILITY_FAILED';
    end if;

    begin
      perform public.seller_create_order_delivery(
        v_store,v_order,
        jsonb_build_array(jsonb_build_object('allocation_id',v_allocation,'quantity',1)),
        gen_random_uuid(),null,null,null,null,null,'Over-allocation must fail',null
      );
    exception when others then
      v_overalloc_blocked:=position('DELIVERY_QUANTITY_EXCEEDS_FULFILLED_QUANTITY' in sqlerrm)>0;
    end;
    if not v_overalloc_blocked then raise exception 'QA_OVERALLOCATION_NOT_BLOCKED'; end if;

    update public.store_members set role='warehouse_staff'
    where store_id=v_store and user_id=v_manager;
    select elem->'proof' into v_proof_json
    from jsonb_array_elements(public.seller_get_order_deliveries(v_store,v_order)) elem
    where elem->>'id'=v_delivery::text;
    v_warehouse_proof_hidden:=v_proof_json='null'::jsonb;
    if not v_warehouse_proof_hidden then raise exception 'QA_WAREHOUSE_PROOF_PRIVACY_FAILED'; end if;

    begin
      perform * from public.seller_get_delivery_candidates(v_store);
    exception when others then
      v_warehouse_candidates_denied:=position('DELIVERY_MANAGE_PERMISSION_REQUIRED' in sqlerrm)>0;
    end;
    if not v_warehouse_candidates_denied then raise exception 'QA_WAREHOUSE_MANAGER_ENDPOINT_NOT_DENIED'; end if;

    begin
      perform * from public.seller_get_delivery_partners(v_store);
    exception when others then
      v_warehouse_partners_denied:=position('DELIVERY_MANAGE_PERMISSION_REQUIRED' in sqlerrm)>0;
    end;
    if not v_warehouse_partners_denied then raise exception 'QA_WAREHOUSE_PARTNER_REGISTRY_NOT_DENIED'; end if;

    select count(*) into v_after_movements
    from public.inventory_movements where store_id=v_store;
    if v_after_movements<>v_before_movements then raise exception 'QA_DELIVERY_CHANGED_INVENTORY_MOVEMENTS'; end if;

    raise exception 'QA_ROLLBACK_COMPLETE';
  exception when others then
    v_error:=sqlerrm;
    if v_error='QA_ROLLBACK_COMPLETE' then
      insert into pg_temp.seller_delivery_qa_results values (
        'seller_delivery_full_lifecycle',true,
        'PASS: candidate allocation; partner create/update idempotency and create/update payload mismatch guards; append-only partner event immutability; active/inactive partner enforcement; partner-linked delivery assignment; status idempotency and null-status rejection; handoff, transit, out-for-delivery; proof idempotency; delivered; over-allocation guard; manager proof/partner visibility; warehouse proof privacy and manager-only endpoint denial; unchanged inventory movements. All fixture writes rolled back.'
      );
    else
      insert into pg_temp.seller_delivery_qa_results values (
        'seller_delivery_full_lifecycle',false,'FAIL: '||v_error
      );
    end if;
  end;
end
$qa$;

select * from pg_temp.seller_delivery_qa_results;
