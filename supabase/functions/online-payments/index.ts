// Supabase Edge Function entry point. The logic is in handler.ts.
// Deploy with --no-verify-jwt: guests and PayTabs have no login.
//
// Settings (Edge Function secrets), all optional outside production:
//   ONLINE_PAYMENTS_LIVE  "yes" only on the production project. Then only live
//                         payments work; without it, only practice and test.
//   APP_URL               the app's address, needed when live. Otherwise the
//                         address the guest came from is used.
//   PAYTABS_URL           PayTabs' address; Jordan's if empty.
import { adminClient, callerClient, optionalEnv } from "../_shared/supabase.ts";
import { makeOnlinePaymentsHandler } from "./handler.ts";
import { payTabs, type Result } from "./paytabs.ts";

const live = optionalEnv("ONLINE_PAYMENTS_LIVE") === "yes";

async function must<T>(answer: PromiseLike<{ data: unknown; error: { message: string } | null }>): Promise<T> {
  const { data, error } = await answer;
  if (error) throw new Error(error.message);
  return data as T;
}

const handler = makeOnlinePaymentsHandler({
  live,
  appUrl: optionalEnv("APP_URL") ?? null,
  functionUrl: `${optionalEnv("SUPABASE_URL")}/functions/v1/online-payments`,
  payTabs: payTabs(optionalEnv("PAYTABS_URL") ?? "https://secure-jordan.paytabs.com"),
  start: (v) =>
    adminClient().rpc("start_online_payment", {
      p_key: v.key, p_bill_id: v.bill_id ?? null, p_order_no: v.order_no ?? null, p_split: v.split ?? null, p_amount: v.amount, p_tip: v.tip ?? 0,
      p_expected_total: v.expected_total, p_submission_id: v.submission_id, p_live: live, p_return_to: v.return_to,
    }) as never,
  savePage: (id, tranRef, url) => must(adminClient().rpc("save_online_page", { p_id: id, p_tran_ref: tranRef, p_page_url: url })),
  payment: (id, key) => adminClient().rpc("online_payment_for_server", { p_id: id, p_key: key }) as never,
  saveResult: (id, r: Result) =>
    must(adminClient().rpc("save_online_result", {
      p_id: id, p_result: r.result, p_tran_ref: r.tran_ref, p_total: r.total, p_currency: r.currency, p_message: r.message,
    })),
  async staffMayUse(auth, branchId) {
    const { error } = await callerClient(auth).rpc("open_online_payments", { p_branch_id: branchId });
    return { error };
  },
  claimWork: (branchId) => must(adminClient().rpc("claim_online_work", { p_branch_id: branchId, p_live: live })),
  saveRefund: (id, r: Result) =>
    must(adminClient().rpc("save_online_refund", {
      p_id: id, p_result: r.result === "paid" ? "done" : r.result, p_tran_ref: r.tran_ref, p_message: r.message,
    })),
});

Deno.serve(async (req) => {
  try {
    return await handler(req);
  } catch (e) {
    console.error("online-payments failed", (e as Error)?.message);
    return new Response(JSON.stringify({ error: "Unexpected server error" }), {
      status: 500,
      headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" },
    });
  }
});
