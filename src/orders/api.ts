// Database calls for Phase 4: orders, table sessions, the kitchen and its
// screens. Staff calls run as the signed-in person; a paired kitchen tablet
// has no login and sends its key instead. The database checks every call.
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Names } from '../auth/workplaces.ts'
import type { DietaryTag } from '../menu/api.ts'

type Named = { name_en: string | null; name_ar: string | null }
export const names = (r: Named): Names => ({ en: r.name_en, ar: r.name_ar })

const TIMEOUT_MS = 12_000
type Call = { abortSignal: (s: AbortSignal) => PromiseLike<{ data: unknown; error: unknown }> }
export async function must<T>(call: Call): Promise<T> {
  const { data, error } = await call.abortSignal(AbortSignal.timeout(TIMEOUT_MS))
  if (error) throw error
  return data as T
}

// No answer from the database (connection lost, timeout), as opposed to an
// answer that says no. Database errors always carry a code.
export const isConnectionError = (err: unknown) => !(err as { code?: string })?.code

export type ItemStatus = 'waiting_payment' | 'sent' | 'preparing' | 'ready' | 'served' | 'cancelled'

// ---------------------------------------------------------------------------
// Tables with guests
// ---------------------------------------------------------------------------
export type OrderItem = Named & {
  id: string; batch_id: string; line_no: number; quantity: number; line_total: number; note: string | null; status: ItemStatus
  options: (Named & { line_no: number })[]
}
export type Order = {
  id: string; order_no: number; source: 'qr' | 'staff' | 'pager'; guest_name: string | null; currency: string
  phone: { id: string; ended_at: string | null } | null   // the guest's phone that sent it
  batches: { id: string; batch_no: number; created_at: string; total: number }[]; items: OrderItem[]
}
// A guest asked on their phone to pay. bill_id empty = there was no bill yet.
export type PayRequest = {
  id: string; guest_session_id: string; bill_id: string | null; method: 'cash' | 'card' | 'cliq'; amount: number; tip: number
  items: { order_item_id: string; quantity: number }[] | null; created_at: string
}
export type TableSession = {
  id: string; table_id: string; created_at: string; opened_by_guest: boolean; guests_checked_at: string | null; orders: Order[]
  requests: PayRequest[]   // open ones only
}
// Guests started this by phone and nobody has looked yet.
export const isNewGuests = (s: TableSession | undefined) => Boolean(s?.opened_by_guest && !s.guests_checked_at)

export async function loadSessions(supabase: SupabaseClient, branchId: string): Promise<TableSession[]> {
  const today = await must<string | null>(supabase.rpc('branch_business_date', { p_branch_id: branchId }))
  // Forgotten sessions of an earlier working day no longer count.
  const rows = await must<TableSession[]>(supabase.from('table_sessions')
    .select(`id, table_id, created_at, opened_by_guest, guests_checked_at,
      requests:bill_requests!bill_requests_session_fkey (id, guest_session_id, bill_id, method, amount, tip, items, created_at),
      orders:orders!orders_session_fkey (
      id, order_no, source, guest_name, currency, phone:guest_sessions!orders_guest_fkey (id, ended_at),
      batches:order_batches!order_batches_order_fkey (id, batch_no, created_at, total),
      items:order_items!order_items_order_fkey (
        id, batch_id, line_no, name_en, name_ar, quantity, line_total, note, status,
        options:order_item_options!order_item_options_item_fkey (line_no, name_en, name_ar)))`)
    .eq('branch_id', branchId).is('closed_at', null).is('requests.closed_at', null).gte('business_date', today ?? '9999-12-31'))
  for (const s of rows) {
    s.requests.sort((a, b) => a.created_at.localeCompare(b.created_at))
    s.orders.sort((a, b) => a.order_no - b.order_no)
    for (const o of s.orders) {
      o.batches.sort((a, b) => a.batch_no - b.batch_no)
      const batchNo = new Map(o.batches.map((b) => [b.id, b.batch_no]))
      o.items.sort((a, b) => batchNo.get(a.batch_id)! - batchNo.get(b.batch_id)! || a.line_no - b.line_no)
      for (const i of o.items) i.options.sort((a, b) => a.line_no - b.line_no)
    }
  }
  return rows
}

export async function freeTable(supabase: SupabaseClient, sessionId: string, evenIfNotServed: boolean) {
  await must(supabase.rpc('free_table', { p_session_id: sessionId, p_even_if_not_served: evenIfNotServed }))
}
export async function moveSession(supabase: SupabaseClient, sessionId: string, tableId: string) {
  await must(supabase.rpc('move_table_session', { p_session_id: sessionId, p_table_id: tableId }))
}
export async function confirmGuests(supabase: SupabaseClient, sessionId: string) {
  await must(supabase.rpc('confirm_table_guests', { p_session_id: sessionId }))
}
export async function closePayRequest(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('close_bill_request', { p_request_id: id }))
}
// Cancels what the kitchen has not started, disconnects the phone, and frees
// the table when nothing else is left there. started: what a manager must decide.
export async function rejectOrder(supabase: SupabaseClient, orderId: string): Promise<{ started: number; table_freed: boolean }> {
  return must(supabase.rpc('reject_guest_order', { p_order_id: orderId }))
}
export async function moveItems(supabase: SupabaseClient, itemIds: string[], from: ItemStatus, to: ItemStatus) {
  await must(supabase.rpc('move_order_items', { p_item_ids: itemIds, p_from: from, p_to: to }))
}
export async function cancelItems(supabase: SupabaseClient, itemIds: string[], reason: string) {
  await must(supabase.rpc('cancel_order_items', { p_item_ids: itemIds, p_reason: reason.trim() || null }))
}

// ---------------------------------------------------------------------------
// Counter orders (the Pager): order, pay, prepare, collect
// ---------------------------------------------------------------------------
export type PagerItem = Pick<OrderItem, 'id' | 'name_en' | 'name_ar' | 'quantity' | 'line_total' | 'note' | 'status' | 'options'>
export type PagerOrder = {
  id: string; order_no: number; guest_name: string | null; currency: string; counter_id: string; counter_name: string
  created_at: string; paid_at: string | null; due: number; pickup_code: string | null; items: PagerItem[]
}
export type PagerState = 'unpaid' | 'preparing' | 'ready' | 'collected' | 'cancelled'
export function pagerState(items: { status: ItemStatus }[]): PagerState {
  const has = (...s: ItemStatus[]) => items.some((i) => s.includes(i.status))
  return has('waiting_payment') ? 'unpaid' : has('sent', 'preparing') ? 'preparing' : has('ready') ? 'ready' : has('served') ? 'collected' : 'cancelled'
}
export async function loadPagerOrders(supabase: SupabaseClient, branchId: string): Promise<PagerOrder[]> {
  return must(supabase.rpc('pager_orders', { p_branch_id: branchId }))
}
export async function sendPagerOrder(supabase: SupabaseClient, v: {
  branchId: string; counterId: string; items: BasketLine[]; submissionId: string; guestName: string; expectedTotal: number
}): Promise<{ order_no: number; pickup_code: string }> {
  return must(supabase.rpc('place_pager_order', {
    p_branch_id: v.branchId, p_counter_id: v.counterId, p_items: v.items, p_submission_id: v.submissionId,
    p_guest_name: v.guestName.trim() || null, p_expected_total: v.expectedTotal,
  }))
}

// ---------------------------------------------------------------------------
// The menu, prices and sending
// ---------------------------------------------------------------------------
export type MenuOption = Named & { option_id: string; price: number; is_default: boolean; sold_out: boolean }
export type MenuGroup = Named & { option_group_id: string; min_choices: number; max_choices: number; options: MenuOption[] }
export type MenuItem = Named & {
  product_id: string; price: number; sold_out: boolean; option_groups: MenuGroup[]
  description_en: string | null; description_ar: string | null; photo_path: string | null; calories: number | null; dietary_tags: DietaryTag[]
}
export type Menu = Named & {
  menu_id: string; currency: string; active_now: boolean; sections: (Named & { category_id: string; items: MenuItem[] })[]
}
export async function loadOrderMenu(supabase: SupabaseClient, branchId: string): Promise<Menu[]> {
  return must(supabase.rpc('branch_order_menu', { p_branch_id: branchId }))
}

export type BasketLine = { menu_id: string; product_id: string; quantity: number; option_ids: string[]; note: string }
export type Quote = { currency: string; subtotal: number; service_percent: number; tax_percent: number; service_charge: number; tax: number; total: number; lines: { line_total: number }[] }
export async function quoteOrder(supabase: SupabaseClient, branchId: string, items: BasketLine[]): Promise<Quote> {
  return must(supabase.rpc('quote_order', { p_branch_id: branchId, p_items: items }))
}
export async function sendOrder(supabase: SupabaseClient, v: {
  branchId: string; tableId: string; items: BasketLine[]; submissionId: string; orderId: string | null; guestName: string; expectedTotal: number
}): Promise<{ order_no: number }> {
  return must(supabase.rpc('place_staff_order', {
    p_branch_id: v.branchId, p_table_id: v.tableId, p_items: v.items, p_submission_id: v.submissionId,
    p_order_id: v.orderId, p_guest_name: v.guestName.trim() || null, p_expected_total: v.expectedTotal,
  }))
}

// A random id. (crypto.randomUUID is missing when a phone opens the app over
// plain http during development.)
export function newId(): string {
  const b = crypto.getRandomValues(new Uint8Array(16))
  b[6] = (b[6] & 0x0f) | 0x40
  b[8] = (b[8] & 0x3f) | 0x80
  const h = [...b].map((x) => x.toString(16).padStart(2, '0')).join('')
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`
}

// ---------------------------------------------------------------------------
// Kitchen
// ---------------------------------------------------------------------------
export type KitchenItem = Named & {
  item_id: string; order_id: string; order_no: number; source: Order['source']; batch_id: string
  table_name: string | null; guest_name: string | null
  station_id: string; station_name_en: string | null; station_name_ar: string | null
  quantity: number; note: string | null; options: (Named & { group_name_en: string | null; group_name_ar: string | null })[]
  status: ItemStatus; sent_at: string; status_changed_at: string
}
export async function loadKitchen(supabase: SupabaseClient, branchId: string, stationId: string): Promise<KitchenItem[]> {
  return must(supabase.rpc('kitchen_items', { p_branch_id: branchId, p_station_id: stationId || null }))
}

// ---------------------------------------------------------------------------
// Sold out
// ---------------------------------------------------------------------------
export type Dish = Named & { product_id: string; sold_out: boolean; options: (Named & { option_id: string; sold_out: boolean })[] }
export type SoldOutTarget = { productId: string } | { optionId: string }
const target = (x: SoldOutTarget) => 'productId' in x
  ? { p_product_id: x.productId, p_option_id: null } : { p_product_id: null, p_option_id: x.optionId }

export async function loadDishes(supabase: SupabaseClient, branchId: string): Promise<Dish[]> {
  const seen = new Map<string, Dish>()   // a dish on two menus is listed once
  for (const m of await loadOrderMenu(supabase, branchId)) for (const s of m.sections) for (const i of s.items) {
    if (!seen.has(i.product_id)) seen.set(i.product_id, { ...i, options: i.option_groups.flatMap((g) => g.options) })
  }
  return [...seen.values()]
}
export async function setSoldOut(supabase: SupabaseClient, branchId: string, x: SoldOutTarget, soldOut: boolean) {
  await must(supabase.rpc('set_sold_out', { p_branch_id: branchId, ...target(x), p_sold_out: soldOut }))
}

// ---------------------------------------------------------------------------
// Managers: kitchen screens
// ---------------------------------------------------------------------------
export type KitchenScreen = {
  id: string; name: string; station_id: string | null; pair_code_expires_at: string | null
  paired_at: string | null; last_seen_at: string | null; disconnected_at: string | null
}
export type PairCode = { screen_id: string; code: string; expires_at: string }

export async function loadScreens(supabase: SupabaseClient, branchId: string): Promise<KitchenScreen[]> {
  return must(supabase.from('branch_devices')
    .select('id, name, station_id, pair_code_expires_at, paired_at, last_seen_at, disconnected_at')
    .eq('branch_id', branchId).order('created_at'))
}
export async function addScreen(supabase: SupabaseClient, branchId: string, name: string, stationId: string): Promise<PairCode> {
  return must(supabase.rpc('add_kitchen_screen', { p_branch_id: branchId, p_name: name, p_station_id: stationId || null }))
}
export async function changeScreen(supabase: SupabaseClient, id: string, name: string, stationId: string) {
  await must(supabase.rpc('change_kitchen_screen', { p_screen_id: id, p_name: name, p_station_id: stationId || null }))
}
export async function newScreenCode(supabase: SupabaseClient, id: string): Promise<PairCode> {
  return must(supabase.rpc('new_screen_code', { p_screen_id: id }))
}
export async function disconnectScreen(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('disconnect_screen', { p_screen_id: id }))
}

// ---------------------------------------------------------------------------
// The paired tablet itself
// ---------------------------------------------------------------------------
export type ScreenWork = {
  screen_name: string; branch_name_en: string | null; branch_name_ar: string | null
  station_id: string | null; station_name_en: string | null; station_name_ar: string | null
  now: string; items: KitchenItem[]
}
export async function pairScreen(supabase: SupabaseClient, code: string): Promise<{ key: string }> {
  return must(supabase.rpc('pair_screen', { p_code: code }))
}
export async function screenWork(supabase: SupabaseClient, key: string): Promise<ScreenWork> {
  return must(supabase.rpc('screen_work', { p_key: key }))
}
export async function screenMoveItems(supabase: SupabaseClient, key: string, itemIds: string[], from: ItemStatus, to: ItemStatus) {
  await must(supabase.rpc('screen_move_items', { p_key: key, p_item_ids: itemIds, p_from: from, p_to: to }))
}
export async function screenDishes(supabase: SupabaseClient, key: string): Promise<Dish[]> {
  return must(supabase.rpc('screen_dishes', { p_key: key }))
}
export async function screenSetSoldOut(supabase: SupabaseClient, key: string, x: SoldOutTarget, soldOut: boolean) {
  await must(supabase.rpc('screen_set_sold_out', { p_key: key, ...target(x), p_sold_out: soldOut }))
}
