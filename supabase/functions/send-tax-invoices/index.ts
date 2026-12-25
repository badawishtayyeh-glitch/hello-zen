// Supabase Edge Function entry point. The logic is in handler.ts.
// Optional setting (Edge Function secret): JOFOTARA_URL, the address of the
// real JoFotara. Set it only on the production project. Without it, live
// invoices stay waiting and only practice invoices are answered.
import { callerClient } from "../_shared/supabase.ts";
import { documentDeps } from "./deps.ts";
import { makeSendTaxInvoicesHandler } from "./handler.ts";

const handler = makeSendTaxInvoicesHandler({
  async mayUse(auth, branchId) {
    const { error } = await callerClient(auth).rpc("open_tax_documents", { p_branch_id: branchId });
    return { error };
  },
  ...documentDeps,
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
