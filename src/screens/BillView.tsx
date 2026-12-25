// One bill: its dishes and amounts, discounts, payments, refunds and paper.
import { useCallback, useEffect, useState, type ReactNode } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { names } from '../orders/api.ts'
import { ConnectionBar } from '../orders/ui.tsx'
import { useLive } from '../orders/useLive.ts'
import { cancelBill, closeUncollected, giveDiscount, isUnpaid, loadBill, parseAmount, removeDiscount, sum, undoPayment, type BillDetails, type Payment } from '../billing/api.ts'
import { PayPanel, Row } from '../billing/PayPanel.tsx'
import { Receipt } from '../billing/Receipt.tsx'
import { RefundForm } from '../billing/RefundForm.tsx'
import { doOnlineWork } from '../billing/online.ts'
import { PayingNow } from '../billing/OnlineWork.tsx'
import { TaxDocuments } from '../billing/TaxDocuments.tsx'
import { loadReviewCode } from '../reviews/api.ts'
import { AmountField, BillBadge, Choices, ReasonForm, type BillPlace } from '../billing/ui.tsx'
import { formatTime } from '../billing/view.ts'

export type Can = (permission: string) => boolean

export function BillView({ supabase, branchId, billId, place, can, payRequests, onBack }: {
  supabase: SupabaseClient; branchId: string; billId: string; place: BillPlace; can: Can; onBack: () => void
  payRequests: (sessionId: string) => ReactNode   // guests of the table who asked to pay
}) {
  const { t } = useLanguage()
  const load = useCallback(() => loadBill(supabase, billId), [supabase, billId])
  const { data: bill, offline, error, refresh } = useLive(load)
  // Money for a card is sent back at once. What fails is tried again from the bills page.
  const goingBack = bill?.refunds.filter((r) => r.online === 'waiting').map((r) => r.id).join()
  useEffect(() => { if (goingBack) doOnlineWork(supabase, branchId).then(refresh) }, [supabase, branchId, goingBack, refresh])
  const [part, setPart] = useState<'discount' | 'uncollected' | 'refund' | null>(null)
  const [printing, setPrinting] = useState(false)
  const [reviewCode, setReviewCode] = useState<string | null>(null)
  const isPaid = bill?.status === 'paid'
  useEffect(() => {
    if (!isPaid) return
    let cancelled = false
    loadReviewCode(supabase, billId).then((c) => { if (!cancelled) setReviewCode(c) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, billId, isPaid])
  const action = useAction()
  const closeReceipt = useCallback(() => setPrinting(false), [])
  const back = <button type="button" className={`${greyButton} mb-3`} onClick={onBack}>{t('back')}</button>
  if (!bill) return <>{back}<ConnectionBar offline={offline} />{error ? <Message kind="error">{t('somethingWentWrong')}</Message> : <p className="text-slate-500">{t('loading')}</p>}</>

  const unpaid = isUnpaid(bill)
  const mayTakeApart = (bill.status === 'open' && can('bills.manage')) || (bill.status === 'paying' && Number(bill.paid) === 0 && Number(bill.held) === 0 && can('payments.take'))
  const nothingLeftToRefund = bill.lines.every((l) => (bill.refunded_items[l.order_item_id] ?? 0) >= l.quantity)
  return (
    <div>
      {back}
      <ConnectionBar offline={offline} />
      <div className="mb-4 flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-2xl font-bold">{bill.bill_no === null ? t('openBill') : t('billN').replace('{n}', String(bill.bill_no))}
          {bill.table_name && <> · {t('tableN').replace('{name}', `\u2068${bill.table_name}\u2069`)}</>} <BillBadge status={bill.status} /></h2>
        <button type="button" className={`${greenButton} min-h-11`} onClick={() => setPrinting(true)}>{t(unpaid ? 'printBill' : 'printReceipt')}</button>
      </div>
      {unpaid && bill.table_session_id && payRequests(bill.table_session_id)}
      <PayingNow supabase={supabase} bill={bill} canRelease={can('payments.take')} refresh={refresh} />
      <div className="grid items-start gap-6 lg:grid-cols-2">
        <div>
          <BillContent bill={bill} onRemoveDiscount={bill.status === 'open' && can('bills.discount')
            ? (id) => action.run(async () => { try { await removeDiscount(supabase, id) } finally { await refresh() } }) : undefined} />
          <Payments supabase={supabase} branchId={branchId} bill={bill} canUndo={(p) => bill.status === 'paying' && can('payments.take') && ((p.mine && p.method !== 'online') || can('payments.refund'))} refresh={refresh} />
          <TaxDocuments supabase={supabase} branchId={branchId} documents={bill.tax_documents} canRetry={can('payments.refund')} refresh={refresh} />
          {bill.close_reason && <Message kind="info">{t('bill_uncollected')}: <bdi>{bill.close_reason}</bdi></Message>}
        </div>
        <div>
          {part === null && can('bills.manage') && <PayPanel supabase={supabase} branchId={branchId} bill={bill} canPay={can('payments.take')} refresh={refresh} />}
          {part === 'discount' && bill.status === 'open' && <DiscountForm supabase={supabase} bill={bill} refresh={refresh} onClose={() => setPart(null)} />}
          {part === 'uncollected' && unpaid && (
            <ReasonForm help={t('uncollectedHelp')} reasonLabel={t('reasonNeeded')} submitLabel={t('closeUncollected')} onCancel={() => setPart(null)}
              onSubmit={async (reason) => { try { await closeUncollected(supabase, bill.id, reason); setPart(null) } finally { await refresh() } }} />
          )}
          {part === 'refund' && bill.status === 'paid' && <RefundForm supabase={supabase} branchId={branchId} bill={bill} refresh={refresh} onClose={() => setPart(null)} />}
          {part === null && (
            <div className="mt-4 flex flex-wrap gap-2">
              {bill.status === 'open' && bill.lines.length > 0 && can('bills.discount') && <button type="button" className={greyButton} onClick={() => setPart('discount')}>{t('giveDiscount')}</button>}
              {bill.status === 'paid' && !nothingLeftToRefund && can('payments.refund') && <button type="button" className={redButton} onClick={() => setPart('refund')}>{t('refund')}</button>}
              {mayTakeApart && (
                <button type="button" disabled={action.busy} className={greyButton}
                  onClick={() => { if (window.confirm(t('confirmTakeApart'))) action.run(async () => { await cancelBill(supabase, bill.id); onBack() }) }}>{t('takeApart')}</button>
              )}
              {unpaid && Number(bill.held) === 0 && bill.table_session_id && bill.lines.length > 0 && can('bills.write_off') && <button type="button" className={redButton} onClick={() => setPart('uncollected')}>{t('closeUncollected')}</button>}
            </div>
          )}
          <ErrorLine error={action.error} />
        </div>
      </div>
      {printing && <Receipt bill={bill} place={place} reviewCode={reviewCode} onClose={closeReceipt} />}
    </div>
  )
}

function BillContent({ bill, onRemoveDiscount }: { bill: BillDetails; onRemoveDiscount?: (id: string) => void }) {
  const { t, language } = useLanguage()
  const money = (v: number) => formatMoney(v, bill.currency)
  const orders = [...new Set(bill.lines.map((l) => l.order_no))]
  const nameOf = (id: string) => { const l = bill.lines.find((x) => x.order_item_id === id); return l ? pickName(names(l), language) : '' }
  return (
    <section className="mb-4 rounded-xl ring-1 ring-slate-200">
      {orders.map((no) => (
        <div key={no}>
          <h3 className="bg-slate-50 px-3 py-2 font-semibold first:rounded-t-xl">{t('orderN').replace('{n}', String(no))}</h3>
          <ul className="divide-y divide-slate-100">
            {bill.lines.filter((l) => l.order_no === no).map((l) => {
              const paid = bill.paid_items[l.order_item_id] ?? 0, back = bill.refunded_items[l.order_item_id] ?? 0
              return (
                <li key={l.order_item_id} className="flex justify-between gap-3 px-3 py-2">
                  <div>
                    <p className="font-medium">{l.quantity} × {pickName(names(l), language)}</p>
                    {l.options.length > 0 && <p className="text-sm text-slate-600">{l.options.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
                    {isUnpaid(bill) && paid > 0 && <p className="text-sm font-medium text-emerald-800">{t('paidPieces').replace('{n}', String(paid))}</p>}
                    {back > 0 && <p className="text-sm font-medium text-red-800">{t('refundedPieces').replace('{n}', String(back))}</p>}
                  </div>
                  <p className="text-sm">{money(l.gross)}</p>
                </li>
              )
            })}
          </ul>
        </div>
      ))}
      <dl className="border-t border-slate-200 p-3">
        {bill.discounts.map((d) => (
          <div key={d.id} className="flex items-center justify-between gap-2 text-sm text-slate-700">
            <dt>{t('discount')} {d.kind === 'percent' ? `${Number(d.value)}%` : money(d.value)}{d.order_item_id && <> · {nameOf(d.order_item_id)}</>} · <bdi>{d.reason}</bdi></dt>
            {onRemoveDiscount && <dd><button type="button" className={redButton} onClick={() => onRemoveDiscount(d.id)}>{t('removeDiscount')}</button></dd>}
          </div>
        ))}
        {Number(bill.discount) > 0 && <Row label={t('allDiscounts')} value={money(-bill.discount)} />}
        <Row label={t('subtotalWord')} value={money(bill.subtotal)} />
        <Row label={t('serviceCharge')} value={money(bill.service_charge)} />
        <Row label={t('salesTax')} value={money(bill.tax)} />
        <Row strong label={t('total')} value={money(bill.total)} />
        {bill.status === 'paying' && <Row strong label={t('leftToPay')} value={money(bill.left)} />}
      </dl>
    </section>
  )
}

function Payments({ supabase, branchId, bill, canUndo, refresh }: { supabase: SupabaseClient; branchId: string; bill: BillDetails; canUndo: (p: Payment) => boolean; refresh: () => Promise<void> }) {
  const { t, language } = useLanguage()
  const [undoing, setUndoing] = useState<string | null>(null)
  if (!bill.payments.length) return null
  const money = (v: number) => formatMoney(v, bill.currency)
  return (
    <section className="mb-4">
      <h3 className="mb-2 text-lg font-semibold">{t('payments')}</h3>
      <ul className="divide-y divide-slate-100 rounded-xl ring-1 ring-slate-200">
        {bill.payments.map((p) => (
          <li key={p.id} className="p-3">
            <div className={`flex items-start justify-between gap-3 ${p.status === 'undone' ? 'text-slate-500 line-through' : ''}`}>
              <div>
                <p className="font-medium">{t(`method_${p.method}`)}{p.reference && <> · <bdi>{p.reference}</bdi></>}</p>
                <p className="text-sm">{formatTime(p.created_at, language)}</p>
                {Number(p.tip) > 0 && <p className="text-sm">{t('tip')}: {money(p.tip)}</p>}
                {Number(p.change) > 0 && <p className="text-sm">{t('change')}: {money(p.change!)}</p>}
              </div>
              <p className="font-semibold">{money(p.amount)}</p>
            </div>
            {p.status === 'undone' && <p className="text-sm text-slate-600">{t('undone')}</p>}
            {p.status === 'succeeded' && canUndo(p) && undoing !== p.id && <button type="button" className={`${redButton} mt-2`} onClick={() => setUndoing(p.id)}>{t('undoPayment')}</button>}
            {undoing === p.id && canUndo(p) && p.status === 'succeeded' && (
              <ReasonForm help={t(p.method === 'online' ? 'undoOnlineHelp' : 'undoPaymentHelp')} reasonLabel={t('reasonNeeded')} submitLabel={t('undoPayment')} onCancel={() => setUndoing(null)}
                onSubmit={async (reason) => { try { await undoPayment(supabase, p.id, reason); if (p.method === 'online') await doOnlineWork(supabase, branchId); setUndoing(null) } finally { await refresh() } }} />
            )}
          </li>
        ))}
        {bill.refunds.map((r) => (
          <li key={r.id} className="flex items-start justify-between gap-3 p-3 text-red-900">
            <div>
              <p className="font-medium">{t('refund')} · {t(`method_${r.method}`)}</p>
              <p className="text-sm">{formatTime(r.created_at, language)} · <bdi>{r.reason}</bdi></p>
              {Number(r.tip) > 0 && <p className="text-sm">{t('tip')}: {money(r.tip)}</p>}
              {r.online && <p className="text-sm font-medium">{t(`refund_${r.online}`)}</p>}
            </div>
            <p className="font-semibold">{money(-sum(r.amount, r.tip))}</p>
          </li>
        ))}
      </ul>
    </section>
  )
}

function DiscountForm({ supabase, bill, refresh, onClose }: { supabase: SupabaseClient; bill: BillDetails; refresh: () => Promise<void>; onClose: () => void }) {
  const { t, language } = useLanguage()
  const [kind, setKind] = useState<'percent' | 'amount'>('percent')
  const [value, setValue] = useState('')
  const [reason, setReason] = useState('')
  const [itemId, setItemId] = useState('')
  const [invalid, setInvalid] = useState(false)
  const { error, busy, run } = useAction()
  return (
    <form className="rounded-xl bg-slate-50 p-4 ring-1 ring-slate-200" aria-label={t('giveDiscount')} onSubmit={(e) => {
      e.preventDefault()
      const v = parseAmount(value)
      setInvalid(!v)
      if (v) run(async () => { try { await giveDiscount(supabase, bill.id, { kind, value: v, reason: reason.trim(), itemId }); onClose() } finally { await refresh() } })
    }}>
      <h3 className="mb-2 text-lg font-semibold">{t('giveDiscount')}</h3>
      <p className="mb-3 text-sm text-slate-700">{t('discountHelp')} {bill.discount_limit !== null && t('discountLimit').replace('{n}', String(Number(bill.discount_limit)))}</p>
      <Select label={t('discountOn')} value={itemId} onChange={(e) => setItemId(e.target.value)}>
        <option value="">{t('wholeBill')}</option>
        {bill.lines.map((l) => <option key={l.order_item_id} value={l.order_item_id}>{l.quantity} × {pickName(names(l), language)}</option>)}
      </Select>
      <Choices label={t('discountKind')} value={kind} onChange={setKind} options={[['percent', t('percentWord')], ['amount', t('payAmount')]]} />
      <AmountField label={kind === 'percent' ? t('percentWord') : t('amountIn').replace('{currency}', bill.currency)} value={value} onChange={setValue} />
      <Field label={t('reasonNeeded')} value={reason} maxLength={200} required onChange={(e) => setReason(e.target.value)} />
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('giveDiscount')}</Button>
        <Button type="button" variant="secondary" onClick={onClose}>{t('back')}</Button>
      </div>
      <ErrorLine error={invalid ? 'errAmount' : error} />
    </form>
  )
}
