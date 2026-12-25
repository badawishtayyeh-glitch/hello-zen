// Tests for send-tax-invoices, with the database and JoFotara replaced by fakes.
// Run: deno test supabase/functions/tests/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { makeSendTaxInvoicesHandler, type SendDeps } from "../send-tax-invoices/handler.ts";
import { type Answer, readAnswer, sendToJoFotara } from "../send-tax-invoices/jofotara.ts";
import { type TaxDocument, toXml } from "../send-tax-invoices/xml.ts";

const BRANCH = "a3000000-0000-0000-0000-000000000001";
const post = (body: unknown) =>
  new Request("http://localhost/fn", { method: "POST", headers: { Authorization: "Bearer t" }, body: JSON.stringify(body) });

const doc = (over: Partial<TaxDocument> = {}): TaxDocument => ({
  id: "10000000-0000-4000-8000-000000000001", kind: "invoice", mode: "practice", number: "TEST-000001", counter: 1, issue_date: "2026-12-25",
  seller: { name: 'A & "B" <Foods>', tax_number: "12345678", income_source: "42", taxpayer: "sales" },
  lines: [
    { id: 1, name: "طبق", quantity: 3, price: 11, discount: 1.1, amount: 31.9, category: "S", rate: 16, tax: 5.104 },
    { id: 2, name: "Water", quantity: 1, price: 0.1, discount: 0, amount: 0.1, category: "Z", rate: 0, tax: 0 },
  ],
  ...over,
});

function fakes(rounds: TaxDocument[][], over: Partial<SendDeps> = {}) {
  const calls: string[] = [];
  const saved: [string, string, Answer][] = [];
  const deps: SendDeps = {
    mayUse: () => Promise.resolve({ error: null }),
    claim: () => { calls.push("claim"); return Promise.resolve(rounds.shift() ?? []); },
    send: (keys) => { calls.push(`send ${keys.client_id}`); return Promise.resolve({ status: "accepted", qr: "Q", errors: [], raw: "{}" }); },
    save: (id, xml, a) => { saved.push([id, xml, a]); return Promise.resolve(); },
    ...over,
  };
  return { deps, calls, saved };
}

Deno.test("tax: a practice invoice goes nowhere and gets a practice code", async () => {
  const { deps, calls, saved } = fakes([[doc()]]);
  const res = await makeSendTaxInvoicesHandler(deps)(post({ branch_id: BRANCH }));
  assertEquals(await res.json(), { accepted: 1, rejected: 0, unknown: 0 });
  assertEquals(calls, ["claim", "claim"]);
  assert(saved[0][2].qr!.includes("NOT A TAX INVOICE"));
});

Deno.test("tax: a live invoice is sent with the company's keys, and the reply has none", async () => {
  const live = { mode: "live", keys: { client_id: "c", secret_key: "very-secret" } } as const;
  const { deps, calls } = fakes([[doc(live)], [doc(live)]]);
  const res = await makeSendTaxInvoicesHandler(deps)(post({ branch_id: BRANCH }));
  assertEquals(calls, ["claim", "send c", "claim", "send c"]);
  assert(!(await res.text()).includes("very-secret"));
});

Deno.test("tax: after a lost answer the same text is sent again", async () => {
  let sent = "";
  const { deps } = fakes([[doc({ mode: "live", keys: { client_id: "c", secret_key: "s" }, xml: "<same/>" })]], {
    send: (_, xml) => { sent = xml; return Promise.resolve({ status: "unknown", qr: null, errors: [], raw: "" }); },
  });
  const res = await makeSendTaxInvoicesHandler(deps)(post({ branch_id: BRANCH }));
  assertEquals(await res.json(), { accepted: 0, rejected: 0, unknown: 1 });
  assertEquals(sent, "<same/>");
});

Deno.test("tax: without permission or branch nothing is taken", async () => {
  const { deps, calls } = fakes([[doc()]], { mayUse: () => Promise.resolve({ error: { code: "42501", message: "no" } }) });
  const no = await makeSendTaxInvoicesHandler(deps)(post({ branch_id: BRANCH }));
  assertEquals(no.status, 403);
  await no.body?.cancel();
  const bad = await makeSendTaxInvoicesHandler(deps)(post({ branch_id: "x" }));
  assertEquals(bad.status, 400);
  await bad.body?.cancel();
  assertEquals(calls, []);
});

Deno.test("tax: the amounts and names in the document", () => {
  const xml = toXml(doc());
  assert(xml.includes('<cbc:InvoiceTypeCode name="012">388<'));
  assert(xml.includes("A &amp; &quot;B&quot; &lt;Foods&gt;"));
  assert(xml.includes('<cbc:TaxExclusiveAmount currencyID="JO">33.100000<'));
  assert(xml.includes('<cbc:PayableAmount currencyID="JO">37.104000<'));
  const credit = toXml(doc({ kind: "credit_note", reason: "Cold", original: { id: "x", number: "N1", total: 37.104 } }));
  assert(credit.includes(">381<") && credit.includes("<cbc:DocumentDescription>37.104000<") && credit.includes(">Cold<"));
  const income = toXml(doc({ seller: { ...doc().seller, taxpayer: "income" } }));
  assert(income.includes('name="011"') && !income.includes("TaxTotal"));
});

Deno.test("tax: only a clear yes with a QR code is a yes", () => {
  const is = (http: number, body: unknown) => readAnswer(http, typeof body === "string" ? body : JSON.stringify(body)).status;
  assertEquals(is(200, { EINV_STATUS: "SUBMITTED", EINV_QR: "Q", EINV_RESULTS: { status: "PASS", ERRORS: [] } }), "accepted");
  assertEquals(is(200, { EINV_STATUS: "ALREADY_SUBMITTED", EINV_QR: "Q" }), "accepted");
  assertEquals(is(200, { EINV_STATUS: "SUBMITTED" }), "unknown");
  assertEquals(is(200, { EINV_STATUS: "NOT_SUBMITTED", EINV_RESULTS: { status: "ERROR", ERRORS: [{ EINV_CODE: "X", EINV_MESSAGE: "Bad" }] } }), "rejected");
  assertEquals(is(400, { EINV_STATUS: "NOT_SUBMITTED" }), "rejected");
  assertEquals(is(403, "Forbidden"), "rejected");
  assertEquals(is(504, "<html>"), "unknown");
  assertEquals(is(500, {}), "unknown");
  assertEquals(is(200, { EINV_STATUS: "SUBMITTED", EINV_QR: "Q", EINV_RESULTS: { ERRORS: [{ EINV_CODE: "X" }] } }), "unknown");
});

Deno.test("tax: sending: headers, body, and a dropped connection", async () => {
  let seen: RequestInit | undefined;
  const ok = ((_: unknown, init: RequestInit) => {
    seen = init;
    return Promise.resolve(new Response(JSON.stringify({ EINV_STATUS: "SUBMITTED", EINV_QR: "Q" })));
  }) as typeof fetch;
  assertEquals((await sendToJoFotara("http://x", { client_id: "c", secret_key: "s" }, "<a>طبق</a>", ok)).qr, "Q");
  assertEquals((seen!.headers as Record<string, string>)["Secret-Key"], "s");
  const sent = Uint8Array.from(atob(JSON.parse(String(seen!.body)).invoice), (c) => c.charCodeAt(0));
  assertEquals(new TextDecoder().decode(sent), "<a>طبق</a>");
  const lost = (() => Promise.reject(new TypeError("reset"))) as typeof fetch;
  assertEquals((await sendToJoFotara("http://x", { client_id: "c", secret_key: "s" }, "<a/>", lost)).status, "unknown");
});
