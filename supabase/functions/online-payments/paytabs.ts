// Talks to PayTabs: opens a payment page, asks what became of a payment, and
// sends money back. The rule behind it: a lost or unclear answer is never
// taken as "no". It becomes "unknown" and is asked again later.
//
// https://docs.paytabs.com (PT2 API). Jordan has its own address.

export interface Account {
  profile_id: string;
  server_key: string;
}
export interface Result {
  result: "paid" | "failed" | "unknown";
  tran_ref: string | null;
  total: number | null;
  currency: string | null;
  message: string | null;
}

type Json = Record<string, unknown>;
const isObject = (v: unknown): v is Json => v !== null && typeof v === "object" && !Array.isArray(v);
const text = (v: unknown) => (typeof v === "string" || typeof v === "number" ? String(v).trim() : "");

const unknown = (message: string): Result => ({ result: "unknown", tran_ref: null, total: null, currency: null, message });

// One transaction, from PayTabs' message or from its answer to a question.
// A = done; H = held for a check, P = pending; the others mean no.
export function readTransaction(t: unknown, id: string, kind: "sale" | "refund"): Result {
  if (!isObject(t) || text(t.cart_id) !== id || text(t.tran_type).toLowerCase() !== kind) return unknown("unclear answer");
  const p = isObject(t.payment_result) ? t.payment_result : {};
  const status = text(p.response_status).toUpperCase();
  const amount = Number(text(t.cart_amount));
  return {
    result: status === "A" ? "paid" : ["D", "E", "X", "C", "V"].includes(status) ? "failed" : "unknown",
    tran_ref: text(t.tran_ref) || null,
    total: text(t.cart_amount) && Number.isFinite(amount) ? amount : null,
    currency: text(t.cart_currency).toUpperCase() || null,
    message: [text(p.response_code), text(p.response_message)].filter(Boolean).join(" ").slice(0, 300) || null,
  };
}

async function hmac(key: string, body: Uint8Array): Promise<Uint8Array> {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", k, body as BufferSource));
}

// PayTabs signs the exact bytes of its message with the company's server key.
export async function isSigned(body: Uint8Array, signature: string | null, key: string): Promise<boolean> {
  if (!key || !signature || !/^[0-9a-f]{64}$/i.test(signature)) return false;
  const right = await hmac(key, body);
  let different = 0;
  for (let i = 0; i < 32; i++) different |= right[i] ^ parseInt(signature.slice(2 * i, 2 * i + 2), 16);
  return different === 0;
}

export function payTabs(url: string, doFetch: typeof fetch = fetch) {
  // The HTTP status and the JSON, or null when there was no usable answer.
  async function ask(path: string, a: Account, body: Json): Promise<{ status: number; body: unknown } | null> {
    try {
      const res = await doFetch(`${url.replace(/\/+$/, "")}${path}`, {
        method: "POST",
        headers: { authorization: a.server_key, "content-type": "application/json" },
        // Only digits come from the database, and PayTabs wants a number.
        body: JSON.stringify({ profile_id: Number(a.profile_id), ...body }),
        redirect: "error",
        signal: AbortSignal.timeout(20_000),
      });
      return { status: res.status, body: await res.json() };
    } catch {
      return null;
    }
  }

  // Every transaction with our id. PayTabs answers with one, or with a list.
  async function find(a: Account, id: string, kind: "sale" | "refund"): Promise<{ found: Result[]; clear: boolean }> {
    const r = await ask("/payment/query", a, { cart_id: id });
    if (!r || r.status >= 500 || r.status === 429 || r.status === 401 || r.status === 403) return { found: [], clear: false };
    const list = Array.isArray(r.body) ? r.body : isObject(r.body) && Array.isArray(r.body.transactions) ? r.body.transactions : [r.body];
    const mine = list.filter((t) => isObject(t) && text(t.cart_id) === id && text(t.tran_type).toLowerCase() === kind);
    return { found: mine.map((t) => readTransaction(t, id, kind)), clear: true };
  }

  return {
    async openPage(a: Account, p: { id: string; total: number; currency: string; title: string; language: "ar" | "en"; callback: string; back: string; minutes: number }) {
      const r = await ask("/payment/request", a, {
        tran_type: "sale", tran_class: "ecom", cart_id: p.id, cart_description: p.title.slice(0, 128), cart_currency: p.currency, cart_amount: p.total,
        callback: p.callback, return: p.back, hide_shipping: true, paypage_lang: p.language, paypage_ttl: p.minutes,
      });
      const b = r && isObject(r.body) ? r.body : {};
      const page = text(b.redirect_url);
      return /^https:\/\//.test(page) && text(b.tran_ref) ? { url: page, tran_ref: text(b.tran_ref) }
        : { error: text(b.message) || (r ? `HTTP ${r.status}` : "no answer") };
    },

    // over: the page can no longer be used, so "nothing found" means not paid.
    async check(a: Account, id: string, over: boolean): Promise<Result> {
      const { found, clear } = await find(a, id, "sale");
      const best = found.find((t) => t.result === "paid") ?? found.find((t) => t.result === "unknown") ?? found[0];
      if (best) return best;
      return clear && over ? { ...unknown("not paid"), result: "failed" } : unknown("no answer yet");
    },

    // again: it may have been done before, so ask first. Never twice.
    async refund(a: Account, p: { id: string; tran_ref: string; amount: number; currency: string; again: boolean }): Promise<Result> {
      if (p.again) {
        const { found, clear } = await find(a, p.id, "refund");
        if (!clear) return unknown("no answer");
        const before = found.find((t) => t.result !== "failed");
        if (before) return before;
      }
      const r = await ask("/payment/request", a, {
        tran_type: "refund", tran_class: "ecom", cart_id: p.id, cart_description: "Refund", cart_currency: p.currency, cart_amount: p.amount, tran_ref: p.tran_ref,
      });
      if (!r || r.status >= 500 || r.status === 429) return unknown("no answer");
      if (isObject(r.body) && r.body.payment_result) return readTransaction(r.body, p.id, "refund");
      // Refused before it became a transaction, for example a wrong key.
      const message = isObject(r.body) ? text(r.body.message) : "";
      return r.status >= 400 && !/duplicate/i.test(message) ? { ...unknown((message || `HTTP ${r.status}`).slice(0, 300)), result: "failed" } : unknown(message || "unclear answer");
    },
  };
}
export type PayTabs = ReturnType<typeof payTabs>;
