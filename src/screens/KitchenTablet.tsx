// The page a kitchen tablet keeps open, at /kitchen. A manager's code connects
// it once; after that it needs no login. The tablet keeps only its own key,
// which allows kitchen work at one branch and nothing else.
import { useCallback, useEffect, useState, type FormEvent } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Button, Card, Message, Page } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { ErrorLine, inputClass, Pills } from '../menu/ui.tsx'
import { useAction } from '../menu/useAction.ts'
import { pairScreen, screenDishes, screenMoveItems, screenSetSoldOut, screenWork } from '../orders/api.ts'
import { KitchenBoard, type MoveItems } from '../orders/KitchenBoard.tsx'
import { useSound } from '../orders/sound.ts'
import { ConnectionBar, SoldOutList, SoundPicker } from '../orders/ui.tsx'
import { useLive } from '../orders/useLive.ts'

const STORAGE_KEY = 'hello-zen-screen-key'

export function KitchenTablet({ supabase }: { supabase: SupabaseClient }) {
  const [key, setKey] = useState(() => localStorage.getItem(STORAGE_KEY))
  const [stopped, setStopped] = useState(false)
  const connect = (k: string) => { localStorage.setItem(STORAGE_KEY, k); setStopped(false); setKey(k) }
  const forget = useCallback(() => { localStorage.removeItem(STORAGE_KEY); setStopped(true); setKey(null) }, [])
  return (
    <Page>
      {key ? <Connected key={key} supabase={supabase} screenKey={key} onStopped={forget} /> : <PairForm supabase={supabase} stopped={stopped} onPaired={connect} />}
    </Page>
  )
}

function PairForm({ supabase, stopped, onPaired }: { supabase: SupabaseClient; stopped: boolean; onPaired: (key: string) => void }) {
  const { t } = useLanguage()
  const [code, setCode] = useState('')
  const { error, busy, run } = useAction()
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => onPaired((await pairScreen(supabase, code)).key)) }
  return (
    <Card title={t('connectScreen')}>
      {stopped && <Message kind="info">{t('screenDisconnected')}</Message>}
      <p className="mb-4 text-slate-600">{t('connectScreenHelp')}</p>
      <form onSubmit={submit}>
        <label className="mb-4 block"><span className="mb-1 block text-sm font-medium text-slate-700">{t('pairingCode')}</span>
          <input dir="ltr" required autoFocus autoComplete="off" autoCapitalize="characters" spellCheck={false} maxLength={12}
            className={`${inputClass} text-center text-2xl font-bold uppercase tracking-[0.25em]`} value={code} onChange={(e) => setCode(e.target.value)} />
        </label>
        <ErrorLine error={error} />
        <Button type="submit" busy={busy}>{t('connect')}</Button>
      </form>
    </Card>
  )
}

// Keeps the tablet's display on while the page is visible.
function useStayAwake() {
  useEffect(() => {
    let lock: { release: () => Promise<void> } | undefined
    let gone = false
    const ask = () => {
      if (document.visibilityState !== 'visible') return
      navigator.wakeLock?.request('screen').then((l) => { if (gone) l.release(); else lock = l }).catch(() => {})
    }
    ask()
    document.addEventListener('visibilitychange', ask)
    return () => { gone = true; document.removeEventListener('visibilitychange', ask); lock?.release().catch(() => {}) }
  }, [])
}

function Connected({ supabase, screenKey, onStopped }: { supabase: SupabaseClient; screenKey: string; onStopped: () => void }) {
  const { t, language } = useLanguage()
  const [view, setView] = useState<'work' | 'soldOut'>('work')
  const { sound, choose, silenced } = useSound()
  const load = useCallback(() => screenWork(supabase, screenKey), [supabase, screenKey])
  const { data, offline, error, refresh } = useLive(load)
  const dishes = useCallback(() => screenDishes(supabase, screenKey), [supabase, screenKey])
  useStayAwake()
  // The key was stopped by a manager. Any other trouble keeps the key.
  const refused = ((error as { message?: string } | null)?.message ?? '').includes('This screen is not connected')
  useEffect(() => { if (refused) onStopped() }, [refused, onStopped])

  const move: MoveItems = async (ids, from, to) => { try { await screenMoveItems(supabase, screenKey, ids, from, to) } finally { await refresh() } }
  if (!data) return <div><ConnectionBar offline={offline} /><p className="text-slate-500">{t('loading')}</p></div>
  const place = [
    pickName({ en: data.branch_name_en, ar: data.branch_name_ar }, language),
    data.station_id ? pickName({ en: data.station_name_en, ar: data.station_name_ar }, language) : t('allStations'),
  ]
  return (
    <div className="-mt-6 w-full">
      <ConnectionBar offline={offline} />
      <div className="flex flex-wrap items-center justify-between gap-x-6 gap-y-2">
        <h1 className="mb-3 text-2xl font-bold">{place.map((p, i) => <span key={i}>{i > 0 && ' · '}<bdi>{p}</bdi></span>)}</h1>
        <Pills value={view} onChange={setView} options={[['work', t('tabKitchen')], ['soldOut', t('soldOut')]]} />
        <div className="mb-3"><SoundPicker sound={sound} silenced={silenced} onChange={choose} /></div>
      </div>
      {error !== null && !refused && <Message kind="error">{t('somethingWentWrong')}</Message>}
      {/* Hidden rather than removed, so new orders still ring while marking dishes. */}
      <div hidden={view !== 'work'}>
        <KitchenBoard items={data.items} now={Date.parse(data.now)} showStations={!data.station_id} canMove onMove={move} sound={sound} />
      </div>
      {view === 'soldOut' && <div className="mx-auto max-w-2xl"><SoldOutList load={dishes} canEdit onSet={(x, v) => screenSetSoldOut(supabase, screenKey, x, v)} /></div>}
    </div>
  )
}
