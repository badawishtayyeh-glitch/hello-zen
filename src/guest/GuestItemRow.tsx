// One dish of an order, as guests see it.
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { pickName } from '../auth/workplaces.ts'
import { redButton } from '../org/view.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { names } from '../orders/api.ts'
import { StatusBadge } from '../orders/ui.tsx'
import { guestCancel, type GuestItem } from './api.ts'

export function GuestItemRow({ supabase, phoneKey, item, currency, atCounter = false, refresh }: {
  supabase: SupabaseClient; phoneKey: string; item: GuestItem; currency: string; atCounter?: boolean; refresh: () => Promise<void>
}) {
  const { t, language } = useLanguage()
  const { error, busy, run } = useAction()
  const cancelled = item.status === 'cancelled'
  const name = pickName(names(item), language)
  // Read the orders again after an error too: the kitchen was faster.
  const cancel = () => { if (window.confirm(t('guestConfirmCancel'))) run(async () => { try { await guestCancel(supabase, phoneKey, item.item_id) } finally { await refresh() } }) }
  return (
    <li className="p-3">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <p className={`font-medium ${cancelled ? 'text-slate-500 line-through' : ''}`}>{item.quantity} × {name}</p>
          {item.options.length > 0 && <p className="text-sm text-slate-600">{item.options.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
          {item.note && <p className="text-sm text-amber-900"><bdi>{item.note}</bdi></p>}
        </div>
        <div className="flex shrink-0 flex-col items-end gap-1">
          <span className={`text-sm ${cancelled ? 'text-slate-500 line-through' : ''}`}>{formatMoney(item.line_total, currency)}</span>
          <StatusBadge status={item.status} atCounter={atCounter} />
          {item.can_cancel && <button type="button" disabled={busy} className={redButton} aria-label={`${t('guestCancel')}: ${name}`} onClick={cancel}>{t('guestCancel')}</button>}
        </div>
      </div>
      <ErrorLine error={error} />
    </li>
  )
}
