// "My workplaces": every active role the person holds, and the one they are
// working in now. The choice is remembered on this device, so this list only
// opens the first time and from the side menu.
import { useState, type ReactNode } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { PlatformHome } from './PlatformHome.tsx'
import { OrgHome } from './OrgHome.tsx'
import { useLanguage } from '../i18n/useLanguage.ts'
import { placeLines } from '../auth/rules.ts'
import { Button, Card, Message, Page } from '../components/ui.tsx'
import { Icon } from '../components/icons.tsx'
import type { Account } from '../components/Shell.tsx'
import { pickName, type Workplace } from '../auth/workplaces.ts'
import type { Target } from '../notifications/api.ts'

const STORAGE_KEY = 'hello-zen-workplace'
const WELCOMED = 'hello-zen-welcomed'   // until this browser tab is closed

export function Workplaces({ supabase, userId, workplaces, email, acceptedInvites, offerMfa, onSetUpMfa, onSignOut, bell, target }: {
  supabase: SupabaseClient; userId: string; workplaces: Workplace[]; email: string; acceptedInvites: number; offerMfa: boolean
  onSetUpMfa: () => void; onSignOut: () => void; bell: ReactNode; target: Target | null
}) {
  const { t, language } = useLanguage()
  const remembered = localStorage.getItem(STORAGE_KEY)
  // A tap on a notification opens the place where it happened.
  const initial = workplaces.find((w) => w.assignmentId === target?.assignmentId)?.assignmentId
    ?? workplaces.find((w) => w.assignmentId === remembered)?.assignmentId
    ?? (workplaces.length === 1 ? workplaces[0].assignmentId : null)
  const [currentId, setCurrentId] = useState<string | null>(initial)
  const [choosing, setChoosing] = useState(false)
  // What someone should know once, before the work starts: a new role, or the
  // advice to use two-step login. That one also stays in the side menu.
  const [welcomed, setWelcomed] = useState(target !== null || (acceptedInvites === 0 && (!offerMfa || sessionStorage.getItem(WELCOMED) !== null)))
  const current = workplaces.find((w) => w.assignmentId === currentId) ?? null

  function open(id: string) {
    localStorage.setItem(STORAGE_KEY, id)
    sessionStorage.setItem(WELCOMED, 'yes')
    setCurrentId(id)
    setChoosing(false)
    setWelcomed(true)
  }

  if (current && welcomed && !choosing) {
    const account: Account = {
      place: placeLines(current, language, t('platform'))[0], role: pickName(current.role, language), email, bell, onSignOut,
      onChangePlace: workplaces.length > 1 ? () => setChoosing(true) : undefined, onSetUpMfa: offerMfa ? onSetUpMfa : undefined,
    }
    if (current.scopeLevel === 'platform') return <PlatformHome supabase={supabase} account={account} />
    return (
      <OrgHome key={current.assignmentId} supabase={supabase} workplace={current} myUserId={userId} account={account}
        target={current.assignmentId === target?.assignmentId ? target : null} />
    )
  }

  return (
    <Page dark onSignOut={onSignOut}>
      <Card title={t('myWorkplaces')} wide>
        {acceptedInvites > 0 && <Message kind="success">{t('invitesAccepted')}</Message>}
        {workplaces.length === 0 ? (
          <Message kind="info">{t('noWorkplaces')}</Message>
        ) : (
          <>
            <p className="mb-3 text-ink-600">{t('chooseWorkplace')}</p>
            <ul className="flex flex-col gap-2">
              {workplaces.map((w) => {
                const [line1, line2] = placeLines(w, language, t('platform'))
                return (
                  <li key={w.assignmentId}>
                    <button type="button" onClick={() => open(w.assignmentId)}
                      className="flex w-full items-center justify-between gap-3 rounded-xl bg-white p-4 text-start ring-1 ring-inset ring-ink-300 hover:bg-brand-50 hover:ring-brand-400">
                      <span>
                        <span className="block text-lg font-semibold text-ink-900">{line1}</span>
                        {line2 && <span className="block text-sm text-ink-600">{line2}</span>}
                        <span className="block text-sm text-ink-600">{pickName(w.role, language)}</span>
                      </span>
                      <span className="shrink-0 font-semibold text-brand-700">{t('open')}</span>
                    </button>
                  </li>
                )
              })}
            </ul>
          </>
        )}
        {offerMfa && (
          <div className="mt-6 flex gap-3 rounded-xl bg-ink-50 p-4">
            <Icon name="security" className="mt-0.5 h-6 w-6 text-brand-700" />
            <div>
              <p className="mb-3 text-ink-700">{t('mfaSetupOptional')}</p>
              <Button variant="secondary" type="button" onClick={onSetUpMfa}>{t('setUpMfa')}</Button>
            </div>
          </div>
        )}
        <p className="mt-6 text-sm text-ink-500">{t('signedInAs')} <bdi dir="ltr">{email}</bdi></p>
      </Card>
    </Page>
  )
}
