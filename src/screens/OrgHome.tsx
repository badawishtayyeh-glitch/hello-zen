// A restaurant group workplace (customer, brand or branch level):
// tabs for "Brands & branches", "Staff", "Companies", "History" and the
// menu tabs (catalogue, menus, branch prices, approvals), "Branch setup",
// "Reviews", "Reports", and the daily work: "Orders" and "Kitchen".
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
import { MenuCatalogue } from './MenuCatalogue.tsx'
import { MenuMenus } from './MenuMenus.tsx'
import { MenuBranch } from './MenuBranch.tsx'
import { MenuApprovals } from './MenuApprovals.tsx'
import { SetupHome } from './SetupHome.tsx'
import { OrdersHome } from './OrdersHome.tsx'
import { ReportsHome } from './ReportsHome.tsx'
import { ReviewsHome } from './ReviewsHome.tsx'
import { KitchenHome } from './KitchenHome.tsx'
import { amStandIn } from '../menu/api.ts'
import type { Target } from '../notifications/api.ts'

type Tab = 'structure' | 'companies' | 'staff' | 'history' | 'catalogue' | 'menus' | 'branchPrices' | 'approvals' | 'setup' | 'orders' | 'kitchen' | 'reviews' | 'reports'

// People who work in the restaurant start at their daily work.
const FIRST_TAB: Record<string, Tab> = { waiter: 'orders', cashier: 'orders', kitchen_staff: 'kitchen' }

export function OrgHome({ supabase, workplace, myUserId, target }: { supabase: SupabaseClient; workplace: Workplace; myUserId: string; target: Target | null }) {
  const { t, language } = useLanguage()
  const customerId = workplace.customerId!
  const [data, setData] = useState<{ org: Org; perms: Set<string>; standIn: boolean } | null>(null)
  const [failed, setFailed] = useState(false)
  const [tab, setTab] = useState<Tab>(target?.tab ?? FIRST_TAB[workplace.roleId] ?? 'structure')
  const [version, setVersion] = useState(0)
  const reload = () => setVersion((v) => v + 1)

  useEffect(() => {
    let cancelled = false
    Promise.all([loadOrg(supabase, customerId), myPermissions(supabase, workplace.roleId), amStandIn(supabase, customerId, myUserId)])
      .then(([org, perms, standIn]) => { if (!cancelled) { setData({ org, perms, standIn }); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, customerId, workplace.roleId, myUserId, version])

  const title = data?.org.customer
    ? pickName({ en: data.org.customer.name_en, ar: data.org.customer.name_ar }, language)
    : pickName(workplace.customer, language)
  const readOnly = data?.org.customer?.status === 'suspended'
  // Companies are a whole-group matter: only people with a group-level role see them.
  const groupLevel = !workplace.brandId && !workplace.branchId
  const currency = data?.org.customer?.default_currency ?? 'JOD'
  const seesMenu = Boolean(data?.perms.has('menu.view'))
  const seesSetup = Boolean(data?.perms.has('setup.view'))
  const seesOrders = Boolean(data?.perms.has('orders.view'))
  const seesReports = Boolean(data?.perms.has('reports.view'))
  const seesReviews = Boolean(data?.perms.has('reviews.view'))
  const seesApprovals = Boolean(data && (data.perms.has('price.approve') || data.perms.has('approval_rules.manage')
    || workplace.roleId === 'customer_admin' || data.standIn))
  // Menu screens start at (and stay within) the person's own brand or branch.
  const menuOrg = data && {
    ...data.org,
    brands: data.org.brands.filter((b) => !workplace.brandId || b.id === workplace.brandId),
    branches: data.org.branches.filter((b) => workplace.branchId ? b.id === workplace.branchId : !workplace.brandId || b.brand_id === workplace.brandId),
  }
  const hasBranches = (menuOrg?.branches.length ?? 0) > 0
  const tabClass = (active: boolean) =>
    `rounded-full px-4 py-1.5 text-sm font-semibold ${active ? 'bg-emerald-600 text-white' : 'text-slate-600 hover:bg-slate-100'}`

  return (
    <Card title={title} wide={tab === 'kitchen' ? 'full' : true}>
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!data && !failed && <p className="text-slate-500">{t('loading')}</p>}
      {data && (
        <>
          {readOnly && <Message kind="info">{t('suspendedBanner')}</Message>}
          <div className="mb-4 flex flex-wrap gap-2" role="tablist">
            {seesOrders && hasBranches && (
              <button type="button" role="tab" aria-selected={tab === 'orders'} className={tabClass(tab === 'orders')} onClick={() => setTab('orders')}>{t('tabOrders')}</button>
            )}
            {seesOrders && hasBranches && (
              <button type="button" role="tab" aria-selected={tab === 'kitchen'} className={tabClass(tab === 'kitchen')} onClick={() => setTab('kitchen')}>{t('tabKitchen')}</button>
            )}
            {seesReports && hasBranches && (
              <button type="button" role="tab" aria-selected={tab === 'reports'} className={tabClass(tab === 'reports')} onClick={() => setTab('reports')}>{t('tabReports')}</button>
            )}
            {seesReviews && hasBranches && (
              <button type="button" role="tab" aria-selected={tab === 'reviews'} className={tabClass(tab === 'reviews')} onClick={() => setTab('reviews')}>{t('tabReviews')}</button>
            )}
            <button type="button" role="tab" aria-selected={tab === 'structure'} className={tabClass(tab === 'structure')} onClick={() => setTab('structure')}>{t('tabStructure')}</button>
            {data.perms.has('staff.view') && (
              <button type="button" role="tab" aria-selected={tab === 'staff'} className={tabClass(tab === 'staff')} onClick={() => setTab('staff')}>{t('tabStaff')}</button>
            )}
            {groupLevel && (
              <button type="button" role="tab" aria-selected={tab === 'companies'} className={tabClass(tab === 'companies')} onClick={() => setTab('companies')}>{t('tabCompanies')}</button>
            )}
            {seesMenu && (
              <button type="button" role="tab" aria-selected={tab === 'catalogue'} className={tabClass(tab === 'catalogue')} onClick={() => setTab('catalogue')}>{t('tabCatalogue')}</button>
            )}
            {seesMenu && (
              <button type="button" role="tab" aria-selected={tab === 'menus'} className={tabClass(tab === 'menus')} onClick={() => setTab('menus')}>{t('tabMenus')}</button>
            )}
            {seesMenu && (menuOrg?.branches.length ?? 0) > 0 && (
              <button type="button" role="tab" aria-selected={tab === 'branchPrices'} className={tabClass(tab === 'branchPrices')} onClick={() => setTab('branchPrices')}>{t('tabBranchPrices')}</button>
            )}
            {seesApprovals && (
              <button type="button" role="tab" aria-selected={tab === 'approvals'} className={tabClass(tab === 'approvals')} onClick={() => setTab('approvals')}>{t('tabApprovals')}</button>
            )}
            {seesSetup && (menuOrg?.branches.length ?? 0) > 0 && (
              <button type="button" role="tab" aria-selected={tab === 'setup'} className={tabClass(tab === 'setup')} onClick={() => setTab('setup')}>{t('tabSetup')}</button>
            )}
            {data.perms.has('audit.view') && (
              <button type="button" role="tab" aria-selected={tab === 'history'} className={tabClass(tab === 'history')} onClick={() => setTab('history')}>{t('tabHistory')}</button>
            )}
          </div>
          {tab === 'orders' && seesOrders && hasBranches && <OrdersHome target={target} supabase={supabase} org={menuOrg!} perms={data.perms} readOnly={readOnly} />}
          {tab === 'kitchen' && seesOrders && hasBranches && (
            <KitchenHome supabase={supabase} customerId={customerId} org={menuOrg!} perms={data.perms} readOnly={readOnly} />
          )}
          {tab === 'reports' && seesReports && hasBranches && <ReportsHome supabase={supabase} customerId={customerId} org={menuOrg!} workplace={workplace}
            canEditWeek={!readOnly && data.perms.has('customer.edit')} onChanged={reload} />}
          {tab === 'reviews' && seesReviews && hasBranches && (
            <ReviewsHome supabase={supabase} customerId={customerId} org={menuOrg!} workplace={workplace} myUserId={myUserId} />
          )}
          {tab === 'structure' && (
            <OrgStructure supabase={supabase} customerId={customerId} org={data.org} perms={data.perms} readOnly={readOnly} onChanged={reload} />
          )}
          {tab === 'companies' && groupLevel && (
            <OrgCompanies supabase={supabase} customerId={customerId} org={data.org} perms={data.perms} readOnly={readOnly} onChanged={reload} />
          )}
          {tab === 'history' && data.perms.has('audit.view') && (
            <OrgHistory key={version} supabase={supabase} customerId={customerId} />
          )}
          {tab === 'catalogue' && seesMenu && (
            <MenuCatalogue supabase={supabase} customerId={customerId} org={menuOrg!} perms={data.perms} readOnly={readOnly} currency={currency} />
          )}
          {tab === 'menus' && seesMenu && (
            <MenuMenus supabase={supabase} customerId={customerId} org={menuOrg!} perms={data.perms} readOnly={readOnly} />
          )}
          {tab === 'branchPrices' && seesMenu && (
            <MenuBranch supabase={supabase} customerId={customerId} org={menuOrg!} perms={data.perms} readOnly={readOnly} currency={currency} myUserId={myUserId} />
          )}
          {tab === 'approvals' && seesApprovals && (
            <MenuApprovals supabase={supabase} customerId={customerId} org={menuOrg!} perms={data.perms} readOnly={readOnly}
              currency={currency} myUserId={myUserId} workplace={workplace} />
          )}
          {tab === 'setup' && seesSetup && (
            <SetupHome supabase={supabase} customerId={customerId} org={menuOrg!} perms={data.perms} readOnly={readOnly} currency={currency} />
          )}
          {tab === 'staff' && data.perms.has('staff.view') && (
            <OrgStaff supabase={supabase} customerId={customerId} org={data.org} perms={data.perms} readOnly={readOnly} myUserId={myUserId} />
          )}
        </>
      )}
    </Card>
  )
}
