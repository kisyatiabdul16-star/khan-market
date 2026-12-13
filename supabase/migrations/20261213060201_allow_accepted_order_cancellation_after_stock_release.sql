CREATE OR REPLACE FUNCTION public.guard_order_status_transition()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
    IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
        RETURN NEW;
    END IF;

    IF OLD.status = 'pending'
       AND NEW.status IN ('accepted', 'rejected', 'cancelled') THEN
        RETURN NEW;
    END IF;

    IF OLD.status = 'accepted'
       AND NEW.status = 'completed' THEN
        RETURN NEW;
    END IF;

    -- Accepted orders may only be cancelled after the audited stock-release
    -- event has been written by the authorized cancellation workflow.
    IF OLD.status = 'accepted'
       AND NEW.status = 'cancelled'
       AND EXISTS (
           SELECT 1
           FROM public.order_stock_release_events e
           WHERE e.order_id = OLD.id
             AND e.release_reason = 'cancelled'
       ) THEN
        RETURN NEW;
    END IF;

    RAISE EXCEPTION 'INVALID_ORDER_STATUS_TRANSITION: % -> %',
        OLD.status, NEW.status
        USING ERRCODE = '23514';
END;
$function$
;