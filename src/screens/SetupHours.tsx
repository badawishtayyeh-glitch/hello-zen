// Opening hours of a normal week, special days, and the last QR order time.
import { useCallback, useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import type { Branch } from '../org/api.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { Check, ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import {
  WEEK_ORDER, loadHours, names, periodsComplete, removeSpecialDay, saveLastOrder, saveSpecialDay, saveWeek, specialDayProblem, todayIn,
  type Hours, type Period, type SpecialDay, type Week,
} from '../setup/api.ts'
import { formatDate } from '../setup/view.ts'

const DAY_KEYS: Record<number, TranslationKey> = { 1: 'monday', 2: 'tuesday', 3: 'wednesday', 4: 'thursday', 5: 'friday', 6: 'saturday', 7: 'sunday' }
const emptyPeriod: Period = { opens_at: '', closes_at: '' }

type Props = { supabase: SupabaseClient; branchId: string; timeZone: string; others: Branch[]; canEdit: boolean; onChanged: () => void }

export function SetupHours({ supabase, branchId, timeZone, others, canEdit, onChanged }: Props) {
  const { t } = useLanguage()
  const [data, setData] = useState<Hours | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const reload = useCallback(() => { setVersion((v) => v + 1); onChanged() }, [onChanged])

  useEffect(() => {
    let cancelled = false
    loadHours(supabase, branchId, todayIn(timeZone))
      .then((d) => { if (!cancelled) { setData(d); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, branchId, timeZone, version])

  if (failed) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!data) return <p className="text-slate-500">{t('loading')}</p>
  return (
    <div>
      <WeekEditor supabase={supabase} branchId={branchId} saved={data.week} others={others} today={todayIn(timeZone)} canEdit={canEdit} onSaved={reload} />
      <SpecialDays supabase={supabase} branchId={branchId} timeZone={timeZone} list={data.special} canEdit={canEdit} onChanged={reload} />
      <LastOrder supabase={supabase} branchId={branchId} saved={data.lastOrderMinutes} canEdit={canEdit} onSaved={reload} />
    </div>
  )
}

function Periods({ list, canEdit, onChange, label }: { list: Period[]; canEdit: boolean; onChange: (list: Period[]) => void; label: string }) {
  const { t } = useLanguage()
  const input = 'rounded-lg border border-slate-300 bg-white px-2 py-1.5 text-base outline-none focus:border-emerald-600 disabled:border-transparent disabled:bg-transparent'
  const set = (i: number, change: Partial<Period>) => onChange(list.map((p, n) => (n === i ? { ...p, ...change } : p)))
  return (
    <ul className="flex flex-col gap-2">
      {list.map((p, i) => (
        // Lines have no id of their own; their place in the list is enough here.
        <li key={i} className="flex flex-wrap items-center gap-2 text-sm">
          <input type="time" dir="ltr" aria-label={`${label} ${t('opensAt')}`} disabled={!canEdit} className={input} value={p.opens_at} onChange={(e) => set(i, { opens_at: e.target.value })} />
          <span aria-hidden="true">–</span>
          <input type="time" dir="ltr" aria-label={`${label} ${t('closesAt')}`} disabled={!canEdit} className={input} value={p.closes_at} onChange={(e) => set(i, { closes_at: e.target.value })} />
          {p.opens_at && p.closes_at && p.closes_at <= p.opens_at && <span className="text-xs text-slate-500">({t('nextDay')})</span>}
          {canEdit && <button type="button" aria-label={t('removePeriod')} title={t('removePeriod')} className="px-2 text-lg text-red-700" onClick={() => onChange(list.filter((_, n) => n !== i))}>×</button>}
        </li>
      ))}
    </ul>
  )
}

function WeekEditor({ supabase, branchId, saved, others, today, canEdit, onSaved }: {
  supabase: SupabaseClient; branchId: string; saved: Week; others: Branch[]; today: string; canEdit: boolean; onSaved: () => void
}) {
  const { t, language } = useLanguage()
  const [draft, setDraft] = useState<Week | null>(null)   // null = nothing changed
  const [done, setDone] = useState(false)
  const { error, setError, busy, run } = useAction()
  const week = draft ?? saved
  const change = (next: Week) => { setDraft(next); setDone(false); setError(null) }

  function save() {
    if (!Object.values(week).every(periodsComplete)) return setError('periodsIncomplete')
    run(async () => { await saveWeek(supabase, branchId, week); onSaved(); setDone(true) })
  }
  // Only fills in the form: nothing is saved until "Save hours".
  const copyFrom = (id: string) => run(async () => {
    const other = (await loadHours(supabase, id, today)).week
    if (!Object.values(other).some((list) => list.length)) return setError('branchHasNoHours')
    change(other)
  })
  // Show the saved week again once it has been loaded back.
  const [lastSaved, setLastSaved] = useState(saved)
  if (saved !== lastSaved) { setLastSaved(saved); if (done) setDraft(null) }

  return (
    <section className="mb-6">
      <p className="mb-3 text-sm text-slate-600">{t('hoursHelp')}</p>
      {canEdit && others.length > 0 && (
        <Select label={t('copyHoursFrom')} value="" disabled={busy} onChange={(e) => { if (e.target.value) copyFrom(e.target.value) }}>
          <option value="">{t('chooseOne')}</option>
          {others.map((b) => <option key={b.id} value={b.id}>{pickName({ en: b.name_en, ar: b.name_ar }, language)}</option>)}
        </Select>
      )}
      <ul className="mb-3 divide-y divide-slate-100 rounded-xl ring-1 ring-slate-200">
        {WEEK_ORDER.map((d) => (
          <li key={d} className="grid items-start gap-2 p-3 sm:grid-cols-[7rem_1fr]">
            <span className="pt-1.5 font-medium">{t(DAY_KEYS[d])}</span>
            {week[d].length
              ? <Periods list={week[d]} canEdit={canEdit} label={t(DAY_KEYS[d])} onChange={(list) => change({ ...week, [d]: list })} />
              : <span className="pt-1.5 text-sm text-slate-500">{t('closedDay')}</span>}
            {canEdit && (
              <div className="flex flex-wrap gap-2 sm:col-start-2">
                {week[d].length > 0 && (
                  <button type="button" className={greyButton}
                    onClick={() => change(Object.fromEntries(WEEK_ORDER.map((x) => [x, week[d].map((p) => ({ ...p }))])))}>{t('copyToAllDays')}</button>
                )}
                <button type="button" className={greyButton} aria-label={`${t('addPeriod')} ${t(DAY_KEYS[d])}`} onClick={() => change({ ...week, [d]: [...week[d], emptyPeriod] })}>+ {t('addPeriod')}</button>
              </div>
            )}
          </li>
        ))}
      </ul>
      <ErrorLine error={error} />
      {done && !draft && <Message kind="success">{t('saved')}</Message>}
      {draft && (
        <>
          <p className="mb-2 text-sm text-amber-800">{t('unsavedChanges')}</p>
          <div className="flex gap-3">
            <Button type="button" busy={busy} busyLabel={t('saving')} onClick={save}>{t('saveHours')}</Button>
            <Button type="button" variant="secondary" onClick={() => { setDraft(null); setError(null) }}>{t('cancel')}</Button>
          </div>
        </>
      )}
    </section>
  )
}

function SpecialDays({ supabase, branchId, timeZone, list, canEdit, onChanged }: {
  supabase: SupabaseClient; branchId: string; timeZone: string; list: SpecialDay[]; canEdit: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [editing, setEditing] = useState<string | 'new' | null>(null)
  const { error, busy, run } = useAction()
  return (
    <section className="mb-6">
      <h3 className="mb-1 text-lg font-semibold">{t('specialDays')}</h3>
      <p className="mb-3 text-sm text-slate-600">{t('specialDaysHelp')}</p>
      {canEdit && editing !== 'new' && <button type="button" className={`${greenButton} mb-3`} onClick={() => setEditing('new')}>+ {t('addSpecialDay')}</button>}
      {editing === 'new' && <SpecialDayForm supabase={supabase} branchId={branchId} today={todayIn(timeZone)} onCancel={() => setEditing(null)} onDone={() => { setEditing(null); onChanged() }} />}
      {list.length === 0 && editing !== 'new' && <p className="text-sm text-slate-500">{t('noSpecialDays')}</p>}
      <ErrorLine error={error} />
      <ul className="flex flex-col gap-2">
        {list.map((s) => (
          <li key={s.id} className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div>
                <p className="font-medium">{pickName(names(s), language)}</p>
                <p className="text-sm text-slate-600">
                  {formatDate(s.starts_on, language)}{s.ends_on !== s.starts_on && ` – ${formatDate(s.ends_on, language)}`}
                </p>
                <p className="text-sm text-slate-600">{s.is_closed ? t('closedDay') : <bdi dir="ltr">{s.periods.map((p) => `${p.opens_at}–${p.closes_at}`).join(', ')}</bdi>}</p>
              </div>
              {canEdit && editing !== s.id && (
                <div className="flex gap-2">
                  <button type="button" className={greyButton} onClick={() => setEditing(s.id)}>{t('edit')}</button>
                  <button type="button" disabled={busy} className={redButton} onClick={() => {
                    if (window.confirm(t('confirmRemoveSpecialDay'))) run(async () => { await removeSpecialDay(supabase, s.id); onChanged() })
                  }}>{t('removeIt')}</button>
                </div>
              )}
            </div>
            {editing === s.id && <SpecialDayForm supabase={supabase} branchId={branchId} today={todayIn(timeZone)} day={s} onCancel={() => setEditing(null)} onDone={() => { setEditing(null); onChanged() }} />}
          </li>
        ))}
      </ul>
    </section>
  )
}

function SpecialDayForm({ supabase, branchId, today, day, onDone, onCancel }: {
  supabase: SupabaseClient; branchId: string; today: string; day?: SpecialDay; onDone: () => void; onCancel: () => void
}) {
  const { t } = useLanguage()
  const [nameEn, setNameEn] = useState(day?.name_en ?? '')
  const [nameAr, setNameAr] = useState(day?.name_ar ?? '')
  const [startsOn, setStartsOn] = useState(day?.starts_on ?? today)
  const [endsOn, setEndsOn] = useState(day?.ends_on ?? today)
  const [isClosed, setIsClosed] = useState(day?.is_closed ?? true)
  const [periods, setPeriods] = useState<Period[]>(day?.periods.length ? day.periods : [emptyPeriod])
  const { error, setError, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    const v = { nameEn, nameAr, startsOn, endsOn, isClosed, periods }
    const problem = specialDayProblem(v)
    if (problem) return setError(problem)
    run(async () => { await saveSpecialDay(supabase, branchId, day?.id ?? null, v); onDone() })
  }
  return (
    <form onSubmit={submit} className="my-3 rounded-xl bg-slate-50 p-4">
      <ErrorLine error={error} />
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" maxLength={100} value={nameEn} onChange={(e) => setNameEn(e.target.value)} />
        <Field label={t('nameAr')} dir="rtl" maxLength={100} value={nameAr} onChange={(e) => setNameAr(e.target.value)} />
        <Field label={t('firstDay')} type="date" dir="ltr" value={startsOn}
          onChange={(e) => { setStartsOn(e.target.value); if (endsOn < e.target.value) setEndsOn(e.target.value) }} />
        <Field label={t('lastDay')} type="date" dir="ltr" min={startsOn} value={endsOn} onChange={(e) => setEndsOn(e.target.value)} />
      </div>
      <div className="mb-4"><Check label={t('closedAllDay')} checked={isClosed} onChange={setIsClosed} /></div>
      {!isClosed && (
        <div className="mb-4">
          <Periods list={periods} canEdit label={t('specialDays')} onChange={setPeriods} />
          <button type="button" className={`${greyButton} mt-2 bg-white`} onClick={() => setPeriods([...periods, emptyPeriod])}>+ {t('addPeriod')}</button>
        </div>
      )}
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}

function LastOrder({ supabase, branchId, saved, canEdit, onSaved }: { supabase: SupabaseClient; branchId: string; saved: number; canEdit: boolean; onSaved: () => void }) {
  const { t } = useLanguage()
  const [minutes, setMinutes] = useState(String(saved))
  const [done, setDone] = useState(false)
  const { error, setError, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    const n = minutes.trim() ? Number(minutes) : NaN
    if (!Number.isInteger(n) || n < 0 || n > 240) return setError('lastOrderInvalid')
    run(async () => { await saveLastOrder(supabase, branchId, n); setDone(true); onSaved() })
  }
  return (
    <section>
      <h3 className="mb-1 text-lg font-semibold">{t('lastOrder')}</h3>
      <p className="mb-3 text-sm text-slate-600">{t('lastOrderHelp')}</p>
      <form onSubmit={submit} className="max-w-xs">
        <Field label={t('minutesBeforeClosing')} type="number" dir="ltr" min={0} max={240} disabled={!canEdit} value={minutes}
          onChange={(e) => { setMinutes(e.target.value); setDone(false) }} />
        <ErrorLine error={error} />
        {done && <Message kind="success">{t('saved')}</Message>}
        {canEdit && minutes !== String(saved) && <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>}
      </form>
    </section>
  )
}
