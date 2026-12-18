// Identifies who is calling a backend function.
// - "internal": the database (triggers, scheduled jobs) or another backend function
// - "user": a signed-in person, with their admin flag
// The public (anon) key alone is never accepted.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.0";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

export type Caller =
  | { kind: "internal" }
  | { kind: "user"; userId: string; isAdmin: boolean };

export async function identifyCaller(req: Request): Promise<Caller | null> {
  const admin = createClient(SUPABASE_URL, SERVICE_ROLE, { auth: { persistSession: false } });
  const header = req.headers.get("Authorization") ?? "";
  const token = header.toLowerCase().startsWith("bearer ") ? header.slice(7).trim() : "";

  if (token && token === SERVICE_ROLE) return { kind: "internal" };

  const secret = req.headers.get("x-internal-secret");
  if (secret) {
    const { data } = await admin.rpc("verify_internal_secret", { _secret: secret });
    if (data === true) return { kind: "internal" };
  }

  if (!token) return null;
  const { data, error } = await admin.auth.getUser(token);
  if (error || !data?.user) return null;

  const { data: role } = await admin
    .from("user_roles").select("role")
    .eq("user_id", data.user.id).eq("role", "admin").maybeSingle();
  return { kind: "user", userId: data.user.id, isAdmin: !!role };
}

/** Returns the caller, or a ready 401/403 response when the caller is not allowed. */
export async function requireCaller(
  req: Request,
  corsHeaders: Record<string, string>,
  level: "signed-in" | "admin",
): Promise<Caller | Response> {
  const deny = (status: number, error: string) =>
    new Response(JSON.stringify({ ok: false, success: false, error }), {
      status, headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  const caller = await identifyCaller(req);
  if (!caller) return deny(401, "Unauthorized");
  if (level === "admin" && caller.kind === "user" && !caller.isAdmin) return deny(403, "Forbidden");
  return caller;
}
