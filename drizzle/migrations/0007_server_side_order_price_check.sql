ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS price_check text;
COMMENT ON COLUMN public.orders.price_check IS 'Server price check on insert: verified | corrected | corrected_vat | unverified';

CREATE OR REPLACE FUNCTION public.orders_calculate_price()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _discount numeric;
  _account_type text;
  _ref numeric;
  _is_customer boolean;
BEGIN
  SELECT p.discount_percent, p.account_type INTO _discount, _account_type
  FROM public.profiles p WHERE p.user_id = NEW.user_id;

  IF NOT public.can_place_order(NEW.user_id) THEN
    RAISE EXCEPTION 'Váš účet zatím nebyl schválen. Objednávky nejsou povoleny.';
  END IF;

  _is_customer := auth.uid() IS NOT NULL AND NOT public.has_role(auth.uid(), 'admin'::public.app_role);

  IF _is_customer THEN
    -- Fields only staff may set
    NEW.status := 'nova';
    NEW.admin_note := NULL;
    NEW.archived_at := NULL;
    NEW.price_check := NULL;
    NEW.quantity := GREATEST(COALESCE(NEW.quantity, 1), 1);
    IF NEW.unit_price IS NOT NULL AND NEW.unit_price < 0 THEN
      NEW.unit_price := NULL;
    END IF;

    -- Check the price against our own catalog (J+M prices are live and not stored)
    IF NEW.unit_price > 0 AND NEW.order_type = 'new' THEN
      IF lower(coalesce(NEW.catalog_source, '')) <> 'jm' THEN
        IF NEW.part_id IS NOT NULL THEN
          SELECT pn.price_without_vat INTO _ref FROM public.parts_new pn
          WHERE pn.id = NEW.part_id AND pn.price_without_vat > 0;
        END IF;
        IF _ref IS NULL AND NEW.oem_number IS NOT NULL THEN
          SELECT pn.price_without_vat INTO _ref FROM public.parts_new pn
          WHERE pn.oem_number = NEW.oem_number AND pn.price_without_vat > 0;
        END IF;
        IF _ref IS NULL AND NEW.oem_number IS NOT NULL THEN
          SELECT max(k.price_without_vat) INTO _ref FROM public.kitoem_parts k
          WHERE k.oem_number = NEW.oem_number AND k.price_without_vat > 0;
        END IF;
      END IF;

      IF _ref IS NULL THEN
        NEW.price_check := 'unverified';
      ELSIF abs(NEW.unit_price - _ref) <= _ref * 0.01 THEN
        NEW.price_check := 'verified';
      ELSIF abs(NEW.unit_price - _ref * 1.21) <= _ref * 1.21 * 0.01 THEN
        NEW.unit_price := _ref;
        NEW.price_check := 'corrected_vat';
      ELSIF NEW.unit_price < _ref THEN
        NEW.unit_price := _ref;
        NEW.price_check := 'corrected';
      ELSE
        NEW.price_check := 'unverified';
      END IF;
    END IF;
  END IF;

  IF _account_type = 'business' AND _discount > 0 AND NEW.unit_price IS NOT NULL THEN
    NEW.discount_percent := _discount;
    NEW.discounted_price := ROUND(NEW.unit_price * (1 - _discount / 100), 2);
    NEW.price_with_vat := ROUND(NEW.discounted_price * 1.21, 2);
  ELSIF NEW.unit_price IS NOT NULL THEN
    NEW.discount_percent := 0;
    NEW.discounted_price := NEW.unit_price;
    NEW.price_with_vat := ROUND(NEW.unit_price * 1.21, 2);
  ELSIF _is_customer THEN
    NEW.discount_percent := 0;
    NEW.discounted_price := NULL;
    NEW.price_with_vat := NULL;
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.orders_guard_customer_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _status public.order_status_v2;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.has_role(auth.uid(), 'admin'::public.app_role) THEN
    _status := NEW.status;
    NEW := OLD;
    NEW.status := _status;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS orders_guard_customer_update ON public.orders;
CREATE TRIGGER orders_guard_customer_update BEFORE UPDATE ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.orders_guard_customer_update();

-- Pause/resume keeps the existing job (and its headers) instead of recreating it
CREATE OR REPLACE FUNCTION public.manage_price_sync_cron(p_action text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  _jobid bigint;
BEGIN
  IF p_action NOT IN ('pause', 'resume') THEN
    RAISE EXCEPTION 'Invalid action: %', p_action;
  END IF;
  SELECT jobid INTO _jobid FROM cron.job WHERE jobname = 'price-sync-auto';
  IF _jobid IS NULL THEN
    RAISE EXCEPTION 'Job price-sync-auto does not exist';
  END IF;
  PERFORM cron.alter_job(_jobid, active := (p_action = 'resume'));
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_cron_job_status()
 RETURNS boolean
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM cron.job WHERE jobname = 'price-sync-auto' AND active
  );
$function$;

-- Self-reverting regression test
DO $$
DECLARE
  _uid uuid; _oem text; _ref numeric; r public.orders;
BEGIN
  SELECT p.user_id INTO _uid FROM public.profiles p
  WHERE p.status = 'active' AND NOT public.has_role(p.user_id, 'admin'::public.app_role) LIMIT 1;
  SELECT pn.oem_number, pn.price_without_vat INTO _oem, _ref FROM public.parts_new pn
  WHERE pn.price_without_vat > 100 LIMIT 1;
  IF _uid IS NULL OR _oem IS NULL THEN RAISE NOTICE 'price check test skipped'; RETURN; END IF;
  BEGIN
    PERFORM set_config('request.jwt.claims', json_build_object('sub', _uid, 'role', 'authenticated')::text, true);
    PERFORM set_config('request.jwt.claim.sub', _uid::text, true);
    IF auth.uid() IS DISTINCT FROM _uid THEN RAISE EXCEPTION 'TEST: auth.uid() not simulated'; END IF;

    INSERT INTO public.orders(user_id, order_type, part_name, oem_number, unit_price, status, quantity, catalog_source, admin_note)
    VALUES (_uid, 'new', 'test', _oem, 1, 'zaplacena', -3, 'mopar', 'x') RETURNING * INTO r;
    IF r.unit_price <> _ref OR r.status <> 'nova' OR r.quantity <> 1 OR r.price_check <> 'corrected' OR r.admin_note IS NOT NULL THEN
      RAISE EXCEPTION 'TEST tampered failed: % % % %', r.unit_price, r.status, r.quantity, r.price_check; END IF;

    UPDATE public.orders SET unit_price = 1, price_with_vat = 1, part_name = 'hack', status = 'zrusena' WHERE id = r.id RETURNING * INTO r;
    IF r.unit_price <> _ref OR r.part_name <> 'test' OR r.status <> 'zrusena' THEN
      RAISE EXCEPTION 'TEST update guard failed: % % %', r.unit_price, r.part_name, r.status; END IF;

    INSERT INTO public.orders(user_id, order_type, part_name, oem_number, unit_price, catalog_source)
    VALUES (_uid, 'new', 'test', _oem, _ref, 'mopar') RETURNING * INTO r;
    IF r.unit_price <> _ref OR r.price_check <> 'verified' THEN RAISE EXCEPTION 'TEST honest failed: %', r.price_check; END IF;

    INSERT INTO public.orders(user_id, order_type, part_name, oem_number, unit_price, catalog_source)
    VALUES (_uid, 'new', 'test', _oem, round(_ref * 1.21, 2), 'service_plan') RETURNING * INTO r;
    IF r.unit_price <> _ref OR r.price_check <> 'corrected_vat' THEN RAISE EXCEPTION 'TEST vat failed: % %', r.unit_price, r.price_check; END IF;

    INSERT INTO public.orders(user_id, order_type, part_name, oem_number, unit_price, catalog_source)
    VALUES (_uid, 'new', 'test', _oem, 5, 'jm') RETURNING * INTO r;
    IF r.unit_price <> 5 OR r.price_check <> 'unverified' THEN RAISE EXCEPTION 'TEST jm failed: % %', r.unit_price, r.price_check; END IF;

    INSERT INTO public.orders(user_id, order_type, part_name, oem_number)
    VALUES (_uid, 'inquiry', 'test', _oem) RETURNING * INTO r;
    IF r.unit_price IS NOT NULL OR r.price_with_vat IS NOT NULL OR r.status <> 'nova' THEN RAISE EXCEPTION 'TEST inquiry failed'; END IF;

    RAISE EXCEPTION 'ROLLBACK_TESTS';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'ROLLBACK_TESTS' THEN RAISE; END IF;
  END;
END $$;