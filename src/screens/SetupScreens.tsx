// "Kitchen screens" inside Branch setup: add a tablet, show its pairing code,
// change its station, disconnect it.
import { useCallback, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { names, type Station } from '../setup/api.ts'
import { addScreen, changeScreen, disconnectScreen, loadScreens, newScreenCode, type KitchenScreen, type PairCode } from '../orders/api.ts'
import { useLive } from '../orders/useLive.ts'

export function SetupScreens({ supabase, branchId, stations, canEdit }: { supabase: SupabaseClient; branchId: string; stations: Station[]; canEdit: boolean }) {
  const { t } = useLanguage()
  const load = useCallback(() => loadScreens(supabase, branchId), [supabase, branchId])
  // Looks again by itself, so "Connected" appears as soon as the tablet is paired.
  const { data, at, refresh } = useLive(load)
  const [adding, setAdding] = useState(false)
  const [code, setCode] = useState<PairCode | null>(null)
  if (!data) return <p className="text-slate-500">{t('loading')}</p>
  return (
    <section className="mt-8">
      <h3 className="mb-1 text-lg font-semibold">{t('kitchenScreens')}</h3>
      <p className="mb-3 text-sm text-slate-600">{t('kitchenScreensHelp')}</p>
      {canEdit && !adding && <button type="button" className={`${greenButton} mb-3`} onClick={() => setAdding(true)}>+ {t('addScreen')}</button>}
      {adding && <ScreenForm stations={stations} onCancel={() => setAdding(false)}
        onSave={async (name, station) => { setCode(await addScreen(supabase, branchId, name, station)); setAdding(false); await refresh() }} />}
      {data.length === 0 && !adding && <p className="text-sm text-slate-500">{t('noScreensYet')}</p>}
      <ul className="flex flex-col gap-2">
        {data.map((s) => (
          <ScreenRow key={s.id} supabase={supabase} screen={s} stations={stations} now={at} canEdit={canEdit}
            code={code?.screen_id === s.id && s.pair_code_expires_at && Date.parse(s.pair_code_expires_at) > at ? code.code : null}
            onCode={setCode} refresh={refresh} />
        ))}
      </ul>
    </section>
  )
}

function ScreenRow({ supabase, screen, stations, now, canEdit, code, onCode, refresh }: {
  supabase: SupabaseClient; screen: KitchenScreen; stations: Station[]; now: number; canEdit: boolean
  code: string | null; onCode: (c: PairCode) => void; refresh: () => Promise<void>
}) {
  const { t, language } = useLanguage()
  const [editing, setEditing] = useState(false)
  const { error, busy, run } = useAction()
  const station = stations.find((s) => s.id === screen.station_id)
  const waiting = Boolean(screen.pair_code_expires_at)
  const expired = waiting && Date.parse(screen.pair_code_expires_at!) <= now
  const connected = !waiting && !screen.disconnected_at
  // A connected screen reports at least once a minute.
  const silent = connected && now - Date.parse(screen.last_seen_at ?? '1970-01-01') > 3 * 60_000
  const state = screen.disconnected_at ? 'disconnected' : expired ? 'codeExpired' : waiting ? 'waitingForTablet' : silent ? 'notSeen' : 'connected'
  const style = state === 'connected' ? 'bg-emerald-100 text-emerald-900' : state === 'disconnected' ? 'bg-slate-200 text-slate-700' : 'bg-amber-100 text-amber-900'
  const getCode = () => {
    if (!connected || window.confirm(t('confirmNewScreenCode'))) run(async () => { onCode(await newScreenCode(supabase, screen.id)); await refresh() })
  }
  return (
    <li className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <p className="font-medium"><bdi>{screen.name}</bdi>{' '}<span className={`ms-2 rounded-full px-2 py-0.5 text-xs ${style}`}>{t(`screen_${state}`)}</span></p>
          <p className="text-sm text-slate-500">{station ? pickName(names(station), language) : t('allStations')}</p>
        </div>
        {canEdit && !editing && (
          <div className="flex flex-wrap gap-2">
            <button type="button" disabled={busy} className={greyButton} onClick={getCode}>{t('newCode')}</button>
            <button type="button" className={greyButton} onClick={() => setEditing(true)}>{t('edit')}</button>
            {!screen.disconnected_at && <button type="button" disabled={busy} className={redButton}
              onClick={() => { if (window.confirm(t('confirmDisconnect'))) run(async () => { await disconnectScreen(supabase, screen.id); await refresh() }) }}>{t('disconnect')}</button>}
          </div>
        )}
      </div>
      <ErrorLine error={error} />
      {code && (
        <div className="mt-3 rounded-xl bg-emerald-50 p-4 ring-1 ring-emerald-200">
          <p className="text-sm">{t('pairStep1')} <bdi dir="ltr" className="font-semibold">{window.location.origin}/kitchen</bdi></p>
          <p className="mt-1 text-sm">{t('pairStep2')}</p>
          <p dir="ltr" className="my-2 text-center text-3xl font-bold tracking-[0.2em]" data-testid="pair-code">{code.slice(0, 4)} {code.slice(4)}</p>
          <p className="text-sm text-slate-600">{t('pairCodeLife')}</p>
        </div>
      )}
      {editing && <ScreenForm initial={screen} stations={stations} onCancel={() => setEditing(false)}
        onSave={async (name, stationId) => { await changeScreen(supabase, screen.id, name, stationId); setEditing(false); await refresh() }} />}
    </li>
  )
}

function ScreenForm({ initial, stations, onSave, onCancel }: {
  initial?: KitchenScreen; stations: Station[]; onSave: (name: string, stationId: string) => Promise<void>; onCancel: () => void
}) {
  const { t, language } = useLanguage()
  const [name, setName] = useState(initial?.name ?? '')
  const [stationId, setStationId] = useState(initial?.station_id ?? '')
  const { error, setError, busy, run } = useAction()
  const submit = (e: FormEvent) => { e.preventDefault(); if (!name.trim()) return setError('screenNameRequired'); run(() => onSave(name, stationId)) }
  return (
    <form onSubmit={submit} className="my-3 rounded-xl bg-slate-50 p-4">
      {!initial && <Message kind="info">{t('screenNameTip')}</Message>}
      <Field label={t('screenName')} value={name} maxLength={60} onChange={(e) => setName(e.target.value)} />
      <Select label={t('screenShows')} value={stationId} onChange={(e) => setStationId(e.target.value)}>
        <option value="">{t('allStations')}</option>
        {stations.map((s) => <option key={s.id} value={s.id}>{pickName(names(s), language)}</option>)}
      </Select>
      <ErrorLine error={error} />
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}
