// Kitchen stations of one branch, and which station prepares what.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import type { Branch } from '../org/api.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { ErrorLine, inputClass } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import {
  archiveSetupRow, copyStations, loadStations, makeMainStation, names, saveStation, setRoute,
  type At, type Station, type Stations,
} from '../setup/api.ts'
import { NameForm } from '../setup/NameForm.tsx'
import { SetupScreens } from './SetupScreens.tsx'

export function SetupStations({ supabase, at, sisters, canEdit, canPairScreens }: {
  supabase: SupabaseClient; at: At; sisters: Branch[]; canEdit: boolean; canPairScreens: boolean
}) {
  const { t, language } = useLanguage()
  const { customerId, brandId, branchId } = at
  const [data, setData] = useState<Stations | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const [adding, setAdding] = useState(false)
  const [copyFrom, setCopyFrom] = useState('')
  const { error, busy, run } = useAction()
  const reload = useCallback(() => setVersion((v) => v + 1), [])

  useEffect(() => {
    let cancelled = false
    loadStations(supabase, { customerId, brandId, branchId })
      .then((d) => { if (!cancelled) { setData(d); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, customerId, brandId, branchId, version])

  if (failed) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!data) return <p className="text-slate-500">{t('loading')}</p>
  // Copying is only offered to a branch nobody has set up yet.
  const untouched = data.stations.length === 1 && data.routes.length === 0
  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('stationsHelp')}</p>
      {canEdit && !adding && <button type="button" className={`${greenButton} mb-3`} onClick={() => setAdding(true)}>+ {t('addStation')}</button>}
      {adding && <NameForm onCancel={() => setAdding(false)}
        onSave={async (v) => { await saveStation(supabase, at, null, v, data.stations.length); setAdding(false); reload() }} />}
      <ul className="mb-4 flex flex-col gap-2">
        {data.stations.map((s) => <StationRow key={s.id} supabase={supabase} at={at} station={s} canEdit={canEdit} onChanged={reload} />)}
      </ul>
      {canEdit && untouched && sisters.length > 0 && (
        <div className="mb-4 rounded-xl bg-slate-50 p-4">
          <label className="block text-sm font-medium text-slate-700">{t('copyFromBranch')}
            <select className={`${inputClass} mt-1`} value={copyFrom} onChange={(e) => setCopyFrom(e.target.value)}>
              <option value="">{t('chooseOne')}</option>
              {sisters.map((b) => <option key={b.id} value={b.id}>{pickName({ en: b.name_en, ar: b.name_ar }, language)}</option>)}
            </select>
          </label>
          <button type="button" className={`${greenButton} mt-2`} disabled={busy || !copyFrom}
            onClick={() => run(async () => { await copyStations(supabase, copyFrom, branchId); reload() })}>{t('copy')}</button>
          <ErrorLine error={error} />
        </div>
      )}
      <h3 className="mb-1 text-lg font-semibold">{t('whereDishesGo')}</h3>
      <p className="mb-3 text-sm text-slate-600">{t('routesHelp')}</p>
      {data.categories.length === 0
        ? <Message kind="info">{t('noCategoriesYet')}</Message>
        : (
          <ul className="flex flex-col gap-2">
            {data.categories.map((c) => <CategoryRow key={c.id} supabase={supabase} at={at} data={data} category={c} canEdit={canEdit} onChanged={reload} />)}
          </ul>
        )}
      <SetupScreens supabase={supabase} branchId={branchId} stations={data.stations} canEdit={canPairScreens} />
    </div>
  )
}

function StationRow({ supabase, at, station, canEdit, onChanged }: { supabase: SupabaseClient; at: At; station: Station; canEdit: boolean; onChanged: () => void }) {
  const { t, language } = useLanguage()
  const [editing, setEditing] = useState(false)
  const { error, busy, run } = useAction()
  return (
    <li className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="font-medium">
          {pickName(names(station), language)}{' '}
          {station.is_main && <span className="ms-2 rounded-full bg-emerald-100 px-2 py-0.5 text-xs text-emerald-900">{t('mainStation')}</span>}
        </p>
        {canEdit && !editing && (
          <div className="flex flex-wrap gap-2">
            {!station.is_main && <button type="button" disabled={busy} className={greyButton} onClick={() => run(async () => { await makeMainStation(supabase, station.id); onChanged() })}>{t('makeMain')}</button>}
            <button type="button" className={greyButton} onClick={() => setEditing(true)}>{t('edit')}</button>
            {!station.is_main && <button type="button" disabled={busy} className={redButton} onClick={() => {
              if (window.confirm(t('confirmArchiveStation'))) run(async () => { await archiveSetupRow(supabase, 'kitchen_stations', station.id); onChanged() })
            }}>{t('archive')}</button>}
          </div>
        )}
      </div>
      <ErrorLine error={error} />
      {editing && <NameForm initial={station} onCancel={() => setEditing(false)}
        onSave={async (v) => { await saveStation(supabase, at, station.id, v, 0); setEditing(false); onChanged() }} />}
    </li>
  )
}

function CategoryRow({ supabase, at, data, category, canEdit, onChanged }: {
  supabase: SupabaseClient; at: At; data: Stations; category: Stations['categories'][number]; canEdit: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [open, setOpen] = useState(false)
  const { error, busy, run } = useAction()
  const stationName = (id: string) => pickName(names(data.stations.find((s) => s.id === id) ?? { name_en: '?', name_ar: '?' }), language)
  const mainId = data.stations.find((s) => s.is_main)?.id ?? ''
  const rule = data.routes.find((r) => r.category_id === category.id)
  const products = data.products.filter((p) => p.category_id === category.id)
  const ruleOf = (productId: string) => data.routes.find((r) => r.product_id === productId)
  const exceptions = products.filter((p) => ruleOf(p.id)).length
  const label = pickName(names(category), language)
  const picker = (name: string, value: string, fallback: string, onPick: (id: string) => Promise<void>) => (
    <select aria-label={name} className={`${inputClass} sm:w-64`} disabled={!canEdit || busy} value={value}
      onChange={(e) => { const id = e.target.value; run(async () => { await onPick(id); onChanged() }) }}>
      <option value="">{fallback}</option>
      {data.stations.map((s) => <option key={s.id} value={s.id}>{pickName(names(s), language)}</option>)}
    </select>
  )
  return (
    <li className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <p className="font-medium">{label}</p>
          {products.length > 0 && (
            <button type="button" aria-expanded={open} className="text-sm font-medium text-emerald-700 hover:underline" onClick={() => setOpen(!open)}>
              {t('showDishes')} ({products.length}){exceptions > 0 && ` · ${t('exceptionsN').replace('{n}', String(exceptions))}`}
            </button>
          )}
        </div>
        {picker(label, rule?.station_id ?? '', t('followsMain').replace('{name}', stationName(mainId)),
          (id) => setRoute(supabase, at, { categoryId: category.id }, rule, id))}
      </div>
      <ErrorLine error={error} />
      {open && (
        <ul className="mt-3 flex flex-col gap-2 border-t border-slate-100 pt-3">
          {products.map((p) => {
            const own = ruleOf(p.id)
            const name = pickName(names(p), language)
            return (
              <li key={p.id} className="flex flex-wrap items-center justify-between gap-2 ps-3 text-sm">
                <span>{name}</span>
                {picker(name, own?.station_id ?? '', t('followsCategory').replace('{name}', stationName(rule?.station_id ?? mainId)),
                  (id) => setRoute(supabase, at, { productId: p.id }, own, id))}
              </li>
            )
          })}
        </ul>
      )}
    </li>
  )
}
