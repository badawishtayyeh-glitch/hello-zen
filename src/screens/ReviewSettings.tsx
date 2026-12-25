// A brand's review settings: which stars open a case, each branch's public
// review pages, and who does the review work.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import type { Org } from '../org/api.ts'
import { greenButton, redButton } from '../org/view.ts'
import { BrandPicker, ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { names } from '../orders/api.ts'
import {
  addReviewLink, handOverReviews, loadReviewSetup, removeReviewLink, saveCaseStars, takeBackReviews, type ReviewSetup, type Someone,
} from '../reviews/api.ts'

const LINKS_MAX = 3

export function ReviewSettings({ supabase, org }: { supabase: SupabaseClient; org: Org }) {
  const { t } = useLanguage()
  const [brandId, setBrandId] = useState(org.brands[0]?.id ?? '')
  if (!brandId) return <Message kind="info">{t('noBranchesAnywhere')}</Message>
  return (
    <>
      <BrandPicker brands={org.brands} value={brandId} onChange={setBrandId} />
      <BrandSettings key={brandId} supabase={supabase} brandId={brandId} org={org} />
    </>
  )
}

function BrandSettings({ supabase, brandId, org }: { supabase: SupabaseClient; brandId: string; org: Org }) {
  const { t, language } = useLanguage()
  const [data, setData] = useState<ReviewSetup | null>(null)
  const { error, setError, busy, run } = useAction()
  const refresh = useCallback(async () => setData(await loadReviewSetup(supabase, brandId)), [supabase, brandId])
  useEffect(() => {
    let cancelled = false
    loadReviewSetup(supabase, brandId).then((d) => { if (!cancelled) setData(d) })
      .catch((err) => { console.error(err); if (!cancelled) setError('somethingWentWrong') })
    return () => { cancelled = true }
  }, [supabase, brandId, setError])
  if (!data) return error ? <ErrorLine error={error} /> : <p className="text-slate-500">{t('loading')}</p>
  const act = (fn: () => Promise<void>) => run(async () => { try { await fn() } finally { await refresh() } })
  const person = (p: Someone) => pickName(names(p), language) || p.email || ''
  const lastDay = (iso: string) => new Intl.DateTimeFormat(language === 'ar' ? 'ar-JO-u-nu-latn' : 'en-GB', { dateStyle: 'medium' }).format(new Date(iso))
  return (
    <div className="flex flex-col gap-6">
      {!data.can_edit && <p className="text-sm text-slate-500">{t('viewOnlySetup')}</p>}
      <ErrorLine error={error} />
      <section>
        <Select label={t('reviewCaseStars')} value={String(data.case_up_to_stars)} disabled={!data.can_edit || busy}
          onChange={(e) => { const n = Number(e.target.value); act(() => saveCaseStars(supabase, brandId, n)) }}>
          <option value="2">{t('reviewCaseStars2')}</option>
          <option value="3">{t('reviewCaseStars3')}</option>
        </Select>
      </section>
      <section>
        <h3 className="font-semibold">{t('reviewLinks')}</h3>
        <p className="mb-3 text-sm text-slate-600">{t('reviewLinksHelp')}</p>
        <ul className="flex flex-col gap-3">
          {org.branches.filter((b) => b.brand_id === brandId).map((b) => {
            const links = data.links.filter((l) => l.branch_id === b.id)
            const branch = pickName(names(b), language)
            return (
              <li key={b.id} className="rounded-xl p-3 ring-1 ring-slate-200">
                <h4 className="font-medium">{branch}</h4>
                <ul>
                  {links.map((l) => (
                    <li key={l.id} className="flex items-center justify-between gap-2 py-1">
                      <span className="min-w-0"><bdi className="font-medium">{l.name}</bdi> <a href={l.url} target="_blank" rel="noopener noreferrer" dir="ltr" className="block truncate text-sm text-emerald-700 underline">{l.url}</a></span>
                      {data.can_edit && <button type="button" disabled={busy} className={redButton} aria-label={`${t('removeIt')} ${l.name}`} onClick={() => act(() => removeReviewLink(supabase, l.id))}>{t('removeIt')}</button>}
                    </li>
                  ))}
                </ul>
                {!links.length && <p className="text-sm text-slate-500">{t('reviewNoLinks')}</p>}
                {data.can_edit && links.length < LINKS_MAX && <AddLink onAdd={async (name, url) => { await addReviewLink(supabase, b.id, name, url); await refresh() }} branch={branch} />}
              </li>
            )
          })}
        </ul>
      </section>
      {(data.can_hand_over || data.handovers.length > 0) && (
        <section>
          <h3 className="font-semibold">{t('handover')}</h3>
          <p className="mb-3 text-sm text-slate-600">{t('handoverHelp')}</p>
          <ul>
            {data.handovers.map((h) => (
              <li key={h.id} className="mb-2 flex items-center justify-between gap-2 rounded-xl p-3 ring-1 ring-slate-200">
                <span><bdi className="font-medium">{person(h.to)}</bdi><span className="block text-sm text-slate-600">{h.ends_at ? t('handoverUntil').replace('{date}', lastDay(h.ends_at)) : t('handoverOpen')}</span></span>
                {data.can_hand_over && <button type="button" disabled={busy} className={redButton} onClick={() => act(() => takeBackReviews(supabase, h.id))}>{t('handoverTakeBack')}</button>}
              </li>
            ))}
          </ul>
          {data.can_hand_over && <HandOver key={data.handovers.length} people={data.brand_managers.filter((p) => !data.handovers.some((h) => h.to.id === p.id))} name={person}
            onGive={async (id, day) => { await handOverReviews(supabase, brandId, id, day); await refresh() }} />}
        </section>
      )}
    </div>
  )
}

function AddLink({ branch, onAdd }: { branch: string; onAdd: (name: string, url: string) => Promise<void> }) {
  const { t } = useLanguage()
  const [open, setOpen] = useState(false)
  const [name, setName] = useState('Google')
  const [url, setUrl] = useState('')
  const { error, busy, run } = useAction()
  if (!open) return <button type="button" className={`${greenButton} mt-2`} aria-label={`${t('reviewAddLink')} ${branch}`} onClick={() => setOpen(true)}>{t('reviewAddLink')}</button>
  return (
    <form className="mt-2" onSubmit={(e) => { e.preventDefault(); run(async () => { await onAdd(name, url); setOpen(false); setUrl('') }) }}>
      <Field label={t('reviewLinkName')} value={name} required maxLength={40} onChange={(e) => setName(e.target.value)} />
      <Field label={t('reviewLinkUrl')} type="url" dir="ltr" placeholder="https://" value={url} required maxLength={500} onChange={(e) => setUrl(e.target.value)} />
      <div className="flex gap-2">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={() => setOpen(false)}>{t('cancel')}</Button>
      </div>
      <ErrorLine error={error} />
    </form>
  )
}

function HandOver({ people, name, onGive }: { people: Someone[]; name: (p: Someone) => string; onGive: (userId: string, lastDay: string) => Promise<void> }) {
  const { t } = useLanguage()
  const [userId, setUserId] = useState('')
  const [day, setDay] = useState('')
  const { error, busy, run } = useAction()
  if (!people.length) return <p className="text-sm text-slate-500">{t('handoverNobody')}</p>
  return (
    <form className="rounded-xl bg-slate-50 p-3" onSubmit={(e) => { e.preventDefault(); run(() => onGive(userId, day)) }}>
      <Select label={t('handoverTo')} value={userId} required onChange={(e) => setUserId(e.target.value)}>
        <option value="">{t('chooseOne')}</option>
        {people.map((p) => <option key={p.id} value={p.id}>{name(p)}</option>)}
      </Select>
      <Field label={t('handoverLastDay')} type="date" value={day} onChange={(e) => setDay(e.target.value)} />
      <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('handoverGive')}</Button>
      <ErrorLine error={error} />
    </form>
  )
}
