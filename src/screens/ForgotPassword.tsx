// Sends a "choose a new password" link. The answer is the same whether or
// not the email has an account, so strangers cannot test which emails exist.
import { useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Card, Field, LinkButton, Message } from '../components/ui.tsx'

export function ForgotPassword({ supabase, onBack }: { supabase: SupabaseClient; onBack: () => void }) {
  const { t } = useLanguage()
  const [email, setEmail] = useState('')
  const [busy, setBusy] = useState(false)
  const [sent, setSent] = useState(false)

  async function submit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    await supabase.auth.resetPasswordForEmail(email.trim(), { redirectTo: window.location.origin })
    setBusy(false)
    setSent(true)
  }

  return (
    <Card title={t('forgotTitle')}>
      {sent ? (
        <Message kind="success">{t('linkSent')}</Message>
      ) : (
        <form onSubmit={submit}>
          <p className="mb-4 text-sm text-ink-600">{t('forgotHelp')}</p>
          <Field label={t('email')} type="email" autoComplete="email" required dir="ltr"
            value={email} onChange={(e) => setEmail(e.target.value)} />
          <Button block type="submit" busy={busy} busyLabel={t('sending')}>{t('sendLink')}</Button>
        </form>
      )}
      <div className="mt-4 text-center">
        <LinkButton onClick={onBack}>{t('backToSignIn')}</LinkButton>
      </div>
    </Card>
  )
}
