// Decides which screen to show:
//   opened a table's QR code -> the guest page
//   opened a receipt's QR code -> the review page
//   opened /pay-practice -> the stand-in for the payment page
//   opened /kitchen      -> the paired kitchen tablet, no sign-in
//   not signed in        -> Sign in (or Forgot password)
//   came from an email   -> Choose a password
//   has two-step login   -> Enter the code
//   Platform staff, no two-step login yet -> must set it up
//   otherwise            -> My workplaces
// The database enforces every rule on its own; these screens only guide
// people through the steps.
import { useCallback, useEffect, useState } from 'react'
import type { Session, SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from './i18n/useLanguage.ts'
import { arrivedFromEmailLink, isSupabaseConfigured, supabase } from './lib/supabase.ts'
import { Button, Card, Message, Page } from './components/ui.tsx'
import { SignIn } from './screens/SignIn.tsx'
import { ForgotPassword } from './screens/ForgotPassword.tsx'
import { SetPassword } from './screens/SetPassword.tsx'
import { MfaSetup, MfaVerify } from './screens/Mfa.tsx'
import { Workplaces } from './screens/Workplaces.tsx'
import { GuestTable } from './screens/GuestTable.tsx'
import { PracticePay } from './screens/PracticePay.tsx'
import { KitchenTablet } from './screens/KitchenTablet.tsx'
import { ReceiptReview } from './screens/ReceiptReview.tsx'
import { isGuestPage, receiptCode } from './setup/qr.ts'
import { Bell } from './notifications/Bell.tsx'
import { useBell } from './notifications/useBell.ts'
import { targetOf, type Target } from './notifications/api.ts'
import { loadWorkplaces, type Workplace } from './auth/workplaces.ts'

// Roles that should be offered (not forced) two-step login.
const MFA_RECOMMENDED = new Set(['customer_owner', 'customer_admin'])

type Screen =
  | { name: 'loading' }
  | { name: 'error' }
  | { name: 'mfaVerify' }
  | { name: 'mfaSetup'; required: boolean }
  | { name: 'blocked' }
  | { name: 'ready'; workplaces: Workplace[]; accepted: number; offerMfa: boolean }

function ComingSoon() {
  const { t } = useLanguage()
  return (
    <Page>
      <div className="pt-16 text-center">
        <h1 className="text-5xl font-semibold text-brand-800">{t('appName')}</h1>
        <p className="mt-4 text-2xl">{t('comingSoon')}</p>
        <p className="mt-16 text-xs text-ink-500">{isSupabaseConfigured ? t('supabaseConfigured') : t('supabaseMissing')}</p>
      </div>
    </Page>
  )
}

export default function App() {
  const [path] = useState(window.location.pathname)
  if (!supabase) return <ComingSoon />
  // A guest scanned a table's QR code: no sign-in for them.
  if (isGuestPage(path)) return <GuestTable supabase={supabase} path={path} />
  const receipt = receiptCode(path)
  if (receipt) return <ReceiptReview supabase={supabase} code={receipt} />
  const practice = /^\/pay-practice\/([0-9a-f-]{36})\/?$/.exec(path)
  if (practice) return <PracticePay supabase={supabase} id={practice[1]} />
  if (/^\/kitchen\/?$/.test(path)) return <KitchenTablet supabase={supabase} />
  return <SignedInGate supabase={supabase} />
}

function SignedInGate({ supabase }: { supabase: SupabaseClient }) {
  const { t } = useLanguage()
  const [session, setSession] = useState<Session | null | undefined>(undefined)
  const [showForgot, setShowForgot] = useState(false)
  const [needsPassword, setNeedsPassword] = useState<'invite' | 'recovery' | null>(arrivedFromEmailLink)
  const [screen, setScreen] = useState<Screen>({ name: 'loading' })
  const [checkCount, setCheckCount] = useState(0)
  const [target, setTarget] = useState<Target | null>(null)
  const recheck = useCallback(() => setCheckCount((n) => n + 1), [])

  // Follow sign-in / sign-out. (No database calls inside this callback, as
  // Supabase recommends; the checks run in the effect below.)
  useEffect(() => {
    supabase.auth.getSession().then(({ data }) => setSession(data.session))
    const { data } = supabase.auth.onAuthStateChange((event, s) => {
      if (event === 'PASSWORD_RECOVERY') setNeedsPassword('recovery')
      setSession(s)
    })
    return () => data.subscription.unsubscribe()
  }, [supabase])

  const userId = session?.user.id
  const bell = useBell(supabase, Boolean(userId) && screen.name === 'ready' && screen.workplaces.some((w) => w.customerId))

  useEffect(() => {
    if (!userId || needsPassword) return
    let cancelled = false
    ;(async () => {
      setScreen({ name: 'loading' })
      try {
        const { data: aal, error: aalError } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel()
        if (aalError) throw aalError
        if (aal.currentLevel === 'aal1' && aal.nextLevel === 'aal2') {
          if (!cancelled) setScreen({ name: 'mfaVerify' })
          return
        }
        // Turn any pending invites for this email into roles.
        const { data: accepted, error: acceptError } = await supabase.rpc('accept_my_invitations')
        if (acceptError) throw acceptError
        const { blocked, workplaces } = await loadWorkplaces(supabase, userId)
        if (cancelled) return
        if (blocked) return setScreen({ name: 'blocked' })
        const hasMfa = aal.currentLevel === 'aal2'
        if (!hasMfa && workplaces.some((w) => w.scopeLevel === 'platform')) {
          return setScreen({ name: 'mfaSetup', required: true })
        }
        const offerMfa = !hasMfa && workplaces.some((w) => MFA_RECOMMENDED.has(w.roleId))
        setScreen({ name: 'ready', workplaces, accepted: Number(accepted) || 0, offerMfa })
      } catch (e) {
        console.error(e)
        if (!cancelled) setScreen({ name: 'error' })
      }
    })()
    return () => { cancelled = true }
  }, [supabase, userId, needsPassword, checkCount])

  async function signOut() {
    await supabase.auth.signOut()
    setShowForgot(false)
    setScreen({ name: 'loading' })
  }

  if (session === undefined) {
    return <Page dark><p className="text-brand-100">{t('loading')}</p></Page>
  }

  if (!session) {
    return (
      <Page dark>
        {showForgot
          ? <ForgotPassword supabase={supabase} onBack={() => setShowForgot(false)} />
          : <SignIn supabase={supabase} onForgot={() => setShowForgot(true)} />}
      </Page>
    )
  }

  if (needsPassword) {
    return (
      <Page dark onSignOut={signOut}>
        <SetPassword supabase={supabase} reason={needsPassword} onDone={() => setNeedsPassword(null)} />
      </Page>
    )
  }

  if (screen.name === 'ready') {
    return (
      <Workplaces key={target?.count} target={target} supabase={supabase} userId={session.user.id} workplaces={screen.workplaces} email={session.user.email ?? ''}
        acceptedInvites={screen.accepted} offerMfa={screen.offerMfa} onSignOut={signOut}
        onSetUpMfa={() => setScreen({ name: 'mfaSetup', required: false })}
        bell={screen.workplaces.some((w) => w.customerId) && (
          <Bell supabase={supabase} state={bell} onOpen={(n) => setTarget((old) => targetOf(n, screen.workplaces, (old?.count ?? 0) + 1) ?? old)} />
        )} />
    )
  }

  return (
    <Page dark onSignOut={signOut}>
      {screen.name === 'loading' && <p className="text-brand-100">{t('loading')}</p>}
      {screen.name === 'error' && (
        <Card title={t('somethingWentWrong')}>
          <Button block type="button" onClick={recheck}>{t('tryAgain')}</Button>
        </Card>
      )}
      {screen.name === 'blocked' && (
        <Card title={t('signInTitle')}><Message kind="error">{t('accountBlocked')}</Message></Card>
      )}
      {screen.name === 'mfaVerify' && <MfaVerify supabase={supabase} onDone={recheck} />}
      {screen.name === 'mfaSetup' && (
        <MfaSetup supabase={supabase} required={screen.required} onDone={recheck}
          onSkip={screen.required ? undefined : recheck} />
      )}
    </Page>
  )
}
