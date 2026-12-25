// Small display helpers for bills and cash drawers.
import type { Language } from '../i18n/translations.ts'
import { pickName } from '../auth/workplaces.ts'
import type { DrawerRow, PayLine, Piece } from './api.ts'

export const formatTime = (iso: string, language: Language) =>
  new Intl.DateTimeFormat(language === 'ar' ? 'ar-JO-u-nu-latn' : 'en-GB', { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(iso))
export const cashierName = (d: DrawerRow, language: Language) =>
  pickName({ en: d.cashier_name_en, ar: d.cashier_name_ar }, language) || d.cashier_email || '?'
// Pieces nobody can choose any more: paid, or held by someone paying online.
export const takenItems = (b: { paid_items: Record<string, number>; held_items: Record<string, number> }) =>
  Object.fromEntries([...Object.keys(b.paid_items), ...Object.keys(b.held_items)].map((id) => [id, (b.paid_items[id] ?? 0) + (b.held_items[id] ?? 0)]))
// The dishes and quantities chosen in a PiecePicker.
export function chosenPieces(lines: PayLine[], taken: Record<string, number>, value: Record<string, number>): Piece[] {
  return lines.map((l) => ({ order_item_id: l.order_item_id, quantity: Math.min(value[l.order_item_id] ?? 0, l.quantity - (taken[l.order_item_id] ?? 0)) }))
    .filter((p) => p.quantity > 0)
}
