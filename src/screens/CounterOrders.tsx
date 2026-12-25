// Counter orders for cashiers: open the bill to take the money, hand over. Also
// the "Ready" screen for a monitor that guests can see.
import { useEffect, useState } from 'react'
import { createPortal } from 'react-dom'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { translations } from '../i18n/translations.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { useAction } from '../menu/useAction.ts'
import type { Counter } from '../setup/api.ts'
import { cancelItems, moveItems, pagerState, sendPagerOrder, type PagerOrder, type PagerState } from '../orders/api.ts'
import { makePagerBill } from '../billing/api.ts'
import { ItemRow } from '../orders/ItemRow.tsx'
import { ConnectionBar } from '../orders/ui.tsx'
import { OrderTaker } from './OrderTaker.tsx'

type Rights = { canTake: boolean; canPay: boolean; canCancelStarted: boolean; onOpenBill: (billId: string) => void }

export function CounterOrders({ supabase, branchId, orders, counters, now, offline, refresh, ...rights }: Rights & {
  supabase: SupabaseClient; branchId: string; orders: PagerOrder[]; counters: Counter[]; now: number; offline: boolean; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const [taking, setTaking] = useState<Counter | null>(null)
  const [saved, setSaved] = useState<{ order_no: number; pickup_code: string } | null>(null)
  const [showReady, setShowReady] = useState(false)

  if (taking) {
    return (
      <OrderTaker supabase={supabase} branchId={branchId} title={`${taking.name} · ${t('newOrder')}`} askName sendLabel={t('saveOrder')} offline={offline}
        send={async (v) => setSaved(await sendPagerOrder(supabase, { ...v, branchId, counterId: taking.id }))}
        onClose={() => setTaking(null)} onSent={async () => { await refresh(); setTaking(null) }} />
    )
  }
  const part = (state: PagerState, title: string) => {
    const list = orders.filter((o) => pagerState(o.items) === state)
    if (!list.length) return null
    return (
      <section className="mb-6">
        <h2 className="mb-2 text-lg font-semibold">{title} ({list.length})</h2>
        <ul className="grid items-start gap-3 lg:grid-cols-2">
          {list.map((o) => <OrderCard key={o.id} supabase={supabase} order={o} state={state} now={now} refresh={refresh} {...rights} />)}
        </ul>
      </section>
    )
  }
  return (
    <div>
      <div className="mb-4 flex flex-wrap gap-2">
        {rights.canTake && counters.filter((c) => c.is_in_use).map((c) => (
          <button key={c.id} type="button" className={`${greenButton} min-h-11`} onClick={() => { setSaved(null); setTaking(c) }}>+ {t('newOrder')} · <bdi>{c.name}</bdi></button>
        ))}
        <button type="button" className={`${greyButton} min-h-11`} title={t('readyScreenHelp')} onClick={() => setShowReady(true)}>{t('readyScreen')}</button>
      </div>
      {saved && (
        <div className="mb-4 rounded-xl bg-emerald-50 p-4 ring-1 ring-emerald-300">
          <div className="flex items-start justify-between gap-2">
            <p className="font-semibold">{t('pickupTitle').replace('{n}', String(saved.order_no))}</p>
            <button type="button" className={greyButton} onClick={() => setSaved(null)}>{t('close')}</button>
          </div>
          <p className="mt-1 text-sm">{t('pickupHelp')}</p>
          <p className="mt-2 text-center text-3xl font-bold"><span>{saved.order_no}</span> <span className="mx-3 text-slate-400">·</span> <span dir="ltr" className="tracking-widest" data-testid="pickup-code">{saved.pickup_code}</span></p>
        </div>
      )}
      {orders.length === 0 && <p className="rounded-xl bg-slate-50 p-6 text-center text-slate-600">{t('noCounterOrders')}</p>}
      {part('unpaid', t('toBePaid'))}
      {part('ready', t('readyToCollect'))}
      {part('preparing', t('beingPrepared'))}
      {part('collected', t('justCollected'))}
      {showReady && <ReadyScreen orders={orders} offline={offline} onClose={() => setShowReady(false)} />}
    </div>
  )
}

function OrderCard({ supabase, order, state, now, canTake, canPay, canCancelStarted, onOpenBill, refresh }: Rights & {
  supabase: SupabaseClient; order: PagerOrder; state: PagerState; now: number; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const { error, busy, run } = useAction()
  // After an error the list is read again too: someone else was faster.
  const act = (fn: () => Promise<void>) => run(async () => { try { await fn() } finally { await refresh() } })
  const amount = formatMoney(order.due, order.currency)
  const no = String(order.order_no)
  const minutes = Math.max(0, Math.floor((now - Date.parse(order.paid_at ?? order.created_at)) / 60_000))
  const ids = (status: string) => order.items.filter((i) => i.status === status).map((i) => i.id)
  return (
    <li className={`overflow-hidden rounded-xl bg-white ring-1 ${state === 'ready' ? 'ring-2 ring-emerald-600' : 'ring-slate-300'}`} data-order={no}>
      <div className="flex items-start justify-between gap-2 bg-slate-50 p-3">
        <div>
          <p className="text-3xl font-bold">{no}</p>
          <p className="text-sm text-slate-600">{order.guest_name && <><bdi>{order.guest_name}</bdi> · </>}<bdi>{order.counter_name}</bdi></p>
        </div>
        <div className="text-end text-sm">
          {state !== 'collected' && <p>{t('minutesShort').replace('{n}', String(minutes))}</p>}
          <p className="font-semibold">{amount}</p>
          {order.pickup_code && <p className="text-slate-600">{t('pickupCode')}: <span dir="ltr" className="font-semibold tracking-wider">{order.pickup_code}</span></p>}
        </div>
      </div>
      <ul className="divide-y divide-slate-100">
        {order.items.map((i) => <ItemRow key={i.id} supabase={supabase} item={i} currency={order.currency} canTake={canTake} canCancelStarted={canCancelStarted} atCounter refresh={refresh} />)}
      </ul>
      <div className="p-3">
        <ErrorLine error={error} />
        {state === 'unpaid' && canPay && (
          <button type="button" disabled={busy} className="min-h-12 w-full rounded-lg bg-emerald-700 text-lg font-bold text-white disabled:opacity-60"
            onClick={() => act(async () => onOpenBill((await makePagerBill(supabase, order.id)).id))}>
            {t('payButton').replace('{amount}', amount)}
          </button>
        )}
        {state === 'unpaid' && !canPay && <p className="text-sm text-slate-600">{t('onlyCashierPaid')}</p>}
        {state === 'unpaid' && canTake && (
          <button type="button" disabled={busy} className={`${redButton} mt-2`}
            onClick={() => { if (window.confirm(t('confirmCancelOrder').replace('{n}', no))) act(() => cancelItems(supabase, ids('waiting_payment'), '')) }}>{t('cancelOrder')}</button>
        )}
        {state === 'ready' && canTake && (
          <button type="button" disabled={busy} className="min-h-12 w-full rounded-lg bg-emerald-700 text-lg font-bold text-white disabled:opacity-60"
            onClick={() => act(() => moveItems(supabase, ids('ready'), 'ready', 'served'))}>{t('markCollected')} · {no}</button>
        )}
      </div>
    </li>
  )
}

// Numbers only, in both languages, large enough to read from across the room.
function ReadyScreen({ orders, offline, onClose }: { orders: PagerOrder[]; offline: boolean; onClose: () => void }) {
  const { t } = useLanguage()
  useEffect(() => {
    document.documentElement.requestFullscreen?.().catch(() => {})
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    window.addEventListener('keydown', onKey)
    return () => {
      window.removeEventListener('keydown', onKey)
      if (document.fullscreenElement) document.exitFullscreen().catch(() => {})
    }
  }, [onClose])
  const numbers = (state: PagerState) => orders.filter((o) => pagerState(o.items) === state).map((o) => o.order_no)
  const both = (key: 'readyToCollect' | 'beingPrepared') => <><span lang="en">{translations.en[key]}</span> · <span lang="ar">{translations.ar[key]}</span></>
  return createPortal(
    <div role="dialog" aria-modal="true" aria-label={t('readyScreen')} className="fixed inset-0 z-50 flex flex-col overflow-auto bg-slate-900 p-6 text-white">
      <ConnectionBar offline={offline} />
      <div className="grid flex-1 gap-8 md:grid-cols-[2fr_1fr]">
        <section>
          <h2 className="mb-6 text-3xl font-bold text-emerald-300">{both('readyToCollect')}</h2>
          <ul className="flex flex-wrap gap-6">{numbers('ready').map((n) => <li key={n} className="rounded-2xl bg-emerald-600 px-8 py-4 text-8xl font-bold">{n}</li>)}</ul>
        </section>
        <section>
          <h2 className="mb-6 text-2xl font-bold text-slate-300">{both('beingPrepared')}</h2>
          <ul className="flex flex-wrap gap-4">{numbers('preparing').map((n) => <li key={n} className="rounded-xl bg-slate-700 px-5 py-2 text-5xl font-semibold">{n}</li>)}</ul>
        </section>
      </div>
      <button type="button" className="mt-4 self-end rounded-lg px-4 py-2 text-sm text-slate-400 ring-1 ring-slate-600" onClick={onClose}>{t('close')}</button>
    </div>,
    document.body,
  )
}
