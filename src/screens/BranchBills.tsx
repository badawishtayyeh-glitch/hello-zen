// The bills of a branch: what is still to be paid, what one working day
// brought, and tables that were forgotten without a bill.
import { useCallback, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Message } from '../components/ui.tsx'
import { greenButton } from '../org/view.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { ConnectionBar } from '../orders/ui.tsx'
import { useLive } from '../orders/useLive.ts'
import { formatDate } from '../setup/view.ts'
import { isUnpaid, loadBranchBills, makeTableBill, type BillRow } from '../billing/api.ts'
import { OpenOnlineWork } from '../billing/OnlineWork.tsx'
import { OpenTaxDocuments } from '../billing/TaxDocuments.tsx'
import { BillBadge } from '../billing/ui.tsx'
import { formatTime } from '../billing/view.ts'

export function BranchBills({ supabase, branchId, canManage, canRefund, onOpen }: { supabase: SupabaseClient; branchId: string; canManage: boolean; canRefund: boolean; onOpen: (billId: string) => void }) {
  const { t, language } = useLanguage()
  const [day, setDay] = useState<string | null>(null)
  const load = useCallback(() => loadBranchBills(supabase, branchId, day), [supabase, branchId, day])
  const { data, offline, error } = useLive(load)
  const action = useAction()
  if (error && !data) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!data) return <><ConnectionBar offline={offline} /><p className="text-slate-500">{t('loading')}</p></>
  const unpaid = data.bills.filter(isUnpaid), closed = data.bills.filter((b) => !isUnpaid(b))
  return (
    <div>
      <OpenOnlineWork supabase={supabase} branchId={branchId} canRefund={canRefund} onOpen={onOpen} />
      <OpenTaxDocuments supabase={supabase} branchId={branchId} canRetry={canRefund} onOpen={onOpen} />
      {data.unbilled.length > 0 && (
        <section className="mb-5 rounded-xl bg-amber-50 p-4 ring-1 ring-amber-300">
          <h2 className="mb-2 font-semibold text-amber-950">{t('forgottenTables')}</h2>
          <p className="mb-2 text-sm text-amber-950">{t('forgottenHelp')}</p>
          <ul className="flex flex-col gap-2">
            {data.unbilled.map((s) => (
              <li key={s.session_id} className="flex flex-wrap items-center justify-between gap-2">
                <span>{t('tableN').replace('{name}', `\u2068${s.table_name}\u2069`)} · {formatDate(s.business_date, language)} · {t('ordersWord')} {s.order_nos.join(', ')}</span>
                {canManage && <button type="button" disabled={action.busy} className={`${greenButton} bg-white`}
                  onClick={() => action.run(async () => onOpen((await makeTableBill(supabase, s.session_id, null)).id))}>{t('makeBill')}</button>}
              </li>
            ))}
          </ul>
          <ErrorLine error={action.error} />
        </section>
      )}
      <h2 className="mb-2 text-lg font-semibold">{t('stillToPay')} ({unpaid.length})</h2>
      <BillList bills={unpaid} empty={t('noUnpaidBills')} onOpen={onOpen} />
      <div className="mb-2 mt-6 flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-lg font-semibold">{t('closedBills')} ({closed.length})</h2>
        <label className="flex items-center gap-2 text-sm font-medium text-slate-700">{t('workingDay')}
          <input type="date" className="rounded-lg border border-slate-300 bg-white px-3 py-2" max={data.today} value={day ?? data.today}
            onChange={(e) => setDay(e.target.value && e.target.value !== data.today ? e.target.value : null)} />
        </label>
      </div>
      <BillList bills={closed} empty={t('noBillsThisDay')} onOpen={onOpen} />
    </div>
  )
}

function BillList({ bills, empty, onOpen }: { bills: BillRow[]; empty: string; onOpen: (id: string) => void }) {
  const { t, language } = useLanguage()
  if (!bills.length) return <p className="rounded-xl bg-slate-50 p-4 text-center text-slate-600">{empty}</p>
  return (
    <ul className="grid gap-2 md:grid-cols-2">
      {bills.map((b) => (
        <li key={b.id}>
          <button type="button" onClick={() => onOpen(b.id)} className="flex w-full items-start justify-between gap-3 rounded-xl bg-white p-3 text-start ring-1 ring-slate-300 hover:bg-slate-50">
            <span>
              <span className="block font-semibold">{b.bill_no === null ? t('openBill') : t('billN').replace('{n}', String(b.bill_no))} · {b.table_name === null ? t('counter') : t('tableN').replace('{name}', `\u2068${b.table_name}\u2069`)}</span>
              <span className="block text-sm text-slate-600">{t('ordersWord')} {b.order_nos?.join(', ')} · {formatTime(b.closed_at ?? b.created_at, language)}</span>
              {Number(b.refunded) > 0 && <span className="block text-sm font-medium text-red-800">{t('refund')}: {formatMoney(b.refunded, b.currency)}</span>}
            </span>
            <span className="shrink-0 text-end">
              <span className="block font-semibold">{formatMoney(b.total, b.currency)}</span>
              <BillBadge status={b.status} />
              {b.status === 'paying' && <span className="block text-sm">{t('leftToPay')} {formatMoney(b.left, b.currency)}</span>}
            </span>
          </button>
        </li>
      ))}
    </ul>
  )
}
