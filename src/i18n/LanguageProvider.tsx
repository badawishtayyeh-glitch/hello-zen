// Keeps track of the chosen language for the whole app.
// When the language changes it also updates <html lang="..." dir="...">,
// which makes the browser lay the page out right-to-left for Arabic.
import { useEffect, useState, type ReactNode } from 'react'
import { LanguageContext } from './LanguageContext.ts'
import { direction, translations, type Language } from './translations.ts'

const STORAGE_KEY = 'hello-zen-language'

function initialLanguage(): Language {
  const saved = localStorage.getItem(STORAGE_KEY)
  if (saved === 'ar' || saved === 'en') return saved
  return navigator.language.toLowerCase().startsWith('ar') ? 'ar' : 'en'   // first visit: the phone's language
}

export function LanguageProvider({ children }: { children: ReactNode }) {
  const [language, setLanguage] = useState<Language>(initialLanguage)

  useEffect(() => {
    document.documentElement.lang = language
    document.documentElement.dir = direction[language]
    localStorage.setItem(STORAGE_KEY, language)
  }, [language])

  const t = (key: keyof (typeof translations)['en']) => translations[language][key]

  return (
    <LanguageContext.Provider value={{ language, setLanguage, t }}>
      {children}
    </LanguageContext.Provider>
  )
}
