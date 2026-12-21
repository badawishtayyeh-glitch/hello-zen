// Database calls for Phase 2: catalogue, menus, branch prices and approvals.
// Every call runs as the signed-in person, so the database's rules decide
// what they can see and change. The screens only hide buttons a role cannot use.
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Names } from '../auth/workplaces.ts'

const clean = (s: string) => s.trim() || null
const today = () => new Date().toISOString().slice(0, 10)

async function must<T>(p: PromiseLike<{ data: T | null; error: unknown }>): Promise<T> {
  const { data, error } = await p
  if (error) throw error
  return data as T
}
// Updates come back empty when the rules said no (instead of an error).
async function mustChange(p: PromiseLike<{ data: unknown[] | null; error: unknown }>) {
  const data = await must(p)
  if (!data?.length) throw new Error('Not allowed')
}

// ---------------------------------------------------------------------------
// Money: amounts are typed as text, at most 3 decimals (JOD has fils).
// Too many decimals are refused, never rounded (same as the database).
// ---------------------------------------------------------------------------
export function parseMoney(text: string): string | null {
  const s = text.trim().replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660)).replace('٫', '.')
  if (!/^\d{1,6}(\.\d{1,3})?$/.test(s)) return null
  return s
}
export function formatMoney(amount: number | string | null | undefined, currency = ''): string {
  if (amount === null || amount === undefined || amount === '') return ''
  const n = Number(amount)
  // Wrapped in direction marks so "1.750 JOD" stays in order inside Arabic text.
  return `\u2066${n.toFixed(3)}${currency ? ' ' + currency : ''}\u2069`
}
export function changePercent(from: number, to: number): number {
  if (from === 0) return 100
  return Math.round(((to - from) / from) * 10000) / 100
}

export const DIETARY_TAGS = [
  'vegetarian', 'vegan', 'spicy', 'contains_nuts', 'contains_gluten',
  'contains_dairy', 'contains_eggs', 'contains_seafood',
] as const
export type DietaryTag = typeof DIETARY_TAGS[number]

// ---------------------------------------------------------------------------
// Catalogue
// ---------------------------------------------------------------------------
type Named = { name_en: string | null; name_ar: string | null }
export const names = (r: Named): Names => ({ en: r.name_en, ar: r.name_ar })

export type Category = Named & { id: string; description_en: string | null; description_ar: string | null; sort_order: number }
export type Product = Named & {
  id: string; category_id: string; description_en: string | null; description_ar: string | null
  photo_path: string | null; price: number; calories: number | null; prep_minutes: number | null
  dietary_tags: DietaryTag[]; sku: string | null; sort_order: number
}
export type OptionGroup = Named & { id: string; min_choices: number; max_choices: number }
export type Option = Named & { id: string; option_group_id: string; price: number; is_default: boolean; sort_order: number }
export type ProductOptionGroup = { id: string; product_id: string; option_group_id: string; sort_order: number }
export type Catalogue = {
  categories: Category[]; products: Product[]; groups: OptionGroup[]; options: Option[]; links: ProductOptionGroup[]
}

export async function loadCatalogue(supabase: SupabaseClient, brandId: string): Promise<Catalogue> {
  const active = (table: string, cols: string) =>
    supabase.from(table).select(cols).eq('brand_id', brandId).is('archived_at', null).order('sort_order').order('created_at')
  const [categories, products, groups, options, links] = await Promise.all([
    must(active('menu_categories', 'id, name_en, name_ar, description_en, description_ar, sort_order')),
    must(active('products', 'id, category_id, name_en, name_ar, description_en, description_ar, photo_path, price, calories, prep_minutes, dietary_tags, sku, sort_order')),
    must(supabase.from('option_groups').select('id, name_en, name_ar, min_choices, max_choices').eq('brand_id', brandId).is('archived_at', null).order('created_at')),
    must(active('options', 'id, option_group_id, name_en, name_ar, price, is_default, sort_order')),
    must(supabase.from('product_option_groups').select('id, product_id, option_group_id, sort_order').eq('brand_id', brandId).order('sort_order')),
  ])
  const num = <T extends { price: number }>(rows: T[]) => rows.map((r) => ({ ...r, price: Number(r.price) }))
  return {
    categories: categories as unknown as Category[], products: num(products as unknown as Product[]),
    groups: groups as unknown as OptionGroup[], options: num(options as unknown as Option[]),
    links: links as unknown as ProductOptionGroup[],
  }
}

export type Place = { customerId: string; brandId: string }
export type CategoryInput = { nameEn: string; nameAr: string; descriptionEn: string; descriptionAr: string; sortOrder: number }

const categoryRow = (v: CategoryInput) => ({
  name_en: clean(v.nameEn), name_ar: clean(v.nameAr), description_en: clean(v.descriptionEn),
  description_ar: clean(v.descriptionAr), sort_order: v.sortOrder,
})
export async function createCategory(supabase: SupabaseClient, at: Place, v: CategoryInput) {
  await must(supabase.from('menu_categories').insert({ customer_id: at.customerId, brand_id: at.brandId, ...categoryRow(v) }))
}
export async function updateCategory(supabase: SupabaseClient, id: string, v: CategoryInput) {
  await mustChange(supabase.from('menu_categories').update(categoryRow(v)).eq('id', id).select('id'))
}

export type ProductInput = {
  categoryId: string; nameEn: string; nameAr: string; descriptionEn: string; descriptionAr: string
  price: string; calories: string; prepMinutes: string; dietaryTags: DietaryTag[]; sku: string; sortOrder: number
  photoPath: string | null; optionGroupIds: string[]
}
export type ProductProblem = 'nameRequired' | 'priceInvalid' | 'numberInvalid' | 'categoryRequired'
export function productProblem(v: ProductInput): ProductProblem | null {
  if (!v.nameEn.trim() && !v.nameAr.trim()) return 'nameRequired'
  if (!v.categoryId) return 'categoryRequired'
  if (parseMoney(v.price) === null) return 'priceInvalid'
  if (v.calories.trim() && !/^\d{1,5}$/.test(v.calories.trim())) return 'numberInvalid'
  if (v.prepMinutes.trim() && !/^\d{1,3}$/.test(v.prepMinutes.trim())) return 'numberInvalid'
  return null
}
const productRow = (v: ProductInput) => ({
  category_id: v.categoryId, name_en: clean(v.nameEn), name_ar: clean(v.nameAr),
  description_en: clean(v.descriptionEn), description_ar: clean(v.descriptionAr),
  price: parseMoney(v.price), calories: v.calories.trim() ? Number(v.calories) : null,
  prep_minutes: v.prepMinutes.trim() ? Number(v.prepMinutes) : null,
  dietary_tags: v.dietaryTags, sku: clean(v.sku), sort_order: v.sortOrder, photo_path: v.photoPath,
})

// Saves the product, then makes its option groups match the ticked ones.
export async function saveProduct(supabase: SupabaseClient, at: Place, id: string | null, v: ProductInput, existing: ProductOptionGroup[]) {
  let productId = id
  if (productId) {
    await mustChange(supabase.from('products').update(productRow(v)).eq('id', productId).select('id'))
  } else {
    const rows = await must(supabase.from('products').insert({ customer_id: at.customerId, brand_id: at.brandId, ...productRow(v) }).select('id'))
    productId = (rows as { id: string }[])[0].id
  }
  const mine = existing.filter((l) => l.product_id === productId)
  const remove = mine.filter((l) => !v.optionGroupIds.includes(l.option_group_id))
  const add = v.optionGroupIds.filter((g) => !mine.some((l) => l.option_group_id === g))
  if (remove.length) await must(supabase.from('product_option_groups').delete().in('id', remove.map((l) => l.id)))
  if (add.length) {
    await must(supabase.from('product_option_groups').insert(add.map((g, i) => ({
      customer_id: at.customerId, brand_id: at.brandId, product_id: productId, option_group_id: g, sort_order: mine.length + i,
    }))))
  }
}

export async function archiveRow(supabase: SupabaseClient, table: 'menu_categories' | 'products' | 'option_groups' | 'options' | 'menus', id: string) {
  await mustChange(supabase.from(table).update({ archived_at: new Date().toISOString() }).eq('id', id).select('id'))
}

export type GroupInput = { nameEn: string; nameAr: string; minChoices: number; maxChoices: number }
export function groupProblem(v: GroupInput): 'nameRequired' | 'choicesInvalid' | null {
  if (!v.nameEn.trim() && !v.nameAr.trim()) return 'nameRequired'
  if (!(v.minChoices >= 0 && v.maxChoices >= 1 && v.maxChoices <= 50 && v.minChoices <= v.maxChoices)) return 'choicesInvalid'
  return null
}
const groupRow = (v: GroupInput) => ({ name_en: clean(v.nameEn), name_ar: clean(v.nameAr), min_choices: v.minChoices, max_choices: v.maxChoices })
export async function createGroup(supabase: SupabaseClient, at: Place, v: GroupInput) {
  await must(supabase.from('option_groups').insert({ customer_id: at.customerId, brand_id: at.brandId, ...groupRow(v) }))
}
export async function updateGroup(supabase: SupabaseClient, id: string, v: GroupInput) {
  await mustChange(supabase.from('option_groups').update(groupRow(v)).eq('id', id).select('id'))
}

export type OptionInput = { nameEn: string; nameAr: string; price: string; isDefault: boolean }
const optionRow = (v: OptionInput) => ({ name_en: clean(v.nameEn), name_ar: clean(v.nameAr), price: parseMoney(v.price), is_default: v.isDefault })
export async function createOption(supabase: SupabaseClient, at: Place, groupId: string, v: OptionInput, sortOrder: number) {
  await must(supabase.from('options').insert({ customer_id: at.customerId, brand_id: at.brandId, option_group_id: groupId, sort_order: sortOrder, ...optionRow(v) }))
}
export async function updateOption(supabase: SupabaseClient, id: string, v: OptionInput) {
  await mustChange(supabase.from('options').update(optionRow(v)).eq('id', id).select('id'))
}

// ---------------------------------------------------------------------------
// Photos: private bucket, folder <customer>/<brand>/, shown through links
// that work for one hour.
// ---------------------------------------------------------------------------
export const PHOTO_BUCKET = 'product-photos'
export const PHOTO_MAX_BYTES = 5 * 1024 * 1024
export const PHOTO_TYPES = ['image/jpeg', 'image/png', 'image/webp']

export function photoProblem(file: File): 'photoTooBig' | 'photoWrongType' | null {
  if (!PHOTO_TYPES.includes(file.type)) return 'photoWrongType'
  if (file.size > PHOTO_MAX_BYTES) return 'photoTooBig'
  return null
}
export async function uploadPhoto(supabase: SupabaseClient, at: Place, file: File): Promise<string> {
  const ext = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp' }[file.type] ?? 'jpg'
  const path = `${at.customerId}/${at.brandId}/${crypto.randomUUID()}.${ext}`
  const { error } = await supabase.storage.from(PHOTO_BUCKET).upload(path, file, { contentType: file.type, upsert: false })
  if (error) throw error
  return path
}
export async function photoLinks(supabase: SupabaseClient, paths: string[]): Promise<Map<string, string>> {
  const map = new Map<string, string>()
  if (!paths.length) return map
  const { data, error } = await supabase.storage.from(PHOTO_BUCKET).createSignedUrls(paths, 3600)
  if (error) { console.error(error); return map }
  for (const r of data ?? []) if (r.path && r.signedUrl) map.set(r.path, r.signedUrl)
  return map
}

// ---------------------------------------------------------------------------
// Menus and publishing
// ---------------------------------------------------------------------------
export type Menu = Named & {
  id: string; description_en: string | null; description_ar: string | null
  active_days: number[]; starts_at: string | null; ends_at: string | null; sort_order: number
}
export type MenuItem = { id: string; menu_id: string; product_id: string; sort_order: number }
export type MenuVersion = {
  id: string; menu_id: string; version_no: number; currency: string; product_count: number
  note: string | null; excluded_branch_ids: string[]; published_by: string | null; published_at: string
}
export type BranchMenu = { id: string; branch_id: string; menu_id: string; menu_version_id: string; updated_at: string }
export type Menus = { menus: Menu[]; items: MenuItem[]; versions: MenuVersion[]; branchMenus: BranchMenu[] }

export async function loadMenus(supabase: SupabaseClient, brandId: string): Promise<Menus> {
  const [menus, items, versions, branchMenus] = await Promise.all([
    must(supabase.from('menus').select('id, name_en, name_ar, description_en, description_ar, active_days, starts_at, ends_at, sort_order')
      .eq('brand_id', brandId).is('archived_at', null).order('sort_order').order('created_at')),
    must(supabase.from('menu_items').select('id, menu_id, product_id, sort_order').eq('brand_id', brandId)),
    must(supabase.from('menu_versions').select('id, menu_id, version_no, currency, product_count, note, excluded_branch_ids, published_by, published_at')
      .eq('brand_id', brandId).order('version_no', { ascending: false })),
    must(supabase.from('branch_menus').select('id, branch_id, menu_id, menu_version_id, updated_at').eq('brand_id', brandId)),
  ])
  return {
    menus: menus as unknown as Menu[], items: items as unknown as MenuItem[],
    versions: versions as unknown as MenuVersion[], branchMenus: branchMenus as unknown as BranchMenu[],
  }
}

export type MenuInput = {
  nameEn: string; nameAr: string; descriptionEn: string; descriptionAr: string
  activeDays: number[]; allDay: boolean; startsAt: string; endsAt: string; productIds: string[]
}
export function menuProblem(v: MenuInput): 'nameRequired' | 'daysRequired' | 'hoursInvalid' | null {
  if (!v.nameEn.trim() && !v.nameAr.trim()) return 'nameRequired'
  if (v.activeDays.length === 0) return 'daysRequired'
  if (!v.allDay && (!v.startsAt || !v.endsAt || v.startsAt === v.endsAt)) return 'hoursInvalid'
  return null
}
const menuRow = (v: MenuInput) => ({
  name_en: clean(v.nameEn), name_ar: clean(v.nameAr), description_en: clean(v.descriptionEn), description_ar: clean(v.descriptionAr),
  active_days: [...v.activeDays].sort(), starts_at: v.allDay ? null : v.startsAt, ends_at: v.allDay ? null : v.endsAt,
})

// Saves the draft menu and makes its product list match the ticked ones.
// Branches see nothing until someone presses Publish.
export async function saveMenu(supabase: SupabaseClient, at: Place, id: string | null, v: MenuInput, existing: MenuItem[]) {
  let menuId = id
  if (menuId) {
    await mustChange(supabase.from('menus').update(menuRow(v)).eq('id', menuId).select('id'))
  } else {
    const rows = await must(supabase.from('menus').insert({ customer_id: at.customerId, brand_id: at.brandId, ...menuRow(v) }).select('id'))
    menuId = (rows as { id: string }[])[0].id
  }
  const mine = existing.filter((i) => i.menu_id === menuId)
  const remove = mine.filter((i) => !v.productIds.includes(i.product_id))
  const add = v.productIds.filter((p) => !mine.some((i) => i.product_id === p))
  if (remove.length) await must(supabase.from('menu_items').delete().in('id', remove.map((i) => i.id)))
  if (add.length) {
    await must(supabase.from('menu_items').insert(add.map((p, i) => ({
      customer_id: at.customerId, brand_id: at.brandId, menu_id: menuId, product_id: p, sort_order: mine.length + i,
    }))))
  }
}

export async function publishMenu(supabase: SupabaseClient, menuId: string, excludedBranchIds: string[], note: string): Promise<string> {
  const { data, error } = await supabase.rpc('publish_menu', {
    p_menu_id: menuId, p_excluded_branch_ids: excludedBranchIds, p_note: clean(note),
  })
  if (error) throw error
  return data as string
}

// ---------------------------------------------------------------------------
// Branch: sold out / hidden, price overrides
// ---------------------------------------------------------------------------
export type ItemState = { id: string; branch_id: string; product_id: string | null; option_id: string | null; sold_out: boolean; hidden: boolean }
export type Override = { id: string; branch_id: string; product_id: string | null; option_id: string | null; price: number; starts_on: string; ends_on: string | null }

export async function loadBranchItems(supabase: SupabaseClient, branchId: string): Promise<{ states: ItemState[]; overrides: Override[] }> {
  const [states, overrides] = await Promise.all([
    must(supabase.from('branch_item_states').select('id, branch_id, product_id, option_id, sold_out, hidden').eq('branch_id', branchId)),
    must(supabase.from('branch_price_overrides').select('id, branch_id, product_id, option_id, price, starts_on, ends_on')
      .eq('branch_id', branchId).or(`ends_on.is.null,ends_on.gt.${today()}`).order('starts_on')),
  ])
  return {
    states: states as unknown as ItemState[],
    overrides: (overrides as unknown as Override[]).map((o) => ({ ...o, price: Number(o.price) })),
  }
}

// Price this branch charges today (or on a date), if it has its own.
export function overrideOn(overrides: Override[], item: { productId?: string; optionId?: string }, on = today()): Override | null {
  return overrides.find((o) =>
    (item.productId ? o.product_id === item.productId : o.option_id === item.optionId)
    && o.starts_on <= on && (o.ends_on === null || o.ends_on > on)) ?? null
}
// A later price that is already approved but not started yet.
export function upcomingOverride(overrides: Override[], item: { productId?: string; optionId?: string }, on = today()): Override | null {
  return overrides.find((o) =>
    (item.productId ? o.product_id === item.productId : o.option_id === item.optionId) && o.starts_on > on) ?? null
}

export async function setItemState(supabase: SupabaseClient, at: Place & { branchId: string },
  item: { productId?: string; optionId?: string }, existing: ItemState | undefined, change: { sold_out?: boolean; hidden?: boolean }) {
  if (existing) {
    await mustChange(supabase.from('branch_item_states').update(change).eq('id', existing.id).select('id'))
  } else {
    await must(supabase.from('branch_item_states').insert({
      customer_id: at.customerId, brand_id: at.brandId, branch_id: at.branchId,
      product_id: item.productId ?? null, option_id: item.optionId ?? null, ...change,
    }))
  }
}

// ---------------------------------------------------------------------------
// Price requests
// ---------------------------------------------------------------------------
export type RequestStatus = 'pending' | 'awaiting_final' | 'approved' | 'rejected' | 'cancelled' | 'expired'
export type PriceRequest = {
  id: string; brand_id: string; branch_id: string; product_id: string | null; option_id: string | null
  brand_price: number; current_price: number; requested_price: number | null; change_percent: number
  starts_on: string; reason: string; status: RequestStatus; expires_at: string
  requested_by: string; first_approved_by: string | null; first_on_behalf_of: string | null
  decided_by: string | null; decided_on_behalf_of: string | null; decided_at: string | null
  decision_note: string | null; created_at: string
}

// Open requests past their 14 days count as expired, even before the
// database gets round to marking them.
export function shownStatus(r: Pick<PriceRequest, 'status' | 'expires_at'>, now = new Date()): RequestStatus {
  if ((r.status === 'pending' || r.status === 'awaiting_final') && new Date(r.expires_at) <= now) return 'expired'
  return r.status
}
export const isOpen = (r: Pick<PriceRequest, 'status' | 'expires_at'>) => {
  const s = shownStatus(r)
  return s === 'pending' || s === 'awaiting_final'
}

export async function loadRequests(supabase: SupabaseClient, customerId: string, filter: { branchId?: string; brandId?: string } = {}): Promise<PriceRequest[]> {
  let q = supabase.from('price_requests').select('*').eq('customer_id', customerId)
  if (filter.branchId) q = q.eq('branch_id', filter.branchId)
  if (filter.brandId) q = q.eq('brand_id', filter.brandId)
  const rows = await must(q.order('created_at', { ascending: false }).limit(200))
  return (rows as unknown as PriceRequest[]).map((r) => ({
    ...r, brand_price: Number(r.brand_price), current_price: Number(r.current_price),
    requested_price: r.requested_price === null ? null : Number(r.requested_price), change_percent: Number(r.change_percent),
  }))
}

export async function requestPrice(supabase: SupabaseClient, a: {
  branchId: string; productId?: string; optionId?: string; newPrice: string | null; startsOn: string; reason: string
}): Promise<string> {
  const { data, error } = await supabase.rpc('request_branch_price', {
    p_branch_id: a.branchId, p_product_id: a.productId ?? null, p_option_id: a.optionId ?? null,
    p_new_price: a.newPrice, p_starts_on: a.startsOn, p_reason: a.reason.trim(),
  })
  if (error) throw error
  return data as string
}
export async function cancelRequest(supabase: SupabaseClient, id: string) {
  const { error } = await supabase.rpc('cancel_price_request', { p_request_id: id })
  if (error) throw error
}
export async function decideRequest(supabase: SupabaseClient, id: string, approve: boolean, note: string, onBehalfOf: string | null): Promise<string> {
  const { data, error } = await supabase.rpc('decide_price_request', {
    p_request_id: id, p_approve: approve, p_note: clean(note), p_on_behalf_of: onBehalfOf,
  })
  if (error) throw error
  return data as string
}

// ---------------------------------------------------------------------------
// Approval rules, rule managers, stand-ins (delegations)
// ---------------------------------------------------------------------------
export type ApprovalRule = { id: string; threshold_enabled: boolean; threshold_percent: number }
export type RuleManager = { id: string; user_id: string; ended_at: string | null }
export type Delegation = {
  id: string; brand_id: string | null; from_user_id: string; to_user_id: string
  starts_at: string; ends_at: string; reason: string | null; ended_early_at: string | null
}
export const delegationActive = (d: Delegation, now = new Date()) =>
  !d.ended_early_at && new Date(d.starts_at) <= now && new Date(d.ends_at) > now

export async function loadApprovalSetup(supabase: SupabaseClient, customerId: string) {
  const [rule, managers, delegations] = await Promise.all([
    must(supabase.from('approval_rules').select('id, threshold_enabled, threshold_percent').eq('customer_id', customerId).maybeSingle()),
    must(supabase.from('approval_rule_managers').select('id, user_id, ended_at').eq('customer_id', customerId).is('ended_at', null)),
    must(supabase.from('approval_delegations').select('id, brand_id, from_user_id, to_user_id, starts_at, ends_at, reason, ended_early_at')
      .eq('customer_id', customerId).is('ended_early_at', null).gt('ends_at', new Date().toISOString()).order('starts_at')),
  ])
  const r = rule as ApprovalRule | null
  return {
    rule: r ? { ...r, threshold_percent: Number(r.threshold_percent) } : null,
    managers: managers as unknown as RuleManager[],
    delegations: delegations as unknown as Delegation[],
  }
}

export async function saveRule(supabase: SupabaseClient, customerId: string, existing: ApprovalRule | null, enabled: boolean, percent: number) {
  const row = { threshold_enabled: enabled, threshold_percent: percent }
  if (existing) await mustChange(supabase.from('approval_rules').update(row).eq('id', existing.id).select('id'))
  else await must(supabase.from('approval_rules').insert({ customer_id: customerId, ...row }))
}
export async function addRuleManager(supabase: SupabaseClient, customerId: string, userId: string) {
  await must(supabase.from('approval_rule_managers').insert({ customer_id: customerId, user_id: userId }))
}
export async function endRuleManager(supabase: SupabaseClient, id: string) {
  await mustChange(supabase.from('approval_rule_managers').update({ ended_at: new Date().toISOString() }).eq('id', id).select('id'))
}
export async function createDelegation(supabase: SupabaseClient, a: {
  customerId: string; brandId: string | null; fromUserId: string; toUserId: string; days: number; reason: string
}) {
  const start = new Date()
  const end = new Date(start.getTime() + a.days * 86400000)
  await must(supabase.from('approval_delegations').insert({
    customer_id: a.customerId, brand_id: a.brandId, from_user_id: a.fromUserId, to_user_id: a.toUserId,
    starts_at: start.toISOString(), ends_at: end.toISOString(), reason: clean(a.reason),
  }))
}
export async function endDelegation(supabase: SupabaseClient, id: string) {
  await mustChange(supabase.from('approval_delegations').update({ ended_early_at: new Date().toISOString() }).eq('id', id).select('id'))
}

// Names (and emails) of the people mentioned on requests and delegations.
// The database shows only people this person is allowed to see.
export async function loadPeople(supabase: SupabaseClient, ids: (string | null)[]): Promise<Map<string, { email: string | null; name: Names }>> {
  const unique = [...new Set(ids.filter((x): x is string => Boolean(x)))]
  const map = new Map<string, { email: string | null; name: Names }>()
  if (!unique.length) return map
  const rows = await must(supabase.from('user_profiles').select('id, email, name_en, name_ar').in('id', unique))
  for (const r of rows as { id: string; email: string | null; name_en: string | null; name_ar: string | null }[]) {
    map.set(r.id, { email: r.email, name: { en: r.name_en, ar: r.name_ar } })
  }
  return map
}

// Names of the products and options that requests point at (any brand).
export async function loadItemNames(supabase: SupabaseClient, rows: { product_id: string | null; option_id: string | null }[]) {
  const productIds = [...new Set(rows.map((r) => r.product_id).filter((x): x is string => Boolean(x)))]
  const optionIds = [...new Set(rows.map((r) => r.option_id).filter((x): x is string => Boolean(x)))]
  const map = new Map<string, Names>()
  const [p, o] = await Promise.all([
    productIds.length ? must(supabase.from('products').select('id, name_en, name_ar').in('id', productIds)) : [],
    optionIds.length ? must(supabase.from('options').select('id, name_en, name_ar').in('id', optionIds)) : [],
  ])
  for (const r of [...(p as (Named & { id: string })[]), ...(o as (Named & { id: string })[])]) map.set(r.id, names(r))
  return map
}

// Is this person standing in for an approver right now? (Shows the
// Approvals tab even when their own role cannot approve.)
export async function amStandIn(supabase: SupabaseClient, customerId: string, userId: string): Promise<boolean> {
  const now = new Date().toISOString()
  const { data, error } = await supabase.from('approval_delegations').select('id')
    .eq('customer_id', customerId).eq('to_user_id', userId).is('ended_early_at', null).lte('starts_at', now).gt('ends_at', now).limit(1)
  if (error) { console.error(error); return false }
  return (data ?? []).length > 0
}
