// A company's account at PayTabs, for guests who pay on their phone. Its
// server key can be typed and replaced here, but nobody can read it back.
import { useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { loadOnlineSettings, saveOnlineSettings, type OnlineMode, type OnlineSettings } from '../billing/online.ts'

export function CompanyOnline({ supabase, companyId, onClose }: { supabase: SupabaseClient; companyId: string; onClose: () => void }) {
  const { t } = useLanguage()
  const [saved, setSaved] = useState<OnlineSettings | null | undefined>(undefined)
  useEffect(() => {
    let cancelled = false
    loadOnlineSettings(supabase, companyId).then((s) => { if (!cancelled) setSaved(s) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, companyId])
  if (saved === undefined) return <p className="mt-3 text-slate-500">{t('loading')}</p>
  return <Form supabase={supabase} companyId={companyId} saved={saved} onClose={onClose} />
}

function Form({ supabase, companyId, saved, onClose }: { supabase: SupabaseClient; companyId: string; saved: OnlineSettings | null; onClose: () => void }) {
  const { t } = useLanguage()
  const [mode, setMode] = useState<OnlineMode>(saved?.mode ?? 'practice')
  const savedProfile = (m: OnlineMode) => (m === 'test' ? saved?.test_profile_id : m === 'live' ? saved?.live_profile_id : null) ?? ''
  const [profileId, setProfileId] = useState(savedProfile(saved?.mode ?? 'practice'))
  const [serverKey, setServerKey] = useState('')
  const { error, busy, run } = useAction()
  const account = mode === 'test' || mode === 'live'
  const keySaved = savedProfile(mode) !== '' && profileId.trim() === savedProfile(mode)
  function submit(e: FormEvent) {
    e.preventDefault()
    if (mode === 'live' && saved?.mode !== 'live' && !window.confirm(t('onlineConfirmLive'))) return
    run(async () => { await saveOnlineSettings(supabase, companyId, { mode, profileId: account ? profileId : '', serverKey: account ? serverKey : '' }); onClose() })
  }
  return (
    <form onSubmit={submit} aria-label={t('onlineSettings')} className="mt-3 rounded-xl bg-slate-50 p-4">
      <h4 className="mb-1 font-semibold">{t('onlineSettings')}</h4>
      <p className="mb-4 text-sm text-slate-600">{t('onlineSettingsHelp')}</p>
      <Select label={t('onlineMode')} value={mode} onChange={(e) => { const m = e.target.value as OnlineMode; setMode(m); setProfileId(savedProfile(m)); setServerKey('') }}>
        {(['off', 'practice', 'test', 'live'] as const).map((m) => <option key={m} value={m}>{t(`onlineMode_${m}`)}</option>)}
      </Select>
      {mode === 'practice' && <Message kind="info">{t('onlinePracticeHelp')}</Message>}
      {account && (
        <>
          <p className="mb-3 text-sm text-slate-700">{t(keySaved ? 'onlineKeySaved' : mode === 'test' ? 'onlineTestHelp' : 'onlineLiveHelp')}</p>
          <div className="grid gap-x-4 sm:grid-cols-2">
            <Field label="Profile ID" dir="ltr" inputMode="numeric" pattern="[0-9]{1,12}" maxLength={12} required value={profileId} onChange={(e) => setProfileId(e.target.value)} />
            <Field label="Server Key" type="password" dir="ltr" autoComplete="off" required={!keySaved} value={serverKey} onChange={(e) => setServerKey(e.target.value)} />
          </div>
        </>
      )}
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onClose}>{t('cancel')}</Button>
      </div>
      <ErrorLine error={error} />
    </form>
  )
}
