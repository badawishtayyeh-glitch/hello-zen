// send-tax-invoices: sends the waiting tax invoices and credit notes of one
// branch. The app calls it after a payment or refund, and again while
// something is waiting.
//
//   1. Asks the database AS THE CALLER whether they may see this branch's
//      bills. This function adds no permission logic of its own.
//   2. Takes the waiting documents. The database hands each one to one caller
//      at a time, together with the company's JoFotara keys.
//   3. Practice documents are answered here and go nowhere. Live documents go
//      to JoFotara, but only when this server has the setting JOFOTARA_URL.
//   4. Saves each answer. Neither the keys nor the documents are sent back.
//
// Request:  POST { branch_id }
// Replies:  200 { accepted, rejected, unknown }   how many of each
//           400/403/404 { error, code }           refused by the database
import { type DbError, json, optionalString, readRequest, statusForDbError } from "../_shared/http.ts";
import type { Answer } from "./jofotara.ts";
import { type TaxDocument, toXml } from "./xml.ts";

export interface DocumentDeps {
  claim(branchId: string): Promise<TaxDocument[]>;
  send(keys: { client_id: string; secret_key: string }, xml: string): Promise<Answer>;
  save(id: string, xml: string, answer: Answer): Promise<void>;
}
export interface SendDeps extends DocumentDeps {
  mayUse(auth: string, branchId: string): Promise<{ error: DbError | null }>;
}

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

// Also used by run-timer, when nobody has the app open.
export async function sendDocuments(deps: DocumentDeps, branch: string) {
  const count = { accepted: 0, rejected: 0, unknown: 0 };
  // Twice, so that credit notes can follow the invoice they correct.
  for (let round = 0; round < 2; round++) {
    const documents = await deps.claim(branch);
    if (!documents.length) break;
    for (const d of documents) {
      // After a lost answer exactly the same text goes out again.
      const xml = d.xml ?? toXml(d);
      const answer: Answer = d.mode === "practice"
        ? { status: "accepted", qr: `HELLO-ZEN PRACTICE | NOT A TAX INVOICE | ${d.number}`, errors: [], raw: "practice" }
        : d.keys
        ? await deps.send(d.keys, xml)
        : { status: "rejected", qr: null, errors: [{ code: "keys" }], raw: "" };
      await deps.save(d.id, xml, answer);
      count[answer.status]++;
    }
  }
  return count;
}

export function makeSendTaxInvoicesHandler(deps: SendDeps) {
  return async (req: Request): Promise<Response> => {
    const r = await readRequest(req);
    if (r instanceof Response) return r;
    const branch = optionalString(r.body, "branch_id");
    if (branch instanceof Response) return branch;
    if (!branch || !UUID.test(branch)) return json(400, { error: "branch_id is required" });

    const { error } = await deps.mayUse(r.auth, branch);
    if (error) return json(statusForDbError(error), { error: error.message, code: error.code });

    return json(200, await sendDocuments(deps, branch));
  };
}
