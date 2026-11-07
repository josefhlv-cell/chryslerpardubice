CREATE INDEX IF NOT EXISTS idx_parts_new_missing_price_queue ON public.parts_new (enrich_attempts, oem_number) INCLUDE (catalog_source) WHERE price_with_vat <= 0 AND enrich_attempts < 3 AND oem_number NOT LIKE 'SAG-%' AND oem_number NOT LIKE 'AK-%';
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;
CREATE INDEX IF NOT EXISTS idx_part_crossref_oem_trgm ON public.part_crossref USING gin (oem_number extensions.gin_trgm_ops);
CREATE INDEX IF NOT EXISTS idx_pipeline_type_processed ON public.auto_pipeline_queue (job_type, processed_at DESC) WHERE processed_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_pipeline_failed_latest ON public.auto_pipeline_queue (job_type, processed_at DESC) WHERE status = 'failed' AND error_message IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_pipeline_recent_activity ON public.auto_pipeline_queue (processed_at DESC NULLS LAST) WHERE status <> 'pending';
CREATE OR REPLACE FUNCTION public.admin_pipeline_summary()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE result jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_role(auth.uid(), 'admin'::public.app_role) THEN
    RAISE EXCEPTION 'Administrator access required' USING ERRCODE = '42501';
  END IF;
  WITH types(job_type) AS (VALUES ('categorize'::text), ('fetch_price'::text), ('match_compat'::text)),
  totals AS (
    SELECT q.job_type,
      count(*) FILTER (WHERE q.status='pending') AS pending,
      count(*) FILTER (WHERE q.status='processing') AS processing,
      count(*) FILTER (WHERE q.status='done') AS done,
      count(*) FILTER (WHERE q.status='failed') AS failed,
      count(*) FILTER (WHERE q.status IN ('pending','processing','done','failed')) AS total,
      count(*) FILTER (WHERE q.status='done' AND q.processed_at >= now()-interval '1 hour') AS per_hour
    FROM public.auto_pipeline_queue q
    WHERE q.job_type IN ('categorize','fetch_price','match_compat')
    GROUP BY q.job_type
  )
  SELECT jsonb_build_object(
    'jobs', (SELECT jsonb_agg(jsonb_build_object(
      'job_type', t.job_type,
      'pending', coalesce(s.pending,0), 'processing', coalesce(s.processing,0),
      'done', coalesce(s.done,0), 'failed', coalesce(s.failed,0),
      'total', coalesce(s.total,0), 'per_hour', coalesce(s.per_hour,0),
      'last_processed', (SELECT q.processed_at FROM public.auto_pipeline_queue q WHERE q.job_type=t.job_type AND q.processed_at IS NOT NULL ORDER BY q.processed_at DESC LIMIT 1),
      'last_error', (SELECT q.error_message FROM public.auto_pipeline_queue q WHERE q.job_type=t.job_type AND q.status='failed' AND q.error_message IS NOT NULL ORDER BY q.processed_at DESC LIMIT 1)
    ) ORDER BY t.job_type) FROM types t LEFT JOIN totals s USING(job_type)),
    'recent', coalesce((SELECT jsonb_agg(to_jsonb(r)) FROM (
      SELECT id,job_type,oem_number,status,processed_at,error_message FROM public.auto_pipeline_queue
      WHERE status <> 'pending' ORDER BY processed_at DESC NULLS LAST LIMIT 25
    ) r), '[]'::jsonb)
  ) INTO result;
  RETURN result;
END;
$function$;
REVOKE ALL ON FUNCTION public.admin_pipeline_summary() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_pipeline_summary() TO authenticated;