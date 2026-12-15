begin;

do $$
declare
  v_store_id uuid := '7def0abc-4308-4807-b685-86652e02ff59';
  v_partner_id uuid := gen_random_uuid();
  v_entry_id uuid;
  v_balance numeric;
  v_duplicate_blocked boolean := false;
  v_update_blocked boolean := false;
  v_delete_blocked boolean := false;
begin
  insert into private.store_delivery_partners
    (id,store_id,display_name,partner_type,is_active)
  values
    (v_partner_id,v_store_id,'Rollback QA Partner','manual',true);

  insert into private.delivery_partner_ledger_entries
    (store_id,partner_id,entry_type,amount,currency,idempotency_key,description)
  values
    (v_store_id,v_partner_id,'payable_credit',8000,'TZS',
     'rollback-qa:'||v_partner_id::text,'Rollback-only ledger QA')
  returning id into v_entry_id;

  select ledger_balance into v_balance
  from private.delivery_partner_ledger_balances
  where store_id=v_store_id and partner_id=v_partner_id and currency='TZS';

  if v_balance <> 8000 then
    raise exception 'QA_BALANCE_VIEW_MISMATCH: %',v_balance;
  end if;

  begin
    insert into private.delivery_partner_ledger_entries
      (store_id,partner_id,entry_type,amount,currency,idempotency_key)
    values
      (v_store_id,v_partner_id,'payable_credit',8000,'TZS',
       'rollback-qa:'||v_partner_id::text);
  exception when unique_violation then
    v_duplicate_blocked := true;
  end;

  if not v_duplicate_blocked then
    raise exception 'QA_IDEMPOTENCY_NOT_ENFORCED';
  end if;

  begin
    update private.delivery_partner_ledger_entries
    set amount=9000 where id=v_entry_id;
  exception when sqlstate '55000' then
    v_update_blocked := true;
  end;

  if not v_update_blocked then
    raise exception 'QA_UPDATE_NOT_BLOCKED';
  end if;

  begin
    delete from private.delivery_partner_ledger_entries where id=v_entry_id;
  exception when sqlstate '55000' then
    v_delete_blocked := true;
  end;

  if not v_delete_blocked then
    raise exception 'QA_DELETE_NOT_BLOCKED';
  end if;

  raise notice 'PASS: balance %, duplicate blocked %, update blocked %, delete blocked %',
    v_balance,v_duplicate_blocked,v_update_blocked,v_delete_blocked;
end $$;

rollback;
