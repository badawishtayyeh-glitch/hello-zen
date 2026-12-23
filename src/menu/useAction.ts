// Turning database errors into messages, and a small helper for buttons
// that run one database call and show its error.
import { useState } from 'react'
import type { TranslationKey } from '../i18n/translations.ts'
import { errorKey } from '../org/view.ts'

// The database answers in English; these turn its known messages into
// text in the person's language.
const known: [string, TranslationKey][] = [
  ['products before archiving', 'errCategoryHasProducts'],
  ['cannot be in an archived category', 'errCategoryArchived'],
  ['products_sku_unique_in_brand', 'errSkuTaken'],
  ['at least one active product', 'errNoProducts'],
  ['needs more active options', 'errGroupNeedsOptions'],
  ['different currencies', 'errCurrencies'],
  ['already an open request', 'errOpenRequest'],
  ['already uses the brand price', 'errAlreadyBrandPrice'],
  ['same as the current price', 'errSamePrice'],
  ['start date must be', 'errStartDate'],
  ['Nobody can approve their own', 'errOwnRequest'],
  ['has expired', 'errExpired'],
  ['already closed', 'errClosed'],
  ['needs an Owner or Administrator', 'errNeedsTop'],
  ['must come from a different person', 'errSecondPerson'],
  ['say why you reject', 'errRejectNote'],
  ['no active delegation', 'errNoDelegation'],
  ['delegate to someone who already works', 'errDelegateTo'],
  ['Only an active Administrator', 'errOnlyAdmin'],
  ['approval_delegations_max_30_days', 'errDelegation30'],
  ['approval_rule_managers_one_open', 'errAlreadyManager'],
  // Restaurant setup (Phase 3)
  ['dining_tables_name_once_per_branch', 'errTableName'],
  ["area's tables before archiving", 'errAreaHasTables'],
  ["station's rules before archiving", 'errStationHasRules'],
  ['already has its own stations', 'errStationsExist'],
  ['opening periods overlap', 'errPeriodsOverlap'],
  ['Another special day already', 'errSpecialOverlap'],
  ['special_days_dates_valid', 'datesInvalid'],
  ['Another change is already planned', 'errRatePlanned'],
  ['have already started', 'errRateStarted'],
  ['can start today or later', 'errStartDate'],
]
export function menuErrorKey(err: unknown): TranslationKey {
  const text = `${(err as { message?: string })?.message ?? ''} ${(err as { details?: string })?.details ?? ''}`
  for (const [needle, key] of known) if (text.includes(needle)) return key
  if ((err as { statusCode?: string })?.statusCode === '413') return 'photoTooBig'
  return errorKey(err)
}

// Runs an action and remembers its error, for the many small buttons.
export function useAction() {
  const [error, setError] = useState<TranslationKey | null>(null)
  const [busy, setBusy] = useState(false)
  async function run(fn: () => Promise<void>) {
    setBusy(true)
    setError(null)
    try { await fn() } catch (err) { console.error(err); setError(menuErrorKey(err)) } finally { setBusy(false) }
  }
  return { error, setError, busy, run }
}
