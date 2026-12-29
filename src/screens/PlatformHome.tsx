// Platform workplace: the list of restaurant groups (customers), creating a
// new one, inviting its Owner, and suspending / reactivating it.
import { useCallback, useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { Shell, type Account, type NavGroup } from '../components/Shell.tsx'
import { loadTimerStatus } from '../notifications/api.ts'
import { greenButton, greyButton } from '../org/view.ts'
import { PlatformTimer } from './PlatformTimer.tsx'
import { pickName } from '../auth/workplaces.ts'
import {
  cancelInvite, createCustomer, inviteOwner, listCustomers, newCustomerProblems, setCustomerStatus,
  type CustomerRow, type InviteResult,
} from '../platform/api.ts'

const statusLabel: Record<CustomerRow['status'], TranslationKey> = {
  trial: 'statusTrial', active: 'statusActive', suspended: 'statusSuspended',
}
const statusStyle: Record<CustomerRow['status'], string> = {
  trial: 'bg-sky-100 text-sky-800', active: 'bg-emerald-100 text-emerald-800', suspended: 'bg-red-100 text-red-800',
}

function inviteMessage(r: InviteResult): { kind: 'success' | 'error'; key: TranslationKey } {
  if (r.ok) return { kind: 'success', key: r.existingLogin ? 'inviteSentExisting' : 'inviteSentEmail' }
  const key: Record<typeof r.reason, TranslationKey> = {
    alreadyInvited: 'inviteAlreadyInvited', notAllowed: 'inviteNotAllowed', invalidEmail: 'inviteInvalidEmail',
    emailFailed: 'inviteEmailFailed', other: 'somethingWentWrong',
  }
  return { kind: 'error', key: key[r.reason] }
}

function NewGroupForm({ supabase, onCreated, onCancel }:
  { supabase: SupabaseClient; onCreated: () => void; onCancel: () => void }) {
  const { t } = useLanguage()
  const [form, setForm] = useState({ nameEn: '', nameAr: '', country: 'JO', currency: 'JOD' })
  const [problems, setProblems] = useState<TranslationKey[]>([])
  const [busy, setBusy] = useState(false)

  async function submit(e: FormEvent) {
    e.preventDefault()
    const found = newCustomerProblems(form)
    setProblems(found)
    if (found.length) return
    setBusy(true)
    try {
      await createCustomer(supabase, form)
      onCreated()
    } catch (err) {
      console.error(err)
      setProblems(['somethingWentWrong'])
    } finally {
      setBusy(false)
    }
  }

  const set = (k: keyof typeof form) => (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value })
  return (
    <form onSubmit={submit} className="mb-6 rounded-xl bg-ink-50 p-4">
      <h2 className="mb-3 font-semibold">{t('newGroup')}</h2>
      {problems.map((p) => <Message key={p} kind="error">{t(p)}</Message>)}
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" value={form.nameEn} onChange={set('nameEn')} />
        <Field label={t('nameAr')} dir="rtl" value={form.nameAr} onChange={set('nameAr')} />
        <Field label={`${t('country')} (${t('countryHelp')})`} dir="ltr" maxLength={2} value={form.country} onChange={set('country')} />
        <Field label={`${t('currency')} (${t('currencyHelp')})`} dir="ltr" maxLength={3} value={form.currency} onChange={set('currency')} />
      </div>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('creating')}>{t('create')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}

function GroupRow({ supabase, group, onChanged }:
  { supabase: SupabaseClient; group: CustomerRow; onChanged: () => void }) {
  const { t, language } = useLanguage()
  const [inviting, setInviting] = useState(false)
  const [email, setEmail] = useState('')
  const [busy, setBusy] = useState(false)
  const [result, setResult] = useState<{ kind: 'success' | 'error'; key: TranslationKey } | null>(null)

  async function sendInvite(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setResult(null)
    const r = await inviteOwner(supabase, group.id, email)
    setBusy(false)
    setResult(inviteMessage(r))
    if (r.ok || r.reason === 'emailFailed') {
      setEmail('')
      setInviting(false)
      onChanged()
    }
  }

  async function changeStatus() {
    const next = group.status === 'suspended' ? 'active' : 'suspended'
    if (next === 'suspended' && !window.confirm(t('confirmSuspend'))) return
    setBusy(true)
    try {
      await setCustomerStatus(supabase, group.id, next)
      onChanged()
    } catch (err) {
      console.error(err)
      setResult({ kind: 'error', key: 'somethingWentWrong' })
    } finally {
      setBusy(false)
    }
  }

  async function cancel(id: string) {
    setBusy(true)
    try {
      await cancelInvite(supabase, id)
      onChanged()
    } catch (err) {
      console.error(err)
      setResult({ kind: 'error', key: 'somethingWentWrong' })
    } finally {
      setBusy(false)
    }
  }

  const otherName = language === 'ar' ? group.name_en : group.name_ar
  return (
    <li className="rounded-xl p-4 ring-1 ring-ink-200">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <p className="font-semibold">{pickName({ en: group.name_en, ar: group.name_ar }, language)}</p>
          {otherName && <p className="text-sm text-ink-500">{otherName}</p>}
          <p className="mt-1 text-sm text-ink-600">
            {t('owners')}: {group.owners > 0 ? group.owners : t('noOwnerYet')}
            <span className="mx-2 text-ink-300">·</span>
            <span dir="ltr">{group.default_country} · {group.default_currency}</span>
          </p>
        </div>
        <span className={`rounded-full px-3 py-1 text-xs font-semibold ${statusStyle[group.status]}`}>{t(statusLabel[group.status])}</span>
      </div>

      {group.pendingOwnerInvites.map((i) => (
        <div key={i.id} className="mt-2 flex flex-wrap items-center justify-between gap-2 rounded-lg bg-orange-50 px-3 py-2 text-sm">
          <span>{t('pendingInvite')}: <span dir="ltr">{i.email}</span> ({t('expires')} {new Date(i.expires_at).toLocaleDateString(language === 'ar' ? 'ar-JO' : 'en-GB')})</span>
          <button type="button" disabled={busy} onClick={() => cancel(i.id)} className="font-medium text-red-700 hover:underline">{t('cancelInvite')}</button>
        </div>
      ))}

      {result && <div className="mt-3"><Message kind={result.kind}>{t(result.key)}</Message></div>}

      {inviting ? (
        <form onSubmit={sendInvite} className="mt-3">
          <Field label={t('ownerEmail')} type="email" required dir="ltr" value={email} onChange={(e) => setEmail(e.target.value)} />
          <div className="flex gap-3">
            <Button type="submit" busy={busy} busyLabel={t('sending')}>{t('sendInvite')}</Button>
            <Button type="button" variant="secondary" onClick={() => setInviting(false)}>{t('cancel')}</Button>
          </div>
        </form>
      ) : (
        <div className="mt-3 flex flex-wrap gap-2">
          <button type="button" onClick={() => { setInviting(true); setResult(null) }}
            className={greenButton}>
            {t('inviteOwner')}
          </button>
          <button type="button" disabled={busy} onClick={changeStatus}
            className={greyButton}>
            {t(group.status === 'suspended' ? 'reactivate' : 'suspend')}
          </button>
        </div>
      )}
    </li>
  )
}

// The two parts of the platform workplace.
export function PlatformHome({ supabase, account }: { supabase: SupabaseClient; account: Account }) {
  const { t } = useLanguage()
  const [part, setPart] = useState<'groups' | 'timer'>('groups')
  const [seesTimer, setSeesTimer] = useState(false)
  // Support staff may not see the timer: then it stays out of the menu.
  useEffect(() => {
    let cancelled = false
    loadTimerStatus(supabase).then(() => { if (!cancelled) setSeesTimer(true) }).catch((err) => { if (err?.code !== '42501') console.error(err) })
    return () => { cancelled = true }
  }, [supabase])
  const nav: NavGroup[] = [{ label: t('platform'), items: [
    { id: 'groups', label: t('restaurantGroups'), icon: 'structure' },
    ...(seesTimer ? [{ id: 'timer', label: t('timerTitle'), icon: 'timer' as const }] : []),
  ] }]
  return (
    <Shell account={account} nav={nav} current={part} onSelect={(id) => setPart(id as typeof part)} title={t(part === 'groups' ? 'restaurantGroups' : 'timerTitle')}>
      {part === 'groups' ? <Groups supabase={supabase} /> : <PlatformTimer supabase={supabase} />}
    </Shell>
  )
}

function Groups({ supabase }: { supabase: SupabaseClient }) {
  const { t } = useLanguage()
  const [groups, setGroups] = useState<CustomerRow[] | null>(null)
  const [failed, setFailed] = useState(false)
  const [showForm, setShowForm] = useState(false)
  const [justCreated, setJustCreated] = useState(false)

  const [version, setVersion] = useState(0)
  const load = useCallback(() => setVersion((v) => v + 1), [])

  useEffect(() => {
    let cancelled = false
    listCustomers(supabase)
      .then((rows) => { if (!cancelled) { setGroups(rows); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, version])

  return (
    <div>
      <p className="mb-4 text-sm text-ink-600">{t('restaurantGroupsHelp')}</p>
      {justCreated && <Message kind="success">{t('groupCreated')}</Message>}
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {showForm ? (
        <NewGroupForm supabase={supabase} onCancel={() => setShowForm(false)}
          onCreated={() => { setShowForm(false); setJustCreated(true); load() }} />
      ) : (
        <div className="mb-6"><Button type="button" onClick={() => { setShowForm(true); setJustCreated(false) }}>+ {t('newGroup')}</Button></div>
      )}
      {groups === null && !failed && <p className="text-ink-500">{t('loading')}</p>}
      {groups && groups.length === 0 && <Message kind="info">{t('noGroups')}</Message>}
      {groups && groups.length > 0 && (
        <ul className="flex flex-col gap-3">
          {groups.map((g) => <GroupRow key={g.id} supabase={supabase} group={g} onChanged={load} />)}
        </ul>
      )}
    </div>
  )
}
