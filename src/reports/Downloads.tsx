// Excel files of what the report shows, and printing.
import { useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { pickName } from '../auth/workplaces.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { names } from '../orders/api.ts'
import { greenButton, greyButton } from '../org/view.ts'
import { loadRows, type Lists, type Place, type PlaceNames, type Report } from './api.ts'
import { makeXlsx, saveFile, type Cell, type Column } from './xlsx.ts'

const LISTS = ['days', 'dishes', 'bills', 'payments', 'reviews'] as const
type List = (typeof LISTS)[number]

export function Downloads({ supabase, customerId, place, report }: { supabase: SupabaseClient; customerId: string; place: Place; report: Report }) {
  const { t, language } = useLanguage()
  const [now, setNow] = useState<{ list: List; count: number } | null>(null)
  const { error, busy, run } = useAction()

  const col = (title: TranslationKey, kind: Column['kind'], width?: number): Column => ({ title: t(title), kind, width })
  const save = (list: List, columns: Column[], rows: Cell[][]) =>
    saveFile(makeXlsx(t(`list_${list}`), columns, rows, language === 'ar'), `hello-zen-${list}-${report.from}_${report.to}.xlsx`)
  const load = <L extends keyof Lists>(list: L) =>
    loadRows(supabase, list, customerId, place, report, (count) => setNow({ list, count }))

  // The same first columns in every list.
  const start = [col('colDay', 'day', 12), col('colTime', 'time', 17), col('colBrand', 'text', 20), col('colBranch', 'text', 20), col('colBill', 'number', 12)]
  const startOf = (r: { day: string; local_time: string; branch_id: string; bill_no: number | null }, places: PlaceNames): Cell[] => {
    const p = places[r.branch_id]
    return [r.day, r.local_time, pickName({ en: p.brand_name_en, ar: p.brand_name_ar }, language), pickName(names(p), language), r.bill_no]
  }

  async function make(list: List) {
    setNow({ list, count: 0 })
    if (list === 'days') {
      save(list, [col('colDay', 'day', 12), col('colCurrency', 'text', 10), col('repSales', 'money'), col('repBills', 'number'), col('serviceCharge', 'money'), col('salesTax', 'money'), col('repTips', 'money'), col('repRefunds', 'money')],
        report.money.flatMap((m) => m.days.map((d) => [d.day, m.currency, d.sales, d.bills, d.service_charge, d.tax, d.tips, d.refunds])))
    } else if (list === 'dishes') {
      save(list, [col('repDish', 'text', 32), col('colCurrency', 'text', 10), col('repQuantity', 'number'), col('repSales', 'money')],
        report.money.flatMap((m) => m.dishes.map((d) => [pickName(names(d), language), m.currency, d.quantity, d.sales])))
    } else if (list === 'bills') {
      const { rows, places } = await load(list)
      save(list, [...start, col('colTable', 'text', 10), col('colStatus', 'text', 14), col('colCurrency', 'text', 10), col('repSales', 'money'), col('discount', 'money'), col('serviceCharge', 'money'), col('salesTax', 'money'),
        col('total', 'money'), col('colPaid', 'money'), col('colRefunded', 'money'), col('colTaxInvoice', 'text', 20), col('colReason', 'text', 30)],
      rows.map((r) => [...startOf(r, places), r.table_name, t(`bill_${r.status}`), r.currency, r.sales, r.discount, r.service_charge, r.tax, r.total, r.paid, r.refunded, r.tax_invoice, r.close_reason]))
    } else if (list === 'payments') {
      const { rows, places } = await load(list)
      save(list, [...start, col('colKind', 'text', 14), col('repMethod', 'text', 16), col('colCurrency', 'text', 10), col('colAmount', 'money'), col('colRounding', 'money'), col('repTips', 'money'), col('colReference', 'text', 20),
        col('colStaff', 'text', 24), col('colReason', 'text', 30)],
      rows.map((r) => [...startOf(r, places), t(`kind_${r.kind}`), t(`method_${r.method}`), r.currency, r.amount, r.rounding, r.tip, r.reference, pickName({ en: r.staff_en, ar: r.staff_ar }, language) || r.staff_email, r.reason]))
    } else {
      const { rows, places } = await load(list)
      save(list, [...start, col('colStars', 'number', 8), col('colTopics', 'text', 26), col('colComment', 'text', 60), col('colFrom', 'text', 12), col('colCase', 'text', 20)],
        rows.map((r) => [...startOf(r, places), r.stars, r.topics.map((x) => t(`topic_${x}`)).join(', '), r.comment, t(r.from_receipt ? 'fromReceipt' : 'fromPhone'), r.case_status && t(`case_${r.case_status}`)]))
    }
  }
  return (
    <section className="no-print mt-8 rounded-xl bg-slate-50 p-4" aria-label={t('repDownloads')}>
      <h3 className="font-semibold">{t('repDownloads')}</h3>
      <p className="mb-3 text-sm text-slate-600">{t('repDownloadsHelp')}</p>
      <div className="flex flex-wrap gap-2">
        {LISTS.map((x) => (
          <button key={x} type="button" disabled={busy} className={`${greenButton} min-h-10 bg-white disabled:opacity-60`} onClick={() => run(async () => { try { await make(x) } finally { setNow(null) } })}>
            {now?.list === x ? t('repPreparing').replace('{n}', now.count ? String(now.count) : '') : t(`list_${x}`)}</button>
        ))}
        <button type="button" className={`${greyButton} min-h-10 bg-white`} onClick={() => window.print()}>{t('repPrint')}</button>
      </div>
      <ErrorLine error={error} />
    </section>
  )
}
