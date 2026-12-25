// Database calls for Phase 5: bills, payments, refunds and cash drawers. The
// database works out and checks every amount; the app only shows them.
import type { SupabaseClient } from '@supabase/supabase-js'
import { must } from '../orders/api.ts'
import type { TaxDocument } from './tax.ts'

type Named = { name_en: string | null; name_ar: string | null }
export type Method = 'cash' | 'card' | 'cliq' | 'online'
export type BillStatus = 'open' | 'paying' | 'paid' | 'uncollected' | 'cancelled'
export type Piece = { order_item_id: string; quantity: number }

// A line as far as guests see it too.
export type PayLine = Named & { order_item_id: string; order_no: number; guest_name: string | null; quantity: number; gross: number; options: Named[] }
export type BillLine = PayLine & {
  order_id: string; item_discount: number; bill_discount: number; net: number
  service_percent: number; tax_percent: number; service_charge: number; tax: number; total: number
}
export type Discount = { id: string; order_item_id: string | null; kind: 'percent' | 'amount'; value: number; reason: string }
export type Payment = {
  id: string; method: Method; amount: number; tip: number; rounding: number; cash_given: number | null; change: number | null
  reference: string | null; status: 'succeeded' | 'undone'; created_at: string; mine: boolean
}
export type Refund = { id: string; method: Method; amount: number; tip: number; rounding: number; reference: string | null; reason: string; created_at: string; online: 'waiting' | 'done' | 'failed' | null }
export type Bill = {
  id: string; status: BillStatus; bill_no: number | null; whole_table: boolean; currency: string; table_session_id: string | null
  table_name: string | null; created_at: string; closed_at: string | null; close_reason: string | null
  discounts: Discount[]; lines: BillLine[]; order_ids: string[]
  gross: number; discount: number; subtotal: number; service_charge: number; tax: number; total: number
  paid: number; left: number; paid_items: Record<string, number>; held: number; held_items: Record<string, number>   // held: a guest is paying it online now
  online_now: { id: string; amount: number; tip: number; created_at: string }[]
  refunded: number; refunded_items: Record<string, number>
  payments: Payment[]; refunds: Refund[]
}
// discount_limit: the highest discount this person may give, empty = any.
export type BillDetails = Bill & { discount_limit: number | null; cash_rounding: number; tax_documents: TaxDocument[] }

export const isUnpaid = (b: { status: BillStatus }) => b.status === 'open' || b.status === 'paying'

// Money is added up in whole thousandths, never as fractions.
const milli = (v: number | string) => Math.round(Number(v) * 1000)
export const sum = (...v: (number | string)[]) => v.reduce<number>((s, x) => s + milli(x), 0) / 1000
export const minus = (a: number | string, b: number | string) => (milli(a) - milli(b)) / 1000
export function roundTo(amount: number, step: number): number {
  const s = milli(step)
  return s ? Math.round(milli(amount) / s) * s / 1000 : amount
}
export const percentOf = (amount: number, percent: number) => Math.round(milli(amount) * percent / 100) / 1000

// "12.5" or "١٢٫٥"; empty when it is not an amount.
export function parseAmount(text: string): number | null {
  const s = text.trim().replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660)).replace(/[٫,]/, '.')
  return /^(\d{1,6}(\.\d{0,3})?|\.\d{1,3})$/.test(s) ? Number(s) : null
}

// ---------------------------------------------------------------------------
// Bills
// ---------------------------------------------------------------------------
export async function loadBill(supabase: SupabaseClient, id: string): Promise<BillDetails> {
  return must(supabase.rpc('bill_details', { p_bill_id: id }))
}
export async function loadTableBills(supabase: SupabaseClient, sessionId: string): Promise<{ bills: Bill[]; unbilled_order_ids: string[] }> {
  return must(supabase.rpc('table_bills', { p_session_id: sessionId }))
}
export type BillRow = {
  id: string; bill_no: number | null; status: BillStatus; currency: string; created_at: string; closed_at: string | null
  table_name: string | null; total: number; left: number; refunded: number; order_nos: number[] | null
}
export type BranchBills = {
  date: string; today: string; bills: BillRow[]
  unbilled: { session_id: string; table_name: string; business_date: string; order_nos: number[] }[]
}
export async function loadBranchBills(supabase: SupabaseClient, branchId: string, date: string | null): Promise<BranchBills> {
  return must(supabase.rpc('branch_bills', { p_branch_id: branchId, p_date: date }))
}
// orderIds: only these orders; empty = everything of the table.
export async function makeTableBill(supabase: SupabaseClient, sessionId: string, orderIds: string[] | null): Promise<Bill> {
  return must(supabase.rpc('make_table_bill', { p_session_id: sessionId, p_order_ids: orderIds }))
}
export async function makePagerBill(supabase: SupabaseClient, orderId: string): Promise<Bill> {
  return must(supabase.rpc('make_pager_bill', { p_order_id: orderId }))
}
export async function cancelBill(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('cancel_bill', { p_bill_id: id }))
}
export async function closeUncollected(supabase: SupabaseClient, id: string, reason: string) {
  await must(supabase.rpc('close_uncollected_bill', { p_bill_id: id, p_reason: reason }))
}
export async function closeFreeBill(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('close_free_bill', { p_bill_id: id }))
}
export async function giveDiscount(supabase: SupabaseClient, id: string, v: { kind: Discount['kind']; value: number; reason: string; itemId: string }) {
  await must(supabase.rpc('give_bill_discount', { p_bill_id: id, p_kind: v.kind, p_value: v.value, p_reason: v.reason, p_order_item_id: v.itemId || null }))
}
export async function removeDiscount(supabase: SupabaseClient, discountId: string) {
  await must(supabase.rpc('remove_bill_discount', { p_discount_id: discountId }))
}

// ---------------------------------------------------------------------------
// Payments and refunds
// ---------------------------------------------------------------------------
export type Split = { way: 'equal'; people: number } | { way: 'percent'; percents: number[] } | { way: 'items'; shares: Piece[][] }
// Of what is still to be paid.
export async function splitBill(supabase: SupabaseClient, id: string, split: Split): Promise<{ total: number; shares: number[]; rest: number }> {
  return must(supabase.rpc('split_bill', { p_bill_id: id, p_split: split }))
}
export type NewPayment = { method: Method; amount: number; items?: Piece[]; tip: number; cash_given?: number; reference?: string }
export async function takePayment(supabase: SupabaseClient, billId: string, payment: NewPayment, expectedTotal: number, submissionId: string) {
  await must(supabase.rpc('take_payment', { p_bill_id: billId, p_payment: payment, p_expected_total: expectedTotal, p_submission_id: submissionId }))
}
export async function undoPayment(supabase: SupabaseClient, id: string, reason: string) {
  await must(supabase.rpc('undo_payment', { p_payment_id: id, p_reason: reason }))
}
export async function quoteRefund(supabase: SupabaseClient, billId: string, items: Piece[]): Promise<number> {
  return must(supabase.rpc('quote_refund', { p_bill_id: billId, p_items: items }))
}
export type NewRefund = { items: Piece[]; amount: number; tip: number; method: Method; reason: string; reference: string; drawerId: string }
export async function refundBill(supabase: SupabaseClient, billId: string, v: NewRefund, submissionId: string) {
  await must(supabase.rpc('refund_bill', {
    p_bill_id: billId, p_items: v.items, p_method: v.method, p_reason: v.reason, p_submission_id: submissionId, p_expected_amount: v.amount,
    p_tip: v.tip, p_reference: v.reference || null, p_cash_session_id: v.method === 'cash' ? v.drawerId || null : null,
  }))
}

// ---------------------------------------------------------------------------
// Cash drawers
// ---------------------------------------------------------------------------
export type Drawer = {
  id: string; currency: string; opening_float: number; opened_at: string; cashier_id: string | null
  closed_at: string | null; counted: number | null; expected: number | null; difference: number | null; note: string | null
  movements: { kind: 'in' | 'out'; amount: number; reason: string; created_at: string }[]
}
export type DrawerRow = Drawer & { cashier_email: string | null; cashier_name_en: string | null; cashier_name_ar: string | null }
export async function loadMyDrawer(supabase: SupabaseClient, branchId: string): Promise<Drawer | null> {
  return must(supabase.rpc('my_cash_session', { p_branch_id: branchId }))
}
export async function openDrawer(supabase: SupabaseClient, branchId: string, openingFloat: number) {
  await must(supabase.rpc('open_cash_session', { p_branch_id: branchId, p_opening_float: openingFloat }))
}
export async function moveCash(supabase: SupabaseClient, drawerId: string, kind: 'in' | 'out', amount: number, reason: string) {
  await must(supabase.rpc('add_cash_movement', { p_session_id: drawerId, p_kind: kind, p_amount: amount, p_reason: reason }))
}
export async function closeDrawer(supabase: SupabaseClient, drawerId: string, counted: number, note: string): Promise<Drawer> {
  return must(supabase.rpc('close_cash_session', { p_session_id: drawerId, p_counted: counted, p_note: note || null }))
}
export async function loadDrawers(supabase: SupabaseClient, branchId: string): Promise<DrawerRow[]> {
  return must(supabase.rpc('branch_cash_sessions', { p_branch_id: branchId }))
}
export type DayMoney = { date: string; currency: string; tips: number; methods: { method: Method; paid: number; refunded: number; tips: number }[] }
export async function loadDayMoney(supabase: SupabaseClient, branchId: string): Promise<DayMoney> {
  return must(supabase.rpc('branch_day_money', { p_branch_id: branchId }))
}

// ---------------------------------------------------------------------------
// A brand's rules
// ---------------------------------------------------------------------------
export type BillingSettings = { cashier_discount_percent: number; manager_discount_percent: number; cash_rounding: number }
export async function loadBillingSettings(supabase: SupabaseClient, brandId: string): Promise<BillingSettings> {
  const rows = await must<BillingSettings[]>(supabase.from('billing_settings')
    .select('cashier_discount_percent, manager_discount_percent, cash_rounding').eq('brand_id', brandId))
  // The same starting values as in the database.
  return rows[0] ?? { cashier_discount_percent: 10, manager_discount_percent: 25, cash_rounding: 0.01 }
}
export async function saveBillingSettings(supabase: SupabaseClient, brandId: string, v: BillingSettings) {
  await must(supabase.rpc('set_billing_settings', {
    p_brand_id: brandId, p_cashier_discount_percent: v.cashier_discount_percent, p_manager_discount_percent: v.manager_discount_percent,
    p_cash_rounding: v.cash_rounding,
  }))
}
