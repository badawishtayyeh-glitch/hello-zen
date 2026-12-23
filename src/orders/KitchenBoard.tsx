// The kitchen's work as tickets, one per press of "Send", oldest first.
// Used by signed-in staff and by paired tablets.
import { useEffect, useMemo, useState } from 'react'
import { createPortal } from 'react-dom'
import { useLanguage } from '../i18n/useLanguage.ts'
import { pickName } from '../auth/workplaces.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { greyButton } from '../org/view.ts'
import { names, type ItemStatus, type KitchenItem } from './api.ts'
import { useAlertOnNew, type Sound } from './sound.ts'
import { StatusBadge } from './ui.tsx'

export type MoveItems = (ids: string[], from: ItemStatus, to: ItemStatus) => Promise<void>
type Ticket = { id: string; items: KitchenItem[] }

export function KitchenBoard({ items, now, showStations, canMove, onMove, sound }: {
  items: KitchenItem[]; now: number; showStations: boolean; canMove: boolean; onMove: MoveItems; sound: Sound
}) {
  const { t } = useLanguage()
  const [printing, setPrinting] = useState<Ticket | null>(null)
  const tickets = useMemo(() => {
    const byBatch = new Map<string, KitchenItem[]>()
    for (const i of items) byBatch.set(i.batch_id, [...(byBatch.get(i.batch_id) ?? []), i])
    return [...byBatch].map(([id, list]): Ticket => ({ id, items: list }))
  }, [items])
  useAlertOnNew(useMemo(() => tickets.map((x) => x.id), [tickets]), sound)

  const isDone = (x: Ticket) => x.items.every((i) => i.status === 'ready' || i.status === 'cancelled') && x.items.some((i) => i.status === 'ready')
  const open = tickets.filter((x) => !isDone(x))
  const done = tickets.filter(isDone)
  const cards = (list: Ticket[]) => (
    <ul className="grid grid-cols-[repeat(auto-fill,minmax(17rem,1fr))] items-start gap-3">
      {list.map((x) => <TicketCard key={x.id} ticket={x} now={now} showStations={showStations} canMove={canMove} onMove={onMove} onPrint={() => setPrinting(x)} />)}
    </ul>
  )
  return (
    <div>
      {open.length === 0 && <p className="rounded-xl bg-slate-50 p-8 text-center text-lg text-slate-600">{t('nothingToPrepare')}</p>}
      {cards(open)}
      {done.length > 0 && <><h3 className="mb-2 mt-6 text-lg font-semibold">{t('readyToServe')}</h3>{cards(done)}</>}
      {printing && <PrintTicket ticket={printing} onClose={() => setPrinting(null)} />}
    </div>
  )
}

const minutesSince = (iso: string, now: number) => Math.max(0, Math.floor((now - Date.parse(iso)) / 60_000))

function TicketCard({ ticket, now, showStations, canMove, onMove, onPrint }: {
  ticket: Ticket; now: number; showStations: boolean; canMove: boolean; onMove: MoveItems; onPrint: () => void
}) {
  const { t, language } = useLanguage()
  const { error, busy, run } = useAction()
  const first = ticket.items[0]
  const waited = minutesSince(first.sent_at, now)
  const waiting = ticket.items.some((i) => i.status === 'sent' || i.status === 'preparing')
  const age = !waiting ? 'bg-emerald-50' : waited >= 20 ? 'bg-red-100' : waited >= 10 ? 'bg-amber-100' : 'bg-slate-100'
  const move = (i: KitchenItem, to: ItemStatus) => run(() => onMove([i.item_id], i.status, to))
  return (
    <li className="overflow-hidden rounded-xl bg-white shadow-sm ring-1 ring-slate-300">
      <div className={`flex items-start justify-between gap-2 p-3 ${age}`}>
        <div>
          <p className="text-xl font-bold">{first.table_name ? t('tableN').replace('{name}', `\u2068${first.table_name}\u2069`) : t('pagerOrder')}</p>
          <p className="text-sm text-slate-700">{t('orderN').replace('{n}', String(first.order_no))}{first.guest_name && <> · <bdi>{first.guest_name}</bdi></>}</p>
        </div>
        <div className="text-end">
          <p className="text-lg font-semibold">{t('minutesShort').replace('{n}', String(waited))}</p>
          <button type="button" className="text-sm font-medium text-slate-700 underline" onClick={onPrint}>{t('print')}</button>
        </div>
      </div>
      <ErrorLine error={error} />
      <ul className="divide-y divide-slate-200">
        {ticket.items.map((i) => {
          const cancelled = i.status === 'cancelled'
          return (
            <li key={i.item_id} className={`p-3 ${cancelled ? 'bg-red-50' : ''}`}>
              <p className={`text-lg font-semibold leading-snug ${cancelled ? 'line-through' : ''}`}>
                {i.quantity} × {pickName(names(i), language)}
              </p>
              {i.options.length > 0 && <p className="text-slate-700">{i.options.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
              {i.note && <p className="mt-1 rounded bg-yellow-100 px-2 py-1 font-medium text-yellow-950"><bdi>{i.note}</bdi></p>}
              {showStations && <p className="mt-1 text-sm text-slate-500">{pickName({ en: i.station_name_en, ar: i.station_name_ar }, language)}</p>}
              <div className="mt-2 flex items-center gap-2">
                {canMove && i.status === 'sent' && <BigButton busy={busy} className="bg-sky-700" onClick={() => move(i, 'preparing')}>{t('startPreparing')}</BigButton>}
                {canMove && i.status === 'preparing' && <BigButton busy={busy} className="bg-emerald-700" onClick={() => move(i, 'ready')}>{t('markReady')}</BigButton>}
                {(!canMove || i.status === 'ready' || cancelled) && <StatusBadge status={i.status} />}
                {canMove && (i.status === 'preparing' || i.status === 'ready') && (
                  <button type="button" disabled={busy} className="min-h-12 px-3 text-sm font-medium text-slate-600 underline"
                    onClick={() => move(i, i.status === 'ready' ? 'preparing' : 'sent')}>{t('undo')}</button>
                )}
              </div>
            </li>
          )
        })}
      </ul>
    </li>
  )
}

function BigButton({ busy, className, onClick, children }: { busy: boolean; className: string; onClick: () => void; children: string }) {
  return <button type="button" disabled={busy} onClick={onClick} className={`min-h-12 flex-1 rounded-lg px-4 text-lg font-bold text-white disabled:opacity-60 ${className}`}>{children}</button>
}

// Only the ticket is printed (see the @media print rules in index.css).
function PrintTicket({ ticket, onClose }: { ticket: Ticket; onClose: () => void }) {
  const { t, language } = useLanguage()
  useEffect(() => {
    window.addEventListener('afterprint', onClose)
    window.print()
    return () => window.removeEventListener('afterprint', onClose)
    // Once per ticket.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [ticket.id])
  const first = ticket.items[0]
  const time = new Intl.DateTimeFormat(language === 'ar' ? 'ar-JO-u-nu-latn' : 'en-GB', { hour: '2-digit', minute: '2-digit' }).format(new Date(first.sent_at))
  return createPortal(
    <div className="ticket-sheet fixed inset-0 z-50 overflow-auto bg-white p-4 text-black">
      <button type="button" className={`no-print ${greyButton} mb-4`} onClick={onClose}>{t('close')}</button>
      <div className="max-w-xs">
        <p className="text-2xl font-bold">{first.table_name ? t('tableN').replace('{name}', `\u2068${first.table_name}\u2069`) : t('pagerOrder')}</p>
        <p>{t('orderN').replace('{n}', String(first.order_no))} · {time}{first.guest_name && <> · <bdi>{first.guest_name}</bdi></>}</p>
        <ul className="mt-2">
          {ticket.items.filter((i) => i.status !== 'cancelled').map((i) => (
            <li key={i.item_id} className="border-t border-black py-2">
              <p className="text-lg font-bold">{i.quantity} × {pickName(names(i), language)}</p>
              {i.options.length > 0 && <p>{i.options.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
              {i.note && <p className="font-semibold">“<bdi>{i.note}</bdi>”</p>}
            </li>
          ))}
        </ul>
      </div>
    </div>,
    document.body,
  )
}
