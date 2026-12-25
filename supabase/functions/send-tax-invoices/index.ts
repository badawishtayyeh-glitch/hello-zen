// Supabase Edge Function entry point. The logic is in handler.ts.
// Optional setting (Edge Function secret): JOFOTARA_URL, the address of the
// real JoFotara. Set it only on the production project. Without it, live
// invoices stay waiting and only practice invoices are answered.
import { adminClient, callerClient, optionalEnv } from "../_shared/supabase.ts";
import { makeSendTaxInvoicesHandler } from "./handler.ts";
import { sendToJoFotara } from "./jofotara.ts";
import type { TaxDocument } from "./xml.ts";

const url = optionalEnv("JOFOTARA_URL");

const handler = makeSendTaxInvoicesHandler({
  async mayUse(auth, branchId) {
    const { error } = await callerClient(auth).rpc("open_tax_documents", { p_branch_id: branchId });
    return { error };
  },
  async claim(branchId) {
    const { data, error } = await adminClient().rpc("claim_tax_documents", { p_branch_id: branchId, p_live: Boolean(url) });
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
});

Deno.serve(async (req) => {
  try {
    return await handler(req);
  } catch (e) {
    console.error("send-tax-invoices failed", (e as Error)?.message);
    return new Response(JSON.stringify({ error: "Unexpected server error" }), {
      status: 500,
      headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" },
    });
  }
});
