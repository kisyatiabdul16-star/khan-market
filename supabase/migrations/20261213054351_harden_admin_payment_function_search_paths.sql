-- Keep privileged admin RPCs on an empty search_path.
-- All referenced relations and auth.uid() calls are schema-qualified in these functions.
ALTER FUNCTION public.admin_get_payment_configuration()
  SET search_path = '';

ALTER FUNCTION public.admin_get_provider_methods(text)
  SET search_path = '';

ALTER FUNCTION public.admin_set_payment_provider_status(text, boolean)
  SET search_path = '';

ALTER FUNCTION public.admin_set_provider_method_status(text, text, boolean)
  SET search_path = '';
