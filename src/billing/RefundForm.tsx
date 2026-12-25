// Giving money back after a bill was paid: which dishes, how, and why.
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field } from '../components/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine, Select } from '../menu/ui.tsx'
import { menuErrorKey } from '../menu/useAction.ts'
import { loadDrawers, parseAmount, quoteRefund, refundBill, roundTo, sum, type BillDetails, type DrawerRow, type Method, type NewRefund, type Piece } from './api.ts'
import { AmountField, Choices, PiecePicker } from './ui.tsx'
import { cashierName, chosenPieces } from './view.ts'
import { useSubmitOnce } from './useSubmitOnce.ts'

export function RefundForm({ supabase, branchId, bill, refresh, onClose }: {
  supabase: SupabaseClient; branchId: string; bill: BillDetails; refresh: () => Promise<void>; onClose: () => void
}) {
  const { t, language } = useLanguage()
  const [pieces, setPieces] = useState<Record<string, number>>({})
  const [tip, setTip] = useState('')
  const [method, setMethod] = useState<Method>(() => {
    const first = bill.payments.find((p) => p.status === 'succeeded')?.method
    return first ?? 'cash'
  })
  const [reason, setReason] = useState('')
  const [reference, setReference] = useState('')
  const [drawers, setDrawers] = useState<DrawerRow[]>([])
  const [drawerId, setDrawerId] = useState('')
  const [quoted, setQuoted] = useState<{ question: string; amount?: number; error?: TranslationKey } | null>(null)

  useEffect(() => {
    loadDrawers(supabase, branchId).then((d) => {
      const open = d.filter((x) => !x.closed_at)
      setDrawers(open)
      setDrawerId((v) => v || open[0]?.id || '')
    }).catch((err) => console.error(err))
  }, [supabase, branchId])

  const items = chosenPieces(bill.lines, bill.refunded_items, pieces)
  const question = items.length ? JSON.stringify(items) : ''
  const billId = bill.id
  useEffect(() => {
    if (!question) return
    let cancelled = false
    quoteRefund(supabase, billId, JSON.parse(question) as Piece[])
      .then((amount) => { if (!cancelled) setQuoted({ question, amount: Number(amount) }) })
      .catch((err) => { console.error(err); if (!cancelled) setQuoted({ question, error: menuErrorKey(err) }) })
    return () => { cancelled = true }
  }, [supabase, billId, question])
  const answer = quoted?.question === question ? quoted : null
  const amount = question ? answer?.amount ?? null : 0
  const tipsLeft = sum(...bill.payments.filter((p) => p.status === 'succeeded').map((p) => p.tip), ...bill.refunds.map((r) => -r.tip))
  const tipAmount = tip.trim() ? parseAmount(tip) : 0
  const total = amount === null || tipAmount === null ? null : sum(amount, tipAmount)
  const back = total === null ? null : method === 'cash' ? roundTo(total, Number(bill.cash_rounding)) : total

  const refund = useSubmitOnce<NewRefund>({
    send: (v, id) => refundBill(supabase, billId, v, id),
    onDone: async () => { await refresh(); onClose() },
    onRefused: refresh,
  })
  const locked = refund.busy || refund.unsure
  // Online money always goes back to the card it came from.
  const paidOnline = bill.payments.some((p) => p.status === 'succeeded' && p.method === 'online')
  const paidOtherwise = bill.payments.some((p) => p.status === 'succeeded' && p.method !== 'online')
  const noDrawer = method === 'cash' && !drawers.length
  return (
    <form className="rounded-xl bg-slate-50 p-4 ring-1 ring-slate-200" aria-label={t('refund')} onSubmit={(e) => {
      e.preventDefault()
      if (amount !== null && tipAmount !== null && total) refund.submit({ items, amount, tip: tipAmount, method, reason: reason.trim(), reference: reference.trim(), drawerId })
    }}>
      <h3 className="mb-2 text-lg font-semibold">{t('refund')}</h3>
      <p className="mb-3 text-sm text-slate-700">{t('refundHelp')}</p>
      <PiecePicker lines={bill.lines} taken={bill.refunded_items} value={pieces} onChange={setPieces} disabled={locked} />
      <button type="button" disabled={locked} className="mb-4 text-sm font-medium text-emerald-700 underline"
        onClick={() => setPieces(Object.fromEntries(bill.lines.map((l) => [l.order_item_id, l.quantity])))}>{t('chooseAll')}</button>
      <ErrorLine error={answer?.error ?? null} />
      {tipsLeft > 0 && <AmountField required={false} label={t('refundTip').replace('{amount}', formatMoney(tipsLeft, bill.currency))} value={tip} onChange={setTip} disabled={locked} />}
      {tipAmount === null && <ErrorLine error="errAmount" />}
      <Choices label={t('howGivenBack')} value={method} onChange={setMethod} disabled={locked} options={[
        ...(paidOnline ? [['online', t('refundOnline')] as [Method, string]] : []), ...(paidOtherwise ? ([['cash', t('method_cash')], ['card', t('method_card')], ['cliq', t('method_cliq')]] as [Method, string][]) : []),
      ]} />
      {method === 'online' && <p className="mb-4 text-sm text-slate-700">{t('refundOnlineHelp')}</p>}
      {noDrawer && <ErrorLine error="errNoOpenDrawer" />}
      {method === 'cash' && drawers.length > 0 && (
        <Select label={t('fromDrawer')} value={drawerId} disabled={locked} onChange={(e) => setDrawerId(e.target.value)}>
          {drawers.map((d) => <option key={d.id} value={d.id}>{cashierName(d, language)}</option>)}
        </Select>
      )}
      {(method === 'card' || method === 'cliq') && <Field label={t(method === 'card' ? 'slipNumber' : 'transferNumber')} value={reference} maxLength={60} disabled={locked} onChange={(e) => setReference(e.target.value)} />}
      <Field label={t('reasonNeeded')} value={reason} maxLength={200} required disabled={locked} onChange={(e) => setReason(e.target.value)} />
      <p className="mb-3 text-lg">{t('givesBack')}: <strong>{back === null ? '…' : formatMoney(back, bill.currency)}</strong></p>
      <ErrorLine error={refund.error} />
      <div className="flex gap-3">
        {refund.unsure
          ? <Button type="button" busy={refund.busy} busyLabel={t('saving')} onClick={refund.again}>{t('sendAgain')}</Button>
          : <Button type="submit" busy={refund.busy} busyLabel={t('saving')} disabled={!total || noDrawer}>{t(method === 'online' ? 'confirmOnlineRefund' : 'confirmRefund')}</Button>}
        <Button type="button" variant="secondary" disabled={locked} onClick={onClose}>{t('back')}</Button>
      </div>
    </form>
  )
}
