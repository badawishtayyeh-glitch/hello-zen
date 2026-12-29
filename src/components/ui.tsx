// Small building blocks shared by the screens: page frame, card, text box,
// button and message boxes. Styling lives here so every screen looks alike.
import type { ReactNode, InputHTMLAttributes, ButtonHTMLAttributes } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Logo } from './icons.tsx'

// A page without the side menu: signing in, choosing a workplace, a guest's
// messages and the kitchen tablet. dark: the entrance, before signing in.
export function Page({ children, onSignOut, dark = false }: { children: ReactNode; onSignOut?: () => void; dark?: boolean }) {
  const { t, language, setLanguage } = useLanguage()
  const button = `min-h-10 rounded-lg px-3 text-sm font-medium ${dark ? 'text-brand-100 hover:bg-brand-800' : 'text-ink-700 hover:bg-ink-100'}`
  return (
    <div className={`min-h-dvh text-ink-800 ${dark ? 'bg-brand-900' : 'bg-ink-50'}`}>
      <header className={`flex items-center justify-between gap-2 px-4 py-3 ${dark ? 'text-white' : 'border-b border-ink-200 bg-white'}`}>
        <span className="flex items-center gap-2.5 text-lg font-semibold">
          <span className={dark ? '' : 'rounded-lg bg-brand-900 p-1'}><Logo className={dark ? 'h-8 w-8' : 'h-6 w-6'} /></span>{t('appName')}
        </span>
        <div className="flex items-center gap-1">
          {onSignOut && <button type="button" onClick={onSignOut} className={button}>{t('signOut')}</button>}
          <button type="button" onClick={() => setLanguage(language === 'en' ? 'ar' : 'en')} className={button}>{t('switchLanguage')}</button>
        </div>
      </header>
      <main className={`flex justify-center px-4 pb-16 ${dark ? 'pt-10 sm:pt-20' : 'pt-6'}`}>{children}</main>
    </div>
  )
}

export function Card({ title, children, wide = false }: { title: string; children: ReactNode; wide?: boolean }) {
  return (
    <section className={`w-full self-start ${wide ? 'max-w-2xl' : 'max-w-md'} rounded-2xl bg-white p-6 shadow-sm ring-1 ring-ink-200 sm:p-8`}>
      <h1 className="mb-5 text-2xl font-semibold text-ink-900">{title}</h1>
      {children}
    </section>
  )
}

export const inputClass = 'min-h-11 w-full rounded-lg border border-ink-400 bg-white px-3 py-2 text-base outline-none focus:border-brand-700 focus:ring-3 focus:ring-brand-200 disabled:bg-ink-100 disabled:text-ink-500'

export function Field({ label, ...input }: { label: string } & InputHTMLAttributes<HTMLInputElement>) {
  return (
    <label className="mb-4 block max-w-xl">
      <span className="mb-1.5 block text-sm text-ink-600">{label}</span>
      <input {...input}
        className={inputClass} />
    </label>
  )
}

// As wide as its words on a computer, as wide as the screen on a phone.
// block: always as wide as what is around it.
export function Button({ busy, busyLabel, children, variant = 'primary', block = false, ...rest }:
  { busy?: boolean; busyLabel?: string; variant?: 'primary' | 'secondary'; block?: boolean } & ButtonHTMLAttributes<HTMLButtonElement>) {
  const style = variant === 'primary'
    ? 'bg-brand-700 text-white hover:bg-brand-800 disabled:bg-ink-200 disabled:text-ink-600'
    : 'bg-white text-ink-700 ring-1 ring-inset ring-ink-300 hover:bg-ink-50 disabled:text-ink-500'
  return (
    <button {...rest} disabled={busy || rest.disabled}
      className={`min-h-11 w-full rounded-lg px-5 py-2 font-semibold ${block ? '' : 'sm:w-auto sm:min-w-28'} ${style}`}>
      {busy && busyLabel ? busyLabel : children}
    </button>
  )
}

export function LinkButton({ children, onClick }: { children: ReactNode; onClick: () => void }) {
  return (
    <button type="button" onClick={onClick} className="text-sm font-medium text-brand-700 hover:underline">
      {children}
    </button>
  )
}

export function Message({ kind, children }: { kind: 'error' | 'info' | 'success'; children: ReactNode }) {
  const style = {
    error: 'bg-red-50 text-red-800 ring-red-200',
    info: 'bg-ink-100 text-ink-800 ring-ink-200',
    success: 'bg-emerald-50 text-emerald-800 ring-emerald-200',
  }[kind]
  return <p role={kind === 'error' ? 'alert' : 'status'} className={`mb-4 rounded-lg p-3 text-sm ring-1 ${style}`}>{children}</p>
}
