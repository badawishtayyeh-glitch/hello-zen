// Online payments for staff: guests who are paying right now, and money on
// its way back to a card.
import { useCallback, useEffect, useRef, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { greenButton, greyButton } from '../org/view.ts'
import { useLive } from '../orders/useLive.ts'
import { sum, type BillDetails } from './api.ts'
import { doOnlineWork, loadOpenOnline, releaseOnline, retryOnlineRefund, settleOnlineRefund } from './online.ts'
import { ReasonForm } from './ui.tsx'

export function PayingNow({ supabase, bill, canRelease, refresh }: { supabase: SupabaseClient; bill: BillDetails; canRelease: boolean; refresh: () => Promise<void> }) {
  const { t } = useLanguage()
  const { error, busy, run } = useAction()
  if (!bill.online_now.length) return null
  return (
    <section aria-label={t('payingNow')} className="mb-4 rounded-xl bg-violet-50 p-4 ring-1 ring-violet-300">
      <h3 className="font-semibold text-violet-950">{t('payingNow')}</h3>
      <p className="mb-2 text-sm">{t('payingNowHelp')}</p>
      <ul className="flex flex-col gap-2">
        {bill.online_now.map((a) => (
          <li key={a.id} className="flex flex-wrap items-center justify-between gap-2">
            <span className="font-medium">{formatMoney(a.amount, bill.currency)}{Number(a.tip) > 0 && <> + {t('tip')} {formatMoney(a.tip, bill.currency)}</>}</span>
            {canRelease && <button type="button" disabled={busy} className={`${greyButton} min-h-11 bg-white`}
              onClick={() => { if (window.confirm(t('releaseConfirm'))) run(async () => { try { await releaseOnline(supabase, a.id) } finally { await refresh() } }) }}>{t('release')}</button>}
          </li>
        ))}
      </ul>
      <ErrorLine error={error} />
    </section>
  )
}

const WORK_EVERY_MS = 30_000

export function OpenOnlineWork({ supabase, branchId, canRefund, onOpen }: { supabase: SupabaseClient; branchId: string; canRefund: boolean; onOpen: (billId: string) => void }) {
  const { t } = useLanguage()
  const load = useCallback(() => loadOpenOnline(supabase, branchId), [supabase, branchId])
  const { data, refresh } = useLive(load)
  const { error, busy, run } = useAction()
  const [settling, setSettling] = useState<string | null>(null)
  const workedAt = useRef(0)
  useEffect(() => {
    if (!data?.due || Date.now() - workedAt.current < WORK_EVERY_MS) return
    workedAt.current = Date.now()
    doOnlineWork(supabase, branchId).then(refresh)
  }, [supabase, branchId, data, refresh])
  if (!data || !data.refunds.length && !data.problems.length) return null
  const show = (billId: string) => <button type="button" className={greyButton} onClick={() => onOpen(billId)}>{t('showBill')}</button>
  return (
    <section className="mb-5 rounded-xl bg-orange-50 p-4 ring-1 ring-orange-300" aria-label={t('onlineOpen')}>
      <h2 className="mb-2 font-semibold text-orange-950">{t('onlineOpen')} ({sum(data.refunds.length, data.problems.length)})</h2>
      <ul className="flex flex-col gap-2">
        {data.refunds.map((r) => (
          <li key={r.id} className="rounded-lg bg-white p-3 ring-1 ring-orange-200">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div>
                <p className="font-medium">{formatMoney(r.amount, r.currency)} · {t('billN').replace('{n}', String(r.bill_no))}{' '}
                  <span className={`rounded-full px-2 py-0.5 text-sm ${r.status === 'failed' ? 'bg-red-100 text-red-900' : 'bg-orange-100 text-orange-900'}`}>{t(r.status === 'failed' ? 'refund_failed' : 'refund_waiting')}</span></p>
                <p className="text-sm">{t(`onlineReason_${r.reason}`)}</p>
                {r.status === 'failed' && <p className="text-sm text-red-800">{t('refundFailedHelp')} {r.tran_ref && <bdi>{r.tran_ref}</bdi>}{r.message && <> · <bdi>{r.message}</bdi></>}</p>}
              </div>
              <div className="flex flex-wrap gap-2">
                {show(r.bill_id)}
                {canRefund && r.status === 'failed' && <button type="button" disabled={busy} className={greenButton}
                  onClick={() => run(async () => { try { await retryOnlineRefund(supabase, r.id); await doOnlineWork(supabase, branchId) } finally { await refresh() } })}>{t('refundTryAgain')}</button>}
                {canRefund && r.status === 'failed' && settling !== r.id && <button type="button" className={greyButton} onClick={() => setSettling(r.id)}>{t('refundSettle')}</button>}
              </div>
            </div>
            {settling === r.id && (
              <ReasonForm help={t('refundSettleHelp')} reasonLabel={t('refundSettleNote')} submitLabel={t('refundSettle')} onCancel={() => setSettling(null)}
                onSubmit={async (note) => { try { await settleOnlineRefund(supabase, r.id, note); setSettling(null) } finally { await refresh() } }} />
            )}
          </li>
        ))}
        {data.problems.map((p) => (
          <li key={p.id} className="flex flex-wrap items-center justify-between gap-2 rounded-lg bg-white p-3 ring-1 ring-red-300">
            <div>
              <p className="font-medium">{t('onlineProblem')} · {formatMoney(p.amount, p.currency)} · {t('billN').replace('{n}', String(p.bill_no))}</p>
              <p className="text-sm text-red-800">{t('onlineProblemHelp')} <bdi>{p.tran_ref}</bdi>{p.message && <> · <bdi>{p.message}</bdi></>}</p>
            </div>
            {show(p.bill_id)}
          </li>
        ))}
      </ul>
      <ErrorLine error={error} />
    </section>
  )
}
