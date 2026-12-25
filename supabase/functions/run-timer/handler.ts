// run-timer: sends the emails and tax invoices that wait. The database's
// timer calls it every 5 minutes, but only when something waits.
//
//   1. Who calls? Either the timer with its own key (x-timer-key), or a
//      Platform Super Admin pressing the button. The database decides both.
//   2. Tells the database its address and what it can do, so that the timer
//      knows where to call.
//   3. Emails: without an email service (RESEND_API_KEY and EMAIL_FROM) they
//      are written and kept as practice, and nothing is sent.
//   4. Tax invoices, exactly as send-tax-invoices does it.
//
// Request:  POST {}
// Replies:  200 { sent, practice, failed, retry, tax }   how many of each
//           401/403 { error, code }
import { corsHeaders, type DbError, json, statusForDbError } from "../_shared/http.ts";
import { type DocumentDeps, sendDocuments } from "../send-tax-invoices/handler.ts";
import { type Email, writeEmail } from "./emails.ts";
import type { SendAnswer } from "./resend.ts";

export interface TimerDeps {
  isTimerKey(key: string): Promise<boolean>;
  mayStart(auth: string): Promise<{ error: DbError | null }>;
  saveServer(byTimer: boolean): Promise<void>;
  claimEmails(): Promise<{ taken: number; emails: Email[] }>;
  // Empty = no email service yet.
  sendEmail: ((m: { id: string; to: string; subject: string; html: string }) => Promise<SendAnswer>) | null;
  saveEmail(id: string, status: string, subject: string, html: string, error: string | null): Promise<void>;
  taxBranches(): Promise<string[]>;
  tax: DocumentDeps;
  appUrl?: string;
  now?: () => number;
}

// The rest waits for the next run. Stays well below the time a function gets.
const BUDGET_MS = 40_000;

export function makeRunTimerHandler(deps: TimerDeps) {
  const now = deps.now ?? Date.now;
  return async (req: Request): Promise<Response> => {
    if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
    if (req.method !== "POST") return json(405, { error: "Use POST" });
    const key = req.headers.get("x-timer-key"), auth = req.headers.get("Authorization") ?? "";
    if (key) {
      if (!await deps.isTimerKey(key)) return json(403, { error: "Wrong key" });
    } else {
      if (!auth.startsWith("Bearer ")) return json(401, { error: "You must be logged in" });
      const { error } = await deps.mayStart(auth);
      if (error) return json(statusForDbError(error), { error: error.message, code: error.code });
    }
    await deps.saveServer(Boolean(key));

    const end = now() + BUDGET_MS;
    const count = { sent: 0, practice: 0, failed: 0, retry: 0, tax: 0 };
    let stopped: SendAnswer | null = null;
    while (now() < end && !stopped) {
      const { taken, emails } = await deps.claimEmails();
      if (!taken) break;
      for (const e of emails) {
        const { subject, html } = writeEmail(e, deps.appUrl);
        let status: SendAnswer["status"] | "practice" = "practice", error: string | null = null;
        if (deps.sendEmail) {
          const answer: SendAnswer = stopped ?? await deps.sendEmail({ id: e.id, to: e.to, subject, html });
          if (answer.stop) stopped = answer;
          ({ status, error } = answer);
        }
        await deps.saveEmail(e.id, status, subject, html, error);
        count[status]++;
      }
    }
    // A problem with one branch does not stop the others.
    for (const branch of await deps.taxBranches()) {
      if (now() >= end) break;
      try {
        const c = await sendDocuments(deps.tax, branch);
        count.tax += c.accepted + c.rejected + c.unknown;
      } catch (e) {
        console.error("Tax documents not sent", branch, (e as Error)?.message);
      }
    }
    return json(200, count);
  };
}
