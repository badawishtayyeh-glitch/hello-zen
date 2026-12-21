// Loads "my workplaces": the person's active roles and the names of the
// places they work at. Everything is read through the database's security
// rules, so a person only ever gets their own roles and places.
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Language } from '../i18n/translations.ts'

export type Names = { en: string | null; ar: string | null }

export type Workplace = {
  assignmentId: string
  roleId: string
  scopeLevel: 'platform' | 'customer' | 'brand' | 'branch'
  role: Names
  customerId: string | null
  brandId: string | null
  branchId: string | null
  customer: Names | null
  brand: Names | null
  branch: Names | null
}

type AssignmentRow = {
  id: string; role_id: string; scope_level: Workplace['scopeLevel']
  customer_id: string | null; brand_id: string | null; branch_id: string | null
  starts_at: string; ends_at: string | null
}
type NamedRow = { id: string; name_en: string | null; name_ar: string | null }

// Show a name in the chosen language, falling back to the other one.
export function pickName(names: Names | null, language: Language): string {
  if (!names) return ''
  return (language === 'ar' ? names.ar || names.en : names.en || names.ar) ?? ''
}

export function isActive(row: { starts_at: string; ends_at: string | null }, now = new Date()): boolean {
  return new Date(row.starts_at) <= now && (row.ends_at === null || new Date(row.ends_at) > now)
}

const order = { platform: 0, customer: 1, brand: 2, branch: 3 }

async function namesById(supabase: SupabaseClient, table: string, ids: (string | null)[]) {
  const unique = [...new Set(ids.filter((x): x is string => Boolean(x)))]
  const map = new Map<string, Names>()
  if (unique.length === 0) return map
  const { data, error } = await supabase.from(table).select('id, name_en, name_ar').in('id', unique)
  if (error) throw error
  for (const r of (data ?? []) as NamedRow[]) map.set(r.id, { en: r.name_en, ar: r.name_ar })
  return map
}

export async function loadWorkplaces(supabase: SupabaseClient, userId: string):
  Promise<{ blocked: boolean; workplaces: Workplace[] }> {
  const { data: profile } = await supabase.from('user_profiles').select('is_blocked').eq('id', userId).maybeSingle()
  if (profile?.is_blocked) return { blocked: true, workplaces: [] }

  const { data, error } = await supabase.from('assignments')
    .select('id, role_id, scope_level, customer_id, brand_id, branch_id, starts_at, ends_at')
    .eq('user_id', userId)
  if (error) throw error
  const rows = ((data ?? []) as AssignmentRow[]).filter((r) => isActive(r))

  const { data: roleRows, error: roleError } = await supabase.from('roles').select('id, name_en, name_ar')
  if (roleError) throw roleError
  const roles = new Map(((roleRows ?? []) as NamedRow[]).map((r) => [r.id, { en: r.name_en, ar: r.name_ar }]))
  const customers = await namesById(supabase, 'customers', rows.map((r) => r.customer_id))
  const brands = await namesById(supabase, 'brands', rows.map((r) => r.brand_id))
  const branches = await namesById(supabase, 'branches', rows.map((r) => r.branch_id))

  const workplaces = rows.map((r) => ({
    assignmentId: r.id,
    roleId: r.role_id,
    scopeLevel: r.scope_level,
    role: roles.get(r.role_id) ?? { en: r.role_id, ar: r.role_id },
    customerId: r.customer_id,
    brandId: r.brand_id,
    branchId: r.branch_id,
    customer: r.customer_id ? customers.get(r.customer_id) ?? null : null,
    brand: r.brand_id ? brands.get(r.brand_id) ?? null : null,
    branch: r.branch_id ? branches.get(r.branch_id) ?? null : null,
  }))
  workplaces.sort((a, b) => order[a.scopeLevel] - order[b.scopeLevel])
  return { blocked: false, workplaces }
}
