// Small building blocks shared by the screens: page frame, card, text box,
// button and message boxes. Styling lives here so every screen looks alike.
import type { ReactNode, InputHTMLAttributes, ButtonHTMLAttributes } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'

// bell: only for people who are signed in.
export function Page({ children, onSignOut, bell }: { children: ReactNode; onSignOut?: () => void; bell?: ReactNode }) {
  const { t, language, setLanguage } = useLanguage()
  return (
    <div className="min-h-screen bg-gradient-to-b from-emerald-50 to-white text-slate-800">
      <header className="relative flex items-center justify-between gap-2 p-4">
        <span className="text-lg font-bold text-emerald-700">{t('appName')}</span>
        <div className="flex items-center gap-2">
          {bell}
          {onSignOut && (
            <button type="button" onClick={onSignOut}
              className="rounded-full px-4 py-1.5 text-sm font-medium text-slate-600 hover:bg-slate-100">
              {t('signOut')}
            </button>
          )}
          <button type="button" onClick={() => setLanguage(language === 'en' ? 'ar' : 'en')}
            className="rounded-full border border-emerald-600 px-4 py-1.5 text-sm font-medium text-emerald-700 hover:bg-emerald-600 hover:text-white">
            {t('switchLanguage')}
          </button>
        </div>
      </header>
      <main className="flex justify-center px-4 pb-16 pt-8">{children}</main>
    </div>
  )
}

export function Card({ title, children, wide = false }: { title: string; children: ReactNode; wide?: boolean | 'full' }) {
  return (
    <section className={`w-full ${wide === 'full' ? '' : wide ? 'max-w-2xl' : 'max-w-sm'} rounded-2xl bg-white p-6 shadow-md ring-1 ring-slate-100`}>
      <h1 className="mb-4 text-2xl font-bold text-slate-900">{title}</h1>
      {children}
    </section>
  )
}

export function Field({ label, ...input }: { label: string } & InputHTMLAttributes<HTMLInputElement>) {
  return (
    <label className="mb-4 block">
      <span className="mb-1 block text-sm font-medium text-slate-700">{label}</span>
      <input {...input}
        className="w-full rounded-lg border border-slate-300 px-3 py-2 text-base outline-none focus:border-emerald-600 focus:ring-2 focus:ring-emerald-100" />
    </label>
  )
}

export function Button({ busy, busyLabel, children, variant = 'primary', ...rest }:
  { busy?: boolean; busyLabel?: string; variant?: 'primary' | 'secondary' } & ButtonHTMLAttributes<HTMLButtonElement>) {
  const style = variant === 'primary'
    ? 'bg-emerald-600 text-white hover:bg-emerald-700 disabled:bg-emerald-300'
    : 'border border-slate-300 text-slate-700 hover:bg-slate-50'
  return (
    <button {...rest} disabled={busy || rest.disabled}
      className={`w-full rounded-lg px-4 py-2.5 font-semibold ${style}`}>
      {busy && busyLabel ? busyLabel : children}
    </button>
  )
}

export function LinkButton({ children, onClick }: { children: ReactNode; onClick: () => void }) {
  return (
    <button type="button" onClick={onClick} className="text-sm font-medium text-emerald-700 hover:underline">
      {children}
    </button>
  )
}

export function Message({ kind, children }: { kind: 'error' | 'info' | 'success'; children: ReactNode }) {
  const style = {
    error: 'bg-red-50 text-red-800 ring-red-200',
    info: 'bg-slate-50 text-slate-700 ring-slate-200',
    success: 'bg-emerald-50 text-emerald-800 ring-emerald-200',
  }[kind]
  return <p role={kind === 'error' ? 'alert' : 'status'} className={`mb-4 rounded-lg p-3 text-sm ring-1 ${style}`}>{children}</p>
}
