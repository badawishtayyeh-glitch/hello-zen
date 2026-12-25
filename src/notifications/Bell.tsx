// The bell at the top of the page: what needs this person's attention, and
// which emails they want.
import { useCallback, useEffect, useRef, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { formatTime } from '../billing/view.ts'
import { greyButton } from '../org/view.ts'
import { loadBell, markRead, notificationText, placeText, type Bell as BellData, type Notification } from './api.ts'
import { EmailSettingsForm } from './EmailSettingsForm.tsx'

const EVERY_MS = 60_000

export function Bell({ supabase, onOpen }: { supabase: SupabaseClient; onOpen: (n: Notification) => void }) {
  const { t, language } = useLanguage()
  const [bell, setBell] = useState<BellData | null>(null)
  const [older, setOlder] = useState<BellData | null>(null)   // pages after the first
  const [shown, setShown] = useState<'list' | 'settings' | null>(null)
  const box = useRef<HTMLDivElement>(null)
  const { error, busy, run } = useAction()

  const refresh = useCallback(async () => setBell(await loadBell(supabase)), [supabase])
  useEffect(() => {
    // The bell must never disturb the work: without an answer it keeps quiet.
    const ask = () => { if (!document.hidden) refresh().catch((err) => console.error(err)) }
    ask()
    const timer = setInterval(ask, EVERY_MS)
    document.addEventListener('visibilitychange', ask)
    return () => { clearInterval(timer); document.removeEventListener('visibilitychange', ask) }
  }, [refresh])

  const isOpen = shown !== null
  useEffect(() => {
    if (!isOpen) return
    const outside = (e: PointerEvent) => { if (!box.current?.contains(e.target as Node)) setShown(null) }
    const escape = (e: KeyboardEvent) => { if (e.key === 'Escape') setShown(null) }
    document.addEventListener('pointerdown', outside)
    document.addEventListener('keydown', escape)
    return () => { document.removeEventListener('pointerdown', outside); document.removeEventListener('keydown', escape) }
  }, [isOpen])

  const unread = bell?.unread ?? 0
  // A new one moves the last of the first page onto the older pages.
  const first = new Set(bell?.items.map((n) => n.id))
  const items = [...(bell?.items ?? []), ...(older?.items ?? []).filter((n) => !first.has(n.id))]
  const more = (older ?? bell)?.more
  const readAll = async () => {
    await markRead(supabase, null)
    setOlder(null)
    await refresh()
  }
  const open = (n: Notification) => run(async () => {
    setShown(null)
    onOpen(n)
    if (n.is_read) return
    await markRead(supabase, [n.id])
    setOlder(null)
    await refresh()
  })

  return (
    <div ref={box}>
      <button type="button" aria-expanded={isOpen} aria-label={unread ? t('bellN').replace('{n}', String(unread)) : t('bell')} onClick={() => setShown(shown ? null : 'list')}
        className="relative flex h-9 w-9 items-center justify-center rounded-full text-slate-700 hover:bg-slate-100">
        <svg viewBox="0 0 24 24" className="h-6 w-6" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
          <path d="M6 9a6 6 0 1 1 12 0c0 5 2 6 2 7H4c0-1 2-2 2-7ZM10 20a2 2 0 0 0 4 0" />
        </svg>
        {unread > 0 && <span className="absolute -end-1 -top-1 min-w-5 rounded-full bg-red-700 px-1 text-center text-xs leading-5 font-bold text-white">{unread > 99 ? '99+' : unread}</span>}
      </button>
      {shown && (
        <section aria-label={t('bell')} className="absolute inset-x-3 top-16 z-20 max-h-[80vh] overflow-y-auto rounded-2xl bg-white p-4 text-start shadow-xl ring-1 ring-slate-200 sm:start-auto sm:w-96">
          <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
            <h2 className="text-lg font-bold">{t(shown === 'list' ? 'bell' : 'bellSettings')}</h2>
            <div className="flex gap-2">
              {shown === 'list' && unread > 0 && <button type="button" disabled={busy} className={greyButton} onClick={() => run(readAll)}>{t('bellReadAll')}</button>}
              <button type="button" className={greyButton} onClick={() => setShown(shown === 'list' ? 'settings' : 'list')}>{t(shown === 'list' ? 'bellSettings' : 'bellBack')}</button>
            </div>
          </div>
          <ErrorLine error={error} />
          {shown === 'settings' ? <EmailSettingsForm supabase={supabase} /> : (
            <>
              {!bell && <p className="text-slate-500">{t('loading')}</p>}
              {bell && items.length === 0 && <p className="py-4 text-slate-600">{t('bellEmpty')}</p>}
              <ul>
                {items.map((n) => (
                  <li key={n.id} className="border-t border-slate-100">
                    <button type="button" onClick={() => open(n)} className="block w-full rounded-lg px-2 py-3 text-start hover:bg-slate-50">
                      <span className={`block ${n.is_read ? '' : 'font-semibold'}`}>
                        {!n.is_read && <span className="me-2 rounded-full bg-emerald-100 px-2 py-0.5 text-xs font-semibold text-emerald-800">{t('bellNew')}</span>}
                        {notificationText(n, t, language)}</span>
                      <span className="block text-sm text-slate-600"><bdi>{placeText(n.place, language)}</bdi> · <bdi>{formatTime(n.created_at, language)}</bdi></span>
                    </button>
                  </li>
                ))}
              </ul>
              {more && (
                <button type="button" disabled={busy} className={`${greyButton} mt-2`} onClick={() => run(async () => {
                  const next = await loadBell(supabase, items.at(-1)!.created_at)
                  setOlder({ ...next, items: [...(older?.items ?? []), ...next.items] })
                })}>{t('bellMore')}</button>
              )}
            </>
          )}
        </section>
      )}
    </div>
  )
}
