// Creates the two kinds of Supabase connection the Edge Functions use.
//
//   callerClient(auth)  acts AS the logged-in person who called the function.
//                       Every database rule and staff-tool check applies to
//                       them exactly as in the app. All permission decisions
//                       are made here, inside the database.
//   adminClient()       uses the project's SECRET key, which Supabase gives
//                       to Edge Functions automatically. It is only used for
//                       the two things the database cannot do itself: sending
//                       the invite email and locking a login. It never
//                       decides who is allowed to do what.
//
// The secret key is never in GitHub or in the app: Supabase provides it to
// the function at run time (SUPABASE_SECRET_KEYS, or the older
// SUPABASE_SERVICE_ROLE_KEY).
import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";

function env(name: string): string | undefined {
  const v = Deno.env.get(name);
  return v && v.trim() !== "" ? v : undefined;
}

// New-style keys arrive as a JSON list of named keys; take "default".
function pickKey(jsonVar: string, singleVar: string, legacyVar: string): string {
  const raw = env(jsonVar);
  if (raw) {
    try {
      const keys = JSON.parse(raw) as Record<string, unknown>;
      const k = keys["default"] ?? Object.values(keys)[0];
      if (typeof k === "string" && k !== "") return k;
    } catch {
      // fall through to the single-key variables
    }
  }
  const k = env(singleVar) ?? env(legacyVar);
  if (!k) throw new Error(`Missing ${jsonVar} (or ${legacyVar}) in the function environment`);
  return k;
}

function projectUrl(): string {
  const url = env("SUPABASE_URL");
  if (!url) throw new Error("Missing SUPABASE_URL in the function environment");
  return url;
}

const noSession = { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false };

export function callerClient(authHeader: string): SupabaseClient {
  const key = pickKey("SUPABASE_PUBLISHABLE_KEYS", "SUPABASE_PUBLISHABLE_KEY", "SUPABASE_ANON_KEY");
  return createClient(projectUrl(), key, {
    global: { headers: { Authorization: authHeader } },
    auth: noSession,
  });
}

export function adminClient(): SupabaseClient {
  const key = pickKey("SUPABASE_SECRET_KEYS", "SUPABASE_SECRET_KEY", "SUPABASE_SERVICE_ROLE_KEY");
  return createClient(projectUrl(), key, { auth: noSession });
}

export function optionalEnv(name: string): string | undefined {
  return env(name);
}
