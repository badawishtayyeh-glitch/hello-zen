// Database calls used by the Platform screens. Every call runs as the
// signed-in Platform admin, so the database's own rules decide what is
// allowed (Platform roles also need two-step login).
import { FunctionsHttpError, type SupabaseClient } from '@supabase/supabase-js'

export type CustomerStatus = 'trial' | 'active' | 'suspended'

export type CustomerRow = {
  id: string
  name_en: string | null
  name_ar: string | null
  status: CustomerStatus
  default_country: string
  default_currency: string
  created_at: string
  owners: number
  pendingOwnerInvites: PendingInvite[]
}

export type PendingInvite = { id: string; email: string; expires_at: string }

export type NewCustomer = { nameEn: string; nameAr: string; country: string; currency: string }

// Problems with the form, before anything is sent. Returns translation keys.
export function newCustomerProblems(c: NewCustomer): ('nameRequired' | 'countryInvalid' | 'currencyInvalid')[] {
  const problems: ('nameRequired' | 'countryInvalid' | 'currencyInvalid')[] = []
  if (!c.nameEn.trim() && !c.nameAr.trim()) problems.push('nameRequired')
  if (!/^[A-Z]{2}$/.test(c.country.trim().toUpperCase())) problems.push('countryInvalid')
  if (!/^[A-Z]{3}$/.test(c.currency.trim().toUpperCase())) problems.push('currencyInvalid')
  return problems
}

export async function listCustomers(supabase: SupabaseClient): Promise<CustomerRow[]> {
  const { data, error } = await supabase.from('customers')
    .select('id, name_en, name_ar, status, default_country, default_currency, created_at')
    .is('archived_at', null)
    .order('created_at', { ascending: false })
  if (error) throw error

  const { data: owners, error: ownersError } = await supabase.from('assignments')
    .select('customer_id').eq('role_id', 'customer_owner').is('ends_at', null)
  if (ownersError) throw ownersError

  const { data: invites, error: invitesError } = await supabase.from('invitations')
    .select('id, customer_id, email, expires_at').eq('role_id', 'customer_owner')
    .is('accepted_at', null).is('cancelled_at', null).gt('expires_at', new Date().toISOString())
  if (invitesError) throw invitesError

  const count = (rows: { customer_id: string | null }[] | null, id: string) =>
    (rows ?? []).filter((r) => r.customer_id === id).length

  return (data ?? []).map((c) => ({
    ...(c as Omit<CustomerRow, 'owners' | 'pendingOwnerInvites'>),
    owners: count(owners, c.id),
    pendingOwnerInvites: (invites ?? []).filter((i) => i.customer_id === c.id)
      .map((i) => ({ id: i.id as string, email: i.email as string, expires_at: i.expires_at as string })),
  }))
}

export async function createCustomer(supabase: SupabaseClient, c: NewCustomer): Promise<string> {
  const { data, error } = await supabase.from('customers').insert({
    name_en: c.nameEn.trim() || null,
    name_ar: c.nameAr.trim() || null,
    default_country: c.country.trim().toUpperCase(),
    default_currency: c.currency.trim().toUpperCase(),
  }).select('id').single()
  if (error) throw error
  return data.id as string
}

export async function setCustomerStatus(supabase: SupabaseClient, id: string, status: CustomerStatus) {
  const { data, error } = await supabase.from('customers').update({ status }).eq('id', id).select('id')
  if (error) throw error
  if (!data || data.length === 0) throw new Error('Not allowed')
}

export type InviteResult =
  | { ok: true; emailSent: boolean; existingLogin: boolean }
  | { ok: false; reason: 'alreadyInvited' | 'notAllowed' | 'invalidEmail' | 'emailFailed' | 'other' }

// Uses the invite-staff server function: it creates the invite (the
// database checks the rights) and sends the email to new people.
export async function inviteOwner(supabase: SupabaseClient, customerId: string, email: string): Promise<InviteResult> {
  const { data, error } = await supabase.functions.invoke('invite-staff', {
    body: { email: email.trim(), role_id: 'customer_owner', customer_id: customerId },
  })
  if (!error) return { ok: true, emailSent: Boolean(data?.email_sent), existingLogin: Boolean(data?.existing_login) }

  let status = 0
  let code: string | undefined
  if (error instanceof FunctionsHttpError) {
    const res = error.context as Response
    status = res.status
    try { code = (await res.json())?.code } catch { /* not JSON */ }
  }
  if (status === 409 || code === '23505') return { ok: false, reason: 'alreadyInvited' }
  if (status === 403) return { ok: false, reason: 'notAllowed' }
  if (status === 400) return { ok: false, reason: 'invalidEmail' }
  if (status === 502) return { ok: false, reason: 'emailFailed' }
  return { ok: false, reason: 'other' }
}

// Withdraw a pending invite (for example to send a fresh one).
export async function cancelInvite(supabase: SupabaseClient, invitationId: string) {
  const { error } = await supabase.rpc('cancel_invitation', { p_invitation_id: invitationId })
  if (error) throw error
}
