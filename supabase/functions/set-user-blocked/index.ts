// Supabase Edge Function entry point. The logic is in handler.ts.
import { adminClient, callerClient } from "../_shared/supabase.ts";
import { makeSetUserBlockedHandler } from "./handler.ts";

// "Ban" for 100 years = locked until unblocked; "none" removes the lock.
const LOCKED_FOR = "876000h";

const handler = makeSetUserBlockedHandler({
  async setBlocked(auth, args) {
    const { error } = await callerClient(auth).rpc("set_user_blocked", args);
    return { error };
  },
  async lockLogin(userId, locked) {
    const { error } = await adminClient().auth.admin.updateUserById(userId, {
      ban_duration: locked ? LOCKED_FOR : "none",
    });
    return { error: error ? { message: error.message } : null };
  },
});

Deno.serve(async (req) => {
  try {
    return await handler(req);
  } catch (e) {
    console.error("set-user-blocked failed", e);
    return new Response(JSON.stringify({ error: "Unexpected server error" }), {
      status: 500,
      headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" },
    });
  }
});
