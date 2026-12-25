// The bills of one table: make one for everything, or one for some orders.
import { useCallback, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button } from '../components/ui.tsx'
import { greyButton } from '../org/view.ts'
import { formatMoney } from '../menu/api.ts'
import { Check, ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import type { TableSession } from '../orders/api.ts'
import { useLive } from '../orders/useLive.ts'
import { isUnpaid, loadTableBills, makeTableBill } from '../billing/api.ts'
import { BillBadge } from '../billing/ui.tsx'

export function TableBills({ supabase, session, canManage, onOpen }: { supabase: SupabaseClient; session: TableSession; canManage: boolean; onOpen: (billId: string) => void }) {
  const { t } = useLanguage()
  const load = useCallback(() => loadTableBills(supabase, session.id), [supabase, session.id])
  const { data, refresh } = useLive(load)
  const [chosen, setChosen] = useState<Set<string> | null>(null)
  const { error, busy, run } = useAction()
  if (!data) return null
  const whole = data.bills.find((b) => b.whole_table && b.status === 'open')
  // Orders that can still get a bill of their own.
  const free = new Set([...data.unbilled_order_ids, ...(whole?.lines.map((l) => l.order_id) ?? [])])
  const make = (orderIds: string[] | null) => run(async () => {
    try { onOpen((await makeTableBill(supabase, session.id, orderIds)).id) } catch (err) { await refresh(); throw err }
  })
  const bills = data.bills.filter((b) => b.lines.length > 0)
  if (!bills.length && !free.size) return null
  return (
    <section className="mb-5 rounded-xl bg-slate-50 p-4 ring-1 ring-slate-200" aria-label={t('tabBills')}>
      <h3 className="mb-2 text-lg font-semibold">{t('tabBills')}</h3>
      <ul className="flex flex-col gap-2">
        {bills.map((b) => (
          <li key={b.id}>
            <button type="button" onClick={() => onOpen(b.id)} className="flex min-h-12 w-full flex-wrap items-center justify-between gap-2 rounded-lg bg-white px-3 py-2 text-start ring-1 ring-slate-300 hover:bg-slate-50">
              <span className="font-semibold">{b.bill_no === null ? t('openBill') : t('billN').replace('{n}', String(b.bill_no))} · {t('ordersWord')} {[...new Set(b.lines.map((l) => l.order_no))].join(', ')} <BillBadge status={b.status} /></span>
              <span className="font-semibold">{formatMoney(isUnpaid(b) ? b.left : b.total, b.currency)}</span>
            </button>
          </li>
        ))}
      </ul>
      {canManage && chosen === null && (
        <div className="mt-3 flex flex-wrap gap-2">
          {data.unbilled_order_ids.length > 0 && !whole && (
            <button type="button" disabled={busy} className="min-h-11 rounded-lg bg-emerald-700 px-4 font-semibold text-white disabled:opacity-60" onClick={() => make(null)}>{t('makeBill')}</button>
          )}
          {free.size > 1 && <button type="button" className={`${greyButton} min-h-11 bg-white`} onClick={() => setChosen(new Set())}>{t('separateBill')}</button>}
        </div>
      )}
      {canManage && chosen !== null && (
        <div className="mt-3">
          <p className="mb-2 text-sm text-slate-700">{t('separateBillHelp')}</p>
          <div className="mb-3 flex flex-col gap-3">
            {session.orders.filter((o) => free.has(o.id)).map((o) => (
              <Check key={o.id} checked={chosen.has(o.id)} label={<>{t('orderN').replace('{n}', String(o.order_no))}{o.guest_name && <> · <bdi>{o.guest_name}</bdi></>}</>}
                onChange={(v) => { const next = new Set(chosen); if (v) next.add(o.id); else next.delete(o.id); setChosen(next) }} />
            ))}
          </div>
          <div className="flex gap-3">
            <Button type="button" busy={busy} busyLabel={t('saving')} disabled={!chosen.size} onClick={() => make([...chosen])}>{t('makeBill')}</Button>
            <Button type="button" variant="secondary" onClick={() => setChosen(null)}>{t('back')}</Button>
          </div>
        </div>
      )}
      <ErrorLine error={error} />
    </section>
  )
}
