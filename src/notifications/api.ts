// The bell, a person's email choices, reports by email, and the timer.
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Language, TranslationKey } from '../i18n/translations.ts'
import { pickName, type Workplace } from '../auth/workplaces.ts'
import { formatMoney } from '../menu/api.ts'
import { must } from '../orders/api.ts'

type PlaceNames = Partial<Record<'customer_en' | 'customer_ar' | 'brand_en' | 'brand_ar' | 'branch_en' | 'branch_ar', string | null>>
export type EmailKind = 'review_case' | 'review_case_late' | 'price_request' | 'price_decided' | 'tax_refused'
type Price = { item_en: string | null; item_ar: string | null; currency: string; current: number; requested: number }
export type Notification = {
  id: string; created_at: string; is_read: boolean; customer_id: string; brand_id: string | null; branch_id: string | null; place: PlaceNames
} & (
  | { kind: 'review_case' | 'review_case_late'; data: { stars: number } }
  | { kind: 'price_request'; data: Price & { second: boolean } }
  | { kind: 'price_decided'; data: Price & { approved: boolean; note: string | null } }
  | { kind: 'cash_difference'; data: { difference: number; currency: string; cashier: { email: string | null; name_en: string | null; name_ar: string | null } | null } }
  | { kind: 'tax_refused'; data: { company_en: string | null; company_ar: string | null; branch_id: string } }
)
export type Bell = { unread: number; more: boolean; items: Notification[] }

export async function loadBell(supabase: SupabaseClient, before: string | null = null): Promise<Bell> {
  return must(supabase.rpc('my_notifications', { p_before: before }))
}
// Without ids: all of them.
export async function markRead(supabase: SupabaseClient, ids: string[] | null) {
  await must(supabase.rpc('mark_notifications_read', { p_ids: ids }))
}

const fill = (text: string, values: Record<string, unknown>) => text.replace(/\{(\w+)\}/g, (_, k) => String(values[k] ?? ''))
export function notificationText(n: Notification, t: (key: TranslationKey) => string, language: Language): string {
  switch (n.kind) {
    case 'review_case':
    case 'review_case_late':
      return fill(t(`note_${n.kind}`), n.data)
    case 'price_request':
    case 'price_decided': {
      const key = n.kind === 'price_request' ? (n.data.second ? 'note_price_second' : 'note_price_request') : n.data.approved ? 'note_price_yes' : 'note_price_no'
      return fill(t(key), {
        item: `\u2068${pickName({ en: n.data.item_en, ar: n.data.item_ar }, language)}\u2069`,
        current: formatMoney(n.data.current, n.data.currency), requested: formatMoney(n.data.requested, n.data.currency),
      })
    }
    case 'cash_difference': {
      const c = n.data.cashier
      return fill(t(Number(n.data.difference) < 0 ? 'note_cash_short' : 'note_cash_over'), {
        amount: formatMoney(Math.abs(Number(n.data.difference)), n.data.currency),
        cashier: `\u2068${pickName({ en: c?.name_en ?? null, ar: c?.name_ar ?? null }, language) || c?.email || '?'}\u2069`,
      })
    }
    case 'tax_refused':
      return fill(t('note_tax_refused'), { company: pickName({ en: n.data.company_en, ar: n.data.company_ar }, language) })
  }
}
export function placeText(p: PlaceNames, language: Language): string {
  return [pickName({ en: p.brand_en ?? null, ar: p.brand_ar ?? null }, language) || pickName({ en: p.customer_en ?? null, ar: p.customer_ar ?? null }, language),
    pickName({ en: p.branch_en ?? null, ar: p.branch_ar ?? null }, language)].filter(Boolean).join(' · ')
}

// Where a tap on a notification leads.
export type Target = { tab: 'reviews' | 'approvals' | 'branchPrices' | 'orders'; part?: 'cash' | 'bills'; branchId: string | null; assignmentId: string; count: number }
const TABS = { review_case: 'reviews', review_case_late: 'reviews', price_request: 'approvals', price_decided: 'branchPrices', cash_difference: 'orders', tax_refused: 'orders' } as const
export function targetOf(n: Notification, workplaces: Workplace[], count: number): Target | null {
  // The workplace nearest to where it happened.
  const covers = workplaces.filter((w) => w.customerId === n.customer_id && (!w.brandId || w.brandId === n.brand_id) && (!w.branchId || w.branchId === n.branch_id))
  const w = covers.at(-1)   // sorted from the whole group down to one branch
  return w ? {
    tab: TABS[n.kind], part: n.kind === 'cash_difference' ? 'cash' : n.kind === 'tax_refused' ? 'bills' : undefined,
    branchId: n.kind === 'tax_refused' ? n.data.branch_id : n.branch_id, assignmentId: w.assignmentId, count,
  } : null
}

// ---------------------------------------------------------------------------
// Emails
// ---------------------------------------------------------------------------
export type MailStatus = 'waiting' | 'sending' | 'sent' | 'practice' | 'failed' | 'skipped'
export type EmailSettings = {
  language: Language; kinds: EmailKind[]; off: EmailKind[]; live: boolean
  emails: { id: string; status: MailStatus; created_at: string; subject: string; html: string }[]
}
export async function loadEmailSettings(supabase: SupabaseClient): Promise<EmailSettings> {
  return must(supabase.rpc('my_email_settings'))
}
export async function saveEmailSettings(supabase: SupabaseClient, off: EmailKind[], language: Language) {
  await must(supabase.rpc('set_email_settings', { p_off: off, p_language: language }))
}

// ---------------------------------------------------------------------------
// Reports by email
// ---------------------------------------------------------------------------
export const RHYTHMS = ['day', 'week', 'month'] as const
export type Rhythm = (typeof RHYTHMS)[number]
export type ScheduledReport = { id: string; every: Rhythm; brand_id: string | null; branch_id: string | null; place: PlaceNames }
export async function loadScheduledReports(supabase: SupabaseClient, customerId: string): Promise<ScheduledReport[]> {
  return must(supabase.rpc('my_scheduled_reports', { p_customer_id: customerId }))
}
export async function addScheduledReport(supabase: SupabaseClient, customerId: string, place: { brandId: string | null; branchId: string | null }, every: Rhythm) {
  await must(supabase.rpc('add_scheduled_report', { p_customer_id: customerId, p_brand_id: place.brandId, p_branch_id: place.branchId, p_every: every }))
}
export async function removeScheduledReport(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('remove_scheduled_report', { p_id: id }))
}
export async function saveWeekStart(supabase: SupabaseClient, customerId: string, day: number) {
  const { data, error } = await supabase.from('customers').update({ week_starts_on: day }).eq('id', customerId).select('id')
  if (error) throw error
  if (!data?.length) throw new Error('Not allowed')
}

// ---------------------------------------------------------------------------
// The timer (Platform Super Admin)
// ---------------------------------------------------------------------------
export type TimerStatus = {
  runs: boolean; last_run_at: string | null; connected: boolean; last_answer_at: string | null; emails_live: boolean; tax_live: boolean
  emails: Partial<Record<MailStatus, number>>; last_error: string | null
  my_test: { status: MailStatus; subject: string | null; html: string | null } | null
}
export async function loadTimerStatus(supabase: SupabaseClient): Promise<TimerStatus> {
  return must(supabase.rpc('timer_status'))
}
// Also tells the timer where the server function is.
export async function runTimerTest(supabase: SupabaseClient, language: Language) {
  await must(supabase.rpc('send_test_email', { p_language: language }))
  const { error } = await supabase.functions.invoke('run-timer', { body: {} })
  if (error) throw new Error('timer_no_function')
}
