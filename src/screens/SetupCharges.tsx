// Service charge and sales tax of one branch: today's rates, planned changes
// and earlier ones. Saved rates are never edited; a change is a new line.
import { useCallback, useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greenButton, redButton } from '../org/view.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { cancelRates, exampleCharges, loadRates, names, parsePercent, saveRates, todayIn, type Rate, type Rates } from '../setup/api.ts'
import { formatDate } from '../setup/view.ts'

const EXAMPLE = '10.000'

type Props = { supabase: SupabaseClient; branchId: string; timeZone: string; currency: string; canEdit: boolean; onChanged: () => void }

export function SetupCharges({ supabase, branchId, timeZone, currency, canEdit, onChanged }: Props) {
  const { t, language } = useLanguage()
  const [data, setData] = useState<Rates | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const [adding, setAdding] = useState(false)
  const { error, busy, run } = useAction()
  const reload = useCallback(() => { setVersion((v) => v + 1); onChanged() }, [onChanged])

  useEffect(() => {
    let cancelled = false
    loadRates(supabase, branchId)
      .then((d) => { if (!cancelled) { setData(d); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, branchId, version])

  if (failed) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!data) return <p className="text-slate-500">{t('loading')}</p>
  const today = todayIn(timeZone)
  const current = data.lines.find((r) => r.id === data.currentId)
  const planned = data.lines.filter((r) => !r.cancelled_at && r.starts_on > today).reverse()
  const past = data.lines.filter((r) => r.id !== data.currentId && !planned.includes(r))
  const both = (r: Rate) => `${t('serviceCharge')} ${r.service_percent}% · ${t('salesTax')} ${r.tax_percent}%`
  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('chargesHelp')}</p>
      {!canEdit && <p className="mb-3 text-sm text-slate-500">{t('chargesOwnersOnly')}</p>}
      {current
        ? (
          <section className="mb-4 rounded-xl p-4 ring-1 ring-slate-200">
            <h3 className="font-semibold">{t('currentRates')}</h3>
            <p className="mb-2 text-sm text-slate-500">{t('sinceDate').replace('{date}', formatDate(current.starts_on, language))}</p>
            <Example supabase={supabase} service={String(current.service_percent)} tax={String(current.tax_percent)} currency={currency} />
          </section>
        )
        : <Message kind="info">{t('noRates')}</Message>}
      {canEdit && !adding && <button type="button" className={`${greenButton} mb-4`} onClick={() => setAdding(true)}>{t(current ? 'changeRates' : 'setRates')}</button>}
      {adding && <RateForm supabase={supabase} branchId={branchId} today={today} current={current} presets={data.presets} currency={currency}
        onCancel={() => setAdding(false)} onDone={() => { setAdding(false); reload() }} />}
      <ErrorLine error={error} />
      {planned.length > 0 && (
        <section className="mb-4">
          <h3 className="mb-2 font-semibold">{t('plannedChanges')}</h3>
          <ul className="flex flex-col gap-2">
            {planned.map((r) => (
              <li key={r.id} className="flex flex-wrap items-center justify-between gap-2 rounded-lg p-3 ring-1 ring-slate-200">
                <div>
                  <p className="font-medium">{t('fromDate').replace('{date}', formatDate(r.starts_on, language))}</p>
                  <p className="text-sm text-slate-600">{both(r)}</p>
                </div>
                {canEdit && <button type="button" disabled={busy} className={redButton} onClick={() => {
                  if (window.confirm(t('confirmCancelRates'))) run(async () => { await cancelRates(supabase, r.id); reload() })
                }}>{t('cancelChange')}</button>}
              </li>
            ))}
          </ul>
        </section>
      )}
      {past.length > 0 && (
        <section>
          <h3 className="mb-2 font-semibold">{t('pastRates')}</h3>
          <ul className="flex flex-col gap-1 text-sm text-slate-600">
            {past.map((r) => (
              <li key={r.id}>
                {t('fromDate').replace('{date}', formatDate(r.starts_on, language))}: {both(r)}
                {r.cancelled_at && <span className="text-slate-400"> ({t('cancelledLine')})</span>}
              </li>
            ))}
          </ul>
        </section>
      )}
    </div>
  )
}

// The approved calculation for 10.000 of food, worked out by the database.
function Example({ supabase, service, tax, currency }: { supabase: SupabaseClient; service: string; tax: string; currency: string }) {
  const { t } = useLanguage()
  const [sum, setSum] = useState<{ service_charge: number; tax: number; total: number } | null>(null)
  useEffect(() => {
    let cancelled = false
    exampleCharges(supabase, EXAMPLE, service, tax).then((s) => { if (!cancelled) setSum(s) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, service, tax])
  const row = (label: string, amount: number | string | undefined, strong = false) => (
    <div className={`flex justify-between gap-4 ${strong ? 'border-t border-slate-200 pt-1 font-semibold' : ''}`}>
      <dt>{label}</dt><dd>{amount === undefined ? '…' : formatMoney(amount, currency)}</dd>
    </div>
  )
  return (
    <div className="max-w-sm text-sm">
      <p className="mb-1 text-slate-500">{t('exampleFor').replace('{amount}', formatMoney(EXAMPLE, currency))}</p>
      <dl className="flex flex-col gap-1">
        {row(t('subtotal'), EXAMPLE)}
        {row(`${t('serviceCharge')} ${service}%`, sum?.service_charge)}
        {row(`${t('salesTax')} ${tax}%`, sum?.tax)}
        {row(t('total'), sum?.total, true)}
      </dl>
    </div>
  )
}

function RateForm({ supabase, branchId, today, current, presets, currency, onDone, onCancel }: {
  supabase: SupabaseClient; branchId: string; today: string; current: Rate | undefined; presets: Rates['presets']; currency: string
  onDone: () => void; onCancel: () => void
}) {
  const { t, language } = useLanguage()
  const [service, setService] = useState(current ? String(current.service_percent) : '')
  const [tax, setTax] = useState(current ? String(current.tax_percent) : '')
  const [startsOn, setStartsOn] = useState(today)
  const { error, setError, busy, run } = useAction()
  const s = parsePercent(service)
  const x = parsePercent(tax)
  function submit(e: FormEvent) {
    e.preventDefault()
    if (s === null || x === null) return setError('percentInvalid')
    if (!startsOn || startsOn < today) return setError('errStartDate')
    if (startsOn === today && !window.confirm(t('confirmRatesToday'))) return
    run(async () => { await saveRates(supabase, branchId, s, x, startsOn); onDone() })
  }
  return (
    <form onSubmit={submit} className="mb-4 rounded-xl bg-slate-50 p-4">
      <ErrorLine error={error} />
      {presets.length > 0 && (
        <Select label={t('usePreset')} defaultValue="" onChange={(e) => {
          const p = presets.find((y) => y.id === e.target.value)
          if (p) { setService(String(p.service_percent)); setTax(String(p.tax_percent)) }
        }}>
          <option value="">{t('chooseOne')}</option>
          {presets.map((p) => <option key={p.id} value={p.id}>{pickName(names(p), language)} ({p.service_percent}% + {p.tax_percent}%)</option>)}
        </Select>
      )}
      <div className="grid gap-x-4 sm:grid-cols-3">
        <Field label={t('servicePercent')} dir="ltr" inputMode="decimal" value={service} onChange={(e) => setService(e.target.value)} />
        <Field label={t('taxPercent')} dir="ltr" inputMode="decimal" value={tax} onChange={(e) => setTax(e.target.value)} />
        <Field label={t('startsOn')} type="date" dir="ltr" min={today} value={startsOn} onChange={(e) => setStartsOn(e.target.value)} />
      </div>
      {s !== null && x !== null && <div className="mb-4"><Example supabase={supabase} service={s} tax={x} currency={currency} /></div>}
      <p className="mb-3 text-sm text-amber-800">{t('askAccountant')}</p>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}
