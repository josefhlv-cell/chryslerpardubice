import { requireCaller } from "../_shared/caller.ts";
const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-supabase-client-platform, x-supabase-client-platform-version, x-supabase-client-runtime, x-supabase-client-runtime-version',
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response(null, { headers: corsHeaders });
  }

  try {
    const caller = await requireCaller(req, corsHeaders, "admin");
    if (caller instanceof Response) return caller;
    const { mode } = await req.json().catch(() => ({ mode: 'auto' }));

    const { createClient } = await import('https://esm.sh/@supabase/supabase-js@2');
    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
    );

    // Completed/cancelled orders are moved to the "Vyřízené" archive, never deleted here.
    // Permanent deletion stays a manual admin action in the archive.
    const completedStatuses = ['vyrizena', 'zrusena', 'dorucena'];

    let query = supabase
      .from('orders')
      .update({ archived_at: new Date().toISOString() })
      .in('status', completedStatuses)
      .is('archived_at', null);

    if (mode === 'auto') {
      const sevenDaysAgo = new Date(Date.now() - 7 * 24 * 60 * 60 * 1000).toISOString();
      query = query.lt('updated_at', sevenDaysAgo);
    }

    const { data, error } = await query.select('id');

    if (error) {
      console.error('Cleanup error:', error);
      return json({ success: false, error: error.message }, 500);
    }

    const archived = data?.length || 0;
    console.log(`Cleanup ${mode}: archived ${archived} orders`);

    return json({ success: true, archived, deleted: 0, mode });
  } catch (e) {
    console.error('cleanup-orders error:', e);
    return json({ success: false, error: e instanceof Error ? e.message : 'Unknown error' }, 500);
  }
});

function json(data: any, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}
