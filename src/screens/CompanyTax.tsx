// How a company sends its sales to JoFotara. Its keys can be typed and
// replaced here, but nobody can read them back.
import { useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { loadTaxSettings, saveTaxSettings, type TaxMode, type TaxSettings } from '../billing/tax.ts'
import { formatTime } from '../billing/view.ts'

export function CompanyTax({ supabase, companyId, onClose }: { supabase: SupabaseClient; companyId: string; onClose: () => void }) {
  const { t } = useLanguage()
  const [saved, setSaved] = useState<TaxSettings | null | undefined>(undefined)
  useEffect(() => {
    let cancelled = false
    loadTaxSettings(supabase, companyId).then((s) => { if (!cancelled) setSaved(s) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, companyId])
  if (saved === undefined) return <p className="mt-3 text-slate-500">{t('loading')}</p>
  return <Form supabase={supabase} companyId={companyId} saved={saved} onClose={onClose} />
}

function Form({ supabase, companyId, saved, onClose }: { supabase: SupabaseClient; companyId: string; saved: TaxSettings | null; onClose: () => void }) {
  const { t, language } = useLanguage()
  const [mode, setMode] = useState<TaxMode>(saved?.mode ?? 'practice')
  const [taxpayer, setTaxpayer] = useState<TaxSettings['taxpayer']>(saved?.taxpayer ?? 'sales')
  const [incomeSource, setIncomeSource] = useState(saved?.income_source ?? '')
  const [clientId, setClientId] = useState('')
  const [secretKey, setSecretKey] = useState('')
  const { error, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    if (mode === 'live' && saved?.mode !== 'live' && !window.confirm(t('taxConfirmLive'))) return
    run(async () => { await saveTaxSettings(supabase, companyId, { mode, taxpayer, incomeSource, clientId, secretKey }); onClose() })
  }
  return (
    <form onSubmit={submit} aria-label={t('taxSettings')} className="mt-3 rounded-xl bg-slate-50 p-4">
      <h4 className="mb-1 font-semibold">{t('taxSettings')}</h4>
      <p className="mb-4 text-sm text-slate-600">{t('taxSettingsHelp')}</p>
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Select label={t('taxMode')} value={mode} onChange={(e) => setMode(e.target.value as TaxMode)}>
          {(['off', 'practice', 'live'] as const).map((m) => <option key={m} value={m}>{t(`taxMode_${m}`)}</option>)}
        </Select>
        <Select label={t('taxpayer')} value={taxpayer} onChange={(e) => setTaxpayer(e.target.value as TaxSettings['taxpayer'])}>
          {(['sales', 'income'] as const).map((x) => <option key={x} value={x}>{t(`taxpayer_${x}`)}</option>)}
        </Select>
        <Field label={t('incomeSource')} dir="ltr" inputMode="numeric" maxLength={20} required={mode !== 'off'} value={incomeSource} onChange={(e) => setIncomeSource(e.target.value)} />
      </div>
      {mode === 'practice' && <Message kind="info">{t('taxPracticeHelp')}</Message>}
      {mode === 'live' && (
        <>
          <p className="mb-3 text-sm text-slate-700">{saved?.keys_saved_at ? t('taxKeysSaved').replace('{time}', formatTime(saved.keys_saved_at, language)) : t('taxKeysHelp')}</p>
          <div className="grid gap-x-4 sm:grid-cols-2">
            <Field label="Client ID" type="password" dir="ltr" autoComplete="off" required={!saved?.keys_saved_at || secretKey !== ''} value={clientId} onChange={(e) => setClientId(e.target.value)} />
            <Field label="Secret Key" type="password" dir="ltr" autoComplete="off" required={!saved?.keys_saved_at || clientId !== ''} value={secretKey} onChange={(e) => setSecretKey(e.target.value)} />
          </div>
        </>
      )}
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onClose}>{t('cancel')}</Button>
      </div>
      <ErrorLine error={error} />
    </form>
  )
}
