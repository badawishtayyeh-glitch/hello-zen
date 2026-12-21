// Small building blocks shared by the menu and price screens.
import { type ReactNode, type SelectHTMLAttributes, type TextareaHTMLAttributes } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { pickName } from '../auth/workplaces.ts'
import { Message } from '../components/ui.tsx'
import type { Branch, Brand } from '../org/api.ts'

export const inputClass = 'w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-base outline-none focus:border-emerald-600 focus:ring-2 focus:ring-emerald-100'

export function Select({ label, children, ...rest }: { label: string; children: ReactNode } & SelectHTMLAttributes<HTMLSelectElement>) {
  return (
    <label className="mb-4 block">
      <span className="mb-1 block text-sm font-medium text-slate-700">{label}</span>
      <select {...rest} className={inputClass}>{children}</select>
    </label>
  )
}

export function TextArea({ label, ...rest }: { label: string } & TextareaHTMLAttributes<HTMLTextAreaElement>) {
  return (
    <label className="mb-4 block">
      <span className="mb-1 block text-sm font-medium text-slate-700">{label}</span>
      <textarea rows={2} {...rest} className={inputClass} />
    </label>
  )
}

export function Check({ label, checked, onChange, disabled }: { label: ReactNode; checked: boolean; onChange: (v: boolean) => void; disabled?: boolean }) {
  return (
    <label className="flex items-center gap-2 text-sm">
      <input type="checkbox" className="h-4 w-4 accent-emerald-600" checked={checked} disabled={disabled}
        onChange={(e) => onChange(e.target.checked)} />
      <span>{label}</span>
    </label>
  )
}

// Pills to switch between parts of one tab.
export function Pills<T extends string>({ value, options, onChange }: { value: T; options: [T, string][]; onChange: (v: T) => void }) {
  return (
    <div className="mb-4 flex flex-wrap gap-2">
      {options.map(([id, label]) => (
        <button key={id} type="button" onClick={() => onChange(id)} aria-pressed={value === id}
          className={`rounded-lg px-3 py-1 text-sm font-medium ring-1 ${value === id ? 'bg-emerald-50 text-emerald-800 ring-emerald-300' : 'text-slate-600 ring-slate-200 hover:bg-slate-50'}`}>
          {label}
        </button>
      ))}
    </div>
  )
}

export function BrandPicker({ brands, value, onChange }: { brands: Brand[]; value: string; onChange: (id: string) => void }) {
  const { t, language } = useLanguage()
  if (brands.length <= 1) return null
  return (
    <Select label={t('brand')} value={value} onChange={(e) => onChange(e.target.value)}>
      {brands.map((b) => <option key={b.id} value={b.id}>{pickName({ en: b.name_en, ar: b.name_ar }, language)}</option>)}
    </Select>
  )
}

export function BranchPicker({ branches, brands, value, onChange }: { branches: Branch[]; brands: Brand[]; value: string; onChange: (id: string) => void }) {
  const { t, language } = useLanguage()
  if (branches.length <= 1) return null
  return (
    <Select label={t('branch')} value={value} onChange={(e) => onChange(e.target.value)}>
      {brands.map((b) => {
        const list = branches.filter((x) => x.brand_id === b.id)
        if (!list.length) return null
        return (
          <optgroup key={b.id} label={pickName({ en: b.name_en, ar: b.name_ar }, language)}>
            {list.map((x) => <option key={x.id} value={x.id}>{pickName({ en: x.name_en, ar: x.name_ar }, language)}</option>)}
          </optgroup>
        )
      })}
    </Select>
  )
}

export function ErrorLine({ error }: { error: TranslationKey | null }) {
  const { t } = useLanguage()
  return error ? <div className="mt-2"><Message kind="error">{t(error)}</Message></div> : null
}
