// The buttons and fields for a share of a bill and a tip (see useShare.ts).
import { useLanguage } from '../i18n/useLanguage.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { AmountField, Choices, PiecePicker } from './ui.tsx'
import { takenItems } from './view.ts'
import type { Payable, Tip, useShare, useTip } from './useShare.ts'

export function SharePicker({ bill, value: s, shareLabel, disabled, onTouch, ownPieces }: {
  bill: Payable; value: ReturnType<typeof useShare>; shareLabel: string; disabled?: boolean; onTouch?: () => void
  ownPieces?: Record<string, number>   // a guest's own dishes, to choose with one press
}) {
  const { t } = useLanguage()
  const touch = <T,>(set: (v: T) => void) => (v: T) => { onTouch?.(); set(v) }
  return (
    <>
      <Choices label={t('howMuch')} value={s.way} disabled={disabled} onChange={touch(s.setWay)}
        options={[['all', t('payAll')], ['equal', t('payEqual')], ['items', t('payItems')], ['amount', t('payAmount')], ['percent', t('payPercent')]]} />
      {s.way === 'equal' && (
        <label className="mb-4 flex items-center gap-3 text-sm font-medium text-slate-700">{t('peopleLeft')}
          <input type="number" min={1} max={50} value={s.people} disabled={disabled} className="w-24 rounded-lg border border-slate-300 bg-white px-3 py-2 text-base"
            onChange={(e) => s.setPeople(Math.min(50, Math.max(1, Math.round(Number(e.target.value)) || 1)))} />
        </label>
      )}
      {s.way === 'items' && ownPieces && (
        <button type="button" disabled={disabled} className="mb-3 min-h-11 rounded-lg border border-emerald-600 bg-white px-4 font-medium text-emerald-800"
          onClick={() => touch(s.setPieces)(ownPieces)}>{t('chooseMine')}</button>
      )}
      {s.way === 'items' && <PiecePicker lines={bill.lines} taken={takenItems(bill)} value={s.pieces} onChange={touch(s.setPieces)} disabled={disabled} />}
      {s.way === 'amount' && <AmountField label={t('amountIn').replace('{currency}', bill.currency)} value={s.typed} onChange={touch(s.setTyped)} disabled={disabled} />}
      {s.tooMuch && <ErrorLine error="errMoreThanLeft" />}
      {s.way === 'percent' && <AmountField label={t('percentOfRest')} value={s.typed} onChange={touch(s.setTyped)} disabled={disabled} />}
      {s.error && <ErrorLine error={s.error} />}
      {s.way !== 'all' && <p className="mb-4 text-lg">{shareLabel}: <strong data-testid="share">{s.share === null ? '—' : formatMoney(s.share, bill.currency)}</strong></p>}
    </>
  )
}

export function TipPicker({ value: tip, currency, disabled, onTouch }: { value: ReturnType<typeof useTip>; currency: string; disabled?: boolean; onTouch?: () => void }) {
  const { t } = useLanguage()
  return (
    <>
      <Choices<Tip | ''> label={t('tip')} value={tip.way} disabled={disabled} onChange={(v) => { onTouch?.(); tip.setWay(v) }}
        options={[['none', t('noTip')], ['5', '5%'], ['10', '10%'], ['15', '15%'], ['20', '20%'], ['percent', t('otherPercent')], ['amount', t('payAmount')]]} />
      {(tip.way === 'percent' || tip.way === 'amount') && (
        <AmountField label={tip.way === 'percent' ? t('tipPercent') : t('tipAmount').replace('{currency}', currency)} value={tip.typed} onChange={tip.setTyped} disabled={disabled} />
      )}
    </>
  )
}
