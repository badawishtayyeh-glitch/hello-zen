// Cash drawers: a cashier's own, and for managers everyone's, together with
// the money and tips of the day. A cashier counts before the app says what
// should be there.
import { useCallback, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Message } from '../components/ui.tsx'
import { greyButton, redButton } from '../org/view.ts'
import { formatMoney } from '../menu/api.ts'
import { ConnectionBar } from '../orders/ui.tsx'
import { useLive } from '../orders/useLive.ts'
import { closeDrawer, loadDayMoney, loadDrawers, loadMyDrawer, minus, moveCash, openDrawer, type Drawer, type DrawerRow } from '../billing/api.ts'
import { Row } from '../billing/PayPanel.tsx'
import { ReasonForm } from '../billing/ui.tsx'
import { cashierName, formatTime } from '../billing/view.ts'
import type { Can } from './BillView.tsx'

export function CashDrawers({ supabase, branchId, can }: { supabase: SupabaseClient; branchId: string; can: Can }) {
  const { t } = useLanguage()
  const own = can('payments.take'), all = can('cash_sessions.view')
  const load = useCallback(async () => {
    const [mine, drawers, day] = await Promise.all([own ? loadMyDrawer(supabase, branchId) : null, all ? loadDrawers(supabase, branchId) : null, all ? loadDayMoney(supabase, branchId) : null])
    return { mine, drawers, day }
  }, [supabase, branchId, own, all])
  const { data, offline, error, refresh } = useLive(load)
  if (error && !data) return <Message kind="error">{t('somethingWentWrong')}</Message>
  if (!data) return <><ConnectionBar offline={offline} /><p className="text-slate-500">{t('loading')}</p></>
  return (
    <div>
      {own && <MyDrawer key={branchId} supabase={supabase} branchId={branchId} drawer={data.mine} refresh={refresh} />}
      {data.day && (
        <section className="mb-6 max-w-xl rounded-xl p-4 ring-1 ring-slate-200">
          <h2 className="mb-2 text-lg font-semibold">{t('moneyToday')}</h2>
          <dl>
            {data.day.methods.map((m) => (
              <Row key={m.method} label={t(`method_${m.method}`) + (Number(m.refunded) > 0 ? ` (${t('afterRefunds')})` : '')} value={formatMoney(minus(m.paid, m.refunded), data.day!.currency)} />
            ))}
            <Row strong label={t('tipsToday')} value={formatMoney(data.day.tips, data.day.currency)} />
          </dl>
          <p className="mt-2 text-sm text-slate-600">{t('tipsHelp')}</p>
        </section>
      )}
      {data.drawers && (
        <section>
          <h2 className="mb-2 text-lg font-semibold">{t('allDrawers')}</h2>
          {!data.drawers.length && <p className="rounded-xl bg-slate-50 p-4 text-center text-slate-600">{t('noDrawers')}</p>}
          <ul className="grid items-start gap-3 md:grid-cols-2">
            {data.drawers.map((d) => <DrawerCard key={d.id} supabase={supabase} drawer={d} isMine={d.id === data.mine?.id} canClose={can('cash_sessions.manage')} refresh={refresh} />)}
          </ul>
        </section>
      )}
    </div>
  )
}

function Result({ drawer }: { drawer: Drawer }) {
  const { t } = useLanguage()
  const money = (v: number | null) => formatMoney(v, drawer.currency)
  const off = Number(drawer.difference)
  return (
    <dl>
      <Row label={t('counted')} value={money(drawer.counted)} />
      <Row label={t('expected')} value={money(drawer.expected)} />
      <div className={off ? 'text-red-800' : 'text-emerald-800'}><Row strong label={t(off < 0 ? 'missingCash' : off > 0 ? 'extraCash' : 'cashMatches')} value={money(Math.abs(off))} /></div>
    </dl>
  )
}

function Movements({ drawer }: { drawer: Drawer }) {
  const { t } = useLanguage()
  return <>{drawer.movements.map((m, i) => <Row key={i} label={`${t(m.kind === 'in' ? 'cashIn' : 'cashOut')}: ${m.reason}`} value={formatMoney(m.kind === 'in' ? m.amount : -m.amount, drawer.currency)} />)}</>
}

function MyDrawer({ supabase, branchId, drawer, refresh }: { supabase: SupabaseClient; branchId: string; drawer: Drawer | null; refresh: () => Promise<void> }) {
  const { t, language } = useLanguage()
  const [part, setPart] = useState<'in' | 'out' | 'close' | null>(null)
  const [closed, setClosed] = useState<Drawer | null>(null)
  const act = (fn: () => Promise<void>) => async () => { try { await fn(); setPart(null) } finally { await refresh() } }
  return (
    <section className="mb-6 max-w-xl rounded-xl p-4 ring-1 ring-slate-200" aria-label={t('myDrawer')}>
      <h2 className="mb-2 text-lg font-semibold">{t('myDrawer')}</h2>
      {closed && !drawer && <div className="mb-4 rounded-xl bg-slate-50 p-3"><p className="mb-2 font-semibold">{t('drawerClosed')}</p><Result drawer={closed} /></div>}
      {!drawer && (
        <ReasonForm help={t('openDrawerHelp')} amountLabel={t('openingFloatPlain')} submitLabel={t('openDrawer')}
          onSubmit={(_, amount) => act(async () => { await openDrawer(supabase, branchId, amount); setClosed(null) })()} />
      )}
      {drawer && (
        <>
          <p className="mb-2 text-sm text-slate-600">{t('openSince').replace('{time}', formatTime(drawer.opened_at, language))}</p>
          <dl><Row label={t('openingFloatPlain')} value={formatMoney(drawer.opening_float, drawer.currency)} /><Movements drawer={drawer} /></dl>
          {part === null && (
            <div className="mt-3 flex flex-wrap gap-2">
              <button type="button" className={`${greyButton} min-h-11`} onClick={() => setPart('in')}>{t('cashIn')}</button>
              <button type="button" className={`${greyButton} min-h-11`} onClick={() => setPart('out')}>{t('cashOut')}</button>
              <button type="button" className={`${redButton} min-h-11`} onClick={() => setPart('close')}>{t('countAndClose')}</button>
            </div>
          )}
          {(part === 'in' || part === 'out') && (
            <ReasonForm key={part} amountLabel={t('amountIn').replace('{currency}', drawer.currency)} reasonLabel={t('reasonNeeded')} submitLabel={t(part === 'in' ? 'cashIn' : 'cashOut')} onCancel={() => setPart(null)}
              onSubmit={(reason, amount) => act(() => moveCash(supabase, drawer.id, part, amount, reason))()} />
          )}
          {part === 'close' && (
            <ReasonForm help={t('countHelp')} amountLabel={t('countedAmount')} reasonLabel={t('noteOptional')} reasonRequired={false} submitLabel={t('closeDrawer')} onCancel={() => setPart(null)}
              onSubmit={(note, amount) => act(async () => setClosed(await closeDrawer(supabase, drawer.id, amount, note)))()} />
          )}
        </>
      )}
    </section>
  )
}

function DrawerCard({ supabase, drawer, isMine, canClose, refresh }: { supabase: SupabaseClient; drawer: DrawerRow; isMine: boolean; canClose: boolean; refresh: () => Promise<void> }) {
  const { t, language } = useLanguage()
  const [closing, setClosing] = useState(false)
  const money = (v: number | null) => formatMoney(v, drawer.currency)
  return (
    <li className={`rounded-xl p-3 ring-1 ${drawer.closed_at ? 'ring-slate-200' : 'bg-emerald-50 ring-emerald-300'}`}>
      <p className="font-semibold"><bdi>{cashierName(drawer, language)}</bdi>{!drawer.closed_at && <> · {t('drawerOpen')}</>}</p>
      <p className="mb-2 text-sm text-slate-600">{formatTime(drawer.opened_at, language)}{drawer.closed_at && <> – {formatTime(drawer.closed_at, language)}</>}</p>
      <dl><Row label={t('openingFloatPlain')} value={money(drawer.opening_float)} /><Movements drawer={drawer} /></dl>
      {/* Nobody is told what their own drawer should hold before they count. */}
      {!drawer.closed_at && !isMine && <dl><Row strong label={t('expected')} value={money(drawer.expected)} /></dl>}
      {drawer.closed_at && <Result drawer={drawer} />}
      {drawer.note && <p className="mt-1 text-sm"><bdi>{drawer.note}</bdi></p>}
      {!drawer.closed_at && !isMine && canClose && !closing && <button type="button" className={`${redButton} mt-2 bg-white`} onClick={() => setClosing(true)}>{t('countAndClose')}</button>}
      {closing && !drawer.closed_at && (
        <ReasonForm help={t('closeForOther')} amountLabel={t('countedAmount')} reasonLabel={t('noteOptional')} reasonRequired={false} submitLabel={t('closeDrawer')} onCancel={() => setClosing(false)}
          onSubmit={async (note, amount) => { try { await closeDrawer(supabase, drawer.id, amount, note); setClosing(false) } finally { await refresh() } }} />
      )}
    </li>
  )
}
