// "Reports" tab for managers: sales and other numbers of the places they may
// see, compared with the same days a week earlier. A tap on a branch or a day
// goes one step deeper.
import { useCallback, useEffect, useState, type ReactNode } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { Language } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName, type Workplace } from '../auth/workplaces.ts'
import type { Org } from '../org/api.ts'
import { formatMoney } from '../menu/api.ts'
import { Pills, Select } from '../menu/ui.tsx'
import { menuErrorKey } from '../menu/useAction.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { names } from '../orders/api.ts'
import { sum } from '../billing/api.ts'
import { formatTime } from '../billing/view.ts'
import { formatDate } from '../setup/view.ts'
import { loadReport, type DishNumbers, type Money, type Numbers, type Place, type Report } from '../reports/api.ts'
import { BarChart, type Bar } from '../reports/BarChart.tsx'
import { eachDay, periodDays, PERIODS, type Period } from '../reports/days.ts'
import { Downloads } from '../reports/Downloads.tsx'
import { ReportsByEmail } from '../reports/ReportsByEmail.tsx'

type Days = { from: string; to: string }
const REFRESH_MS = 60_000
const DAYS_AS_BARS = 62   // more than that: one bar per month
const NOTHING: Numbers = {
  sales: 0, bills: 0, average: null, discount: 0, discount_count: 0, service_charge: 0, tax: 0, tips: 0, refunds: 0, refund_count: 0, methods: [],
  uncollected: 0, uncollected_count: 0, cancelled: 0, cancelled_count: 0, drawer_short: 0, drawer_over: 0,
}

export function ReportsHome({ supabase, customerId, org, workplace, canEditWeek, onChanged }: {
  supabase: SupabaseClient; customerId: string; org: Org; workplace: Workplace; canEditWeek: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const own: Place = { brandId: workplace.brandId, branchId: workplace.branchId }
  const [place, setPlace] = useState<Place>(own)
  const [period, setPeriod] = useState<Period>('today')
  const [days, setDays] = useState<Days | null>(null)   // empty = today, as the database sees it
  const [report, setReport] = useState<Report | null>(null)
  const [loadedAt, setLoadedAt] = useState('')
  const [problem, setProblem] = useState<TranslationKey | null>(null)
  const { brandId, branchId } = place
  const weekStart = org.customer?.week_starts_on ?? 0

  const load = useCallback(() => loadReport(supabase, customerId, { brandId, branchId }, days), [supabase, customerId, brandId, branchId, days])
  const isLive = !report || !days || days.to >= report.today
  useEffect(() => {
    let cancelled = false
    const ask = () => load().then((r) => { if (!cancelled) { setReport(r); setLoadedAt(new Date().toISOString()); setProblem(null) } })
      .catch((err) => { console.error(err); if (!cancelled) setProblem(menuErrorKey(err)) })
    ask()
    const timer = isLive ? setInterval(() => { if (!document.hidden) ask() }, REFRESH_MS) : undefined
    return () => { cancelled = true; clearInterval(timer) }
  }, [load, isLive])

  function choosePeriod(p: Period) {
    setPeriod(p)
    if (p === 'today') setDays(null)
    else if (p !== 'choose' && report) setDays(periodDays(p, report.today, weekStart))
  }
  const openDays = (d: Days) => { setPeriod('choose'); setDays(d); window.scrollTo(0, 0) }

  const brandName = (id: string) => pickName(names(org.brands.find((b) => b.id === id) ?? { name_en: null, name_ar: null }), language)
  const options = org.brands.filter((b) => org.branches.some((x) => x.brand_id === b.id))
  const value = branchId ?? brandId ?? ''
  const choosePlace = (id: string) => {
    const branch = org.branches.find((b) => b.id === id)
    setPlace(branch ? { brandId: branch.brand_id, branchId: id } : id ? { brandId: id, branchId: null } : own)
  }
  const branch = org.branches.find((b) => b.id === branchId)
  const placeName = branch ? `${brandName(branch.brand_id)} · ${pickName(names(branch), language)}` : brandId ? t('reportWholeBrand').replace('{name}', brandName(brandId)) : t('reportWhole')
  const range = (from: string, to: string) => (from === to ? formatDate(from, language) : `${formatDate(from, language)} – ${formatDate(to, language)}`)
  // Until the answer for a new choice is here, the old one looks pale.
  const isOld = report && days && (report.from !== days.from || report.to !== days.to)

  return (
    <div>
      <div className="no-print">
        {org.branches.length > 1 && (
          <Select label={t('reportPlace')} value={value} onChange={(e) => choosePlace(e.target.value)}>
            {!workplace.brandId && options.length > 1 && <option value="">{t('reportWhole')}</option>}
            {options.map((b) => (
              <optgroup key={b.id} label={brandName(b.id)}>
                <option value={b.id === own.brandId || options.length === 1 ? own.brandId ?? '' : b.id}>{t('reportWholeBrand').replace('{name}', brandName(b.id))}</option>
                {org.branches.filter((x) => x.brand_id === b.id).map((x) => <option key={x.id} value={x.id}>{pickName(names(x), language)}</option>)}
              </optgroup>
            ))}
          </Select>
        )}
        <Pills value={period} onChange={choosePeriod} options={PERIODS.map((p) => [p, t(`period_${p}`)])} />
        {period === 'choose' && report && <DayForm key={`${report.from}${report.to}`} from={report.from} to={report.to} last={report.today} onShow={setDays} />}
      </div>
      {problem && <Message kind="error">{t(problem)}</Message>}
      {!report && !problem && <p className="text-slate-500">{t('loading')}</p>}
      {report && (
        <div className={`report-print ${isOld ? 'opacity-50' : ''}`}>
          <h2 className="text-xl font-bold">{range(report.from, report.to)}</h2>
          <p className="print-only font-medium">{placeName}</p>
          <p className="print-only text-sm">{t('repPrintedAt').replace('{time}', formatTime(loadedAt, language))}</p>
          <p className="mb-4 text-sm text-slate-600">{t('reportDayHelp').replace('{days}', range(report.before_from, report.before_to))} {report.to >= report.today && t('reportSoFar')}</p>
          {!report.money.some((m) => m.now) && <Message kind="info">{t('reportNothing')}</Message>}
          {report.money.map((m) => (
            <MoneyPart key={m.currency} m={m} report={report} many={report.money.length > 1}
              onDay={(day) => openDays({ from: day, to: day })} onMonth={openDays} onPlace={place.branchId ? undefined : choosePlace} />
          ))}
          <Service report={report} />
          <Downloads supabase={supabase} customerId={customerId} place={place} report={report} />
          <ReportsByEmail supabase={supabase} customerId={customerId} place={place} placeName={placeName} weekStart={weekStart} onWeekStart={canEditWeek ? onChanged : undefined} />
        </div>
      )}
    </div>
  )
}

function DayForm({ from, to, last, onShow }: { from: string; to: string; last: string; onShow: (d: Days) => void }) {
  const { t } = useLanguage()
  const [v, setV] = useState({ from, to })
  return (
    <form className="mb-4 grid items-end gap-x-3 sm:grid-cols-[1fr_1fr_auto]" onSubmit={(e) => { e.preventDefault(); onShow(v) }}>
      <Field label={t('reportFrom')} type="date" required max={last} value={v.from} onChange={(e) => setV({ ...v, from: e.target.value })} />
      <Field label={t('reportTo')} type="date" required max={last} value={v.to} onChange={(e) => setV({ ...v, to: e.target.value })} />
      <div className="mb-4"><Button type="submit">{t('reportShow')}</Button></div>
    </form>
  )
}

function MoneyPart({ m, report, many, onDay, onMonth, onPlace }: {
  m: Money; report: Report; many: boolean; onDay: (day: string) => void; onMonth: (d: Days) => void; onPlace?: (id: string) => void
}) {
  const { t, language } = useLanguage()
  const now = m.now ?? NOTHING, before = m.before ?? NOTHING
  const money = (v: number) => formatMoney(v, m.currency)
  const lost: [string, number][] = [
    [t('repDiscounts').replace('{n}', String(now.discount_count)), now.discount], [t('repUncollected').replace('{n}', String(now.uncollected_count)), now.uncollected],
    [t('repCancelled').replace('{n}', String(now.cancelled_count)), now.cancelled], [t('repDrawerShort'), now.drawer_short], [t('repDrawerOver'), now.drawer_over],
  ]
  return (
    <section className="mb-8" aria-label={m.currency}>
      {many && <h3 className="mb-2 border-b-2 border-slate-300 pb-1 text-lg font-bold">{m.currency}</h3>}
      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <Tile big label={t('repSales')} now={now.sales} before={before.sales} show={money} />
        <Tile label={t('repBills')} now={now.bills} before={before.bills} show={String} />
        <Tile label={t('repAverage')} now={Number(now.average ?? 0)} before={Number(before.average ?? 0)} show={money} />
      </div>
      <p className="mt-2 text-sm text-slate-600">{t('repSalesHelp')}</p>
      {report.from !== report.to && now.bills > 0 && <SalesChart m={m} report={report} language={language} onDay={onDay} onMonth={onMonth} />}
      <div className="mt-6 grid gap-6 sm:grid-cols-2">
        <Block title={t('repMoney')} help={t('repTipsHelp')}>
          <Lines rows={[[t('repSales'), money(now.sales)], [t('serviceCharge'), money(now.service_charge)], [t('salesTax'), money(now.tax)]]} />
          <Lines strong rows={[[t('repBilled'), money(sum(now.sales, now.service_charge, now.tax))]]} />
          <Lines rows={[[t('repTips'), money(now.tips)], [t('repRefundsN').replace('{n}', String(now.refund_count)), money(now.refunds)]]} />
        </Block>
        <Block title={t('repLosses')}><Lines rows={lost.map(([label, v]) => [label, money(v)])} /></Block>
        {now.methods.length > 0 && (
          <Block title={t('repMethods')}>
            <table className="w-full">
              <thead><tr className="text-sm text-slate-600"><th scope="col" className="py-1 text-start font-normal">{t('repMethod')}</th><th scope="col" className="text-end font-normal">{t('repReceived')}</th><th scope="col" className="text-end font-normal">{t('repGivenBack')}</th></tr></thead>
              <tbody>{now.methods.map((x) => <tr key={x.method} className="border-t border-slate-100"><th scope="row" className="py-1.5 text-start font-normal">{t(`method_${x.method}`)}</th><td className="text-end font-medium">{formatMoney(x.paid)}</td><td className="text-end">{formatMoney(x.refunded)}</td></tr>)}</tbody>
            </table>
          </Block>
        )}
        {onPlace && m.places.length > 1 && (
          <Block title={t('repPlaces')}>
            <ul>
              {m.places.map((p) => (
                <li key={p.branch_id} className="border-t border-slate-100 first:border-0">
                  <button type="button" onClick={() => onPlace(p.branch_id)} className="flex min-h-11 w-full items-center justify-between gap-3 py-1.5 text-start hover:bg-slate-50">
                    <span><span className="font-medium text-emerald-800 underline">{pickName(names(p), language)}</span>
                      <span className="block text-sm text-slate-600">{pickName({ en: p.brand_name_en, ar: p.brand_name_ar }, language)}</span></span>
                    <span className="text-end"><span className="font-medium">{money(p.sales)}</span><span className="block text-sm text-slate-600">{t('repBillsN').replace('{n}', String(p.bills))}</span></span>
                  </button>
                </li>
              ))}
            </ul>
          </Block>
        )}
      </div>
      {m.dishes.length > 0 && <Dishes dishes={m.dishes} currency={m.currency} />}
    </section>
  )
}

function Tile({ label, now, before, show, big = false }: { label: string; now: number; before: number; show: (v: number) => string; big?: boolean }) {
  const { t } = useLanguage()
  const change = Number(before) ? (Number(now) - Number(before)) / Number(before) * 100 : null
  const percent = change === null ? 0 : Math.round(change)
  return (
    <div className={`rounded-xl p-3 ring-1 ring-slate-200 ${big ? 'col-span-2' : ''}`}>
      <p className="text-sm text-slate-600">{label}</p>
      <p className={`font-bold ${big ? 'text-3xl' : 'text-xl'}`}>{show(now)}</p>
      <p className="text-sm text-slate-600">
        {change === null ? t('reportNoBefore') : (
          <>{percent === 0 ? t('reportNoChange') : <span dir="ltr" className="font-medium text-slate-800">{percent > 0 ? '▲ +' : '▼ −'}{Math.abs(percent)}%</span>} <span>({t('reportBefore').replace('{value}', show(before))})</span></>
        )}
      </p>
    </div>
  )
}

function SalesChart({ m, report, language, onDay, onMonth }: { m: Money; report: Report; language: Language; onDay: (day: string) => void; onMonth: (d: Days) => void }) {
  const { t } = useLanguage()
  const byDay = new Map(m.days.map((d) => [d.day, d]))
  const days = eachDay(report.from, report.to > report.today ? report.today : report.to)
  const part = (options: Intl.DateTimeFormatOptions, day: string) =>
    new Intl.DateTimeFormat(language === 'ar' ? 'ar-JO-u-nu-latn' : 'en-GB', { ...options, timeZone: 'UTC' }).format(new Date(`${day}T00:00:00Z`))
  const text = (sales: number, bills: number) => `${formatMoney(sales, m.currency)} · ${t('repBillsN').replace('{n}', String(bills))}`
  if (days.length <= DAYS_AS_BARS) {
    const bars = days.map((day): Bar => {
      const d = byDay.get(day)
      return { id: day, label: part({ weekday: 'short', day: 'numeric', month: 'short' }, day), short: part(days.length <= 7 ? { weekday: 'short' } : { day: 'numeric', month: 'numeric' }, day), value: Number(d?.sales ?? 0), text: text(d?.sales ?? 0, d?.bills ?? 0) }
    })
    return <BarChart title={t('repSalesByDay')} bars={bars} onPick={onDay} />
  }
  const months = [...new Set(days.map((d) => d.slice(0, 7)))]
  const bars = months.map((month): Bar => {
    const own = m.days.filter((d) => d.day.startsWith(month))
    const sales = sum(...own.map((d) => d.sales)), bills = own.reduce((n, d) => n + d.bills, 0)
    return { id: month, label: part({ month: 'long', year: 'numeric' }, `${month}-01`), short: part({ month: 'short' }, `${month}-01`), value: sales, text: text(sales, bills) }
  })
  return <BarChart title={t('repSalesByMonth')} bars={bars} onPick={(month) => { const own = days.filter((d) => d.startsWith(month)); onMonth({ from: own[0], to: own.at(-1)! }) }} />
}

const DISHES_SHOWN = 5

function Dishes({ dishes, currency }: { dishes: DishNumbers[]; currency: string }) {
  const { t, language } = useLanguage()
  const [by, setBy] = useState<'sales' | 'quantity'>('sales')
  const [end, setEnd] = useState<'best' | 'worst'>('best')
  const sorted = [...dishes].sort((a, b) => (end === 'best' ? -1 : 1) * (Number(a[by]) - Number(b[by])))
  return (
    <Block title={t('repDishes')} help={t('repDishesHelp')} className="mt-6">
      <div className="no-print flex flex-wrap gap-x-6">
        <Pills value={end} onChange={setEnd} options={[['best', t('repBest')], ['worst', t('repWorst')]]} />
        <Pills value={by} onChange={setBy} options={[['sales', t('repBySales')], ['quantity', t('repByQuantity')]]} />
      </div>
      <table className="w-full">
        <thead><tr className="text-sm text-slate-600"><th scope="col" className="py-1 text-start font-normal">{t('repDish')}</th><th scope="col" className="text-end font-normal">{t('repQuantity')}</th><th scope="col" className="text-end font-normal">{t('repSales')}</th></tr></thead>
        <tbody>
          {sorted.slice(0, DISHES_SHOWN).map((d) => <tr key={d.product_id} className="border-t border-slate-100"><th scope="row" className="py-1.5 text-start font-normal"><bdi>{pickName(names(d), language)}</bdi></th><td className="text-end">{d.quantity}</td><td className="text-end font-medium">{formatMoney(d.sales, currency)}</td></tr>)}
        </tbody>
      </table>
    </Block>
  )
}

// Orders, kitchen and reviews: not money, so once for all currencies.
function Service({ report }: { report: Report }) {
  const { t } = useLanguage()
  const { orders, reviews } = report
  const minutes = (n: number) => t('repMinutes').replace('{n}', String(n))
  const hours = Object.keys(orders.hours).map(Number)
  // From 5 in the morning, like the working day; only from the first to the last busy hour.
  const inDay = hours.map((h) => (h + 19) % 24)
  const shown = hours.length ? Array.from({ length: Math.max(...inDay) - Math.min(...inDay) + 1 }, (_, i) => (Math.min(...inDay) + i + 5) % 24) : []
  const clock = (h: number) => `${String(h).padStart(2, '0')}:00`
  return (
    <Block title={t('repService')}>
      {shown.length > 1 && (
        <BarChart title={t('repOrdersByHour')} bars={shown.map((h): Bar => ({ id: String(h), label: `\u2066${clock(h)}–${clock((h + 1) % 24)}\u2069`, short: clock(h), value: orders.hours[h] ?? 0, text: t('repOrdersN').replace('{n}', String(orders.hours[h] ?? 0)) }))} />
      )}
      <Lines rows={[
        [t('repOrders'), String(orders.count)],
        ...(['qr', 'staff', 'pager'] as const).filter((s) => orders.sources[s]).map((s): [string, string] => [`– ${t(`source_${s}`)}`, String(orders.sources[s])]),
        [t('repKitchen'), report.kitchen_minutes === null ? t('repTooFew')
          : `${minutes(report.kitchen_minutes)}${report.kitchen_minutes_before === null ? '' : ` (${t('reportBefore').replace('{value}', minutes(report.kitchen_minutes_before))})`}`],
        [t('repReviews'), reviews.count ? t('repReviewsN').replace('{average}', Number(reviews.average).toFixed(1)).replace('{n}', String(reviews.count)) : t('repNoReviews')],
        [t('repOpenCases'), String(reviews.open_cases)],
      ]} />
    </Block>
  )
}

function Block({ title, help, className, children }: { title: string; help?: string; className?: string; children: ReactNode }) {
  return (
    <section className={`break-inside-avoid ${className ?? ''}`}>
      <h3 className="mb-1 font-semibold">{title}</h3>
      {children}
      {help && <p className="mt-1 text-sm text-slate-600">{help}</p>}
    </section>
  )
}
function Lines({ rows, strong = false }: { rows: [string, string][]; strong?: boolean }) {
  return (
    <dl>
      {rows.map(([label, v]) => <div key={label} className={`flex justify-between gap-3 border-t py-1.5 ${strong ? 'border-slate-400 font-semibold' : 'border-slate-100'}`}><dt>{label}</dt><dd className="shrink-0 text-end font-medium">{v}</dd></div>)}
    </dl>
  )
}
