// Turning database errors into messages, and a small helper for buttons
// that run one database call and show its error.
import { useState } from 'react'
import type { TranslationKey } from '../i18n/translations.ts'
import { errorKey } from '../org/view.ts'

// The database answers in English; these turn its known messages into
// text in the person's language.
const known: [string, TranslationKey][] = [
  ['A report covers 1 day', 'errReportDays'],
  ['scheduled_reports_once', 'errReportTwice'],
  ['at most 10 scheduled reports', 'errReportsMax'],
  ['timer_no_function', 'timerNoFunction'],
  ['Too many tries. Wait a little', 'errTooManyTests'],
  // Reviews (Phase 6), before shorter texts such as 'already closed'
  ['This case is already closed', 'errCaseClosed'],
  ['not a phone number', 'errReviewPhone'],
  ['can be reviewed for 7 days', 'reviewLate'],
  ['already has many reviews', 'errReviewMany'],
  ['review_links_url_valid', 'errLinkUrl'],
  ['review_links_once', 'errLinkTwice'],
  ['at most 3 public', 'errLinksMax'],
  ['end date must be in the future', 'errHandoverPast'],
  ['already has the review work', 'errHandoverTwice'],
  ['Choose a Brand Manager', 'errHandoverWho'],
  // Bills and payments (Phase 5), before shorter texts such as 'already closed'
  ['bill is already closed', 'errBillClosed'],
  ['online_in_progress', 'errOnlineNow'],
  ['online_off', 'errOnlineOff'],
  ['online_no_page', 'errOnlineNoPage'],
  ['online_again', 'errOnlineAgain'],
  ['online_account', 'errOnlineAccount'],
  ['refund is still on its way', 'errRefundOnWay'],
  ['company in Jordan with its tax number', 'errTaxNumber'],
  ['Both JoFotara keys', 'errTaxKeys'],
  ['tax_settings_income_source_check', 'errIncomeSource'],
  ['tax_settings_complete', 'errIncomeSource'],
  ['This bill is closed. Make a refund', 'errBillClosed'],
  ['cash session is already closed', 'errDrawerClosed'],
  ['cash session of this payment is closed', 'errDrawerClosed'],
  ['cash session is already open', 'errDrawerOpen'],
  ['Open your cash session first', 'errNoOpenDrawer'],
  ['The bill has changed', 'errBillChanged'],
  ['bill can no longer be changed', 'errBillFixed'],
  ['Less than this is left to pay', 'errMoreThanLeft'],
  ['more than what is left of this dish', 'errDishPaid'],
  ['on a bill that is being paid', 'errItemBilled'],
  ['discount is above your limit', 'errDiscountLimit'],
  ['discount is more than the price', 'errDiscountTooBig'],
  ['not a valid discount', 'errAmount'],
  ['not a valid amount', 'errAmount'],
  ['percentages must be above 0', 'errPercents'],
  ['Only a manager can undo', 'errOnlyManagerUndo'],
  ['more than was paid this way', 'errPaidThisWay'],
  ['more than the tip', 'errTipTooBig'],
  ['nothing to give back', 'errNothingBack'],
  ['Undo the payments of this bill', 'errUndoFirst'],
  ['still has a bill to pay', 'errTableHasBill'],
  ['not on a bill yet', 'errTableNoBill'],
  ['already on another bill', 'errOrderOnBill'],
  ['nothing left to put on a bill', 'errNothingToBill'],
  ['This order is already paid', 'errAlreadyPaid'],
  ['billing_settings_manager_not_less', 'errLimits'],
  ['code is wrong or has expired', 'errPairCode'],   // before the shorter 'has expired'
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
  // Orders and the kitchen (Phase 4)
  ['Prices have changed', 'errPricesChanged'],
  ['chosen dish is sold out', 'errDishSoldOut'],
  ['chosen option is sold out', 'errOptionSoldOut'],
  ['dish is not on the menu', 'errDishNotOnMenu'],
  ['is not offered with this dish', 'errOptionsChanged'],
  ['Too few or too many options', 'errOptionsChanged'],
  ['published in another currency', 'errMenuCurrency'],
  ['table is out of use', 'errTableOutOfUse'],
  ['no service charge and tax rates', 'errNoRates'],
  ['other table already has guests', 'errTableTaken'],
  ['are not served yet', 'errNotServedYet'],
  ['table was already freed', 'errAlreadyFreed'],
  ['Someone else already changed', 'errSomeoneFaster'],
  ['started this item. Please ask our staff', 'guestErrStarted'],   // before the staff's version
  ['kitchen has already started', 'errKitchenStarted'],
  ['This order is closed', 'errOrderClosed'],
  ['Free this table before', 'errFreeBeforeArchive'],
  ['kitchen screen shows this station', 'errStationHasScreen'],
  ['still has items to finish', 'errStationBusy'],
  // Counters
  ['pager_counters_name_once_per_branch', 'errCounterName'],
  ['counter still has orders', 'errCounterBusy'],
  ['The amount has changed', 'errAmountChanged'],
  ['This order was cancelled', 'errOrderCancelled'],
  ['counter is closed', 'guestCounterClosed'],
  ['pay for your orders at the counter first', 'guestErrUnpaid'],
  ['already paid. Please ask our staff', 'guestErrPaid'],
  ['Too many tries', 'guestErrTries'],
  // Guests
  ['Ordering is not possible right now', 'guestErrNotNow'],
  ['Too many orders in a short time', 'guestErrTooMany'],
  ['Too many phones have scanned', 'guestErrTooManyPhones'],
  ['This order is too large', 'guestErrTooLarge'],
  ['code does not work', 'guestErrBadCode'],
  ['scan the code on your table again', 'guestEnded'],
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
