// Small building blocks shared by the order and kitchen screens.
import { useCallback, useState } from 'react'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { ErrorLine, inputClass } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { names, type Dish, type ItemStatus, type SoldOutTarget } from './api.ts'
import { SOUNDS, type Sound } from './sound.ts'
import { useLive } from './useLive.ts'

export function ConnectionBar({ offline }: { offline: boolean }) {
  const { t } = useLanguage()
  if (!offline) return null
  return <p role="alert" className="sticky top-0 z-10 mb-3 rounded-lg bg-red-700 p-3 text-center font-semibold text-white">{t('notConnected')}</p>
}

const statusStyle: Record<ItemStatus, string> = {
  waiting_payment: 'bg-slate-100 text-slate-700', sent: 'bg-sky-100 text-sky-900', preparing: 'bg-amber-100 text-amber-900',
  ready: 'bg-emerald-600 text-white', served: 'bg-slate-100 text-slate-600', cancelled: 'bg-red-100 text-red-800',
}
export function StatusBadge({ status, atCounter = false }: { status: ItemStatus; atCounter?: boolean }) {
  const { t } = useLanguage()
  return <span className={`inline-block rounded-full px-2.5 py-0.5 text-xs font-semibold ${statusStyle[status]}`}>{atCounter && status === 'served' ? t('collected') : t(`item_${status}`)}</span>
}

export function SoundPicker({ sound, silenced, onChange }: { sound: Sound; silenced: boolean; onChange: (s: Sound) => void }) {
  const { t } = useLanguage()
  return (
    <div className="flex flex-wrap items-center gap-2 text-sm">
      <label className="flex items-center gap-2">{t('sound')}
        <select className="rounded-lg border border-slate-300 bg-white px-2 py-1.5" value={sound} onChange={(e) => onChange(e.target.value as Sound)}>
          {SOUNDS.map((s) => <option key={s} value={s}>{t(`sound_${s}`)}</option>)}
        </select>
      </label>
      {silenced && <span className="font-medium text-amber-800">{t('tapForSound')}</span>}
    </div>
  )
}

// Dishes and options with a sold-out switch each. "load" and "onSet" come
// from the signed-in screen or from the paired tablet.
export function SoldOutList({ load, onSet, canEdit }: {
  load: () => Promise<Dish[]>; onSet: (x: SoldOutTarget, soldOut: boolean) => Promise<void>; canEdit: boolean
}) {
  const { t, language } = useLanguage()
  const { data, offline, error: loadError, refresh } = useLive(load)
  const [search, setSearch] = useState('')
  const { error, busy, run } = useAction()
  const toggle = useCallback((x: SoldOutTarget, soldOut: boolean) => run(async () => { await onSet(x, soldOut); await refresh() }), [run, onSet, refresh])
  if (!data) return loadError ? <Message kind="error">{t('somethingWentWrong')}</Message> : <><ConnectionBar offline={offline} /><p className="text-slate-500">{t('loading')}</p></>
  const wanted = search.trim().toLowerCase()
  const has = (d: { name_en: string | null; name_ar: string | null }) => `${d.name_en ?? ''} ${d.name_ar ?? ''}`.toLowerCase().includes(wanted)
  const list = data.filter((d) => has(d) || d.options.some(has))
  const button = (name: string, soldOut: boolean, x: SoldOutTarget) => (
    <button type="button" disabled={!canEdit || busy} aria-pressed={soldOut} aria-label={`${name}: ${t('soldOut')}`} onClick={() => toggle(x, !soldOut)}
      className={`min-h-10 shrink-0 rounded-lg px-3 text-sm font-semibold ring-1 ${soldOut ? 'bg-red-700 text-white ring-red-700' : 'bg-white text-slate-700 ring-slate-300'} disabled:opacity-60`}>
      {soldOut ? t('soldOut') : t('available')}
    </button>
  )
  return (
    <div>
      <ConnectionBar offline={offline} />
      <p className="mb-3 text-sm text-slate-600">{t('soldOutHelp')}</p>
      <input type="search" aria-label={t('searchDishes')} placeholder={t('searchDishes')} className={`${inputClass} mb-3`} value={search} onChange={(e) => setSearch(e.target.value)} />
      <ErrorLine error={error} />
      {list.length === 0 && <p className="text-slate-500">{t('noDishesFound')}</p>}
      <ul className="flex flex-col gap-2">
        {list.map((d) => {
          const name = pickName(names(d), language)
          return (
            <li key={d.product_id} className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
              <div className="flex items-center justify-between gap-3">
                <span className="font-medium">{name}</span>
                {button(name, d.sold_out, { productId: d.product_id })}
              </div>
              {d.options.length > 0 && (
                <details className="mt-1" open={d.options.some((o) => o.sold_out) || undefined}>
                  <summary className="cursor-pointer text-sm text-emerald-700">{t('optionsN').replace('{n}', String(d.options.length))}</summary>
                  <ul className="mt-2 flex flex-col gap-2 ps-3">
                    {d.options.map((o) => {
                      const oName = pickName(names(o), language)
                      return <li key={o.option_id} className="flex items-center justify-between gap-3 text-sm"><span>{oName}</span>{button(oName, o.sold_out, { optionId: o.option_id })}</li>
                    })}
                  </ul>
                </details>
              )}
            </li>
          )
        })}
      </ul>
    </div>
  )
}
