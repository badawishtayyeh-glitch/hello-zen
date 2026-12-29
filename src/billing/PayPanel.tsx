// Taking one payment: how much, a tip, and how it is paid. Waiters see the
// same panel without the payment itself, to tell guests their share.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import {
  closeFreeBill, loadMyDrawer, minus, openDrawer, parseAmount, roundTo, splitBill, sum, takePayment,
  type BillDetails, type Drawer, type NewPayment, type Split,
} from './api.ts'
import { AmountField, Choices, ReasonForm } from './ui.tsx'
import { SharePicker, TipPicker } from './SharePicker.tsx'
import { useShare, useTip } from './useShare.ts'
import { useSubmitOnce } from './useSubmitOnce.ts'

export function PayPanel({ supabase, branchId, bill, canPay, refresh }: {
  supabase: SupabaseClient; branchId: string; bill: BillDetails; canPay: boolean; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const [method, setMethod] = useState<'cash' | 'card' | 'cliq'>('cash')
  const [given, setGiven] = useState('')
  const [reference, setReference] = useState('')
  const [change, setChange] = useState<number | null>(null)
  const [drawer, setDrawer] = useState<Drawer | null | undefined>(undefined)
  const free = useAction()

  const readDrawer = async () => setDrawer(await loadMyDrawer(supabase, branchId))
  useEffect(() => {
    if (!canPay) return
    let cancelled = false
    loadMyDrawer(supabase, branchId).then((d) => { if (!cancelled) setDrawer(d) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [canPay, supabase, branchId])

  const billId = bill.id
  const splitIt = useCallback((split: Split) => splitBill(supabase, billId, split), [supabase, billId])
  const sharing = useShare(bill, splitIt)
  const share = sharing.share
  const tipping = useTip(share)
  const tip = tipping.amount
  const exact = share !== null && tip !== null ? sum(share, tip) : null
  const toTake = exact === null ? null : method === 'cash' ? roundTo(exact, Number(bill.cash_rounding)) : exact
  const givenNumber = given.trim() ? parseAmount(given) : null
  const givenBad = method === 'cash' && given.trim() !== '' && (givenNumber === null || (toTake !== null && givenNumber < toTake))

  const pay = useSubmitOnce<{ payment: NewPayment; expectedTotal: number; change: number | null }>({
    send: (v, id) => takePayment(supabase, billId, v.payment, v.expectedTotal, id),
    onDone: async (v) => {
      setChange(v.change)
      setGiven(''); setReference(''); tipping.setWay(''); sharing.next()
      await refresh()
    },
    onRefused: async () => { await Promise.all([refresh(), readDrawer()]).catch((err) => console.error(err)) },
  })
  const locked = pay.busy || pay.unsure
  const money = (v: number | null) => (v === null ? '…' : formatMoney(v, bill.currency))
  const forget = () => setChange(null)   // the last guest's change, once the next payment starts

  const done = change !== null && change > 0 && <Message kind="success"><strong className="text-lg">{t('giveChange').replace('{amount}', formatMoney(change, bill.currency))}</strong></Message>
  if (!['open', 'paying'].includes(bill.status)) return done || null
  if (!bill.lines.length) return <Message kind="info">{t('billEmpty')}</Message>
  if (Number(bill.left) === 0) {
    if (Number(bill.held) > 0) return done || null   // see PayingNow
    if (!canPay) return null
    return (
      <div>
        <Button block type="button" busy={free.busy} busyLabel={t('saving')} onClick={() => free.run(async () => { try { await closeFreeBill(supabase, billId) } finally { await refresh() } })}>{t('closeFreeBill')}</Button>
        <ErrorLine error={free.error} />
      </div>
    )
  }
  const needsDrawer = method === 'cash' && drawer === null
  return (
    <section aria-label={t(canPay ? 'takePayment' : 'splitBill')} className="rounded-xl bg-ink-50 p-4 ring-1 ring-ink-200">
      <h3 className="mb-3 text-lg font-semibold">{t(canPay ? 'takePayment' : 'splitBill')} · {t('leftToPay')} {money(Number(bill.left))}</h3>
      {done}
      <SharePicker bill={bill} value={sharing} shareLabel={t('thisShare')} disabled={locked} onTouch={forget} />
      {canPay && (
        <>
          <TipPicker value={tipping} currency={bill.currency} disabled={locked} onTouch={forget} />
          <Choices label={t('howPaid')} value={method} disabled={locked} onChange={(v) => { forget(); setMethod(v) }} options={[['cash', t('method_cash')], ['card', t('method_card')], ['cliq', t('method_cliq')]]} />
          {needsDrawer ? (
            <ReasonForm help={t('openDrawerFirst')} amountLabel={t('openingFloat').replace('{currency}', bill.currency)} submitLabel={t('openDrawer')}
              onSubmit={async (_, amount) => { try { await openDrawer(supabase, branchId, amount) } finally { await readDrawer() } }} />
          ) : (
            <form onSubmit={(e) => {
              e.preventDefault()
              if (share === null || tip === null || toTake === null || givenBad) return
              const payment: NewPayment = {
                method, amount: share, tip, ...(sharing.way === 'items' ? { items: sharing.items } : {}),
                ...(method === 'cash' && givenNumber !== null ? { cash_given: givenNumber } : {}), ...(method !== 'cash' && reference.trim() ? { reference: reference.trim() } : {}),
              }
              pay.submit({ payment, expectedTotal: Number(bill.total), change: method === 'cash' && givenNumber !== null ? minus(givenNumber, toTake) : null })
            }}>
              {method === 'cash' && <AmountField required={false} label={t('cashGiven')} value={given} onChange={setGiven} disabled={locked} />}
              {givenBad && <ErrorLine error="errGivenTooLittle" />}
              <dl className="mb-4 rounded-xl bg-white p-3 ring-1 ring-ink-200">
                {Number(tip) > 0 && <Row label={t('tip')} value={money(tip)} />}
                {method === 'cash' && exact !== null && toTake !== exact && <Row label={t('cashRounding')} value={money(minus(toTake!, exact))} />}
                <Row strong label={t('toTake')} value={money(toTake)} />
                {method === 'cash' && givenNumber !== null && toTake !== null && !givenBad && <Row strong label={t('change')} value={money(minus(givenNumber, toTake))} />}
              </dl>
              {method !== 'cash' && <Field label={t(method === 'card' ? 'slipNumber' : 'transferNumber')} value={reference} maxLength={60} disabled={locked} onChange={(e) => setReference(e.target.value)} />}
              {!pay.unsure && <button type="submit" disabled={pay.busy || !toTake || !share || givenBad} className="mt-2 min-h-12 w-full rounded-lg bg-brand-700 text-lg font-bold text-white disabled:opacity-60">
                {pay.busy ? t('saving') : t(`received_${method}`).replace('{amount}', money(toTake))}</button>}
            </form>
          )}
          <ErrorLine error={pay.error} />
          {pay.unsure && <Button block type="button" busy={pay.busy} busyLabel={t('saving')} onClick={pay.again}>{t('sendAgain')}</Button>}
        </>
      )}
    </section>
  )
}

export function Row({ label, value, strong = false }: { label: string; value: string; strong?: boolean }) {
  return <div className={`flex justify-between gap-3 ${strong ? 'text-lg font-bold' : 'text-sm text-ink-700'}`}><dt>{label}</dt><dd>{value}</dd></div>
}
