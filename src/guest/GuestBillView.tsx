// The table's bill on a guest's phone: what is on it, what is still to pay,
// working out a share and a tip, and then asking staff to come or paying online
// on the payment company's own page.
import { useCallback, useMemo, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { greyButton } from '../org/view.ts'
import { names } from '../orders/api.ts'
import { ConnectionBar } from '../orders/ui.tsx'
import { useLive } from '../orders/useLive.ts'
import { isUnpaid, minus, roundTo, sum, type Split } from '../billing/api.ts'
import { Row } from '../billing/PayPanel.tsx'
import { BillBadge, Choices } from '../billing/ui.tsx'
import { SharePicker, TipPicker } from '../billing/SharePicker.tsx'
import { useShare, useTip } from '../billing/useShare.ts'
import { guestOnline, isOpenTry } from '../billing/online.ts'
import { takenItems } from '../billing/view.ts'
import { guestAskToPay, guestBill, guestSplitBill, guestTakeBack, type AskMethod, type GuestBill, type GuestBills } from './api.ts'
import { OnlineStatus } from './OnlineStatus.tsx'
import { usePayOnline } from './usePayOnline.ts'

export function GuestBillView({ supabase, phoneKey }: { supabase: SupabaseClient; phoneKey: string }) {
  const { t } = useLanguage()
  const load = useCallback(async () => {
    const [bills, online] = await Promise.all([guestBill(supabase, phoneKey), guestOnline(supabase, phoneKey)])
    return { ...bills, online }
  }, [supabase, phoneKey])
  const { data, offline, error, refresh } = useLive(load, false)
  if (!data) return offline ? <ConnectionBar offline /> : error ? <Message kind="error">{t('somethingWentWrong')}</Message> : <p className="text-slate-500">{t('loading')}</p>
  if (!data.bills.length) return <p className="rounded-xl bg-white p-6 text-center text-slate-600 ring-1 ring-slate-200">{t('guestNoOrders')}</p>
  return (
    <>
      <ConnectionBar offline={offline} />
      <OnlineStatus supabase={supabase} phoneKey={phoneKey} last={data.online.last} refresh={refresh} />
      {data.request && <Asked supabase={supabase} phoneKey={phoneKey} request={data.request} currency={data.bills[0].currency} step={Number(data.cash_rounding)} refresh={refresh} />}
      <ul className="flex flex-col gap-6">
        {data.bills.map((b) => (
          <li key={b.id ?? 'next'}>
            <Content bill={b} />
            {Number(b.held) > 0 && !isOpenTry(data.online.last) && <p className="mt-3 rounded-xl bg-violet-50 p-3 text-violet-950 ring-1 ring-violet-300">{t('guestSomeonePays').replace('{amount}', formatMoney(b.held, b.currency))}</p>}
            {!data.request && !isOpenTry(data.online.last) && isUnpaid(b) && Number(b.left) > 0 && <AskToPay supabase={supabase} phoneKey={phoneKey} bill={b} online={data.online.offered} practice={data.online.practice} step={Number(data.cash_rounding)} refresh={refresh} />}
          </li>
        ))}
      </ul>
    </>
  )
}

const total = (method: AskMethod, amount: number, tip: number, step: number) => (method === 'cash' ? roundTo(sum(amount, tip), step) : sum(amount, tip))

function Asked({ supabase, phoneKey, request: r, currency, step, refresh }: {
  supabase: SupabaseClient; phoneKey: string; request: NonNullable<GuestBills['request']>; currency: string; step: number; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const { error, busy, run } = useAction()
  return (
    <section className="mb-4 rounded-xl bg-emerald-50 p-4 ring-1 ring-emerald-300">
      <h2 className="text-lg font-semibold text-emerald-950">{t('guestAsked')}</h2>
      <p className="mb-3">{t(`method_${r.method}`)} · <strong>{formatMoney(total(r.method, Number(r.amount), Number(r.tip), step), currency)}</strong>
        {Number(r.tip) > 0 && <> ({t('guestWithTip').replace('{amount}', formatMoney(r.tip, currency))})</>}</p>
      <button type="button" disabled={busy} className={`${greyButton} min-h-11 bg-white`}
        onClick={() => run(async () => { await guestTakeBack(supabase, phoneKey); await refresh() })}>{t('guestChangeAsk')}</button>
      <ErrorLine error={error} />
    </section>
  )
}

function Content({ bill }: { bill: GuestBill }) {
  const { t, language } = useLanguage()
  const money = (v: number) => formatMoney(v, bill.currency)
  return (
    <section className="rounded-xl bg-white ring-1 ring-slate-200">
      <h2 className="flex flex-wrap items-center gap-2 border-b border-slate-100 p-3 text-lg font-semibold">
        {bill.bill_no === null ? t('guestTableBill') : t('billN').replace('{n}', String(bill.bill_no))}{bill.bill_no !== null && <BillBadge status={bill.status} />}
      </h2>
      <ul className="divide-y divide-slate-100">
        {bill.lines.map((l) => {
          const paid = bill.paid_items[l.order_item_id] ?? 0
          return (
            <li key={l.order_item_id} className="flex justify-between gap-3 px-3 py-2">
              <div>
                <p className="font-medium">{l.quantity} × {pickName(names(l), language)}</p>
                {l.options.length > 0 && <p className="text-sm text-slate-600">{l.options.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
                {l.mine ? <p className="text-sm text-emerald-700">{t('guestYourOrder')}</p> : l.guest_name && <p className="text-sm text-slate-500"><bdi>{l.guest_name}</bdi></p>}
                {isUnpaid(bill) && paid > 0 && <p className="text-sm font-medium text-emerald-800">{t('paidPieces').replace('{n}', String(paid))}</p>}
              </div>
              <p className="text-sm">{money(l.gross)}</p>
            </li>
          )
        })}
      </ul>
      <dl className="border-t border-slate-200 p-3">
        {Number(bill.discount) > 0 && <Row label={t('allDiscounts')} value={money(-bill.discount)} />}
        <Row label={t('subtotalWord')} value={money(bill.subtotal)} />
        <Row label={t('serviceCharge')} value={money(bill.service_charge)} />
        <Row label={t('salesTax')} value={money(bill.tax)} />
        <Row strong label={t('total')} value={money(bill.total)} />
        {bill.status === 'paying' && <Row strong label={t('leftToPay')} value={money(bill.left)} />}
        {Number(bill.refunded) > 0 && <Row label={t('refund')} value={money(-bill.refunded)} />}
      </dl>
    </section>
  )
}

function AskToPay({ supabase, phoneKey, bill, online, practice, step, refresh }: { supabase: SupabaseClient; phoneKey: string; bill: GuestBill; online: boolean; practice: boolean; step: number; refresh: () => Promise<void> }) {
  const { t } = useLanguage()
  const billId = bill.id
  const splitIt = useCallback((split: Split) => guestSplitBill(supabase, phoneKey, billId, split), [supabase, phoneKey, billId])
  const share = useShare(bill, splitIt)
  const tip = useTip(share.share)
  const [method, setMethod] = useState<AskMethod | 'online' | ''>('')
  const { error, busy: asking, run } = useAction()
  const pay = usePayOnline(supabase, phoneKey, refresh)
  const busy = asking || pay.busy || pay.unsure
  const own = useMemo(() => Object.fromEntries(bill.lines.filter((l) => l.mine).map((l) => [l.order_item_id, l.quantity - (takenItems(bill)[l.order_item_id] ?? 0)] as const).filter(([, n]) => n > 0)), [bill])
  const exact = share.share !== null && tip.amount !== null ? sum(share.share, tip.amount) : null
  const toPay = share.share !== null && tip.amount !== null && method && method !== 'online' ? total(method, share.share, tip.amount, step) : exact
  const money = (v: number) => formatMoney(v, bill.currency)
  return (
    <form className="mt-4 rounded-xl bg-white p-4 ring-1 ring-slate-200" aria-label={t('guestAskToPay')} onSubmit={(e) => {
      e.preventDefault()
      if (!method || share.share === null || tip.amount === null) return
      if (method === 'online') {
        pay.submit({ billId, split: share.split, amount: share.share, tip: tip.amount, expectedTotal: Number(bill.total) })
        return
      }
      const v = { billId, method, split: share.split, amount: share.share, tip: tip.amount }
      run(async () => { try { await guestAskToPay(supabase, phoneKey, v) } finally { await refresh() } })
    }}>
      <h2 className="mb-1 text-lg font-semibold">{t('guestAskToPay')}</h2>
      <p className="mb-4 text-sm text-slate-600">{t(online ? 'guestPayHelp' : 'guestAskHelp')}</p>
      <SharePicker bill={bill} value={share} shareLabel={t('guestYourShare')} disabled={busy} ownPieces={Object.keys(own).length ? own : undefined} />
      <TipPicker value={tip} currency={bill.currency} disabled={busy} />
      <Choices<AskMethod | 'online' | ''> label={t('guestHowPay')} value={method} disabled={busy} onChange={setMethod}
        options={[...(online ? [['online', t('guestOnline')] as ['online', string]] : []), ['cash', t('method_cash')], ['card', t('guestCard')], ['cliq', t('method_cliq')]]} />
      <dl className="mb-4 rounded-xl bg-slate-50 p-3 ring-1 ring-slate-200">
        {share.share !== null && Number(tip.amount) > 0 && <><Row label={t('guestYourShare')} value={money(share.share)} /><Row label={t('tip')} value={money(tip.amount!)} /></>}
        {exact !== null && toPay !== null && toPay !== exact && <Row label={t('cashRounding')} value={money(minus(toPay, exact))} />}
        <Row strong label={t('guestYouPay')} value={toPay === null ? '—' : money(toPay)} />
      </dl>
      {method === 'online' && <p className="mb-3 text-sm text-slate-600">{t(practice ? 'onlinePracticeNote' : 'guestOnlineHelp')}</p>}
      {pay.unsure ? <Button type="button" busy={pay.busy} busyLabel={t('onlineOpening')} onClick={pay.again}>{t('tryAgain')}</Button>
        : <Button type="submit" busy={busy} busyLabel={t(method === 'online' ? 'onlineOpening' : 'saving')} disabled={!method || !toPay || !share.share}>{t(method === 'online' ? 'guestPayOnline' : 'guestAskNow')}</Button>}
      <ErrorLine error={pay.unsure ? 'notConnected' : pay.error ?? error} />
    </form>
  )
}
