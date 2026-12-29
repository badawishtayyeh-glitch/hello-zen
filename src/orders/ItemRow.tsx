// One dish of an order, as staff see it: its step, serving and cancelling.
import { useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greyButton, redButton } from '../org/view.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { useAction } from '../menu/useAction.ts'
import { cancelItems, moveItems, names, type PagerItem } from './api.ts'
import { StatusBadge } from './ui.tsx'

type Item = PagerItem   // what a table's and a counter's items have in common

export function ItemRow({ supabase, item, currency, canTake, canCancelStarted, atCounter = false, refresh }: {
  supabase: SupabaseClient; item: Item; currency: string; canTake: boolean; canCancelStarted: boolean; atCounter?: boolean; refresh: () => Promise<void>
}) {
  const { t, language } = useLanguage()
  const [cancelling, setCancelling] = useState(false)
  const [reason, setReason] = useState('')
  const { error, busy, run } = useAction()
  const act = (fn: () => Promise<void>) => run(async () => { try { await fn() } finally { await refresh() } })
  const cancelled = item.status === 'cancelled'
  const early = item.status === 'sent' || item.status === 'waiting_payment'
  const mayCancel = !cancelled && canTake && (early || canCancelStarted)
  const name = pickName(names(item), language)
  return (
    <li className="p-3">
      <div className="flex items-start justify-between gap-3">
        <div>
          <p className={`font-medium ${cancelled ? 'text-ink-500 line-through' : ''}`}>{item.quantity} × {name}</p>
          {item.options.length > 0 && <p className="text-sm text-ink-600">{item.options.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
          {item.note && <p className="text-sm font-medium text-orange-900"><bdi>{item.note}</bdi></p>}
        </div>
        <div className="shrink-0 text-end">
          <p className={`text-sm ${cancelled ? 'text-ink-500 line-through' : ''}`}>{formatMoney(item.line_total, currency)}</p>
          <StatusBadge status={item.status} atCounter={atCounter} />
        </div>
      </div>
      {canTake && !cancelling && (
        <div className="mt-2 flex flex-wrap gap-2">
          {item.status === 'ready' && <button type="button" disabled={busy} className="min-h-10 rounded-lg bg-brand px-4 font-semibold text-ink-900 disabled:opacity-60" onClick={() => act(() => moveItems(supabase, [item.id], 'ready', 'served'))}>{t(atCounter ? 'markCollected' : 'markServed')}</button>}
          {item.status === 'served' && <button type="button" disabled={busy} className={greyButton} onClick={() => act(() => moveItems(supabase, [item.id], 'served', 'ready'))}>{t(atCounter ? 'undoCollected' : 'undoServed')}</button>}
          {mayCancel && <button type="button" className={`${redButton} first:-ms-3`} aria-label={`${t('cancelItem')}: ${name}`} onClick={() => setCancelling(true)}>{t('cancelItem')}</button>}
        </div>
      )}
      <ErrorLine error={error} />
      {cancelling && !cancelled && (
        <form className="mt-3 rounded-xl bg-ink-50 p-3" onSubmit={(e) => { e.preventDefault(); act(async () => { await cancelItems(supabase, [item.id], reason); setCancelling(false) }) }}>
          {!early && <p className="mb-2 text-sm text-orange-900">{t('alreadyStartedWarning')}</p>}
          <div className="mb-2 flex flex-wrap gap-2">
            {([t('reasonChangedMind'), t('reasonMistake')]).map((r) => <button key={r} type="button" className={`${greyButton} bg-white`} onClick={() => setReason(r)}>{r}</button>)}
          </div>
          <Field label={t('cancelReason')} value={reason} maxLength={200} required={item.status !== 'waiting_payment'} onChange={(e) => setReason(e.target.value)} />
          <div className="flex gap-3">
            <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('confirmCancelItem')}</Button>
            <Button type="button" variant="secondary" onClick={() => setCancelling(false)}>{t('keepItem')}</Button>
          </div>
        </form>
      )}
    </li>
  )
}
