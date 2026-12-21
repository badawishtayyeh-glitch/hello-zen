// invite-staff: the app calls this instead of calling invite_staff() directly.
//
//   1. Creates the invite by calling the database's invite_staff() AS THE
//      CALLER. The database decides whether they may (no-escalation rule,
//      suspended customers, archived places, duplicates). This function adds
//      no permission logic of its own.
//   2. If the email has no Hello-Zen login yet, asks Supabase Auth to send the
//      invite email (Supabase creates the login; the person sets a password
//      from the link). Then records email_sent_at on the invite.
//   3. If the email already has a login, no email is sent: the new role is
//      added the next time that person logs in (the app calls
//      accept_my_invitations() after every login).
//
// Request:  POST { email, role_id, customer_id?, brand_id?, branch_id? }
// Replies:  200 { invitation_id, email_sent, existing_login }
//           400/403/404/409 { error, code }  refused by the database
//           502 { invitation_id, email_sent: false, error }  invite saved, email failed
import { type DbError, json, optionalString, readRequest, statusForDbError } from "../_shared/http.ts";

export interface InviteDeps {
  // Calls invite_staff() as the logged-in caller.
  createInvite(
    auth: string,
    args: { p_email: string; p_role_id: string; p_customer_id: string | null; p_brand_id: string | null; p_branch_id: string | null },
  ): Promise<{ data: string | null; error: DbError | null }>;
  // Does a Hello-Zen login already exist for this (lower-case) email?
  loginExists(email: string): Promise<boolean>;
  // Supabase Auth "invite user by email".
  sendInviteEmail(email: string, invitationId: string): Promise<{ error: { message: string; code?: string } | null }>;
  markEmailSent(invitationId: string): Promise<void>;
}

export function makeInviteStaffHandler(deps: InviteDeps) {
  return async (req: Request): Promise<Response> => {
    const r = await readRequest(req);
    if (r instanceof Response) return r;
    const { auth, body } = r;

    const email = optionalString(body, "email");
    const role = optionalString(body, "role_id");
    const customer = optionalString(body, "customer_id");
    const brand = optionalString(body, "brand_id");
    const branch = optionalString(body, "branch_id");
    for (const v of [email, role, customer, brand, branch]) if (v instanceof Response) return v;
    if (!email || !role) return json(400, { error: "email and role_id are required" });

    const { data: invitationId, error } = await deps.createInvite(auth, {
      p_email: email as string,
      p_role_id: role as string,
      p_customer_id: customer as string | null,
      p_brand_id: brand as string | null,
      p_branch_id: branch as string | null,
    });
    if (error) return json(statusForDbError(error), { error: error.message, code: error.code });
    if (!invitationId) return json(500, { error: "The invite was not created" });

    const normalized = (email as string).trim().toLowerCase();
    if (await deps.loginExists(normalized)) {
      return json(200, { invitation_id: invitationId, email_sent: false, existing_login: true });
    }

    const sent = await deps.sendInviteEmail(normalized, invitationId);
    if (sent.error) {
      // Someone created a login for this email in the meantime: same as above.
      if (sent.error.code === "email_exists") {
        return json(200, { invitation_id: invitationId, email_sent: false, existing_login: true });
      }
      return json(502, { invitation_id: invitationId, email_sent: false, error: sent.error.message });
    }
    await deps.markEmailSent(invitationId);
    return json(200, { invitation_id: invitationId, email_sent: true, existing_login: false });
  };
}
