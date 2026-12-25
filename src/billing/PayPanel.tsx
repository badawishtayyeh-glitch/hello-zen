// Taking one payment: how much, a tip, and how it is paid. Waiters see the
// same panel without the payment itself, to tell guests their share.
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { menuErrorKey, useAction } from '../menu/useAction.ts'
import {
  closeFreeBill, loadMyDrawer, minus, openDrawer, parseAmount, percentOf, roundTo, splitBill, sum, takePayment,
  type BillDetails, type Drawer, type NewPayment, type Split,
} from './api.ts'
import { AmountField, Choices, PiecePicker, ReasonForm } from './ui.tsx'
import { useSubmitOnce } from './useSubmitOnce.ts'
import { chosenPieces } from './view.ts'

type Way = 'all' | 'equal' | 'items' | 'percent' | 'amount'
type Tip = 'none' | '5' | '10' | '15' | '20' | 'percent' | 'amount'

export function PayPanel({ supabase, branchId, bill, canPay, refresh }: {
  supabase: SupabaseClient; branchId: string; bill: BillDetails; canPay: boolean; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const [way, setWay] = useState<Way>('all')
  const [people, setPeople] = useState(2)
  const [typed, setTyped] = useState('')
  const [pieces, setPieces] = useState<Record<string, number>>({})
  const [tipWay, setTipWay] = useState<Tip>('none')
  const [tipTyped, setTipTyped] = useState('')
  const [method, setMethod] = useState<'cash' | 'card' | 'cliq'>('cash')
  const [given, setGiven] = useState('')
  const [reference, setReference] = useState('')
  const [quoted, setQuoted] = useState<{ question: string; amount?: number; error?: TranslationKey } | null>(null)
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

  // The database works out the share. An answer counts only for exactly what
  // is on the screen and what is left to pay now.
  const items = way === 'items' ? chosenPieces(bill.lines, bill.paid_items, pieces) : []
  const number = parseAmount(typed)
  const split: Split | null = way === 'equal' ? { way: 'equal', people }
    : way === 'percent' && number && number <= 100 ? { way: 'percent', percents: [number] }
      : way === 'items' && items.length ? { way: 'items', shares: [items] } : null
  const question = split ? JSON.stringify([split, bill.total, bill.left]) : ''
  const billId = bill.id
  useEffect(() => {
    if (!question) return
    let cancelled = false
    const timer = setTimeout(() => {
      splitBill(supabase, billId, JSON.parse(question)[0] as Split)
        .then((r) => { if (!cancelled) setQuoted({ question, amount: Number(r.shares[0]) }) })
        .catch((err) => { console.error(err); if (!cancelled) setQuoted({ question, error: menuErrorKey(err) }) })
    }, 200)
    return () => { cancelled = true; clearTimeout(timer) }
  }, [supabase, billId, question])
  const answer = quoted?.question === question ? quoted : null
  const share = way === 'all' ? Number(bill.left) : way === 'amount' ? (number && number <= bill.left ? number : null) : (question && answer?.amount) || null

  const tipNumber = parseAmount(tipTyped)
  const tip = tipWay === 'none' ? 0 : tipWay === 'amount' ? tipNumber
    : tipWay === 'percent' ? (tipNumber !== null && tipNumber <= 100 && share ? percentOf(share, tipNumber) : null)
      : share ? percentOf(share, Number(tipWay)) : null
  const exact = share !== null && tip !== null ? sum(share, tip) : null
  const toTake = exact === null ? null : method === 'cash' ? roundTo(exact, Number(bill.cash_rounding)) : exact
  const givenNumber = given.trim() ? parseAmount(given) : null
  const givenBad = method === 'cash' && given.trim() !== '' && (givenNumber === null || (toTake !== null && givenNumber < toTake))

  const pay = useSubmitOnce<{ payment: NewPayment; expectedTotal: number; change: number | null }>({
    send: (v, id) => takePayment(supabase, billId, v.payment, v.expectedTotal, id),
    onDone: async (v) => {
      setChange(v.change)
      setGiven(''); setReference(''); setTipWay('none'); setTipTyped(''); setTyped(''); setPieces({})
      // Splitting equally: the next person pays the same share of the rest.
      if (way === 'equal' && people > 1) setPeople(people - 1)
      await refresh()
    },
    onRefused: async () => { await Promise.all([refresh(), readDrawer()]).catch((err) => console.error(err)) },
  })
  const locked = pay.busy || pay.unsure
  const money = (v: number | null) => (v === null ? '…' : formatMoney(v, bill.currency))
  const touch = <T,>(set: (v: T) => void) => (v: T) => { setChange(null); set(v) }

  const done = change !== null && change > 0 && <Message kind="success"><strong className="text-lg">{t('giveChange').replace('{amount}', formatMoney(change, bill.currency))}</strong></Message>
  if (!['open', 'paying'].includes(bill.status)) return done || null
  if (!bill.lines.length) return <Message kind="info">{t('billEmpty')}</Message>
  if (Number(bill.left) === 0) {
    if (!canPay) return null
    return (
      <div>
        <Button type="button" busy={free.busy} busyLabel={t('saving')} onClick={() => free.run(async () => { try { await closeFreeBill(supabase, billId) } finally { await refresh() } })}>{t('closeFreeBill')}</Button>
        <ErrorLine error={free.error} />
      </div>
    )
  }
  const needsDrawer = method === 'cash' && drawer === null
  return (
    <section aria-label={t(canPay ? 'takePayment' : 'splitBill')} className="rounded-xl bg-slate-50 p-4 ring-1 ring-slate-200">
      <h3 className="mb-3 text-lg font-semibold">{t(canPay ? 'takePayment' : 'splitBill')} · {t('leftToPay')} {money(Number(bill.left))}</h3>
      {done}
      <Choices label={t('howMuch')} value={way} disabled={locked} onChange={touch((v: Way) => { setWay(v); setTyped('') })}
        options={[['all', t('payAll')], ['equal', t('payEqual')], ['items', t('payItems')], ['amount', t('payAmount')], ['percent', t('payPercent')]]} />
      {way === 'equal' && (
        <label className="mb-4 flex items-center gap-3 text-sm font-medium text-slate-700">{t('peopleLeft')}
          <input type="number" min={1} max={50} value={people} disabled={locked} className="w-24 rounded-lg border border-slate-300 bg-white px-3 py-2 text-base"
            onChange={(e) => setPeople(Math.min(50, Math.max(1, Math.round(Number(e.target.value)) || 1)))} />
        </label>
      )}
      {way === 'items' && <PiecePicker lines={bill.lines} taken={bill.paid_items} value={pieces} onChange={touch(setPieces)} disabled={locked} />}
      {way === 'amount' && <AmountField label={t('amountIn').replace('{currency}', bill.currency)} value={typed} onChange={touch(setTyped)} disabled={locked} />}
      {way === 'amount' && number !== null && number > bill.left && <ErrorLine error="errMoreThanLeft" />}
      {way === 'percent' && <AmountField label={t('percentOfRest')} value={typed} onChange={touch(setTyped)} disabled={locked} />}
      {question && answer?.error && <ErrorLine error={answer.error} />}
      {way !== 'all' && <p className="mb-4 text-lg">{t('thisShare')}: <strong data-testid="share">{share === null ? '—' : money(share)}</strong></p>}
      {canPay && (
        <>
          <Choices label={t('tip')} value={tipWay} disabled={locked} onChange={touch((v: Tip) => { setTipWay(v); setTipTyped('') })}
            options={[['none', t('noTip')], ['5', '5%'], ['10', '10%'], ['15', '15%'], ['20', '20%'], ['percent', t('otherPercent')], ['amount', t('payAmount')]]} />
          {(tipWay === 'percent' || tipWay === 'amount') && (
            <AmountField label={tipWay === 'percent' ? t('tipPercent') : t('tipAmount').replace('{currency}', bill.currency)} value={tipTyped} onChange={setTipTyped} disabled={locked} />
          )}
          <Choices label={t('howPaid')} value={method} disabled={locked} onChange={touch(setMethod)} options={[['cash', t('method_cash')], ['card', t('method_card')], ['cliq', t('method_cliq')]]} />
          {needsDrawer ? (
            <ReasonForm help={t('openDrawerFirst')} amountLabel={t('openingFloat').replace('{currency}', bill.currency)} submitLabel={t('openDrawer')}
              onSubmit={async (_, amount) => { try { await openDrawer(supabase, branchId, amount) } finally { await readDrawer() } }} />
          ) : (
            <form onSubmit={(e) => {
              e.preventDefault()
              if (share === null || tip === null || toTake === null || givenBad) return
              const payment: NewPayment = {
                method, amount: share, tip, ...(way === 'items' ? { items } : {}),
                ...(method === 'cash' && givenNumber !== null ? { cash_given: givenNumber } : {}), ...(method !== 'cash' && reference.trim() ? { reference: reference.trim() } : {}),
              }
              pay.submit({ payment, expectedTotal: Number(bill.total), change: method === 'cash' && givenNumber !== null ? minus(givenNumber, toTake) : null })
            }}>
              {method === 'cash' && <AmountField required={false} label={t('cashGiven')} value={given} onChange={setGiven} disabled={locked} />}
              {givenBad && <ErrorLine error="errGivenTooLittle" />}
              <dl className="mb-4 rounded-xl bg-white p-3 ring-1 ring-slate-200">
                {Number(tip) > 0 && <Row label={t('tip')} value={money(tip)} />}
                {method === 'cash' && exact !== null && toTake !== exact && <Row label={t('cashRounding')} value={money(minus(toTake!, exact))} />}
                <Row strong label={t('toTake')} value={money(toTake)} />
                {method === 'cash' && givenNumber !== null && toTake !== null && !givenBad && <Row strong label={t('change')} value={money(minus(givenNumber, toTake))} />}
              </dl>
              {method !== 'cash' && <Field label={t(method === 'card' ? 'slipNumber' : 'transferNumber')} value={reference} maxLength={60} disabled={locked} onChange={(e) => setReference(e.target.value)} />}
              {!pay.unsure && <button type="submit" disabled={pay.busy || !toTake || !share || givenBad} className="mt-2 min-h-12 w-full rounded-lg bg-emerald-700 text-lg font-bold text-white disabled:opacity-60">
                {pay.busy ? t('saving') : t(`received_${method}`).replace('{amount}', money(toTake))}</button>}
            </form>
          )}
          <ErrorLine error={pay.error} />
          {pay.unsure && <Button type="button" busy={pay.busy} busyLabel={t('saving')} onClick={pay.again}>{t('sendAgain')}</Button>}
        </>
      )}
    </section>
  )
}

export function Row({ label, value, strong = false }: { label: string; value: string; strong?: boolean }) {
  return <div className={`flex justify-between gap-3 ${strong ? 'text-lg font-bold' : 'text-sm text-slate-700'}`}><dt>{label}</dt><dd>{value}</dd></div>
}
