// The numbers of the dashboard and the lists to download. The database works
// everything out, and only for places the signed-in person may see.
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Method } from '../billing/api.ts'
import { must } from '../orders/api.ts'
import type { Topic } from '../reviews/api.ts'

type Named = { name_en: string | null; name_ar: string | null }
export type Place = { brandId: string | null; branchId: string | null }
export type Numbers = {
  sales: number; bills: number; average: number | null; discount: number; discount_count: number; service_charge: number; tax: number
  tips: number; refunds: number; refund_count: number; methods: { method: Method; paid: number; refunded: number }[]
  uncollected: number; uncollected_count: number; cancelled: number; cancelled_count: number; drawer_short: number; drawer_over: number
}
export type DayNumbers = { day: string; sales: number; bills: number; service_charge: number; tax: number; tips: number; refunds: number }
export type DishNumbers = Named & { product_id: string; quantity: number; sales: number }
export type PlaceNumbers = Named & { branch_id: string; brand_id: string; brand_name_en: string | null; brand_name_ar: string | null; sales: number; bills: number }
// now or before empty: nothing happened in this currency then.
export type Money = { currency: string; now: Numbers | null; before: Numbers | null; days: DayNumbers[]; places: PlaceNumbers[]; dishes: DishNumbers[] }
export type Report = {
  today: string; from: string; to: string; before_from: string; before_to: string; money: Money[]
  orders: { count: number; sources: Partial<Record<'qr' | 'staff' | 'pager', number>>; hours: Record<string, number> }
  kitchen_minutes: number | null; kitchen_minutes_before: number | null
  reviews: { count: number; average: number | null; open_cases: number }
}

// Without days: today.
export async function loadReport(supabase: SupabaseClient, customerId: string, place: Place, days: { from: string; to: string } | null): Promise<Report> {
  return must(supabase.rpc('business_report', {
    p_customer_id: customerId, p_brand_id: place.brandId, p_branch_id: place.branchId, p_from: days?.from ?? null, p_to: days?.to ?? null,
  }))
}

type Row = { id: string; at: string; local_time: string; day: string; branch_id: string; bill_no: number | null }
export type BillRow = Row & {
  table_name: string | null; status: 'paid' | 'uncollected'; currency: string; sales: number; discount: number; service_charge: number; tax: number
  total: number; paid: number; refunded: number; tax_invoice: string | null; close_reason: string | null
}
export type PaymentRow = Row & {
  kind: 'payment' | 'refund'; method: Method; currency: string; amount: number; rounding: number; tip: number; reference: string | null
  staff_en: string | null; staff_ar: string | null; staff_email: string | null; reason: string | null
}
export type ReviewRow = Row & { stars: number; topics: Topic[]; comment: string | null; from_receipt: boolean; case_status: 'open' | 'taken' | 'closed' | null }
export type Lists = { bills: BillRow; payments: PaymentRow; reviews: ReviewRow }
export type PlaceNames = Record<string, Named & { brand_name_en: string | null; brand_name_ar: string | null }>

// Reads every page, and says how many rows there are so far.
export async function loadRows<L extends keyof Lists>(
  supabase: SupabaseClient, list: L, customerId: string, place: Place, days: { from: string; to: string }, onCount: (n: number) => void,
): Promise<{ rows: Lists[L][]; places: PlaceNames }> {
  const rows: Lists[L][] = []
  for (;;) {
    const last = rows.at(-1)
    const page = await must<{ rows: Lists[L][]; more: boolean; places: PlaceNames }>(supabase.rpc('report_rows', {
      p_list: list, p_customer_id: customerId, p_brand_id: place.brandId, p_branch_id: place.branchId, p_from: days.from, p_to: days.to,
      p_after: last ? { at: last.at, id: last.id } : null,
    }))
    rows.push(...page.rows)
    onCount(rows.length)
    if (!page.more) return { rows, places: page.places }
  }
}
