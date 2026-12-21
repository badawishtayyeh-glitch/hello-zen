// Menus of a brand: which products, on which days and hours. A menu is a
// draft until someone presses Publish; publishing freezes a numbered copy
// and sends it to the chosen branches. Left-out branches keep what they had.
import { useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import type { Branch, Org } from '../org/api.ts'
import {
  archiveRow, loadCatalogue, loadMenus, menuProblem, names, publishMenu, saveMenu,
  type Catalogue, type Menu, type MenuInput, type Menus, type Place,
} from '../menu/api.ts'
import { BrandPicker, Check, ErrorLine, TextArea } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'

type Props = { supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean }

const DAYS = [1, 2, 3, 4, 5, 6, 7] as const

export function MenuMenus({ supabase, customerId, org, perms, readOnly }: Props) {
  const { t } = useLanguage()
  const [brandId, setBrandId] = useState(org.brands[0]?.id ?? '')
  const [data, setData] = useState<{ menus: Menus; catalogue: Catalogue } | null>(null)
  const [failed, setFailed] = useState(false)
  const [adding, setAdding] = useState(false)
  const [version, setVersion] = useState(0)
  const reload = () => setVersion((v) => v + 1)
  const canEdit = !readOnly && perms.has('catalogue.manage')
  const canPublish = !readOnly && perms.has('menu.publish')
  const at: Place = { customerId, brandId }
  const branches = org.branches.filter((b) => b.brand_id === brandId)

  useEffect(() => {
    if (!brandId) return
    let cancelled = false
    Promise.all([loadMenus(supabase, brandId), loadCatalogue(supabase, brandId)])
      .then(([menus, catalogue]) => { if (!cancelled) { setData({ menus, catalogue }); setFailed(false) } })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, brandId, version])

  if (!org.brands.length) return <Message kind="info">{t('noBrands')}</Message>
  return (
    <div>
      <BrandPicker brands={org.brands} value={brandId} onChange={(id) => { setData(null); setBrandId(id) }} />
      <p className="mb-4 text-sm text-slate-600">{t('menusHelp')}</p>
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!data && !failed && <p className="text-slate-500">{t('loading')}</p>}
      {data && (
        <>
          {canEdit && (adding
            ? <MenuForm catalogue={data.catalogue} menu={null} selected={[]} onCancel={() => setAdding(false)}
                onSave={async (v) => { await saveMenu(supabase, at, null, v, data.menus.items); setAdding(false); reload() }} />
            : <div className="mb-4"><Button type="button" onClick={() => setAdding(true)}>+ {t('addMenu')}</Button></div>)}
          {data.menus.menus.length === 0
            ? <Message kind="info">{t('noMenus')}</Message>
            : (
              <ul className="flex flex-col gap-3">
                {data.menus.menus.map((m) => (
                  <MenuCard key={m.id} supabase={supabase} at={at} menu={m} data={data} branches={branches}
                    canEdit={canEdit} canPublish={canPublish} onChanged={reload} />
                ))}
              </ul>
            )}
        </>
      )}
    </div>
  )
}

function daysText(days: number[], t: (k: TranslationKey) => string, sep: string) {
  if (days.length === 7) return t('everyDay')
  return [...days].sort().map((d) => t(`day${d}` as TranslationKey)).join(sep)
}
const hhmm = (s: string | null) => (s ?? '').slice(0, 5)

function MenuCard({ supabase, at, menu, data, branches, canEdit, canPublish, onChanged }: {
  supabase: SupabaseClient; at: Place; menu: Menu; data: { menus: Menus; catalogue: Catalogue }; branches: Branch[]
  canEdit: boolean; canPublish: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [mode, setMode] = useState<'view' | 'edit' | 'publish' | 'history'>('view')
  const { error, run } = useAction()
  const items = data.menus.items.filter((i) => i.menu_id === menu.id)
  const versions = data.menus.versions.filter((v) => v.menu_id === menu.id)
  const latest = versions[0]
  const live = data.menus.branchMenus.filter((b) => b.menu_id === menu.id)
  const versionNo = (id: string) => versions.find((v) => v.id === id)?.version_no
  const branchName = (b: Branch) => pickName({ en: b.name_en, ar: b.name_ar }, language)

  function archive() {
    if (!window.confirm(t('confirmArchiveMenu'))) return
    run(async () => { await archiveRow(supabase, 'menus', menu.id); onChanged() })
  }

  return (
    <li className="rounded-xl p-4 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <h3 className="text-lg font-semibold">{pickName(names(menu), language)}</h3>
          <p className="text-sm text-slate-500">
            {daysText(menu.active_days, t, language === 'ar' ? '، ' : ', ')} · {menu.starts_at ? <span dir="ltr">{hhmm(menu.starts_at)}–{hhmm(menu.ends_at)}</span> : t('allDay')}
            {' · '}{t('productsCount').replace('{n}', String(items.length))}
          </p>
          <p className="mt-1 text-sm">
            {latest
              ? <span className="text-emerald-700">{t('publishedVersion').replace('{n}', String(latest.version_no)).replace('{date}', new Date(latest.published_at).toLocaleString(language === 'ar' ? 'ar-JO' : 'en-GB', { dateStyle: 'medium', timeStyle: 'short' }))}</span>
              : <span className="rounded-full bg-amber-50 px-2 py-0.5 text-xs text-amber-800">{t('draftNotPublished')}</span>}
          </p>
        </div>
        {mode === 'view' && (
          <div className="flex flex-wrap gap-2">
            {canPublish && <button type="button" className={greenButton} onClick={() => setMode('publish')}>{t('publish')}</button>}
            {canEdit && <button type="button" className={greyButton} onClick={() => setMode('edit')}>{t('edit')}</button>}
            {versions.length > 0 && <button type="button" className={greyButton} onClick={() => setMode('history')}>{t('versions')}</button>}
            {canEdit && <button type="button" className={redButton} onClick={archive}>{t('archive')}</button>}
          </div>
        )}
      </div>
      <ErrorLine error={error} />

      {branches.length > 0 && (
        <ul className="mt-3 flex flex-wrap gap-2">
          {branches.map((b) => {
            const bm = live.find((x) => x.branch_id === b.id)
            const n = bm ? versionNo(bm.menu_version_id) : undefined
            const behind = n !== undefined && latest && n < latest.version_no
            return (
              <li key={b.id} className={`rounded-full px-3 py-1 text-xs ring-1 ${!bm ? 'text-slate-500 ring-slate-200' : behind ? 'bg-amber-50 text-amber-800 ring-amber-200' : 'bg-emerald-50 text-emerald-800 ring-emerald-200'}`}>
                {branchName(b)}: {bm ? t('versionShort').replace('{n}', String(n)) : t('notOnBranch')}
              </li>
            )
          })}
        </ul>
      )}

      {mode === 'edit' && (
        <MenuForm catalogue={data.catalogue} menu={menu} selected={items.map((i) => i.product_id)} onCancel={() => setMode('view')}
          onSave={async (v) => { await saveMenu(supabase, at, menu.id, v, data.menus.items); setMode('view'); onChanged() }} />
      )}
      {mode === 'publish' && (
        <PublishForm supabase={supabase} menu={menu} branches={branches} itemCount={items.length}
          onCancel={() => setMode('view')} onDone={() => { setMode('view'); onChanged() }} />
      )}
      {mode === 'history' && (
        <div className="mt-3 rounded-xl bg-slate-50 p-4">
          <h4 className="mb-2 font-semibold">{t('versions')}</h4>
          <ul className="flex flex-col gap-2 text-sm">
            {versions.map((v) => (
              <li key={v.id} className="rounded-lg bg-white p-2 ring-1 ring-slate-200">
                <p className="font-medium">
                  {t('versionShort').replace('{n}', String(v.version_no))} · {new Date(v.published_at).toLocaleString(language === 'ar' ? 'ar-JO' : 'en-GB', { dateStyle: 'medium', timeStyle: 'short' })}
                </p>
                <p className="text-slate-500">
                  {t('productsCount').replace('{n}', String(v.product_count))}
                  {v.excluded_branch_ids.length > 0 && ` · ${t('leftOutCount').replace('{n}', String(v.excluded_branch_ids.length))}`}
                </p>
                {v.note && <p className="text-slate-700">{v.note}</p>}
              </li>
            ))}
          </ul>
          <div className="mt-3"><Button type="button" variant="secondary" onClick={() => setMode('view')}>{t('close')}</Button></div>
        </div>
      )}
    </li>
  )
}

function MenuForm({ catalogue, menu, selected, onSave, onCancel }: {
  catalogue: Catalogue; menu: Menu | null; selected: string[]; onSave: (v: MenuInput) => Promise<void>; onCancel: () => void
}) {
  const { t, language } = useLanguage()
  const [v, setV] = useState<MenuInput>(() => ({
    nameEn: menu?.name_en ?? '', nameAr: menu?.name_ar ?? '', descriptionEn: menu?.description_en ?? '', descriptionAr: menu?.description_ar ?? '',
    activeDays: menu?.active_days ?? [...DAYS], allDay: !menu?.starts_at, startsAt: hhmm(menu?.starts_at ?? '') || '07:00',
    endsAt: hhmm(menu?.ends_at ?? '') || '12:00', productIds: selected,
  }))
  const { error, setError, busy, run } = useAction()
  const toggle = <T,>(list: T[], x: T, on: boolean) => on ? [...list, x] : list.filter((y) => y !== x)

  function submit(e: FormEvent) {
    e.preventDefault()
    const problem = menuProblem(v)
    if (problem) return setError(problem)
    run(() => onSave(v))
  }

  return (
    <form onSubmit={submit} className="mb-4 mt-3 rounded-xl bg-slate-50 p-4">
      <ErrorLine error={error} />
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" value={v.nameEn} onChange={(e) => setV({ ...v, nameEn: e.target.value })} />
        <Field label={t('nameAr')} dir="rtl" value={v.nameAr} onChange={(e) => setV({ ...v, nameAr: e.target.value })} />
        <TextArea label={t('descriptionEn')} dir="ltr" value={v.descriptionEn} onChange={(e) => setV({ ...v, descriptionEn: e.target.value })} />
        <TextArea label={t('descriptionAr')} dir="rtl" value={v.descriptionAr} onChange={(e) => setV({ ...v, descriptionAr: e.target.value })} />
      </div>

      <fieldset className="mb-4">
        <legend className="mb-2 text-sm font-medium text-slate-700">{t('menuDays')}</legend>
        <div className="flex flex-wrap gap-3">
          {DAYS.map((d) => <Check key={d} label={t(`day${d}`)} checked={v.activeDays.includes(d)} onChange={(on) => setV({ ...v, activeDays: toggle(v.activeDays, d, on) })} />)}
        </div>
      </fieldset>

      <fieldset className="mb-4">
        <legend className="mb-2 text-sm font-medium text-slate-700">{t('menuHours')}</legend>
        <Check label={t('allDay')} checked={v.allDay} onChange={(on) => setV({ ...v, allDay: on })} />
        {!v.allDay && (
          <div className="mt-3 grid grid-cols-2 gap-x-4">
            <Field label={t('from')} type="time" dir="ltr" value={v.startsAt} onChange={(e) => setV({ ...v, startsAt: e.target.value })} />
            <Field label={t('until')} type="time" dir="ltr" value={v.endsAt} onChange={(e) => setV({ ...v, endsAt: e.target.value })} />
          </div>
        )}
        {!v.allDay && v.endsAt < v.startsAt && <p className="text-xs text-slate-500">{t('overnightHelp')}</p>}
      </fieldset>

      <fieldset className="mb-4">
        <legend className="mb-2 text-sm font-medium text-slate-700">{t('menuProducts')}</legend>
        {catalogue.products.length === 0 && <p className="text-sm text-slate-500">{t('noProductsInCatalogue')}</p>}
        {catalogue.categories.map((c) => {
          const list = catalogue.products.filter((p) => p.category_id === c.id)
          if (!list.length) return null
          const all = list.every((p) => v.productIds.includes(p.id))
          return (
            <div key={c.id} className="mb-3">
              <Check label={<span className="font-semibold">{pickName(names(c), language)}</span>} checked={all}
                onChange={(on) => setV({ ...v, productIds: on ? [...new Set([...v.productIds, ...list.map((p) => p.id)])] : v.productIds.filter((id) => !list.some((p) => p.id === id)) })} />
              <div className="ms-6 mt-1 grid grid-cols-2 gap-1">
                {list.map((p) => <Check key={p.id} label={pickName(names(p), language)} checked={v.productIds.includes(p.id)}
                  onChange={(on) => setV({ ...v, productIds: toggle(v.productIds, p.id, on) })} />)}
              </div>
            </div>
          )
        })}
      </fieldset>
      <p className="mb-3 text-xs text-slate-500">{t('draftHelp')}</p>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('saveDraft')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}

function PublishForm({ supabase, menu, branches, itemCount, onDone, onCancel }: {
  supabase: SupabaseClient; menu: Menu; branches: Branch[]; itemCount: number; onDone: () => void; onCancel: () => void
}) {
  const { t, language } = useLanguage()
  const [excluded, setExcluded] = useState<string[]>([])
  const [note, setNote] = useState('')
  const { error, setError, busy, run } = useAction()
  const count = branches.length - excluded.length

  function submit(e: FormEvent) {
    e.preventDefault()
    if (itemCount === 0) return setError('errNoProducts')
    if (note.length > 500) return setError('noteTooLong')
    run(async () => { await publishMenu(supabase, menu.id, excluded, note); onDone() })
  }

  return (
    <form onSubmit={submit} className="mt-3 rounded-xl bg-emerald-50/60 p-4 ring-1 ring-emerald-100">
      <h4 className="mb-1 font-semibold">{t('publishTitle').replace('{menu}', pickName(names(menu), language))}</h4>
      <p className="mb-3 text-sm text-slate-600">{t('publishHelp')}</p>
      <ErrorLine error={error} />
      {branches.length === 0
        ? <Message kind="info">{t('noBranches')}</Message>
        : (
          <fieldset className="mb-4">
            <legend className="mb-2 text-sm font-medium text-slate-700">{t('sendToBranches')}</legend>
            <div className="flex flex-col gap-2">
              {branches.map((b) => (
                <Check key={b.id} label={pickName({ en: b.name_en, ar: b.name_ar }, language)} checked={!excluded.includes(b.id)}
                  onChange={(on) => setExcluded(on ? excluded.filter((x) => x !== b.id) : [...excluded, b.id])} />
              ))}
            </div>
            {excluded.length > 0 && <p className="mt-2 text-xs text-slate-500">{t('leftOutHelp')}</p>}
          </fieldset>
        )}
      <TextArea label={t('publishNote')} value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} />
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('publishing')}>{t('publishToN').replace('{n}', String(count))}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}
