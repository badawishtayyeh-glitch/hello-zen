// set-user-blocked: Platform Super Admin blocks or unblocks a person's login.
//
//   1. Calls the database's set_user_blocked() AS THE CALLER. The database
//      decides whether they may (Platform Super Admin with two-step login;
//      the last Owner of a customer cannot be blocked) and records it in the
//      audit log. From that moment the person sees nothing and can change
//      nothing.
//   2. Locks (or unlocks) the login itself in Supabase Auth, so a blocked
//      person cannot log in at all and their existing sessions stop being
//      renewed.
//
// Request:  POST { user_id, blocked }
// Replies:  200 { blocked, login_locked }
//           400/403/404 { error, code }  refused by the database
//           502 { blocked, login_locked: false, error }  blocked in the
//               database, but locking the login failed (safe to retry)
import { type DbError, json, readRequest, statusForDbError } from "../_shared/http.ts";

export interface BlockDeps {
  setBlocked(auth: string, args: { p_user_id: string; p_blocked: boolean }): Promise<{ error: DbError | null }>;
  lockLogin(userId: string, locked: boolean): Promise<{ error: { message: string } | null }>;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function makeSetUserBlockedHandler(deps: BlockDeps) {
  return async (req: Request): Promise<Response> => {
    const r = await readRequest(req);
    if (r instanceof Response) return r;
    const { auth, body } = r;

    const userId = body["user_id"];
    const blocked = body["blocked"];
    if (typeof userId !== "string" || !UUID.test(userId)) return json(400, { error: "user_id must be a person's id" });
    if (typeof blocked !== "boolean") return json(400, { error: "blocked must be true or false" });

    const { error } = await deps.setBlocked(auth, { p_user_id: userId, p_blocked: blocked });
    if (error) return json(statusForDbError(error), { error: error.message, code: error.code });

    const locked = await deps.lockLogin(userId, blocked);
    if (locked.error) {
      return json(502, { blocked, login_locked: false, error: locked.error.message });
    }
    return json(200, { blocked, login_locked: blocked });
  };
}
