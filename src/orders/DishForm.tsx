// Choosing one dish: its options, a note and how many. Used by staff and guests.
import { useEffect, useState, type ReactNode } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, inputClass } from '../components/ui.tsx'
import { Icon } from '../components/icons.tsx'
import { pickName } from '../auth/workplaces.ts'
import { formatMoney } from '../menu/api.ts'
import { names, type MenuItem } from './api.ts'

export function StepButton({ label, children, disabled, onClick }: { label: string; children: string; disabled: boolean; onClick: () => void }) {
  return <button type="button" aria-label={label} disabled={disabled} onClick={onClick} className="h-11 w-11 rounded-full text-xl font-semibold text-brand-800 ring-1 ring-inset ring-ink-300 hover:bg-ink-50 disabled:opacity-50">{children}</button>
}

// children: more about the dish, above its options (the guest page).
// max: the most of one dish in one go.
export function DishForm({ item, currency, max = 99, canAdd = true, children, onAdd, onClose }: {
  item: MenuItem; currency: string; max?: number; canAdd?: boolean; children?: ReactNode; onAdd: (optionIds: string[], note: string, quantity: number) => void; onClose: () => void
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
      <form role="dialog" aria-modal="true" aria-label={name} className="max-h-[90dvh] w-full max-w-lg overflow-auto rounded-t-2xl bg-white p-5 pb-0 sm:rounded-2xl"
        onSubmit={(e) => { e.preventDefault(); if (complete && canAdd) onAdd(optionIds, note.trim(), quantity) }}>
        <div className="mb-2 flex items-start justify-between gap-3">
          <h3 className="pt-1.5 text-2xl leading-tight font-semibold text-ink-900">{name}</h3>
          <button type="button" aria-label={canAdd ? t('cancel') : t('back')} onClick={onClose} className="-me-2 flex h-11 w-11 shrink-0 items-center justify-center rounded-full text-ink-600 hover:bg-ink-100"><Icon name="close" className="h-6 w-6" /></button>
        </div>
        {children}
        {item.option_groups.map((g) => {
          const count = chosen[g.option_group_id].length
          return (
            <fieldset key={g.option_group_id} className="mb-4">
              <legend className="mb-1 font-semibold">{pickName(names(g), language)}{' '}
                <span className={`text-sm font-normal ${count < g.min_choices ? 'text-red-700' : 'text-ink-500'}`}>
                  {g.min_choices === g.max_choices ? t('chooseExactly').replace('{n}', String(g.min_choices))
                    : g.min_choices ? t('chooseBetween').replace('{a}', String(g.min_choices)).replace('{b}', String(g.max_choices))
                      : t('chooseUpTo').replace('{n}', String(g.max_choices))}
                </span>
              </legend>
              {g.options.map((o) => {
                const on = chosen[g.option_group_id].includes(o.option_id)
                return (
                  <label key={o.option_id} className={`flex min-h-11 items-center justify-between gap-3 border-b border-ink-100 ${o.sold_out ? 'text-ink-500' : ''}`}>
                    <span className="flex items-center gap-2">
                      <input type={g.max_choices === 1 ? 'radio' : 'checkbox'} className="h-5 w-5 accent-brand-600" checked={on}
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
        {canAdd && <>
        <label className="mb-4 block"><span className="mb-1 block text-sm font-medium text-ink-700">{t('noteForKitchen')}</span>
          <input className={inputClass} maxLength={200} value={note} onChange={(e) => setNote(e.target.value)} />
        </label>
        </>}
        <div className="sticky bottom-0 -mx-5 flex items-center gap-4 border-t border-ink-200 bg-white px-5 py-3 pb-[max(0.75rem,env(safe-area-inset-bottom))]">
          {canAdd ? (
            <>
              <div className="flex shrink-0 items-center gap-1">
                <StepButton label={t('oneLess')} disabled={quantity <= 1} onClick={() => setQuantity(quantity - 1)}>−</StepButton>
                <span className="w-8 text-center text-lg font-semibold" aria-live="polite">{quantity}</span>
                <StepButton label={t('oneMore')} disabled={quantity >= max} onClick={() => setQuantity(quantity + 1)}>+</StepButton>
              </div>
              <Button block type="submit" disabled={!complete || item.sold_out}>{t('addToBasket')}</Button>
            </>
          ) : <Button block type="button" variant="secondary" onClick={onClose}>{t('back')}</Button>}
        </div>
      </form>
    </div>
  )
}
