// "Orders" tab for waiters, cashiers and managers: the branch's tables, what
// each one ordered, taking an order, serving, cancelling, freeing and moving.
// Also the branch's bills and cash drawers.
import { useCallback, useEffect, useMemo, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Message, inputClass } from '../components/ui.tsx'
import { Icon } from '../components/icons.tsx'
import { pickName } from '../auth/workplaces.ts'
import type { Org } from '../org/api.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { BranchPicker, ErrorLine, Pills } from '../menu/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { useAction } from '../menu/useAction.ts'
import { loadCounters, loadTables, type Area, type Counter, type Table } from '../setup/api.ts'
import {
  closePayRequest, confirmGuests, freeTable, isNewGuests, loadDishes, loadPagerOrders, loadSessions, moveItems, moveSession, names, pagerState, rejectOrder, sendOrder, setSoldOut,
  type Order, type TableSession,
} from '../orders/api.ts'
import { makeTableBill } from '../billing/api.ts'
import { PayRequests } from '../billing/PayRequests.tsx'
import type { BillPlace } from '../billing/ui.tsx'
import type { Target } from '../notifications/api.ts'
import { ItemRow } from '../orders/ItemRow.tsx'
import { useAlertOnNew, useSound } from '../orders/sound.ts'
import { ConnectionBar, SoldOutList, SoundPicker } from '../orders/ui.tsx'
import { useBranchChanges, useLive } from '../orders/useLive.ts'
import { BillView, type Can } from './BillView.tsx'
import { BranchBills } from './BranchBills.tsx'
import { CashDrawers } from './CashDrawers.tsx'
import { CounterOrders } from './CounterOrders.tsx'
import { OrderTaker } from './OrderTaker.tsx'
import { TableBills } from './TableBills.tsx'

// target: where a tap on a notification leads.
export function OrdersHome({ supabase, org, perms, readOnly, target }: { supabase: SupabaseClient; org: Org; perms: Set<string>; readOnly: boolean; target: Target | null }) {
  const [branchId, setBranchId] = useState((org.branches.find((b) => b.id === target?.branchId) ?? org.branches[0])?.id ?? '')
  const can: Can = (p) => !readOnly && perms.has(p)
  const branch = org.branches.find((b) => b.id === branchId), brand = org.brands.find((b) => b.id === branch?.brand_id)
  const noName = { name_en: null, name_ar: null }
  return (
    <div>
      <BranchPicker branches={org.branches} brands={org.brands} value={branchId} onChange={setBranchId} />
      <BranchOrders key={branchId} firstPart={target?.part ?? null} supabase={supabase} branchId={branchId} can={can}
        seesBills={perms.has('bills.view')} seesDrawers={can('payments.take') || perms.has('cash_sessions.view')}
        place={{ brand: names(brand ?? noName), branch: names(branch ?? noName) }} />
    </div>
  )
}

const UNSERVED = new Set(['sent', 'preparing', 'ready'])
const itemsOf = (s: TableSession | undefined) => s?.orders.flatMap((o) => o.items) ?? []

type Part = 'tables' | 'counter' | 'bills' | 'cash' | 'soldOut'

function BranchOrders({ supabase, branchId, can, seesBills, seesDrawers, place, firstPart }: {
  firstPart: Part | null; supabase: SupabaseClient; branchId: string; can: Can; seesBills: boolean; seesDrawers: boolean; place: BillPlace
}) {
  const { t } = useLanguage()
  const canTake = can('orders.take'), canCancelStarted = can('orders.cancel_started')
  const [part, setPart] = useState<Part | null>(firstPart)
  const [billId, setBillId] = useState<string | null>(null)
  const [tableId, setTableId] = useState<string | null>(null)
  const [taking, setTaking] = useState<{ order: Order | null } | null>(null)
  const [places, setPlaces] = useState<{ areas: Area[]; tables: Table[]; counters: Counter[] } | null>(null)
  const { sound, choose, silenced } = useSound()

  const load = useCallback(async () => {
    const [sessions, pager] = await Promise.all([loadSessions(supabase, branchId), loadPagerOrders(supabase, branchId)])
    return { sessions, pager }
  }, [supabase, branchId])
  const { data, at, offline, error, refresh } = useLive(load)
  useBranchChanges(supabase, branchId, refresh)
  // Tables change rarely: read them again whenever the list is shown.
  useEffect(() => {
    if (tableId) return
    let cancelled = false
    Promise.all([loadTables(supabase, branchId), loadCounters(supabase, branchId)])
      .then(([d, counters]) => { if (!cancelled) setPlaces({ ...d, counters }) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, branchId, tableId])
  useAlertOnNew(useMemo(() => data && [
    ...data.sessions.flatMap(itemsOf).filter((i) => i.status === 'ready').map((i) => i.id), ...data.sessions.filter(isNewGuests).map((s) => s.id),
    ...data.sessions.flatMap((s) => s.requests).map((r) => r.id),
    // Counter orders: when they arrive and when all is ready.
    ...data.pager.map((o) => o.id), ...data.pager.filter((o) => pagerState(o.items) === 'ready').map((o) => `${o.id} ready`),
  ], [data]), sound)

  if (error && !data) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!data || !places) return <><ConnectionBar offline={offline} /><p className="text-ink-500">{t('loading')}</p></>
  const { sessions, pager } = data
  const hasCounter = places.counters.length > 0 || pager.length > 0
  const shown = part ?? (hasCounter && places.tables.length === 0 ? 'counter' : 'tables')
  const table = places.tables.find((x) => x.id === tableId)
  const sessionAt = (id: string) => sessions.find((s) => s.table_id === id)

  const payRequests = (sessionId: string) => {
    const s = sessions.find((x) => x.id === sessionId)
    return s && <PayRequests session={s} canManage={can('bills.manage')} onDone={async (r) => { await closePayRequest(supabase, r.id); await refresh() }} />
  }
  if (billId) return <BillView supabase={supabase} branchId={branchId} billId={billId} place={place} can={can} payRequests={payRequests} onBack={() => { setBillId(null); refresh() }} />
  if (table && taking) {
    return (
      <OrderTaker supabase={supabase} branchId={branchId} offline={offline} askName={!taking.order} sendLabel={t('sendToKitchen')}
        title={`${t('tableN').replace('{name}', `\u2068${table.name}\u2069`)} · ${taking.order ? t('addToOrder').replace('{n}', String(taking.order.order_no)) : t('newOrder')}`}
        send={(v) => sendOrder(supabase, { ...v, branchId, tableId: table.id, orderId: taking.order?.id ?? null })}
        onClose={() => setTaking(null)} onSent={async () => { await refresh(); setTaking(null) }} />
    )
  }
  if (table) {
    return (
      <>
        <ConnectionBar offline={offline} />
        <TableView supabase={supabase} table={table} session={sessionAt(table.id)} canTake={canTake} canBill={can('bills.manage')} onOpenBill={seesBills ? setBillId : undefined} canCancelStarted={canCancelStarted}
          freeTables={places.tables.filter((x) => x.is_in_use && !sessionAt(x.id))}
          onBack={() => setTableId(null)} onTake={(order) => setTaking({ order })} onMoved={setTableId} refresh={refresh} />
      </>
    )
  }
  return (
    <div>
      <ConnectionBar offline={offline} />
      <div className="mb-3 flex flex-wrap items-start justify-between gap-2">
        <Pills value={shown} onChange={setPart} options={[
          ['tables', t('setupTables')],
          ...(hasCounter ? [['counter', pager.length ? t('counterN').replace('{n}', String(pager.filter((o) => pagerState(o.items) !== 'collected').length)) : t('counter')] as ['counter', string]] : []),
          ...(seesBills ? [['bills', t('tabBills')] as ['bills', string]] : []),
          ...(seesDrawers ? [['cash', t('tabCash')] as ['cash', string]] : []),
          ['soldOut', t('soldOut')],
        ]} />
        <SoundPicker sound={sound} silenced={silenced} onChange={choose} />
      </div>
      {shown === 'counter' && <CounterOrders supabase={supabase} branchId={branchId} orders={pager} counters={places.counters} now={at} offline={offline}
        canTake={canTake} canPay={can('payments.take')} canCancelStarted={canCancelStarted} onOpenBill={setBillId} refresh={refresh} />}
      {shown === 'bills' && <BranchBills supabase={supabase} branchId={branchId} canManage={can('bills.manage')} canRefund={can('payments.refund')} onOpen={setBillId} />}
      {shown === 'cash' && <CashDrawers supabase={supabase} branchId={branchId} can={can} />}
      {shown === 'soldOut' && <SoldOut supabase={supabase} branchId={branchId} canEdit={can('sold_out.manage')} />}
      {shown === 'tables' && places.tables.length === 0 && <Message kind="info">{t('noTablesYet')}</Message>}
      {shown === 'tables' && places.areas.map((a) => (
        <TableGrid key={a.id} area={a} tables={places.tables.filter((x) => x.area_id === a.id)} sessionAt={sessionAt} onOpen={setTableId} />
      ))}
    </div>
  )
}

function SoldOut({ supabase, branchId, canEdit }: { supabase: SupabaseClient; branchId: string; canEdit: boolean }) {
  const load = useCallback(() => loadDishes(supabase, branchId), [supabase, branchId])
  return <SoldOutList load={load} canEdit={canEdit} onSet={(x, v) => setSoldOut(supabase, branchId, x, v)} />
}

function TableGrid({ area, tables, sessionAt, onOpen }: { area: Area; tables: Table[]; sessionAt: (id: string) => TableSession | undefined; onOpen: (id: string) => void }) {
  const { t, language } = useLanguage()
  if (!tables.length) return null
  return (
    <section className="mb-8">
      <h2 className="mb-3 text-lg font-semibold">{pickName(names(area), language)}</h2>
      <ul className="grid grid-cols-[repeat(auto-fill,minmax(9.5rem,1fr))] gap-3">
        {tables.map((x) => {
          const items = itemsOf(sessionAt(x.id))
          const ready = items.filter((i) => i.status === 'ready').length
          const busy = Boolean(sessionAt(x.id))
          const isNew = isNewGuests(sessionAt(x.id)), asks = Boolean(sessionAt(x.id)?.requests.length)
          const label = [isNew && t('newGuests'), asks && t('wantsToPay'), ready > 0 && t('readyN').replace('{n}', String(ready))].filter(Boolean).join(' · ')
          const style = isNew ? 'bg-sky-700 text-white ring-sky-800' : asks ? 'bg-violet-700 text-white ring-violet-800' : ready ? 'bg-emerald-700 text-white ring-emerald-700' : busy ? 'bg-orange-100 text-orange-950 ring-orange-300'
            : x.is_in_use ? 'bg-white text-ink-800 ring-ink-300 hover:bg-ink-50' : 'bg-ink-100 text-ink-600 ring-transparent'
          const icon = isNew ? 'guests' : asks ? 'pay' : ready ? 'dish' : null
          return (
            <li key={x.id}>
              <button type="button" disabled={!x.is_in_use && !busy} onClick={() => onOpen(x.id)} className={`flex min-h-24 w-full flex-col items-start justify-between rounded-xl p-3.5 text-start ring-1 ring-inset ${style}`}>
                <span className="flex w-full items-center justify-between"><bdi className="text-2xl font-semibold">{x.name}</bdi>{icon && <Icon name={icon} className="h-6 w-6" />}</span>
                <span className="text-sm font-medium">
                  {label || (busy ? t('hasGuests') : x.is_in_use ? t('free') : t('outOfUse'))}
                </span>
              </button>
            </li>
          )
        })}
      </ul>
    </section>
  )
}

function TableView({ supabase, table, session, canTake, canBill, canCancelStarted, onOpenBill, freeTables, onBack, onTake, onMoved, refresh }: {
  supabase: SupabaseClient; table: Table; session: TableSession | undefined; canTake: boolean; canBill: boolean; canCancelStarted: boolean; onOpenBill?: (billId: string) => void; freeTables: Table[]
  onBack: () => void; onTake: (order: Order | null) => void; onMoved: (tableId: string) => void; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const [moving, setMoving] = useState(false)
  const [notice, setNotice] = useState('')
  const { error, busy, run } = useAction()
  const items = itemsOf(session)
  const ready = items.filter((i) => i.status === 'ready').map((i) => i.id)
  const unserved = items.filter((i) => UNSERVED.has(i.status)).length

  // After an error the list is read again too: someone else was faster.
  const act = (fn: () => Promise<void>) => run(async () => { try { await fn() } finally { await refresh() } })
  function free() {
    const question = unserved ? t('confirmFreeUnserved').replace('{n}', String(unserved)) : t('confirmFree')
    if (window.confirm(question)) act(() => freeTable(supabase, session!.id, unserved > 0))
  }
  async function reject(orders: Order[]) {
    let started = 0
    for (const o of orders) {
      const r = await rejectOrder(supabase, o.id)
      started += r.started
      if (r.table_freed) break
    }
    setNotice(started ? t('startedLeft').replace('{n}', String(started)) : '')
  }
  const byPhone = session?.orders.filter((o) => o.source === 'qr') ?? []
  return (
    <div>
      <button type="button" className={`${greyButton} mb-3`} onClick={onBack}>{t('allTables')}</button>
      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-2xl font-bold">{t('tableN').replace('{name}', `\u2068${table.name}\u2069`)}</h2>
        {canTake && session && (
          <div className="flex flex-wrap gap-2">
            <button type="button" disabled={busy} className={greyButton} onClick={() => setMoving(!moving)}>{t('moveTable')}</button>
            <button type="button" disabled={busy} className={redButton} onClick={free}>{t('freeTable')}</button>
          </div>
        )}
      </div>
      <ErrorLine error={error} />
      {notice && <Message kind="info">{notice}</Message>}
      {canTake && session && isNewGuests(session) && (
        <div className="mb-4 rounded-xl bg-sky-50 p-4 ring-1 ring-sky-300">
          <p className="mb-3 font-semibold text-sky-950">{t('newGuestsNotice')}</p>
          <div className="flex flex-wrap gap-2">
            <button type="button" disabled={busy} className="min-h-11 rounded-lg bg-sky-700 px-4 font-semibold text-white disabled:opacity-60"
              onClick={() => act(() => confirmGuests(supabase, session.id))}>{t('guestsAreHere')}</button>
            <button type="button" disabled={busy} className={`${redButton} min-h-11 bg-white`}
              onClick={() => { if (window.confirm(t('confirmNobody'))) act(() => reject(byPhone)) }}>{t('nobodyHere')}</button>
          </div>
        </div>
      )}
      {session && onOpenBill && (
        <PayRequests session={session} canManage={canBill} onDone={async (r) => { await closePayRequest(supabase, r.id); await refresh() }}
          onOpen={async (r) => onOpenBill(r.bill_id ?? (await makeTableBill(supabase, session.id, null)).id)} />
      )}
      {moving && session && (
        <label className="mb-4 block rounded-xl bg-ink-50 p-4 text-sm font-medium text-ink-700">{t('moveTo')}
          <select className={`${inputClass} mt-1`} value="" disabled={busy}
            onChange={(e) => { const to = e.target.value; act(async () => { await moveSession(supabase, session.id, to); setMoving(false); onMoved(to) }) }}>
            <option value="">{freeTables.length ? t('chooseOne') : t('noFreeTables')}</option>
            {freeTables.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
          </select>
        </label>
      )}
      {canTake && <div className="mb-4"><Button type="button" onClick={() => onTake(null)}>{session ? t('newOrder') : t('takeOrder')}</Button></div>}
      {!session && <p className="rounded-xl bg-ink-50 p-6 text-center text-ink-600">{t('tableIsFree')}</p>}
      {canTake && ready.length > 1 && (
        <button type="button" disabled={busy} className="mb-4 min-h-12 w-full rounded-lg bg-brand font-bold text-ink-900 disabled:opacity-60"
          onClick={() => act(() => moveItems(supabase, ready, 'ready', 'served'))}>{t('serveAll').replace('{n}', String(ready.length))}</button>
      )}
      {session && onOpenBill && <TableBills key={session.id} supabase={supabase} session={session} canManage={canBill} onOpen={onOpenBill} />}
      <ul className="flex flex-col gap-4">
        {session?.orders.map((o) => (
          <OrderCard key={o.id} supabase={supabase} order={o} canTake={canTake} canCancelStarted={canCancelStarted} onAdd={() => onTake(o)} refresh={refresh}
            busy={busy} onReject={isNewGuests(session) ? undefined : () => { if (window.confirm(t('confirmDisconnectPhone'))) act(() => reject([o])) }} />
        ))}
      </ul>
    </div>
  )
}

function OrderCard({ supabase, order, canTake, canCancelStarted, busy, onAdd, onReject, refresh }: {
  supabase: SupabaseClient; order: Order; canTake: boolean; canCancelStarted: boolean; busy: boolean
  onAdd: () => void; onReject?: () => void; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const total = order.batches.reduce((sum, b) => sum + Number(b.total), 0)
  const someCancelled = order.items.some((i) => i.status === 'cancelled')
  return (
    <li className="rounded-xl ring-1 ring-ink-200">
      <div className="flex flex-wrap items-center justify-between gap-2 rounded-t-xl bg-ink-50 p-3">
        <p className="font-semibold">{t('orderN').replace('{n}', String(order.order_no))}{order.guest_name && <> · <bdi>{order.guest_name}</bdi></>}</p>
        {canTake && (
          <div className="flex flex-wrap gap-2">
            {onReject && order.phone && !order.phone.ended_at && <button type="button" disabled={busy} className={`${redButton} bg-white`} onClick={onReject}>{t('disconnectPhone')}</button>}
            <button type="button" className={`${greenButton} bg-white`} onClick={onAdd}>{t('addItems')}</button>
          </div>
        )}
      </div>
      <ul className="divide-y divide-ink-100">
        {order.items.map((i) => <ItemRow key={i.id} supabase={supabase} item={i} currency={order.currency} canTake={canTake} canCancelStarted={canCancelStarted} refresh={refresh} />)}
      </ul>
      <p className="border-t border-ink-200 p-3 text-end text-sm">
        {someCancelled ? t('totalBeforeCancelled') : t('totalAsSent')} <strong>{formatMoney(total, order.currency)}</strong>
      </p>
    </li>
  )
}
