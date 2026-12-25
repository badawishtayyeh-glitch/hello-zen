// The Pager on a guest's phone: which number to show, when it is paid, and a
// clear sign with a sound when it is ready.
import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { pagerState } from '../orders/api.ts'
import { useLive } from '../orders/useLive.ts'
import { guestOnline, isOpenTry } from '../billing/online.ts'
import { useAlertOnNew, useSound } from '../orders/sound.ts'
import { SoundPicker } from '../orders/ui.tsx'
import { guestFollow, type GuestOrder } from './api.ts'
import { GuestItemRow } from './GuestItemRow.tsx'
import { OnlineStatus } from './OnlineStatus.tsx'
import { usePayOnline } from './usePayOnline.ts'

// Shown above both the menu and the orders.
export function PagerAlert({ orders, eachItem }: { orders: GuestOrder[]; eachItem: boolean }) {
  const { t } = useLanguage()
  const { sound, choose, silenced } = useSound()
  const ready = orders.filter((o) => pagerState(o.items) === 'ready')
  const waiting = orders.some((o) => ['unpaid', 'preparing'].includes(pagerState(o.items)))
  // Once, when everything is ready; or for each item, if the counter wants that.
  useAlertOnNew(useMemo(() => orders.flatMap((o) => eachItem
    ? o.items.filter((i) => i.status === 'ready').map((i) => i.item_id)
    : pagerState(o.items) === 'ready' ? [String(o.order_no)] : []), [orders, eachItem]), sound, true)
  useScreenOn(waiting)
  const title = ready.length ? t('guestReadyN').replace('{n}', ready.map((o) => o.order_no).join(', ')) : ''
  useEffect(() => {
    if (!title) return
    const before = document.title
    document.title = `✓ ${title}`
    return () => { document.title = before }
  }, [title])
  return (
    <>
      {title && <p role="alert" className="mb-3 rounded-xl bg-emerald-700 p-4 text-center text-xl font-bold text-white">{title}</p>}
      {waiting && (
        <div className="mb-3 rounded-lg bg-white p-3 text-sm ring-1 ring-slate-200">
          <p className="mb-2">{t('guestKeepOpen')}</p>
          <SoundPicker sound={sound} silenced={silenced} onChange={choose} />
        </div>
      )}
    </>
  )
}

// Asks the phone not to switch its screen off while food is on its way.
// Not every phone can, and it may refuse (low battery).
function useScreenOn(wanted: boolean) {
  useEffect(() => {
    if (!wanted || !('wakeLock' in navigator)) return
    let lock: WakeLockSentinel | null = null
    let stopped = false
    const ask = async () => {
      if (document.hidden) return
      try {
        const l = await navigator.wakeLock.request('screen')
        if (stopped) l.release(); else lock = l
      } catch { /* refused: the page still works */ }
    }
    ask()
    document.addEventListener('visibilitychange', ask)   // the phone drops it whenever the page is hidden
    return () => { stopped = true; document.removeEventListener('visibilitychange', ask); lock?.release() }
  }, [wanted])
}

export function CounterOrdersView({ supabase, phoneKey, orders, refresh }: {
  supabase: SupabaseClient; phoneKey: string; orders: GuestOrder[]; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const load = useCallback(() => guestOnline(supabase, phoneKey), [supabase, phoneKey])
  const { data: online, refresh: refreshOnline } = useLive(load, false)
  const refreshBoth = useCallback(async () => { await Promise.all([refresh(), refreshOnline()]) }, [refresh, refreshOnline])
  const newest = [...orders].reverse()
  return (
    <>
      <OnlineStatus supabase={supabase} phoneKey={phoneKey} last={online?.last ?? null} refresh={refreshBoth} />
      {!orders.length && <p className="mb-4 rounded-xl bg-white p-6 text-center text-slate-600 ring-1 ring-slate-200">{t('guestNoOrdersCounter')}</p>}
      <ul className="flex flex-col gap-4">
        {newest.map((o) => {
          const state = pagerState(o.items)
          const some = state === 'preparing' && o.items.some((i) => i.status === 'ready')
          const amount = formatMoney(o.total, o.currency)
          const text = state === 'unpaid' ? t('guestPayNow').replace('{amount}', amount) : some ? t('guestSomeReady')
            : t(({ preparing: 'guestPreparing', ready: 'guestReady', collected: 'guestCollected', cancelled: 'guestAllCancelled' } as const)[state])
          const style = state === 'unpaid' ? 'bg-amber-100 text-amber-950' : state === 'ready' ? 'bg-emerald-700 text-white' : 'bg-slate-100 text-slate-800'
          return (
            <li key={o.order_no} className="overflow-hidden rounded-xl bg-white ring-1 ring-slate-200">
              <div className={`p-4 text-center ${style}`}>
                <p className="text-sm font-medium">{t('guestOrderNumber')}</p>
                <p className="text-5xl font-bold">{o.order_no}</p>
                <p className="mt-2 font-semibold">{text}</p>
                {o.guest_name && <p className="text-sm"><bdi>{o.guest_name}</bdi></p>}
              </div>
              <ul className="divide-y divide-slate-100">
                {o.items.map((i) => <GuestItemRow key={i.item_id} supabase={supabase} phoneKey={phoneKey} item={i} currency={o.currency} atCounter refresh={refresh} />)}
              </ul>
              {state !== 'cancelled' && <p className="border-t border-slate-100 p-3 text-end text-sm">{t('guestAmount')} <strong>{amount}</strong></p>}
              {state === 'unpaid' && online?.offered && !isOpenTry(online.last) && <PayOrder supabase={supabase} phoneKey={phoneKey} order={o} practice={online.practice} refresh={refreshBoth} />}
            </li>
          )
        })}
      </ul>
      {orders.length > 0 && <p className="mt-4 text-center text-sm text-slate-500">{t('guestCancelHelpCounter')}</p>}
      <FollowForm supabase={supabase} phoneKey={phoneKey} refresh={refresh} />
    </>
  )
}

// An order at a counter is always paid whole.
function PayOrder({ supabase, phoneKey, order, practice, refresh }: { supabase: SupabaseClient; phoneKey: string; order: GuestOrder; practice: boolean; refresh: () => Promise<void> }) {
  const { t } = useLanguage()
  const pay = usePayOnline(supabase, phoneKey, refresh)
  const total = Number(order.total)
  return (
    <div className="p-3">
      {practice && <p className="mb-2 text-sm font-medium text-violet-800">{t('onlinePracticeNote')}</p>}
      <Button type="button" busy={pay.busy} busyLabel={t('onlineOpening')}
        onClick={() => (pay.unsure ? pay.again() : pay.submit({ orderNo: order.order_no, amount: total, tip: 0, expectedTotal: total }))}>{t(pay.unsure ? 'tryAgain' : 'guestPayOnline')}</Button>
      <ErrorLine error={pay.unsure ? 'notConnected' : pay.error} />
    </div>
  )
}

function FollowForm({ supabase, phoneKey, refresh }: { supabase: SupabaseClient; phoneKey: string; refresh: () => Promise<void> }) {
  const { t } = useLanguage()
  const [no, setNo] = useState('')
  const [code, setCode] = useState('')
  const [wrong, setWrong] = useState(false)
  const { error, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    setWrong(false)
    run(async () => {
      const found = await guestFollow(supabase, phoneKey, Number(no), code)
      setWrong(!found)
      if (found) { setNo(''); setCode(''); await refresh() }
    })
  }
  return (
    <form onSubmit={submit} className="mt-6 rounded-xl bg-white p-4 ring-1 ring-slate-200">
      <h2 className="font-semibold">{t('guestFollowTitle')}</h2>
      <p className="mb-3 text-sm text-slate-600">{t('guestFollowHelp')}</p>
      <div className="grid grid-cols-2 gap-3">
        <Field label={t('guestOrderNumber')} dir="ltr" type="number" inputMode="numeric" min={1} max={99999} required value={no} onChange={(e) => setNo(e.target.value)} />
        <Field label={t('pickupCode')} dir="ltr" autoComplete="off" autoCapitalize="characters" maxLength={6} required value={code} onChange={(e) => setCode(e.target.value.toUpperCase())} />
      </div>
      {wrong && <Message kind="error">{t('guestFollowWrong')}</Message>}
      <ErrorLine error={error} />
      <Button type="submit" variant="secondary" busy={busy}>{t('guestFollow')}</Button>
    </form>
  )
}
