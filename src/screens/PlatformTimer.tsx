// Hello-Zen staff: does the timer run, and are emails sent? The numbers say
// nothing about what an email contains or who gets it.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Card, Message } from '../components/ui.tsx'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { formatTime } from '../billing/view.ts'
import { loadTimerStatus, runTimerTest, type MailStatus, type TimerStatus } from '../notifications/api.ts'
import { MailView } from '../notifications/MailView.tsx'

const SHOWN: MailStatus[] = ['sent', 'practice', 'waiting', 'failed']

export function PlatformTimer({ supabase }: { supabase: SupabaseClient }) {
  const { t, language } = useLanguage()
  const [s, setS] = useState<TimerStatus | null>(null)
  const { error, busy, run } = useAction()
  const load = useCallback(() => loadTimerStatus(supabase).then(setS), [supabase])
  // Support staff may not see this: then the card stays away.
  useEffect(() => { load().catch((err) => { if (err?.code !== '42501') console.error(err) }) }, [load])
  if (!s) return null
  const at = (key: 'timerLast' | 'timerAnswered', iso: string) => t(key).replace('{time}', formatTime(iso, language))
  const total = (k: MailStatus) => (s.emails[k] ?? 0) + (k === 'waiting' ? s.emails.sending ?? 0 : 0)
  return (
    <Card title={t('timerTitle')} wide>
      <p className="mb-4 text-sm text-slate-600">{t('timerHelp')}</p>
      <ul className="mb-4 flex flex-col gap-3">
        <State ok={s.runs} title={t(s.runs ? 'timerRuns' : 'timerStopped')}>{s.last_run_at && at('timerLast', s.last_run_at)}</State>
        <State ok={s.connected} title={t(s.connected ? 'timerConnected' : 'timerNotConnected')}>
          {s.connected && (s.last_answer_at ? at('timerAnswered', s.last_answer_at) : t('timerNoAnswerYet'))}</State>
        <State ok={s.emails_live} title={t(s.emails_live ? 'timerLive' : 'timerPractice')} />
      </ul>
      <h2 className="font-semibold">{t('timerWeek')}</h2>
      <dl className="mb-4">
        {SHOWN.filter((k) => total(k) > 0 || k === 'waiting').map((k) => (
          <div key={k} className="flex justify-between border-t border-slate-100 py-1.5"><dt>{t(`mail_${k}`)}</dt><dd className="font-medium">{total(k)}</dd></div>
        ))}
      </dl>
      {s.last_error && <Message kind="error">{t('timerError').replace('{error}', `\u2068${s.last_error}\u2069`)}</Message>}
      <Button type="button" busy={busy} busyLabel={t('timerWorking')} onClick={() => run(async () => { try { await runTimerTest(supabase, language) } finally { await load() } })}>{t('timerTest')}</Button>
      <ErrorLine error={error} />
      {s.my_test && (
        <div className="mt-4">
          <p className="text-sm text-slate-600">{t(`mail_${s.my_test.status}`)}{s.my_test.subject && `: ${s.my_test.subject}`}</p>
          {s.my_test.html && <MailView subject={s.my_test.subject ?? ''} html={s.my_test.html} />}
        </div>
      )}
    </Card>
  )
}

function State({ ok, title, children }: { ok: boolean; title: string; children?: React.ReactNode }) {
  return (
    <li className="flex gap-3">
      <span aria-hidden="true" className={`mt-0.5 flex h-5 w-5 shrink-0 items-center justify-center rounded-full text-xs font-bold ${ok ? 'bg-emerald-100 text-emerald-800' : 'bg-amber-100 text-amber-900'}`}>{ok ? '✓' : '!'}</span>
      <span><span className="font-medium">{title}</span>{children && <span className="block text-sm text-slate-600">{children}</span>}</span>
    </li>
  )
}
