// "Branch setup" tab: how one branch works. The QR ordering switch is always
// on top; below it are tables, kitchen, opening hours, and service and tax.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import type { Org } from '../org/api.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { BranchPicker, ErrorLine, Pills, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { branchTimeZone, loadOrdering, pauseOrdering, resumeOrdering, switchOrdering, type At, type Ordering } from '../setup/api.ts'
import { SetupTables } from './SetupTables.tsx'
import { SetupCounters } from './SetupCounters.tsx'
import { SetupStations } from './SetupStations.tsx'
import { SetupHours } from './SetupHours.tsx'
import { SetupCharges } from './SetupCharges.tsx'
import { SetupBilling } from './SetupBilling.tsx'

type Part = 'tables' | 'counters' | 'stations' | 'hours' | 'charges'

export function SetupHome({ supabase, customerId, org, perms, readOnly, currency }: {
  supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean; currency: string
}) {
  const { t } = useLanguage()
  const [branchId, setBranchId] = useState(org.branches[0]?.id ?? '')
  const [part, setPart] = useState<Part>('tables')
  const [timeZone, setTimeZone] = useState<string | null>(null)
  const [failed, setFailed] = useState(false)
  // Goes up after every saved change, so the status on top stays right.
  const [version, setVersion] = useState(0)
  const changed = useCallback(() => setVersion((v) => v + 1), [])
  const branch = org.branches.find((b) => b.id === branchId)

  useEffect(() => {
    if (!branchId) return
    let cancelled = false
    branchTimeZone(supabase, branchId)
      .then((tz) => { if (!cancelled) { setTimeZone(tz); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, branchId])

  if (!branch) return <Message kind="info">{t('noBranchesAnywhere')}</Message>
  const at: At = { customerId, brandId: branch.brand_id, branchId }
  const can = (p: string) => !readOnly && perms.has(p)
  const mayEdit = { tables: can('tables.manage'), counters: can('order_setup.manage'), stations: can('stations.manage'), hours: can('hours.manage'), charges: can('charges.manage') }
  return (
    <div>
      <BranchPicker branches={org.branches} brands={org.brands} value={branchId}
        onChange={(id) => { setTimeZone(null); setBranchId(id) }} />
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!timeZone && !failed && <p className="text-slate-500">{t('loading')}</p>}
      {timeZone && (
        // The key starts every part afresh when another branch is chosen.
        <div key={branchId}>
          <OrderingCard supabase={supabase} branchId={branchId} timeZone={timeZone} canSwitch={can('qr_ordering.manage')} version={version} onChanged={changed} />
          <Pills value={part} onChange={setPart} options={[
            ['tables', t('setupTables')], ['counters', t('setupCounters')], ['stations', t('setupStations')], ['hours', t('setupHours')], ['charges', t('setupCharges')],
          ]} />
          {!mayEdit[part] && part !== 'charges' && <p className="mb-3 text-sm text-slate-500">{t('viewOnlySetup')}</p>}
          {part === 'tables' && <SetupTables supabase={supabase} at={at} brand={org.brands.find((b) => b.id === branch.brand_id)} canEdit={mayEdit.tables} onChanged={changed} />}
          {part === 'counters' && <SetupCounters supabase={supabase} at={at} brand={org.brands.find((b) => b.id === branch.brand_id)} canEdit={mayEdit.counters} />}
          {part === 'stations' && (
            <SetupStations supabase={supabase} at={at} canEdit={mayEdit.stations} canPairScreens={can('order_setup.manage')}
              sisters={org.branches.filter((b) => b.brand_id === branch.brand_id && b.id !== branchId)} />
          )}
          {part === 'hours' && <SetupHours supabase={supabase} branchId={branchId} timeZone={timeZone} others={org.branches.filter((b) => b.id !== branchId)} canEdit={mayEdit.hours} onChanged={changed} />}
          {part === 'charges' && <SetupCharges supabase={supabase} branchId={branchId} timeZone={timeZone} currency={currency} canEdit={mayEdit.charges} onChanged={changed} />}
          {part === 'charges' && perms.has('bills.view') && <SetupBilling supabase={supabase} brandId={branch.brand_id} currency={currency} canEdit={can('billing_settings.manage')} />}
        </div>
      )}
    </div>
  )
}

const statusStyle = {
  off: 'bg-slate-200 text-slate-700', paused: 'bg-amber-100 text-amber-900', closed: 'bg-slate-200 text-slate-700',
  last_order_passed: 'bg-amber-100 text-amber-900', open: 'bg-emerald-100 text-emerald-900',
}

function OrderingCard({ supabase, branchId, timeZone, canSwitch, version, onChanged }: {
  supabase: SupabaseClient; branchId: string; timeZone: string; canSwitch: boolean; version: number; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [data, setData] = useState<Ordering | null>(null)
  const [pausing, setPausing] = useState(false)
  const [minutes, setMinutes] = useState('30')
  const [reason, setReason] = useState('')
  const [tick, setTick] = useState(0)
  const { error, busy, run } = useAction()

  // Look again every minute: opening times and pauses pass by themselves.
  useEffect(() => {
    const timer = setInterval(() => setTick((n) => n + 1), 60_000)
    return () => clearInterval(timer)
  }, [])
  useEffect(() => {
    let cancelled = false
    loadOrdering(supabase, branchId).then((d) => { if (!cancelled) setData(d) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, branchId, version, tick])

  if (!data) return null
  const act = (fn: () => Promise<void>) => run(async () => { await fn(); setPausing(false); setReason(''); onChanged() })
  const time = (iso: string) => new Intl.DateTimeFormat(language === 'ar' ? 'ar-JO-u-nu-latn' : 'en-GB', { hour: '2-digit', minute: '2-digit', timeZone }).format(new Date(iso))
  const missing = [!data.hasTables && t('setupTables'), !data.hasHours && t('setupHours'), !data.hasRates && t('setupCharges')].filter(Boolean)
  const on = data.status !== 'off'
  return (
    <section className="mb-5 rounded-xl p-4 ring-1 ring-slate-200" aria-label={t('qrOrdering')}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-lg font-semibold">
          {t('qrOrdering')}{' '}
          <span className={`ms-2 rounded-full px-3 py-0.5 text-sm font-medium ${statusStyle[data.status]}`}>{t(`ordering_${data.status}`)}</span>
        </h2>
        {canSwitch && !pausing && (
          <div className="flex flex-wrap gap-2">
            {!on && <button type="button" disabled={busy} className={greenButton} onClick={() => act(() => switchOrdering(supabase, branchId, true))}>{t('turnOn')}</button>}
            {data.status === 'paused' && <button type="button" disabled={busy} className={greenButton} onClick={() => act(() => resumeOrdering(supabase, branchId))}>{t('resume')}</button>}
            {on && data.status !== 'paused' && <button type="button" className={greyButton} onClick={() => setPausing(true)}>{t('pause')}</button>}
            {on && <button type="button" disabled={busy} className={redButton}
              onClick={() => { if (window.confirm(t('confirmTurnOff'))) act(() => switchOrdering(supabase, branchId, false)) }}>{t('turnOff')}</button>}
          </div>
        )}
      </div>
      <p className="mt-1 text-sm text-slate-600">{t(`orderingHelp_${data.status}`)}</p>
      {data.status === 'paused' && (
        <p className="mt-1 text-sm text-amber-800">
          {data.pausedUntil ? t('pausedUntil').replace('{time}', time(data.pausedUntil)) : t('pausedUntilResumed')}
          {data.pauseReason && <bdi> {data.pauseReason}</bdi>}
        </p>
      )}
      {missing.length > 0 && <p className="mt-1 text-sm text-amber-800">{t('stillMissing').replace('{list}', missing.join(language === 'ar' ? '، ' : ', '))}</p>}
      <ErrorLine error={error} />
      {pausing && (
        <form className="mt-3 rounded-xl bg-slate-50 p-4"
          onSubmit={(e) => { e.preventDefault(); act(() => pauseOrdering(supabase, branchId, minutes ? Number(minutes) : null, reason)) }}>
          <Select label={t('pauseFor')} value={minutes} onChange={(e) => setMinutes(e.target.value)}>
            {[15, 30, 60].map((n) => <option key={n} value={n}>{t('minutesN').replace('{n}', String(n))}</option>)}
            <option value="">{t('untilIResume')}</option>
          </Select>
          <Field label={t('pauseReason')} value={reason} maxLength={200} onChange={(e) => setReason(e.target.value)} />
          <div className="flex gap-3">
            <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('pause')}</Button>
            <Button type="button" variant="secondary" onClick={() => setPausing(false)}>{t('cancel')}</Button>
          </div>
        </form>
      )}
    </section>
  )
}
