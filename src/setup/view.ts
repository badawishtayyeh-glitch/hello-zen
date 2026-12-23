// Small display helpers for the restaurant setup screens.
import type { Language } from '../i18n/translations.ts'

// "2026-12-24" as "24 Dec 2026". The date stays the same in every time zone.
export function formatDate(day: string, language: Language): string {
  return new Intl.DateTimeFormat(language === 'ar' ? 'ar-JO-u-nu-latn' : 'en-GB', { dateStyle: 'medium', timeZone: 'UTC' })
    .format(new Date(`${day}T00:00:00Z`))
}
