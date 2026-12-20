// All the text shown on screen, in both languages.
// To add a new piece of text: add the same key to BOTH "en" and "ar".
// TypeScript will show an error if a key is missing from one language.

export type Language = 'en' | 'ar'

const en = {
  appName: 'Hello-Zen',
  comingSoon: 'Coming soon',
  tagline: 'Restaurant management, made calm.',
  switchLanguage: 'العربية',
  supabaseConfigured: 'Supabase settings found',
  supabaseMissing: 'Supabase settings not set yet (see README)',
}

const ar: typeof en = {
  appName: 'هلو زن',
  comingSoon: 'قريباً',
  tagline: 'إدارة المطاعم بكل هدوء.',
  switchLanguage: 'English',
  supabaseConfigured: 'تم العثور على إعدادات Supabase',
  supabaseMissing: 'لم يتم ضبط إعدادات Supabase بعد (راجع ملف README)',
}

export type TranslationKey = keyof typeof en

export const translations: Record<Language, typeof en> = { en, ar }

// Arabic is written right-to-left (rtl); English left-to-right (ltr).
export const direction: Record<Language, 'ltr' | 'rtl'> = { en: 'ltr', ar: 'rtl' }
