-- Safe delivery timeline projection for authorized store staff.
create or replace function public.seller_get_order_deliveries(
  p_store_id uuid,
  p_order_id bigint default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path=''
as $$
declare
  v_result jsonb;
  v_can_view_proof boolean;
begin
  if auth.uid() is null then raise exception 'AUTHENTICATION_REQUIRED'; end if;
  if p_store_id is null then raise exception 'STORE_REQUIRED'; end if;
  if not private.store_has_permission(p_store_id,'delivery.view') then
    raise exception 'DELIVERY_VIEW_PERMISSION_REQUIRED';
  end if;
  v_can_view_proof:=private.store_has_permission(p_store_id,'delivery.proof.view');

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id',d.id,
      'order_id',d.order_id,
      'status',d.status,
      'partner_name',p.display_name,
      'tracking_reference',d.tracking_reference,
      'tracking_url',d.tracking_url,
      'estimated_delivery_at',d.estimated_delivery_at,
      'handed_over_at',d.handed_over_at,
      'delivered_at',d.delivered_at,
      'created_at',d.created_at,
      'items',(
        select coalesce(jsonb_agg(jsonb_build_object(
          'allocation_id',di.allocation_id,
          'quantity',di.quantity
        ) order by di.created_at), '[]'::jsonb)
        from private.order_delivery_items di
        where di.delivery_id=d.id
      ),
      'events',(
        select coalesce(jsonb_agg(jsonb_build_object(
          'event_type',e.event_type,
          'from_status',e.from_status,
          'to_status',e.to_status,
          'note',e.note,
          'location_label',e.location_label,
          'occurred_at',e.occurred_at
        ) order by e.occurred_at), '[]'::jsonb)
        from private.order_delivery_events e
        where e.delivery_id=d.id
      ),
      'proof',case when v_can_view_proof then (
        select jsonb_build_object(
          'recipient_name',pr.recipient_name,
          'recipient_relationship',pr.recipient_relationship,
          'confirmation_method',pr.confirmation_method,
          'evidence_object_path',pr.evidence_object_path,
          'witness_name',pr.witness_name,
          'delivered_at',pr.delivered_at
        )
        from private.order_delivery_proofs pr
        where pr.delivery_id=d.id
      ) else null end
    ) order by d.created_at desc
  ),'[]'::jsonb)
  into v_result
  from private.order_deliveries d
  left join private.store_delivery_partners p
    on p.id=d.partner_id and p.store_id=d.store_id
  where d.store_id=p_store_id
    and (p_order_id is null or d.order_id=p_order_id);

  return v_result;
end;
$$;
revoke all on function public.seller_get_order_deliveries(uuid,bigint) from public,anon;
grant execute on function public.seller_get_order_deliveries(uuid,bigint) to authenticated;
