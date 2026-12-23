// A small form with an English and an Arabic name, used for areas and stations.
import { useState, type FormEvent } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field } from '../components/ui.tsx'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import type { NameInput } from './api.ts'

export function NameForm({ initial, onSave, onCancel }: {
  initial?: { name_en: string | null; name_ar: string | null }; onSave: (v: NameInput) => Promise<void>; onCancel: () => void
}) {
  const { t } = useLanguage()
  const [nameEn, setNameEn] = useState(initial?.name_en ?? '')
  const [nameAr, setNameAr] = useState(initial?.name_ar ?? '')
  const { error, setError, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    if (!nameEn.trim() && !nameAr.trim()) return setError('nameRequired')
    run(() => onSave({ nameEn, nameAr }))
  }
  return (
    <form onSubmit={submit} className="my-3 rounded-xl bg-slate-50 p-4">
      <ErrorLine error={error} />
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" maxLength={100} value={nameEn} onChange={(e) => setNameEn(e.target.value)} />
        <Field label={t('nameAr')} dir="rtl" maxLength={100} value={nameAr} onChange={(e) => setNameAr(e.target.value)} />
      </div>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}
