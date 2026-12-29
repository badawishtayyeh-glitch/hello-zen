// What is in the basket, what it costs, and the Send button.
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Field, Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { greyButton } from '../org/view.ts'
import { formatMoney } from '../menu/api.ts'
import { names } from './api.ts'
import { StepButton } from './DishForm.tsx'
import type { Basket } from './useBasket.ts'

// nameLabel: asks for a name. closed: why nothing can be sent now, if so.
export function BasketView({ basket, nameLabel, closed, sendLabel }: { basket: Basket; nameLabel?: string; closed?: string; sendLabel: string }) {
  const { t, language } = useLanguage()
  const { lines, quote, problem, guestName, sending, unsure, locked } = basket
  return (
    <>
      <div className="min-h-0 overflow-auto">
      <ul className="mb-3 divide-y divide-ink-100">
        {lines.map((l, n) => {
          const dish = basket.dishOf(l)
          const name = pickName(names(l), language)
          const chosen = dish?.option_groups.flatMap((g) => g.options).filter((o) => l.option_ids.includes(o.option_id)) ?? []
          return (
            <li key={l.key} className="flex flex-wrap items-center justify-end gap-x-2 gap-y-1 py-2">
              <div className="min-w-0 grow basis-full sm:basis-0">
                <p className="font-medium">{name}</p>
                {chosen.length > 0 && <p className="text-sm text-ink-600">{chosen.map((o) => pickName(names(o), language)).join(language === 'ar' ? '، ' : ', ')}</p>}
                {l.note && <p className="text-sm font-medium text-orange-900"><bdi>{l.note}</bdi></p>}
              </div>
              <div className="flex shrink-0 items-center gap-1">
                <StepButton label={`${t('oneLess')}: ${name}`} disabled={locked} onClick={() => basket.setQuantity(l, l.quantity - 1)}>−</StepButton>
                <span className="w-7 text-center font-semibold">{l.quantity}</span>
                <StepButton label={`${t('oneMore')}: ${name}`} disabled={locked || l.quantity >= 99} onClick={() => basket.setQuantity(l, l.quantity + 1)}>+</StepButton>
                <span className="w-24 text-end text-sm">{quote && formatMoney(quote.lines[n].line_total, quote.currency)}</span>
              </div>
            </li>
          )
        })}
      </ul>
      {nameLabel && <Field label={nameLabel} value={guestName} maxLength={40} disabled={locked} onChange={(e) => basket.setGuestName(e.target.value)} />}
      {quote && (
        <dl className="mb-3 grid grid-cols-[1fr_auto] gap-y-1 text-sm">
          <dt>{t('subtotal')}</dt><dd className="text-end">{formatMoney(quote.subtotal, quote.currency)}</dd>
          <dt>{t('serviceCharge')} (<span dir="ltr">{quote.service_percent}%</span>)</dt><dd className="text-end">{formatMoney(quote.service_charge, quote.currency)}</dd>
          <dt>{t('salesTax')} (<span dir="ltr">{quote.tax_percent}%</span>)</dt><dd className="text-end">{formatMoney(quote.tax, quote.currency)}</dd>
        </dl>
      )}
      </div>
      <p className="flex justify-between border-t border-ink-200 py-2 font-bold"><span>{t('total')}</span><span>{quote ? formatMoney(quote.total, quote.currency) : '…'}</span></p>
      {closed && !unsure && <Message kind="info">{closed}</Message>}
      {problem && <Message kind="error">{problem.dish && <><bdi>{problem.dish}</bdi>: </>}{t(problem.key)}</Message>}
      {problem && !quote && !unsure && <button type="button" className={`${greyButton} mb-3`} onClick={basket.quoteAgain}>{t('tryAgain')}</button>}
      <Button block type="button" busy={sending} busyLabel={t('sending')} disabled={!quote || Boolean(closed && !unsure)} onClick={basket.send}>{unsure ? t('sendAgain') : sendLabel}</Button>
    </>
  )
}
