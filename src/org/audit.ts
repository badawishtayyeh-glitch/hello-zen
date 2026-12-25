// Reading a restaurant group's history (the audit log) and turning each entry
// into plain words. The database only lets Owners and Administrators of the
// group (and Platform Super Admins) read it; nobody can change it.
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Names } from '../auth/workplaces.ts'

export type AuditEntry = {
  id: number
  occurred_at: string
  actor_user_id: string | null
  action: string
  table_name: string
  row_id: string
  branch_id: string | null
  old_values: Record<string, unknown> | null
  new_values: Record<string, unknown> | null
}

// Names needed to describe entries: people, roles, places, and the staff
// roles / invites that entries point at.
export type AuditLookups = {
  people: Map<string, { email: string | null; name: Names }>
  roles: Map<string, Names>
  places: Map<string, Names>   // customer, companies, brands, branches (archived ones too)
  assignments: Map<string, { user_id: string; role_id: string; brand_id: string | null; branch_id: string | null }>
  invitations: Map<string, { email: string; role_id: string; brand_id: string | null; branch_id: string | null }>
}

export const AUDIT_PAGE_SIZE = 30

// One page, newest first. Pass the last id you have to get older entries.
export async function loadAuditPage(supabase: SupabaseClient, customerId: string, beforeId?: number) {
  let q = supabase.from('audit_log')
    .select('id, occurred_at, actor_user_id, action, table_name, row_id, branch_id, old_values, new_values')
    .eq('customer_id', customerId).order('id', { ascending: false }).limit(AUDIT_PAGE_SIZE + 1)
  if (beforeId !== undefined) q = q.lt('id', beforeId)
  const { data, error } = await q
  if (error) throw error
  const rows = (data ?? []) as AuditEntry[]
  return { entries: rows.slice(0, AUDIT_PAGE_SIZE), more: rows.length > AUDIT_PAGE_SIZE }
}

const names = (x: { name_en: string | null; name_ar: string | null }): Names => ({ en: x.name_en, ar: x.name_ar })

export async function loadAuditLookups(supabase: SupabaseClient, customerId: string, entries: AuditEntry[]): Promise<AuditLookups> {
  const ids = (table: string) => [...new Set(entries.filter((e) => e.table_name === table).map((e) => e.row_id))]
  const assignmentIds = ids('assignments')
  const invitationIds = ids('invitations')
  const none = Promise.resolve({ data: [], error: null })

  const [cu, le, br, bn, ro, as, inv, pc] = await Promise.all([
    supabase.from('customers').select('id, name_en, name_ar').eq('id', customerId),
    supabase.from('legal_entities').select('id, name_en, name_ar').eq('customer_id', customerId),
    supabase.from('brands').select('id, name_en, name_ar').eq('customer_id', customerId),
    supabase.from('branches').select('id, name_en, name_ar').eq('customer_id', customerId),
    supabase.from('roles').select('id, name_en, name_ar'),
    assignmentIds.length ? supabase.from('assignments').select('id, user_id, role_id, brand_id, branch_id').in('id', assignmentIds) : none,
    invitationIds.length ? supabase.from('invitations').select('id, email, role_id, brand_id, branch_id').in('id', invitationIds) : none,
    ids('pager_counters').length ? supabase.from('pager_counters').select('id, name').in('id', ids('pager_counters')) : none,
  ])
  for (const x of [cu, le, br, bn, ro, as, inv, pc]) if (x.error) throw x.error

  const places = new Map<string, Names>()
  for (const list of [cu.data, le.data, br.data, bn.data]) for (const x of list ?? []) places.set(x.id, names(x))
  for (const x of pc.data ?? []) places.set(x.id, { en: x.name, ar: x.name })
  const roles = new Map<string, Names>((ro.data ?? []).map((x) => [x.id, names(x)]))
  const assignments = new Map((as.data ?? []).map((x) => [x.id as string, x]))
  const invitations = new Map((inv.data ?? []).map((x) => [x.id as string, x]))

  // People: whoever did something, plus whoever a staff role belongs to.
  // People outside the group (for example Hello-Zen staff) stay hidden.
  const personIds = new Set<string>()
  for (const e of entries) if (e.actor_user_id) personIds.add(e.actor_user_id)
  for (const a of assignments.values()) personIds.add(a.user_id)
  const people = new Map<string, { email: string | null; name: Names }>()
  if (personIds.size) {
    const p = await supabase.from('user_profiles').select('id, email, name_en, name_ar').in('id', [...personIds])
    if (p.error) throw p.error
    for (const x of p.data ?? []) people.set(x.id, { email: x.email, name: names(x) })
  }
  return { people, roles, places, assignments, invitations }
}

// Fields worth showing when something was edited, with their label keys.
export const SHOWN_FIELDS = {
  name_en: 'nameEn', name_ar: 'nameAr', city: 'city', phone: 'phone',
  registration_number: 'registrationNumber', tax_number: 'taxNumber', country: 'countryCode',
  legal_entity_id: 'company', status: 'statusLabel', default_currency: 'currency',
  name: 'tableName', seats: 'seats', last_order_minutes: 'minutesBeforeClosing',
} as const

// The kind of change, as a translation key. Invite emails being sent are
// recorded as an edit of the invite; they get their own wording.
export function auditActionKey(e: AuditEntry): string {
  const changed = Object.keys(e.new_values ?? {})
  if (e.action === 'invitation.updated' && changed.length === 1 && changed[0] === 'email_sent_at') return 'audit_invitation_emailSent'
  return 'audit_' + e.action.replaceAll('.', '_')
}
