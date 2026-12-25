// Guests of a table who asked to pay on their phone. A request is only a
// message: staff still take the payment.
import { useLanguage } from '../i18n/useLanguage.ts'
import { formatMoney } from '../menu/api.ts'
import { pickName } from '../auth/workplaces.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { greyButton } from '../org/view.ts'
import { names, type PayRequest, type TableSession } from '../orders/api.ts'

export function PayRequests({ session, canManage, onOpen, onDone }: {
  session: TableSession; canManage: boolean
  onOpen?: (r: PayRequest) => Promise<void>; onDone: (r: PayRequest) => Promise<void>
}) {
  const { t, language } = useLanguage()
  const { error, busy, run } = useAction()
  if (!session.requests.length) return null
  const currency = session.orders[0]?.currency ?? 'JOD'
  const items = session.orders.flatMap((o) => o.items)
  const dishes = (r: PayRequest) => r.items?.map((p) => {
    const i = items.find((x) => x.id === p.order_item_id)
    return `${p.quantity} × ${i ? pickName(names(i), language) : '?'}`
  }).join(language === 'ar' ? '، ' : ', ')
  return (
    <section aria-label={t('wantsToPay')} className="mb-4 rounded-xl bg-violet-50 p-4 ring-1 ring-violet-300">
      <h3 className="mb-2 font-semibold text-violet-950">{t('wantsToPay')}</h3>
      <ul className="flex flex-col gap-3">
        {session.requests.map((r) => {
          const guest = session.orders.find((o) => o.phone?.id === r.guest_session_id && o.guest_name)?.guest_name
          return (
            <li key={r.id} className="flex flex-wrap items-center justify-between gap-2">
              <div>
                <p className="font-medium">{guest && <><bdi>{guest}</bdi> · </>}{t(`method_${r.method}`)} · {formatMoney(r.amount, currency)}
                  {Number(r.tip) > 0 && <> + {t('tip')} {formatMoney(r.tip, currency)}</>}</p>
                {r.items && <p className="text-sm text-slate-700">{dishes(r)}</p>}
              </div>
              {canManage && (
                <div className="flex flex-wrap gap-2">
                  {onOpen && <button type="button" disabled={busy} className="min-h-11 rounded-lg bg-violet-700 px-4 font-semibold text-white disabled:opacity-60" onClick={() => run(() => onOpen(r))}>{t('showBill')}</button>}
                  <button type="button" disabled={busy} className={`${greyButton} min-h-11 bg-white`} onClick={() => run(() => onDone(r))}>{t('requestDone')}</button>
                </div>
              )}
            </li>
          )
        })}
      </ul>
      <ErrorLine error={error} />
    </section>
  )
}
