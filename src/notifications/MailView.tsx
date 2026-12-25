// Shows an email the way it was written. In a sandbox: nothing in it can run
// or open anything in this page.
export function MailView({ subject, html }: { subject: string; html: string }) {
  return <iframe title={subject} sandbox="" srcDoc={html} className="mt-2 h-96 w-full rounded-lg bg-white ring-1 ring-slate-200" />
}
