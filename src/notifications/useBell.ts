// Reads this person's notifications every minute.
import { useCallback, useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { loadBell, type Bell as BellData } from './api.ts'

const EVERY_MS = 60_000

// Kept by the App: the bell itself is drawn anew whenever another screen opens.
export type BellState = ReturnType<typeof useBell>
export function useBell(supabase: SupabaseClient, wanted: boolean) {
  const [bell, setBell] = useState<BellData | null>(null)
  const [older, setOlder] = useState<BellData | null>(null)   // pages after the first
  const refresh = useCallback(async () => setBell(await loadBell(supabase)), [supabase])
  useEffect(() => {
    if (!wanted) return
    // The bell must never disturb the work: without an answer it keeps quiet.
    const ask = () => { if (!document.hidden) refresh().catch((err) => console.error(err)) }
    ask()
    const timer = setInterval(ask, EVERY_MS)
    document.addEventListener('visibilitychange', ask)
    return () => { clearInterval(timer); document.removeEventListener('visibilitychange', ask); setBell(null); setOlder(null) }
  }, [refresh, wanted])
  return { bell, older, setOlder, refresh }
}
