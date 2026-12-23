// Choosing dishes for a table and sending them to the kitchen. The database
// works out every price; this screen only says which dishes were chosen.
import { useEffect, useMemo, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greyButton } from '../org/view.ts'
import { inputClass, Pills } from '../menu/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { menuErrorKey } from '../menu/useAction.ts'
import type { Table } from '../setup/api.ts'
import { isConnectionError, loadOrderMenu, names, newId, quoteOrder, sendOrder, type BasketLine, type Menu, type MenuItem, type Order, type Quote } from '../orders/api.ts'
import { ConnectionBar } from '../orders/ui.tsx'

type Line = BasketLine & { key: string }
type Problem = { key: TranslationKey; dish: string }

export function OrderTaker({ supabase, branchId, table, order, offline, onClose, onSent }: {
  supabase: SupabaseClient; branchId: string; table: Table; order: Order | null; offline: boolean; onClose: () => void; onSent: () => Promise<void>
}) {
  const { t, language } = useLanguage()
  const [menus, setMenus] = useState<Menu[] | null>(null)
  const [failed, setFailed] = useState(false)
  const [reads, setReads] = useState(0)
  const [menuId, setMenuId] = useState('')
  const [choosing, setChoosing] = useState<MenuItem | null>(null)
  const [lines, setLines] = useState<Line[]>([])
  const [guestName, setGuestName] = useState('')
  const [quoted, setQuoted] = useState<{ lines: Line[]; quote: Quote } | null>(null)
  const [quoteTry, setQuoteTry] = useState(0)
  const [problem, setProblem] = useState<Problem | null>(null)
  const [sending, setSending] = useState(false)
  // Stays the same until the order is surely saved, so that pressing Send
  // again after a lost connection never makes a second order.
  const [submissionId, setSubmissionId] = useState(newId)
  // Sent, but no answer came back. Nothing may change until we know.
  const [unsure, setUnsure] = useState(false)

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

  const dishes = useMemo(() => {
    const all = new Map<string, MenuItem>()
    for (const m of menus ?? []) for (const s of m.sections) for (const i of s.items) all.set(`${m.menu_id} ${i.product_id}`, i)
    return all
  }, [menus])
  const describe = useMemo(() => (err: unknown): Problem => {
    const id = (err as { details?: string })?.details
    const dish = id ? [...dishes.values()].find((d) => d.product_id === id) : undefined
    return { key: isConnectionError(err) ? 'notConnected' : menuErrorKey(err), dish: dish ? pickName(names(dish), language) : '' }
  }, [dishes, language])

  // Ask the database for the total whenever the basket changes.
  useEffect(() => {
    if (!lines.length || unsure) return
    let cancelled = false
    const timer = setTimeout(() => {
      quoteOrder(supabase, branchId, lines)
        .then((quote) => { if (!cancelled) { setQuoted({ lines, quote }); setProblem(null) } })
        .catch((err) => { console.error(err); if (!cancelled) { setProblem(describe(err)); if (!isConnectionError(err)) setReads((n) => n + 1) } })
    }, 250)
    return () => { cancelled = true; clearTimeout(timer) }
    // Not when only the menu was read again: that would ask in a circle.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [supabase, branchId, lines, unsure, quoteTry])

  if (failed && !menus) return <><BackButton onClick={onClose} /><Message kind="error">{t('somethingWentWrong')}</Message></>
  if (!menus) return <p className="text-slate-500">{t('loading')}</p>
  const menu = menus.find((m) => m.menu_id === menuId) ?? menus[0]
  if (!menu) return <><BackButton onClick={onClose} /><Message kind="info">{t('noMenuHere')}</Message></>

  // A total counts only for exactly the basket on the screen.
  const quote = quoted?.lines === lines ? quoted.quote : null
  const change = (next: Line[]) => { setLines(next); setProblem(null); setSubmissionId(newId()) }
  const add = (item: MenuItem, optionIds: string[], note: string, quantity: number) => {
    const same = lines.find((l) => l.menu_id === menu.menu_id && l.product_id === item.product_id && l.note === note
      && l.option_ids.join() === optionIds.join() && l.quantity + quantity <= 99)
    change(same
      ? lines.map((l) => l === same ? { ...l, quantity: l.quantity + quantity } : l)
      : [...lines, { key: newId(), menu_id: menu.menu_id, product_id: item.product_id, option_ids: optionIds, note, quantity }])
    setChoosing(null)
  }
  const setQuantity = (line: Line, quantity: number) => change(quantity < 1 ? lines.filter((l) => l !== line) : lines.map((l) => l === line ? { ...l, quantity } : l))

  async function send() {
    if (!quote) return
    setSending(true)
    setProblem(null)
    try {
      await sendOrder(supabase, {
        branchId, tableId: table.id, items: lines, submissionId,
        orderId: order?.id ?? null, guestName, expectedTotal: quote.total,
      })
      await onSent()
    } catch (err) {
      console.error(err)
      setSending(false)
      const lost = isConnectionError(err)
      setUnsure(lost)
      setProblem(lost ? { key: 'maybeSent', dish: '' } : describe(err))
      if (!lost) setReads((n) => n + 1)
    }
  }
  const leave = () => { if (!lines.length || window.confirm(unsure ? t('confirmLeaveUnsure') : t('confirmLeaveBasket'))) onClose() }
  const locked = sending || unsure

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
                <button type="button" disabled={i.sold_out || locked} onClick={() => setChoosing(i)}
                  className="flex min-h-14 w-full items-center justify-between gap-3 rounded-lg bg-white p-3 text-start ring-1 ring-slate-300 hover:bg-emerald-50 disabled:bg-slate-100 disabled:text-slate-500">
                  <span className="font-medium">{pickName(names(i), language)}</span>
                  <span className="shrink-0 text-sm">{i.sold_out ? t('soldOut') : formatMoney(i.price, menu.currency)}</span>
                </button>
              </li>
            ))}
          </ul>
        </section>
      ))}
      {choosing && <DishForm key={choosing.product_id} item={choosing} currency={menu.currency} onAdd={(o, n, q) => add(choosing, o, n, q)} onClose={() => setChoosing(null)} />}

      {lines.length > 0 && (
        <section className="sticky bottom-0 -mx-2 flex max-h-[65vh] flex-col rounded-t-2xl bg-white p-4 shadow-[0_-4px_16px_rgb(0_0_0/0.15)] ring-1 ring-slate-300" aria-label={t('basket')}>
          <h3 className="mb-2 text-lg font-semibold">{t('basket')}</h3>
          <div className="min-h-0 overflow-auto">
          <ul className="mb-3 divide-y divide-slate-100">
            {lines.map((l, n) => {
              const dish = dishes.get(`${l.menu_id} ${l.product_id}`)
              const name = dish ? pickName(names(dish), language) : '?'
              const chosen = dish?.option_groups.flatMap((g) => g.options).filter((o) => l.option_ids.includes(o.option_id)) ?? []
              return (
                <li key={l.key} className="flex flex-wrap items-center justify-end gap-x-2 gap-y-1 py-2">
                  <div className="min-w-0 grow basis-full sm:basis-0">
                    <p className="font-medium">{name}</p>
                    {chosen.length > 0 && <p className="text-sm text-slate-600">{chosen.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
                    {l.note && <p className="text-sm font-medium text-amber-900"><bdi>{l.note}</bdi></p>}
                  </div>
                  <div className="flex shrink-0 items-center gap-1">
                    <StepButton label={`${t('oneLess')}: ${name}`} disabled={locked} onClick={() => setQuantity(l, l.quantity - 1)}>−</StepButton>
                    <span className="w-7 text-center font-semibold">{l.quantity}</span>
                    <StepButton label={`${t('oneMore')}: ${name}`} disabled={locked || l.quantity >= 99} onClick={() => setQuantity(l, l.quantity + 1)}>+</StepButton>
                    <span className="w-24 text-end text-sm">{quote && formatMoney(quote.lines[n].line_total, quote.currency)}</span>
                  </div>
                </li>
              )
            })}
          </ul>
          {!order && <Field label={t('guestNameOptional')} value={guestName} maxLength={40} disabled={locked} onChange={(e) => { setGuestName(e.target.value); setSubmissionId(newId()) }} />}
          {quote && (
            <dl className="mb-3 grid grid-cols-[1fr_auto] gap-y-1 text-sm">
              <dt>{t('subtotal')}</dt><dd className="text-end">{formatMoney(quote.subtotal, quote.currency)}</dd>
              <dt>{t('serviceCharge')} (<span dir="ltr">{quote.service_percent}%</span>)</dt><dd className="text-end">{formatMoney(quote.service_charge, quote.currency)}</dd>
              <dt>{t('salesTax')} (<span dir="ltr">{quote.tax_percent}%</span>)</dt><dd className="text-end">{formatMoney(quote.tax, quote.currency)}</dd>
            </dl>
          )}
          </div>
          <p className="flex justify-between border-t border-slate-200 py-2 font-bold"><span>{t('total')}</span><span>{quote ? formatMoney(quote.total, quote.currency) : '…'}</span></p>
          {problem && <Message kind="error">{problem.dish && <><bdi>{problem.dish}</bdi>: </>}{t(problem.key)}</Message>}
          {problem && !quote && !unsure && <button type="button" className={`${greyButton} mb-3`} onClick={() => setQuoteTry((n) => n + 1)}>{t('tryAgain')}</button>}
          <Button type="button" busy={sending} busyLabel={t('sending')} disabled={!quote} onClick={send}>{unsure ? t('sendAgain') : t('sendToKitchen')}</Button>
        </section>
      )}
    </div>
  )
}

function BackButton({ onClick }: { onClick: () => void }) {
  const { t } = useLanguage()
  return <button type="button" className={`${greyButton} mb-3`} onClick={onClick}>{t('back')}</button>
}

function StepButton({ label, children, disabled, onClick }: { label: string; children: string; disabled: boolean; onClick: () => void }) {
  return <button type="button" aria-label={label} disabled={disabled} onClick={onClick} className="h-10 w-10 rounded-full text-xl font-bold ring-1 ring-slate-300 hover:bg-slate-50 disabled:opacity-50">{children}</button>
}

function DishForm({ item, currency, onAdd, onClose }: {
  item: MenuItem; currency: string; onAdd: (optionIds: string[], note: string, quantity: number) => void; onClose: () => void
}) {
  const { t, language } = useLanguage()
  // Start with the menu's own defaults, as far as they are available.
  const [chosen, setChosen] = useState<Record<string, string[]>>(() => Object.fromEntries(item.option_groups.map((g) =>
    [g.option_group_id, g.options.filter((o) => o.is_default && !o.sold_out).slice(0, g.max_choices).map((o) => o.option_id)])))
  const [note, setNote] = useState('')
  const [quantity, setQuantity] = useState(1)
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [onClose])
  const complete = item.option_groups.every((g) => chosen[g.option_group_id].length >= g.min_choices)
  function toggle(g: MenuItem['option_groups'][number], id: string) {
    const now = chosen[g.option_group_id]
    const next = now.includes(id) ? (g.max_choices === 1 && g.min_choices === 1 ? now : now.filter((x) => x !== id))
      : g.max_choices === 1 ? [id] : now.length < g.max_choices ? [...now, id] : now
    setChosen({ ...chosen, [g.option_group_id]: next })
  }
  // In the menu's order, so that equal choices become one line.
  const optionIds = item.option_groups.flatMap((g) => g.options).map((o) => o.option_id).filter((id) => Object.values(chosen).some((c) => c.includes(id)))
  const name = pickName(names(item), language)
  return (
    <div className="fixed inset-0 z-40 flex items-end justify-center bg-black/40 sm:items-center sm:p-4" onClick={(e) => { if (e.target === e.currentTarget) onClose() }}>
      <form role="dialog" aria-modal="true" aria-label={name} className="max-h-[90vh] w-full max-w-md overflow-auto rounded-t-2xl bg-white p-5 sm:rounded-2xl"
        onSubmit={(e) => { e.preventDefault(); if (complete) onAdd(optionIds, note.trim(), quantity) }}>
        <h3 className="mb-3 text-xl font-bold">{name}</h3>
        {item.option_groups.map((g) => {
          const count = chosen[g.option_group_id].length
          return (
            <fieldset key={g.option_group_id} className="mb-4">
              <legend className="mb-1 font-semibold">{pickName(names(g), language)}{' '}
                <span className={`text-sm font-normal ${count < g.min_choices ? 'text-red-700' : 'text-slate-500'}`}>
                  {g.min_choices === g.max_choices ? t('chooseExactly').replace('{n}', String(g.min_choices))
                    : g.min_choices ? t('chooseBetween').replace('{a}', String(g.min_choices)).replace('{b}', String(g.max_choices))
                      : t('chooseUpTo').replace('{n}', String(g.max_choices))}
                </span>
              </legend>
              {g.options.map((o) => {
                const on = chosen[g.option_group_id].includes(o.option_id)
                return (
                  <label key={o.option_id} className={`flex min-h-11 items-center justify-between gap-3 border-b border-slate-100 ${o.sold_out ? 'text-slate-400' : ''}`}>
                    <span className="flex items-center gap-2">
                      <input type={g.max_choices === 1 ? 'radio' : 'checkbox'} className="h-5 w-5 accent-emerald-600" checked={on}
                        disabled={o.sold_out || (!on && g.max_choices > 1 && count >= g.max_choices)}
                        onChange={() => toggle(g, o.option_id)} onClick={() => { if (on && g.max_choices === 1) toggle(g, o.option_id) }} />
                      {pickName(names(o), language)}
                    </span>
                    <span className="text-sm">{o.sold_out ? t('soldOut') : Number(o.price) > 0 && `+ ${formatMoney(o.price, currency)}`}</span>
                  </label>
                )
              })}
            </fieldset>
          )
        })}
        <label className="mb-4 block"><span className="mb-1 block text-sm font-medium text-slate-700">{t('noteForKitchen')}</span>
          <input className={inputClass} maxLength={200} value={note} onChange={(e) => setNote(e.target.value)} />
        </label>
        <div className="mb-4 flex items-center gap-3">
          <StepButton label={t('oneLess')} disabled={quantity <= 1} onClick={() => setQuantity(quantity - 1)}>−</StepButton>
          <span className="w-8 text-center text-lg font-semibold" aria-live="polite">{quantity}</span>
          <StepButton label={t('oneMore')} disabled={quantity >= 99} onClick={() => setQuantity(quantity + 1)}>+</StepButton>
        </div>
        <div className="flex gap-3">
          <Button type="submit" disabled={!complete}>{t('addToBasket')}</Button>
          <Button type="button" variant="secondary" onClick={onClose}>{t('cancel')}</Button>
        </div>
      </form>
    </div>
  )
}
