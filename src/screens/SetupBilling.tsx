// A brand's discount limits and cash rounding.
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { parsePercent } from '../setup/api.ts'
import { loadBillingSettings, saveBillingSettings } from '../billing/api.ts'

const STEPS = [0, 0.005, 0.01, 0.05, 0.1]

export function SetupBilling({ supabase, brandId, currency, canEdit }: { supabase: SupabaseClient; brandId: string; currency: string; canEdit: boolean }) {
  const { t } = useLanguage()
  const [form, setForm] = useState<{ cashier: string; manager: string; rounding: string } | null>(null)
  const [saved, setSaved] = useState(false)
  const { error, setError, busy, run } = useAction()
  useEffect(() => {
    let cancelled = false
    loadBillingSettings(supabase, brandId)
      .then((s) => { if (!cancelled) setForm({ cashier: String(Number(s.cashier_discount_percent)), manager: String(Number(s.manager_discount_percent)), rounding: String(Number(s.cash_rounding)) }) })
      .catch((err) => { console.error(err); if (!cancelled) setError('somethingWentWrong') })
    return () => { cancelled = true }
  }, [supabase, brandId, setError])
  if (!form) return <ErrorLine error={error} />
  const change = (v: Partial<typeof form>) => { setSaved(false); setForm({ ...form, ...v }) }
  const steps = [...new Set([...STEPS, Number(form.rounding)])].sort((a, b) => a - b)
  return (
    <form className="mt-6 rounded-xl p-4 ring-1 ring-slate-200" aria-label={t('billingRules')} onSubmit={(e) => {
      e.preventDefault()
      const cashier = parsePercent(form.cashier), manager = parsePercent(form.manager)
      setSaved(false)
      if (cashier === null || manager === null) { setError('errPercents'); return }
      run(async () => {
        await saveBillingSettings(supabase, brandId, { cashier_discount_percent: Number(cashier), manager_discount_percent: Number(manager), cash_rounding: Number(form.rounding) })
        setSaved(true)
      })
    }}>
      <h3 className="font-semibold">{t('billingRules')}</h3>
      <p className="mb-3 text-sm text-slate-600">{t('billingRulesHelp')}</p>
      <Field label={t('cashierLimit')} value={form.cashier} inputMode="decimal" dir="ltr" required disabled={!canEdit} onChange={(e) => change({ cashier: e.target.value })} />
      <Field label={t('managerLimit')} value={form.manager} inputMode="decimal" dir="ltr" required disabled={!canEdit} onChange={(e) => change({ manager: e.target.value })} />
      <Select label={t('roundCashTo')} value={form.rounding} disabled={!canEdit} onChange={(e) => change({ rounding: e.target.value })}>
        {steps.map((n) => <option key={n} value={String(n)}>{n === 0 ? t('noRounding') : formatMoney(n, currency)}</option>)}
      </Select>
      {canEdit && <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>}
      <ErrorLine error={error} />
      {saved && <div className="mt-2"><Message kind="success">{t('saved')}</Message></div>}
    </form>
  )
}
