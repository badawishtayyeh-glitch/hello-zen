// Database calls for a restaurant group's own screens (brands, branches,
// staff). Every call runs as the signed-in person, so the database's rules
// decide what they can see and change. The screens only hide buttons the
// person's role cannot use.
import { FunctionsHttpError, type SupabaseClient } from '@supabase/supabase-js'
import type { Names } from '../auth/workplaces.ts'

export type Brand = { id: string; name_en: string | null; name_ar: string | null }
export type Branch = {
  id: string; brand_id: string; name_en: string | null; name_ar: string | null
  city: string | null; phone: string | null
}
export type Org = {
  customer: { id: string; name_en: string | null; name_ar: string | null; status: string; default_currency: string } | null
  brands: Brand[]
  branches: Branch[]
}

export async function myPermissions(supabase: SupabaseClient, roleId: string): Promise<Set<string>> {
  const { data, error } = await supabase.from('role_permissions').select('permission_id').eq('role_id', roleId)
  if (error) throw error
  return new Set((data ?? []).map((r) => r.permission_id as string))
}

export async function loadOrg(supabase: SupabaseClient, customerId: string): Promise<Org> {
  const [c, b, r] = await Promise.all([
    supabase.from('customers').select('id, name_en, name_ar, status, default_currency').eq('id', customerId).maybeSingle(),
    supabase.from('brands').select('id, name_en, name_ar').eq('customer_id', customerId).is('archived_at', null).order('created_at'),
    supabase.from('branches').select('id, brand_id, name_en, name_ar, city, phone').eq('customer_id', customerId).is('archived_at', null).order('created_at'),
  ])
  for (const x of [c, b, r]) if (x.error) throw x.error
  return { customer: c.data, brands: (b.data ?? []) as Brand[], branches: (r.data ?? []) as Branch[] }
}

// Problems before saving: at least one name. Returns a translation key or null.
export function nameProblem(nameEn: string, nameAr: string): 'nameRequired' | null {
  return nameEn.trim() || nameAr.trim() ? null : 'nameRequired'
}
const clean = (s: string) => s.trim() || null

export async function createBrand(supabase: SupabaseClient, customerId: string, nameEn: string, nameAr: string) {
  const { error } = await supabase.from('brands').insert({ customer_id: customerId, name_en: clean(nameEn), name_ar: clean(nameAr) })
  if (error) throw error
}

export async function renameBrand(supabase: SupabaseClient, id: string, nameEn: string, nameAr: string) {
  const { data, error } = await supabase.from('brands').update({ name_en: clean(nameEn), name_ar: clean(nameAr) }).eq('id', id).select('id')
  if (error) throw error
  if (!data?.length) throw new Error('Not allowed')
}

export async function archiveBrand(supabase: SupabaseClient, id: string) {
  const { data, error } = await supabase.from('brands').update({ archived_at: new Date().toISOString() }).eq('id', id).select('id')
  if (error) throw error
  if (!data?.length) throw new Error('Not allowed')
}

export type BranchInput = { nameEn: string; nameAr: string; city: string; phone: string }

export async function createBranch(supabase: SupabaseClient, customerId: string, brandId: string, b: BranchInput, currency: string) {
  const { error } = await supabase.from('branches').insert({
    customer_id: customerId, brand_id: brandId, name_en: clean(b.nameEn), name_ar: clean(b.nameAr),
    city: clean(b.city), phone: clean(b.phone), currency,
  })
  if (error) throw error
}

export async function updateBranch(supabase: SupabaseClient, id: string, b: BranchInput) {
  const { data, error } = await supabase.from('branches')
    .update({ name_en: clean(b.nameEn), name_ar: clean(b.nameAr), city: clean(b.city), phone: clean(b.phone) })
    .eq('id', id).select('id')
  if (error) throw error
  if (!data?.length) throw new Error('Not allowed')
}

export async function archiveBranch(supabase: SupabaseClient, id: string) {
  const { data, error } = await supabase.from('branches').update({ archived_at: new Date().toISOString() }).eq('id', id).select('id')
  if (error) throw error
  if (!data?.length) throw new Error('Not allowed')
}

// ---------------------------------------------------------------------------
// Staff
// ---------------------------------------------------------------------------
export type Role = { id: string; scope_level: 'platform' | 'customer' | 'brand' | 'branch'; name: Names; sort_order: number }
export type StaffRole = {
  assignmentId: string; userId: string; roleId: string
  brandId: string | null; branchId: string | null
}
export type Person = { id: string; email: string | null; name: Names }
export type PendingStaffInvite = { id: string; email: string; role_id: string; brand_id: string | null; branch_id: string | null; expires_at: string }
export type Staff = { people: Person[]; roles: StaffRole[]; invites: PendingStaffInvite[]; roleList: Role[] }

export async function loadStaff(supabase: SupabaseClient, customerId: string): Promise<Staff> {
  const nowIso = new Date().toISOString()
  const [a, i, r] = await Promise.all([
    supabase.from('assignments').select('id, user_id, role_id, brand_id, branch_id, starts_at, ends_at')
      .eq('customer_id', customerId).or(`ends_at.is.null,ends_at.gt.${nowIso}`),
    supabase.from('invitations').select('id, email, role_id, brand_id, branch_id, expires_at')
      .eq('customer_id', customerId).is('accepted_at', null).is('cancelled_at', null).gt('expires_at', nowIso),
    supabase.from('roles').select('id, scope_level, name_en, name_ar, sort_order').order('sort_order'),
  ])
  for (const x of [a, i, r]) if (x.error) throw x.error
  const roles: StaffRole[] = (a.data ?? []).map((x) => ({
    assignmentId: x.id, userId: x.user_id, roleId: x.role_id, brandId: x.brand_id, branchId: x.branch_id,
  }))
  const ids = [...new Set(roles.map((x) => x.userId))]
  let people: Person[] = []
  if (ids.length) {
    const p = await supabase.from('user_profiles').select('id, email, name_en, name_ar').in('id', ids)
    if (p.error) throw p.error
    people = (p.data ?? []).map((x) => ({ id: x.id, email: x.email, name: { en: x.name_en, ar: x.name_ar } }))
  }
  const roleList: Role[] = (r.data ?? []).map((x) => ({
    id: x.id, scope_level: x.scope_level, name: { en: x.name_en, ar: x.name_ar }, sort_order: x.sort_order,
  }))
  return { people, roles, invites: (i.data ?? []) as PendingStaffInvite[], roleList }
}

// Roles this person may hand out ("assign.<role>" permissions of their role).
export function assignableRoles(perms: Set<string>, roleList: Role[]): Role[] {
  return roleList.filter((r) => r.scope_level !== 'platform' && perms.has(`assign.${r.id}`))
}

export type InviteOutcome = 'sentEmail' | 'existingLogin' | 'alreadyInvited' | 'notAllowed' | 'invalid' | 'emailFailed' | 'other'

export async function inviteStaff(supabase: SupabaseClient, args:
  { email: string; roleId: string; customerId: string; brandId: string | null; branchId: string | null }): Promise<InviteOutcome> {
  const { data, error } = await supabase.functions.invoke('invite-staff', {
    body: { email: args.email.trim(), role_id: args.roleId, customer_id: args.customerId, brand_id: args.brandId, branch_id: args.branchId },
  })
  if (!error) return data?.existing_login ? 'existingLogin' : 'sentEmail'
  let status = 0
  if (error instanceof FunctionsHttpError) status = (error.context as Response).status
  if (status === 409) return 'alreadyInvited'
  if (status === 403) return 'notAllowed'
  if (status === 400) return 'invalid'
  if (status === 502) return 'emailFailed'
  return 'other'
}

export async function endRole(supabase: SupabaseClient, assignmentId: string) {
  const { error } = await supabase.rpc('end_assignment', { p_assignment_id: assignmentId })
  if (error) throw error
}
