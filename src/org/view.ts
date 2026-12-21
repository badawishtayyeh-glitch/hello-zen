// Small helpers shared by the restaurant-group screens.
import type { TranslationKey } from '../i18n/translations.ts'

// Turns a database error into a message the person understands.
export function errorKey(err: unknown): TranslationKey {
  const code = (err as { code?: string })?.code
  if (code === '42501' || (err as Error)?.message === 'Not allowed') return 'notAllowed'
  return 'somethingWentWrong'
}

export const smallButton = 'rounded-full border px-3 py-1 text-sm font-medium'
export const greenButton = `${smallButton} border-emerald-600 text-emerald-700 hover:bg-emerald-600 hover:text-white`
export const greyButton = `${smallButton} border-slate-300 text-slate-700 hover:bg-slate-50`
export const redButton = `${smallButton} border-red-200 text-red-700 hover:bg-red-50`
