// Guests' reviews: what a guest's phone may send, and what managers may do.
import type { SupabaseClient } from '@supabase/supabase-js'
import { must } from '../orders/api.ts'

export const TOPICS = ['food', 'service', 'speed', 'cleanliness', 'value'] as const
export type Topic = (typeof TOPICS)[number]
export const STARS = [1, 2, 3, 4, 5] as const

// ---------------------------------------------------------------------------
// The guest: with the phone's key, or with the code on a receipt
// ---------------------------------------------------------------------------
export type Reviewer = { key: string | null; code: string | null }
export type ReviewPage = {
  state: 'soon' | 'open' | 'late' | 'done'
  brand_name_en: string | null; brand_name_ar: string | null; branch_name_en: string | null; branch_name_ar: string | null
  links: { name: string; url: string }[]
  call: 'offered' | 'asked' | null
}
const who = (r: Reviewer) => ({ p_key: r.key, p_code: r.code })
export async function reviewPage(supabase: SupabaseClient, r: Reviewer): Promise<ReviewPage> {
  return must(supabase.rpc('guest_review_page', who(r)))
}
// Sending twice is harmless: the first review stays.
export async function giveReview(supabase: SupabaseClient, r: Reviewer, v: { stars: number; topics: Topic[]; comment: string; language: string }): Promise<ReviewPage> {
  return must(supabase.rpc('guest_give_review', { ...who(r), p_stars: v.stars, p_topics: v.topics, p_comment: v.comment, p_language: v.language }))
}
export async function leavePhone(supabase: SupabaseClient, r: Reviewer, phone: string): Promise<ReviewPage> {
  return must(supabase.rpc('guest_leave_phone', { ...who(r), p_phone: phone }))
}

// After the table was freed the key opens nothing else, but the visit can
// still be reviewed. So it is kept apart until the next visit ends.
const KEPT = 'hello-zen-review-key'
export function keepForReview(key: string) { try { localStorage.setItem(KEPT, key) } catch { /* storage is off */ } }
export function keptForReview() { try { return localStorage.getItem(KEPT) } catch { return null } }

// ---------------------------------------------------------------------------
// Managers
// ---------------------------------------------------------------------------
export type Someone = { id: string; email: string | null; name_en: string | null; name_ar: string | null }
export type ReviewCase = {
  id: string; status: 'open' | 'taken' | 'closed'; created_at: string; is_late: boolean
  taken_at: string | null; taken_by: Someone | null; closed_at: string | null; closed_by: Someone | null
  can_work: boolean; call_asked: boolean; phone: string | null
  notes: { id: string; note: string; is_outcome: boolean; created_at: string; by: Someone | null }[]
}
export type Review = {
  id: string; brand_id: string; branch_id: string; stars: number; topics: Topic[]; comment: string | null
  from_receipt: boolean; created_at: string; bill_no: number | null; case: ReviewCase | null
}
// count, average and by_stars: the last 30 days.
export type ReviewList = { count: number; average: number | null; by_stars: Record<string, number>; open_cases: number; reviews: Review[]; more: boolean }

export async function loadReviews(supabase: SupabaseClient, customerId: string, branchId: string | null, onlyCases: boolean, after: string | null): Promise<ReviewList> {
  return must(supabase.rpc('list_reviews', { p_customer_id: customerId, p_branch_id: branchId, p_only_cases: onlyCases, p_after: after }))
}
export async function takeCase(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('take_review_case', { p_case_id: id }))
}
export async function addCaseNote(supabase: SupabaseClient, id: string, note: string) {
  await must(supabase.rpc('add_review_case_note', { p_case_id: id, p_note: note }))
}
export async function closeCase(supabase: SupabaseClient, id: string, outcome: string) {
  await must(supabase.rpc('close_review_case', { p_case_id: id, p_outcome: outcome }))
}
// The code printed on the receipt of a paid bill.
export async function loadReviewCode(supabase: SupabaseClient, billId: string): Promise<string> {
  const { data, error } = await supabase.from('bills').select('review_code').eq('id', billId).single()
  if (error) throw error
  return data.review_code
}

// ---------------------------------------------------------------------------
// A brand's settings
// ---------------------------------------------------------------------------
export type ReviewSetup = {
  case_up_to_stars: number; can_edit: boolean; can_hand_over: boolean
  links: { id: string; branch_id: string; name: string; url: string }[]
  handovers: { id: string; to: Someone; ends_at: string | null }[]
  brand_managers: Someone[]
}
export async function loadReviewSetup(supabase: SupabaseClient, brandId: string): Promise<ReviewSetup> {
  return must(supabase.rpc('review_setup', { p_brand_id: brandId }))
}
export async function saveCaseStars(supabase: SupabaseClient, brandId: string, upTo: number) {
  await must(supabase.rpc('set_review_settings', { p_brand_id: brandId, p_case_up_to_stars: upTo }))
}
export async function addReviewLink(supabase: SupabaseClient, branchId: string, name: string, url: string) {
  await must(supabase.rpc('add_review_link', { p_branch_id: branchId, p_name: name, p_url: url }))
}
export async function removeReviewLink(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('remove_review_link', { p_link_id: id }))
}
// lastDay: "2026-12-31", or empty until it is taken back.
export async function handOverReviews(supabase: SupabaseClient, brandId: string, userId: string, lastDay: string) {
  await must(supabase.rpc('hand_over_reviews', { p_brand_id: brandId, p_to_user_id: userId, p_ends_at: lastDay ? new Date(`${lastDay}T23:59:59`).toISOString() : null }))
}
export async function takeBackReviews(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('take_back_reviews', { p_handover_id: id }))
}
