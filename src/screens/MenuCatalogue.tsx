// Catalogue of a brand: categories with their products, and option groups
// (like "Size" or "Extras") with their options. Changes here are drafts:
// branches see them only after a menu is published.
import { useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { Icon } from '../components/icons.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import type { Org } from '../org/api.ts'
import {
  DIETARY_TAGS, archiveRow, createCategory, createGroup, createOption, formatMoney, groupProblem, loadCatalogue,
  names, parseMoney, photoLinks, photoProblem, productProblem, saveProduct, updateCategory, updateGroup, updateOption,
  uploadPhoto, type Catalogue, type Category, type CategoryInput, type GroupInput, type Option, type OptionGroup,
  type OptionInput, type Place, type Product, type ProductInput,
} from '../menu/api.ts'
import { BrandPicker, Check, ErrorLine, Pills, Select, TextArea } from '../menu/ui.tsx'
import { menuErrorKey, useAction } from '../menu/useAction.ts'

type Props = { supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean; currency: string }

export function MenuCatalogue({ supabase, customerId, org, perms, readOnly, currency }: Props) {
  const { t } = useLanguage()
  const [brandId, setBrandId] = useState(org.brands[0]?.id ?? '')
  const [part, setPart] = useState<'products' | 'options'>('products')
  const [data, setData] = useState<Catalogue | null>(null)
  const [photos, setPhotos] = useState<Map<string, string>>(new Map())
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const reload = () => setVersion((v) => v + 1)
  const canEdit = !readOnly && perms.has('catalogue.manage')
  const at: Place = { customerId, brandId }

  useEffect(() => {
    if (!brandId) return
    let cancelled = false
    loadCatalogue(supabase, brandId)
      .then(async (c) => {
        const links = await photoLinks(supabase, c.products.map((p) => p.photo_path).filter((x): x is string => Boolean(x)))
        if (!cancelled) { setData(c); setPhotos(links); setFailed(false) }
      })
      .catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, brandId, version])

  if (!org.brands.length) return <Message kind="info">{t('noBrands')}</Message>
  return (
    <div>
      <BrandPicker brands={org.brands} value={brandId} onChange={(id) => { setData(null); setBrandId(id) }} />
      <Pills value={part} onChange={setPart} options={[['products', t('categoriesAndProducts')], ['options', t('optionGroups')]]} />
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!data && !failed && <p className="text-ink-500">{t('loading')}</p>}
      {data && part === 'products' && (
        <Products supabase={supabase} at={at} data={data} photos={photos} canEdit={canEdit} currency={currency} onChanged={reload} />
      )}
      {data && part === 'options' && (
        <Groups supabase={supabase} at={at} data={data} canEdit={canEdit} currency={currency} onChanged={reload} />
      )}
    </div>
  )
}

// ---------------------------------------------------------------------------
// Categories and products
// ---------------------------------------------------------------------------
function Products({ supabase, at, data, photos, canEdit, currency, onChanged }: {
  supabase: SupabaseClient; at: Place; data: Catalogue; photos: Map<string, string>; canEdit: boolean; currency: string; onChanged: () => void
}) {
  const { t } = useLanguage()
  const [adding, setAdding] = useState(false)
  return (
    <div>
      <p className="mb-4 text-sm text-ink-600">{t('catalogueHelp')}</p>
      {canEdit && (adding
        ? <CategoryForm initial={emptyCategory(data.categories.length)} onCancel={() => setAdding(false)}
            onSave={async (v) => { await createCategory(supabase, at, v); setAdding(false); onChanged() }} />
        : <div className="mb-4"><Button type="button" onClick={() => setAdding(true)}>+ {t('addCategory')}</Button></div>)}
      {data.categories.length === 0
        ? <Message kind="info">{t('noCategories')}</Message>
        : (
          <ul className="flex flex-col gap-3">
            {data.categories.map((c) => (
              <CategoryCard key={c.id} supabase={supabase} at={at} category={c} data={data} photos={photos}
                canEdit={canEdit} currency={currency} onChanged={onChanged} />
            ))}
          </ul>
        )}
    </div>
  )
}

const emptyCategory = (n: number): CategoryInput => ({ nameEn: '', nameAr: '', descriptionEn: '', descriptionAr: '', sortOrder: n })

function CategoryForm({ initial, onSave, onCancel }: { initial: CategoryInput; onSave: (v: CategoryInput) => Promise<void>; onCancel: () => void }) {
  const { t } = useLanguage()
  const [v, setV] = useState(initial)
  const { error, setError, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    if (!v.nameEn.trim() && !v.nameAr.trim()) return setError('nameRequired')
    run(() => onSave(v))
  }
  return (
    <form onSubmit={submit} className="mb-4 rounded-xl bg-ink-50 p-4">
      <ErrorLine error={error} />
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" value={v.nameEn} onChange={(e) => setV({ ...v, nameEn: e.target.value })} />
        <Field label={t('nameAr')} dir="rtl" value={v.nameAr} onChange={(e) => setV({ ...v, nameAr: e.target.value })} />
      </div>
      <FormButtons busy={busy} onCancel={onCancel} />
    </form>
  )
}

function FormButtons({ busy, onCancel }: { busy: boolean; onCancel: () => void }) {
  const { t } = useLanguage()
  return (
    <div className="flex gap-3">
      <Button type="submit" busy={busy} busyLabel={t('saving')}>{t('save')}</Button>
      <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
    </div>
  )
}

function CategoryCard({ supabase, at, category, data, photos, canEdit, currency, onChanged }: {
  supabase: SupabaseClient; at: Place; category: Category; data: Catalogue; photos: Map<string, string>
  canEdit: boolean; currency: string; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [mode, setMode] = useState<'view' | 'edit' | 'add'>('view')
  const { error, run } = useAction()
  const products = data.products.filter((p) => p.category_id === category.id)

  function archive() {
    if (!window.confirm(t('confirmArchiveCategory'))) return
    run(async () => { await archiveRow(supabase, 'menu_categories', category.id); onChanged() })
  }

  return (
    <li className="rounded-xl p-4 ring-1 ring-ink-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="text-lg font-semibold">{pickName(names(category), language)}</h3>
        {canEdit && mode === 'view' && (
          <div className="flex flex-wrap gap-2">
            <button type="button" className={greenButton} onClick={() => setMode('add')}>+ {t('addProduct')}</button>
            <button type="button" className={greyButton} onClick={() => setMode('edit')}>{t('edit')}</button>
            <button type="button" className={redButton} onClick={archive}>{t('archive')}</button>
          </div>
        )}
      </div>
      <ErrorLine error={error} />
      {mode === 'edit' && (
        <div className="mt-3">
          <CategoryForm onCancel={() => setMode('view')}
            initial={{ nameEn: category.name_en ?? '', nameAr: category.name_ar ?? '', descriptionEn: category.description_en ?? '', descriptionAr: category.description_ar ?? '', sortOrder: category.sort_order }}
            onSave={async (v) => { await updateCategory(supabase, category.id, v); setMode('view'); onChanged() }} />
        </div>
      )}
      {mode === 'add' && (
        <ProductForm supabase={supabase} at={at} data={data} product={null} categoryId={category.id} currency={currency}
          onCancel={() => setMode('view')} onSaved={() => { setMode('view'); onChanged() }} />
      )}
      {products.length === 0
        ? <p className="mt-2 text-sm text-ink-500">{t('noProducts')}</p>
        : (
          <ul className="mt-3 flex flex-col gap-2">
            {products.map((p) => (
              <ProductRow key={p.id} supabase={supabase} at={at} product={p} data={data} photo={p.photo_path ? photos.get(p.photo_path) : undefined}
                canEdit={canEdit} currency={currency} onChanged={onChanged} />
            ))}
          </ul>
        )}
    </li>
  )
}

function Thumb({ url, alt }: { url?: string; alt: string }) {
  return url
    ? <img src={url} alt={alt} className="h-14 w-14 flex-none rounded-lg object-cover ring-1 ring-ink-200" />
    : <div aria-hidden className="flex h-14 w-14 flex-none items-center justify-center rounded-lg bg-ink-100 text-ink-400"><Icon name="dish" className="h-6 w-6" /></div>
}

function ProductRow({ supabase, at, product, data, photo, canEdit, currency, onChanged }: {
  supabase: SupabaseClient; at: Place; product: Product; data: Catalogue; photo?: string; canEdit: boolean; currency: string; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [editing, setEditing] = useState(false)
  const { error, run } = useAction()
  const groups = data.links.filter((l) => l.product_id === product.id)
    .map((l) => data.groups.find((g) => g.id === l.option_group_id)).filter((g): g is OptionGroup => Boolean(g))
  const name = pickName(names(product), language)

  function archive() {
    if (!window.confirm(t('confirmArchiveProduct'))) return
    run(async () => { await archiveRow(supabase, 'products', product.id); onChanged() })
  }

  return (
    <li className="gap-x-6 rounded-lg bg-white p-3 ring-1 ring-ink-200 sm:grid sm:grid-cols-[minmax(0,1fr)_auto]">
      <div className="flex items-start gap-3">
        <Thumb url={photo} alt={name} />
        <div className="min-w-0 flex-1">
          <div className="flex flex-wrap items-baseline justify-between gap-2">
            <p className="font-medium">{name}</p>
            <p className="font-semibold" dir="ltr">{formatMoney(product.price, currency)}</p>
          </div>
          {(product.description_en || product.description_ar) && (
            <p className="text-sm text-ink-500">{pickName({ en: product.description_en, ar: product.description_ar }, language)}</p>
          )}
          <div className="mt-1 flex flex-wrap gap-1">
            {product.dietary_tags.map((tag) => <span key={tag} className="rounded-full bg-orange-50 px-2 py-0.5 text-xs text-orange-800">{t(`tag_${tag}`)}</span>)}
            {groups.map((g) => <span key={g.id} className="rounded-full bg-ink-100 px-2 py-0.5 text-xs text-ink-700">{pickName(names(g), language)}</span>)}
          </div>
        </div>
      </div>
      {canEdit && !editing && (
        <div className="mt-2 flex items-center justify-end gap-2 sm:mt-0">
          <button type="button" className={greyButton} onClick={() => setEditing(true)}>{t('edit')}</button>
          <button type="button" className={redButton} onClick={archive}>{t('archive')}</button>
        </div>
      )}
      <div className="col-span-2"><ErrorLine error={error} />
      {editing && (
        <ProductForm supabase={supabase} at={at} data={data} product={product} categoryId={product.category_id} currency={currency}
          photoUrl={photo} onCancel={() => setEditing(false)} onSaved={() => { setEditing(false); onChanged() }} />
      )}
      </div>
    </li>
  )
}

function ProductForm({ supabase, at, data, product, categoryId, currency, photoUrl, onSaved, onCancel }: {
  supabase: SupabaseClient; at: Place; data: Catalogue; product: Product | null; categoryId: string; currency: string
  photoUrl?: string; onSaved: () => void; onCancel: () => void
}) {
  const { t, language } = useLanguage()
  const [v, setV] = useState<ProductInput>(() => ({
    categoryId, nameEn: product?.name_en ?? '', nameAr: product?.name_ar ?? '',
    descriptionEn: product?.description_en ?? '', descriptionAr: product?.description_ar ?? '',
    price: product ? Number(product.price).toFixed(3) : '', calories: product?.calories?.toString() ?? '',
    prepMinutes: product?.prep_minutes?.toString() ?? '', dietaryTags: product?.dietary_tags ?? [], sku: product?.sku ?? '',
    sortOrder: product?.sort_order ?? data.products.filter((p) => p.category_id === categoryId).length,
    photoPath: product?.photo_path ?? null,
    optionGroupIds: product ? data.links.filter((l) => l.product_id === product.id).map((l) => l.option_group_id) : [],
  }))
  const [file, setFile] = useState<File | null>(null)
  const [preview, setPreview] = useState<string | undefined>(photoUrl)
  const { error, setError, busy, run } = useAction()
  const set = (k: keyof ProductInput) => (e: { target: { value: string } }) => setV({ ...v, [k]: e.target.value })

  function pickFile(f: File | undefined) {
    if (!f) return
    const problem = photoProblem(f)
    if (problem) return setError(problem)
    setError(null)
    setFile(f)
    setPreview(URL.createObjectURL(f))
  }

  function submit(e: FormEvent) {
    e.preventDefault()
    const problem = productProblem(v)
    if (problem) return setError(problem as TranslationKey)
    run(async () => {
      const photoPath = file ? await uploadPhoto(supabase, at, file) : v.photoPath
      await saveProduct(supabase, at, product?.id ?? null, { ...v, photoPath }, data.links)
      onSaved()
    })
  }

  return (
    <form onSubmit={submit} className="mt-3 rounded-xl bg-ink-50 p-4">
      <ErrorLine error={error} />
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" value={v.nameEn} onChange={set('nameEn')} />
        <Field label={t('nameAr')} dir="rtl" value={v.nameAr} onChange={set('nameAr')} />
        <TextArea label={t('descriptionEn')} dir="ltr" value={v.descriptionEn} onChange={set('descriptionEn')} />
        <TextArea label={t('descriptionAr')} dir="rtl" value={v.descriptionAr} onChange={set('descriptionAr')} />
        <Field label={`${t('price')} (${currency})`} dir="ltr" inputMode="decimal" placeholder="0.000" value={v.price} onChange={set('price')} />
        <Select label={t('category')} value={v.categoryId} onChange={set('categoryId')}>
          {data.categories.map((c) => <option key={c.id} value={c.id}>{pickName(names(c), language)}</option>)}
        </Select>
        <Field label={t('calories')} dir="ltr" inputMode="numeric" value={v.calories} onChange={set('calories')} />
        <Field label={t('prepMinutes')} dir="ltr" inputMode="numeric" value={v.prepMinutes} onChange={set('prepMinutes')} />
        <Field label={t('sku')} dir="ltr" value={v.sku} onChange={set('sku')} />
      </div>
      <p className="mb-1 text-xs text-ink-500">{t('priceHelp')}</p>

      <fieldset className="mb-4 mt-3">
        <legend className="mb-2 text-sm font-medium text-ink-700">{t('dietaryTags')}</legend>
        <div className="grid grid-cols-2 gap-2">
          {DIETARY_TAGS.map((tag) => (
            <Check key={tag} label={t(`tag_${tag}`)} checked={v.dietaryTags.includes(tag)}
              onChange={(on) => setV({ ...v, dietaryTags: on ? [...v.dietaryTags, tag] : v.dietaryTags.filter((x) => x !== tag) })} />
          ))}
        </div>
      </fieldset>

      <fieldset className="mb-4">
        <legend className="mb-2 text-sm font-medium text-ink-700">{t('optionGroups')}</legend>
        {data.groups.length === 0
          ? <p className="text-sm text-ink-500">{t('noOptionGroupsYet')}</p>
          : (
            <div className="grid grid-cols-2 gap-2">
              {data.groups.map((g) => (
                <Check key={g.id} label={pickName(names(g), language)} checked={v.optionGroupIds.includes(g.id)}
                  onChange={(on) => setV({ ...v, optionGroupIds: on ? [...v.optionGroupIds, g.id] : v.optionGroupIds.filter((x) => x !== g.id) })} />
              ))}
            </div>
          )}
      </fieldset>

      <fieldset className="mb-4">
        <legend className="mb-2 text-sm font-medium text-ink-700">{t('photo')}</legend>
        <div className="flex items-center gap-3">
          <Thumb url={preview} alt={t('photo')} />
          <label className={`${greyButton} cursor-pointer`}>
            {preview ? t('changePhoto') : t('addPhoto')}
            <input type="file" accept="image/jpeg,image/png,image/webp" className="sr-only"
              onChange={(e) => pickFile(e.target.files?.[0])} />
          </label>
          {preview && (
            <button type="button" className={redButton} onClick={() => { setFile(null); setPreview(undefined); setV({ ...v, photoPath: null }) }}>
              {t('removePhoto')}
            </button>
          )}
        </div>
        <p className="mt-1 text-xs text-ink-500">{t('photoHelp')}</p>
      </fieldset>

      <FormButtons busy={busy} onCancel={onCancel} />
    </form>
  )
}

// ---------------------------------------------------------------------------
// Option groups and options
// ---------------------------------------------------------------------------
function Groups({ supabase, at, data, canEdit, currency, onChanged }: {
  supabase: SupabaseClient; at: Place; data: Catalogue; canEdit: boolean; currency: string; onChanged: () => void
}) {
  const { t } = useLanguage()
  const [adding, setAdding] = useState(false)
  return (
    <div>
      <p className="mb-4 text-sm text-ink-600">{t('optionGroupsHelp')}</p>
      {canEdit && (adding
        ? <GroupForm initial={{ nameEn: '', nameAr: '', minChoices: 0, maxChoices: 1 }} onCancel={() => setAdding(false)}
            onSave={async (v) => { await createGroup(supabase, at, v); setAdding(false); onChanged() }} />
        : <div className="mb-4"><Button type="button" onClick={() => setAdding(true)}>+ {t('addOptionGroup')}</Button></div>)}
      {data.groups.length === 0
        ? <Message kind="info">{t('noOptionGroupsYet')}</Message>
        : (
          <ul className="flex flex-col gap-3">
            {data.groups.map((g) => (
              <GroupCard key={g.id} supabase={supabase} at={at} group={g} options={data.options.filter((o) => o.option_group_id === g.id)}
                canEdit={canEdit} currency={currency} onChanged={onChanged} />
            ))}
          </ul>
        )}
    </div>
  )
}

function GroupForm({ initial, onSave, onCancel }: { initial: GroupInput; onSave: (v: GroupInput) => Promise<void>; onCancel: () => void }) {
  const { t } = useLanguage()
  const [v, setV] = useState(initial)
  const { error, setError, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    const problem = groupProblem(v)
    if (problem) return setError(problem)
    run(() => onSave(v))
  }
  return (
    <form onSubmit={submit} className="mb-4 mt-3 rounded-xl bg-ink-50 p-4">
      <ErrorLine error={error} />
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" value={v.nameEn} onChange={(e) => setV({ ...v, nameEn: e.target.value })} />
        <Field label={t('nameAr')} dir="rtl" value={v.nameAr} onChange={(e) => setV({ ...v, nameAr: e.target.value })} />
        <Field label={t('minChoices')} type="number" min={0} max={50} dir="ltr" value={v.minChoices}
          onChange={(e) => setV({ ...v, minChoices: Number(e.target.value) })} />
        <Field label={t('maxChoices')} type="number" min={1} max={50} dir="ltr" value={v.maxChoices}
          onChange={(e) => setV({ ...v, maxChoices: Number(e.target.value) })} />
      </div>
      <p className="mb-3 text-xs text-ink-500">{t('choicesHelp')}</p>
      <FormButtons busy={busy} onCancel={onCancel} />
    </form>
  )
}

function choicesText(g: OptionGroup, t: (k: TranslationKey) => string) {
  if (g.min_choices === 0) return t('chooseUpTo').replace('{max}', String(g.max_choices))
  if (g.min_choices === g.max_choices) return t('chooseExactly').replace('{n}', String(g.min_choices))
  return t('chooseBetween').replace('{min}', String(g.min_choices)).replace('{max}', String(g.max_choices))
}

function GroupCard({ supabase, at, group, options, canEdit, currency, onChanged }: {
  supabase: SupabaseClient; at: Place; group: OptionGroup; options: Option[]; canEdit: boolean; currency: string; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [mode, setMode] = useState<'view' | 'edit' | 'add'>('view')
  const { error, run } = useAction()
  function archive() {
    if (!window.confirm(t('confirmArchiveGroup'))) return
    run(async () => { await archiveRow(supabase, 'option_groups', group.id); onChanged() })
  }
  return (
    <li className="rounded-xl p-4 ring-1 ring-ink-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <h3 className="text-lg font-semibold">{pickName(names(group), language)}</h3>
          <p className="text-sm text-ink-500">{choicesText(group, t)}</p>
        </div>
        {canEdit && mode === 'view' && (
          <div className="flex flex-wrap gap-2">
            <button type="button" className={greenButton} onClick={() => setMode('add')}>+ {t('addOption')}</button>
            <button type="button" className={greyButton} onClick={() => setMode('edit')}>{t('edit')}</button>
            <button type="button" className={redButton} onClick={archive}>{t('archive')}</button>
          </div>
        )}
      </div>
      <ErrorLine error={error} />
      {mode === 'edit' && (
        <GroupForm onCancel={() => setMode('view')}
          initial={{ nameEn: group.name_en ?? '', nameAr: group.name_ar ?? '', minChoices: group.min_choices, maxChoices: group.max_choices }}
          onSave={async (v) => { await updateGroup(supabase, group.id, v); setMode('view'); onChanged() }} />
      )}
      {mode === 'add' && (
        <OptionForm initial={{ nameEn: '', nameAr: '', price: '0.000', isDefault: false }} currency={currency} onCancel={() => setMode('view')}
          onSave={async (v) => { await createOption(supabase, at, group.id, v, options.length); setMode('view'); onChanged() }} />
      )}
      {options.length === 0
        ? <p className="mt-2 text-sm text-ink-500">{t('noOptions')}</p>
        : (
          <ul className="mt-3 flex flex-col gap-2">
            {options.map((o) => <OptionRow key={o.id} supabase={supabase} option={o} canEdit={canEdit} currency={currency} onChanged={onChanged} />)}
          </ul>
        )}
    </li>
  )
}

function OptionForm({ initial, currency, onSave, onCancel }: { initial: OptionInput; currency: string; onSave: (v: OptionInput) => Promise<void>; onCancel: () => void }) {
  const { t } = useLanguage()
  const [v, setV] = useState(initial)
  const { error, setError, busy, run } = useAction()
  function submit(e: FormEvent) {
    e.preventDefault()
    if (!v.nameEn.trim() && !v.nameAr.trim()) return setError('nameRequired')
    if (parseMoney(v.price) === null) return setError('priceInvalid')
    run(() => onSave(v))
  }
  return (
    <form onSubmit={submit} className="mt-3 rounded-xl bg-ink-50 p-4">
      <ErrorLine error={error} />
      <div className="grid gap-x-4 sm:grid-cols-2">
        <Field label={t('nameEn')} dir="ltr" value={v.nameEn} onChange={(e) => setV({ ...v, nameEn: e.target.value })} />
        <Field label={t('nameAr')} dir="rtl" value={v.nameAr} onChange={(e) => setV({ ...v, nameAr: e.target.value })} />
        <Field label={`${t('extraPrice')} (${currency})`} dir="ltr" inputMode="decimal" value={v.price} onChange={(e) => setV({ ...v, price: e.target.value })} />
      </div>
      <div className="mb-4"><Check label={t('chosenByDefault')} checked={v.isDefault} onChange={(on) => setV({ ...v, isDefault: on })} /></div>
      <FormButtons busy={busy} onCancel={onCancel} />
    </form>
  )
}

function OptionRow({ supabase, option, canEdit, currency, onChanged }: {
  supabase: SupabaseClient; option: Option; canEdit: boolean; currency: string; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [editing, setEditing] = useState(false)
  const [error, setError] = useState<TranslationKey | null>(null)
  async function archive() {
    if (!window.confirm(t('confirmArchiveOption'))) return
    try { await archiveRow(supabase, 'options', option.id); onChanged() } catch (err) { console.error(err); setError(menuErrorKey(err)) }
  }
  return (
    <li className="rounded-lg bg-white p-3 ring-1 ring-ink-200">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="font-medium">
          {pickName(names(option), language)}
          {option.is_default && <span className="ms-2 rounded-full bg-brand-soft px-2 py-0.5 text-xs text-ink-900">{t('default')}</span>}
        </p>
        <div className="flex items-center gap-2">
          <span className="text-sm text-ink-600" dir="ltr">{option.price > 0 ? '+' + formatMoney(option.price, currency) : t('noExtraCharge')}</span>
          {canEdit && !editing && (
            <>
              <button type="button" className={greyButton} onClick={() => setEditing(true)}>{t('edit')}</button>
              <button type="button" className={redButton} onClick={archive}>{t('archive')}</button>
            </>
          )}
        </div>
      </div>
      <ErrorLine error={error} />
      {editing && (
        <OptionForm currency={currency} onCancel={() => setEditing(false)}
          initial={{ nameEn: option.name_en ?? '', nameAr: option.name_ar ?? '', price: Number(option.price).toFixed(3), isDefault: option.is_default }}
          onSave={async (v) => { await updateOption(supabase, option.id, v); setEditing(false); onChanged() }} />
      )}
    </li>
  )
}
