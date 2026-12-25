// The database and JoFotara, for send-tax-invoices and run-timer.
import { adminClient, optionalEnv } from "../_shared/supabase.ts";
import type { DocumentDeps } from "./handler.ts";
import { sendToJoFotara } from "./jofotara.ts";
import type { TaxDocument } from "./xml.ts";

const url = optionalEnv("JOFOTARA_URL");
export const taxIsLive = Boolean(url);

export const documentDeps: DocumentDeps = {
  async claim(branchId) {
    const { data, error } = await adminClient().rpc("claim_tax_documents", { p_branch_id: branchId, p_live: taxIsLive });
    if (error) throw new Error(`Could not take the waiting documents: ${error.message}`);
    return (data ?? []) as TaxDocument[];
  },
  send: (keys, xml) => sendToJoFotara(url!, keys, xml),
  async save(id, xml, answer) {
    const { error } = await adminClient().rpc("save_tax_answer", {
      p_id: id, p_status: answer.status, p_xml: xml, p_qr: answer.qr, p_errors: answer.errors, p_answer: answer.raw,
    });
    // Not saved: the document is free again after two minutes and asked again.
    if (error) console.error("Answer not saved", id, error.message);
  },
};
