// What a guest's phone may ask the database. There is no login: the table's
// code gives the phone a key, and every other call sends that key.
import type { SupabaseClient } from '@supabase/supabase-js'
import { must, type BasketLine, type ItemStatus, type Menu, type Quote } from '../orders/api.ts'
import type { BillStatus, PayLine, Split } from '../billing/api.ts'
import type { Sending } from '../orders/useBasket.ts'

type Named = { name_en: string | null; name_ar: string | null }
export type OrderingStatus = 'off' | 'paused' | 'closed' | 'last_order_passed' | 'open'
export type GuestMenu = {
  brand_name_en: string | null; brand_name_ar: string | null; branch_name_en: string | null; branch_name_ar: string | null
  table_name: string | null; counter_name: string | null; currency: string; ordering: OrderingStatus; menus: Menu[]
}
export type GuestItem = Named & {
  item_id: string; quantity: number; line_total: number; note: string | null; status: ItemStatus; can_cancel: boolean; options: Named[]
}
export type GuestOrder = { order_no: number; mine: boolean; guest_name: string | null; currency: string; paid: boolean; total: number; items: GuestItem[] }
// At a counter: only this phone's orders, and each is paid before it is made.
export type GuestOrders = { table_name: string | null; counter_name: string | null; announce_each_item: boolean | null; ordering: OrderingStatus; orders: GuestOrder[] }

export async function guestMenu(supabase: SupabaseClient, key: string): Promise<GuestMenu> {
  return must(supabase.rpc('guest_menu', { p_key: key }))
}
export async function guestOrders(supabase: SupabaseClient, key: string): Promise<GuestOrders> {
  return must(supabase.rpc('guest_orders', { p_key: key }))
}
export async function guestQuote(supabase: SupabaseClient, key: string, items: BasketLine[]): Promise<Quote> {
  return must(supabase.rpc('guest_quote', { p_key: key, p_items: items }))
}
export async function guestSend(supabase: SupabaseClient, key: string, v: Sending) {
  await must(supabase.rpc('guest_send', {
    p_key: key, p_items: v.items, p_submission_id: v.submissionId,
    p_guest_name: v.guestName.trim() || null, p_expected_total: v.expectedTotal,
  }))
}
export async function guestCancel(supabase: SupabaseClient, key: string, itemId: string) {
  await must(supabase.rpc('guest_cancel_items', { p_key: key, p_item_ids: [itemId] }))
}
// An order the cashier took. false = no such number and code.
export async function guestFollow(supabase: SupabaseClient, key: string, orderNo: number, code: string): Promise<boolean> {
  return must(supabase.rpc('guest_follow_order', { p_key: key, p_order_no: orderNo, p_pickup_code: code }))
}
export async function guestPrepTimes(supabase: SupabaseClient, key: string): Promise<Record<string, number>> {
  return must(supabase.rpc('guest_prep_times', { p_key: key }))
}

// The bills of the phone's table. id empty: staff have not made this bill yet.
export type AskMethod = 'cash' | 'card' | 'cliq'
export type GuestBill = {
  id: string | null; status: BillStatus; bill_no: number | null; currency: string; lines: (PayLine & { mine: boolean })[]
  gross: number; discount: number; subtotal: number; service_charge: number; tax: number; total: number
  paid: number; left: number; paid_items: Record<string, number>; held: number; held_items: Record<string, number>; refunded: number
}
export type GuestBills = { bills: GuestBill[]; cash_rounding: number; request: { bill_id: string | null; method: AskMethod; amount: number; tip: number; created_at: string } | null }
export async function guestBill(supabase: SupabaseClient, key: string): Promise<GuestBills> {
  return must(supabase.rpc('guest_bill', { p_key: key }))
}
export async function guestSplitBill(supabase: SupabaseClient, key: string, billId: string | null, split: Split): Promise<{ shares: number[] }> {
  return must(supabase.rpc('guest_split_bill', { p_key: key, p_bill_id: billId, p_split: split }))
}
// Tells staff; asking again replaces the question before, so repeating is harmless.
export async function guestAskToPay(supabase: SupabaseClient, key: string, v: { billId: string | null; method: AskMethod; split: Split | null; amount: number; tip: number }) {
  await must(supabase.rpc('guest_ask_to_pay', { p_key: key, p_bill_id: v.billId, p_method: v.method, p_split: v.split, p_amount: v.split ? null : v.amount, p_tip: v.tip }))
}
export async function guestTakeBack(supabase: SupabaseClient, key: string) {
  await must(supabase.rpc('guest_take_back_request', { p_key: key }))
}

// The visit is over (or the key was never good): only a new scan helps.
export const isEnded = (err: unknown) => (err as { code?: string })?.code === '42501'

// ---------------------------------------------------------------------------
// The visit
// ---------------------------------------------------------------------------
const KEY = 'hello-zen-guest-key'
export const savedKey = () => { try { return localStorage.getItem(KEY) } catch { return null } }
export function forgetVisit() {
  try { localStorage.removeItem(KEY); sessionStorage.clear() } catch { /* storage is off: nothing was kept */ }
}

// One scan per opened page, even when React starts the page twice.
let scanning: Promise<string | null> | null = null

// Returns the phone's key, or null when there is neither a code nor a key.
export function startVisit(supabase: SupabaseClient, code: string | null): Promise<string | null> {
  scanning ??= scan(supabase, code).catch((err) => { scanning = null; throw err })
  return scanning
}
async function scan(supabase: SupabaseClient, code: string | null) {
  const before = savedKey()
  if (!code) return before
  const { key } = await must<{ key: string }>(supabase.rpc('guest_scan', { p_code: code, p_key: before }))
  try {
    localStorage.setItem(KEY, key)
    // Take the code out of the address. Otherwise reopening this page at home
    // would count as a new scan and connect to the next guests' table.
    window.history.replaceState(null, '', '/t')
  } catch { /* storage is off: keep the code, so that a reload still works */ }
  return key
}
