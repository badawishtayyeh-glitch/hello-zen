// The web address inside a table's QR code, and the QR picture itself.
import qrcode from 'qrcode-generator'

// VITE_GUEST_URL is the final public address, such as https://hello-zen.com.
// Until it is set, cards point at wherever the app runs now and say "TEST".
const guestUrl = import.meta.env.VITE_GUEST_URL?.trim().replace(/\/+$/, '') || ''
export const isTestAddress = !guestUrl

// Only the random code: nothing about the table or the restaurant.
export const tableAddress = (code: string) => `${guestUrl || window.location.origin}/t/${code}`

// On a paid receipt: opens the review page of that visit.
export const reviewAddress = (code: string) => `${guestUrl || window.location.origin}/r/${code}`
export function receiptCode(path: string): string | null {
  return /^\/r\/([0-9a-f]{32})\/?$/.exec(path)?.[1] ?? null
}

// The code in the address when a guest opened a table link, otherwise null.
export function scannedCode(path: string): string | null {
  return /^\/t\/([0-9a-f]{32})\/?$/.exec(path)?.[1] ?? null
}

// Also without a code: the guest page takes it away once it was used.
export const isGuestPage = (path: string) => /^\/t\/?$/.test(path) || scannedCode(path) !== null

// The dark squares as one SVG path, plus the size in squares.
export function qrPath(text: string): { size: number; path: string } {
  const qr = qrcode(0, 'M')   // 0 = smallest size that fits; M = still readable with some damage
  qr.addData(text)
  qr.make()
  const size = qr.getModuleCount()
  let path = ''
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) if (qr.isDark(y, x)) path += `M${x} ${y}h1v1h-1z`
  return { size, path }
}
