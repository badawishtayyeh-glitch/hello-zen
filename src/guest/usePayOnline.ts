// Opens the payment page. Pressing again after a lost connection uses the
// same id, so there is never a second page for one payment.
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import { useSubmitOnce } from '../billing/useSubmitOnce.ts'
import { startOnline, type OnlineStart } from '../billing/online.ts'

export function usePayOnline(supabase: SupabaseClient, phoneKey: string, refresh: () => Promise<void>) {
  const { language } = useLanguage()
  return useSubmitOnce<Omit<OnlineStart, 'language'>>({
    send: async (v, id) => {
      window.location.assign(await startOnline(supabase, phoneKey, { ...v, language }, id))
      await new Promise((r) => setTimeout(r, 5000))   // the button rests while the page opens
    },
    onDone: () => {},
    onRefused: refresh,
  })
}
