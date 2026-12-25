// Tests for online-payments, with the database and PayTabs replaced by fakes.
// Run: deno test supabase/functions/tests/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { makeOnlinePaymentsHandler, type OnlinePayment, type OnlineRefund, type PayDeps } from "../online-payments/handler.ts";
import { payTabs, type Result } from "../online-payments/paytabs.ts";

const ID = "10000000-0000-4000-8000-000000000001", BRANCH = "a3000000-0000-4000-8000-000000000001";
const KEY = "very-secret-key";
const pay = (over: Partial<OnlinePayment> = {}): OnlinePayment => ({
  id: ID, mode: "test", status: "open", held: true, over: false, profile_id: "123", server_key: KEY, total: 14.036, currency: "JOD", tran_ref: "TST1",
  page_url: "https://pay/1", return_to: "http://app.test", branch_id: BRANCH, title: "Olive - bill 1", ...over,
});
const tran = (status: string, over: Record<string, unknown> = {}) => ({
  tran_ref: "TST1", tran_type: "Sale", cart_id: ID, cart_currency: "JOD", cart_amount: "14.036", payment_result: { response_status: status, response_message: "x" }, ...over,
});

// answers: what PayTabs says, one after another; an Error = the connection is lost.
function setup(p: OnlinePayment, answers: unknown[] = [], over: Partial<PayDeps> = {}, refunds: OnlineRefund[] = []) {
  const asked: { path: string; body: Record<string, unknown>; key: string | null }[] = [];
  const saved: Result[] = [], pages: string[] = [], refunded: Result[] = [];
  const fake = ((url: string, init: RequestInit) => {
    asked.push({ path: new URL(url).pathname, body: JSON.parse(init.body as string), key: new Headers(init.headers).get("authorization") });
    const a = answers.shift();
    if (a instanceof Error || a === undefined) return Promise.reject(a ?? new Error("lost"));
    return Promise.resolve(a instanceof Response ? a : Response.json(a));
  }) as typeof fetch;
  const handler = makeOnlinePaymentsHandler({
    live: false, appUrl: null, functionUrl: "https://db.test/functions/v1/online-payments", payTabs: payTabs("https://paytabs.test/", fake),
    start: () => Promise.resolve({ data: p, error: null }),
    savePage: (_id, ref, url) => { pages.push(`${ref} ${url}`); return Promise.resolve(); },
    payment: (id, key) => Promise.resolve(id === ID && key !== "other" ? { data: p, error: null } : { data: null, error: { code: "P0002", message: "Payment not found" } }),
    saveResult: (_id, r) => { saved.push(r); return Promise.resolve(r.result === "unknown" ? "open" : r.result); },
    staffMayUse: (auth) => Promise.resolve({ error: auth === "Bearer staff" ? null : { code: "42501", message: "no" } }),
    claimWork: () => Promise.resolve({ payments: refunds.length ? [] : [p], refunds: refunds.splice(0) }),
    saveRefund: (_id, r) => { refunded.push(r); return Promise.resolve(); },
    ...over,
  });
  return { handler, asked, saved, pages, refunded };
}
const post = (body: unknown, path = "", headers: Record<string, string> = {}) =>
  new Request(`https://db.test/online-payments${path}`, { method: "POST", headers: { Authorization: "Bearer guest", Origin: "http://app.test", ...headers }, body: typeof body === "string" ? body : JSON.stringify(body) });
async function sign(body: string, key = KEY) {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return [...new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(body)))].map((b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.test("pay: starting opens a PayTabs page, and the phone never gets the key", async () => {
  const s = setup(pay({ status: "starting", page_url: null }), [{ tran_ref: "TST1", redirect_url: "https://secure/1" }]);
  const res = await s.handler(post({ action: "start", key: "k", language: "ar" }));
  const text = await res.text();
  assertEquals(JSON.parse(text), { id: ID, url: "https://secure/1" });
  assert(!text.includes(KEY));
  assertEquals(s.asked[0].key, KEY);
  const { profile_id, cart_id, cart_amount, cart_currency, callback, paypage_ttl, paypage_lang } = s.asked[0].body;
  assertEquals([profile_id, cart_id, cart_amount, cart_currency, callback, paypage_ttl, paypage_lang],
    [123, ID, 14.036, "JOD", "https://db.test/functions/v1/online-payments/callback", 10, "ar"]);
  assertEquals(s.pages, ["TST1 https://secure/1"]);
});

Deno.test("pay: no page means nothing was paid, and the share is free again", async () => {
  for (const answer of [new Error("lost"), Response.json({ code: 1, message: "Authentication failed" }, { status: 401 }), { tran_ref: "T", redirect_url: "javascript:x" }]) {
    const s = setup(pay({ status: "starting", page_url: null }), [answer]);
    assertEquals((await s.handler(post({ action: "start", key: "k" }))).status, 502);
    assertEquals(s.saved[0].result, "failed");
  }
});

Deno.test("pay: the same press again opens no second page", async () => {
  const s = setup(pay({ again: true }));
  assertEquals((await (await s.handler(post({ action: "start", key: "k" }))).json()).url, "https://pay/1");
  const t = setup(pay({ again: true, page_url: null }));
  assertEquals((await t.handler(post({ action: "start", key: "k" }))).status, 409);
  assertEquals([...s.asked, ...t.asked], []);
});

Deno.test("pay: a live server needs the app's own address", async () => {
  const s = setup(pay({ mode: "live" }), [], { live: true });
  assertEquals((await s.handler(post({ action: "start", key: "k" }))).status, 500);
});

Deno.test("pay: only a message with the right signature counts", async () => {
  const body = JSON.stringify(tran("A"));
  const s = setup(pay());
  assertEquals((await s.handler(post(body, "/callback"))).status, 401);
  assertEquals((await s.handler(post(body, "/callback", { signature: await sign(body, "other") }))).status, 401);
  assertEquals((await s.handler(post(body.replace("14.036", "1.000"), "/callback", { signature: await sign(body) }))).status, 401);
  assertEquals((await s.handler(post(JSON.stringify(tran("A", { cart_id: BRANCH })), "/callback", { signature: await sign(body) }))).status, 401);
  assertEquals(s.saved, []);
  assertEquals((await s.handler(post(body, "/callback", { signature: await sign(body) }))).status, 200);
  assertEquals([s.saved[0].result, s.saved[0].total, s.saved[0].currency, s.saved[0].tran_ref], ["paid", 14.036, "JOD", "TST1"]);
});

Deno.test("pay: a payment without a key accepts no message, even one signed with an empty key", async () => {
  const body = JSON.stringify(tran("A"));
  for (const p of [pay({ mode: "practice", server_key: null }), pay({ server_key: null })]) {
    const s = setup(p);
    assertEquals((await s.handler(post(body, "/callback", { signature: "0".repeat(64) }))).status, 401);
    assertEquals(s.saved, []);
  }
});

Deno.test("pay: held, pending and refund messages are not payments", async () => {
  for (const t of [tran("H"), tran("P"), tran("A", { tran_type: "Refund" }), tran("?")]) {
    const body = JSON.stringify(t), s = setup(pay());
    await s.handler(post(body, "/callback", { signature: await sign(body) }));
    assertEquals(s.saved[0].result, "unknown");
  }
});

Deno.test("pay: coming back proves nothing and leads to the app", async () => {
  const s = setup(pay());
  const res = await s.handler(post("respStatus=A&tranRef=TST1", `/return?id=${ID}`));
  assertEquals([res.status, res.headers.get("location")], [303, "http://app.test/t#bill"]);
  assertEquals((await s.handler(post("x", "/return?id=evil"))).status, 404);
  assertEquals(s.saved, []);
});

Deno.test("pay: a check asks PayTabs, and a lost answer is never a no", async () => {
  const check = { action: "check", key: "k", id: ID };
  const cases: [unknown, Partial<OnlinePayment>, Result["result"]][] = [
    [[tran("D"), tran("A")], {}, "paid"], [tran("D"), {}, "failed"], [new Error("lost"), { over: true }, "unknown"],
    [[], {}, "unknown"], [[], { over: true }, "failed"], [new Response("busy", { status: 503 }), { over: true }, "unknown"],
    [Response.json({ message: "bad key" }, { status: 401 }), { over: true }, "unknown"],
  ];
  for (const [answer, over, expected] of cases) {
    const s = setup(pay(over), [answer]);
    await s.handler(post(check));
    assertEquals(s.saved[0].result, expected, JSON.stringify([answer, over]));
  }
  const s = setup(pay());
  assertEquals((await s.handler(post({ ...check, key: "other" }))).status, 404);
});

Deno.test("pay: practice pages work only for practice payments and never on a live server", async () => {
  const press = { action: "practice", key: "k", id: ID, pay: true };
  const real = setup(pay());
  assertEquals((await real.handler(post(press))).status, 403);
  const live = setup(pay({ mode: "practice" }), [], { live: true });
  assertEquals((await live.handler(post(press))).status, 403);
  const s = setup(pay({ mode: "practice", server_key: null }));
  assertEquals(await (await s.handler(post(press))).json(), { status: "paid" });
  assertEquals([...real.saved, ...live.saved, ...s.asked], []);
});

Deno.test("pay: staff's app needs a login for the waiting work", async () => {
  const s = setup(pay({ over: true, held: false }), [[]]);
  assertEquals((await s.handler(post({ action: "work", branch_id: BRANCH }))).status, 403);
  assertEquals((await s.handler(post({ action: "work", branch_id: BRANCH }, "", { Authorization: "Bearer staff" }))).status, 200);
  assertEquals(s.saved.length, 1);
});

Deno.test("refund: sent once; after a lost answer PayTabs is asked first", async () => {
  const refund = { id: BRANCH, amount: 5, again: false, mode: "test", currency: "JOD", tran_ref: "TST1", profile_id: "123", server_key: KEY } as const;
  const done = tran("A", { tran_type: "Refund", cart_id: BRANCH, tran_ref: "TST9" });
  const cases: [boolean, unknown[], Result["result"], string[]][] = [
    [false, [done], "paid", ["/payment/request"]],
    [false, [new Error("lost")], "unknown", ["/payment/request"]],
    [true, [[done]], "paid", ["/payment/query"]],
    [true, [new Error("lost")], "unknown", ["/payment/query"]],
    [true, [[], done], "paid", ["/payment/query", "/payment/request"]],
    [false, [tran("P", { tran_type: "Refund", cart_id: BRANCH })], "unknown", ["/payment/request"]],
    [false, [tran("D", { tran_type: "Refund", cart_id: BRANCH })], "failed", ["/payment/request"]],
    [false, [Response.json({ code: 4, message: "Duplicate Request" }, { status: 400 })], "unknown", ["/payment/request"]],
  ];
  for (const [again, answers, expected, paths] of cases) {
    const s = setup(pay(), answers, {}, [{ ...refund, again }]);
    await s.handler(post({ action: "work", branch_id: BRANCH }, "", { Authorization: "Bearer staff" }));
    assertEquals([s.refunded[0].result, s.asked.map((a) => a.path)], [expected, paths]);
  }
});

Deno.test("refund: money that came too late goes back at once", async () => {
  const body = JSON.stringify(tran("A"));
  const s = setup(pay(), [tran("A", { tran_type: "Refund", cart_id: BRANCH })], { saveResult: () => Promise.resolve("extra") },
    [{ id: BRANCH, amount: 14.036, again: false, mode: "test", currency: "JOD", tran_ref: "TST1", profile_id: "123", server_key: KEY }]);
  assertEquals((await s.handler(post(body, "/callback", { signature: await sign(body) }))).status, 200);
  assertEquals([s.asked[0].body.tran_type, s.asked[0].body.tran_ref, s.asked[0].body.cart_amount, s.refunded[0].result], ["refund", "TST1", 14.036, "paid"]);
});
