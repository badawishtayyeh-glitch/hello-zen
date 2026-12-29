// A restaurant group workplace (customer, brand or branch level). The side
// menu has "Brands & branches", "Staff", "Companies", "History" and the
// menu tabs (catalogue, menus, branch prices, approvals), "Branch setup",
// "Reviews", "Reports", and the daily work: "Orders" and "Kitchen".
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Message } from '../components/ui.tsx'
import { Shell, type Account, type NavGroup } from '../components/Shell.tsx'
import type { IconName } from '../components/icons.tsx'
import type { TranslationKey } from '../i18n/translations.ts'
import type { Workplace } from '../auth/workplaces.ts'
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

export function OrgHome({ supabase, workplace, myUserId, target, account }: { supabase: SupabaseClient; workplace: Workplace; myUserId: string; target: Target | null; account: Account }) {
  const { t } = useLanguage()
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
  const has = (p: string) => Boolean(data?.perms.has(p))
  // In the order of the side menu; a phone shows the first four at the bottom.
  const parts: [TranslationKey, [Tab & IconName, TranslationKey, boolean][]][] = [
    ['navWork', [['orders', 'tabOrders', seesOrders && hasBranches], ['kitchen', 'tabKitchen', seesOrders && hasBranches]]],
    ['navResults', [['reports', 'tabReports', seesReports && hasBranches], ['reviews', 'tabReviews', seesReviews && hasBranches]]],
    ['navMenu', [
      ['catalogue', 'tabCatalogue', seesMenu], ['menus', 'tabMenus', seesMenu],
      ['branchPrices', 'tabBranchPrices', seesMenu && hasBranches], ['approvals', 'tabApprovals', seesApprovals],
    ]],
    ['navPlace', [
      ['structure', 'tabStructure', Boolean(data)], ['setup', 'tabSetup', seesSetup && hasBranches], ['staff', 'tabStaff', has('staff.view')],
      ['companies', 'tabCompanies', Boolean(data) && groupLevel], ['history', 'tabHistory', has('audit.view')],
    ]],
  ]
  const nav = parts.map(([label, items]): NavGroup => ({
    label: t(label), items: items.filter(([, , sees]) => sees).map(([id, name]) => ({ id, label: t(name), icon: id })),
  })).filter((g) => g.items.length > 0)
  const title = parts.flatMap(([, items]) => items).find(([id]) => id === tab)![1]

  return (
    <Shell account={account} nav={nav} current={tab} onSelect={(id) => setTab(id as Tab)} title={t(title)} wide={tab === 'kitchen'}>
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!data && !failed && <p className="text-ink-500">{t('loading')}</p>}
      {data && (
        <>
          {readOnly && <Message kind="info">{t('suspendedBanner')}</Message>}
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
    </Shell>
  )
}
