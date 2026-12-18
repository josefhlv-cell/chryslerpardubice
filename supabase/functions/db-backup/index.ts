import { requireCaller } from "../_shared/caller.ts";
const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-supabase-client-platform, x-supabase-client-platform-version, x-supabase-client-runtime, x-supabase-client-runtime-version',
};

const BACKUP_TABLES = [
  'profiles',
  'user_roles',
  'user_vehicles',
  'orders',
  'new_part_orders',
  'used_part_requests',
  'service_orders',
  'service_order_parts',
  'service_order_status_history',
  'service_bookings',
  'service_history',
  'service_plans',
  'service_checkins',
  'service_invoices',
  'mechanic_tasks',
  'mechanics',
  'employees',
  'notifications',
  'fault_reports',
  'parts_new',
  'parts_catalog',
  'price_history',
  'feature_flags',
  'vehicle_buyback_requests',
  'vehicle_import_requests',
  'vehicle_inquiries',
  'cars_for_sale',
  'vehicles',
  'ai_conversations',
  'epc_categories',
  'epc_part_links',
  'part_crossref',
  'part_supersessions',
  'service_procedures',
  'service_reviews',
  'admin_sessions',
];

const MAX_RETAINED_DAYS = 7;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response(null, { headers: corsHeaders });
  }

  const SUPABASE_URL = Deno.env.get('SUPABASE_URL');
  const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) {
    return json({ error: 'Missing secrets' }, 500);
  }

  try {
    const { createClient } = await import('https://esm.sh/@supabase/supabase-js@2.45.0');

    // ── Auth: administrator, or the database's own scheduled call ──
    const caller = await requireCaller(req, corsHeaders, "admin");
    if (caller instanceof Response) {
      console.warn('[SECURITY] db-backup: UNAUTHORIZED_ACCESS_ATTEMPT');
      return caller;
    }
    const isScheduled = caller.kind === "internal";

    const body = await req.json().catch(() => ({}));
    const action = body.action || 'backup'; // 'backup' | 'list' | 'cleanup'

    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

    if (action === 'list') {
      const { data, error } = await supabase.storage
        .from('backups')
        .list('daily', { limit: 30, sortBy: { column: 'created_at', order: 'desc' } });
      if (error) throw error;
      return json({ backups: data || [] });
    }

    if (action === 'cleanup') {
      return await cleanupOldBackups(supabase);
    }

    // ── BACKUP ──
    // Each table is written as its own files (10 000 rows per file) and the rows are
    // passed through as text, so the function never holds the whole database in memory.
    const now = new Date();
    const dateStr = now.toISOString().slice(0, 10);
    const timeStr = now.toISOString().slice(11, 19).replace(/:/g, '-');
    const baseName = `backup-${dateStr}_${timeStr}`;
    const fileName = `daily/${baseName}.json`;
    const dataFolder = `data/${baseName}`;

    console.log(`[BACKUP_STARTED] ${fileName} — ${BACKUP_TABLES.length} tables`);

    const PAGE = 1000;
    const PAGES_PER_FILE = 10;
    const restHeaders = {
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`,
    };

    const fetchPage = async (table: string, offset: number, ordered: boolean, withCount: boolean) => {
      const url = `${SUPABASE_URL}/rest/v1/${table}?select=*${ordered ? '&order=id.asc' : ''}&limit=${PAGE}&offset=${offset}`;
      const r = await fetch(url, { headers: withCount ? { ...restHeaders, Prefer: 'count=exact' } : restHeaders });
      const text = await r.text();
      const range = r.headers.get('content-range') || '';
      const total = withCount && /\/\d+$/.test(range) ? Number(range.split('/')[1]) : null;
      return { ok: r.ok, status: r.status, text, total };
    };

    const backupTable = async (table: string) => {
      const files: string[] = [];
      let bytes = 0;
      let chunks: string[] = [];
      const flush = async () => {
        if (chunks.length === 0) return;
        const path = `${dataFolder}/${table}.${String(files.length + 1).padStart(3, '0')}.json`;
        const content = '[' + chunks.join(',') + ']';
        chunks = [];
        const { error } = await supabase.storage.from('backups').upload(
          path, new Blob([content], { type: 'application/json' }),
          { contentType: 'application/json', upsert: true },
        );
        if (error) throw new Error(`upload ${path}: ${error.message}`);
        files.push(path);
        bytes += content.length;
      };

      let ordered = true;
      let first = await fetchPage(table, 0, ordered, true);
      if (!first.ok) { ordered = false; first = await fetchPage(table, 0, ordered, true); }
      if (!first.ok) throw new Error(`HTTP ${first.status}: ${first.text.slice(0, 200)}`);
      if (first.total === null) throw new Error('row count unavailable');
      const total = first.total;

      let offset = 0;
      let page = first;
      while (offset < total) {
        if (offset > 0) {
          page = await fetchPage(table, offset, ordered, false);
          if (!page.ok) throw new Error(`HTTP ${page.status} at offset ${offset}: ${page.text.slice(0, 200)}`);
        }
        const inner = page.text.trim().slice(1, -1);
        if (!inner) break;
        chunks.push(inner);
        offset += PAGE;
        if (chunks.length >= PAGES_PER_FILE) await flush();
      }
      await flush();
      return { rows: total, files, bytes };
    };

    const manifest: Record<string, any> = {
      _meta: { created_at: now.toISOString(), tables: BACKUP_TABLES.length, version: '2.0', data_folder: dataFolder },
      tables: {},
    };
    let totalRows = 0;
    let totalBytes = 0;
    const errors: string[] = [];

    const queue = [...BACKUP_TABLES];
    const worker = async () => {
      for (let table = queue.shift(); table; table = queue.shift()) {
        try {
          const result = await backupTable(table);
          manifest.tables[table] = { rows: result.rows, files: result.files };
          totalRows += result.rows;
          totalBytes += result.bytes;
        } catch (e) {
          const msg = e instanceof Error ? e.message : String(e);
          errors.push(`${table}: ${msg}`);
          console.error(`[BACKUP_TABLE_ERROR] ${table}: ${msg}`);
        }
      }
    };
    await Promise.all([worker(), worker(), worker()]);

    manifest._meta.total_rows = totalRows;
    manifest._meta.errors = errors;

    // The manifest is written last: its presence means the data files are complete.
    const { error: uploadError } = await supabase.storage
      .from('backups')
      .upload(fileName, JSON.stringify(manifest, null, 2), { contentType: 'application/json', upsert: true });

    if (uploadError) {
      console.error(`[BACKUP_FAILED] Upload: ${uploadError.message}`);
      return json({ success: false, error: uploadError.message }, 500);
    }

    const sizeKB = Math.round(totalBytes / 1024);
    console.log(`[BACKUP_CREATED] ${fileName} — ${totalRows} rows, ${sizeKB} KB, ${errors.length} errors`);

    await cleanupOldBackups(supabase).catch((e) =>
      console.error('[BACKUP_CLEANUP_FAILED]', e)
    );

    return json({
      success: errors.length === 0,
      file: fileName,
      tables: BACKUP_TABLES.length,
      total_rows: totalRows,
      size_kb: sizeKB,
      errors: errors.length > 0 ? errors : undefined,
      scheduled: isScheduled,
    }, errors.length === 0 ? 200 : 500);
  } catch (e) {
    const msg = e instanceof Error ? e.message : 'Unknown error';
    console.error(`[BACKUP_FAILED] ${msg}`);
    return json({ success: false, error: msg }, 500);
  }
});

async function cleanupOldBackups(supabase: any) {
  const { data: files } = await supabase.storage
    .from('backups')
    .list('daily', { limit: 100, sortBy: { column: 'created_at', order: 'asc' } });

  if (!files || files.length <= MAX_RETAINED_DAYS) {
    return json({ cleaned: 0 });
  }

  const cutoff = new Date();
  cutoff.setDate(cutoff.getDate() - MAX_RETAINED_DAYS);

  const toDelete = files.filter((f: any) => new Date(f.created_at) < cutoff);

  if (toDelete.length > 0) {
    const paths = toDelete.map((f: any) => `daily/${f.name}`);
    // Remove the data files that belong to each expired backup, then its manifest.
    for (const f of toDelete) {
      const folder = `data/${String(f.name).replace(/\.json$/, '')}`;
      for (;;) {
        const { data: parts } = await supabase.storage.from('backups').list(folder, { limit: 100 });
        if (!parts || parts.length === 0) break;
        const { error } = await supabase.storage.from('backups').remove(parts.map((p: any) => `${folder}/${p.name}`));
        if (error) break;
      }
    }
    await supabase.storage.from('backups').remove(paths);
    console.log(`[BACKUP_CLEANUP] Removed ${toDelete.length} old backups`);
  }

  return json({ cleaned: toDelete.length });
}

function json(data: any, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}
