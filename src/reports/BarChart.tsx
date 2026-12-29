// One row of bars, such as sales by day. Pointing at a bar, or moving to it
// with the keyboard, shows its value; the same numbers are also in a table.
import { useState } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'

export type Bar = { id: string; label: string; short: string; value: number; text: string }

const MAX_LABELS = 8

export function BarChart({ title, bars, onPick }: { title: string; bars: Bar[]; onPick?: (id: string) => void }) {
  const { t } = useLanguage()
  const [shownId, setShownId] = useState<string | null>(null)
  const top = Math.max(...bars.map((b) => b.value), 0)
  const every = Math.ceil(bars.length / MAX_LABELS)
  // Without pointing: the highest one.
  const best = top > 0 ? bars.find((b) => b.value === top) : undefined
  const shown = bars.find((b) => b.id === shownId) ?? best
  return (
    <figure className="my-4">
      <figcaption className="flex flex-wrap items-baseline justify-between gap-x-4">
        <span className="font-semibold">{title}</span>
        <span className="min-h-6 text-sm text-ink-700" aria-live="polite">{shown && <>{shown.label}: <strong>{shown.text}</strong></>}</span>
      </figcaption>
      <div className="mt-2 flex h-40 items-stretch border-b border-ink-300" onPointerLeave={() => setShownId(null)}>
        {bars.map((b) => (
          <button key={b.id} type="button" aria-label={`${b.label}: ${b.text}`} disabled={!onPick && b.value === 0} onClick={() => onPick?.(b.id)}
            onPointerEnter={() => setShownId(b.id)} onFocus={() => setShownId(b.id)} onBlur={() => setShownId(null)}
            className={`flex min-w-0 flex-1 items-end justify-center px-px focus-visible:bg-ink-100 focus-visible:outline-2 focus-visible:outline-ink-900 ${onPick ? 'cursor-pointer' : 'cursor-default'}`}>
            <span className={`block w-full max-w-7 rounded-t ${b.id === shown?.id ? 'bg-brand ring-2 ring-inset ring-ink-900' : 'bg-ink-900'}`} style={{ height: top > 0 && b.value > 0 ? `max(2px, ${b.value / top * 100}%)` : 0 }} />
          </button>
        ))}
      </div>
      <div className="flex text-xs text-ink-600" aria-hidden="true">
        {bars.map((b, i) => <span key={b.id} className="min-w-0 flex-1 overflow-visible text-center whitespace-nowrap"><span className="inline-block">{i % every === 0 ? b.short : ''}</span></span>)}
      </div>
      <details className="no-print mt-2 text-sm">
        <summary className="cursor-pointer text-ink-900">{t('repAsTable')}</summary>
        <table className="mt-1 w-full"><tbody>
          {bars.filter((b) => b.value !== 0).map((b) => <tr key={b.id} className="border-b border-ink-100"><th scope="row" className="py-1 text-start font-normal">{b.label}</th><td className="text-end">{b.text}</td></tr>)}
        </tbody></table>
      </details>
    </figure>
  )
}
