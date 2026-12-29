// How a guest's online payment is going. While it is open the page asks the
// server now and then; only the payment company's answer counts.
import { useEffect } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { formatMoney } from '../menu/api.ts'
import { ErrorLine } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { greyButton } from '../org/view.ts'
import { sum } from '../billing/api.ts'
import { checkOnline, isOpenTry, stopOnline, type OnlineTry } from '../billing/online.ts'

const CHECK_EVERY_MS = 10_000

const styles = {
  waiting: 'bg-orange-50 text-orange-950 ring-orange-300', checking: 'bg-orange-50 text-orange-950 ring-orange-300',
  paid: 'bg-emerald-50 text-emerald-950 ring-emerald-300', failed: 'bg-red-50 text-red-950 ring-red-300', returned: 'bg-sky-50 text-sky-950 ring-sky-300',
}

export function OnlineStatus({ supabase, phoneKey, last, refresh }: { supabase: SupabaseClient; phoneKey: string; last: OnlineTry | null; refresh: () => Promise<void> }) {
  const { t } = useLanguage()
  const { error, busy, run } = useAction()
  const openId = last && isOpenTry(last) ? last.id : null
  useEffect(() => {
    if (!openId) return
    let stopped = false
    let timer: ReturnType<typeof setTimeout>
    const ask = async () => {
      if (!document.hidden) {
        try { await checkOnline(supabase, phoneKey, openId) } catch (err) { console.error(err) }
        if (stopped) return
        await refresh()
      }
      if (!stopped) timer = setTimeout(ask, CHECK_EVERY_MS)
    }
    ask()
    return () => { stopped = true; clearTimeout(timer) }
  }, [supabase, phoneKey, openId, refresh])
  if (!last) return null
  return (
    <section role="status" className={`mb-4 rounded-xl p-4 ring-1 ${styles[last.state]}`}>
      <h2 className="text-lg font-semibold">{t(`online_${last.state}`)} · {formatMoney(sum(last.amount, last.tip), last.currency)}</h2>
      <p>{t(`onlineText_${last.state}`)}</p>
      {last.mode !== 'live' && <p className="text-sm font-medium text-violet-800">{t('onlinePracticeNote')}</p>}
      {last.state === 'waiting' && (
        <div className="mt-3 flex flex-wrap gap-2">
          {last.url && <a href={last.url} className="flex min-h-11 items-center rounded-lg bg-brand px-4 font-semibold text-ink-900">{t('onlineContinue')}</a>}
          <button type="button" disabled={busy} className={`${greyButton} min-h-11 bg-white`}
            onClick={() => run(async () => { try { await stopOnline(supabase, phoneKey) } finally { await refresh() } })}>{t('onlineStop')}</button>
        </div>
      )}
      <ErrorLine error={error} />
    </section>
  )
}
