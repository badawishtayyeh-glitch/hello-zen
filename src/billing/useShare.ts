// Working out a share of a bill and a tip, for staff and for guests. The
// database works out the share. The screen parts are in SharePicker.tsx.
import { useEffect, useState } from 'react'
import type { TranslationKey } from '../i18n/translations.ts'
import { menuErrorKey } from '../menu/useAction.ts'
import { parseAmount, percentOf, type PayLine, type Split } from './api.ts'
import { chosenPieces, takenItems } from './view.ts'

type Way = 'all' | 'equal' | 'items' | 'percent' | 'amount'
export type Tip = 'none' | '5' | '10' | '15' | '20' | 'percent' | 'amount'
export type Payable = { lines: PayLine[]; paid_items: Record<string, number>; held_items: Record<string, number>; total: number; left: number; currency: string }

// splitBill must keep its identity between renders (useCallback).
export function useShare(bill: Payable, splitBill: (split: Split) => Promise<{ shares: number[] }>) {
  const [way, setWay] = useState<Way>('all')
  const [people, setPeople] = useState(2)
  const [typed, setTyped] = useState('')
  const [pieces, setPieces] = useState<Record<string, number>>({})
  const [quoted, setQuoted] = useState<{ question: string; amount?: number; error?: TranslationKey } | null>(null)

  // An answer counts only for exactly what is on the screen and what is left
  // to pay now.
  const items = way === 'items' ? chosenPieces(bill.lines, takenItems(bill), pieces) : []
  const number = parseAmount(typed)
  const split: Split | null = way === 'equal' ? { way: 'equal', people }
    : way === 'percent' && number && number <= 100 ? { way: 'percent', percents: [number] }
      : way === 'items' && items.length ? { way: 'items', shares: [items] } : null
  const question = split ? JSON.stringify([split, bill.total, bill.left]) : ''
  useEffect(() => {
    if (!question) return
    let cancelled = false
    const timer = setTimeout(() => {
      splitBill(JSON.parse(question)[0] as Split)
        .then((r) => { if (!cancelled) setQuoted({ question, amount: Number(r.shares[0]) }) })
        .catch((err) => { console.error(err); if (!cancelled) setQuoted({ question, error: menuErrorKey(err) }) })
    }, 200)
    return () => { cancelled = true; clearTimeout(timer) }
  }, [splitBill, question])
  const answer = question && quoted?.question === question ? quoted : null
  const share = way === 'all' ? Number(bill.left) : way === 'amount' ? (number && number <= bill.left ? number : null) : answer?.amount || null

  return {
    way, people, typed, pieces, items, split, share, error: answer?.error,
    tooMuch: way === 'amount' && number !== null && number > bill.left,
    setWay: (v: Way) => { setWay(v); setTyped('') }, setPeople, setTyped, setPieces,
    // After a payment. Splitting equally: the next person pays the same share of the rest.
    next: () => { setTyped(''); setPieces({}); if (way === 'equal' && people > 1) setPeople(people - 1) },
  }
}

// amount: the tip in money; empty while it cannot be worked out. Nothing is
// chosen in advance, which counts as no tip.
export function useTip(share: number | null) {
  const [way, setWay] = useState<Tip | ''>('')
  const [typed, setTyped] = useState('')
  const number = parseAmount(typed)
  const amount = way === '' || way === 'none' ? 0 : way === 'amount' ? number
    : way === 'percent' ? (number !== null && number <= 100 && share ? percentOf(share, number) : null)
      : share ? percentOf(share, Number(way)) : null
  return { way, typed, amount, setWay: (v: Tip | '') => { setWay(v); setTyped('') }, setTyped }
}
