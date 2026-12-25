// "My workplaces": every active role the person holds, and the one they are
// working in now. The choice is remembered on this device.
import { useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { PlatformHome } from './PlatformHome.tsx'
import { PlatformTimer } from './PlatformTimer.tsx'
import { OrgHome } from './OrgHome.tsx'
import { useLanguage } from '../i18n/useLanguage.ts'
import { placeLines } from '../auth/rules.ts'
import { Button, Card, Message } from '../components/ui.tsx'
import { pickName, type Workplace } from '../auth/workplaces.ts'
import type { Target } from '../notifications/api.ts'

const STORAGE_KEY = 'hello-zen-workplace'


export function Workplaces({ supabase, userId, workplaces, email, acceptedInvites, offerMfa, onSetUpMfa, target }:
  { supabase: SupabaseClient; userId: string; workplaces: Workplace[]; email: string; acceptedInvites: number; offerMfa: boolean; onSetUpMfa: () => void; target: Target | null }) {
  const { t, language } = useLanguage()
  const remembered = localStorage.getItem(STORAGE_KEY)
  // A tap on a notification opens the place where it happened.
  const initial = workplaces.find((w) => w.assignmentId === target?.assignmentId)?.assignmentId
    ?? workplaces.find((w) => w.assignmentId === remembered)?.assignmentId
    ?? (workplaces.length === 1 ? workplaces[0].assignmentId : null)
  const [currentId, setCurrentId] = useState<string | null>(initial)
  const current = workplaces.find((w) => w.assignmentId === currentId) ?? null

  const onlyBranch = workplaces.length === 1 && workplaces[0].scopeLevel === 'branch' ? workplaces[0] : null

  function choose(id: string) {
    localStorage.setItem(STORAGE_KEY, id)
    setCurrentId(id)
  }

  return (
    <div className="flex w-full max-w-6xl flex-col items-center gap-6">
      {/* Staff of one branch have nothing to choose, so they get one line instead. */}
      {onlyBranch && !offerMfa && acceptedInvites === 0 ? (
        <p className="-my-3 w-full max-w-2xl text-sm text-slate-600">
          {placeLines(onlyBranch, language, t('platform'))[0]} · {pickName(onlyBranch.role, language)} · <span dir="ltr">{email}</span>
        </p>
      ) : <Card title={t('myWorkplaces')} wide>
        <p className="mb-4 text-xs text-slate-500">{t('signedInAs')} <span dir="ltr">{email}</span></p>
        {acceptedInvites > 0 && <Message kind="success">{t('invitesAccepted')}</Message>}
        {workplaces.length === 0 ? (
          <Message kind="info">{t('noWorkplaces')}</Message>
        ) : (
          <>
            <p className="mb-3 text-sm text-slate-600">{t('chooseWorkplace')}</p>
            <ul className="flex flex-col gap-2">
              {workplaces.map((w) => {
                const [line1, line2] = placeLines(w, language, t('platform'))
                const isCurrent = w.assignmentId === currentId
                return (
                  <li key={w.assignmentId}
                    className={`flex items-center justify-between gap-3 rounded-xl p-3 ring-1 ${isCurrent ? 'bg-emerald-50 ring-emerald-300' : 'ring-slate-200'}`}>
                    <div>
                      <p className="font-semibold">{line1}</p>
                      {line2 && <p className="text-sm text-slate-500">{line2}</p>}
                      <p className="text-sm text-emerald-700">{pickName(w.role, language)}</p>
                    </div>
                    {isCurrent ? (
                      <span className="rounded-full bg-emerald-600 px-3 py-1 text-xs font-semibold text-white">{t('current')}</span>
                    ) : (
                      <button type="button" onClick={() => choose(w.assignmentId)}
                        className="rounded-full border border-emerald-600 px-3 py-1 text-sm font-medium text-emerald-700 hover:bg-emerald-600 hover:text-white">
                        {t('open')}
                      </button>
                    )}
                  </li>
                )
              })}
            </ul>
          </>
        )}
        {offerMfa && (
          <div className="mt-6 rounded-xl bg-slate-50 p-4">
            <p className="mb-3 text-sm text-slate-700">{t('mfaSetupOptional')}</p>
            <Button variant="secondary" type="button" onClick={onSetUpMfa}>{t('setUpMfa')}</Button>
          </div>
        )}
      </Card>}
      {current?.scopeLevel === 'platform' && <><PlatformHome supabase={supabase} /><PlatformTimer supabase={supabase} /></>}
      {current && current.scopeLevel !== 'platform' && (
        <OrgHome key={current.assignmentId} supabase={supabase} workplace={current} myUserId={userId}
          target={current.assignmentId === target?.assignmentId ? target : null} />
      )}
    </div>
  )
}
