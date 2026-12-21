// A restaurant group workplace (customer, brand or branch level):
// tabs for "Brands & branches" and "Staff".
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Card, Message } from '../components/ui.tsx'
import { pickName, type Workplace } from '../auth/workplaces.ts'
import { loadOrg, myPermissions, type Org } from '../org/api.ts'
import { OrgStructure } from './OrgStructure.tsx'
import { OrgStaff } from './OrgStaff.tsx'

export function OrgHome({ supabase, workplace, myUserId }: { supabase: SupabaseClient; workplace: Workplace; myUserId: string }) {
  const { t, language } = useLanguage()
  const customerId = workplace.customerId!
  const [data, setData] = useState<{ org: Org; perms: Set<string> } | null>(null)
  const [failed, setFailed] = useState(false)
  const [tab, setTab] = useState<'structure' | 'staff'>('structure')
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
  const tabClass = (active: boolean) =>
    `rounded-full px-4 py-1.5 text-sm font-semibold ${active ? 'bg-emerald-600 text-white' : 'text-slate-600 hover:bg-slate-100'}`

  return (
    <Card title={title} wide>
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!data && !failed && <p className="text-slate-500">{t('loading')}</p>}
      {data && (
        <>
          {readOnly && <Message kind="info">{t('suspendedBanner')}</Message>}
          <div className="mb-4 flex gap-2" role="tablist">
            <button type="button" role="tab" aria-selected={tab === 'structure'} className={tabClass(tab === 'structure')} onClick={() => setTab('structure')}>{t('tabStructure')}</button>
            {data.perms.has('staff.view') && (
              <button type="button" role="tab" aria-selected={tab === 'staff'} className={tabClass(tab === 'staff')} onClick={() => setTab('staff')}>{t('tabStaff')}</button>
            )}
          </div>
          {tab === 'structure' && (
            <OrgStructure supabase={supabase} customerId={customerId} org={data.org} perms={data.perms} readOnly={readOnly} onChanged={reload} />
          )}
          {tab === 'staff' && data.perms.has('staff.view') && (
            <OrgStaff supabase={supabase} customerId={customerId} org={data.org} perms={data.perms} readOnly={readOnly} myUserId={myUserId} />
          )}
        </>
      )}
    </Card>
  )
}
