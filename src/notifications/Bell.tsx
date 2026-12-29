// The bell at the top of the page: what needs this person's attention, and
// which emails they want.
import { useEffect, useRef, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { formatTime } from '../billing/view.ts'
import { greyButton } from '../org/view.ts'
import { loadBell, markRead, notificationText, placeText, type Notification } from './api.ts'
import type { BellState } from './useBell.ts'
import { EmailSettingsForm } from './EmailSettingsForm.tsx'

export function Bell({ supabase, state, onOpen }: { supabase: SupabaseClient; state: BellState; onOpen: (n: Notification) => void }) {
  const { t, language } = useLanguage()
  const { bell, older, setOlder, refresh } = state
  const [shown, setShown] = useState<'list' | 'settings' | null>(null)
  const box = useRef<HTMLDivElement>(null)
  const { error, busy, run } = useAction()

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
        className="relative flex h-11 w-11 items-center justify-center rounded-full text-white hover:bg-brand-800 lg:text-ink-700 lg:hover:bg-ink-100">
        <svg viewBox="0 0 24 24" className="h-6 w-6" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
          <path d="M6 9a6 6 0 1 1 12 0c0 5 2 6 2 7H4c0-1 2-2 2-7ZM10 20a2 2 0 0 0 4 0" />
        </svg>
        {unread > 0 && <span className="absolute end-0 top-0 min-w-5 rounded-full bg-red-700 px-1 text-center text-xs leading-5 font-bold text-white">{unread > 99 ? '99+' : unread}</span>}
      </button>
      {shown && (
        <section aria-label={t('bell')} className="absolute inset-x-3 top-15 z-30 max-h-[75vh] overflow-y-auto rounded-2xl bg-white p-4 text-start text-ink-800 shadow-xl ring-1 ring-ink-200 sm:start-auto sm:w-96 lg:end-8 lg:top-20">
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
              {!bell && <p className="text-ink-500">{t('loading')}</p>}
              {bell && items.length === 0 && <p className="py-4 text-ink-600">{t('bellEmpty')}</p>}
              <ul>
                {items.map((n) => (
                  <li key={n.id} className="border-t border-ink-100">
                    <button type="button" onClick={() => open(n)} className="block w-full rounded-lg px-2 py-3 text-start hover:bg-ink-50">
                      <span className={`block ${n.is_read ? '' : 'font-semibold'}`}>
                        {!n.is_read && <span className="me-2 rounded-full bg-brand-100 px-2 py-0.5 text-xs font-semibold text-brand-800">{t('bellNew')}</span>}
                        {notificationText(n, t, language)}</span>
                      <span className="block text-sm text-ink-600"><bdi>{placeText(n.place, language)}</bdi> · <bdi>{formatTime(n.created_at, language)}</bdi></span>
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
