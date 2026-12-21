// A restaurant group workplace (customer, brand or branch level):
// tabs for "Brands & branches", "Staff", "Companies" and "History".
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Card, Message } from '../components/ui.tsx'
import { pickName, type Workplace } from '../auth/workplaces.ts'
import { loadOrg, myPermissions, type Org } from '../org/api.ts'
import { OrgStructure } from './OrgStructure.tsx'
import { OrgStaff } from './OrgStaff.tsx'
import { OrgCompanies } from './OrgCompanies.tsx'
import { OrgHistory } from './OrgHistory.tsx'

export function OrgHome({ supabase, workplace, myUserId }: { supabase: SupabaseClient; workplace: Workplace; myUserId: string }) {
  const { t, language } = useLanguage()
  const customerId = workplace.customerId!
  const [data, setData] = useState<{ org: Org; perms: Set<string> } | null>(null)
  const [failed, setFailed] = useState(false)
  const [tab, setTab] = useState<'structure' | 'companies' | 'staff' | 'history'>('structure')
  const [version, setVersion] = useState(0)
  const reload = () => setVersion((v) => v + 1)

  useEffect(() => {
    let cancelled = false
    Promise.all([loadOrg(supabase, customerId), myPermissions(supabase, workplace.roleId)])
      .then(([org, perms]) => { if (!cancelled) { setData({ org, perms }); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, customerId, workplace.roleId, version])

  const title = data?.org.customer
    ? pickName({ en: data.org.customer.name_en, ar: data.org.customer.name_ar }, language)
    : pickName(workplace.customer, language)
  const readOnly = data?.org.customer?.status === 'suspended'
  // Companies are a whole-group matter: only people with a group-level role see them.
  const groupLevel = !workplace.brandId && !workplace.branchId
  const tabClass = (active: boolean) =>
    `rounded-full px-4 py-1.5 text-sm font-semibold ${active ? 'bg-emerald-600 text-white' : 'text-slate-600 hover:bg-slate-100'}`

  return (
    <Card title={title} wide>
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!data && !failed && <p className="text-slate-500">{t('loading')}</p>}
      {data && (
        <>
          {readOnly && <Message kind="info">{t('suspendedBanner')}</Message>}
          <div className="mb-4 flex flex-wrap gap-2" role="tablist">
            <button type="button" role="tab" aria-selected={tab === 'structure'} className={tabClass(tab === 'structure')} onClick={() => setTab('structure')}>{t('tabStructure')}</button>
            {data.perms.has('staff.view') && (
              <button type="button" role="tab" aria-selected={tab === 'staff'} className={tabClass(tab === 'staff')} onClick={() => setTab('staff')}>{t('tabStaff')}</button>
            )}
            {groupLevel && (
              <button type="button" role="tab" aria-selected={tab === 'companies'} className={tabClass(tab === 'companies')} onClick={() => setTab('companies')}>{t('tabCompanies')}</button>
            )}
            {data.perms.has('audit.view') && (
              <button type="button" role="tab" aria-selected={tab === 'history'} className={tabClass(tab === 'history')} onClick={() => setTab('history')}>{t('tabHistory')}</button>
            )}
          </div>
          {tab === 'structure' && (
            <OrgStructure supabase={supabase} customerId={customerId} org={data.org} perms={data.perms} readOnly={readOnly} onChanged={reload} />
          )}
          {tab === 'companies' && groupLevel && (
            <OrgCompanies supabase={supabase} customerId={customerId} org={data.org} perms={data.perms} readOnly={readOnly} onChanged={reload} />
          )}
          {tab === 'history' && data.perms.has('audit.view') && (
            <OrgHistory key={version} supabase={supabase} customerId={customerId} />
          )}
          {tab === 'staff' && data.perms.has('staff.view') && (
            <OrgStaff supabase={supabase} customerId={customerId} org={data.org} perms={data.perms} readOnly={readOnly} myUserId={myUserId} />
          )}
        </>
      )}
    </Card>
  )
}
