// What opens when a guest scans the small QR code on a paid receipt.
import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { useLanguage } from '../i18n/useLanguage.ts'
import type { TranslationKey } from '../i18n/translations.ts'
import { Button, Card, Message, Page } from '../components/ui.tsx'
import { pickName } from '../auth/workplaces.ts'
import { menuErrorKey } from '../menu/useAction.ts'
import { isConnectionError } from '../orders/api.ts'
import { reviewPage, type ReviewPage } from '../reviews/api.ts'
import { ReviewForm } from '../reviews/ReviewForm.tsx'

export function ReceiptReview({ supabase, code }: { supabase: SupabaseClient; code: string }) {
  const { t, language } = useLanguage()
  const [page, setPage] = useState<ReviewPage | null>(null)
  const [problem, setProblem] = useState<TranslationKey | null>(null)
  const [tries, setTries] = useState(0)
  useEffect(() => {
    let cancelled = false
    reviewPage(supabase, { key: null, code })
      .then((p) => { if (!cancelled) setPage(p) })
      .catch((err) => { console.error(err); if (!cancelled) setProblem(isConnectionError(err) ? 'notConnected' : menuErrorKey(err)) })
    return () => { cancelled = true }
  }, [supabase, code, tries])
  if (problem) {
    return (
      <Page><Card title={t('guestHello')}>
        <Message kind="error">{t(problem)}</Message>
        <Button block type="button" onClick={() => { setProblem(null); setTries((n) => n + 1) }}>{t('tryAgain')}</Button>
      </Card></Page>
    )
  }
  if (!page) return <Page><p className="text-ink-500">{t('loading')}</p></Page>
  const branch = pickName({ en: page.branch_name_en, ar: page.branch_name_ar }, language)
  return (
    <Page>
      <Card title={pickName({ en: page.brand_name_en, ar: page.brand_name_ar }, language)}>
        <p className="-mt-3 mb-4 text-ink-600">{branch}</p>
        {page.state === 'late' ? <Message kind="info">{t('reviewLate')}</Message>
          : <ReviewForm supabase={supabase} reviewer={{ key: null, code }} page={page} onChange={setPage} />}
      </Card>
    </Page>
  )
}
