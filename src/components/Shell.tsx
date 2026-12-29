// The frame of every staff screen. On a computer or a tablet on its side: a
// menu at the side. On a phone: the most used parts in a bar at the bottom,
// and everything else under "More".
import { useEffect, useRef, type ReactNode } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Icon, Logo, type IconName } from './icons.tsx'

export type NavItem = { id: string; label: string; icon: IconName }
export type NavGroup = { label: string; items: NavItem[] }
// What the frame knows about the person, the same on every screen.
export type Account = {
  place: string; role: string; email: string; bell: ReactNode
  onSignOut: () => void; onChangePlace?: () => void; onSetUpMfa?: () => void
}

const IN_BAR = 4   // on a phone, next to "More"

export function Shell({ account, nav, current, onSelect, title, wide = false, children }: {
  account: Account; nav: NavGroup[]; current: string; onSelect: (id: string) => void; title: string; wide?: boolean; children: ReactNode
}) {
  const { t } = useLanguage()
  const more = useRef<HTMLDialogElement>(null)
  const select = (id: string) => { more.current?.close(); onSelect(id); window.scrollTo(0, 0) }
  const all = nav.flatMap((g) => g.items)
  const inBar = all.slice(0, IN_BAR)
  const menu = <Menu account={account} nav={nav} current={current} onSelect={select} />
  // Turned to a wide screen while "More" is open: the side menu takes over.
  useEffect(() => {
    const wideScreen = window.matchMedia('(width >= 64rem)')
    const close = () => { if (wideScreen.matches) more.current?.close() }
    wideScreen.addEventListener('change', close)
    return () => wideScreen.removeEventListener('change', close)
  }, [])

  return (
    <div className="app-shell min-h-dvh bg-white text-ink-800 lg:grid lg:grid-cols-[17rem_minmax(0,1fr)]">
      <a href="#content" className="sr-only z-50 rounded-lg bg-white p-3 font-semibold text-brand-800 focus:not-sr-only focus:fixed focus:start-3 focus:top-3">{t('skipToContent')}</a>
      <aside className="no-print sticky top-0 hidden h-dvh bg-brand-900 text-white lg:block">{menu}</aside>

      <div className="min-w-0 pb-(--bar-bottom)">
        <header className="no-print sticky top-0 z-20 flex h-14 items-center gap-3 bg-brand-900 px-4 text-white lg:static lg:h-auto lg:bg-transparent lg:px-8 lg:pt-7 lg:text-ink-900">
          <Logo className="h-7 w-7 lg:hidden" />
          <h1 className="min-w-0 flex-1 truncate text-lg font-semibold lg:text-3xl">{title}</h1>
          {account.bell}
        </header>
        <main id="content" tabIndex={-1} className={`px-4 pb-12 pt-5 outline-none lg:px-8 ${wide ? '' : 'max-w-5xl'}`}>{children}</main>
      </div>

      <nav aria-label={t('navMain')} className="no-print fixed inset-x-0 bottom-0 z-20 flex border-t border-ink-200 bg-white pb-[env(safe-area-inset-bottom)] lg:hidden">
        {inBar.map((i) => (
          <button key={i.id} type="button" aria-current={current === i.id ? 'page' : undefined} onClick={() => select(i.id)} className={barButton(current === i.id)}>
            <Icon name={i.icon} className="h-6 w-6" /><span className="max-w-full truncate">{i.label}</span>
          </button>
        ))}
        <button type="button" data-menu aria-haspopup="dialog" onClick={() => more.current?.showModal()} className={barButton(!inBar.some((i) => i.id === current))}>
          <Icon name="more" className="h-6 w-6" />{t('navMore')}
        </button>
      </nav>
      <dialog ref={more} aria-label={t('navMain')} onClick={(e) => { if (e.target === e.currentTarget) e.currentTarget.close() }}
        className="fixed inset-y-0 start-0 end-auto m-0 h-dvh max-h-none w-80 max-w-[85vw] bg-brand-900 text-white backdrop:bg-black/50">{menu}</dialog>
    </div>
  )
}

const barButton = (active: boolean) => `flex h-16 min-w-0 flex-1 flex-col items-center justify-center gap-0.5 px-0.5 text-xs ${active ? 'font-semibold text-brand-700' : 'text-ink-600'}`

function Menu({ account, nav, current, onSelect }: { account: Account; nav: NavGroup[]; current: string; onSelect: (id: string) => void }) {
  const { t, language, setLanguage } = useLanguage()
  return (
    <div className="flex h-full flex-col">
      <div className="flex items-center gap-3 px-5 pb-3 pt-5">
        <Logo />
        <span className="text-lg font-semibold">{t('appName')}</span>
      </div>
      <div className="mx-3 mb-2 rounded-xl bg-brand-800 px-3 py-2.5">
        <p className="font-medium leading-snug">{account.place}</p>
        <p className="text-sm text-brand-200">{account.role}</p>
        {account.onChangePlace && (
          <button type="button" onClick={account.onChangePlace} className="mt-1.5 flex min-h-8 items-center gap-2 text-sm font-medium text-brass hover:underline">
            <Icon name="switch" className="h-4 w-4" />{t('changeWorkplace')}
          </button>
        )}
      </div>
      <nav data-main aria-label={t('navMain')} className="min-h-0 flex-1 overflow-y-auto px-3 pb-4 [scrollbar-color:var(--color-brand-700)_transparent] [scrollbar-width:thin]">
        {nav.map((g) => (
          <div key={g.label} className="mt-2.5">
            <p className="mb-0.5 px-3 text-xs text-brand-300">{g.label}</p>
            <ul>
              {g.items.map((i) => (
                <li key={i.id}>
                  <button type="button" aria-current={current === i.id ? 'page' : undefined} onClick={() => onSelect(i.id)}
                    className={`flex min-h-9 w-full items-center gap-3 rounded-lg px-3 text-start text-sm pointer-coarse:min-h-11 ${current === i.id ? 'bg-brand-700 font-semibold text-white' : 'text-brand-100 hover:bg-brand-800'}`}>
                    <Icon name={i.icon} className={`h-5 w-5 ${current === i.id ? 'text-brass' : 'text-brand-300'}`} />{i.label}
                  </button>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </nav>
      <div className="border-t border-brand-800 px-3 py-3 text-sm text-brand-100">
        <p className="truncate px-3 pb-1 text-xs text-brand-300"><bdi dir="ltr">{account.email}</bdi></p>
        {account.onSetUpMfa && <MenuAction icon="security" label={t('setUpMfa')} onClick={account.onSetUpMfa} />}
        <MenuAction icon="language" label={t('switchLanguage')} onClick={() => setLanguage(language === 'en' ? 'ar' : 'en')} />
        <MenuAction icon="signOut" label={t('signOut')} onClick={account.onSignOut} />
      </div>
    </div>
  )
}

function MenuAction({ icon, label, onClick }: { icon: IconName; label: string; onClick: () => void }) {
  return (
    <button type="button" onClick={onClick} className="flex min-h-9 w-full items-center gap-3 rounded-lg px-3 text-start hover:bg-brand-800 pointer-coarse:min-h-11">
      <Icon name={icon} className="h-5 w-5 text-brand-300" />{label}
    </button>
  )
}
