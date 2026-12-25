// History of a restaurant group (the audit log), newest first, in plain
// words: what happened, to what, by whom, when, and what exactly changed.
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { Language, TranslationKey } from '../i18n/translations.ts'
import { Message } from '../components/ui.tsx'
import { pickName, type Names } from '../auth/workplaces.ts'
import {
  SHOWN_FIELDS, auditActionKey, loadAuditLookups, loadAuditPage, type AuditEntry, type AuditLookups,
} from '../org/audit.ts'
import { formatMoney } from '../menu/api.ts'
import type { Method } from '../billing/api.ts'
import { greyButton } from '../org/view.ts'
import { formatDate } from '../setup/view.ts'

const setupTables = new Set(['review_cases', 'review_links', 'bills', 'bill_discounts', 'payments', 'refunds', 'cash_sessions', 'cash_movements', 'orders', 'pager_counters', 'order_items', 'branch_devices', 'branch_item_states', 'dining_areas', 'dining_tables', 'kitchen_stations', 'station_routes', 'opening_hours', 'special_days', 'branch_ordering_settings', 'branch_charge_rates'])

type T = (key: TranslationKey) => string

function when(iso: string, language: Language) {
  return new Intl.DateTimeFormat(language === 'ar' ? 'ar-JO-u-nu-latn' : 'en-GB', { dateStyle: 'medium', timeStyle: 'short' })
    .format(new Date(iso))
}

function nameOf(n: Names | undefined, language: Language) {
  return n ? pickName(n, language) : ''
}

function who(e: AuditEntry, l: AuditLookups, t: T, language: Language) {
  if (!e.actor_user_id) return t('auditBySystem')
  const p = l.people.get(e.actor_user_id)
  if (!p) return t('auditByOutsider')
  return nameOf(p.name, language) || p.email || t('auditSomeone')
}

// What the entry is about, e.g. "Sweifieh", "Cashier · sara@zen.jo · Sweifieh".
function subject(e: AuditEntry, l: AuditLookups, t: T, language: Language) {
  const fromValues = (): Names => ({ en: (e.new_values?.name_en as string) ?? null, ar: (e.new_values?.name_ar as string) ?? null })
  const place = (brandId: string | null, branchId: string | null) =>
    nameOf(l.places.get(branchId ?? brandId ?? ''), language) || t('wholeGroup')
  if (e.table_name === 'assignments') {
    const a = l.assignments.get(e.row_id)
    if (!a) return ''
    const p = l.people.get(a.user_id)
    return [nameOf(l.roles.get(a.role_id), language), (p && (nameOf(p.name, language) || p.email)) || t('auditSomeone'), place(a.brand_id, a.branch_id)].join(' · ')
  }
  if (e.table_name === 'invitations') {
    const i = l.invitations.get(e.row_id)
    return i ? [nameOf(l.roles.get(i.role_id), language), i.email, place(i.brand_id, i.branch_id)].join(' · ') : ''
  }
  const own = nameOf(l.places.get(e.row_id), language) || pickName(fromValues(), language) || String(e.new_values?.name ?? '')
  // Setup changes happen at one branch: say which.
  return [own, setupTables.has(e.table_name) && nameOf(l.places.get(e.branch_id ?? ''), language)].filter(Boolean).filter((x, i, all) => all.indexOf(x) === i).join(' · ')
}

// For edits: "Phone: 0791 → 0792". Only fields a person cares about.
function changes(e: AuditEntry, l: AuditLookups, t: T, language: Language) {
  if (e.action === 'charge_rate.set' && e.new_values) {
    const v = e.new_values
    return [`${t('serviceCharge')} ${v.service_percent}% · ${t('salesTax')} ${v.tax_percent}% · ${t('fromDate').replace('{date}', formatDate(String(v.starts_on), language))}`]
  }
  if (e.action === 'qr_ordering.paused' && e.new_values?.reason) return [String(e.new_values.reason)]
  if (e.action === 'order_item.cancelled' && e.new_values) {
    return [`${t('orderN').replace('{n}', String(e.new_values.order_no))} · ${e.new_values.quantity} ×`, String(e.new_values.reason ?? '')].filter(Boolean)
  }
  if (e.action === 'order.paid' && e.new_values) {
    return [`${t('orderN').replace('{n}', String(e.new_values.order_no))} · ${formatMoney(Number(e.new_values.total), String(e.new_values.currency))}`]
  }
  if (['bills', 'bill_discounts', 'payments', 'refunds', 'cash_sessions', 'cash_movements'].includes(e.table_name) && (e.new_values ?? e.old_values)) {
    const v = (e.new_values ?? e.old_values)!   // a removed discount has only old values
    const money = (x: unknown) => formatMoney(Number(x), String(v.currency ?? ''))
    return [
      v.bill_no != null && t('billN').replace('{n}', String(v.bill_no)),
      v.method != null && t(`method_${v.method as Method}`),
      v.amount != null && money(v.amount), v.total != null && money(v.total),
      v.value != null && (v.kind === 'percent' ? `${Number(v.value)}%` : money(v.value)),
      Number(v.tip) > 0 && `${t('tip')} ${money(v.tip)}`,
      v.opening_float != null && `${t('openingFloatPlain')} ${money(v.opening_float)}`,
      v.counted != null && `${t('counted')} ${money(v.counted)} · ${t('expected')} ${money(v.expected)}`,
      v.reason != null && String(v.reason), v.note != null && String(v.note),
    ].filter((x) => x !== false)
  }
  if (e.action === 'billing_settings.updated' && e.old_values && e.new_values) {
    const o = e.old_values, v = e.new_values
    return ([['cashier_discount_percent', 'cashierLimit'], ['manager_discount_percent', 'managerLimit'], ['cash_rounding', 'roundCashTo']] as const)
      .filter(([k]) => Number(o[k]) !== Number(v[k])).map(([k, label]) => `${t(label)}: ${Number(o[k])} → ${Number(v[k])}`)
  }
  if (e.table_name === 'review_cases' && e.new_values) return [t(`stars_${e.new_values.stars as 1}`)]
  if (e.table_name === 'review_links') return [e.old_values?.name, (e.new_values ?? e.old_values)?.url].filter(Boolean).map(String)
  if (e.action === 'review_settings.updated' && e.new_values) return [`${t('reviewCaseStars')} ${t(e.new_values.case_up_to_stars === 3 ? 'reviewCaseStars3' : 'reviewCaseStars2')}`]
  if (e.table_name === 'review_delegations' && e.new_values) {
    const day = e.new_values.ends_at && t('handoverUntil').replace('{date}', when(String(e.new_values.ends_at), language))
    return [e.new_values.email, day].filter(Boolean).map(String)
  }
  if (e.action === 'pager_counter.updated' && e.old_values && e.new_values) {
    const v = e.new_values
    return [
      'name' in v && `${t('counterNameShort')}: ${e.old_values.name} → ${v.name}`,
      'is_in_use' in v && t(v.is_in_use ? 'inUse' : 'outOfUse'),
      'announce_each_item' in v && `${t('announceEach')}: ${t(v.announce_each_item ? 'yes' : 'no')}`,
    ].filter((x) => x !== false)
  }
  if (e.action === 'kitchen_screen.updated' && e.old_values && e.new_values) {
    return e.old_values.name === e.new_values.name ? [] : [`${t('screenName')}: ${e.old_values.name} → ${e.new_values.name}`]
  }
  if (!e.old_values || !e.new_values) return []
  const show = (field: string, v: unknown) => {
    if (v === null || v === undefined || v === '') return t('emptyValue')
    if (field === 'legal_entity_id') return nameOf(l.places.get(String(v)), language) || '?'
    if (field === 'status') return v === 'suspended' ? t('statusSuspended') : v === 'active' ? t('statusActive') : String(v)
    return String(v)
  }
  return Object.entries(SHOWN_FIELDS)
    .filter(([field]) => field in e.new_values!)
    .map(([field, label]) => `${t(label)}: ${show(field, e.old_values![field])} → ${show(field, e.new_values![field])}`)
}

async function loadHistory(supabase: SupabaseClient, customerId: string, older: AuditEntry[]) {
  const page = await loadAuditPage(supabase, customerId, older.length ? older[older.length - 1].id : undefined)
  const all = [...older, ...page.entries]
  const l = await loadAuditLookups(supabase, customerId, all)
  return { all, l, more: page.more }
}

export function OrgHistory({ supabase, customerId }: { supabase: SupabaseClient; customerId: string }) {
  const { t, language } = useLanguage()
  const [entries, setEntries] = useState<AuditEntry[] | null>(null)
  const [lookups, setLookups] = useState<AuditLookups | null>(null)
  const [more, setMore] = useState(false)
  const [busy, setBusy] = useState(false)
  const [failed, setFailed] = useState(false)

  useEffect(() => {
    let cancelled = false
    loadHistory(supabase, customerId, [])
      .then((r) => { if (!cancelled) { setEntries(r.all); setLookups(r.l); setMore(r.more) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, customerId])

  async function showOlder() {
    if (!entries) return
    setBusy(true)
    try {
      const r = await loadHistory(supabase, customerId, entries)
      setEntries(r.all); setLookups(r.l); setMore(r.more)
    } catch (err) { console.error(err); setFailed(true) }
    setBusy(false)
  }

  if (failed) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!entries || !lookups) return <p className="text-slate-500">{t('loading')}</p>

  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('historyHelp')}</p>
      {entries.length === 0
        ? <Message kind="info">{t('noHistory')}</Message>
        : (
          <ol className="flex flex-col gap-2">
            {entries.map((e) => {
              const key = auditActionKey(e)
              const label = key in SAFE_KEYS ? t(key as TranslationKey) : t('auditOther')
              const about = subject(e, lookups, t, language)
              const lines = changes(e, lookups, t, language)
              return (
                <li key={e.id} className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
                  <div className="flex flex-wrap items-baseline justify-between gap-x-3">
                    <p className="font-medium">{label}{about && <span className="font-normal text-slate-700">: <bdi>{about}</bdi></span>}</p>
                    <time className="text-sm text-slate-500" dateTime={e.occurred_at}>{when(e.occurred_at, language)}</time>
                  </div>
                  <p className="text-sm text-slate-500"><bdi>{who(e, lookups, t, language)}</bdi></p>
                  {lines.length > 0 && (
                    <ul className="mt-1 text-sm text-slate-600">
                      {lines.map((x) => <li key={x}><bdi>{x}</bdi></li>)}
                    </ul>
                  )}
                </li>
              )
            })}
          </ol>
        )}
      {more && (
        <div className="mt-4 text-center">
          <button type="button" className={greyButton} disabled={busy} onClick={showOlder}>{busy ? t('loading') : t('loadMore')}</button>
        </div>
      )}
    </div>
  )
}

// Action labels that exist in the translations (anything else shows "Change recorded").
const SAFE_KEYS: Record<string, true> = Object.fromEntries([
  'customer_created', 'customer_updated', 'customer_status_changed', 'customer_support_window_changed', 'customer_archived',
  'legal_entity_created', 'legal_entity_updated', 'legal_entity_archived', 'legal_entity_unarchived',
  'brand_created', 'brand_updated', 'brand_archived', 'brand_unarchived',
  'branch_created', 'branch_updated', 'branch_archived', 'branch_unarchived',
  'assignment_granted', 'assignment_ended', 'assignment_updated',
  'invitation_created', 'invitation_emailSent', 'invitation_accepted', 'invitation_cancelled', 'invitation_updated',
  'charge_rate_cancelled', 'charge_rate_set', 'dining_area_archived', 'dining_area_created',
  'dining_area_updated', 'dining_table_archived', 'dining_table_created', 'dining_table_qr_code_replaced',
  'dining_table_updated', 'kitchen_station_archived', 'kitchen_station_created', 'kitchen_station_updated',
  'opening_hours_last_order_changed', 'opening_hours_updated', 'qr_ordering_paused', 'qr_ordering_resumed',
  'qr_ordering_turned_off', 'qr_ordering_turned_on', 'special_day_created', 'special_day_removed',
  'special_day_updated', 'station_route_created', 'station_route_removed', 'station_route_updated',
  'order_item_cancelled', 'branch_item_state_created', 'branch_item_state_updated',
  'kitchen_screen_created', 'kitchen_screen_updated', 'kitchen_screen_new_code', 'kitchen_screen_paired',
  'order_paid', 'pager_counter_created', 'pager_counter_updated', 'pager_counter_archived', 'pager_counter_qr_code_replaced',
  'kitchen_screen_disconnected', 'kitchen_screen_sold_out_changed',
  'bill_uncollected', 'bill_cancelled', 'bill_discount_given', 'bill_discount_removed', 'billing_settings_updated',
  'payment_taken', 'payment_undone', 'refund_made', 'tax_settings_updated',
  'online_payment_settings_updated', 'online_payment_returned', 'online_refund_settled',
  'review_case_taken', 'review_case_closed', 'review_settings_updated', 'review_link_added', 'review_link_removed',
  'review_handover_given', 'review_handover_taken_back', 'reviews_viewed_by_platform', 'reports_viewed_by_platform',
  'cash_session_opened', 'cash_session_closed', 'cash_session_money_in', 'cash_session_money_out',
].map((k) => ['audit_' + k, true]))
