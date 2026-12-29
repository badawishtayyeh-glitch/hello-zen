// Two-step login (MFA) with an authenticator app on the phone.
//   MfaSetup:  first time. Shows a QR code to scan, then checks one code.
//              Required for Platform staff, optional for everyone else.
//   MfaVerify: every later sign-in. Asks for the current 6-digit code.
import { useEffect, useRef, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Card, Field, Message } from '../components/ui.tsx'

function CodeForm({ busy, wrong, onSubmit, label }:
  { busy: boolean; wrong: boolean; onSubmit: (code: string) => void; label?: string }) {
  const { t } = useLanguage()
  const [code, setCode] = useState('')
  function submit(e: FormEvent) {
    e.preventDefault()
    onSubmit(code.replace(/\D/g, ''))
  }
  return (
    <form onSubmit={submit}>
      {wrong && <Message kind="error">{t('mfaWrongCode')}</Message>}
      <Field label={label ?? t('mfaCode')} inputMode="numeric" autoComplete="one-time-code" required dir="ltr"
        pattern="[0-9 ]{6,7}" maxLength={7} value={code} onChange={(e) => setCode(e.target.value)} />
      <Button block type="submit" busy={busy} busyLabel={t('verifying')}>{t('verify')}</Button>
    </form>
  )
}

type Enrollment = { factorId: string; qr: string; secret: string }

// Supabase returns the QR code as "data:image/svg+xml;utf-8,<svg…>". Some
// browsers refuse that unencoded form in an <img>, so we re-encode it.
function qrImageSrc(qr: string): string {
  const comma = qr.indexOf(',')
  if (!qr.startsWith('data:image/svg+xml') || qr.includes(';base64,') || comma < 0) return qr
  let svg = qr.slice(comma + 1)
  try { svg = decodeURIComponent(svg) } catch { /* already plain text */ }
  return 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg)
}

export function MfaSetup({ supabase, required, onDone, onSkip }:
  { supabase: SupabaseClient; required: boolean; onDone: () => void; onSkip?: () => void }) {
  const { t } = useLanguage()
  const [enrollment, setEnrollment] = useState<Enrollment | null>(null)
  const [failed, setFailed] = useState(false)
  const [busy, setBusy] = useState(false)
  const [wrong, setWrong] = useState(false)
  const started = useRef(false)

  useEffect(() => {
    if (started.current) return // React may run this twice in development
    started.current = true
    ;(async () => {
      // Remove half-finished setups from earlier attempts, then start a new one.
      const { data: list } = await supabase.auth.mfa.listFactors()
      for (const f of list?.all ?? []) {
        if (f.factor_type === 'totp' && f.status === 'unverified') {
          await supabase.auth.mfa.unenroll({ factorId: f.id })
        }
      }
      const { data, error } = await supabase.auth.mfa.enroll({
        factorType: 'totp',
        friendlyName: `Hello-Zen ${new Date().toISOString().slice(0, 16)}`,
      })
      if (error || !data) return setFailed(true)
      setEnrollment({ factorId: data.id, qr: data.totp.qr_code, secret: data.totp.secret })
    })()
  }, [supabase])

  async function verify(code: string) {
    if (!enrollment) return
    setBusy(true)
    setWrong(false)
    const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId: enrollment.factorId, code })
    setBusy(false)
    if (error) return setWrong(true)
    onDone()
  }

  return (
    <Card title={t('mfaSetupTitle')}>
      <Message kind="info">{t(required ? 'mfaSetupRequired' : 'mfaSetupOptional')}</Message>
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!enrollment && !failed && <p className="text-ink-500">{t('loading')}</p>}
      {enrollment && (
        <>
          <p className="mb-2 text-sm">{t('mfaStep1')}</p>
          <p className="mb-2 text-sm">{t('mfaStep2')}</p>
          <img src={qrImageSrc(enrollment.qr)} alt="QR" className="mx-auto mb-2 h-44 w-44" />
          <p className="mb-1 text-xs text-ink-500">{t('mfaCantScan')}</p>
          <p dir="ltr" className="mb-4 break-all rounded bg-ink-50 p-2 text-center font-mono text-sm">{enrollment.secret}</p>
          <CodeForm busy={busy} wrong={wrong} onSubmit={verify} label={t('mfaStep3')} />
        </>
      )}
      {!required && onSkip && (
        <div className="mt-3"><Button block variant="secondary" type="button" onClick={onSkip}>{t('notNow')}</Button></div>
      )}
    </Card>
  )
}

export function MfaVerify({ supabase, onDone }: { supabase: SupabaseClient; onDone: () => void }) {
  const { t } = useLanguage()
  const [busy, setBusy] = useState(false)
  const [wrong, setWrong] = useState(false)

  async function verify(code: string) {
    setBusy(true)
    setWrong(false)
    const { data } = await supabase.auth.mfa.listFactors()
    const factor = data?.totp?.[0]
    if (!factor) {
      setBusy(false)
      return setWrong(true)
    }
    const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId: factor.id, code })
    setBusy(false)
    if (error) return setWrong(true)
    onDone()
  }

  return (
    <Card title={t('mfaVerifyTitle')}>
      <p className="mb-4 text-sm text-ink-600">{t('mfaVerifyHelp')}</p>
      <CodeForm busy={busy} wrong={wrong} onSubmit={verify} />
    </Card>
  )
}
