// "Counters" in Branch setup: add a counter, print its QR card, close it for
// a while, or choose how guests are told that their food is ready.
import { useCallback, useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import type { Brand } from '../org/api.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import { Check, ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { addCounter, archiveSetupRow, loadCounterCodes, loadCounters, replaceCounterCode, updateCounter, type At, type Counter } from '../setup/api.ts'
import { QrCards } from './QrCards.tsx'

export function SetupCounters({ supabase, at, brand, canEdit }: { supabase: SupabaseClient; at: At; brand: Brand | undefined; canEdit: boolean }) {
  const { t } = useLanguage()
  const { branchId } = at
  const [data, setData] = useState<{ counters: Counter[]; codes: Map<string, string> } | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const [adding, setAdding] = useState(false)
  const [printing, setPrinting] = useState<Counter | null>(null)
  const reload = useCallback(() => setVersion((v) => v + 1), [])

  useEffect(() => {
    let cancelled = false
    Promise.all([loadCounters(supabase, branchId), canEdit ? loadCounterCodes(supabase, branchId) : new Map<string, string>()])
      .then(([counters, codes]) => { if (!cancelled) { setData({ counters, codes }); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, branchId, canEdit, version])

  if (failed) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!data) return <p className="text-slate-500">{t('loading')}</p>
  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('countersHelp')}</p>
      {canEdit && !adding && <button type="button" className={`${greenButton} mb-3`} onClick={() => setAdding(true)}>+ {t('addCounter')}</button>}
      {adding && <CounterForm onCancel={() => setAdding(false)} onSave={async (name) => { await addCounter(supabase, at, name); setAdding(false); reload() }} />}
      {data.counters.length === 0 && !adding && <Message kind="info">{t('noCountersYet')}</Message>}
      <ul className="flex flex-col gap-3">
        {data.counters.map((c) => <CounterRow key={c.id} supabase={supabase} counter={c} canEdit={canEdit} onChanged={reload} onPrint={() => setPrinting(c)} />)}
      </ul>
      {printing && <QrCards tables={[printing]} codes={data.codes} brand={brand} onClose={() => setPrinting(null)} />}
    </div>
  )
}

function CounterForm({ initial = '', onSave, onCancel }: { initial?: string; onSave: (name: string) => Promise<void>; onCancel: () => void }) {
  const { t } = useLanguage()
  const [name, setName] = useState(initial)
  const { error, setError, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    const clean = name.trim()
    if (!clean || clean.length > 20) return setError('counterNameInvalid')
    run(() => onSave(clean))
  }
  return (
    <form onSubmit={submit} className="my-3 rounded-xl bg-slate-50 p-4">
      <ErrorLine error={error} />
      <Field label={t('counterName')} maxLength={20} value={name} onChange={(e) => setName(e.target.value)} />
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}

function CounterRow({ supabase, counter, canEdit, onChanged, onPrint }: {
  supabase: SupabaseClient; counter: Counter; canEdit: boolean; onChanged: () => void; onPrint: () => void
}) {
  const { t } = useLanguage()
  const [editing, setEditing] = useState(false)
  const [replaced, setReplaced] = useState(false)
  const { error, busy, run } = useAction()
  const ask = (key: 'confirmArchiveCounter' | 'confirmReplaceCounterQr') => window.confirm(t(key).replace('{name}', counter.name))
  return (
    <li className={`rounded-lg p-3 ring-1 ring-slate-200 ${counter.is_in_use ? 'bg-white' : 'bg-slate-50'}`}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="font-medium"><bdi>{counter.name}</bdi>{!counter.is_in_use && <span className="ms-2 rounded-full bg-amber-100 px-2 py-0.5 text-xs text-amber-900">{t('outOfUse')}</span>}</p>
        {canEdit && !editing && (
          <div className="flex flex-wrap items-center gap-2">
            <Check label={t('inUse')} disabled={busy} checked={counter.is_in_use}
              onChange={(on) => run(async () => { await updateCounter(supabase, counter.id, { is_in_use: on }); onChanged() })} />
            <button type="button" className={greyButton} onClick={onPrint}>{t('printCard')}</button>
            <button type="button" className={greyButton} onClick={() => setEditing(true)}>{t('edit')}</button>
          </div>
        )}
      </div>
      <div className="mt-2">
        <Check label={t('announceEach')} disabled={busy || !canEdit} checked={counter.announce_each_item}
          onChange={(on) => run(async () => { await updateCounter(supabase, counter.id, { announce_each_item: on }); onChanged() })} />
      </div>
      <ErrorLine error={error} />
      {replaced && !editing && <div className="mt-2"><Message kind="success">{t('qrReplaced')}</Message></div>}
      {editing && (
        <>
          <CounterForm initial={counter.name} onCancel={() => setEditing(false)}
            onSave={async (name) => { await updateCounter(supabase, counter.id, { name }); setEditing(false); onChanged() }} />
          <div className="flex flex-wrap gap-2">
            <button type="button" disabled={busy} className={greyButton} onClick={() => {
              if (ask('confirmReplaceCounterQr')) run(async () => { await replaceCounterCode(supabase, counter.id); setEditing(false); setReplaced(true); onChanged() })
            }}>{t('replaceQr')}</button>
            <button type="button" disabled={busy} className={redButton} onClick={() => {
              if (ask('confirmArchiveCounter')) run(async () => { await archiveSetupRow(supabase, 'pager_counters', counter.id); onChanged() })
            }}>{t('archive')}</button>
          </div>
        </>
      )}
    </li>
  )
}
