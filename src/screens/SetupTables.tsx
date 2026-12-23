// Areas and tables of one branch, and printing their QR cards.
import { useCallback, useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import type { Brand } from '../org/api.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { Check, ErrorLine, Select } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import {
  addTables, archiveSetupRow, loadQrCodes, loadTables, names, replaceQrCode, saveArea, tablesProblem, updateTable,
  type Area, type At, type Table,
} from '../setup/api.ts'
import { NameForm } from '../setup/NameForm.tsx'
import { QrCards } from './QrCards.tsx'

type Data = { areas: Area[]; tables: Table[]; codes: Map<string, string> }

export function SetupTables({ supabase, at, brand, canEdit, onChanged }: {
  supabase: SupabaseClient; at: At; brand: Brand | undefined; canEdit: boolean; onChanged: () => void
}) {
  const { t } = useLanguage()
  const { branchId } = at
  const [data, setData] = useState<Data | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const [adding, setAdding] = useState(false)
  const [printing, setPrinting] = useState<Table[] | null>(null)
  const reload = useCallback(() => { setVersion((v) => v + 1); onChanged() }, [onChanged])

  useEffect(() => {
    let cancelled = false
    Promise.all([loadTables(supabase, branchId), canEdit ? loadQrCodes(supabase, branchId) : new Map<string, string>()])
      .then(([x, codes]) => { if (!cancelled) { setData({ ...x, codes }); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, branchId, canEdit, version])

  if (failed) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!data) return <p className="text-slate-500">{t('loading')}</p>
  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('tablesHelp')}</p>
      {canEdit && (
        <div className="mb-3 flex flex-wrap gap-2">
          <button type="button" className={greenButton} onClick={() => setAdding(true)}>+ {t('addArea')}</button>
          {data.tables.length > 0 && <button type="button" className={greyButton} onClick={() => setPrinting(data.areas.flatMap((a) => data.tables.filter((x) => x.area_id === a.id)))}>{t('printAll')}</button>}
        </div>
      )}
      {adding && <NameForm onCancel={() => setAdding(false)}
        onSave={async (v) => { await saveArea(supabase, at, null, v, data.areas.length); setAdding(false); reload() }} />}
      {data.areas.length === 0 && !adding && <Message kind="info">{t('noAreas')}</Message>}
      <ul className="flex flex-col gap-4">
        {data.areas.map((a) => (
          <AreaCard key={a.id} supabase={supabase} at={at} area={a} areas={data.areas} tables={data.tables.filter((x) => x.area_id === a.id)}
            canEdit={canEdit} onChanged={reload} onPrint={setPrinting} />
        ))}
      </ul>
      {printing && <QrCards tables={printing} codes={data.codes} brand={brand} onClose={() => setPrinting(null)} />}
    </div>
  )
}

function AreaCard({ supabase, at, area, areas, tables, canEdit, onChanged, onPrint }: {
  supabase: SupabaseClient; at: At; area: Area; areas: Area[]; tables: Table[]; canEdit: boolean
  onChanged: () => void; onPrint: (tables: Table[]) => void
}) {
  const { t, language } = useLanguage()
  const [mode, setMode] = useState<'view' | 'rename' | 'addTables'>('view')
  const { error, busy, run } = useAction()
  return (
    <li className="rounded-xl p-4 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="text-lg font-semibold">{pickName(names(area), language)}</h3>
        {canEdit && mode === 'view' && (
          <div className="flex flex-wrap gap-2">
            <button type="button" className={greenButton} onClick={() => setMode('addTables')}>+ {t('addTables')}</button>
            {tables.length > 0 && <button type="button" className={greyButton} onClick={() => onPrint(tables)}>{t('printArea')}</button>}
            <button type="button" className={greyButton} onClick={() => setMode('rename')}>{t('edit')}</button>
            <button type="button" disabled={busy} className={redButton} onClick={() => {
              if (window.confirm(t('confirmArchiveArea'))) run(async () => { await archiveSetupRow(supabase, 'dining_areas', area.id); onChanged() })
            }}>{t('archive')}</button>
          </div>
        )}
      </div>
      <ErrorLine error={error} />
      {mode === 'rename' && <NameForm initial={area} onCancel={() => setMode('view')}
        onSave={async (v) => { await saveArea(supabase, at, area.id, v, 0); setMode('view'); onChanged() }} />}
      {mode === 'addTables' && <AddTables supabase={supabase} at={at} areaId={area.id} onCancel={() => setMode('view')} onDone={() => { setMode('view'); onChanged() }} />}
      {tables.length === 0
        ? <p className="mt-2 text-sm text-slate-500">{t('noTablesInArea')}</p>
        : (
          <ul className="mt-3 flex flex-col gap-2">
            {tables.map((x) => <TableRow key={x.id} supabase={supabase} table={x} areas={areas} canEdit={canEdit} onChanged={onChanged} onPrint={() => onPrint([x])} />)}
          </ul>
        )}
    </li>
  )
}

function AddTables({ supabase, at, areaId, onDone, onCancel }: { supabase: SupabaseClient; at: At; areaId: string; onDone: () => void; onCancel: () => void }) {
  const { t } = useLanguage()
  const [prefix, setPrefix] = useState('')
  const [from, setFrom] = useState('1')
  const [to, setTo] = useState('10')
  const [seats, setSeats] = useState('4')
  const { error, setError, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    const number = (s: string) => (s.trim() ? Number(s) : NaN)
    const v = { areaId, prefix, from: number(from), to: number(to), seats: number(seats) }
    const problem = tablesProblem(v)
    if (problem) return setError(problem)
    run(async () => { await addTables(supabase, at, v); onDone() })
  }
  return (
    <form onSubmit={submit} className="my-3 rounded-xl bg-slate-50 p-4">
      <p className="mb-3 text-sm text-slate-600">{t('addTablesHelp')}</p>
      <ErrorLine error={error} />
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('tablePrefix')} dir="ltr" maxLength={15} value={prefix} onChange={(e) => setPrefix(e.target.value)} />
        <Field label={t('seatsEach')} dir="ltr" type="number" min={1} max={100} value={seats} onChange={(e) => setSeats(e.target.value)} />
        <Field label={t('fromNumber')} dir="ltr" type="number" min={0} value={from} onChange={(e) => setFrom(e.target.value)} />
        <Field label={t('toNumber')} dir="ltr" type="number" min={0} value={to} onChange={(e) => setTo(e.target.value)} />
      </div>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('addTables')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}

function TableRow({ supabase, table, areas, canEdit, onChanged, onPrint }: {
  supabase: SupabaseClient; table: Table; areas: Area[]; canEdit: boolean; onChanged: () => void; onPrint: () => void
}) {
  const { t, language } = useLanguage()
  const [editing, setEditing] = useState(false)
  const [name, setName] = useState(table.name)
  const [seats, setSeats] = useState(String(table.seats))
  const [areaId, setAreaId] = useState(table.area_id)
  const [replaced, setReplaced] = useState(false)
  const { error, setError, busy, run } = useAction()
  const withName = (key: 'confirmArchiveTable' | 'confirmReplaceQr' | 'tableN') => t(key).replace('{name}', table.name)

  function submit(e: FormEvent) {
    e.preventDefault()
    if (!name.trim() || name.trim().length > 20) return setError('tableNameInvalid')
    const n = Number(seats)
    if (!Number.isInteger(n) || n < 1 || n > 100) return setError('seatsInvalid')
    run(async () => { await updateTable(supabase, table.id, { name: name.trim(), seats: n, area_id: areaId }); setEditing(false); onChanged() })
  }
  return (
    <li className={`rounded-lg p-3 ring-1 ring-slate-200 ${table.is_in_use ? 'bg-white' : 'bg-slate-50'}`}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p>
          <span className="font-medium">{withName('tableN')}</span>{' '}
          <span className="ms-2 text-sm text-slate-500">{t('seatsN').replace('{n}', String(table.seats))}</span>{' '}
          {!table.is_in_use && <span className="ms-2 rounded-full bg-amber-100 px-2 py-0.5 text-xs text-amber-900">{t('outOfUse')}</span>}
        </p>
        {canEdit && !editing && (
          <div className="flex flex-wrap items-center gap-2">
            <Check label={t('inUse')} disabled={busy} checked={table.is_in_use}
              onChange={(on) => run(async () => { await updateTable(supabase, table.id, { is_in_use: on }); onChanged() })} />
            <button type="button" className={greyButton} onClick={onPrint}>{t('printCard')}</button>
            <button type="button" className={greyButton} onClick={() => setEditing(true)}>{t('edit')}</button>
          </div>
        )}
      </div>
      {!editing && <ErrorLine error={error} />}
      {replaced && !editing && <div className="mt-2"><Message kind="success">{t('qrReplaced')}</Message></div>}
      {editing && (
        <form onSubmit={submit} className="mt-3 rounded-xl bg-slate-50 p-4">
          <ErrorLine error={error} />
          <div className="grid gap-x-4 sm:grid-cols-3">
            <Field label={t('tableName')} dir="ltr" maxLength={20} value={name} onChange={(e) => setName(e.target.value)} />
            <Field label={t('seats')} dir="ltr" type="number" min={1} max={100} value={seats} onChange={(e) => setSeats(e.target.value)} />
            <Select label={t('area')} value={areaId} onChange={(e) => setAreaId(e.target.value)}>
              {areas.map((a) => <option key={a.id} value={a.id}>{pickName(names(a), language)}</option>)}
            </Select>
          </div>
          <div className="mb-4 flex flex-wrap gap-2">
            <button type="button" disabled={busy} className={greyButton} onClick={() => {
              if (window.confirm(withName('confirmReplaceQr'))) run(async () => { await replaceQrCode(supabase, table.id); setEditing(false); setReplaced(true); onChanged() })
            }}>{t('replaceQr')}</button>
            <button type="button" disabled={busy} className={redButton} onClick={() => {
              if (window.confirm(withName('confirmArchiveTable'))) run(async () => { await archiveSetupRow(supabase, 'dining_tables', table.id); onChanged() })
            }}>{t('archive')}</button>
          </div>
          <div className="flex gap-3">
            <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
            <Button type="button" variant="secondary" onClick={() => setEditing(false)}>{t('cancel')}</Button>
          </div>
        </form>
      )}
    </li>
  )
}
