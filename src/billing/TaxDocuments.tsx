// The tax invoice and credit notes of a bill, and the list of those that
// JoFotara has not accepted yet.
import { useCallback, useEffect, useMemo, useRef } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { greenButton, greyButton } from '../org/view.ts'
import { useLive } from '../orders/useLive.ts'
import { qrPath } from '../setup/qr.ts'
import { loadOpenTaxDocuments, retryTaxDocument, sendTaxDocuments, taxErrorKey, type TaxDocument } from './tax.ts'

export function TaxQr({ text, className }: { text: string; className?: string }) {
  const { t } = useLanguage()
  const { size, path } = useMemo(() => qrPath(text), [text])
  return <svg viewBox={`-4 -4 ${size + 8} ${size + 8}`} role="img" aria-label={t('taxQr')} className={className} shapeRendering="crispEdges"><rect x="-4" y="-4" width={size + 8} height={size + 8} fill="#fff" /><path d={path} fill="#000" /></svg>
}

const styles = { waiting: 'bg-orange-100 text-orange-900', sending: 'bg-orange-100 text-orange-900', accepted: 'bg-emerald-100 text-emerald-900', rejected: 'bg-red-100 text-red-900' }

function Head({ d }: { d: Pick<TaxDocument, 'number' | 'kind' | 'mode' | 'status' | 'errors'> }) {
  const { t } = useLanguage()
  return (
    <div>
      <p className="font-medium">{t(d.kind === 'invoice' ? 'taxInvoice' : 'creditNote')} <bdi>{d.number}</bdi>{' '}
        <span className={`rounded-full px-2 py-0.5 text-sm ${styles[d.status]}`}>{t(`tax_${d.status}`)}</span></p>
      {d.mode === 'practice' && <p className="text-sm font-medium text-violet-800">{t('taxPracticeNote')}</p>}
      {d.errors.map((e, i) => <p key={i} className="text-sm text-red-800">{t(taxErrorKey(e))}{e.code === 'jofotara' && e.message && <> <bdi>{e.message}</bdi></>}</p>)}
    </div>
  )
}

export function TaxDocuments({ supabase, branchId, documents, canRetry, refresh }: {
  supabase: SupabaseClient; branchId: string; documents: TaxDocument[]; canRetry: boolean; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  const { error, busy, run } = useAction()
  // New ones are sent at once. What fails is tried again from the bills page.
  const fresh = documents.filter((d) => d.status === 'waiting' && !d.errors.length).map((d) => d.id).join()
  useEffect(() => {
    if (fresh) sendTaxDocuments(supabase, branchId).then(refresh)
  }, [supabase, branchId, fresh, refresh])
  if (!documents.length) return null
  return (
    <section className="mb-4" aria-label={t('taxDocuments')}>
      <h3 className="mb-2 text-lg font-semibold">{t('taxDocuments')}</h3>
      <ul className="divide-y divide-ink-100 rounded-xl ring-1 ring-ink-200">
        {documents.map((d) => (
          <li key={d.id} className="flex items-start justify-between gap-3 p-3">
            <div>
              <Head d={d} />
              {canRetry && d.status === 'rejected' && <button type="button" disabled={busy} className={`${greenButton} mt-2`}
                onClick={() => run(async () => { try { await retryTaxDocument(supabase, d.id) } finally { await refresh() } })}>{t('taxTryAgain')}</button>}
            </div>
            {d.qr && <TaxQr text={d.qr} className="h-24 w-24 shrink-0" />}
          </li>
        ))}
      </ul>
      <ErrorLine error={error} />
    </section>
  )
}

const SEND_EVERY_MS = 30_000

export function OpenTaxDocuments({ supabase, branchId, canRetry, onOpen }: { supabase: SupabaseClient; branchId: string; canRetry: boolean; onOpen: (billId: string) => void }) {
  const { t } = useLanguage()
  const load = useCallback(() => loadOpenTaxDocuments(supabase, branchId), [supabase, branchId])
  const { data, refresh } = useLive(load)
  const { error, busy, run } = useAction()
  const sentAt = useRef(0)
  useEffect(() => {
    if (!data?.due || Date.now() - sentAt.current < SEND_EVERY_MS) return
    sentAt.current = Date.now()
    sendTaxDocuments(supabase, branchId).then(refresh)
  }, [supabase, branchId, data, refresh])
  if (!data?.count) return null
  return (
    <section className="mb-5 rounded-xl bg-orange-50 p-4 ring-1 ring-orange-300" aria-label={t('taxOpen')}>
      <h2 className="mb-1 font-semibold text-orange-950">{t('taxOpen')} ({data.count})</h2>
      <p className="mb-2 text-sm text-orange-950">{t('taxOpenHelp')}</p>
      <ul className="flex flex-col gap-2">
        {data.documents.map((d) => (
          <li key={d.id} className="flex flex-wrap items-center justify-between gap-2 rounded-lg bg-white p-3 ring-1 ring-orange-200">
            <div><Head d={d} /><p className="text-sm">{formatMoney(d.total, 'JOD')}</p></div>
            <div className="flex gap-2">
              <button type="button" className={greyButton} onClick={() => onOpen(d.bill_id)}>{t('showBill')}</button>
              {canRetry && <button type="button" disabled={busy} className={greenButton}
                onClick={() => run(async () => { try { await retryTaxDocument(supabase, d.id); await sendTaxDocuments(supabase, branchId) } finally { await refresh() } })}>{t('taxTryAgain')}</button>}
            </div>
          </li>
        ))}
      </ul>
      <ErrorLine error={error} />
    </section>
  )
}
