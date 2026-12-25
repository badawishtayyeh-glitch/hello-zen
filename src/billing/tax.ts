// Tax invoices and credit notes for JoFotara. The database makes them with
// each payment and refund; the server function send-tax-invoices sends them.
import type { SupabaseClient } from '@supabase/supabase-js'
import type { TranslationKey } from '../i18n/translations.ts'
import { must } from '../orders/api.ts'

export type TaxMode = 'off' | 'practice' | 'live'
export type TaxError = { code: string; message?: string }
export type TaxDocument = {
  id: string; kind: 'invoice' | 'credit_note'; number: string; mode: 'practice' | 'live'; status: 'waiting' | 'sending' | 'accepted' | 'rejected'
  issue_date: string; total: number; qr: string | null; errors: TaxError[]; refund_id: string | null; seller_name: string | null; tax_number: string | null
}
export type OpenTaxDocuments = {
  due: boolean; count: number
  documents: (Pick<TaxDocument, 'id' | 'number' | 'kind' | 'mode' | 'status' | 'errors' | 'total'> & { bill_id: string; created_at: string })[]
}

export async function loadOpenTaxDocuments(supabase: SupabaseClient, branchId: string): Promise<OpenTaxDocuments> {
  return must(supabase.rpc('open_tax_documents', { p_branch_id: branchId }))
}
export async function retryTaxDocument(supabase: SupabaseClient, id: string) {
  await must(supabase.rpc('retry_tax_document', { p_id: id }))
}
// Never stops anyone's work: what was not sent stays waiting.
export async function sendTaxDocuments(supabase: SupabaseClient, branchId: string) {
  const { error } = await supabase.functions.invoke('send-tax-invoices', { body: { branch_id: branchId } })
  if (error) console.error(error)
}

const texts: Record<string, TranslationKey> = {
  company_details: 'taxErrCompany', currency: 'taxErrCurrency', tax_rate: 'taxErrRate', tax_without_registration: 'taxErrNotRegistered',
  keys: 'taxErrKeys', no_answer: 'taxErrNoAnswer', unclear_answer: 'taxErrNoAnswer', jofotara: 'taxErrRefused', refused: 'taxErrRefused',
}
export const taxErrorKey = (e: TaxError): TranslationKey => texts[e.code] ?? 'taxErrRefused'

// ---------------------------------------------------------------------------
// Settings of a company
// ---------------------------------------------------------------------------
export type TaxSettings = { mode: TaxMode; taxpayer: 'sales' | 'income'; income_source: string | null; keys_saved_at: string | null }
export async function loadTaxSettings(supabase: SupabaseClient, companyId: string): Promise<TaxSettings | null> {
  const rows = await must<TaxSettings[]>(supabase.from('tax_settings').select('mode, taxpayer, income_source, keys_saved_at').eq('legal_entity_id', companyId))
  return rows[0] ?? null
}
// Keys left empty: the saved ones stay.
export async function saveTaxSettings(supabase: SupabaseClient, companyId: string, v: { mode: TaxMode; taxpayer: TaxSettings['taxpayer']; incomeSource: string; clientId: string; secretKey: string }) {
  await must(supabase.rpc('set_tax_settings', {
    p_legal_entity_id: companyId, p_mode: v.mode, p_taxpayer: v.taxpayer, p_income_source: v.incomeSource.trim() || null,
    p_client_id: v.clientId.trim() || null, p_secret_key: v.secretKey.trim() || null,
  }))
}
