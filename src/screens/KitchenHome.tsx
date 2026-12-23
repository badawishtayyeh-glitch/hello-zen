// "Kitchen" tab: the kitchen's work for signed-in staff. Choosing "All
// stations" is the supervisor view, where whole orders can be followed.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { Message } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import type { Org } from '../org/api.ts'
import { BranchPicker, Pills } from '../menu/ui.tsx'
import { loadStations, type Station } from '../setup/api.ts'
import { loadDishes, loadKitchen, moveItems, names, setSoldOut, type SoldOutTarget } from '../orders/api.ts'
import { KitchenBoard, type MoveItems } from '../orders/KitchenBoard.tsx'
import { useSound } from '../orders/sound.ts'
import { ConnectionBar, SoldOutList, SoundPicker } from '../orders/ui.tsx'
import { useBranchChanges, useLive } from '../orders/useLive.ts'

export function KitchenHome({ supabase, customerId, org, perms, readOnly }: {
  supabase: SupabaseClient; customerId: string; org: Org; perms: Set<string>; readOnly: boolean
}) {
  const { t, language } = useLanguage()
  const [branchId, setBranchId] = useState(org.branches[0]?.id ?? '')
  const [stations, setStations] = useState<Station[]>([])
  const [view, setView] = useState('')   // a station's id, empty = all, 'soldOut' = the dishes
  const { sound, choose, silenced } = useSound()
  const brandId = org.branches.find((b) => b.id === branchId)?.brand_id ?? ''
  const can = (p: string) => !readOnly && perms.has(p)

  useEffect(() => {
    let cancelled = false
    loadStations(supabase, { customerId, brandId, branchId }).then((d) => { if (!cancelled) setStations(d.stations) }).catch((err) => console.error(err))
    return () => { cancelled = true }
  }, [supabase, customerId, brandId, branchId])
  const dishes = useCallback(() => loadDishes(supabase, branchId), [supabase, branchId])

  const one = stations.length === 1
  return (
    <div>
      <BranchPicker branches={org.branches} brands={org.brands} value={branchId} onChange={(id) => { setView(''); setStations([]); setBranchId(id) }} />
      <div className="mb-1 flex flex-wrap items-start justify-between gap-2">
        <Pills value={view} onChange={setView} options={[
          ['', t('allStations')], ...(one ? [] : stations.map((s): [string, string] => [s.id, pickName(names(s), language)])), ['soldOut', t('soldOut')],
        ]} />
        <SoundPicker sound={sound} silenced={silenced} onChange={choose} />
      </div>
      {view === 'soldOut'
        ? <SoldOutList key={branchId} load={dishes} canEdit={can('sold_out.manage')} onSet={(x: SoldOutTarget, v) => setSoldOut(supabase, branchId, x, v)} />
        : <Work key={`${branchId} ${view}`} supabase={supabase} branchId={branchId} stationId={view} showStations={!view && !one} canMove={can('kitchen.work')} sound={sound} />}
    </div>
  )
}

function Work({ supabase, branchId, stationId, showStations, canMove, sound }: {
  supabase: SupabaseClient; branchId: string; stationId: string; showStations: boolean; canMove: boolean; sound: ReturnType<typeof useSound>['sound']
}) {
  const { t } = useLanguage()
  const load = useCallback(() => loadKitchen(supabase, branchId, stationId), [supabase, branchId, stationId])
  const { data, at, offline, error, refresh } = useLive(load)
  useBranchChanges(supabase, branchId, refresh)
  const move: MoveItems = async (ids, from, to) => { try { await moveItems(supabase, ids, from, to) } finally { await refresh() } }
  if (error && !data) return <Message kind="error">{t('somethingWentWrong')}</Message>
  return (
    <>
      <ConnectionBar offline={offline} />
      {data ? <KitchenBoard items={data} now={at} showStations={showStations} canMove={canMove} onMove={move} sound={sound} /> : <p className="text-slate-500">{t('loading')}</p>}
    </>
  )
}
