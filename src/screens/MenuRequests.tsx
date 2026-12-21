// A list of branch price requests, with the buttons the person may use:
// the person who asked can cancel; approvers can approve or reject (never
// their own request); stand-ins can decide for the person they stand in for.
import { useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Message } from '../components/ui.tsx'
import { pickName, type Names } from '../auth/workplaces.ts'
import { greenButton, greyButton, redButton } from '../org/view.ts'
import type { Branch } from '../org/api.ts'
import {
  cancelRequest, decideRequest, formatMoney, isOpen, shownStatus, type Delegation, type PriceRequest,
} from '../menu/api.ts'
import { ErrorLine, Select, TextArea } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'

export type People = Map<string, { email: string | null; name: Names }>

export function RequestList({ supabase, requests, itemNames, people, branches, myUserId, canApprove, standIns, currency, readOnly, onChanged, emptyKey }: {
  supabase: SupabaseClient; requests: PriceRequest[]; itemNames: Map<string, Names>; people: People; branches: Branch[]
  myUserId: string; canApprove: boolean; standIns: Delegation[]; currency: string; readOnly: boolean; onChanged: () => void
  emptyKey: TranslationKey
}) {
  const { t } = useLanguage()
  if (!requests.length) return <Message kind="info">{t(emptyKey)}</Message>
  return (
    <ul className="flex flex-col gap-2">
      {requests.map((r) => (
        <RequestRow key={r.id} supabase={supabase} r={r} itemNames={itemNames} people={people} branches={branches}
          myUserId={myUserId} canApprove={canApprove} standIns={standIns} currency={currency} readOnly={readOnly} onChanged={onChanged} />
      ))}
    </ul>
  )
}

const statusStyle: Record<string, string> = {
  pending: 'bg-amber-50 text-amber-800', awaiting_final: 'bg-sky-50 text-sky-800', approved: 'bg-emerald-50 text-emerald-800',
  rejected: 'bg-red-50 text-red-800', cancelled: 'bg-slate-100 text-slate-600', expired: 'bg-slate-100 text-slate-600',
}

function RequestRow({ supabase, r, itemNames, people, branches, myUserId, canApprove, standIns, currency, readOnly, onChanged }: {
  supabase: SupabaseClient; r: PriceRequest; itemNames: Map<string, Names>; people: People; branches: Branch[]
  myUserId: string; canApprove: boolean; standIns: Delegation[]; currency: string; readOnly: boolean; onChanged: () => void
}) {
  const { t, language } = useLanguage()
  const [deciding, setDeciding] = useState<null | 'approve' | 'reject'>(null)
  const [note, setNote] = useState('')
  const [onBehalfOf, setOnBehalfOf] = useState('')
  const { error, setError, busy, run } = useAction()
  const status = shownStatus(r)
  const open = isOpen(r)
  const mine = r.requested_by === myUserId
  const branch = branches.find((b) => b.id === r.branch_id)
  const item = itemNames.get(r.product_id ?? r.option_id ?? '')
  const person = (id: string | null) => {
    if (!id) return ''
    const p = people.get(id)
    return p ? (pickName(p.name, language) || p.email || '') : t('someone')
  }
  // Stand-in rights that fit this request (whole group, or this brand).
  const fits = standIns.filter((d) => (d.brand_id === null || d.brand_id === r.brand_id) && d.from_user_id !== r.requested_by)
  const mayDecide = !readOnly && open && !mine && (canApprove || fits.length > 0)
  const date = (s: string) => new Date(s).toLocaleDateString(language === 'ar' ? 'ar-JO' : 'en-GB')

  function decide() {
    if (deciding === 'reject' && !note.trim()) return setError('errRejectNote')
    run(async () => {
      await decideRequest(supabase, r.id, deciding === 'approve', note, onBehalfOf || (canApprove ? null : fits[0]?.from_user_id ?? null))
      setDeciding(null)
      onChanged()
    })
  }

  return (
    <li className="rounded-lg bg-white p-3 ring-1 ring-slate-200">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <p className="font-medium">{item ? pickName(item, language) : t('someItem')}{r.option_id && <span className="text-xs text-slate-500"> ({t('optionWord')})</span>}</p>
          <p className="text-sm text-slate-500">{branch ? pickName({ en: branch.name_en, ar: branch.name_ar }, language) : ''} · {t('fromDate').replace('{date}', date(r.starts_on))}</p>
        </div>
        <span className={`rounded-full px-2 py-0.5 text-xs font-medium ${statusStyle[status]}`}>{t(`status_${status}`)}</span>
      </div>
      <p className="mt-2 text-sm" dir="ltr">
        <span className="text-slate-500">{formatMoney(r.current_price, currency)}</span>
        {' → '}
        <span className="font-semibold">{r.requested_price === null ? `${formatMoney(r.brand_price, currency)} (${t('brandPriceWord')})` : formatMoney(r.requested_price, currency)}</span>
        {' '}
        <span className={r.change_percent > 0 ? 'text-red-700' : 'text-emerald-700'}>({r.change_percent > 0 ? '+' : ''}{r.change_percent}%)</span>
      </p>
      <p className="mt-1 text-sm text-slate-700">“{r.reason}”</p>
      <p className="mt-1 text-xs text-slate-500">
        {t('askedBy').replace('{who}', person(r.requested_by)).replace('{date}', date(r.created_at))}
        {open && ` · ${t('expiresOn').replace('{date}', date(r.expires_at))}`}
      </p>
      {r.first_approved_by && <p className="text-xs text-slate-500">{t('firstApprovedBy').replace('{who}', person(r.first_approved_by))}{r.first_on_behalf_of && ` ${t('onBehalfOfWho').replace('{who}', person(r.first_on_behalf_of))}`}</p>}
      {r.decided_by && <p className="text-xs text-slate-500">{t('decidedBy').replace('{who}', person(r.decided_by))}{r.decided_on_behalf_of && ` ${t('onBehalfOfWho').replace('{who}', person(r.decided_on_behalf_of))}`}</p>}
      {r.decision_note && <p className="text-xs text-slate-600">{t('noteWord')}: {r.decision_note}</p>}
      {status === 'awaiting_final' && <p className="mt-1 text-xs text-sky-800">{t('awaitingFinalHelp')}</p>}

      {!deciding && (
        <div className="mt-2 flex flex-wrap justify-end gap-2">
          {mine && open && !readOnly && (
            <button type="button" className={greyButton} disabled={busy}
              onClick={() => { if (window.confirm(t('confirmCancelRequest'))) run(async () => { await cancelRequest(supabase, r.id); onChanged() }) }}>
              {t('cancelRequest')}
            </button>
          )}
          {mayDecide && <button type="button" className={greenButton} onClick={() => setDeciding('approve')}>{t('approve')}</button>}
          {mayDecide && <button type="button" className={redButton} onClick={() => setDeciding('reject')}>{t('reject')}</button>}
        </div>
      )}
      {mine && open && <p className="mt-1 text-end text-xs text-slate-400">{t('cannotApproveOwn')}</p>}
      <ErrorLine error={error} />
      {deciding && (
        <div className="mt-3 rounded-xl bg-slate-50 p-3">
          {fits.length > 0 && (
            <Select label={t('decideAs')} value={onBehalfOf} onChange={(e) => setOnBehalfOf(e.target.value)}>
              {canApprove && <option value="">{t('myself')}</option>}
              {fits.map((d) => <option key={d.id} value={d.from_user_id}>{t('onBehalfOfWho').replace('{who}', person(d.from_user_id))}</option>)}
            </Select>
          )}
          <TextArea label={deciding === 'reject' ? t('rejectReason') : t('noteOptional')} value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} />
          <div className="flex gap-2">
            <button type="button" disabled={busy} className={deciding === 'approve' ? greenButton : redButton} onClick={decide}>
              {deciding === 'approve' ? t('confirmApprove') : t('confirmReject')}
            </button>
            <button type="button" className={greyButton} onClick={() => { setDeciding(null); setError(null) }}>{t('cancel')}</button>
          </div>
        </div>
      )}
    </li>
  )
}
