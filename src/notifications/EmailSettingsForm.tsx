// Which emails a person gets, in which language, and their last ones.
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { Language } from '../i18n/translations.ts'
import { Message } from '../components/ui.tsx'
import { Check, ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { formatTime } from '../billing/view.ts'
import { loadEmailSettings, saveEmailSettings, type EmailKind, type EmailSettings } from './api.ts'
import { MailView } from './MailView.tsx'

export function EmailSettingsForm({ supabase }: { supabase: SupabaseClient }) {
  const { t, language } = useLanguage()
  const [s, setS] = useState<EmailSettings | null>(null)
  const [failed, setFailed] = useState(false)
  const [saved, setSaved] = useState(false)
  const [mailId, setMailId] = useState<string | null>(null)
  const { error, busy, run } = useAction()
  useEffect(() => {
    let cancelled = false
    loadEmailSettings(supabase).then((x) => { if (!cancelled) setS(x) }).catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase])

  if (failed) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!s) return <p className="text-slate-500">{t('loading')}</p>
  const save = (off: EmailKind[], lang: Language) => run(async () => {
    setSaved(false)
    setS({ ...s, off, language: lang })
    try { await saveEmailSettings(supabase, off, lang) } catch (err) { setS(s); throw err }
    setSaved(true)
  })
  return (
    <div>
      {!s.live && <Message kind="info">{t('emailsPractice')}</Message>}
      <p className="mb-3 text-sm text-slate-600">{t(s.kinds.length ? 'emailsHelp' : 'emailsNone')}</p>
      <div className="mb-4 flex flex-col gap-3">
        {s.kinds.map((k) => (
          <Check key={k} label={t(`email_${k}`)} disabled={busy} checked={!s.off.includes(k)}
            onChange={(on) => save(on ? s.off.filter((x) => x !== k) : [...s.off, k], s.language)} />
        ))}
      </div>
      <Select label={t('emailsLanguage')} value={s.language} disabled={busy} onChange={(e) => save(s.off, e.target.value as Language)}>
        <option value="ar">العربية</option><option value="en">English</option>
      </Select>
      <p role="status" className="min-h-6 text-sm text-emerald-800">{saved && !busy && t('emailsSaved')}</p>
      <ErrorLine error={error} />
      {s.emails.length > 0 && (
        <>
          <h3 className="mt-2 font-semibold">{t('emailsLast')}</h3>
          <ul>
            {s.emails.map((m) => (
              <li key={m.id} className="border-t border-slate-100 py-2">
                <button type="button" aria-expanded={mailId === m.id} onClick={() => setMailId(mailId === m.id ? null : m.id)} className="w-full text-start">
                  <bdi className="block font-medium text-emerald-800 underline">{m.subject}</bdi>
                  <span className="text-sm text-slate-600">{t(`mail_${m.status}`)} · {formatTime(m.created_at, language)}</span>
                </button>
                {mailId === m.id && <MailView subject={m.subject} html={m.html} />}
              </li>
            ))}
          </ul>
        </>
      )}
    </div>
  )
}
