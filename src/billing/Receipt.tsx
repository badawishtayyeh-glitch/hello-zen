// A bill or receipt on paper, 80 mm wide or on A4. Always in both languages,
// whatever language the app is in. Once JoFotara accepted the tax invoice, its
// number and QR code are on it too.
import { useEffect, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { useLanguage } from '../i18n/useLanguage.ts'
import { translations, type TranslationKey } from '../i18n/translations.ts'
import type { Names } from '../auth/workplaces.ts'
import { formatMoney } from '../menu/api.ts'
import { names } from '../orders/api.ts'
import { greenButton, greyButton } from '../org/view.ts'
import { isTestAddress, qrPath, reviewAddress } from '../setup/qr.ts'
import { TaxQr } from './TaxDocuments.tsx'
import { isUnpaid, sum, type BillDetails } from './api.ts'
import { formatTime } from './view.ts'
import type { BillPlace } from './ui.tsx'

// The Arabic is set apart, so that a number after it stays where it is.
const both = (key: TranslationKey) => `${translations.en[key]} · \u2067${translations.ar[key]}\u2069`
function Both({ of }: { of: Names }) {
  return <>{[...new Set([of.en, of.ar].filter(Boolean))].map((n, i) => <span key={n}>{i > 0 && ' · '}<bdi>{n}</bdi></span>)}</>
}

// reviewCode: once the bill is paid, for the guest's review.
export function Receipt({ bill, place, reviewCode, onClose }: { bill: BillDetails; place: BillPlace; reviewCode: string | null; onClose: () => void }) {
  const { t } = useLanguage()
  const [printedAt] = useState(() => new Date().toISOString())
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [onClose])
  const money = (v: number) => formatMoney(v, bill.currency)
  const payments = bill.payments.filter((p) => p.status === 'succeeded')
  const orders = [...new Set(bill.lines.map((l) => l.order_no))]
  // Dishes sent before and after a change of rates can differ.
  const rates = (key: 'service_percent' | 'tax_percent') => [...new Set(bill.lines.map((l) => `${Number(l[key])}%`))].join(', ')
  const tax = bill.tax_documents.filter((d) => d.status === 'accepted')
  const tips = sum(...payments.map((p) => p.tip))
  return createPortal(
    <div role="dialog" aria-modal="true" aria-label={t('receipt')} className="ticket-sheet fixed inset-0 z-50 overflow-auto bg-white p-4 text-black">
      <div className="no-print mb-4 flex gap-2">
        <button type="button" className={greenButton} onClick={() => window.print()}>{t('print')}</button>
        <button type="button" className={greyButton} onClick={onClose}>{t('close')}</button>
      </div>
      <article dir="ltr" className="mx-auto max-w-[76mm] text-sm" data-testid="receipt">
        <header className="mb-2 text-center">
          <p className="text-lg font-bold"><Both of={place.brand} /></p>
          <p><Both of={place.branch} /></p>
          <p className="mt-1 font-bold">{both(isUnpaid(bill) ? 'billWord' : 'receipt')}{bill.bill_no !== null && ` ${bill.bill_no}`}</p>
          <p>{formatTime(bill.closed_at ?? printedAt, 'en')}</p>
          {bill.table_name && <p>{both('tableWord')} <bdi>{bill.table_name}</bdi></p>}
          <p>{both('ordersWord')} {orders.join(', ')}</p>
        </header>
        <ul className="border-y border-black py-1">
          {bill.lines.map((l) => (
            <li key={l.order_item_id} className="py-1">
              <Line label={<>{l.quantity} × <Both of={names(l)} /></>} value={formatMoney(l.gross)} />
              {l.options.map((o, i) => <p key={i} className="ps-4 text-xs"><Both of={names(o)} /></p>)}
              {Number(l.item_discount) > 0 && <Line label={both('discount')} value={formatMoney(-l.item_discount)} />}
            </li>
          ))}
        </ul>
        <div className="border-b border-black py-1">
          {Number(bill.discount) > 0 && <Line label={both('discount')} value={formatMoney(-bill.discount)} />}
          <Line label={both('subtotalWord')} value={formatMoney(bill.subtotal)} />
          <Line label={`${both('serviceCharge')} ${rates('service_percent')}`} value={formatMoney(bill.service_charge)} />
          <Line label={`${both('salesTax')} ${rates('tax_percent')}`} value={formatMoney(bill.tax)} />
          <p className="flex justify-between gap-2 text-lg font-bold"><span>{both('total')}</span><span>{money(bill.total)}</span></p>
        </div>
        {payments.length > 0 && (
          <div className="border-b border-black py-1">
            {payments.map((p) => (
              <div key={p.id}>
                <Line label={both(`method_${p.method}`)} value={formatMoney(p.amount)} />
                {Number(p.rounding) !== 0 && <Line small label={both('cashRounding')} value={formatMoney(p.rounding)} />}
                {p.cash_given !== null && <Line small label={both('cashGivenWord')} value={formatMoney(p.cash_given)} />}
                {Number(p.change) > 0 && <Line small label={both('change')} value={formatMoney(p.change)} />}
              </div>
            ))}
            {tips > 0 && <Line label={both('tipThanks')} value={formatMoney(tips)} />}
            {isUnpaid(bill) && <p className="flex justify-between gap-2 font-bold"><span>{both('leftToPay')}</span><span>{money(bill.left)}</span></p>}
          </div>
        )}
        {bill.refunds.length > 0 && (
          <div className="border-b border-black py-1">
            {bill.refunds.map((r) => <Line key={r.id} label={`${both('refund')} · ${both(`method_${r.method}`)}`} value={formatMoney(-sum(r.amount, r.tip, r.rounding))} />)}
          </div>
        )}
        <footer className="pt-2 text-center text-xs">
          {isUnpaid(bill) && <p className="font-bold">{both('notPaidYet')}</p>}
          {tax.map((d) => (
            <div key={d.id} className="mt-2 border-t border-black pt-2">
              <p className="font-bold">{both(d.kind === 'invoice' ? 'taxInvoice' : 'creditNote')} {d.number}</p>
              {d.kind === 'invoice' && <p><bdi>{d.seller_name}</bdi> · {both('taxNumber')} {d.tax_number}</p>}
              <TaxQr text={d.qr!} className="mx-auto h-40 w-40" />
              {d.mode === 'practice' && <p className="font-bold">{both('taxPracticeNote')}</p>}
            </div>
          ))}
          {!tax.some((d) => d.kind === 'invoice' && d.mode === 'live') && <p>{both('notTaxInvoice')}</p>}
          {reviewCode && bill.status === 'paid' && <ReviewQr code={reviewCode} />}
        </footer>
      </article>
    </div>,
    document.body,
  )
}
function ReviewQr({ code }: { code: string }) {
  const { size, path } = qrPath(reviewAddress(code))
  return (
    <div className="mt-2 border-t border-black pt-2" data-testid="review-qr">
      <p className="font-bold">{translations.en.receiptReview}</p>
      <p dir="rtl" className="font-bold">{translations.ar.receiptReview}</p>
      <svg viewBox={`-4 -4 ${size + 8} ${size + 8}`} aria-hidden="true" className="mx-auto h-28 w-28" shapeRendering="crispEdges"><path d={path} fill="#000" /></svg>
      {isTestAddress && <p className="font-bold tracking-widest">{both('testCard')}</p>}
    </div>
  )
}
function Line({ label, value, small = false }: { label: ReactNode; value: string; small?: boolean }) {
  return <p className={`flex justify-between gap-2 ${small ? 'ps-4 text-xs' : ''}`}><span>{label}</span><span className="shrink-0">{value}</span></p>
}
