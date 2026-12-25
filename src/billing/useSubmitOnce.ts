// Sends something that must never happen twice, such as a payment. When the
// connection is lost we do not know if it arrived: the same thing is then sent
// again with the same id, and the database recognises it.
import { useState } from 'react'
import type { TranslationKey } from '../i18n/translations.ts'
import { menuErrorKey } from '../menu/useAction.ts'
import { isConnectionError, newId } from '../orders/api.ts'

export function useSubmitOnce<T>({ send, onDone, onRefused }: {
  send: (v: T, id: string) => Promise<void>
  onDone: (v: T) => Promise<void> | void
  onRefused: () => Promise<void> | void   // the database said no: something changed meanwhile
}) {
  const [unsure, setUnsure] = useState<{ v: T; id: string } | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<TranslationKey | null>(null)

  async function run(v: T, id: string) {
    setBusy(true)
    setError(null)
    try {
      await send(v, id)
      setUnsure(null)
      await onDone(v)
    } catch (err) {
      console.error(err)
      const lost = isConnectionError(err)
      setUnsure(lost ? { v, id } : null)
      setError(lost ? 'maybeRecorded' : menuErrorKey(err))
      if (!lost) await onRefused()
    } finally { setBusy(false) }
  }
  return {
    busy, error, unsure: Boolean(unsure),
    submit: (v: T) => run(v, newId()),
    again: () => { if (unsure) run(unsure.v, unsure.id) },
  }
}
