// Sends one email with Resend (https://resend.com/docs/api-reference/emails/send-email).

export interface SendAnswer {
  // retry = again later with the same email. stop = the same problem waits
  // for every other email too, so do not try the rest now.
  status: "sent" | "failed" | "retry";
  stop?: boolean;
  error: string | null;
}

export async function sendWithResend(
  key: string,
  from: string,
  m: { id: string; to: string; subject: string; html: string },
  fetcher: typeof fetch = fetch,
): Promise<SendAnswer> {
  let res: Response;
  try {
    res = await fetcher("https://api.resend.com/emails", {
      method: "POST",
      // With the same key Resend sends an email only once, also when its
      // first answer got lost.
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json", "Idempotency-Key": m.id },
      body: JSON.stringify({ from, to: [m.to], subject: m.subject, html: m.html }),
      signal: AbortSignal.timeout(10_000),
    });
  } catch {
    return { status: "retry", error: "no answer" };
  }
  if (res.ok) {
    await res.body?.cancel();
    return { status: "sent", error: null };
  }
  const answer = await res.json().catch(() => ({})) as { name?: string; message?: string };
  // The address of a person does not belong in the error list.
  const error = `${res.status} ${answer.name ?? ""} ${answer.message ?? ""}`.replaceAll(m.to, "…").slice(0, 300).trim();
  // Sent before, and only a word in it changed since: it did arrive.
  if (answer.name === "invalid_idempotent_request") return { status: "sent", error: null };
  // Our key, our domain, or our limit: a person can put that right.
  if (res.status === 401 || res.status === 403 || res.status === 429 || /api key/i.test(answer.message ?? "")) return { status: "retry", stop: true, error };
  if (res.status >= 500 || answer.name === "concurrent_idempotent_requests" || answer.name === "resource_locked") return { status: "retry", error };
  return { status: "failed", error };
}
