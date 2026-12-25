// "Orders" tab for waiters, cashiers and managers: the branch's tables, what
// each one ordered, taking an order, serving, cancelling, freeing and moving.
import { useCallback, useEffect, useMemo, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import type { Org } from '../org/api.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { BranchPicker, ErrorLine, inputClass, Pills } from '../menu/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { useAction } from '../menu/useAction.ts'
import { loadTables, type Area, type Table } from '../setup/api.ts'
import {
  cancelItems, confirmGuests, freeTable, isNewGuests, loadDishes, loadSessions, moveItems, moveSession, names, rejectOrder, setSoldOut,
  type Order, type OrderItem, type TableSession,
} from '../orders/api.ts'
import { useAlertOnNew, useSound } from '../orders/sound.ts'
import { ConnectionBar, SoldOutList, SoundPicker, StatusBadge } from '../orders/ui.tsx'
import { useBranchChanges, useLive } from '../orders/useLive.ts'
import { OrderTaker } from './OrderTaker.tsx'

export function OrdersHome({ supabase, org, perms, readOnly }: { supabase: SupabaseClient; org: Org; perms: Set<string>; readOnly: boolean }) {
  const [branchId, setBranchId] = useState(org.branches[0]?.id ?? '')
  const can = (p: string) => !readOnly && perms.has(p)
  return (
    <div>
      <BranchPicker branches={org.branches} brands={org.brands} value={branchId} onChange={setBranchId} />
      <BranchOrders key={branchId} supabase={supabase} branchId={branchId}
        canTake={can('orders.take')} canCancelStarted={can('orders.cancel_started')} canSoldOut={can('sold_out.manage')} />
    </div>
  )
}

const UNSERVED = new Set(['sent', 'preparing', 'ready'])
const itemsOf = (s: TableSession | undefined) => s?.orders.flatMap((o) => o.items) ?? []

function BranchOrders({ supabase, branchId, canTake, canCancelStarted, canSoldOut }: {
  supabase: SupabaseClient; branchId: string; canTake: boolean; canCancelStarted: boolean; canSoldOut: boolean
}) {
  const { t } = useLanguage()
  const [part, setPart] = useState<'tables' | 'soldOut'>('tables')
  const [tableId, setTableId] = useState<string | null>(null)
  const [taking, setTaking] = useState<{ order: Order | null } | null>(null)
  const [places, setPlaces] = useState<{ areas: Area[]; tables: Table[] } | null>(null)
  const { sound, choose, silenced } = useSound()

  const load = useCallback(() => loadSessions(supabase, branchId), [supabase, branchId])
  const { data: sessions, offline, error, refresh } = useLive(load)
  useBranchChanges(supabase, branchId, refresh)
  // Tables change rarely: read them again whenever the list is shown.
  useEffect(() => {
    if (tableId) return
    let cancelled = false
    loadTables(supabase, branchId).then((d) => { if (!cancelled) setPlaces(d) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, branchId, tableId])
  useAlertOnNew(useMemo(() => sessions && [
    ...sessions.flatMap(itemsOf).filter((i) => i.status === 'ready').map((i) => i.id), ...sessions.filter(isNewGuests).map((s) => s.id),
  ], [sessions]), sound)

  if (error && !sessions) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!sessions || !places) return <><ConnectionBar offline={offline} /><p className="text-slate-500">{t('loading')}</p></>
  const table = places.tables.find((x) => x.id === tableId)
  const sessionAt = (id: string) => sessions.find((s) => s.table_id === id)

  if (table && taking) {
    return (
      <OrderTaker supabase={supabase} branchId={branchId} table={table} order={taking.order} offline={offline}
        onClose={() => setTaking(null)} onSent={async () => { await refresh(); setTaking(null) }} />
    )
  }
  if (table) {
    return (
      <>
        <ConnectionBar offline={offline} />
        <TableView supabase={supabase} table={table} session={sessionAt(table.id)} canTake={canTake} canCancelStarted={canCancelStarted}
          freeTables={places.tables.filter((x) => x.is_in_use && !sessionAt(x.id))}
          onBack={() => setTableId(null)} onTake={(order) => setTaking({ order })} onMoved={setTableId} refresh={refresh} />
      </>
    )
  }
  return (
    <div>
      <ConnectionBar offline={offline} />
      <div className="mb-3 flex flex-wrap items-start justify-between gap-2">
        <Pills value={part} onChange={setPart} options={[['tables', t('setupTables')], ['soldOut', t('soldOut')]]} />
        <SoundPicker sound={sound} silenced={silenced} onChange={choose} />
      </div>
      {part === 'soldOut' && <SoldOut supabase={supabase} branchId={branchId} canEdit={canSoldOut} />}
      {part === 'tables' && places.tables.length === 0 && <Message kind="info">{t('noTablesYet')}</Message>}
      {part === 'tables' && places.areas.map((a) => (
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
    <section className="mb-5">
      <h2 className="mb-2 text-lg font-semibold">{pickName(names(area), language)}</h2>
      <ul className="grid grid-cols-[repeat(auto-fill,minmax(8.5rem,1fr))] gap-2">
        {tables.map((x) => {
          const items = itemsOf(sessionAt(x.id))
          const ready = items.filter((i) => i.status === 'ready').length
          const busy = Boolean(sessionAt(x.id))
          const isNew = isNewGuests(sessionAt(x.id))
          const label = [isNew && t('newGuests'), ready > 0 && t('readyN').replace('{n}', String(ready))].filter(Boolean).join(' · ')
          const style = isNew ? 'bg-sky-700 text-white ring-sky-800' : ready ? 'bg-emerald-600 text-white ring-emerald-700' : busy ? 'bg-amber-100 text-amber-950 ring-amber-300'
            : x.is_in_use ? 'bg-white text-slate-800 ring-slate-300 hover:bg-slate-50' : 'bg-slate-100 text-slate-500 ring-slate-200'
          return (
            <li key={x.id}>
              <button type="button" disabled={!x.is_in_use && !busy} onClick={() => onOpen(x.id)} className={`flex min-h-20 w-full flex-col items-start justify-between rounded-xl p-3 text-start ring-1 ${style}`}>
                <bdi className="text-xl font-bold">{x.name}</bdi>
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

function TableView({ supabase, table, session, canTake, canCancelStarted, freeTables, onBack, onTake, onMoved, refresh }: {
  supabase: SupabaseClient; table: Table; session: TableSession | undefined; canTake: boolean; canCancelStarted: boolean; freeTables: Table[]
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
      {moving && session && (
        <label className="mb-4 block rounded-xl bg-slate-50 p-4 text-sm font-medium text-slate-700">{t('moveTo')}
          <select className={`${inputClass} mt-1`} value="" disabled={busy}
            onChange={(e) => { const to = e.target.value; act(async () => { await moveSession(supabase, session.id, to); setMoving(false); onMoved(to) }) }}>
            <option value="">{freeTables.length ? t('chooseOne') : t('noFreeTables')}</option>
            {freeTables.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
          </select>
        </label>
      )}
      {canTake && <div className="mb-4"><Button type="button" onClick={() => onTake(null)}>{session ? t('newOrder') : t('takeOrder')}</Button></div>}
      {!session && <p className="rounded-xl bg-slate-50 p-6 text-center text-slate-600">{t('tableIsFree')}</p>}
      {canTake && ready.length > 1 && (
        <button type="button" disabled={busy} className="mb-4 min-h-12 w-full rounded-lg bg-emerald-700 font-bold text-white disabled:opacity-60"
          onClick={() => act(() => moveItems(supabase, ready, 'ready', 'served'))}>{t('serveAll').replace('{n}', String(ready.length))}</button>
      )}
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
    <li className="rounded-xl ring-1 ring-slate-200">
      <div className="flex flex-wrap items-center justify-between gap-2 rounded-t-xl bg-slate-50 p-3">
        <p className="font-semibold">{t('orderN').replace('{n}', String(order.order_no))}{order.guest_name && <> · <bdi>{order.guest_name}</bdi></>}</p>
        {canTake && (
          <div className="flex flex-wrap gap-2">
            {onReject && order.phone && !order.phone.ended_at && <button type="button" disabled={busy} className={`${redButton} bg-white`} onClick={onReject}>{t('disconnectPhone')}</button>}
            <button type="button" className={`${greenButton} bg-white`} onClick={onAdd}>{t('addItems')}</button>
          </div>
        )}
      </div>
      <ul className="divide-y divide-slate-100">
        {order.items.map((i) => <ItemRow key={i.id} supabase={supabase} item={i} currency={order.currency} canTake={canTake} canCancelStarted={canCancelStarted} refresh={refresh} />)}
      </ul>
      <p className="border-t border-slate-200 p-3 text-end text-sm">
        {someCancelled ? t('totalBeforeCancelled') : t('totalAsSent')} <strong>{formatMoney(total, order.currency)}</strong>
      </p>
    </li>
  )
}

function ItemRow({ supabase, item, currency, canTake, canCancelStarted, refresh }: {
  supabase: SupabaseClient; item: OrderItem; currency: string; canTake: boolean; canCancelStarted: boolean; refresh: () => Promise<void>
}) {
  const { t, language } = useLanguage()
  const [cancelling, setCancelling] = useState(false)
  const [reason, setReason] = useState('')
  const { error, busy, run } = useAction()
  const act = (fn: () => Promise<void>) => run(async () => { try { await fn() } finally { await refresh() } })
  const cancelled = item.status === 'cancelled'
  const early = item.status === 'sent' || item.status === 'waiting_payment'
  const mayCancel = !cancelled && canTake && (early || canCancelStarted)
  const name = pickName(names(item), language)
  return (
    <li className="p-3">
      <div className="flex items-start justify-between gap-3">
        <div>
          <p className={`font-medium ${cancelled ? 'text-slate-500 line-through' : ''}`}>{item.quantity} × {name}</p>
          {item.options.length > 0 && <p className="text-sm text-slate-600">{item.options.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
          {item.note && <p className="text-sm font-medium text-amber-900"><bdi>{item.note}</bdi></p>}
        </div>
        <div className="shrink-0 text-end">
          <p className={`text-sm ${cancelled ? 'text-slate-500 line-through' : ''}`}>{formatMoney(item.line_total, currency)}</p>
          <StatusBadge status={item.status} />
        </div>
      </div>
      {canTake && !cancelling && (
        <div className="mt-2 flex flex-wrap gap-2">
          {item.status === 'ready' && <button type="button" disabled={busy} className="min-h-10 rounded-lg bg-emerald-700 px-4 font-semibold text-white disabled:opacity-60" onClick={() => act(() => moveItems(supabase, [item.id], 'ready', 'served'))}>{t('markServed')}</button>}
          {item.status === 'served' && <button type="button" disabled={busy} className={greyButton} onClick={() => act(() => moveItems(supabase, [item.id], 'served', 'ready'))}>{t('undoServed')}</button>}
          {mayCancel && <button type="button" className={redButton} aria-label={`${t('cancelItem')}: ${name}`} onClick={() => setCancelling(true)}>{t('cancelItem')}</button>}
        </div>
      )}
      <ErrorLine error={error} />
      {cancelling && !cancelled && (
        <form className="mt-3 rounded-xl bg-slate-50 p-3" onSubmit={(e) => { e.preventDefault(); act(async () => { await cancelItems(supabase, [item.id], reason); setCancelling(false) }) }}>
          {!early && <p className="mb-2 text-sm text-amber-900">{t('alreadyStartedWarning')}</p>}
          <div className="mb-2 flex flex-wrap gap-2">
            {([t('reasonChangedMind'), t('reasonMistake')]).map((r) => <button key={r} type="button" className={`${greyButton} bg-white`} onClick={() => setReason(r)}>{r}</button>)}
          </div>
          <Field label={t('cancelReason')} value={reason} maxLength={200} required={item.status !== 'waiting_payment'} onChange={(e) => setReason(e.target.value)} />
          <div className="flex gap-3">
            <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('confirmCancelItem')}</Button>
            <Button type="button" variant="secondary" onClick={() => setCancelling(false)}>{t('keepItem')}</Button>
          </div>
        </form>
      )}
    </li>
  )
}
