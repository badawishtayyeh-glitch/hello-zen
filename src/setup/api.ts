// Database calls for Phase 3: tables and QR codes, kitchen stations, opening
// hours, the QR ordering switch, and service charge and tax rates.
// Every call runs as the signed-in person, so the database's rules decide
// what they can see and change. The screens only hide buttons a role cannot use.
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Names } from '../auth/workplaces.ts'

const clean = (s: string) => s.trim() || null

async function must<T>(p: PromiseLike<{ data: unknown; error: unknown }>): Promise<T> {
  const { data, error } = await p
  if (error) throw error
  return data as T
}
// Updates come back empty when the rules said no (instead of an error).
async function mustChange(p: PromiseLike<{ data: unknown; error: unknown }>) {
  const data = await must<unknown[]>(p)
  if (!data?.length) throw new Error('Not allowed')
}

export type At = { customerId: string; brandId: string; branchId: string }
const place = (at: At) => ({ customer_id: at.customerId, brand_id: at.brandId, branch_id: at.branchId })

type Named = { name_en: string | null; name_ar: string | null }
export type NameInput = { nameEn: string; nameAr: string }
const nameRow = (v: NameInput) => ({ name_en: clean(v.nameEn), name_ar: clean(v.nameAr) })
export const names = (r: Named): Names => ({ en: r.name_en, ar: r.name_ar })

// Today's date where the branch is, as "2026-12-24".
export const todayIn = (timeZone: string) => new Intl.DateTimeFormat('en-CA', { timeZone }).format(new Date())

export async function branchTimeZone(supabase: SupabaseClient, branchId: string): Promise<string> {
  const row = await must<{ time_zone: string }>(supabase.from('branches').select('time_zone').eq('id', branchId).single())
  return row.time_zone
}

// ---------------------------------------------------------------------------
// Areas, tables and QR codes
// ---------------------------------------------------------------------------
export type Area = Named & { id: string; sort_order: number }
export type Table = { id: string; area_id: string; name: string; seats: number; is_in_use: boolean; sort_order: number }

export async function loadTables(supabase: SupabaseClient, branchId: string): Promise<{ areas: Area[]; tables: Table[] }> {
  const [areas, tables] = await Promise.all([
    must<Area[]>(supabase.from('dining_areas').select('id, name_en, name_ar, sort_order')
      .eq('branch_id', branchId).is('archived_at', null).order('sort_order').order('created_at')),
    must<Table[]>(supabase.from('dining_tables').select('id, area_id, name, seats, is_in_use, sort_order')
      .eq('branch_id', branchId).is('archived_at', null)),
  ])
  // "T2" before "T10".
  const byName = new Intl.Collator('en', { numeric: true })
  return { areas, tables: tables.sort((a, b) => a.sort_order - b.sort_order || byName.compare(a.name, b.name)) }
}

export async function saveArea(supabase: SupabaseClient, at: At, id: string | null, v: NameInput, sortOrder: number) {
  if (id) await mustChange(supabase.from('dining_areas').update(nameRow(v)).eq('id', id).select('id'))
  else await must(supabase.from('dining_areas').insert({ ...place(at), ...nameRow(v), sort_order: sortOrder }))
}

export type TablesInput = { areaId: string; prefix: string; from: number; to: number; seats: number }
export const MAX_TABLES_AT_ONCE = 100
export function tablesProblem(v: TablesInput): 'tableNumbersInvalid' | 'seatsInvalid' | 'tableNameInvalid' | null {
  if (!Number.isInteger(v.from) || !Number.isInteger(v.to) || v.from < 0 || v.to < v.from || v.to - v.from >= MAX_TABLES_AT_ONCE) return 'tableNumbersInvalid'
  if (!Number.isInteger(v.seats) || v.seats < 1 || v.seats > 100) return 'seatsInvalid'
  if (`${v.prefix.trim()}${v.to}`.length > 20) return 'tableNameInvalid'
  return null
}
// Adds "T1" to "T20" in one go: either all of them are saved or none.
export async function addTables(supabase: SupabaseClient, at: At, v: TablesInput) {
  const rows = []
  for (let n = v.from; n <= v.to; n++) rows.push({ ...place(at), area_id: v.areaId, name: `${v.prefix.trim()}${n}`, seats: v.seats })
  await must(supabase.from('dining_tables').insert(rows))
}

export async function updateTable(supabase: SupabaseClient, id: string, change: Partial<{ name: string; seats: number; area_id: string; is_in_use: boolean }>) {
  await mustChange(supabase.from('dining_tables').update(change).eq('id', id).select('id'))
}
// Counters where guests order, pay and collect (the Pager).
export type Counter = { id: string; name: string; is_in_use: boolean; announce_each_item: boolean }
export async function loadCounters(supabase: SupabaseClient, branchId: string): Promise<Counter[]> {
  return must(supabase.from('pager_counters').select('id, name, is_in_use, announce_each_item')
    .eq('branch_id', branchId).is('archived_at', null).order('created_at'))
}
export async function loadCounterCodes(supabase: SupabaseClient, branchId: string): Promise<Map<string, string>> {
  const rows = await must<{ counter_id: string; code: string }[]>(
    supabase.from('pager_counter_codes').select('counter_id, code').eq('branch_id', branchId).is('replaced_at', null))
  return new Map(rows.map((r) => [r.counter_id, r.code]))
}
export async function addCounter(supabase: SupabaseClient, at: At, name: string) {
  await must(supabase.from('pager_counters').insert({ ...place(at), name }))
}
export async function updateCounter(supabase: SupabaseClient, id: string, change: Partial<Omit<Counter, 'id'>>) {
  await mustChange(supabase.from('pager_counters').update(change).eq('id', id).select('id'))
}
export async function replaceCounterCode(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('replace_counter_qr_code', { p_counter_id: id }))
}
export async function archiveSetupRow(supabase: SupabaseClient, table: 'dining_areas' | 'dining_tables' | 'kitchen_stations' | 'pager_counters', id: string) {
  await mustChange(supabase.from(table).update({ archived_at: new Date().toISOString() }).eq('id', id).select('id'))
}

// The current code of each table. Only people who may manage tables get any.
export async function loadQrCodes(supabase: SupabaseClient, branchId: string): Promise<Map<string, string>> {
  const rows = await must<{ table_id: string; code: string }[]>(
    supabase.from('table_qr_codes').select('table_id, code').eq('branch_id', branchId).is('replaced_at', null))
  return new Map(rows.map((r) => [r.table_id, r.code]))
}
export async function replaceQrCode(supabase: SupabaseClient, tableId: string) {
  await must(supabase.rpc('replace_table_qr_code', { p_table_id: tableId }))
}

// ---------------------------------------------------------------------------
// Kitchen stations and rules
// ---------------------------------------------------------------------------
export type Station = Named & { id: string; is_main: boolean; sort_order: number }
export type Route = { id: string; station_id: string; category_id: string | null; product_id: string | null }
type MenuName = Named & { id: string }
export type Stations = {
  stations: Station[]; routes: Route[]; categories: MenuName[]; products: (MenuName & { category_id: string })[]
}

export async function loadStations(supabase: SupabaseClient, at: At): Promise<Stations> {
  const [stations, routes, categories, products] = await Promise.all([
    must<Station[]>(supabase.from('kitchen_stations').select('id, name_en, name_ar, is_main, sort_order')
      .eq('branch_id', at.branchId).is('archived_at', null).order('is_main', { ascending: false }).order('sort_order').order('created_at')),
    must<Route[]>(supabase.from('station_routes').select('id, station_id, category_id, product_id').eq('branch_id', at.branchId)),
    must<MenuName[]>(supabase.from('menu_categories').select('id, name_en, name_ar')
      .eq('brand_id', at.brandId).is('archived_at', null).order('sort_order').order('created_at')),
    must<(MenuName & { category_id: string })[]>(supabase.from('products').select('id, category_id, name_en, name_ar')
      .eq('brand_id', at.brandId).is('archived_at', null).order('sort_order').order('created_at')),
  ])
  return { stations, routes, categories, products }
}

export async function saveStation(supabase: SupabaseClient, at: At, id: string | null, v: NameInput, sortOrder: number) {
  if (id) await mustChange(supabase.from('kitchen_stations').update(nameRow(v)).eq('id', id).select('id'))
  else await must(supabase.from('kitchen_stations').insert({ ...place(at), ...nameRow(v), sort_order: sortOrder }))
}
export async function makeMainStation(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('set_main_station', { p_station_id: id }))
}
export async function copyStations(supabase: SupabaseClient, fromBranchId: string, toBranchId: string) {
  await must(supabase.rpc('copy_station_setup', { p_from_branch_id: fromBranchId, p_to_branch_id: toBranchId }))
}

// stationId empty = remove the rule, so the next rule in line decides.
export async function setRoute(supabase: SupabaseClient, at: At, target: { categoryId: string } | { productId: string }, existing: Route | undefined, stationId: string) {
  if (!stationId) {
    if (existing) await mustChange(supabase.from('station_routes').delete().eq('id', existing.id).select('id'))
  } else if (existing) {
    await mustChange(supabase.from('station_routes').update({ station_id: stationId }).eq('id', existing.id).select('id'))
  } else {
    await must(supabase.from('station_routes').insert({
      ...place(at), station_id: stationId,
      ...('categoryId' in target ? { category_id: target.categoryId } : { product_id: target.productId }),
    }))
  }
}

// ---------------------------------------------------------------------------
// Opening hours and special days
// ---------------------------------------------------------------------------
export type Period = { opens_at: string; closes_at: string }          // "18:00", "01:00"
export type Week = Record<number, Period[]>                            // 1 = Monday ... 7 = Sunday
export const WEEK_ORDER = [7, 1, 2, 3, 4, 5, 6]                        // shown Sunday first
export type SpecialDay = Named & { id: string; starts_on: string; ends_on: string; is_closed: boolean; periods: Period[] }
export type Hours = { week: Week; special: SpecialDay[]; lastOrderMinutes: number }

const hhmm = (t: string) => t.slice(0, 5)

export async function loadHours(supabase: SupabaseClient, branchId: string, today: string): Promise<Hours> {
  const [periods, special, settings] = await Promise.all([
    must<(Period & { special_day_id: string | null; weekday: number | null })[]>(
      supabase.from('opening_hours').select('special_day_id, weekday, opens_at, closes_at').eq('branch_id', branchId).order('opens_at')),
    must<Omit<SpecialDay, 'periods'>[]>(supabase.from('special_days').select('id, name_en, name_ar, starts_on, ends_on, is_closed')
      .eq('branch_id', branchId).gte('ends_on', today).order('starts_on')),
    must<{ last_order_minutes: number }>(supabase.from('branch_ordering_settings').select('last_order_minutes').eq('branch_id', branchId).single()),
  ])
  const short = (p: Period): Period => ({ opens_at: hhmm(p.opens_at), closes_at: hhmm(p.closes_at) })
  const week: Week = { 1: [], 2: [], 3: [], 4: [], 5: [], 6: [], 7: [] }
  for (const p of periods) if (p.weekday) week[p.weekday].push(short(p))
  return {
    week, lastOrderMinutes: settings.last_order_minutes,
    special: special.map((s) => ({ ...s, periods: periods.filter((p) => p.special_day_id === s.id).map(short) })),
  }
}

export const periodsComplete = (list: Period[]) => list.every((p) => p.opens_at && p.closes_at)

export async function saveWeek(supabase: SupabaseClient, branchId: string, week: Week) {
  const periods = Object.entries(week).flatMap(([day, list]) => list.map((p) => ({ weekday: Number(day), ...p })))
  await must(supabase.rpc('set_opening_hours', { p_branch_id: branchId, p_periods: periods }))
}
export async function saveLastOrder(supabase: SupabaseClient, branchId: string, minutes: number) {
  await must(supabase.rpc('set_last_order_minutes', { p_branch_id: branchId, p_minutes: minutes }))
}

export type SpecialDayInput = NameInput & { startsOn: string; endsOn: string; isClosed: boolean; periods: Period[] }
export function specialDayProblem(v: SpecialDayInput): 'nameRequired' | 'datesInvalid' | 'periodsIncomplete' | null {
  if (!v.nameEn.trim() && !v.nameAr.trim()) return 'nameRequired'
  if (!v.startsOn || !v.endsOn || v.endsOn < v.startsOn) return 'datesInvalid'
  if (!v.isClosed && (!v.periods.length || !periodsComplete(v.periods))) return 'periodsIncomplete'
  return null
}
export async function saveSpecialDay(supabase: SupabaseClient, branchId: string, id: string | null, v: SpecialDayInput) {
  await must(supabase.rpc('save_special_day', {
    p_branch_id: branchId, p_special_day_id: id, p_name_en: clean(v.nameEn), p_name_ar: clean(v.nameAr),
    p_starts_on: v.startsOn, p_ends_on: v.endsOn, p_is_closed: v.isClosed, p_periods: v.isClosed ? [] : v.periods,
  }))
}
export async function removeSpecialDay(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('remove_special_day', { p_special_day_id: id }))
}

// ---------------------------------------------------------------------------
// The QR ordering switch
// ---------------------------------------------------------------------------
export type OrderingStatus = 'off' | 'paused' | 'closed' | 'last_order_passed' | 'open'
export type Ordering = {
  status: OrderingStatus; pausedUntil: string | null; pauseReason: string | null
  hasTables: boolean; hasHours: boolean; hasRates: boolean
}

export async function loadOrdering(supabase: SupabaseClient, branchId: string): Promise<Ordering> {
  const one = (table: string) => supabase.from(table).select('id').eq('branch_id', branchId).limit(1)
  const [status, settings, tables, hours, rates] = await Promise.all([
    must<OrderingStatus>(supabase.rpc('qr_ordering_status', { p_branch_id: branchId })),
    must<{ paused_until: string | null; pause_reason: string | null }>(
      supabase.from('branch_ordering_settings').select('paused_until, pause_reason').eq('branch_id', branchId).single()),
    must<unknown[]>(one('dining_tables').is('archived_at', null)),
    must<unknown[]>(one('opening_hours')),
    must<unknown[]>(supabase.rpc('branch_rates_on', { p_branch_id: branchId })),
  ])
  return {
    status, pausedUntil: settings.paused_until, pauseReason: settings.pause_reason,
    hasTables: tables.length > 0, hasHours: hours.length > 0, hasRates: rates.length > 0,
  }
}
export async function switchOrdering(supabase: SupabaseClient, branchId: string, on: boolean) {
  await must(supabase.rpc('set_qr_ordering', { p_branch_id: branchId, p_on: on }))
}
// minutes null = until someone resumes.
export async function pauseOrdering(supabase: SupabaseClient, branchId: string, minutes: number | null, reason: string) {
  await must(supabase.rpc('pause_qr_ordering', { p_branch_id: branchId, p_minutes: minutes, p_reason: clean(reason) }))
}
export async function resumeOrdering(supabase: SupabaseClient, branchId: string) {
  await must(supabase.rpc('resume_qr_ordering', { p_branch_id: branchId }))
}

// ---------------------------------------------------------------------------
// Service charge and sales tax
// ---------------------------------------------------------------------------
export type Rate = { id: string; line_no: number; service_percent: number; tax_percent: number; starts_on: string; cancelled_at: string | null }
export type Preset = Named & { id: string; country: string; city: string | null; service_percent: number; tax_percent: number }
export type Rates = { lines: Rate[]; currentId: string | null; presets: Preset[] }

export async function loadRates(supabase: SupabaseClient, branchId: string): Promise<Rates> {
  const [lines, current, presets] = await Promise.all([
    must<Rate[]>(supabase.from('branch_charge_rates').select('id, line_no, service_percent, tax_percent, starts_on, cancelled_at')
      .eq('branch_id', branchId).order('starts_on', { ascending: false }).order('line_no', { ascending: false })),
    must<{ id: string }[]>(supabase.rpc('branch_rates_on', { p_branch_id: branchId })),
    must<Preset[]>(supabase.from('charge_rate_presets').select('id, country, city, name_en, name_ar, service_percent, tax_percent')
      .not('confirmed_on', 'is', null).is('archived_at', null).order('country').order('created_at')),
  ])
  const num = <T extends { service_percent: number; tax_percent: number }>(r: T) =>
    ({ ...r, service_percent: Number(r.service_percent), tax_percent: Number(r.tax_percent) })
  return { lines: lines.map(num), currentId: current[0]?.id ?? null, presets: presets.map(num) }
}

// "16", "7.5" or "٧٫٥" as text the database accepts; null when it is not a percentage.
export function parsePercent(text: string): string | null {
  const s = text.trim().replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660)).replace('٫', '.')
  return /^\d{1,3}(\.\d{1,3})?$/.test(s) && Number(s) <= 100 ? s : null
}
export async function saveRates(supabase: SupabaseClient, branchId: string, service: string, tax: string, startsOn: string) {
  await must(supabase.rpc('set_branch_charge_rates', {
    p_branch_id: branchId, p_service_percent: service, p_tax_percent: tax, p_starts_on: startsOn,
  }))
}
export async function cancelRates(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('cancel_branch_charge_rates', { p_rate_id: id }))
}
// The database does the sum, so the example always matches the real rule.
export async function exampleCharges(supabase: SupabaseClient, subtotal: string, service: string, tax: string) {
  const { data, error } = await supabase.rpc('calculate_charges', { p_subtotal: subtotal, p_service_percent: service, p_tax_percent: tax }).single()
  if (error) throw error
  return data as { service_charge: number; tax: number; total: number }
}
