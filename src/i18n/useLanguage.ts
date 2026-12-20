import { useContext } from 'react'
import { LanguageContext } from './LanguageContext.ts'

// Use this in any screen: const { t, language, setLanguage } = useLanguage()
export function useLanguage() {
  const value = useContext(LanguageContext)
  if (!value) throw new Error('useLanguage must be used inside <LanguageProvider>')
  return value
}
