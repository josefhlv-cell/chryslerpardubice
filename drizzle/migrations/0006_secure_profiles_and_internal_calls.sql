CREATE TABLE IF NOT EXISTS public.internal_call_secret (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  secret text NOT NULL DEFAULT replace(gen_random_uuid()::text || gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
);
ALTER TABLE public.internal_call_secret ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.internal_call_secret FROM PUBLIC, anon, authenticated;
INSERT INTO public.internal_call_secret DEFAULT VALUES ON CONFLICT DO NOTHING;
COMMENT ON TABLE public.internal_call_secret IS 'Server-only secret proving that a backend function call comes from the database (triggers, scheduled jobs). No client access.';

CREATE OR REPLACE FUNCTION public.internal_call_headers()
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT jsonb_build_object(
    'Content-Type', 'application/json',
    'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im56bWVpbHV2cG1jaGlweXNzZG1zIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzI1ODM5MDksImV4cCI6MjA4ODE1OTkwOX0.1jnb06nPP9H91B7UYZK593JyeoMNyQCysp3VKUmcPa4',
    'x-internal-secret', (SELECT secret FROM public.internal_call_secret LIMIT 1)
  );
$fn$;
REVOKE ALL ON FUNCTION public.internal_call_headers() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.verify_internal_secret(_secret text)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
  SELECT _secret IS NOT NULL AND length(_secret) >= 32
     AND EXISTS (SELECT 1 FROM public.internal_call_secret s WHERE s.secret = _secret);
$fn$;
REVOKE ALL ON FUNCTION public.verify_internal_secret(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_internal_secret(text) TO service_role;

DO $do$
DECLARE r record; d text; n text;
BEGIN
  FOR r IN
    SELECT p.oid, p.proname FROM pg_proc p
    WHERE p.pronamespace = 'public'::regnamespace
      AND p.proname IN ('trg_send_push_on_notification','trg_dispatch_jm_order','trg_email_admins_new_fault',
                        'trg_email_admins_new_order','trg_email_admins_new_service_booking',
                        'trg_email_admins_new_support_message','trg_email_admins_new_tow')
  LOOP
    d := pg_get_functiondef(r.oid);
    n := regexp_replace(d,
      'jsonb_build_object\(\s*''Content-Type''\s*,\s*''application/json''\s*,\s*''Authorization''\s*,\s*''Bearer [^'']+''\s*\)',
      'public.internal_call_headers()', 'g');
    IF n = d THEN RAISE EXCEPTION 'header pattern not found in %', r.proname; END IF;
    EXECUTE n;
  END LOOP;
END
$do$;

CREATE OR REPLACE FUNCTION public.profiles_guard_privileged_fields()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $fn$
BEGIN
  -- Server-side processes and administrators may set everything.
  IF coalesce(auth.role(), '') <> 'authenticated' OR public.has_role(auth.uid(), 'admin') THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.discount_percent := 0;
    NEW.status := CASE WHEN NEW.account_type = 'business' THEN 'pending' ELSE 'active' END;
    RETURN NEW;
  END IF;
  NEW.user_id := OLD.user_id;
  NEW.account_type := OLD.account_type;
  NEW.status := OLD.status;
  NEW.discount_percent := OLD.discount_percent;
  RETURN NEW;
END;
$fn$;
REVOKE ALL ON FUNCTION public.profiles_guard_privileged_fields() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS profiles_guard_privileged_fields ON public.profiles;
CREATE TRIGGER profiles_guard_privileged_fields
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.profiles_guard_privileged_fields();