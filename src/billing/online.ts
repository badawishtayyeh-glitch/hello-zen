// Paying online. The database holds every payment and refund; the server
// function online-payments is the only one that talks to PayTabs. A phone
// never tells the database that it paid.
import type { SupabaseClient } from '@supabase/supabase-js'
import { must } from '../orders/api.ts'
import type { Split } from './api.ts'

// The function answers errors like the database does: { error, code, details }.
// No readable answer counts as a lost connection (an error without a code).
async function callOnline<T>(supabase: SupabaseClient, body: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.functions.invoke('online-payments', { body })
  if (!error) return data as T
  let answer: { error?: string; code?: string; details?: string } = {}
  try { answer = await (error as { context?: Response }).context!.json() } catch { /* no answer */ }
  throw Object.assign(new Error(answer.error ?? 'No answer'), { code: answer.code, details: answer.details })
}

// ---------------------------------------------------------------------------
// A guest's phone
// ---------------------------------------------------------------------------
export type OnlineState = 'waiting' | 'checking' | 'paid' | 'failed' | 'returned'
export type OnlineTry = {
  id: string; bill_id: string; amount: number; tip: number; currency: string; url: string | null; mode: 'practice' | 'test' | 'live'; state: OnlineState
}
export type GuestOnline = { offered: boolean; practice: boolean; last: OnlineTry | null }
export const isOpenTry = (last: OnlineTry | null | undefined) => last?.state === 'waiting' || last?.state === 'checking'
export async function guestOnline(supabase: SupabaseClient, key: string): Promise<GuestOnline> {
  return must(supabase.rpc('guest_online', { p_key: key }))
}
export type OnlineStart = { billId?: string | null; orderNo?: number; split?: Split | null; amount: number; tip: number; expectedTotal: number; language: string }
// Returns the address of the payment page. The same id again gives the same page.
export async function startOnline(supabase: SupabaseClient, key: string, v: OnlineStart, submissionId: string): Promise<string> {
  return (await callOnline<{ url: string }>(supabase, {
    action: 'start', key, bill_id: v.billId ?? null, order_no: v.orderNo ?? null, split: v.split ?? null, amount: v.amount, tip: v.tip,
    expected_total: v.expectedTotal, submission_id: submissionId, language: v.language,
  })).url
}
export async function checkOnline(supabase: SupabaseClient, key: string, id: string) {
  await callOnline(supabase, { action: 'check', key, id })
}
export async function stopOnline(supabase: SupabaseClient, key: string) {
  await must(supabase.rpc('guest_stop_online', { p_key: key }))
}
export async function pressPractice(supabase: SupabaseClient, key: string, id: string, pay: boolean) {
  await callOnline(supabase, { action: 'practice', key, id, pay })
}

// ---------------------------------------------------------------------------
// Staff
// ---------------------------------------------------------------------------
export type OpenOnline = {
  due: boolean
  refunds: {
    id: string; bill_id: string; bill_no: number; amount: number; currency: string; reason: 'refund' | 'undone' | 'extra'
    status: 'waiting' | 'sending' | 'failed'; message: string | null; tran_ref: string | null; mode: OnlineTry['mode']; created_at: string
  }[]
  problems: { id: string; bill_id: string; bill_no: number; amount: number; currency: string; message: string | null; tran_ref: string | null }[]
}
export async function loadOpenOnline(supabase: SupabaseClient, branchId: string): Promise<OpenOnline> {
  return must(supabase.rpc('open_online_payments', { p_branch_id: branchId }))
}
// Never stops anyone's work: what was not done stays waiting.
export async function doOnlineWork(supabase: SupabaseClient, branchId: string) {
  try { await callOnline(supabase, { action: 'work', branch_id: branchId }) } catch (err) { console.error(err) }
}
export async function releaseOnline(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('release_online_payment', { p_id: id }))
}
export async function retryOnlineRefund(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('retry_online_refund', { p_id: id }))
}
export async function settleOnlineRefund(supabase: SupabaseClient, id: string, note: string) {
  await must(supabase.rpc('settle_online_refund', { p_id: id, p_note: note }))
}

// ---------------------------------------------------------------------------
// Settings of a company
// ---------------------------------------------------------------------------
export type OnlineMode = 'off' | 'practice' | 'test' | 'live'
export type OnlineSettings = { mode: OnlineMode; test_profile_id: string | null; live_profile_id: string | null }
export async function loadOnlineSettings(supabase: SupabaseClient, companyId: string): Promise<OnlineSettings | null> {
  const rows = await must<OnlineSettings[]>(supabase.from('online_payment_settings').select('mode, test_profile_id, live_profile_id').eq('legal_entity_id', companyId))
  return rows[0] ?? null
}
// Key left empty: the saved one stays.
export async function saveOnlineSettings(supabase: SupabaseClient, companyId: string, v: { mode: OnlineMode; profileId: string; serverKey: string }) {
  await must(supabase.rpc('set_online_payment_settings', {
    p_legal_entity_id: companyId, p_mode: v.mode, p_profile_id: v.profileId.trim() || null, p_server_key: v.serverKey.trim() || null,
  }))
}
