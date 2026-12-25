// A person's own reports by email, for the place chosen above.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { addScheduledReport, loadScheduledReports, placeText, removeScheduledReport, RHYTHMS, saveWeekStart, type ScheduledReport } from '../notifications/api.ts'
import { greenButton, redButton } from '../org/view.ts'
import type { Place } from './api.ts'

export function ReportsByEmail({ supabase, customerId, place, placeName, weekStart, onWeekStart }: {
  supabase: SupabaseClient; customerId: string; place: Place; placeName: string; weekStart: number; onWeekStart?: () => void
}) {
  const { t, language } = useLanguage()
  const [list, setList] = useState<ScheduledReport[] | null>(null)
  const { error, busy, run } = useAction()
  const load = useCallback(() => loadScheduledReports(supabase, customerId).then(setList), [supabase, customerId])
  useEffect(() => { load().catch((err) => console.error(err)) }, [load])
  const has = (every: string) => list?.some((s) => s.every === every && s.branch_id === place.branchId && (place.branchId !== null || s.brand_id === place.brandId))
  // 1 January 2023 was a Sunday.
  const weekday = (n: number) => new Intl.DateTimeFormat(language === 'ar' ? 'ar-JO' : 'en-GB', { weekday: 'long', timeZone: 'UTC' }).format(Date.UTC(2023, 0, 1 + n))
  return (
    <section className="no-print mt-4 rounded-xl bg-slate-50 p-4" aria-label={t('repByEmail')}>
      <h3 className="font-semibold">{t('repByEmail')}</h3>
      <p className="mb-3 text-sm text-slate-600">{t('repByEmailHelp')}</p>
      {list && list.length > 0 && (
        <ul className="mb-3">
          {list.map((s) => (
            <li key={s.id} className="flex items-center justify-between gap-3 border-t border-slate-200 py-2">
              <span><span className="font-medium">{t(`every_${s.every}`)}</span><span className="block text-sm text-slate-600">{s.brand_id ? placeText(s.place, language) : t('reportWhole')}</span></span>
              <button type="button" disabled={busy} className={`${redButton} bg-white`} onClick={() => run(async () => { await removeScheduledReport(supabase, s.id); await load() })}>{t('repStop')}</button>
            </li>
          ))}
        </ul>
      )}
      <p className="mb-2 text-sm font-medium">{placeName}</p>
      <div className="flex flex-wrap gap-2">
        {list && RHYTHMS.filter((r) => !has(r)).map((r) => (
          <button key={r} type="button" disabled={busy} className={`${greenButton} min-h-10 bg-white disabled:opacity-60`} onClick={() => run(async () => { await addScheduledReport(supabase, customerId, place, r); await load() })}>+ {t(`every_${r}`)}</button>
        ))}
      </div>
      <ErrorLine error={error} />
      {onWeekStart && (
        <div className="mt-4 max-w-xs">
          <Select label={t('repWeekStart')} disabled={busy} value={weekStart} onChange={(e) => { const day = Number(e.target.value); run(async () => { await saveWeekStart(supabase, customerId, day); onWeekStart() }) }}>
            {[0, 1, 2, 3, 4, 5, 6].map((n) => <option key={n} value={n}>{weekday(n)}</option>)}
          </Select>
        </div>
      )}
    </section>
  )
}
