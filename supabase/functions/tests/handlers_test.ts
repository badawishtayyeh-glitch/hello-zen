// Tests for the Edge Function logic, with Supabase replaced by small fakes.
// Run: deno test supabase/functions/tests/
import { assertEquals } from "jsr:@std/assert@1";
import { type InviteDeps, makeInviteStaffHandler } from "../invite-staff/handler.ts";
import { type BlockDeps, makeSetUserBlockedHandler } from "../set-user-blocked/handler.ts";

const AUTH = "Bearer user-token";
const ID = "c0000000-0000-0000-0000-000000000001";
const PERSON = "00000000-0000-0000-0000-000000000006";

function post(body: unknown, auth: string | null = AUTH): Request {
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  if (auth) headers["Authorization"] = auth;
  return new Request("http://localhost/fn", {
    method: "POST",
    headers,
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

// A fake that records every call.
function inviteFakes(over: Partial<InviteDeps> = {}) {
  const calls: string[] = [];
  const deps: InviteDeps = {
    createInvite: (auth, args) => {
      calls.push(`createInvite ${auth} ${args.p_email} ${args.p_role_id} ${args.p_branch_id}`);
      return Promise.resolve({ data: ID, error: null });
    },
    loginExists: (email) => {
      calls.push(`loginExists ${email}`);
      return Promise.resolve(false);
    },
    sendInviteEmail: (email, id) => {
      calls.push(`send ${email} ${id}`);
      return Promise.resolve({ error: null });
    },
    markEmailSent: (id) => {
      calls.push(`mark ${id}`);
      return Promise.resolve();
    },
    ...over,
  };
  return { deps, calls };
}

const validInvite = {
  email: " New.Cashier@Example.com ",
  role_id: "cashier",
  customer_id: "a0000000-0000-0000-0000-000000000000",
  brand_id: "a2000000-0000-0000-0000-000000000001",
  branch_id: "a3000000-0000-0000-0000-000000000001",
};

Deno.test("invite: new person gets the email, sent time recorded", async () => {
  const { deps, calls } = inviteFakes();
  const res = await makeInviteStaffHandler(deps)(post(validInvite));
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { invitation_id: ID, email_sent: true, existing_login: false });
  assertEquals(calls, [
    `createInvite ${AUTH} ${validInvite.email} cashier ${validInvite.branch_id}`,
    "loginExists new.cashier@example.com",
    `send new.cashier@example.com ${ID}`,
    `mark ${ID}`,
  ]);
});

Deno.test("invite: the database is asked first, with the caller's own login", async () => {
  const { deps, calls } = inviteFakes();
  await makeInviteStaffHandler(deps)(post(validInvite, "Bearer someone-else"));
  assertEquals(calls[0].startsWith("createInvite Bearer someone-else "), true);
});

Deno.test("invite: existing login gets no email and no second account", async () => {
  const { deps, calls } = inviteFakes({ loginExists: () => Promise.resolve(true) });
  const res = await makeInviteStaffHandler(deps)(post(validInvite));
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { invitation_id: ID, email_sent: false, existing_login: true });
  assertEquals(calls.some((c) => c.startsWith("send")), false);
});

Deno.test("invite: refused by the database = no email, and the reason is passed on", async () => {
  for (const [code, status] of [["42501", 403], ["23505", 409], ["22023", 400], ["P0002", 404], ["XX000", 500]] as const) {
    const { deps, calls } = inviteFakes({
      createInvite: () => Promise.resolve({ data: null, error: { code, message: "nope" } }),
    });
    const res = await makeInviteStaffHandler(deps)(post(validInvite));
    assertEquals(res.status, status, `code ${code}`);
    assertEquals(await res.json(), { error: "nope", code });
    assertEquals(calls, [], `no email for code ${code}`);
  }
});

Deno.test("invite: email failure keeps the invite and reports 502", async () => {
  const { deps, calls } = inviteFakes({
    sendInviteEmail: () => Promise.resolve({ error: { message: "rate limit", code: "over_email_send_rate_limit" } }),
  });
  const res = await makeInviteStaffHandler(deps)(post(validInvite));
  assertEquals(res.status, 502);
  assertEquals(await res.json(), { invitation_id: ID, email_sent: false, error: "rate limit" });
  assertEquals(calls.some((c) => c.startsWith("mark")), false);
});

Deno.test("invite: login created meanwhile is treated as existing login", async () => {
  const { deps } = inviteFakes({
    sendInviteEmail: () => Promise.resolve({ error: { message: "exists", code: "email_exists" } }),
  });
  const res = await makeInviteStaffHandler(deps)(post(validInvite));
  assertEquals(res.status, 200);
  assertEquals((await res.json()).existing_login, true);
});

Deno.test("invite: bad requests are refused before anything happens", async () => {
  const cases: [Request, number][] = [
    [post(validInvite, null), 401],
    [post(validInvite, "Basic abc"), 401],
    [post("not json"), 400],
    [post([1, 2]), 400],
    [post({ role_id: "cashier" }), 400],
    [post({ ...validInvite, branch_id: 5 }), 400],
    [new Request("http://localhost/fn", { method: "GET", headers: { Authorization: AUTH } }), 405],
  ];
  for (const [req, status] of cases) {
    const { deps, calls } = inviteFakes();
    const res = await makeInviteStaffHandler(deps)(req);
    assertEquals(res.status, status);
    assertEquals(calls, []);
  }
});

Deno.test("invite: browser pre-check (OPTIONS) is answered", async () => {
  const { deps } = inviteFakes();
  const res = await makeInviteStaffHandler(deps)(new Request("http://localhost/fn", { method: "OPTIONS" }));
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("Access-Control-Allow-Origin"), "*");
  await res.body?.cancel();
});

// ---------------------------------------------------------------------------
function blockFakes(over: Partial<BlockDeps> = {}) {
  const calls: string[] = [];
  const deps: BlockDeps = {
    setBlocked: (auth, args) => {
      calls.push(`setBlocked ${auth} ${args.p_user_id} ${args.p_blocked}`);
      return Promise.resolve({ error: null });
    },
    lockLogin: (id, locked) => {
      calls.push(`lock ${id} ${locked}`);
      return Promise.resolve({ error: null });
    },
    ...over,
  };
  return { deps, calls };
}

Deno.test("block: database first (as the caller), then the login is locked", async () => {
  const { deps, calls } = blockFakes();
  const res = await makeSetUserBlockedHandler(deps)(post({ user_id: PERSON, blocked: true }));
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { blocked: true, login_locked: true });
  assertEquals(calls, [`setBlocked ${AUTH} ${PERSON} true`, `lock ${PERSON} true`]);
});

Deno.test("unblock: the login is unlocked", async () => {
  const { deps, calls } = blockFakes();
  const res = await makeSetUserBlockedHandler(deps)(post({ user_id: PERSON, blocked: false }));
  assertEquals(res.status, 200);
  assertEquals(calls[1], `lock ${PERSON} false`);
  await res.body?.cancel();
});

Deno.test("block: refused by the database = login is NOT touched", async () => {
  for (const [code, status] of [["42501", 403], ["23514", 400], ["P0002", 404]] as const) {
    const { deps, calls } = blockFakes({
      setBlocked: () => Promise.resolve({ error: { code, message: "no" } }),
    });
    const res = await makeSetUserBlockedHandler(deps)(post({ user_id: PERSON, blocked: true }));
    assertEquals(res.status, status);
    assertEquals(calls, []);
    await res.body?.cancel();
  }
});

Deno.test("block: lock failure is reported so it can be retried", async () => {
  const { deps } = blockFakes({ lockLogin: () => Promise.resolve({ error: { message: "auth down" } }) });
  const res = await makeSetUserBlockedHandler(deps)(post({ user_id: PERSON, blocked: true }));
  assertEquals(res.status, 502);
  assertEquals(await res.json(), { blocked: true, login_locked: false, error: "auth down" });
});

Deno.test("block: bad input is refused before anything happens", async () => {
  for (const body of [{ user_id: "abc", blocked: true }, { user_id: PERSON, blocked: "yes" }, {}]) {
    const { deps, calls } = blockFakes();
    const res = await makeSetUserBlockedHandler(deps)(post(body));
    assertEquals(res.status, 400);
    assertEquals(calls, []);
    await res.body?.cancel();
  }
});
