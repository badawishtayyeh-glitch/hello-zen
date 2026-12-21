// One branch's view of its brand's items: the price it charges, sold out /
// hidden switches, and asking for a different price. A branch never changes
// a price itself: it asks, and an approver decides.
import { useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName, type Names } from '../auth/workplaces.ts'
import { greenButton } from '../org/view.ts'
import type { Org } from '../org/api.ts'
import {
  changePercent, formatMoney, isOpen, loadBranchItems, loadCatalogue, loadPeople, loadRequests, names, overrideOn,
  parseMoney, requestPrice, setItemState, upcomingOverride, type Catalogue, type ItemState, type Override, type PriceRequest,
} from '../menu/api.ts'
import { BranchPicker, Check, ErrorLine, Pills, TextArea } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { RequestList, type People } from './MenuRequests.tsx'

type Props = { supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean; currency: string; myUserId: string }
type Data = { catalogue: Catalogue; states: ItemState[]; overrides: Override[]; requests: PriceRequest[]; people: People; itemNames: Map<string, Names> }

export function MenuBranch({ supabase, customerId, org, perms, readOnly, currency, myUserId }: Props) {
  const { t } = useLanguage()
  const [branchId, setBranchId] = useState(org.branches[0]?.id ?? '')
  const [part, setPart] = useState<'items' | 'requests'>('items')
  const [data, setData] = useState<Data | null>(null)
  const [failed, setFailed] = useState(false)
  const [version, setVersion] = useState(0)
  const reload = () => setVersion((v) => v + 1)
  const branch = org.branches.find((b) => b.id === branchId)
  const brandId = branch?.brand_id ?? ''

  useEffect(() => {
    if (!branchId || !brandId) return
    let cancelled = false
    ;(async () => {
      const [catalogue, items, requests] = await Promise.all([
        loadCatalogue(supabase, brandId), loadBranchItems(supabase, branchId), loadRequests(supabase, customerId, { branchId }),
      ])
      const people = await loadPeople(supabase, requests.flatMap((r) => [r.requested_by, r.first_approved_by, r.decided_by, r.first_on_behalf_of, r.decided_on_behalf_of]))
      const itemNames = new Map<string, Names>([...catalogue.products, ...catalogue.options].map((x) => [x.id, names(x)]))
      if (!cancelled) { setData({ catalogue, ...items, requests, people, itemNames }); setFailed(false) }
    })().catch((err) => { console.error(err); if (!cancelled) setFailed(true) })
    return () => { cancelled = true }
  }, [supabase, customerId, branchId, brandId, version])

  if (!org.branches.length) return <Message kind="info">{t('noBranchesAnywhere')}</Message>
  const openCount = data?.requests.filter(isOpen).length ?? 0
  return (
    <div>
      <BranchPicker branches={org.branches} brands={org.brands} value={branchId} onChange={(id) => { setData(null); setBranchId(id) }} />
      <Pills value={part} onChange={setPart} options={[
        ['items', t('branchItems')],
        ['requests', `${t('priceRequests')}${openCount ? ` (${openCount})` : ''}`],
      ]} />
      {failed && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {!data && !failed && <p className="text-slate-500">{t('loading')}</p>}
      {data && branch && part === 'items' && (
        <Items supabase={supabase} at={{ customerId, brandId, branchId }} data={data} currency={currency}
          canSwitch={!readOnly && perms.has('branch_menu.manage')} canRequest={!readOnly && perms.has('price.request')} onChanged={reload} />
      )}
      {data && part === 'requests' && (
        <RequestList supabase={supabase} requests={data.requests} itemNames={data.itemNames} people={data.people} branches={org.branches}
          myUserId={myUserId} canApprove={false} standIns={[]} currency={currency} readOnly={readOnly} onChanged={reload} emptyKey="noRequestsBranch" />
      )}
    </div>
  )
}

type At = { customerId: string; brandId: string; branchId: string }
type ItemRef = { productId?: string; optionId?: string }

function Items({ supabase, at, data, currency, canSwitch, canRequest, onChanged }: {
  supabase: SupabaseClient; at: At; data: Data; currency: string; canSwitch: boolean; canRequest: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const { catalogue } = data
  const usedGroups = catalogue.groups.filter((g) => catalogue.links.some((l) => l.option_group_id === g.id))
  return (
    <div>
      <p className="mb-4 text-sm text-slate-600">{t('branchItemsHelp')}</p>
      {catalogue.products.length === 0 && <Message kind="info">{t('noProductsInCatalogue')}</Message>}
      {catalogue.categories.map((c) => {
        const list = catalogue.products.filter((p) => p.category_id === c.id)
        if (!list.length) return null
        return (
          <section key={c.id} className="mb-4">
            <h3 className="mb-2 font-semibold">{pickName(names(c), language)}</h3>
            <ul className="flex flex-col gap-2">
              {list.map((p) => (
                <ItemRow key={p.id} supabase={supabase} at={at} data={data} item={{ productId: p.id }} name={names(p)} brandPrice={p.price}
                  currency={currency} canSwitch={canSwitch} canRequest={canRequest} onChanged={onChanged} />
              ))}
            </ul>
          </section>
        )
      })}
      {usedGroups.length > 0 && <h3 className="mb-2 mt-6 text-lg font-semibold">{t('optionGroups')}</h3>}
      {usedGroups.map((g) => (
        <section key={g.id} className="mb-4">
          <h4 className="mb-2 font-semibold">{pickName(names(g), language)}</h4>
          <ul className="flex flex-col gap-2">
            {catalogue.options.filter((o) => o.option_group_id === g.id).map((o) => (
              <ItemRow key={o.id} supabase={supabase} at={at} data={data} item={{ optionId: o.id }} name={names(o)} brandPrice={o.price}
                currency={currency} canSwitch={canSwitch} canRequest={canRequest} onChanged={onChanged} />
            ))}
          </ul>
        </section>
      ))}
    </div>
  )
}

function ItemRow({ supabase, at, data, item, name, brandPrice, currency, canSwitch, canRequest, onChanged }: {
  supabase: SupabaseClient; at: At; data: Data; item: ItemRef; name: Names; brandPrice: number; currency: string
  canSwitch: boolean; canRequest: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [asking, setAsking] = useState(false)
  const { error, run, busy } = useAction()
  const isProduct = Boolean(item.productId)
  const state = data.states.find((s) => (isProduct ? s.product_id === item.productId : s.option_id === item.optionId))
  const now = overrideOn(data.overrides, item)
  const next = upcomingOverride(data.overrides, item)
  const price = now?.price ?? brandPrice
  const open = data.requests.find((r) => isOpen(r) && (isProduct ? r.product_id === item.productId : r.option_id === item.optionId))
  const date = (s: string) => new Date(s).toLocaleDateString(language === 'ar' ? 'ar-JO' : 'en-GB')

  // Show the switch change straight away; undo it if saving fails.
  const [shown, setShown] = useState<{ sold_out?: boolean; hidden?: boolean }>({})
  const soldOut = shown.sold_out ?? Boolean(state?.sold_out)
  const isHidden = shown.hidden ?? Boolean(state?.hidden)
  const flip = (change: { sold_out?: boolean; hidden?: boolean }) => {
    setShown({ ...shown, ...change })
    run(async () => {
      try { await setItemState(supabase, at, item, state, change) } catch (err) { setShown({}); throw err }
      onChanged()
    })
  }

  return (
    <li className={`rounded-lg p-3 ring-1 ${soldOut || isHidden ? 'bg-slate-50 ring-slate-200' : 'bg-white ring-slate-200'}`}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <p className="font-medium">
            {pickName(name, language)}
            {soldOut && <span className="ms-2 rounded-full bg-red-50 px-2 py-0.5 text-xs text-red-800">{t('soldOut')}</span>}
            {isHidden && <span className="ms-2 rounded-full bg-slate-200 px-2 py-0.5 text-xs text-slate-700">{t('hidden')}</span>}
          </p>
          <p className="text-sm" dir="ltr">
            <span className="font-semibold">{formatMoney(price, currency)}</span>
            {now && <span className="text-slate-500"> · {t('brandPriceIs').replace('{price}', formatMoney(brandPrice, currency))}</span>}
          </p>
          {now && <p className="text-xs text-emerald-700">{t('branchOwnPrice')}</p>}
          {next && <p className="text-xs text-sky-700">{t('upcomingPrice').replace('{price}', formatMoney(next.price, currency)).replace('{date}', date(next.starts_on))}</p>}
          {open && <p className="text-xs text-amber-700">{t('requestWaiting')}</p>}
        </div>
        <div className="flex flex-wrap items-center gap-3">
          {canSwitch && <Check label={t('soldOut')} disabled={busy} checked={soldOut} onChange={(on) => flip({ sold_out: on })} />}
          {canSwitch && isProduct && <Check label={t('hidden')} disabled={busy} checked={isHidden} onChange={(on) => flip({ hidden: on })} />}
          {canRequest && !open && !asking && <button type="button" className={greenButton} onClick={() => setAsking(true)}>{t('askNewPrice')}</button>}
        </div>
      </div>
      <ErrorLine error={error} />
      {asking && (
        <RequestForm supabase={supabase} at={at} item={item} currentPrice={price} brandPrice={brandPrice} hasOwnPrice={Boolean(now)}
          currency={currency} onCancel={() => setAsking(false)} onDone={() => { setAsking(false); onChanged() }} />
      )}
    </li>
  )
}

const localToday = () => {
  const d = new Date()
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
}

function RequestForm({ supabase, at, item, currentPrice, brandPrice, hasOwnPrice, currency, onDone, onCancel }: {
  supabase: SupabaseClient; at: At; item: ItemRef; currentPrice: number; brandPrice: number; hasOwnPrice: boolean
  currency: string; onDone: () => void; onCancel: () => void
}) {
  const { t } = useLanguage()
  const [backToBrand, setBackToBrand] = useState(false)
  const [price, setPrice] = useState('')
  const [startsOn, setStartsOn] = useState(localToday())
  const [reason, setReason] = useState('')
  const { error, setError, busy, run } = useAction()
  const parsed = parseMoney(price)
  const target = backToBrand ? brandPrice : parsed === null ? null : Number(parsed)

  function submit(e: FormEvent) {
    e.preventDefault()
    if (!backToBrand && parsed === null) return setError('priceInvalid')
    if (target === currentPrice) return setError('errSamePrice')
    if (!reason.trim()) return setError('reasonRequired')
    run(async () => {
      await requestPrice(supabase, { branchId: at.branchId, ...item, newPrice: backToBrand ? null : parsed, startsOn, reason })
      onDone()
    })
  }

  return (
    <form onSubmit={submit} className="mt-3 rounded-xl bg-slate-50 p-4">
      <ErrorLine error={error} />
      {hasOwnPrice && <div className="mb-3"><Check label={t('backToBrandPrice')} checked={backToBrand} onChange={setBackToBrand} /></div>}
      <div className="grid gap-x-4 sm:grid-cols-2">
        {!backToBrand && <Field label={`${t('newPrice')} (${currency})`} dir="ltr" inputMode="decimal" placeholder="0.000" value={price} onChange={(e) => setPrice(e.target.value)} />}
        <Field label={t('startsOn')} type="date" dir="ltr" min={localToday()} value={startsOn} onChange={(e) => setStartsOn(e.target.value)} />
      </div>
      {target !== null && target !== currentPrice && (
        <p className="mb-3 text-sm text-slate-600" dir="ltr">
          {formatMoney(currentPrice, currency)} → {formatMoney(target, currency)} ({changePercent(currentPrice, target) > 0 ? '+' : ''}{changePercent(currentPrice, target)}%)
        </p>
      )}
      <TextArea label={t('reasonForApprover')} value={reason} maxLength={500} onChange={(e) => setReason(e.target.value)} />
      <p className="mb-3 text-xs text-slate-500">{t('requestHelp')}</p>
      <div className="flex gap-3">
        <Button type="submit" busy={busy} busyLabel={t('sending')}>{t('sendRequest')}</Button>
        <Button type="button" variant="secondary" onClick={onCancel}>{t('cancel')}</Button>
      </div>
    </form>
  )
}
