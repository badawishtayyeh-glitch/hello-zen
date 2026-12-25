// online-payments: everything between our database and the payment company.
// Guests have no login, so this function is public. Each way in proves itself:
//
//   POST /                { action: "start" | "check" | "practice", key, ... }
//                         from a guest's phone, with the key it got by
//                         scanning; the database checks it.
//   POST /                { action: "work", branch_id } from staff, with their
//                         login: asks about payments nobody answered about and
//                         sends waiting refunds.
//   POST /callback        from PayTabs, signed with the company's server key.
//   POST or GET /return   the guest's browser comes back from PayTabs. Nothing
//                         in it is believed; it only leads back to the app.
//
// A phone saying "I paid" never counts. Only PayTabs' signed message, or its
// answer to our own question, does. Server keys never leave this function.
import { corsHeaders, type DbError, json, optionalString, readRequest, statusForDbError } from "../_shared/http.ts";
import { isSigned, type PayTabs, readTransaction, type Result } from "./paytabs.ts";

export interface OnlinePayment {
  id: string; mode: "practice" | "test" | "live"; status: string; held: boolean; over: boolean; profile_id: string | null; server_key: string | null
  total: number; currency: string; tran_ref: string | null; page_url: string | null; return_to: string; branch_id: string; title: string; again?: boolean;
}
export interface OnlineRefund {
  id: string; amount: number; again: boolean; mode: OnlinePayment["mode"]; currency: string; tran_ref: string; profile_id: string | null; server_key: string | null;
}
type Reply<T> = Promise<{ data: T | null; error: DbError | null }>;
export interface PayDeps {
  live: boolean;
  appUrl: string | null;      // the app's address; required when live
  functionUrl: string;        // this function's own public address
  payTabs: PayTabs;
  start(v: Record<string, unknown>): Reply<OnlinePayment>;
  savePage(id: string, tranRef: string, url: string): Promise<void>;
  payment(id: string, key: string | null): Reply<OnlinePayment>;
  saveResult(id: string, r: Result): Promise<string>;
  staffMayUse(auth: string, branchId: string): Promise<{ error: DbError | null }>;
  claimWork(branchId: string): Promise<{ payments: OnlinePayment[]; refunds: OnlineRefund[] }>;
  saveRefund(id: string, r: Result): Promise<void>;
}

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const PAGE_MINUTES = 10;   // the database holds the share for twelve
const MAX_MESSAGE = 200_000;
const refused = (e: DbError & { details?: string }) => json(statusForDbError(e), { error: e.message, code: e.code, details: e.details });

export function makeOnlinePaymentsHandler(d: PayDeps) {
  const account = (p: { profile_id: string | null; server_key: string | null }) =>
    p.profile_id && p.server_key ? { profile_id: p.profile_id, server_key: p.server_key } : null;

  async function sendRefunds(refunds: OnlineRefund[]) {
    for (const r of refunds) {
      const a = account(r);
      const none = { tran_ref: null, total: null, currency: null };
      await d.saveRefund(r.id, r.mode === "practice" ? { ...none, result: "paid", message: "practice" }
        : a ? await d.payTabs.refund(a, r) : { ...none, result: "failed", message: "no server key" });
    }
  }
  // Money that came too late goes back at once, if possible.
  async function save(p: OnlinePayment, r: Result): Promise<string> {
    const status = await d.saveResult(p.id, r);
    if (status === "extra") {
      try { await sendRefunds((await d.claimWork(p.branch_id)).refunds); } catch (e) { console.error("Refund waits", (e as Error)?.message); }
    }
    return status;
  }
  async function ask(p: OnlinePayment): Promise<string> {
    const a = account(p);
    if (p.mode === "practice") return p.held ? p.status : await save(p, { result: "failed", tran_ref: null, total: null, currency: null, message: "practice" });
    return a ? await save(p, await d.payTabs.check(a, p.id, p.over)) : p.status;
  }

  async function start(body: Record<string, unknown>, origin: string | null): Promise<Response> {
    const app = d.appUrl ?? (d.live ? null : origin);
    if (!app || !/^https?:\/\/[^/]+/.test(app)) return json(500, { error: "The app's address is not set" });
    const { data: p, error } = await d.start({ ...body, return_to: app.replace(/\/+$/, "") });
    if (error || !p) return refused(error ?? { message: "No answer" });
    if (p.again) {
      // The same press again. A second page could be paid twice.
      return p.page_url && p.held ? json(200, { id: p.id, url: p.page_url }) : json(409, { error: "This payment was already started", code: "23514", details: "online_again" });
    }
    if (p.mode === "practice") {
      const url = `${p.return_to}/pay-practice/${p.id}`;
      await d.savePage(p.id, `PRACTICE-${p.id.slice(0, 8)}`, url);
      return json(200, { id: p.id, url });
    }
    const a = account(p);
    const page = a
      ? await d.payTabs.openPage(a, {
        id: p.id, total: Number(p.total), currency: p.currency, title: p.title, language: body.language === "ar" ? "ar" : "en",
        callback: `${d.functionUrl}/callback`, back: `${d.functionUrl}/return?id=${p.id}`, minutes: PAGE_MINUTES,
      })
      : { error: "no server key" };
    if ("error" in page) {
      // The guest never got a page, so nothing can have been paid.
      console.error("PayTabs opened no page", p.id, page.error);
      await d.saveResult(p.id, { result: "failed", tran_ref: null, total: null, currency: null, message: page.error ?? null });
      return json(502, { error: "The payment page could not be opened", code: "23514", details: "online_no_page" });
    }
    await d.savePage(p.id, page.tran_ref, page.url);
    return json(200, { id: p.id, url: page.url });
  }

  async function callback(req: Request): Promise<Response> {
    if (req.method !== "POST") return json(405, { error: "Use POST" });
    const bytes = new Uint8Array(await req.arrayBuffer());
    if (bytes.length > MAX_MESSAGE) return json(413, { error: "Too long" });
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(new TextDecoder().decode(bytes));
    } catch {
      return json(400, { error: "Not JSON" });
    }
    const id = message?.cart_id;
    // The same answer for an unknown payment and a wrong signature.
    if (typeof id !== "string" || !UUID.test(id)) return json(401, { error: "Not accepted" });
    const { data: p } = await d.payment(id, null);
    if (!p || p.mode === "practice" || !(await isSigned(bytes, req.headers.get("signature"), p.server_key ?? ""))) return json(401, { error: "Not accepted" });
    await save(p, readTransaction(message, p.id, "sale"));
    return json(200, { ok: true });
  }

  async function back(req: Request, url: URL): Promise<Response> {
    const id = url.searchParams.get("id") ?? "";
    await req.body?.cancel();
    const { data: p } = UUID.test(id) ? await d.payment(id, null) : { data: null };
    const to = p?.return_to ?? d.appUrl;
    // 303: the browser opens the app with GET, whatever it used here.
    return to ? new Response(null, { status: 303, headers: { Location: `${to}/t#bill`, "Cache-Control": "no-store" } }) : json(404, { error: "Not found" });
  }

  return async (req: Request): Promise<Response> => {
    const url = new URL(req.url);
    if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
    if (url.pathname.endsWith("/callback")) return await callback(req);
    if (url.pathname.endsWith("/return")) return await back(req, url);

    const r = await readRequest(req);
    if (r instanceof Response) return r;
    const { body } = r;
    if (body.action === "work") {
      const branch = optionalString(body, "branch_id");
      if (branch instanceof Response) return branch;
      if (!branch || !UUID.test(branch)) return json(400, { error: "branch_id is required" });
      const { error } = await d.staffMayUse(r.auth, branch);
      if (error) return refused(error);
      const work = await d.claimWork(branch);
      for (const p of work.payments) await ask(p);
      await sendRefunds(work.refunds);
      return json(200, { payments: work.payments.length, refunds: work.refunds.length });
    }

    const key = optionalString(body, "key");
    if (key instanceof Response) return key;
    if (!key) return json(400, { error: "key is required" });
    if (body.action === "start") return await start(body, req.headers.get("origin"));
    if (body.action !== "check" && body.action !== "practice") return json(400, { error: "Unknown action" });
    if (typeof body.id !== "string" || !UUID.test(body.id)) return json(400, { error: "id is required" });
    const { data: p, error } = await d.payment(body.id, key);
    if (error || !p) return refused(error ?? { message: "No answer" });
    const waiting = p.status === "starting" || p.status === "open";
    if (body.action === "check") return json(200, { status: waiting ? await ask(p) : p.status });
    // The buttons on our own practice page.
    if (p.mode !== "practice" || d.live) return json(403, { error: "This is not a practice payment", code: "42501" });
    if (!waiting) return json(200, { status: p.status });
    return json(200, {
      status: await save(p, body.pay === true
        ? { result: "paid", tran_ref: p.tran_ref, total: p.total, currency: p.currency, message: "practice" }
        : { result: "failed", tran_ref: null, total: null, currency: null, message: "practice" }),
    });
  };
}
