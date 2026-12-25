// Companies (legal entities) of a restaurant group: the registered companies
// that own its brands. Owners and Administrators add, edit and archive them;
// other group-level managers only see them.
import { useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import {
  archiveLegalEntity, createLegalEntity, legalEntityProblem, updateLegalEntity,
  type LegalEntity, type LegalEntityInput, type Org,
} from '../org/api.ts'
import { CompanyOnline } from './CompanyOnline.tsx'
import { CompanyTax } from './CompanyTax.tsx'
import { errorKey, greyButton, redButton } from '../org/view.ts'

const empty: LegalEntityInput = { nameEn: '', nameAr: '', registrationNumber: '', taxNumber: '', country: 'JO' }

function CompanyForm({ initial, onSave, onCancel }: {
  initial: LegalEntityInput; onSave: (v: LegalEntityInput) => Promise<void>; onCancel: () => void
}) {
  const { t } = useLanguage()
  const [v, setV] = useState(initial)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<TranslationKey | null>(null)
  const set = (k: keyof LegalEntityInput) => (e: { target: { value: string } }) => setV({ ...v, [k]: e.target.value })

  async function submit(e: FormEvent) {
    e.preventDefault()
    const problem = legalEntityProblem(v)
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
        <Field label={t('registrationNumber')} dir="ltr" value={v.registrationNumber} onChange={set('registrationNumber')} />
        <Field label={t('taxNumber')} dir="ltr" value={v.taxNumber} onChange={set('taxNumber')} />
        <Field label={t('countryCode')} dir="ltr" maxLength={2} value={v.country} onChange={set('country')} />
      </div>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}

function CompanyRow({ supabase, company, brandNames, canManage, onChanged }: {
  supabase: SupabaseClient; company: LegalEntity; brandNames: string[]; canManage: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [editing, setEditing] = useState(false)
  const [settings, setSettings] = useState<'tax' | 'online' | null>(null)
  const [error, setError] = useState<TranslationKey | null>(null)

  async function archive() {
    if (brandNames.length > 0) return setError('archiveCompanyHasBrands')
    if (!window.confirm(t('confirmArchiveCompany'))) return
    try { await archiveLegalEntity(supabase, company.id); onChanged() } catch (err) { console.error(err); setError(errorKey(err)) }
  }

  const details = [
    company.registration_number && `${t('registrationNumber')}: ${company.registration_number}`,
    company.tax_number && `${t('taxNumber')}: ${company.tax_number}`,
    company.country,
  ].filter(Boolean).join(' · ')

  return (
    <li className="rounded-xl p-4 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <h3 className="text-lg font-semibold">{pickName({ en: company.name_en, ar: company.name_ar }, language)}</h3>
          <p className="text-sm text-slate-500" dir="auto">{details}</p>
          <p className="text-sm text-slate-500">
            {t('brands')}: {brandNames.length ? brandNames.join('، ') : t('noBrandsLinked')}
          </p>
        </div>
        {canManage && !editing && !settings && (
          <div className="flex flex-wrap gap-2">
            {company.country === 'JO' && <button type="button" className={greyButton} onClick={() => setSettings('tax')}>{t('taxSettings')}</button>}
            {company.country === 'JO' && <button type="button" className={greyButton} onClick={() => setSettings('online')}>{t('onlineSettings')}</button>}
            <button type="button" className={greyButton} onClick={() => setEditing(true)}>{t('edit')}</button>
            <button type="button" className={redButton} onClick={archive}>{t('archive')}</button>
          </div>
        )}
      </div>
      {error && <div className="mt-2"><Message kind="error">{t(error)}</Message></div>}
      {settings === 'tax' && <CompanyTax supabase={supabase} companyId={company.id} onClose={() => setSettings(null)} />}
      {settings === 'online' && <CompanyOnline supabase={supabase} companyId={company.id} onClose={() => setSettings(null)} />}
      {editing && (
        <CompanyForm
          initial={{
            nameEn: company.name_en ?? '', nameAr: company.name_ar ?? '', registrationNumber: company.registration_number ?? '',
            taxNumber: company.tax_number ?? '', country: company.country,
          }}
          onCancel={() => setEditing(false)}
          onSave={async (v) => { await updateLegalEntity(supabase, company.id, v); setEditing(false); onChanged() }} />
      )}
    </li>
  )
}

export function OrgCompanies({ supabase, customerId, org, perms, readOnly, onChanged }: {
  supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [adding, setAdding] = useState(false)
  const canManage = !readOnly && perms.has('legal_entity.manage')

  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('companiesHelp')}</p>
      {canManage && (
        adding
          ? <CompanyForm initial={empty} onCancel={() => setAdding(false)}
              onSave={async (v) => { await createLegalEntity(supabase, customerId, v); setAdding(false); onChanged() }} />
          : <div className="mb-4"><Button type="button" onClick={() => setAdding(true)}>+ {t('addCompany')}</Button></div>
      )}
      {org.legalEntities.length === 0
        ? <Message kind="info">{t('noCompanies')}</Message>
        : (
          <ul className="mt-4 flex flex-col gap-3">
            {org.legalEntities.map((c) => (
              <CompanyRow key={c.id} supabase={supabase} company={c} canManage={canManage} onChanged={onChanged}
                brandNames={org.brands.filter((b) => b.legal_entity_id === c.id).map((b) => pickName({ en: b.name_en, ar: b.name_ar }, language))} />
            ))}
          </ul>
        )}
    </div>
  )
}
