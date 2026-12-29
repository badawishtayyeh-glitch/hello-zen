// Shown after someone opens an invite link (first password) or a
// "forgot password" link (new password).
import { useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { passwordProblem } from '../auth/rules.ts'
import { Button, Card, Field, Message } from '../components/ui.tsx'


export function SetPassword({ supabase, reason, onDone }:
  { supabase: SupabaseClient; reason: 'invite' | 'recovery'; onDone: () => void }) {
  const { t } = useLanguage()
  const [password, setPassword] = useState('')
  const [repeat, setRepeat] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<TranslationKey | null>(null)

  async function submit(e: FormEvent) {
    e.preventDefault()
    const problem = passwordProblem(password, repeat)
    if (problem) return setError(problem)
    setBusy(true)
    setError(null)
    const { error } = await supabase.auth.updateUser({ password })
    setBusy(false)
    if (error) return setError(error.code === 'weak_password' ? 'passwordTooShort' : 'somethingWentWrong')
    onDone()
  }

  return (
    <Card title={t(reason === 'invite' ? 'setPasswordTitleInvite' : 'setPasswordTitleRecovery')}>
      {error && <Message kind="error">{t(error)}</Message>}
      <form onSubmit={submit}>
        <Field label={t('newPassword')} type="password" autoComplete="new-password" required dir="ltr"
          value={password} onChange={(e) => setPassword(e.target.value)} />
        <Field label={t('confirmPassword')} type="password" autoComplete="new-password" required dir="ltr"
          value={repeat} onChange={(e) => setRepeat(e.target.value)} />
        <p className="-mt-2 mb-4 text-xs text-ink-500">{t('passwordRules')}</p>
        <Button block type="submit" busy={busy} busyLabel={t('saving')}>{t('savePassword')}</Button>
      </form>
    </Card>
  )
}
