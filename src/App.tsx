// The single "Coming soon" page.
import { useLanguage } from './i18n/useLanguage.ts'
import { isSupabaseConfigured } from './lib/supabase.ts'

export default function App() {
  const { t, language, setLanguage } = useLanguage()

  return (
    <div className="min-h-screen bg-gradient-to-b from-emerald-50 to-white text-slate-800">
      <header className="flex justify-end p-4">
        <button
          type="button"
          onClick={() => setLanguage(language === 'en' ? 'ar' : 'en')}
          className="rounded-full border border-emerald-600 px-4 py-1.5 text-sm font-medium text-emerald-700 hover:bg-emerald-600 hover:text-white"
        >
          {t('switchLanguage')}
        </button>
      </header>

      <main className="flex flex-col items-center px-6 pt-24 text-center">
        <h1 className="text-5xl font-bold text-emerald-700">{t('appName')}</h1>
        <p className="mt-4 text-2xl">{t('comingSoon')}</p>
        <p className="mt-2 text-slate-500">{t('tagline')}</p>

        <p className="mt-16 text-xs text-slate-400">
          {isSupabaseConfigured ? t('supabaseConfigured') : t('supabaseMissing')}
        </p>
      </main>
    </div>
  )
}
