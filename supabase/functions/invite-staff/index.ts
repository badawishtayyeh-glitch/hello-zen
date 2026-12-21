// Supabase Edge Function entry point. The logic is in handler.ts.
// Optional setting (Edge Function secret): INVITE_REDIRECT_URL, the page the
// invite link opens, e.g. https://app.example.com/accept-invite. It must also
// be listed under Authentication > URL Configuration > Redirect URLs. When it
// is not set, Supabase uses the project's Site URL.
import { adminClient, callerClient, optionalEnv } from "../_shared/supabase.ts";
import { makeInviteStaffHandler } from "./handler.ts";

// Escape the wildcard characters of a LIKE pattern so an email matches only itself.
function likeExact(text: string): string {
  return text.replace(/[\\%_]/g, (c) => "\\" + c);
}

const handler = makeInviteStaffHandler({
  async createInvite(auth, args) {
    const { data, error } = await callerClient(auth).rpc("invite_staff", args);
    return { data: (data as string | null) ?? null, error };
  },
  async loginExists(email) {
    const { data, error } = await adminClient()
      .from("user_profiles").select("id").ilike("email", likeExact(email)).limit(1);
    if (error) throw new Error(`Could not check existing logins: ${error.message}`);
    return (data ?? []).length > 0;
  },
  async sendInviteEmail(email, invitationId) {
    const redirectTo = optionalEnv("INVITE_REDIRECT_URL");
    const { error } = await adminClient().auth.admin.inviteUserByEmail(email, {
      data: { invitation_id: invitationId },
      ...(redirectTo ? { redirectTo } : {}),
    });
    return { error: error ? { message: error.message, code: (error as { code?: string }).code } : null };
  },
  async markEmailSent(invitationId) {
    const { error } = await adminClient()
      .from("invitations").update({ email_sent_at: new Date().toISOString() }).eq("id", invitationId);
    if (error) console.error("Email sent but email_sent_at not saved", invitationId, error.message);
  },
});

Deno.serve(async (req) => {
  try {
    return await handler(req);
  } catch (e) {
    console.error("invite-staff failed", e);
    return new Response(JSON.stringify({ error: "Unexpected server error" }), {
      status: 500,
      headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" },
    });
  }
});
