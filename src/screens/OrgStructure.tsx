// Brands and branches of a restaurant group: list, add, edit, archive.
// Buttons appear only when the person's role allows them; the database
// checks again on every save.
import { useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import {
  archiveBranch, archiveBrand, createBranch, createBrand, nameProblem, renameBrand, updateBranch,
  type Branch, type BranchInput, type Brand, type Org,
} from '../org/api.ts'

function errorKey(err: unknown): TranslationKey {
  const code = (err as { code?: string })?.code
  if (code === '42501' || (err as Error)?.message === 'Not allowed') return 'notAllowed'
  return 'somethingWentWrong'
}

const smallButton = 'rounded-full border px-3 py-1 text-sm font-medium'
const greenButton = `${smallButton} border-emerald-600 text-emerald-700 hover:bg-emerald-600 hover:text-white`
const greyButton = `${smallButton} border-slate-300 text-slate-700 hover:bg-slate-50`
const redButton = `${smallButton} border-red-200 text-red-700 hover:bg-red-50`

function PlaceForm({ initial, withDetails, onSave, onCancel }: {
  initial: BranchInput; withDetails: boolean; onSave: (v: BranchInput) => Promise<void>; onCancel: () => void
}) {
  const { t } = useLanguage()
  const [v, setV] = useState(initial)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<TranslationKey | null>(null)
  const set = (k: keyof BranchInput) => (e: { target: { value: string } }) => setV({ ...v, [k]: e.target.value })

  async function submit(e: FormEvent) {
    e.preventDefault()
    const problem = nameProblem(v.nameEn, v.nameAr)
    if (problem) return setError(problem)
    setBusy(true)
    setError(null)
    try {
      await onSave(v)
    } catch (err) {
      console.error(err)
      setError(errorKey(err))
      setBusy(false)
    }
  }

  return (
    <form onSubmit={submit} className="mt-3 rounded-xl bg-slate-50 p-4">
      {error && <Message kind="error">{t(error)}</Message>}
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" value={v.nameEn} onChange={set('nameEn')} />
        <Field label={t('nameAr')} dir="rtl" value={v.nameAr} onChange={set('nameAr')} />
        {withDetails && <Field label={t('city')} value={v.city} onChange={set('city')} />}
        {withDetails && <Field label={t('phone')} dir="ltr" type="tel" value={v.phone} onChange={set('phone')} />}
      </div>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}

const empty: BranchInput = { nameEn: '', nameAr: '', city: '', phone: '' }

function BranchRow({ supabase, branch, perms, readOnly, onChanged }: {
  supabase: SupabaseClient; branch: Branch; perms: Set<string>; readOnly: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [editing, setEditing] = useState(false)
  const [error, setError] = useState<TranslationKey | null>(null)

  async function archive() {
    if (!window.confirm(t('confirmArchiveBranch'))) return
    try { await archiveBranch(supabase, branch.id); onChanged() } catch (err) { console.error(err); setError(errorKey(err)) }
  }

  return (
    <li className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <p className="font-medium">{pickName({ en: branch.name_en, ar: branch.name_ar }, language)}</p>
          <p className="text-sm text-slate-500">{[branch.city, branch.phone].filter(Boolean).join(' · ')}</p>
        </div>
        {!readOnly && !editing && (
          <div className="flex gap-2">
            {perms.has('branch.edit') && <button type="button" className={greyButton} onClick={() => setEditing(true)}>{t('edit')}</button>}
            {perms.has('branch.archive') && <button type="button" className={redButton} onClick={archive}>{t('archive')}</button>}
          </div>
        )}
      </div>
      {error && <div className="mt-2"><Message kind="error">{t(error)}</Message></div>}
      {editing && (
        <PlaceForm withDetails
          initial={{ nameEn: branch.name_en ?? '', nameAr: branch.name_ar ?? '', city: branch.city ?? '', phone: branch.phone ?? '' }}
          onCancel={() => setEditing(false)}
          onSave={async (v) => { await updateBranch(supabase, branch.id, v); setEditing(false); onChanged() }} />
      )}
    </li>
  )
}

function BrandCard({ supabase, customerId, currency, brand, branches, perms, readOnly, onChanged }: {
  supabase: SupabaseClient; customerId: string; currency: string; brand: Brand; branches: Branch[]
  perms: Set<string>; readOnly: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [mode, setMode] = useState<'view' | 'rename' | 'addBranch'>('view')
  const [error, setError] = useState<TranslationKey | null>(null)

  async function archive() {
    if (branches.length > 0) return setError('archiveBrandHasBranches')
    if (!window.confirm(t('confirmArchiveBrand'))) return
    try { await archiveBrand(supabase, brand.id); onChanged() } catch (err) { console.error(err); setError(errorKey(err)) }
  }

  return (
    <li className="rounded-xl p-4 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="text-lg font-semibold">{pickName({ en: brand.name_en, ar: brand.name_ar }, language)}</h3>
        {!readOnly && mode === 'view' && (
          <div className="flex flex-wrap gap-2">
            {perms.has('branch.create') && <button type="button" className={greenButton} onClick={() => setMode('addBranch')}>+ {t('addBranch')}</button>}
            {perms.has('brand.edit') && <button type="button" className={greyButton} onClick={() => setMode('rename')}>{t('edit')}</button>}
            {perms.has('brand.archive') && <button type="button" className={redButton} onClick={archive}>{t('archive')}</button>}
          </div>
        )}
      </div>
      {error && <div className="mt-2"><Message kind="error">{t(error)}</Message></div>}
      {mode === 'rename' && (
        <PlaceForm withDetails={false} initial={{ ...empty, nameEn: brand.name_en ?? '', nameAr: brand.name_ar ?? '' }}
          onCancel={() => setMode('view')}
          onSave={async (v) => { await renameBrand(supabase, brand.id, v.nameEn, v.nameAr); setMode('view'); onChanged() }} />
      )}
      {mode === 'addBranch' && (
        <PlaceForm withDetails initial={empty} onCancel={() => setMode('view')}
          onSave={async (v) => { await createBranch(supabase, customerId, brand.id, v, currency); setMode('view'); onChanged() }} />
      )}
      {branches.length === 0
        ? <p className="mt-2 text-sm text-slate-500">{t('noBranches')}</p>
        : (
          <ul className="mt-3 flex flex-col gap-2">
            {branches.map((b) => <BranchRow key={b.id} supabase={supabase} branch={b} perms={perms} readOnly={readOnly} onChanged={onChanged} />)}
          </ul>
        )}
    </li>
  )
}

export function OrgStructure({ supabase, customerId, org, perms, readOnly, onChanged }: {
  supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean; onChanged: () => void
}) {
  const { t } = useLanguage()
  const [adding, setAdding] = useState(false)
  return (
    <div>
      {!readOnly && perms.has('brand.create') && (
        adding
          ? <PlaceForm withDetails={false} initial={empty} onCancel={() => setAdding(false)}
              onSave={async (v) => { await createBrand(supabase, customerId, v.nameEn, v.nameAr); setAdding(false); onChanged() }} />
          : <div className="mb-4"><Button type="button" onClick={() => setAdding(true)}>+ {t('addBrand')}</Button></div>
      )}
      {org.brands.length === 0
        ? <Message kind="info">{t('noBrands')}</Message>
        : (
          <ul className="mt-4 flex flex-col gap-3">
            {org.brands.map((b) => (
              <BrandCard key={b.id} supabase={supabase} customerId={customerId} currency={org.customer?.default_currency ?? 'JOD'}
                brand={b} branches={org.branches.filter((x) => x.brand_id === b.id)} perms={perms} readOnly={readOnly} onChanged={onChanged} />
            ))}
          </ul>
        )}
    </div>
  )
}
