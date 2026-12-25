// "How was your visit?" on a guest's phone. After sending, every guest gets
// the same thank-you and the same public links, whatever the stars.
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { ErrorLine, TextArea } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { giveReview, leavePhone, reviewPage, STARS, TOPICS, type Reviewer, type ReviewPage, type Topic } from './api.ts'

const ASK_EVERY_MS = 20_000

// During and after a visit: shows nothing until the bill is paid.
export function VisitReview({ supabase, phoneKey, during }: { supabase: SupabaseClient; phoneKey: string; during: boolean }) {
  const [page, setPage] = useState<ReviewPage | null>(null)
  const [justSent, setJustSent] = useState(false)
  const waiting = !page || page.state === 'soon'
  useEffect(() => {
    if (!waiting) return
    let stopped = false
    let timer: ReturnType<typeof setTimeout>
    const ask = async () => {
      if (!document.hidden) {
        try {
          const p = await reviewPage(supabase, { key: phoneKey, code: null })
          if (stopped) return
          setPage(p)
        } catch (err) { console.error(err) }
      }
      if (!stopped && during) timer = setTimeout(ask, ASK_EVERY_MS)
    }
    ask()
    return () => { stopped = true; clearTimeout(timer) }
  }, [supabase, phoneKey, during, waiting])
  // Guests who go on ordering don't need yesterday's thank-you on top.
  if (!page || page.state === 'soon' || page.state === 'late' || (page.state === 'done' && during && !justSent)) return null
  return (
    <section className="mb-4 rounded-xl bg-white p-4 text-start ring-1 ring-amber-300">
      <ReviewForm supabase={supabase} reviewer={{ key: phoneKey, code: null }} page={page} onChange={(p) => { setJustSent(true); setPage(p) }} />
    </section>
  )
}

export function ReviewForm({ supabase, reviewer, page, onChange }: { supabase: SupabaseClient; reviewer: Reviewer; page: ReviewPage; onChange: (p: ReviewPage) => void }) {
  const { t, language } = useLanguage()
  const [stars, setStars] = useState(0)
  const [topics, setTopics] = useState<Topic[]>([])
  const [comment, setComment] = useState('')
  const { error, busy, run } = useAction()
  if (page.state === 'done') return <Thanks supabase={supabase} reviewer={reviewer} page={page} onChange={onChange} />
  return (
    <form onSubmit={(e) => { e.preventDefault(); run(async () => onChange(await giveReview(supabase, reviewer, { stars, topics, comment, language }))) }}>
      <fieldset>
        <legend className="text-lg font-semibold">{t('reviewAsk')}</legend>
        <div className="my-2 flex justify-center gap-1">
          {STARS.map((n) => (
            <label key={n} className="cursor-pointer rounded-lg p-1 has-focus-visible:ring-2 has-focus-visible:ring-emerald-600">
              <input type="radio" name="stars" value={n} checked={stars === n} onChange={() => setStars(n)} className="sr-only" aria-label={t(`stars_${n}`)} />
              <Star on={n <= stars} className="h-11 w-11" />
            </label>
          ))}
        </div>
      </fieldset>
      {stars > 0 && (
        <>
          <p className="mb-3 text-center font-medium">{t(`stars_${stars as 1}`)}</p>
          <fieldset className="mb-4">
            <legend className="mb-2 text-sm font-medium text-slate-700">{t('reviewTopics')}</legend>
            <div className="flex flex-wrap gap-2">
              {TOPICS.map((x) => {
                const on = topics.includes(x)
                return (
                  <button key={x} type="button" aria-pressed={on} onClick={() => setTopics(on ? topics.filter((y) => y !== x) : [...topics, x])}
                    className={`min-h-11 rounded-full px-4 font-medium ring-1 ${on ? 'bg-emerald-700 text-white ring-emerald-700' : 'bg-white text-slate-700 ring-slate-300'}`}>{t(`topic_${x}`)}</button>
                )
              })}
            </div>
          </fieldset>
          <TextArea label={t('reviewComment')} rows={3} maxLength={1000} value={comment} onChange={(e) => setComment(e.target.value)} />
          <p className="mb-3 text-sm text-slate-600">{t('reviewWhoSees')}</p>
          <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('reviewSend')}</Button>
          <ErrorLine error={error} />
        </>
      )}
    </form>
  )
}

function Thanks({ supabase, reviewer, page, onChange }: { supabase: SupabaseClient; reviewer: Reviewer; page: ReviewPage; onChange: (p: ReviewPage) => void }) {
  const { t } = useLanguage()
  const [phone, setPhone] = useState('')
  const { error, busy, run } = useAction()
  return (
    <div>
      <h2 className="text-lg font-semibold" role="status">{t('reviewThanks')}</h2>
      {page.links.length > 0 && (
        <>
          <p className="mb-2 text-slate-600">{t('reviewPublic')}</p>
          <ul className="mb-2 flex flex-col gap-2">
            {page.links.map((l) => (
              <li key={l.url}><a href={l.url} target="_blank" rel="noopener noreferrer"
                className="flex min-h-11 items-center justify-center rounded-lg px-4 font-semibold text-emerald-800 ring-1 ring-emerald-600"><bdi>{l.name}</bdi></a></li>
            ))}
          </ul>
        </>
      )}
      {page.call === 'asked' && <Message kind="success">{t('reviewCallAsked')}</Message>}
      {page.call === 'offered' && (
        <form className="mt-4 border-t border-slate-200 pt-4" onSubmit={(e) => { e.preventDefault(); run(async () => onChange(await leavePhone(supabase, reviewer, phone))) }}>
          <h3 className="font-semibold">{t('reviewCallTitle')}</h3>
          <p className="mb-3 text-sm text-slate-600">{t('reviewCallHelp')}</p>
          <Field label={t('reviewCallPhone')} type="tel" dir="ltr" autoComplete="tel" required maxLength={40} value={phone} onChange={(e) => setPhone(e.target.value)} />
          <Button type="submit" variant="secondary" busy={busy}>{t('reviewCallSend')}</Button>
          <ErrorLine error={error} />
        </form>
      )}
    </div>
  )
}

export function Star({ on, className }: { on: boolean; className?: string }) {
  return (
    <svg viewBox="0 0 24 24" aria-hidden="true" className={`${on ? 'fill-amber-400 stroke-amber-600' : 'fill-white stroke-slate-400'} ${className ?? ''}`} strokeWidth="1.3" strokeLinejoin="round">
      <path d="M12 2.8l2.8 5.9 6.4.8-4.7 4.4 1.2 6.4L12 17.2l-5.7 3.1 1.2-6.4L2.8 9.5l6.4-.8z" />
    </svg>
  )
}
