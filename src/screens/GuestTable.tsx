// What a guest sees after scanning a table's QR code, until ordering arrives
// in Phase 4. It says nothing about the restaurant or whether the code is real.
import { useLanguage } from '../i18n/useLanguage.ts'
import { Card, Page } from '../components/ui.tsx'

export function GuestTable() {
  const { t } = useLanguage()
  return <Page><Card title={t('guestNotYet')}><p className="text-slate-600">{t('guestAskStaff')}</p></Card></Page>
}
