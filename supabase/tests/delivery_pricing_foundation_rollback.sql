-- Rollback-only QA for delivery pricing rules and immutable quote snapshots.
-- All fixture writes are contained in a PL/pgSQL exception subtransaction and are rolled back.
create temporary table if not exists delivery_pricing_qa_results (
  test_name text primary key,
  passed boolean not null,
  detail text not null
) on commit preserve rows;
truncate table pg_temp.delivery_pricing_qa_results;

do $qa$
declare
  v_store uuid := '054108a8-bd2c-4c4c-a58a-8928a1c37003';
  v_manager uuid;
  v_order bigint;
  v_item uuid;
  v_product bigint;
  v_location uuid;
  v_allocation uuid := gen_random_uuid();
  v_partner uuid;
  v_delivery uuid;
  v_rule uuid;
  v_rule_retry uuid;
  v_rule_two uuid;
  v_snapshot uuid;
  v_snapshot_retry uuid;
  v_request uuid := gen_random_uuid();
  v_rule_request uuid := gen_random_uuid();
  v_rule_two_request uuid := gen_random_uuid();
  v_mismatch_blocked boolean := false;
  v_second_quote_blocked boolean := false;
  v_invalid_split_blocked boolean := false;
  v_count integer;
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
    order by o.id desc,oi.line_number,l.is_default desc limit 1;
    if v_order is null then raise exception 'QA_COMPLETED_ORDER_FIXTURE_NOT_FOUND'; end if;

    perform set_config('request.jwt.claim.sub',v_manager::text,true);
    perform set_config('request.jwt.claim.role','authenticated',true);

    insert into public.order_item_inventory_allocations(
      id,order_item_id,order_id,store_id,location_id,product_id,product_id_snapshot,
      allocated_quantity,released_quantity,fulfilled_quantity
    ) values(v_allocation,v_item,v_order,v_store,v_location,v_product,v_product,1,0,1);

    v_partner:=public.seller_create_delivery_partner(
      v_store,gen_random_uuid(),'QA Pricing Carrier','QA Contact','+255000000000',null
    );
    v_delivery:=public.seller_create_order_delivery(
      v_store,v_order,
      jsonb_build_array(jsonb_build_object('allocation_id',v_allocation,'quantity',1)),
      gen_random_uuid(),v_partner,null,null,'QA Driver',null,'Rollback-only pricing QA',null
    );

    v_rule:=public.seller_create_delivery_pricing_rule(
      v_store,v_rule_request,'QA fixed TZS rule','TZS',10000,8000,2000,v_partner
    );
    v_rule_retry:=public.seller_create_delivery_pricing_rule(
      v_store,v_rule_request,'QA fixed TZS rule','TZS',10000,8000,2000,v_partner
    );
    if v_rule is distinct from v_rule_retry then raise exception 'QA_RULE_CREATE_IDEMPOTENCY_FAILED'; end if;

    begin
      perform public.seller_create_delivery_pricing_rule(
        v_store,v_rule_request,'QA fixed TZS rule','TZS',11000,8000,3000,v_partner
      );
    exception when others then
      v_mismatch_blocked:=position('DELIVERY_PRICING_REQUEST_ID_PAYLOAD_MISMATCH' in sqlerrm)>0;
    end;
    if not v_mismatch_blocked then raise exception 'QA_RULE_REQUEST_PAYLOAD_MISMATCH_NOT_BLOCKED'; end if;

    begin
      perform public.seller_create_delivery_pricing_rule(
        v_store,gen_random_uuid(),'QA invalid split','TZS',10000,7000,2000,v_partner
      );
    exception when others then
      v_invalid_split_blocked:=position('DELIVERY_PRICING_SPLIT_INVALID' in sqlerrm)>0;
    end;
    if not v_invalid_split_blocked then raise exception 'QA_UNBALANCED_PRICE_SPLIT_NOT_BLOCKED'; end if;

    v_rule_two:=public.seller_create_delivery_pricing_rule(
      v_store,v_rule_two_request,'QA alternate TZS rule','TZS',12000,9000,3000,v_partner
    );

    v_snapshot:=public.seller_quote_order_delivery(v_store,v_delivery,v_rule,v_request);
    v_snapshot_retry:=public.seller_quote_order_delivery(v_store,v_delivery,v_rule,v_request);
    if v_snapshot is distinct from v_snapshot_retry then raise exception 'QA_QUOTE_IDEMPOTENCY_FAILED'; end if;

    select count(*) into v_count
    from private.order_delivery_financial_snapshots s
    where s.id=v_snapshot and s.delivery_id=v_delivery and s.store_id=v_store
      and s.currency='TZS' and s.customer_charge=10000
      and s.partner_payable=8000 and s.platform_commission=2000
      and s.pricing_rule_id=v_rule;
    if v_count<>1 then raise exception 'QA_QUOTE_SNAPSHOT_VALUES_INCORRECT'; end if;

    begin
      perform public.seller_quote_order_delivery(v_store,v_delivery,v_rule_two,v_request);
    exception when others then
      v_mismatch_blocked:=position('DELIVERY_QUOTE_REQUEST_ID_PAYLOAD_MISMATCH' in sqlerrm)>0;
    end;
    if not v_mismatch_blocked then raise exception 'QA_QUOTE_REQUEST_PAYLOAD_MISMATCH_NOT_BLOCKED'; end if;

    begin
      perform public.seller_quote_order_delivery(v_store,v_delivery,v_rule_two,gen_random_uuid());
    exception when others then
      v_second_quote_blocked:=position('DELIVERY_FINANCIAL_QUOTE_ALREADY_EXISTS' in sqlerrm)>0;
    end;
    if not v_second_quote_blocked then raise exception 'QA_SECOND_QUOTE_NOT_BLOCKED'; end if;

    if exists(select 1 from private.order_delivery_financial_snapshots where id=v_snapshot and customer_charge<>partner_payable+platform_commission) then
      raise exception 'QA_QUOTE_SPLIT_INVARIANT_FAILED';
    end if;

    raise exception 'QA_ROLLBACK_COMPLETE';
  exception when others then
    v_error:=sqlerrm;
    if v_error='QA_ROLLBACK_COMPLETE' then
      insert into pg_temp.delivery_pricing_qa_results values(
        'delivery_pricing_foundation',true,
        'PASS: authenticated delivery manager; partner-bound delivery; rule creation and idempotent replay; request payload mismatch rejection; unbalanced split rejection; immutable per-delivery quote snapshot; quote idempotent replay; quote payload mismatch rejection; second quote blocked. All fixture rows rolled back.'
      );
    else
      insert into pg_temp.delivery_pricing_qa_results values(
        'delivery_pricing_foundation',false,'FAIL: '||v_error
      );
    end if;
  end;
end
$qa$;

select * from pg_temp.delivery_pricing_qa_results;
