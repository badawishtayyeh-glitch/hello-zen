// Approvals: branch price requests waiting for a decision, the approval
// rule (big changes need an Owner or Administrator), who may change that
// rule, and stand-ins who decide while an approver is away (at most 30 days).
import { useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName, type Names, type Workplace } from '../auth/workplaces.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { loadStaff, type Org, type Staff } from '../org/api.ts'
import {
  addRuleManager, createDelegation, delegationActive, endDelegation, endRuleManager, isOpen, loadApprovalSetup,
  loadItemNames, loadPeople, loadRequests, saveRule, type ApprovalRule, type Delegation, type PriceRequest, type RuleManager,
} from '../menu/api.ts'
import { Check, ErrorLine, Pills, Select, TextArea } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { RequestList, type People } from './MenuRequests.tsx'

type Props = { supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean; currency: string; myUserId: string; workplace: Workplace }
type Data = {
  requests: PriceRequest[]; itemNames: Map<string, Names>; people: People
  rule: ApprovalRule | null; managers: RuleManager[]; delegations: Delegation[]; staff: Staff | null
}

export function MenuApprovals({ supabase, customerId, org, perms, readOnly, currency, myUserId, workplace }: Props) {
  const { t } = useLanguage()
  const [part, setPart] = useState<'requests' | 'rules' | 'standIns'>('requests')
  const [showClosed, setShowClosed] = useState(false)
  const [data, setData] = useState<Data | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const reload = () => setVersion((v) => v + 1)

  useEffect(() => {
    let cancelled = false
    ;(async () => {
      const [requests, setup, staff] = await Promise.all([
        loadRequests(supabase, customerId), loadApprovalSetup(supabase, customerId),
        perms.has('staff.view') ? loadStaff(supabase, customerId) : Promise.resolve(null),
      ])
      const [itemNames, people] = await Promise.all([
        loadItemNames(supabase, requests),
        loadPeople(supabase, [
          ...requests.flatMap((r) => [r.requested_by, r.first_approved_by, r.decided_by, r.first_on_behalf_of, r.decided_on_behalf_of]),
          ...setup.delegations.flatMap((d) => [d.from_user_id, d.to_user_id]), ...setup.managers.map((m) => m.user_id),
        ]),
      ])
      if (!cancelled) { setData({ requests, itemNames, people, staff, ...setup }); setFailed(false) }
    })().catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, customerId, perms, version])

  const canApprove = perms.has('price.approve')
  const standIns = (data?.delegations ?? []).filter((d) => d.to_user_id === myUserId && delegationActive(d))
  const shown = (data?.requests ?? []).filter((r) => showClosed || isOpen(r))
  const openCount = (data?.requests ?? []).filter(isOpen).length

  return (
    <div>
      <Pills value={part} onChange={setPart} options={[
        ['requests', `${t('toDecide')}${openCount ? ` (${openCount})` : ''}`], ['rules', t('approvalRule')], ['standIns', t('standIns')],
      ]} />
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!data && !failed && <p className="text-slate-500">{t('loading')}</p>}
      {data && part === 'requests' && (
        <div>
          {standIns.length > 0 && <Message kind="info">{t('youAreStandIn')}</Message>}
          <div className="mb-3"><Check label={t('showClosed')} checked={showClosed} onChange={setShowClosed} /></div>
          <RequestList supabase={supabase} requests={shown} itemNames={data.itemNames} people={data.people} branches={org.branches}
            myUserId={myUserId} canApprove={canApprove} standIns={standIns} currency={currency} readOnly={readOnly} onChanged={reload} emptyKey="noRequestsToDecide" />
        </div>
      )}
      {data && part === 'rules' && (
        <Rules supabase={supabase} customerId={customerId} data={data} perms={perms} readOnly={readOnly} myUserId={myUserId} workplace={workplace} onChanged={reload} />
      )}
      {data && part === 'standIns' && (
        <StandIns supabase={supabase} customerId={customerId} org={org} data={data} canApprove={canApprove && !readOnly}
          groupLevelApprover={canApprove && !workplace.brandId && !workplace.branchId} myUserId={myUserId} workplace={workplace} onChanged={reload} />
      )}
    </div>
  )
}

function personName(people: People, staff: Staff | null, id: string, language: 'en' | 'ar', fallback: string) {
  const p = people.get(id) ?? staff?.people.find((x) => x.id === id)
  return p ? (pickName(p.name, language) || p.email || fallback) : fallback
}

function Rules({ supabase, customerId, data, perms, readOnly, myUserId, workplace, onChanged }: {
  supabase: SupabaseClient; customerId: string; data: Data; perms: Set<string>; readOnly: boolean; myUserId: string; workplace: Workplace; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const isOwnerLevel = perms.has('approval_rules.manage')
  const namedAdmin = workplace.roleId === 'customer_admin' && data.managers.some((m) => m.user_id === myUserId)
  const canChange = !readOnly && (isOwnerLevel || namedAdmin)
  const [enabled, setEnabled] = useState(data.rule?.threshold_enabled ?? false)
  const [percent, setPercent] = useState(String(data.rule?.threshold_percent ?? 20))
  const [saved, setSaved] = useState(false)
  const [newManager, setNewManager] = useState('')
  const { error, setError, busy, run } = useAction()

  const admins = (data.staff?.roles ?? []).filter((r) => r.roleId === 'customer_admin' && !r.brandId && !r.branchId)
    .map((r) => r.userId).filter((id, i, all) => all.indexOf(id) === i && !data.managers.some((m) => m.user_id === id))

  function submit(e: FormEvent) {
    e.preventDefault()
    const n = Number(percent)
    if (!(n > 0 && n <= 100) || !/^\d{1,3}(\.\d{1,2})?$/.test(percent.trim())) return setError('percentInvalid')
    setSaved(false)
    run(async () => { await saveRule(supabase, customerId, data.rule, enabled, n); setSaved(true); onChanged() })
  }

  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('approvalRuleHelp')}</p>
      <form onSubmit={submit} className="mb-6 rounded-xl p-4 ring-1 ring-slate-200">
        <ErrorLine error={error} />
        {saved && <Message kind="success">{t('saved')}</Message>}
        <Check label={t('thresholdSwitch')} checked={enabled} disabled={!canChange} onChange={setEnabled} />
        <div className="mt-3 max-w-[12rem]">
          <Field label={t('thresholdPercent')} dir="ltr" inputMode="decimal" disabled={!canChange || !enabled} value={percent} onChange={(e) => setPercent(e.target.value)} />
        </div>
        <p className="mb-3 text-sm text-slate-600">
          {enabled ? t('thresholdOnExplain').replace('{p}', percent) : t('thresholdOffExplain')}
        </p>
        {canChange
          ? <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
          : <p className="text-xs text-slate-500">{t('onlyOwnerChangesRule')}</p>}
      </form>

      <h3 className="mb-2 font-semibold">{t('ruleManagers')}</h3>
      <p className="mb-3 text-sm text-slate-600">{t('ruleManagersHelp')}</p>
      {data.managers.length === 0
        ? <p className="mb-3 text-sm text-slate-500">{t('noRuleManagers')}</p>
        : (
          <ul className="mb-3 flex flex-col gap-2">
            {data.managers.map((m) => (
              <li key={m.id} className="flex items-center justify-between rounded-lg bg-white p-3 ring-1 ring-slate-200">
                <span>{personName(data.people, data.staff, m.user_id, language, t('someone'))}</span>
                {isOwnerLevel && !readOnly && (
                  <button type="button" className={redButton} onClick={() => run(async () => { await endRuleManager(supabase, m.id); onChanged() })}>{t('removeRight')}</button>
                )}
              </li>
            ))}
          </ul>
        )}
      {isOwnerLevel && !readOnly && (
        admins.length === 0
          ? <p className="text-xs text-slate-500">{t('noAdminsToName')}</p>
          : (
            <div className="flex flex-wrap items-end gap-2">
              <div className="flex-1">
                <Select label={t('nameAnAdmin')} value={newManager} onChange={(e) => setNewManager(e.target.value)}>
                  <option value="">—</option>
                  {admins.map((id) => <option key={id} value={id}>{personName(data.people, data.staff, id, language, id)}</option>)}
                </Select>
              </div>
              <div className="mb-4">
                <button type="button" className={greenButton} disabled={!newManager || busy}
                  onClick={() => run(async () => { await addRuleManager(supabase, customerId, newManager); setNewManager(''); onChanged() })}>
                  {t('giveRight')}
                </button>
              </div>
            </div>
          )
      )}
    </div>
  )
}

function StandIns({ supabase, customerId, org, data, canApprove, groupLevelApprover, myUserId, workplace, onChanged }: {
  supabase: SupabaseClient; customerId: string; org: Org; data: Data; canApprove: boolean; groupLevelApprover: boolean
  myUserId: string; workplace: Workplace; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [adding, setAdding] = useState(false)
  const { error, run } = useAction()
  const name = (id: string) => personName(data.people, data.staff, id, language, t('someone'))
  const brandName = (id: string | null) => {
    if (!id) return t('wholeGroup')
    const b = org.brands.find((x) => x.id === id)
    return b ? pickName({ en: b.name_en, ar: b.name_ar }, language) : ''
  }
  const date = (s: string) => new Date(s).toLocaleDateString(language === 'ar' ? 'ar-JO' : 'en-GB')

  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('standInsHelp')}</p>
      {canApprove && (adding
        ? <StandInForm supabase={supabase} customerId={customerId} org={org} data={data} myUserId={myUserId} workplace={workplace}
            onCancel={() => setAdding(false)} onDone={() => { setAdding(false); onChanged() }} />
        : data.staff && <div className="mb-4"><Button type="button" onClick={() => setAdding(true)}>+ {t('addStandIn')}</Button></div>)}
      <ErrorLine error={error} />
      {data.delegations.length === 0
        ? <Message kind="info">{t('noStandIns')}</Message>
        : (
          <ul className="flex flex-col gap-2">
            {data.delegations.map((d) => (
              <li key={d.id} className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <div>
                    <p className="font-medium">{t('standsInFor').replace('{to}', name(d.to_user_id)).replace('{from}', name(d.from_user_id))}</p>
                    <p className="text-sm text-slate-500">{brandName(d.brand_id)} · {t('untilDate').replace('{date}', date(d.ends_at))}{!delegationActive(d) && ` · ${t('notStartedYet')}`}</p>
                    {d.reason && <p className="text-sm text-slate-700">{d.reason}</p>}
                  </div>
                  {(d.from_user_id === myUserId || groupLevelApprover) && (
                    <button type="button" className={greyButton}
                      onClick={() => { if (window.confirm(t('confirmEndStandIn'))) run(async () => { await endDelegation(supabase, d.id); onChanged() }) }}>
                      {t('endNow')}
                    </button>
                  )}
                </div>
              </li>
            ))}
          </ul>
        )}
    </div>
  )
}

function StandInForm({ supabase, customerId, org, data, myUserId, workplace, onDone, onCancel }: {
  supabase: SupabaseClient; customerId: string; org: Org; data: Data; myUserId: string; workplace: Workplace; onDone: () => void; onCancel: () => void
}) {
  const { t, language } = useLanguage()
  const [brandId, setBrandId] = useState<string>(workplace.brandId ?? '')
  const [toUser, setToUser] = useState('')
  const [days, setDays] = useState('7')
  const [reason, setReason] = useState('')
  const { error, setError, busy, run } = useAction()
  // People who work at this brand or above (the database checks again).
  const candidates = (data.staff?.roles ?? [])
    .filter((r) => r.userId !== myUserId && !r.branchId && (!r.brandId || (brandId && r.brandId === brandId)))
    .map((r) => r.userId).filter((id, i, all) => all.indexOf(id) === i)
  const name = (id: string) => personName(data.people, data.staff, id, language, id)

  function submit(e: FormEvent) {
    e.preventDefault()
    const n = Number(days)
    if (!toUser) return setError('chooseAPerson')
    if (!Number.isInteger(n) || n < 1 || n > 30) return setError('errDelegation30')
    run(async () => {
      await createDelegation(supabase, { customerId, brandId: brandId || null, fromUserId: myUserId, toUserId: toUser, days: n, reason })
      onDone()
    })
  }

  return (
    <form onSubmit={submit} className="mb-4 rounded-xl bg-slate-50 p-4">
      <ErrorLine error={error} />
      {!workplace.brandId && (
        <Select label={t('forWhichBrand')} value={brandId} onChange={(e) => { setBrandId(e.target.value); setToUser('') }}>
          <option value="">{t('wholeGroup')}</option>
          {org.brands.map((b) => <option key={b.id} value={b.id}>{pickName({ en: b.name_en, ar: b.name_ar }, language)}</option>)}
        </Select>
      )}
      <Select label={t('standInPerson')} value={toUser} onChange={(e) => setToUser(e.target.value)}>
        <option value="">—</option>
        {candidates.map((id) => <option key={id} value={id}>{name(id)}</option>)}
      </Select>
      <Field label={t('howManyDays')} type="number" min={1} max={30} dir="ltr" value={days} onChange={(e) => setDays(e.target.value)} />
      <TextArea label={t('reasonOptional')} value={reason} maxLength={500} onChange={(e) => setReason(e.target.value)} />
      <p className="mb-3 text-xs text-slate-500">{t('standInFormHelp')}</p>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}
