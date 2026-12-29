// Small building blocks shared by the bill, payment and cash screens.
import { useState, type ReactNode } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field } from '../components/ui.tsx'
import { Icon } from '../components/icons.tsx'
import { pickName, type Names } from '../auth/workplaces.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { names } from '../orders/api.ts'
import { parseAmount, type BillStatus, type PayLine } from './api.ts'

export type BillPlace = { brand: Names; branch: Names }

const billStatusStyle: Record<BillStatus, string> = {
  open: 'bg-amber-100 text-amber-900', paying: 'bg-sky-100 text-sky-900', paid: 'bg-emerald-100 text-emerald-900',
  uncollected: 'bg-red-100 text-red-900', cancelled: 'bg-ink-200 text-ink-700',
}
export function BillBadge({ status }: { status: BillStatus }) {
  const { t } = useLanguage()
  return <span className={`rounded-full px-3 py-0.5 text-sm font-medium ${billStatusStyle[status]}`}>{t(`bill_${status}`)}</span>
}

// Large buttons of which one is chosen.
export function Choices<T extends string>({ label, value, options, onChange, disabled }: {
  label: string; value: T; options: [T, string][]; onChange: (v: T) => void; disabled?: boolean
}) {
  return (
    <fieldset className="mb-4" disabled={disabled}>
      <legend className="mb-1.5 text-sm text-ink-600">{label}</legend>
      <div className="flex flex-wrap gap-2">
        {options.map(([id, text]) => (
          <button key={id} type="button" aria-pressed={value === id} onClick={() => onChange(id)}
            className={`flex min-h-11 items-center gap-2 rounded-lg px-4 font-medium ring-inset disabled:opacity-60 ${value === id ? 'bg-brand-100 text-brand-900 ring-2 ring-brand-700' : 'bg-white text-ink-700 ring-1 ring-ink-300 hover:bg-ink-50'}`}>
            {value === id && <Icon name="check" className="h-4 w-4" />}{text}</button>
        ))}
      </div>
    </fieldset>
  )
}

// Choosing dishes and quantities. taken: pieces that can no longer be chosen.
export function PiecePicker({ lines, taken, value, onChange, disabled }: {
  lines: PayLine[]; taken: Record<string, number>; value: Record<string, number>; onChange: (v: Record<string, number>) => void; disabled?: boolean
}) {
  const { t, language } = useLanguage()
  const step = 'h-11 w-11 rounded-full bg-white text-xl font-bold text-brand-800 ring-1 ring-ink-300 disabled:opacity-40'
  return (
    <ul className="mb-4 divide-y divide-ink-200 rounded-xl bg-white ring-1 ring-ink-200">
      {lines.map((l) => {
        const id = l.order_item_id, free = l.quantity - (taken[id] ?? 0), chosen = Math.min(value[id] ?? 0, free)
        const name = pickName(names(l), language)
        return (
          <li key={id} className="flex items-center justify-between gap-2 p-2">
            <span className={free ? '' : 'text-ink-500 line-through'}>{name} <span className="text-sm text-ink-600">{t('ofN').replace('{n}', String(free))}</span></span>
            {free > 0 && (
              <span className="flex shrink-0 items-center gap-2">
                <button type="button" className={step} disabled={disabled || !chosen} aria-label={`${t('fewer')}: ${name}`} onClick={() => onChange({ ...value, [id]: chosen - 1 })}>−</button>
                <span className="w-6 text-center font-bold">{chosen}</span>
                <button type="button" className={step} disabled={disabled || chosen >= free} aria-label={`${t('more')}: ${name}`} onClick={() => onChange({ ...value, [id]: chosen + 1 })}>+</button>
              </span>
            )}
          </li>
        )
      })}
    </ul>
  )
}

export function AmountField({ label, value, onChange, required = true, disabled }: {
  label: string; value: string; onChange: (v: string) => void; required?: boolean; disabled?: boolean
}) {
  return <Field label={label} value={value} inputMode="decimal" dir="ltr" autoComplete="off" required={required} disabled={disabled} onChange={(e) => onChange(e.target.value)} />
}

// A small form that asks for an amount (optional) and a reason, then acts.
export function ReasonForm({ help, amountLabel, reasonLabel, reasonRequired = true, submitLabel, onSubmit, onCancel, children }: {
  help?: ReactNode; amountLabel?: string; reasonLabel?: string; reasonRequired?: boolean; submitLabel: string
  onSubmit: (reason: string, amount: number) => Promise<void>; onCancel?: () => void; children?: ReactNode
}) {
  const { t } = useLanguage()
  const [reason, setReason] = useState('')
  const [amount, setAmount] = useState('')
  const [invalid, setInvalid] = useState<TranslationKey | null>(null)
  const { error, busy, run } = useAction()
  return (
    <form className="my-3 rounded-xl bg-ink-50 p-4 ring-1 ring-ink-200" onSubmit={(e) => {
      e.preventDefault()
      const x = amountLabel ? parseAmount(amount) : 0
      if (x === null) { setInvalid('errAmount'); return }
      setInvalid(null)
      run(() => onSubmit(reason.trim(), x))
    }}>
      {help && <p className="mb-3 text-sm text-ink-700">{help}</p>}
      {children}
      {amountLabel && <AmountField label={amountLabel} value={amount} onChange={setAmount} />}
      {reasonLabel && <Field label={reasonLabel} value={reason} maxLength={200} required={reasonRequired} onChange={(e) => setReason(e.target.value)} />}
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{submitLabel}</Button>
        {onCancel && <Button type="button" variant="secondary" onClick={onCancel}>{t('back')}</Button>}
      </div>
      <ErrorLine error={invalid ?? error} />
    </form>
  )
}
