// Sends one document to JoFotara and reads the answer. The rule behind it: a
// lost or unclear answer is never taken as "no". It becomes "unknown", and the
// same document (same id) is sent again later; JoFotara then says that it has
// it already and returns the same QR code.

export interface TaxError {
  code: string;
  message?: string;
}
export interface Answer {
  status: "accepted" | "rejected" | "unknown";
  qr: string | null;
  errors: TaxError[];
  raw: string;
}

const YES = new Set(["SUBMITTED", "ALREADY_SUBMITTED", "PASS"]);
const NO = new Set(["NOT_SUBMITTED", "ERROR", "REJECT", "REJECTED"]);

// Names are compared without upper and lower case, to be safe.
function field(o: unknown, name: string): unknown {
  if (o === null || typeof o !== "object" || Array.isArray(o)) return undefined;
  return Object.entries(o).find(([k]) => k.toUpperCase() === name)?.[1];
}
const text = (v: unknown) => (typeof v === "string" || typeof v === "number" ? String(v).trim() : "");

export function readAnswer(httpStatus: number, raw: string): Answer {
  const unknown = (code: string): Answer => ({ status: "unknown", qr: null, errors: [{ code, message: `HTTP ${httpStatus}` }], raw });
  // Wrong keys: nothing was recorded, and trying again does not help.
  if (httpStatus === 401 || httpStatus === 403) return { status: "rejected", qr: null, errors: [{ code: "keys" }], raw };
  let body: unknown;
  try {
    body = JSON.parse(raw);
  } catch {
    return unknown("no_answer");
  }
  const results = field(body, "EINV_RESULTS");
  const states = [field(body, "EINV_STATUS"), field(results, "STATUS")].map((s) => text(s).toUpperCase());
  const list = field(results, "ERRORS");
  const errors: TaxError[] = (Array.isArray(list) ? list : []).map((e) => ({
    code: "jofotara",
    message: [text(field(e, "EINV_CODE")), text(field(e, "EINV_MESSAGE"))].filter(Boolean).join(": ").slice(0, 500),
  }));
  const qr = text(field(body, "EINV_QR")) || text(field(results, "EINV_QR"));
  const yes = states.some((s) => YES.has(s)), no = states.some((s) => NO.has(s)) || errors.length > 0;

  if (httpStatus >= 200 && httpStatus < 300 && yes && qr && !no) return { status: "accepted", qr, errors: [], raw };
  if (no && !yes && !qr) return { status: "rejected", qr: null, errors: errors.length ? errors : [{ code: "refused" }], raw };
  return unknown("unclear_answer");
}

export async function sendToJoFotara(
  url: string,
  keys: { client_id: string; secret_key: string },
  xml: string,
  doFetch: typeof fetch = fetch,
): Promise<Answer> {
  const bytes = new TextEncoder().encode(xml);
  let binary = "";
  for (let i = 0; i < bytes.length; i += 8192) binary += String.fromCharCode(...bytes.subarray(i, i + 8192));
  try {
    const res = await doFetch(url, {
      method: "POST",
      headers: { "Client-Id": keys.client_id, "Secret-Key": keys.secret_key, "Content-Type": "application/json" },
      body: JSON.stringify({ invoice: btoa(binary) }),
      signal: AbortSignal.timeout(30_000),
    });
    return readAnswer(res.status, await res.text());
  } catch (e) {
    console.error("JoFotara did not answer", (e as Error)?.name);   // never the request: it holds the keys
    return { status: "unknown", qr: null, errors: [{ code: "no_answer" }], raw: "" };
  }
}
