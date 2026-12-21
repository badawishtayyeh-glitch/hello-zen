// Small helpers shared by the Edge Functions: JSON replies, browser (CORS)
// headers, and turning database error codes into HTTP status codes.

export const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

export interface DbError {
  code?: string;
  message: string;
}

// The staff tools in the database raise these codes (see migration
// 20261221120000). Anything else is treated as an unexpected server error.
export function statusForDbError(err: DbError): number {
  switch (err.code) {
    case "42501": return 403; // not allowed
    case "P0002": return 404; // not found
    case "23505": return 409; // already exists
    case "22023":             // invalid input
    case "23514":             // broken rule (e.g. last Owner)
    case "23503": return 400; // broken link (e.g. wrong customer)
    default: return 500;
  }
}

// Shared opening checks: answer the browser's CORS pre-check, accept only
// POST, require a login token, and read the JSON body.
export async function readRequest(
  req: Request,
): Promise<{ auth: string; body: Record<string, unknown> } | Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json(405, { error: "Use POST" });
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return json(401, { error: "You must be logged in" });
  try {
    const body = await req.json();
    if (body === null || typeof body !== "object" || Array.isArray(body)) {
      return json(400, { error: "The request body must be a JSON object" });
    }
    return { auth, body: body as Record<string, unknown> };
  } catch {
    return json(400, { error: "The request body must be valid JSON" });
  }
}

// A field that must be a string, or missing/null.
export function optionalString(body: Record<string, unknown>, key: string): string | null | Response {
  const v = body[key];
  if (v === undefined || v === null) return null;
  if (typeof v !== "string") return json(400, { error: `${key} must be text` });
  return v;
}
