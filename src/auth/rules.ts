// Small rules used by the login screens, kept apart from the screens so they
// are easy to read and test.
import type { TranslationKey } from '../i18n/translations.ts'
import { pickName, type Workplace } from './workplaces.ts'

// Turns a Supabase sign-in error into a friendly message.
export function signInErrorKey(code: string | undefined): TranslationKey {
  if (code === 'user_banned') return 'accountBlocked'
  if (code === 'email_not_confirmed') return 'emailNotConfirmed'
  if (code === 'invalid_credentials') return 'wrongEmailOrPassword'
  return 'somethingWentWrong'
}

// Password rules for the 'choose a password' screen.
export const MIN_PASSWORD_LENGTH = 8

export function passwordProblem(password: string, repeat: string): TranslationKey | null {
  if (password.length < MIN_PASSWORD_LENGTH) return 'passwordTooShort'
  if (password !== repeat) return 'passwordsDoNotMatch'
  return null
}

// The two lines that describe a workplace, e.g. ['Abdoun', 'Zen Sushi · Zen Group'].
export function placeLines(w: Workplace, language: 'en' | 'ar', platformLabel: string): [string, string] {
  const name = (n: Workplace['customer']) => pickName(n, language)
  switch (w.scopeLevel) {
    case 'platform': return [platformLabel, '']
    case 'customer': return [name(w.customer), '']
    case 'brand': return [name(w.brand), name(w.customer)]
    case 'branch': return [name(w.branch), [name(w.brand), name(w.customer)].filter(Boolean).join(' · ')]
  }
}
