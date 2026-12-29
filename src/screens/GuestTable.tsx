// What a guest sees after scanning the QR code of a table or a counter: the
// menu, their basket and the orders. No app and no account.
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Card, Message, Page } from '../components/ui.tsx'
import { Icon } from '../components/icons.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greyButton } from '../org/view.ts'
import { formatMoney, photoLinks } from '../menu/api.ts'
import { Pills } from '../menu/ui.tsx'
import { menuErrorKey } from '../menu/useAction.ts'
import { isConnectionError, names, type BasketLine, type MenuItem } from '../orders/api.ts'
import { BasketView } from '../orders/BasketView.tsx'
import { DishForm } from '../orders/DishForm.tsx'
import { ConnectionBar } from '../orders/ui.tsx'
import { useBasket } from '../orders/useBasket.ts'
import { useLive } from '../orders/useLive.ts'
import { scannedCode } from '../setup/qr.ts'
import {
  forgetVisit, guestMenu, guestOrders, guestPrepTimes, guestQuote, guestSend, isEnded, startVisit,
  type GuestMenu, type GuestOrder,
} from '../guest/api.ts'
import { CounterOrdersView, PagerAlert } from '../guest/CounterOrdersView.tsx'
import { GuestBillView } from '../guest/GuestBillView.tsx'
import { keepForReview, keptForReview } from '../reviews/api.ts'
import { VisitReview } from '../reviews/ReviewForm.tsx'
import { GuestItemRow } from '../guest/GuestItemRow.tsx'

type State = { name: 'loading' } | { name: 'problem'; key: TranslationKey } | { name: 'noScan' } | { name: 'ended' } | { name: 'visit'; key: string }

export function GuestTable({ supabase, path }: { supabase: SupabaseClient; path: string }) {
  const { t } = useLanguage()
  const [state, setState] = useState<State>({ name: 'loading' })
  const [tries, setTries] = useState(0)
  useEffect(() => {
    let cancelled = false
    startVisit(supabase, scannedCode(path))
      .then((key) => { if (!cancelled) setState(key ? { name: 'visit', key } : { name: 'noScan' }) })
      .catch((err) => {
        console.error(err)
        if (!cancelled) setState({ name: 'problem', key: isConnectionError(err) ? 'notConnected' : menuErrorKey(err) })
      })
    return () => { cancelled = true }
  }, [supabase, path, tries])
  const ended = useCallback((key: string) => { keepForReview(key); forgetVisit(); setState({ name: 'ended' }) }, [])

  const lastVisit = state.name === 'ended' || state.name === 'noScan' ? keptForReview() : null
  if (state.name === 'visit') return <Visit supabase={supabase} phoneKey={state.key} onEnded={ended} />
  return (
    <Page>
      {state.name === 'loading' && <p className="text-ink-500">{t('loading')}</p>}
      {state.name === 'noScan' && <Card title={t('guestHello')}>{lastVisit && <VisitReview supabase={supabase} phoneKey={lastVisit} during={false} />}<p className="text-ink-600">{t('guestScanFirst')}</p></Card>}
      {state.name === 'ended' && <Card title={t('guestEndedTitle')}>{lastVisit && <VisitReview supabase={supabase} phoneKey={lastVisit} during={false} />}<p className="text-ink-600">{t('guestEnded')}</p></Card>}
      {state.name === 'problem' && (
        <Card title={t('guestHello')}>
          <Message kind="error">{t(state.key)}</Message>
          <Button block type="button" onClick={() => { setState({ name: 'loading' }); setTries((n) => n + 1) }}>{t('tryAgain')}</Button>
        </Card>
      )}
    </Page>
  )
}

type Part = 'menu' | 'orders' | 'bill'
const MENU_EVERY_MS = 60_000
const PHOTOS_LAST_MS = 50 * 60_000   // the links work for an hour

function Visit({ supabase, phoneKey, onEnded }: { supabase: SupabaseClient; phoneKey: string; onEnded: (key: string) => void }) {
  const { t, language, setLanguage } = useLanguage()
  const [menu, setMenu] = useState<GuestMenu | null>(null)
  const [reads, setReads] = useState(0)
  const [prep, setPrep] = useState<Record<string, number>>({})
  const [part, setPart] = useState<Part>(window.location.hash === '#bill' ? 'bill' : 'menu')   // back from paying online
  const [showBasket, setShowBasket] = useState(false)
  const [justSent, setJustSent] = useState(false)

  // At a counter the page must notice "ready" even while it is in the background.
  const [atCounter, setAtCounter] = useState(false)
  const load = useCallback(async () => {
    const orders = await guestOrders(supabase, phoneKey)
    setAtCounter(Boolean(orders.counter_name))
    return orders
  }, [supabase, phoneKey])
  const { data: live, offline, error, refresh } = useLive(load, atCounter)
  useEffect(() => { if (isEnded(error)) onEnded(phoneKey) }, [error, onEnded, phoneKey])

  // The menu: at the start, every minute, when ordering opens or stops, and
  // when the database refused something.
  const ordering = live?.ordering ?? menu?.ordering
  useEffect(() => {
    let cancelled = false
    guestMenu(supabase, phoneKey).then((m) => { if (!cancelled) setMenu(m) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, phoneKey, reads, live?.ordering, offline])
  useEffect(() => {
    const timer = setInterval(() => { if (!document.hidden) setReads((n) => n + 1) }, MENU_EVERY_MS)
    return () => clearInterval(timer)
  }, [])
  useEffect(() => {
    let cancelled = false
    guestPrepTimes(supabase, phoneKey).then((p) => { if (!cancelled) setPrep(p) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, phoneKey])
  const photos = usePhotos(supabase, menu)

  const quote = useCallback((items: BasketLine[]) => guestQuote(supabase, phoneKey, items), [supabase, phoneKey])
  const basket = useBasket({
    menus: menu?.menus ?? null, quote, storageKey: `hello-zen-basket-${phoneKey.slice(0, 12)}`,
    send: (v) => guestSend(supabase, phoneKey, v),
    onRefused: () => { setReads((n) => n + 1); refresh() },
    onSent: async () => { await refresh(); setShowBasket(false); setJustSent(true); setPart('orders'); window.scrollTo(0, 0) },
  })
  // A dish in the basket may sell out: ask again with each new menu.
  const { quoteAgain } = basket
  const askAgain = useRef(quoteAgain)
  useEffect(() => { askAgain.current = quoteAgain })
  useEffect(() => {
    const timer = setInterval(() => { if (!document.hidden) askAgain.current() }, MENU_EVERY_MS)
    return () => clearInterval(timer)
  }, [])

  if (!menu || !live || !ordering) {
    return <Page>{offline ? <ConnectionBar offline /> : error ? <Message kind="error">{t('somethingWentWrong')}</Message> : <p className="text-ink-500">{t('loading')}</p>}</Page>
  }
  const closed = ordering === 'open' ? undefined : t(`guestOrdering_${ordering}`)
  const shown = part === 'bill' && live.counter_name ? 'orders' : part
  const show = (p: Part) => { setPart(p); setJustSent(false); window.scrollTo(0, 0) }
  const tab = (id: Part, label: string) => (
    <button type="button" aria-pressed={shown === id} onClick={() => show(id)}
      className={`min-h-12 flex-1 border-b-3 ${shown === id ? 'border-brass font-semibold text-white' : 'border-transparent text-brand-100'}`}>{label}</button>
  )
  return (
    <div className="min-h-dvh bg-ink-50 pb-28 text-ink-800">
      <header className="bg-brand-900 px-4 pt-5 text-white">
        <div className="mx-auto max-w-2xl">
          <div className="flex items-start justify-between gap-3">
            <div className="min-w-0">
              <h1 className="text-2xl font-semibold">{pickName({ en: menu.brand_name_en, ar: menu.brand_name_ar }, language)}</h1>
              <p className="text-brand-200">
                {pickName({ en: menu.branch_name_en, ar: menu.branch_name_ar }, language)} · {live.counter_name ? <bdi>{live.counter_name}</bdi> : t('tableN').replace('{name}', `\u2068${live.table_name}\u2069`)}
              </p>
            </div>
            <button type="button" onClick={() => setLanguage(language === 'en' ? 'ar' : 'en')}
              className="min-h-11 shrink-0 rounded-lg px-3 font-medium text-brand-100 ring-1 ring-inset ring-brand-600">{t('switchLanguage')}</button>
          </div>
          <nav className="mt-3 flex">
            {tab('menu', t('guestMenu'))}
            {tab('orders', live.orders.length ? t('guestOrdersN').replace('{n}', String(live.orders.length)) : t('guestOrders'))}
            {!live.counter_name && tab('bill', t('guestBill'))}
          </nav>
        </div>
      </header>
      <main className="mx-auto max-w-2xl px-4 pt-4">
        <ConnectionBar offline={offline} />
        {live.counter_name && <PagerAlert orders={live.orders} eachItem={Boolean(live.announce_each_item)} />}
        <VisitReview supabase={supabase} phoneKey={phoneKey} during />
        {closed && <Message kind="info">{closed}</Message>}
        {shown === 'menu' && <MenuView menu={menu} photos={photos} prep={prep} canAdd={!closed && !basket.locked}
          onAdd={(...dish) => { basket.add(...dish); setShowBasket(false) }} />}
        {shown === 'orders' && live.counter_name && <CounterOrdersView supabase={supabase} phoneKey={phoneKey} orders={live.orders} refresh={refresh} />}
        {shown === 'orders' && !live.counter_name && <OrdersView supabase={supabase} phoneKey={phoneKey} orders={live.orders} justSent={justSent} refresh={refresh} />}
        {shown === 'bill' && <GuestBillView supabase={supabase} phoneKey={phoneKey} />}
      </main>

      {basket.lines.length > 0 && !showBasket && (
        <div className="fixed inset-x-0 bottom-0 z-20 bg-white p-3 pb-[max(0.75rem,env(safe-area-inset-bottom))] shadow-[0_-4px_16px_rgb(0_0_0/0.12)]">
          <button type="button" onClick={() => setShowBasket(true)}
            className="mx-auto flex min-h-14 w-full max-w-2xl items-center justify-between rounded-xl bg-brand-700 px-5 text-lg font-semibold text-white">
            <span>{t('guestViewBasket').replace('{n}', String(basket.count))}</span>
            <span>{basket.quote ? formatMoney(basket.quote.total, basket.quote.currency) : basket.problem ? '!' : '…'}</span>
          </button>
        </div>
      )}
      {basket.lines.length > 0 && showBasket && (
        <Sheet label={t('guestYourBasket')} onClose={() => setShowBasket(false)}>
          <BasketView basket={basket} nameLabel={!live.counter_name && live.orders.some((o) => o.mine) ? undefined : t('guestYourName')} closed={closed} sendLabel={t('guestSend')} />
        </Sheet>
      )}
    </div>
  )
}

function Sheet({ label, children, onClose }: { label: string; children: ReactNode; onClose: () => void }) {
  const { t } = useLanguage()
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [onClose])
  return (
    <div className="fixed inset-0 z-30 flex items-end justify-center bg-black/40" onClick={(e) => { if (e.target === e.currentTarget) onClose() }}>
      <section role="dialog" aria-modal="true" aria-label={label} className="flex max-h-[90dvh] w-full max-w-2xl flex-col rounded-t-2xl bg-white p-4">
        <div className="mb-2 flex items-center justify-between">
          <h2 className="text-lg font-semibold">{label}</h2>
          <button type="button" className={greyButton} onClick={onClose}>{t('back')}</button>
        </div>
        {children}
      </section>
    </div>
  )
}

// Links to the dishes' photos, asked again only for new photos or old links.
function usePhotos(supabase: SupabaseClient, menu: GuestMenu | null) {
  const [photos, setPhotos] = useState<Map<string, string>>(new Map())
  const asked = useRef<{ paths: string; at: number }>({ paths: '', at: 0 })
  useEffect(() => {
    if (!menu) return
    const all = [...new Set(menu.menus.flatMap((m) => m.sections).flatMap((s) => s.items).flatMap((i) => i.photo_path ?? []))].sort()
    const paths = all.join()
    if (!all.length || (asked.current.paths === paths && Date.now() - asked.current.at < PHOTOS_LAST_MS)) return
    asked.current = { paths, at: Date.now() }
    photoLinks(supabase, all).then((links) => { if (links.size) setPhotos(links) }).catch((err) => console.error(err))
  }, [supabase, menu])
  return photos
}

function MenuView({ menu, photos, prep, canAdd, onAdd }: {
  menu: GuestMenu; photos: Map<string, string>; prep: Record<string, number>; canAdd: boolean
  onAdd: (menuId: string, item: MenuItem, optionIds: string[], note: string, quantity: number) => void
}) {
  const { t, language } = useLanguage()
  const [menuId, setMenuId] = useState('')
  const [choosingId, setChoosingId] = useState('')
  const one = menu.menus.find((m) => m.menu_id === menuId) ?? menu.menus[0]
  // Looked up again in each new menu, so that a dish that sells out meanwhile says so.
  const choosing = useMemo(() => one?.sections.flatMap((s) => s.items).find((i) => i.product_id === choosingId), [one, choosingId])
  const close = useCallback(() => setChoosingId(''), [])
  if (!one) return <Message kind="info">{t('guestNoMenu')}</Message>
  const about = (i: MenuItem) => pickName({ en: i.description_en, ar: i.description_ar }, language)
  const usual = (i: MenuItem) => prep[i.product_id] && t('guestUsually').replace('{n}', String(prep[i.product_id]))
  return (
    <>
      {menu.menus.length > 1 && <Pills value={one.menu_id} onChange={setMenuId} options={menu.menus.map((m) => [m.menu_id, pickName(names(m), language)])} />}
      {one.sections.length > 2 && (
        <nav className="sticky top-0 z-10 -mx-4 mb-3 flex scroll-row gap-2 bg-ink-50/95 px-4 py-2.5" aria-label={t('guestMenu')}>
          {one.sections.map((s) => (
            <button key={s.category_id} type="button" onClick={() => document.getElementById(`s-${s.category_id}`)?.scrollIntoView({ behavior: 'smooth' })}
              className="min-h-11 shrink-0 rounded-full bg-white px-4 text-sm font-medium ring-1 ring-inset ring-ink-300">{pickName(names(s), language)}</button>
          ))}
        </nav>
      )}
      {one.sections.map((s) => (
        <section key={s.category_id} id={`s-${s.category_id}`} className="mb-8 scroll-mt-18">
          <h2 className="mb-3 text-xl font-semibold text-ink-900">{pickName(names(s), language)}</h2>
          <ul className="divide-y divide-ink-200 overflow-hidden rounded-2xl bg-white ring-1 ring-ink-200">
            {s.items.map((i) => {
              const photo = i.photo_path && photos.get(i.photo_path)
              return (
                <li key={i.product_id}>
                  <button type="button" onClick={() => setChoosingId(i.product_id)}
                    className="flex w-full items-center justify-between gap-4 p-4 text-start hover:bg-ink-50 focus-visible:-outline-offset-3">
                    <span className={`min-w-0 ${i.sold_out ? 'text-ink-500' : ''}`}>
                      <span className="block text-lg leading-snug font-medium text-ink-900">{pickName(names(i), language)}</span>
                      {about(i) && <span className="line-clamp-2 text-sm text-ink-600">{about(i)}</span>}
                      <span className="mt-1.5 block font-semibold">
                        {i.sold_out ? <span className="font-semibold text-red-700">{t('soldOut')}</span> : formatMoney(i.price, one.currency)}
                        {usual(i) && <span className="text-sm font-normal text-ink-500"> · {usual(i)}</span>}
                      </span>
                    </span>
                    {photo ? <img src={photo} alt="" loading="lazy" className={`h-24 w-24 shrink-0 rounded-xl object-cover ${i.sold_out ? 'opacity-50' : ''}`} />
                      : !i.sold_out && canAdd && <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-brand-50 text-brand-700"><Icon name="plus" /></span>}
                  </button>
                </li>
              )
            })}
          </ul>
        </section>
      ))}
      <p className="text-center text-xs text-ink-500">{t('guestTaxNote')}</p>
      {choosing && (
        <DishForm key={choosing.product_id} item={choosing} currency={one.currency} max={40} canAdd={canAdd && !choosing.sold_out} onClose={close}
          onAdd={(o, n, q) => { onAdd(one.menu_id, choosing, o, n, q); close() }}>
          {choosing.photo_path && photos.get(choosing.photo_path) && <img src={photos.get(choosing.photo_path)} alt="" className="mb-3 max-h-44 w-full rounded-xl object-cover" />}
          {choosing.sold_out && <p className="mb-2 font-semibold text-red-700">{t('soldOut')}</p>}
          {about(choosing) && <p className="mb-3 text-ink-600">{about(choosing)}</p>}
          <p className="mb-3 flex flex-wrap items-center gap-x-3 gap-y-1 text-sm">
            <span className="font-semibold">{formatMoney(choosing.price, one.currency)}</span>
            {usual(choosing) && <span className="text-ink-600">{usual(choosing)}</span>}
            {choosing.calories !== null && <span className="text-ink-600">{t('guestCalories').replace('{n}', String(choosing.calories))}</span>}
            {choosing.dietary_tags.map((tag) => <span key={tag} className="rounded-full bg-amber-50 px-2 py-0.5 text-xs text-amber-800">{t(`tag_${tag}`)}</span>)}
          </p>
        </DishForm>
      )}
    </>
  )
}

function OrdersView({ supabase, phoneKey, orders, justSent, refresh }: {
  supabase: SupabaseClient; phoneKey: string; orders: GuestOrder[]; justSent: boolean; refresh: () => Promise<void>
}) {
  const { t } = useLanguage()
  if (!orders.length) return <p className="rounded-xl bg-white p-6 text-center text-ink-600 ring-1 ring-ink-200">{t('guestNoOrders')}</p>
  return (
    <>
      {justSent && <Message kind="success">{t('guestSent')}</Message>}
      <ul className="flex flex-col gap-4">
        {orders.map((o) => (
          <li key={o.order_no} className={`rounded-xl bg-white ${o.mine ? 'ring-2 ring-brand-500' : 'ring-1 ring-ink-200'}`}>
            <p className="flex flex-wrap gap-x-2 border-b border-ink-100 p-3 font-semibold">
              <span>{t('orderN').replace('{n}', String(o.order_no))}</span>
              {o.guest_name && <bdi>{o.guest_name}</bdi>}
              {o.mine && <span className="text-brand-700">{t('guestYourOrder')}</span>}
            </p>
            <ul className="divide-y divide-ink-100">
              {o.items.map((i) => <GuestItemRow key={i.item_id} supabase={supabase} phoneKey={phoneKey} item={i} currency={o.currency} refresh={refresh} />)}
            </ul>
            <p className="border-t border-ink-100 p-3 text-end text-sm">
              {o.items.some((i) => i.status === 'cancelled') ? t('totalBeforeCancelled') : t('totalAsSent')} <strong>{formatMoney(o.total, o.currency)}</strong>
            </p>
          </li>
        ))}
      </ul>
      <p className="mt-4 text-center text-sm text-ink-500">{t('guestCancelHelp')}</p>
    </>
  )
}
