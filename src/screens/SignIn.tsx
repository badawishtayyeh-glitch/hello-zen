// Sign in with email and password. There is no "create account" link:
// Hello-Zen is invite-only.
import { useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { signInErrorKey } from '../auth/rules.ts'
import { Button, Card, Field, LinkButton, Message } from '../components/ui.tsx'


export function SignIn({ supabase, onForgot }: { supabase: SupabaseClient; onForgot: () => void }) {
  const { t } = useLanguage()
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<TranslationKey | null>(null)

  async function submit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const { error } = await supabase.auth.signInWithPassword({ email: email.trim(), password })
    if (error) setError(signInErrorKey(error.code))
    setBusy(false)
  }

  return (
    <Card title={t('signInTitle')}>
      {error && <Message kind="error">{t(error)}</Message>}
      <form onSubmit={submit}>
        <Field label={t('email')} type="email" autoComplete="email" required dir="ltr"
          value={email} onChange={(e) => setEmail(e.target.value)} />
        <Field label={t('password')} type="password" autoComplete="current-password" required dir="ltr"
          value={password} onChange={(e) => setPassword(e.target.value)} />
        <Button block type="submit" busy={busy} busyLabel={t('signingIn')}>{t('signIn')}</Button>
      </form>
      <div className="mt-4 flex flex-col items-center gap-3">
        <LinkButton onClick={onForgot}>{t('forgotPassword')}</LinkButton>
        <p className="text-center text-xs text-ink-500">{t('inviteOnly')}</p>
      </div>
    </Card>
  )
}
