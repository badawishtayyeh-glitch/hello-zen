// The basket of one order, for staff and for guests. The database works out
// every price; the basket only says which dishes were chosen.
import { useEffect, useMemo, useState } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { pickName } from '../auth/workplaces.ts'
import { menuErrorKey } from '../menu/useAction.ts'
import { isConnectionError, names, newId, type BasketLine, type Menu, type MenuItem, type Quote } from './api.ts'

// With its names, in case the dish leaves the menu meanwhile.
type Line = BasketLine & { key: string; name_en: string | null; name_ar: string | null }
// from: a good answer to the same question takes the problem away again.
type Problem = { key: TranslationKey; dish: string; from: 'quote' | 'send' }
export type Sending = { items: BasketLine[]; submissionId: string; guestName: string; expectedTotal: number }

// What survives a reload of the page (guests: phones close pages by themselves).
type Saved = { lines: Line[]; guestName: string; submissionId: string; unsure: boolean; quote: Quote | null }
function read(key: string | undefined): Saved | null {
  try { return key ? JSON.parse(sessionStorage.getItem(key) ?? 'null') : null } catch { return null }
}
function write(key: string | undefined, saved: Saved) {
  if (!key) return
  try { sessionStorage.setItem(key, JSON.stringify(saved)) } catch { /* storage is off: the basket just does not survive a reload */ }
}

// "quote" must keep its identity between renders (useCallback).
export function useBasket({ menus, quote: askQuote, send: sendIt, onSent, onRefused, storageKey }: {
  menus: Menu[] | null
  quote: (items: BasketLine[]) => Promise<Quote>
  send: (v: Sending) => Promise<unknown>
  onSent: () => Promise<void> | void
  onRefused: (err: unknown) => void   // the database said no: read the menu again
  storageKey?: string
}) {
  const { language } = useLanguage()
  const [saved] = useState(() => read(storageKey))
  const [lines, setLines] = useState<Line[]>(saved?.lines ?? [])
  const [guestName, setName] = useState(saved?.guestName ?? '')
  const [quoted, setQuoted] = useState<{ lines: Line[]; quote: Quote } | null>(saved?.quote ? { lines: saved.lines, quote: saved.quote } : null)
  const [quoteTry, setQuoteTry] = useState(0)
  // Stays the same until the order is surely saved, so that pressing Send
  // again after a lost connection never makes a second order.
  const [submissionId, setSubmissionId] = useState(() => saved?.submissionId ?? newId())
  const [sending, setSending] = useState(false)
  // Sent, but no answer came back. Nothing may change until we know.
  const [unsure, setUnsure] = useState(saved?.unsure ?? false)
  const [problem, setProblem] = useState<Problem | null>(saved?.unsure ? { key: 'maybeSent', dish: '', from: 'send' } : null)

  // A total counts only for exactly the basket on the screen.
  const quote = quoted?.lines === lines ? quoted.quote : null
  // A page closed while sending does not know either.
  useEffect(() => { write(storageKey, { lines, guestName, submissionId, unsure: unsure || sending, quote }) },
    [storageKey, lines, guestName, submissionId, unsure, sending, quote])

  const dishes = useMemo(() => {
    const all = new Map<string, MenuItem>()
    for (const m of menus ?? []) for (const s of m.sections) for (const i of s.items) all.set(`${m.menu_id} ${i.product_id}`, i)
    return all
  }, [menus])
  const describe = (err: unknown, from: Problem['from']): Problem => {
    const id = (err as { details?: string })?.details
    const dish = id ? lines.find((l) => l.product_id === id) ?? [...dishes.values()].find((d) => d.product_id === id) : undefined
    return { key: isConnectionError(err) ? 'notConnected' : menuErrorKey(err), dish: dish ? pickName(names(dish), language) : '', from }
  }

  // Ask the database for the total whenever the basket changes.
  useEffect(() => {
    if (!lines.length || unsure || sending) return
    let cancelled = false
    const timer = setTimeout(() => {
      askQuote(lines)
        .then((q) => { if (!cancelled) { setQuoted({ lines, quote: q }); setProblem((p) => p?.from === 'send' ? p : null) } })
        .catch((err) => {
          console.error(err)
          if (cancelled) return
          setProblem(describe(err, 'quote'))
          if (!isConnectionError(err)) { setQuoted(null); onRefused(err) }
        })
    }, 250)
    return () => { cancelled = true; clearTimeout(timer) }
    // Not when only the menu was read again: that would ask in a circle.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [askQuote, lines, unsure, quoteTry])

  const change = (next: Line[]) => { setLines(next); setProblem(null); setSubmissionId(newId()) }
  return {
    lines, quote, problem, guestName, sending, unsure,
    locked: sending || unsure,
    count: lines.reduce((sum, l) => sum + l.quantity, 0),
    dishOf: (l: BasketLine) => dishes.get(`${l.menu_id} ${l.product_id}`),
    quoteAgain: () => setQuoteTry((n) => n + 1),
    setGuestName: (name: string) => { setName(name); setSubmissionId(newId()) },
    setQuantity: (line: Line, quantity: number) => change(quantity < 1 ? lines.filter((l) => l !== line) : lines.map((l) => l === line ? { ...l, quantity } : l)),
    add: (menuId: string, item: MenuItem, optionIds: string[], note: string, quantity: number) => {
      const same = lines.find((l) => l.menu_id === menuId && l.product_id === item.product_id && l.note === note
        && l.option_ids.join() === optionIds.join() && l.quantity + quantity <= 99)
      change(same
        ? lines.map((l) => l === same ? { ...l, quantity: l.quantity + quantity } : l)
        : [...lines, { key: newId(), menu_id: menuId, product_id: item.product_id, name_en: item.name_en, name_ar: item.name_ar, option_ids: optionIds, note, quantity }])
    },
    async send() {
      if (!quote) return
      setSending(true)
      setProblem(null)
      try {
        await sendIt({ items: lines, submissionId, guestName, expectedTotal: quote.total })
        change([])
        setUnsure(false)
        setSending(false)
        await onSent()
      } catch (err) {
        console.error(err)
        setSending(false)
        const lost = isConnectionError(err)
        setUnsure(lost)
        setProblem(lost ? { key: 'maybeSent', dish: '', from: 'send' } : describe(err, 'send'))
        // Nothing was saved. Show what the basket costs now, next to the reason.
        if (!lost) { setQuoteTry((n) => n + 1); onRefused(err) }
      }
    },
  }
}
export type Basket = ReturnType<typeof useBasket>
