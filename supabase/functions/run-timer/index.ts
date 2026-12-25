// Supabase Edge Function entry point. The logic is in handler.ts.
// Deploy with --no-verify-jwt: the timer has no login, only its own key.
// Optional settings (Edge Function secrets):
//   RESEND_API_KEY and EMAIL_FROM   the email service, and the sender, e.g.
//                  "Hello-Zen <hello@example.com>". Without both: practice mode.
//   APP_URL        the address of the app, for the button in the emails
//   JOFOTARA_URL   see send-tax-invoices
import { json } from "../_shared/http.ts";
import { adminClient, callerClient, optionalEnv } from "../_shared/supabase.ts";
import { documentDeps, taxIsLive } from "../send-tax-invoices/deps.ts";
import type { Email } from "./emails.ts";
import { makeRunTimerHandler } from "./handler.ts";
import { sendWithResend } from "./resend.ts";

const key = optionalEnv("RESEND_API_KEY"), from = optionalEnv("EMAIL_FROM");

async function ask<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await adminClient().rpc(name, args);
  if (error) throw new Error(`${name}: ${error.message}`);
  return data as T;
}

const handler = makeRunTimerHandler({
  isTimerKey: (k) => ask<boolean>("is_timer_key", { p_key: k }),
  async mayStart(auth) {
    const { error } = await callerClient(auth).rpc("timer_status");
    return { error };
  },
  // Its own address, never one from the request.
  saveServer: (byTimer) =>
    ask("save_timer_server", {
      p_url: `${optionalEnv("SUPABASE_URL")}/functions/v1/run-timer`, p_emails_live: Boolean(key && from), p_tax_live: taxIsLive, p_by_timer: byTimer,
    }),
  claimEmails: () => ask<{ taken: number; emails: Email[] }>("claim_emails", {}),
  sendEmail: key && from ? (m) => sendWithResend(key, from, m) : null,
  async saveEmail(id, status, subject, html, error) {
    await ask("save_email", { p_id: id, p_status: status, p_subject: subject, p_html: html, p_error: error })
      // Not saved: free again after 5 minutes; Resend does not send it twice.
      .catch((e) => console.error("Email not saved", id, e.message));
  },
  taxBranches: () => ask<string[]>("branches_with_tax_documents", { p_live: taxIsLive }),
  tax: documentDeps,
  appUrl: optionalEnv("APP_URL"),
});

Deno.serve(async (req) => {
  try {
    return await handler(req);
  } catch (e) {
    console.error("run-timer failed", (e as Error)?.message);
    return json(500, { error: "Unexpected server error" });
  }
});
