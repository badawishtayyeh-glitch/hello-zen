// Small helpers shared by the restaurant-group screens.
import type { TranslationKey } from '../i18n/translations.ts'

// Turns a database error into a message the person understands.
export function errorKey(err: unknown): TranslationKey {
  const code = (err as { code?: string })?.code
  if (code === '42501' || (err as Error)?.message === 'Not allowed') return 'notAllowed'
  return 'somethingWentWrong'
}

// Touch screens get taller ones.
const smallButton = 'inline-flex min-h-9 items-center justify-center rounded-lg px-3 text-sm font-medium ring-1 ring-inset disabled:opacity-60 pointer-coarse:min-h-11'
export const greenButton = `${smallButton} bg-brand-50 text-brand-800 ring-brand-200 hover:bg-brand-100`
export const greyButton = `${smallButton} bg-white text-ink-700 ring-ink-300 hover:bg-ink-50`
// Quiet until pointed at: it should not be the loudest thing on a list.
export const redButton = `${smallButton} text-red-700 ring-transparent hover:bg-red-50 hover:ring-red-200`
