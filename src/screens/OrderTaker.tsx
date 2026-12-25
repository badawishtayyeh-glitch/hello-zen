// Staff choose dishes for a table and send them to the kitchen.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greyButton } from '../org/view.ts'
import { Pills } from '../menu/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import type { Table } from '../setup/api.ts'
import { loadOrderMenu, names, quoteOrder, sendOrder, type BasketLine, type Menu, type MenuItem, type Order } from '../orders/api.ts'
import { BasketView } from '../orders/BasketView.tsx'
import { DishForm } from '../orders/DishForm.tsx'
import { ConnectionBar } from '../orders/ui.tsx'
import { useBasket } from '../orders/useBasket.ts'

export function OrderTaker({ supabase, branchId, table, order, offline, onClose, onSent }: {
  supabase: SupabaseClient; branchId: string; table: Table; order: Order | null; offline: boolean; onClose: () => void; onSent: () => Promise<void>
}) {
  const { t, language } = useLanguage()
  const [menus, setMenus] = useState<Menu[] | null>(null)
  const [failed, setFailed] = useState(false)
  const [reads, setReads] = useState(0)
  const [menuId, setMenuId] = useState('')
  const [choosing, setChoosing] = useState<MenuItem | null>(null)

  useEffect(() => {
    let cancelled = false
    loadOrderMenu(supabase, branchId)
      .then((m) => {
        if (cancelled) return
        setMenus([...m].sort((a, b) => Number(b.active_now) - Number(a.active_now)))
        setFailed(false)
      })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, branchId, reads])

  const quote = useCallback((items: BasketLine[]) => quoteOrder(supabase, branchId, items), [supabase, branchId])
  const basket = useBasket({
    menus, quote, onSent, onRefused: () => setReads((n) => n + 1),
    send: (v) => sendOrder(supabase, { ...v, branchId, tableId: table.id, orderId: order?.id ?? null }),
  })

  if (failed && !menus) return <><BackButton onClick={onClose} /><Message kind="error">{t('somethingWentWrong')}</Message></>
  if (!menus) return <p className="text-slate-500">{t('loading')}</p>
  const menu = menus.find((m) => m.menu_id === menuId) ?? menus[0]
  if (!menu) return <><BackButton onClick={onClose} /><Message kind="info">{t('noMenuHere')}</Message></>
  const leave = () => { if (!basket.lines.length || window.confirm(basket.unsure ? t('confirmLeaveUnsure') : t('confirmLeaveBasket'))) onClose() }

  return (
    <div>
      <ConnectionBar offline={offline} />
      <BackButton onClick={leave} />
      <h2 className="mb-3 text-2xl font-bold">
        {t('tableN').replace('{name}', `\u2068${table.name}\u2069`)} · {order ? t('addToOrder').replace('{n}', String(order.order_no)) : t('newOrder')}
      </h2>
      {menus.length > 1 && (
        <Pills value={menu.menu_id} onChange={setMenuId}
          options={menus.map((m) => [m.menu_id, `${pickName(names(m), language)}${m.active_now ? '' : ` (${t('notNow')})`}`])} />
      )}
      {menu.sections.map((s) => (
        <section key={s.category_id} className="mb-4">
          <h3 className="mb-2 font-semibold">{pickName(names(s), language)}</h3>
          <ul className="grid gap-2 sm:grid-cols-2">
            {s.items.map((i) => (
              <li key={i.product_id}>
                <button type="button" disabled={i.sold_out || basket.locked} onClick={() => setChoosing(i)}
                  className="flex min-h-14 w-full items-center justify-between gap-3 rounded-lg bg-white p-3 text-start ring-1 ring-slate-300 hover:bg-emerald-50 disabled:bg-slate-100 disabled:text-slate-500">
                  <span className="font-medium">{pickName(names(i), language)}</span>
                  <span className="shrink-0 text-sm">{i.sold_out ? t('soldOut') : formatMoney(i.price, menu.currency)}</span>
                </button>
              </li>
            ))}
          </ul>
        </section>
      ))}
      {choosing && <DishForm key={choosing.product_id} item={choosing} currency={menu.currency} onClose={() => setChoosing(null)}
        onAdd={(o, n, q) => { basket.add(menu.menu_id, choosing, o, n, q); setChoosing(null) }} />}
      {basket.lines.length > 0 && (
        <section className="sticky bottom-0 -mx-2 flex max-h-[65vh] flex-col rounded-t-2xl bg-white p-4 shadow-[0_-4px_16px_rgb(0_0_0/0.15)] ring-1 ring-slate-300" aria-label={t('basket')}>
          <h3 className="mb-2 text-lg font-semibold">{t('basket')}</h3>
          <BasketView basket={basket} nameLabel={order ? undefined : t('guestNameOptional')} sendLabel={t('sendToKitchen')} />
        </section>
      )}
    </div>
  )
}

function BackButton({ onClick }: { onClick: () => void }) {
  const { t } = useLanguage()
  return <button type="button" className={`${greyButton} mb-3`} onClick={onClick}>{t('back')}</button>
}
