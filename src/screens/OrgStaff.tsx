// Staff of a restaurant group: who holds which role where, pending invites,
// inviting someone, ending a role. The role list in the invite form only
// offers roles this person may give (the "no escalation" rule); the
// database checks it again.
import { useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { cancelInvite } from '../platform/api.ts'
import { assignableRoles, endRole, inviteStaff, loadStaff, type InviteOutcome, type Org, type Role, type Staff } from '../org/api.ts'

const outcomeMessage: Record<InviteOutcome, { kind: 'success' | 'error'; key: TranslationKey }> = {
  sentEmail: { kind: 'success', key: 'inviteSentEmailStaff' },
  existingLogin: { kind: 'success', key: 'inviteSentExistingStaff' },
  alreadyInvited: { kind: 'error', key: 'inviteAlreadyInvited' },
  notAllowed: { kind: 'error', key: 'notAllowed' },
  invalid: { kind: 'error', key: 'inviteInvalidEmail' },
  emailFailed: { kind: 'error', key: 'inviteEmailFailed' },
  other: { kind: 'error', key: 'somethingWentWrong' },
}

const smallButton = 'rounded-full border px-3 py-1 text-xs font-medium'

function usePlaceLabel(org: Org) {
  const { t, language } = useLanguage()
  return (brandId: string | null, branchId: string | null) => {
    const brand = org.brands.find((b) => b.id === brandId)
    const branch = org.branches.find((b) => b.id === branchId)
    const n = (x?: { name_en: string | null; name_ar: string | null }) => (x ? pickName({ en: x.name_en, ar: x.name_ar }, language) : '')
    if (branchId) return [n(branch), n(brand)].filter(Boolean).join(' · ')
    if (brandId) return n(brand)
    return t('wholeGroup')
  }
}

function InviteForm({ supabase, customerId, org, roles, onDone }: {
  supabase: SupabaseClient; customerId: string; org: Org; roles: Role[]; onDone: (r: InviteOutcome) => void
}) {
  const { t, language } = useLanguage()
  const placeLabel = usePlaceLabel(org)
  const [email, setEmail] = useState('')
  const [roleId, setRoleId] = useState('')
  const [placeId, setPlaceId] = useState('')
  const [busy, setBusy] = useState(false)
  const role = roles.find((r) => r.id === roleId)
  const places = !role ? [] : role.scope_level === 'brand'
    ? org.brands.map((b) => ({ id: b.id, label: placeLabel(b.id, null) }))
    : role.scope_level === 'branch'
      ? org.branches.map((b) => ({ id: b.id, label: placeLabel(b.brand_id, b.id) }))
      : []

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (!role) return
    const brandId = role.scope_level === 'brand' ? placeId
      : role.scope_level === 'branch' ? org.branches.find((b) => b.id === placeId)?.brand_id ?? null : null
    const branchId = role.scope_level === 'branch' ? placeId : null
    setBusy(true)
    const r = await inviteStaff(supabase, { email, roleId, customerId, brandId: brandId || null, branchId })
    setBusy(false)
    onDone(r)
  }

  const select = 'w-full rounded-lg border border-slate-300 bg-white px-3 py-2 text-base'
  return (
    <form onSubmit={submit} className="mb-4 rounded-xl bg-slate-50 p-4">
      <Field label={t('email')} type="email" required dir="ltr" value={email} onChange={(e) => setEmail(e.target.value)} />
      <label className="mb-4 block">
        <span className="mb-1 block text-sm font-medium text-slate-700">{t('role')}</span>
        <select required className={select} value={roleId} onChange={(e) => { setRoleId(e.target.value); setPlaceId('') }}>
          <option value="">{t('chooseRole')}</option>
          {roles.map((r) => <option key={r.id} value={r.id}>{pickName(r.name, language)}</option>)}
        </select>
      </label>
      {role && role.scope_level !== 'customer' && (
        <label className="mb-4 block">
          <span className="mb-1 block text-sm font-medium text-slate-700">{t('place')}</span>
          <select required className={select} value={placeId} onChange={(e) => setPlaceId(e.target.value)}>
            <option value="">{t('choosePlace')}</option>
            {places.map((p) => <option key={p.id} value={p.id}>{p.label}</option>)}
          </select>
        </label>
      )}
      <Button type="submit" busy={busy} busyLabel={t('sending')}>{t('sendInvite')}</Button>
    </form>
  )
}

export function OrgStaff({ supabase, customerId, org, perms, readOnly, myUserId }: {
  supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean; myUserId: string
}) {
  const { t, language } = useLanguage()
  const placeLabel = usePlaceLabel(org)
  const [staff, setStaff] = useState<Staff | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const [inviting, setInviting] = useState(false)
  const [message, setMessage] = useState<{ kind: 'success' | 'error'; key: TranslationKey } | null>(null)
  const reload = () => setVersion((v) => v + 1)

  useEffect(() => {
    let cancelled = false
    loadStaff(supabase, customerId)
      .then((s) => { if (!cancelled) { setStaff(s); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, customerId, version])

  if (failed) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!staff) return <p className="text-slate-500">{t('loading')}</p>

  const canGive = assignableRoles(perms, staff.roleList)
  const roleName = (id: string) => pickName(staff.roleList.find((r) => r.id === id)?.name ?? null, language) || id
  const may = (roleId: string) => !readOnly && perms.has(`assign.${roleId}`)

  async function end(assignmentId: string) {
    if (!window.confirm(t('confirmEndRole'))) return
    try {
      await endRole(supabase, assignmentId)
      setMessage(null)
      reload()
    } catch (err) {
      console.error(err)
      const code = (err as { code?: string }).code
      setMessage({ kind: 'error', key: code === '23514' ? 'lastOwner' : code === 'P0002' ? 'notAllowed' : 'somethingWentWrong' })
    }
  }

  async function cancel(id: string) {
    try { await cancelInvite(supabase, id); reload() } catch (err) { console.error(err); setMessage({ kind: 'error', key: 'notAllowed' }) }
  }

  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('staffHelp')}</p>
      {message && <Message kind={message.kind}>{t(message.key)}</Message>}
      {!readOnly && canGive.length > 0 && (
        inviting
          ? <InviteForm supabase={supabase} customerId={customerId} org={org} roles={canGive}
              onDone={(r) => { setMessage(outcomeMessage[r]); if (r === 'sentEmail' || r === 'existingLogin' || r === 'emailFailed') { setInviting(false); reload() } }} />
          : <div className="mb-4"><Button type="button" onClick={() => { setInviting(true); setMessage(null) }}>+ {t('inviteStaff')}</Button></div>
      )}

      {staff.invites.map((i) => (
        <div key={i.id} className="mb-2 flex flex-wrap items-center justify-between gap-2 rounded-lg bg-amber-50 px-3 py-2 text-sm">
          <span>{t('pendingInvite')}: <span dir="ltr">{i.email}</span> · {roleName(i.role_id)} · {placeLabel(i.brand_id, i.branch_id)}</span>
          {may(i.role_id) && <button type="button" onClick={() => cancel(i.id)} className="font-medium text-red-700 hover:underline">{t('cancelInvite')}</button>}
        </div>
      ))}

      {staff.people.length === 0 ? <Message kind="info">{t('noStaff')}</Message> : (
        <ul className="flex flex-col gap-2">
          {staff.people.map((p) => (
            <li key={p.id} className="rounded-xl p-3 ring-1 ring-slate-200">
              <p className="font-medium">
                {pickName(p.name, language) || <span dir="ltr">{p.email}</span>}
                {p.id === myUserId && <span className="ms-2 text-xs text-slate-500">({t('you')})</span>}
              </p>
              {pickName(p.name, language) && <p className="text-sm text-slate-500" dir="ltr">{p.email}</p>}
              <ul className="mt-2 flex flex-col gap-1">
                {staff.roles.filter((r) => r.userId === p.id).map((r) => (
                  <li key={r.assignmentId} className="flex flex-wrap items-center justify-between gap-2 text-sm">
                    <span><span className="text-emerald-700">{roleName(r.roleId)}</span> · {placeLabel(r.brandId, r.branchId)}</span>
                    {may(r.roleId) && (
                      <button type="button" onClick={() => end(r.assignmentId)}
                        className={`${smallButton} border-red-200 text-red-700 hover:bg-red-50`}>{t('endRole')}</button>
                    )}
                  </li>
                ))}
              </ul>
            </li>
          ))}
        </ul>
      )}
    </div>
  )
}
