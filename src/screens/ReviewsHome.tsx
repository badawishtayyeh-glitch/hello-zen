// "Reviews" tab for managers: what guests said, the cases of low ratings, and
// a brand's review settings. Nobody can change or hide a review.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Message } from '../components/ui.tsx'
import { pickName, type Workplace } from '../auth/workplaces.ts'
import type { Org } from '../org/api.ts'
import { greenButton, greyButton } from '../org/view.ts'
import { ErrorLine, Pills, Select, TextArea } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { formatTime } from '../billing/view.ts'
import { names } from '../orders/api.ts'
import { addCaseNote, closeCase, loadReviews, STARS, takeCase, type Review, type ReviewCase, type ReviewList, type Someone } from '../reviews/api.ts'
import { Star } from '../reviews/ReviewForm.tsx'
import { ReviewSettings } from './ReviewSettings.tsx'

type Part = 'cases' | 'all' | 'settings'

export function ReviewsHome({ supabase, customerId, org, workplace, myUserId }: {
  supabase: SupabaseClient; customerId: string; org: Org; workplace: Workplace; myUserId: string
}) {
  const { t, language } = useLanguage()
  const [branchId, setBranchId] = useState('')   // empty = all branches
  const [part, setPart] = useState<Part>('cases')
  const [openCases, setOpenCases] = useState(0)
  return (
    <div>
      <Pills value={part} onChange={setPart} options={[
        ['cases', openCases ? `${t('reviewCases')} (${openCases})` : t('reviewCases')], ['all', t('reviewsAll')],
        ...(workplace.branchId ? [] : [['settings', t('reviewSettings')] as [Part, string]]),
      ]} />
      {part === 'settings' ? <ReviewSettings supabase={supabase} org={org} /> : (
        <>
          {org.branches.length > 1 && (
            <Select label={t('branch')} value={branchId} onChange={(e) => setBranchId(e.target.value)}>
              <option value="">{t('reviewsEverywhere')}</option>
              {org.branches.map((b) => <option key={b.id} value={b.id}>{[org.brands.length > 1 && pickName(names(org.brands.find((x) => x.id === b.brand_id)!), language), pickName(names(b), language)].filter(Boolean).join(' · ')}</option>)}
            </Select>
          )}
          <List key={`${part}${branchId}`} supabase={supabase} customerId={customerId} branchId={branchId || null} onlyCases={part === 'cases'} org={org} myUserId={myUserId} onCases={setOpenCases} />
        </>
      )}
    </div>
  )
}

function List({ supabase, customerId, branchId, onlyCases, org, myUserId, onCases }: {
  supabase: SupabaseClient; customerId: string; branchId: string | null; onlyCases: boolean; org: Org; myUserId: string; onCases: (n: number) => void
}) {
  const { t, language } = useLanguage()
  const [data, setData] = useState<ReviewList | null>(null)
  const { error, setError, busy, run } = useAction()
  const load = useCallback((after: string | null) => loadReviews(supabase, customerId, branchId, onlyCases, after), [supabase, customerId, branchId, onlyCases])
  const show = useCallback((d: ReviewList) => { setData(d); onCases(d.open_cases) }, [onCases])
  useEffect(() => {
    let cancelled = false
    load(null).then((d) => { if (!cancelled) show(d) }).catch((err) => { console.error(err); if (!cancelled) setError('somethingWentWrong') })
    return () => { cancelled = true }
  }, [load, show, setError])
  if (!data) return error ? <ErrorLine error={error} /> : <p className="text-slate-500">{t('loading')}</p>
  // After work on a case the list starts from the top again.
  const refresh = async () => show(await load(null))
  return (
    <>
      {!onlyCases && data.count > 0 && <Summary data={data} />}
      {!data.reviews.length && <p className="rounded-xl bg-slate-50 p-6 text-center text-slate-600">{t(onlyCases ? 'reviewNoCases' : 'reviewNone')}</p>}
      <ul className="flex flex-col gap-3">
        {data.reviews.map((r) => (
          <li key={r.id} className={`rounded-xl p-4 ring-1 ${r.case?.is_late ? 'ring-red-300' : 'ring-slate-200'}`}>
            <div className="flex flex-wrap items-center justify-between gap-2">
              <Stars n={r.stars} />
              <time className="text-sm text-slate-500" dateTime={r.created_at}>{formatTime(r.created_at, language)}</time>
            </div>
            <p className="mt-1 text-sm text-slate-600">
              {[org.branches.length > 1 && pickName(names(org.branches.find((b) => b.id === r.branch_id) ?? { name_en: null, name_ar: null }), language),
                r.bill_no !== null && t('billN').replace('{n}', String(r.bill_no)), r.from_receipt && t('reviewFromReceipt')].filter(Boolean).join(' · ')}
            </p>
            {r.topics.length > 0 && <p className="mt-2 flex flex-wrap gap-1">{r.topics.map((x) => <span key={x} className="rounded-full bg-slate-100 px-2 py-0.5 text-sm">{t(`topic_${x}`)}</span>)}</p>}
            {r.comment && <p dir="auto" className="mt-2 whitespace-pre-line break-words">{r.comment}</p>}
            {r.case && <CasePart supabase={supabase} review={r} c={r.case} myUserId={myUserId} refresh={refresh} />}
          </li>
        ))}
      </ul>
      {data.more && (
        <div className="mt-4 text-center">
          <button type="button" className={greyButton} disabled={busy} onClick={() => run(async () => {
            const next = await load(data.reviews.at(-1)!.id)
            show({ ...next, reviews: [...data.reviews, ...next.reviews] })
          })}>{t(onlyCases ? 'reviewMoreCases' : 'loadMore')}</button>
        </div>
      )}
      <ErrorLine error={error} />
    </>
  )
}

function Stars({ n }: { n: number }) {
  const { t } = useLanguage()
  return <span role="img" aria-label={t(`stars_${n as 1}`)} className="flex">{STARS.map((x) => <Star key={x} on={x <= n} className="h-6 w-6" />)}</span>
}

function Summary({ data }: { data: ReviewList }) {
  const { t } = useLanguage()
  return (
    <section className="mb-4 flex flex-wrap items-center gap-x-8 gap-y-3 rounded-xl bg-slate-50 p-4" aria-label={t('review30Days')}>
      <div>
        <p className="text-3xl font-bold">{Number(data.average).toFixed(1)}</p>
        <p className="text-sm text-slate-600">{t('reviewCount').replace('{n}', String(data.count))}</p>
        <p className="text-sm text-slate-600">{t('review30Days')}</p>
      </div>
      <dl className="min-w-48 flex-1 text-sm">
        {[...STARS].reverse().map((n) => (
          <div key={n} className="flex items-center gap-2">
            <dt className="flex w-9 shrink-0 items-center gap-1">{n}<Star on className="h-4 w-4" /></dt>
            <dd className="flex flex-1 items-center gap-2">
              <span className="h-2.5 flex-1 overflow-hidden rounded-full bg-slate-200"><span className="block h-full rounded-full bg-amber-400" style={{ width: `${data.by_stars[n] / data.count * 100}%` }} /></span>
              <span className="w-8 text-end">{data.by_stars[n]}</span>
            </dd>
          </div>
        ))}
      </dl>
    </section>
  )
}

function CasePart({ supabase, review, c, myUserId, refresh }: { supabase: SupabaseClient; review: Review; c: ReviewCase; myUserId: string; refresh: () => Promise<void> }) {
  const { t, language } = useLanguage()
  const [writing, setWriting] = useState<'note' | 'close' | null>(null)
  const [text, setText] = useState('')
  const { error, busy, run } = useAction()
  const name = (p: Someone | null) => (p && (pickName(names(p), language) || p.email)) || t('auditSomeone')
  // After an error too: someone else may have been faster.
  const act = (fn: () => Promise<void>) => run(async () => { try { await fn(); setWriting(null); setText('') } finally { await refresh() } })
  const style = { open: 'bg-amber-100 text-amber-900', taken: 'bg-sky-100 text-sky-900', closed: 'bg-emerald-100 text-emerald-900' }[c.status]
  return (
    <section className="mt-3 border-t border-slate-200 pt-3" aria-label={t('reviewCase')}>
      <p className="flex flex-wrap items-center gap-2">
        <span className={`rounded-full px-2 py-0.5 text-sm font-medium ${style}`}>{t(`case_${c.status}`)}</span>
        {c.status === 'taken' && <span className="text-sm text-slate-600"><bdi>{name(c.taken_by)}</bdi></span>}
        {c.status === 'closed' && <span className="text-sm text-slate-600"><bdi>{name(c.closed_by)}</bdi> · {formatTime(c.closed_at!, language)}</span>}
        {c.is_late && <span className="text-sm font-semibold text-red-700">{t('caseLate')}</span>}
      </p>
      {c.phone && <p className="mt-2">{t('caseWantsCall')} <a href={`tel:${c.phone}`} dir="ltr" className="font-semibold text-emerald-700 underline">{c.phone}</a></p>}
      {c.call_asked && !c.phone && c.status !== 'closed' && <p className="mt-2">{t('caseWantsCallHidden')}</p>}
      {c.notes.length > 0 && (
        <ul className="mt-2 flex flex-col gap-2">
          {c.notes.map((n) => (
            <li key={n.id} className="rounded-lg bg-slate-50 p-2 text-sm">
              {n.is_outcome && <span className="font-semibold">{t('caseOutcome')} </span>}
              <span dir="auto" className="whitespace-pre-line break-words">{n.note}</span>
              <span className="block text-slate-500"><bdi>{name(n.by)}</bdi> · {formatTime(n.created_at, language)}</span>
            </li>
          ))}
        </ul>
      )}
      {c.can_work && c.status !== 'closed' && !writing && (
        <div className="mt-3 flex flex-wrap gap-2">
          {c.taken_by?.id !== myUserId && <button type="button" disabled={busy} className={`${greenButton} min-h-10`} onClick={() => act(() => takeCase(supabase, c.id))}>{t(c.status === 'open' ? 'caseTake' : 'caseTakeOver')}</button>}
          <button type="button" disabled={busy} className={`${greyButton} min-h-10`} onClick={() => setWriting('note')}>{t('caseAddNote')}</button>
          <button type="button" disabled={busy} className={`${greyButton} min-h-10`} onClick={() => setWriting('close')}>{t('caseClose')}</button>
        </div>
      )}
      {writing && c.status !== 'closed' && (
        <form className="mt-3" onSubmit={(e) => { e.preventDefault(); act(() => (writing === 'close' ? closeCase : addCaseNote)(supabase, c.id, text)) }}>
          <TextArea key={writing} id={`note-${review.id}`} label={t(writing === 'close' ? 'caseWhatDone' : 'caseNote')} rows={3} required maxLength={1000} autoFocus value={text} onChange={(e) => setText(e.target.value)} />
          {writing === 'close' && <Message kind="info">{t('caseCloseHelp')}</Message>}
          <div className="flex gap-2">
            <Button type="submit" busy={busy} busyLabel={t('saving')}>{t(writing === 'close' ? 'caseClose' : 'save')}</Button>
            <Button type="button" variant="secondary" onClick={() => setWriting(null)}>{t('cancel')}</Button>
          </div>
        </form>
      )}
      <ErrorLine error={error} />
    </section>
  )
}
