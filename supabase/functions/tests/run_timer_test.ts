// Tests for run-timer, with the database and Resend replaced by fakes.
// Run: deno test supabase/functions/tests/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { type Email, writeEmail } from "../run-timer/emails.ts";
import { makeRunTimerHandler, type TimerDeps } from "../run-timer/handler.ts";
import { type SendAnswer, sendWithResend } from "../run-timer/resend.ts";

const email = (over: Partial<Email> = {}): Email => ({
  id: "10000000-0000-4000-8000-000000000001", to: "sara@zen.test", kind: "review_case", data: { stars: 2 }, language: "en", name_en: "Sara", name_ar: null,
  place: { customer_en: "Group", brand_en: "Burgers", brand_ar: "برغر", branch_en: "Abdoun" }, ...over,
});
const numbers = { sales: 100, bills: 8, average: 12.5, service_charge: 10, tax: 17.6, tips: 0, refunds: 4, discount: 0, uncollected: 0, cancelled: 0, drawer_short: 0 };
const report = (over = {}) => email({
  kind: "report",
  data: {
    every: "week", from: "2026-12-13", to: "2026-12-19", before_from: "2026-12-06", before_to: "2026-12-12", orders: 9, reviews: { count: 2, average: 4.5, open_cases: 1 },
    money: [{ currency: "JOD", now: numbers, before: { ...numbers, sales: 80 }, dishes: [{ name_en: "Tea <b>", name_ar: "شاي", quantity: 3, sales: 3 }], places: [{ name_en: "Abdoun", brand_name_en: "Burgers", sales: 60 }, { name_en: "Sweifieh", brand_name_en: "Burgers", sales: 40 }] }],
    ...over,
  },
});

function fakes(rounds: Email[][], over: Partial<TimerDeps> = {}) {
  const calls: string[] = [], saved: string[][] = [];
  const deps: TimerDeps = {
    isTimerKey: (k) => Promise.resolve(k === "right"),
    mayStart: (a) => Promise.resolve({ error: a === "Bearer super" ? null : { code: "42501", message: "Only a Platform Super Admin can do this" } }),
    saveServer: (t) => { calls.push(`server ${t}`); return Promise.resolve(); },
    claimEmails: () => { const e = rounds.shift() ?? []; return Promise.resolve({ taken: e.length, emails: e }); },
    sendEmail: null,
    saveEmail: (id, status, subject, _h, error) => { saved.push([id, status, subject, error ?? ""]); return Promise.resolve(); },
    taxBranches: () => Promise.resolve([]),
    tax: { claim: () => Promise.resolve([]), send: () => Promise.reject(), save: () => Promise.resolve() },
    ...over,
  };
  return { deps, calls, saved, run: (headers: Record<string, string> = { "x-timer-key": "right" }) => makeRunTimerHandler(deps)(new Request("http://localhost/fn", { method: "POST", headers, body: "{}" })) };
}

Deno.test("timer: only its key or a Super Admin may start it", async () => {
  const { run, calls } = fakes([]);
  assertEquals((await run({ "x-timer-key": "wrong" })).status, 403);
  assertEquals((await run({})).status, 401);
  assertEquals((await run({ Authorization: "Bearer owner" })).status, 403);
  assertEquals((await run({ "x-timer-key": "wrong", Authorization: "Bearer super" })).status, 403);
  assertEquals(calls, []);
  assertEquals((await run({ Authorization: "Bearer super" })).status, 200);
  assertEquals((await run()).status, 200);
  assertEquals(calls, ["server false", "server true"]);
});

Deno.test("timer: practice mode writes emails and sends nothing", async () => {
  const { run, saved } = fakes([[email()], [email({ id: "2" })]]);
  assertEquals(await (await run()).json(), { sent: 0, practice: 2, failed: 0, retry: 0, tax: 0 });
  assertEquals(saved.map((s) => s[1]), ["practice", "practice"]);
  assertEquals(saved[0][2], "A guest gave 2 of 5 stars · Burgers · Abdoun");
});

Deno.test("timer: a wrong key of the email service stops this run; the rest waits", async () => {
  let sent = 0;
  const { run, saved } = fakes([[email(), email({ id: "2" })], [email({ id: "3" })]], {
    sendEmail: () => { sent++; return Promise.resolve({ status: "retry", stop: true, error: "401" } as SendAnswer); },
  });
  assertEquals((await (await run()).json()).retry, 2);
  assertEquals(sent, 1);
  assertEquals(saved.length, 2);
});

Deno.test("timer: one bad email does not stop the others, nor does one branch", async () => {
  let n = 0;
  const { run, saved } = fakes([[email(), email({ id: "2" })]], {
    sendEmail: () => Promise.resolve(n++ ? { status: "sent", error: null } : { status: "failed", error: "422" }),
    taxBranches: () => Promise.resolve(["a", "b"]),
    tax: {
      claim: (b) => b === "a" ? Promise.reject(new Error("x")) : Promise.resolve(saved.length < 9 && n++ < 3 ? [{ id: "t", mode: "practice", xml: "<x/>", number: "1" } as never] : []),
      send: () => Promise.reject(), save: () => Promise.resolve(),
    },
  });
  assertEquals(await (await run()).json(), { sent: 1, practice: 0, failed: 1, retry: 0, tax: 1 });
});

Deno.test("timer: stops in time", async () => {
  let t = 0;
  const { run, saved } = fakes([[email()], [email({ id: "2" })], [email({ id: "3" })]], { now: () => (t += 15_000) });
  await run();
  assert(saved.length < 3);
});

Deno.test("emails: what people typed cannot become code or a second line", () => {
  const m = writeEmail(email({ kind: "price_decided", data: { approved: false, item_en: 'Tea"><script>x</script>\r\nBcc: a@b', current: 1, requested: 2, currency: "JOD", note: "<img src=x onerror=1>" } }), 'https://x.test/"');
  assert(!m.html.includes("<script") && !m.html.includes("<img"));
  assert(m.html.includes("&lt;img src=x onerror=1&gt;"));
  assert(!/[\r\n]/.test(m.subject));
});

Deno.test("emails: every kind in both languages, without empty places", () => {
  const price = { item_en: "Tea", item_ar: "شاي", current: 1, requested: 1.25, currency: "JOD" };
  const all: [Email["kind"], unknown][] = [["review_case", { stars: 1 }], ["review_case_late", { stars: 1 }], ["price_request", price], ["price_request", { ...price, second: true }],
    ["price_decided", { ...price, approved: true }], ["tax_refused", { company_en: "Foods", company_ar: "أغذية" }], ["test", {}]];
  for (const language of ["en", "ar"] as const) {
    for (const [kind, data] of all) {
      const m = writeEmail(email({ kind, data, language, place: kind === "test" ? null : { customer_en: "Group" } }), undefined);
      assert(m.subject.length > 5 && !/undefined|null|\{|NaN/.test(m.subject + m.html), kind + m.subject + m.html);
      assert(m.html.includes(language === "ar" ? 'dir="rtl"' : 'dir="ltr"'));
    }
  }
  assert(writeEmail(email({ kind: "price_request", data: price }), "https://app.test").html.includes("1.250 JOD"));
});

Deno.test("emails: a report shows the numbers, the change and the places", () => {
  const { subject, html } = writeEmail(report(), "https://app.test");
  assertEquals(subject, "Weekly report, 13 Dec 2026 – 19 Dec 2026 · Burgers · Abdoun");
  for (const x of ["100.000 JOD", "80.000 JOD", "Sweifieh", "Tea &lt;b&gt; × 3", "4.5 of 5 (2 reviews)", "Refunds"]) assert(html.includes(x), x);
  assert(!html.includes("Discounts"));
  assert(writeEmail(report({ money: [] }), undefined).html.includes("No sales in this time."));
});

Deno.test("resend: what each answer means", async () => {
  const send = (status: number, body: unknown) => sendWithResend("k", "f", { id: "i", to: "sara@zen.test", subject: "s", html: "h" }, (_u, init) => {
    assertEquals((init!.headers as Record<string, string>)["Idempotency-Key"], "i");
    return Promise.resolve(new Response(JSON.stringify(body), { status }));
  });
  assertEquals((await send(200, { id: "x" })).status, "sent");
  assertEquals((await send(422, { name: "invalid_parameter", message: "bad sara@zen.test" })), { status: "failed", error: "422 invalid_parameter bad …" });
  assertEquals((await send(401, { name: "missing_api_key" })).stop, true);
  assertEquals((await send(400, { name: "validation_error", message: "API key is invalid" })).stop, true);
  assertEquals((await send(429, { name: "daily_quota_exceeded" })).stop, true);
  assertEquals((await send(500, {})).status, "retry");
  assertEquals((await send(409, { name: "invalid_idempotent_request" })).status, "sent");
  assertEquals((await sendWithResend("k", "f", { id: "i", to: "a", subject: "s", html: "h" }, () => Promise.reject(new Error("net")))).status, "retry");
});
