CREATE POLICY "Admins can update profiles"
ON public.profiles FOR UPDATE TO authenticated
USING (public.has_role(auth.uid(), 'admin'::public.app_role))
WITH CHECK (public.has_role(auth.uid(), 'admin'::public.app_role));

-- Regression tests exercise the actual RLS policies. Every probe rolls back
-- within a subtransaction, including the updated_at trigger and JWT settings.
DO $$
DECLARE
  admin_id uuid;
  customer_id uuid;
  target_id uuid;
  affected integer;
BEGIN
  SELECT user_id INTO admin_id FROM public.user_roles WHERE role='admin' LIMIT 1;
  SELECT p.user_id, p.id INTO customer_id, target_id FROM public.profiles p
    WHERE p.account_type='business'
      AND NOT EXISTS (SELECT 1 FROM public.user_roles r WHERE r.user_id=p.user_id AND r.role='admin')
    LIMIT 1;
  IF admin_id IS NULL OR target_id IS NULL THEN
    RAISE EXCEPTION 'Approval regression checks require an administrator and a company profile';
  END IF;

  BEGIN
    PERFORM set_config('request.jwt.claim.sub',admin_id::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',admin_id,'role','authenticated')::text,true);
    SET LOCAL ROLE authenticated;
    UPDATE public.profiles SET discount_percent=discount_percent WHERE id=target_id;
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected<>1 THEN RAISE EXCEPTION 'Administrator cannot update company profile'; END IF;
    RAISE SQLSTATE 'Z0001' USING MESSAGE='rollback successful administrator probe';
  EXCEPTION WHEN SQLSTATE 'Z0001' THEN NULL;
  END;

  BEGIN
    PERFORM set_config('request.jwt.claim.sub',customer_id::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',customer_id,'role','authenticated')::text,true);
    SET LOCAL ROLE authenticated;
    UPDATE public.profiles SET discount_percent=discount_percent WHERE user_id=admin_id;
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected<>0 THEN RAISE EXCEPTION 'Customer can update another user profile'; END IF;
    RAISE SQLSTATE 'Z0001' USING MESSAGE='rollback successful customer isolation probe';
  EXCEPTION WHEN SQLSTATE 'Z0001' THEN NULL;
  END;

  BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
    SET LOCAL ROLE anon;
    UPDATE public.profiles SET discount_percent=discount_percent WHERE id=target_id;
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected<>0 THEN RAISE EXCEPTION 'Anonymous visitor can update company profile'; END IF;
    RAISE SQLSTATE 'Z0001' USING MESSAGE='rollback successful anonymous isolation probe';
  EXCEPTION WHEN SQLSTATE 'Z0001' THEN NULL;
  END;
END $$;