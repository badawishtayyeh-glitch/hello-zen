// Keeps a screen up to date: asks again every few seconds, and at once when
// the database announces a change at the branch. After a lost connection the
// next answer simply has everything again.
import { useCallback, useEffect, useRef, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { isConnectionError, newId } from './api.ts'

const EVERY_MS = 5000

// "load" must keep its identity between renders (useCallback).
// whileHidden: false = rest while the page is not on the screen (guests' phones).
export function useLive<T>(load: () => Promise<T>, whileHidden = true) {
  const [state, setState] = useState<{ data: T | null; at: number; offline: boolean; error: unknown }>({ data: null, at: 0, offline: false, error: null })
  // Numbers the questions, so a slow old answer never replaces a newer one.
  const asked = useRef(0)
  const shown = useRef(0)

  const refresh = useCallback(async () => {
    const mine = ++asked.current
    try {
      const data = await load()
      if (mine < shown.current) return
      shown.current = mine
      setState({ data, at: Date.now(), offline: false, error: null })
    } catch (err) {
      if (mine < shown.current) return
      shown.current = mine
      const offline = isConnectionError(err)
      if (!offline) console.error(err)
      setState((s) => ({ ...s, offline, error: offline ? null : err }))
    }
  }, [load])

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout>
    let stopped = false
    const loop = async () => {
      if (whileHidden || !document.hidden) await refresh()
      if (!stopped) timer = setTimeout(loop, EVERY_MS)
    }
    loop()
    const back = () => { if (!document.hidden) refresh() }
    window.addEventListener('online', refresh)
    if (!whileHidden) document.addEventListener('visibilitychange', back)
    return () => {
      stopped = true
      clearTimeout(timer)
      window.removeEventListener('online', refresh)
      document.removeEventListener('visibilitychange', back)
      shown.current = asked.current + 1   // answers still on their way belong to the old question
      asked.current += 1
    }
  }, [refresh, whileHidden])

  return { ...state, refresh }
}

// Signed-in staff only: a paired tablet has no login and relies on asking.
export function useBranchChanges(supabase: SupabaseClient, branchId: string, onChange: () => void) {
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined
    // One order writes several lines; answer them with one refresh.
    const soon = () => { clearTimeout(timer); timer = setTimeout(onChange, 200) }
    const channel = supabase.channel(`orders-${branchId}-${newId()}`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'order_events', filter: `branch_id=eq.${branchId}` }, soon)
      .subscribe()
    return () => { clearTimeout(timer); supabase.removeChannel(channel) }
  }, [supabase, branchId, onChange])
}
