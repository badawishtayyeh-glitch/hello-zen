// Stands in for PayTabs' payment page while a company is in practice mode. No
// card and no money: two buttons decide how the payment ends.
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Card, Message, Page } from '../components/ui.tsx'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { sum } from '../billing/api.ts'
import { guestOnline, pressPractice, type OnlineTry } from '../billing/online.ts'
import { savedKey } from '../guest/api.ts'

export function PracticePay({ supabase, id }: { supabase: SupabaseClient; id: string }) {
  const { t } = useLanguage()
  const [key] = useState(savedKey)
  const [payment, setPayment] = useState<OnlineTry | null | undefined>(key ? undefined : null)
  const { error, busy, run } = useAction()
  useEffect(() => {
    if (!key) return
    let cancelled = false
    guestOnline(supabase, key).then((o) => { if (!cancelled) setPayment(o.last?.id === id && o.last.state === 'waiting' ? o.last : null) })
      .catch((err) => { console.error(err); if (!cancelled) setPayment(null) })
    return () => { cancelled = true }
  }, [supabase, key, id])
  const back = () => window.location.replace('/t#bill')
  const press = (pay: boolean) => run(async () => { await pressPractice(supabase, key!, id, pay); back() })
  return (
    <Page>
      <Card title={t('practiceTitle')}>
        <Message kind="info">{t('practiceHelp')}</Message>
        {payment === undefined && <p className="text-ink-500">{t('loading')}</p>}
        {payment === null && <><p className="mb-4">{t('practiceOver')}</p><Button block type="button" onClick={back}>{t('back')}</Button></>}
        {payment && (
          <>
            <p className="mb-6 text-center text-3xl font-bold">{formatMoney(sum(payment.amount, payment.tip), payment.currency)}</p>
            <div className="flex flex-col gap-3">
              <Button block type="button" busy={busy} busyLabel={t('saving')} onClick={() => press(true)}>{t('practicePay')}</Button>
              <Button block type="button" variant="secondary" disabled={busy} onClick={() => press(false)}>{t('practiceRefuse')}</Button>
            </div>
          </>
        )}
        <ErrorLine error={error} />
      </Card>
    </Page>
  )
}
