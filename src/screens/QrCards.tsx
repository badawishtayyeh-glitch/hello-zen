// Printable QR cards, four to an A4 page. Shown over the app; when printing,
// only the cards are printed (see the @media print rules in index.css).
import { useEffect } from 'react'
import { createPortal } from 'react-dom'
import { useLanguage } from '../i18n/useLanguage.ts'
import { translations } from '../i18n/translations.ts'
import { Message } from '../components/ui.tsx'
import type { Brand } from '../org/api.ts'
import { greenButton, greyButton } from '../org/view.ts'
import { isTestAddress, qrPath, tableAddress } from '../setup/qr.ts'

type Place = { id: string; name: string }   // a table or a counter

export function QrCards({ tables, codes, brand, onClose }: {
  tables: Place[]; codes: Map<string, string>; brand: Brand | undefined; onClose: () => void
}) {
  const { t } = useLanguage()
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [onClose])
  return createPortal(
    <div role="dialog" aria-modal="true" aria-label={t('cardsPreview')} className="qr-sheet fixed inset-0 z-50 overflow-auto bg-slate-100 p-4 text-slate-900">
      <div className="no-print mx-auto mb-4 max-w-3xl">
        <div className="mb-3 flex items-center justify-between gap-2">
          <h2 className="text-xl font-bold">{t('cardsPreview')}</h2>
          <div className="flex gap-2">
            <button type="button" className={`${greenButton} bg-white`} onClick={() => window.print()}>{t('print')}</button>
            <button type="button" className={`${greyButton} bg-white`} onClick={onClose}>{t('close')}</button>
          </div>
        </div>
        {isTestAddress && <Message kind="info">{t('testCardsNotice')}</Message>}
      </div>
      <div className="qr-grid mx-auto grid max-w-3xl gap-4 sm:grid-cols-2">
        {tables.map((x) => {
          const code = codes.get(x.id)
          return code ? <QrCard key={x.id} table={x} code={code} brand={brand} /> : null
        })}
      </div>
    </div>,
    document.body,
  )
}

// Cards always carry both languages, whatever language the app is in.
function QrCard({ table, code, brand }: { table: Place; code: string; brand: Brand | undefined }) {
  const { t } = useLanguage()
  const { size, path } = qrPath(tableAddress(code))
  const quiet = 4   // the empty border phones need around the code
  const brandNames = [...new Set([brand?.name_en, brand?.name_ar].filter(Boolean))]
  return (
    <article className="qr-card flex flex-col items-center rounded-2xl border border-slate-300 bg-white p-5 text-center" data-table={table.name}>
      <p className="text-lg font-bold">{brandNames.map((n, i) => <span key={n}>{i > 0 && ' · '}<bdi>{n}</bdi></span>)}</p>
      <svg viewBox={`${-quiet} ${-quiet} ${size + 2 * quiet} ${size + 2 * quiet}`} className="my-1 w-52" shapeRendering="crispEdges" role="img" aria-label="QR">
        <rect x={-quiet} y={-quiet} width={size + 2 * quiet} height={size + 2 * quiet} fill="#fff" />
        <path d={path} fill="#000" />
      </svg>
      <p lang="ar" dir="rtl" className="text-base font-semibold">امسح الرمز لرؤية القائمة</p>
      <p lang="en" dir="ltr" className="text-base font-semibold">Scan to see the menu</p>
      <p dir="ltr" className="mt-2 text-3xl font-bold"><bdi>{table.name}</bdi></p>
      {isTestAddress && <p className="mt-1 text-xs font-bold tracking-widest text-red-700">{translations.en.testCard} · {translations.ar.testCard}</p>}
      {isTestAddress && <a className="no-print mt-2 text-sm font-medium text-emerald-700 underline" href={tableAddress(code)} target="_blank" rel="noreferrer">{t('openAsGuest')}</a>}
    </article>
  )
}
