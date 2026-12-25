// Days as "2026-12-25", counted without time zones.
export const PERIODS = ['today', 'yesterday', 'week', 'lastWeek', 'month', 'lastMonth', 'choose'] as const
export type Period = (typeof PERIODS)[number]

export function addDays(day: string, n: number): string {
  const d = new Date(`${day}T00:00:00Z`)
  d.setUTCDate(d.getUTCDate() + n)
  return d.toISOString().slice(0, 10)
}
// The days of a period. Weeks start on Sunday.
export function periodDays(period: Exclude<Period, 'choose'>, today: string): { from: string; to: string } {
  const weekStart = addDays(today, -new Date(`${today}T00:00:00Z`).getUTCDay())
  const monthStart = `${today.slice(0, 8)}01`
  const lastMonthEnd = addDays(monthStart, -1)
  return {
    today: { from: today, to: today },
    yesterday: { from: addDays(today, -1), to: addDays(today, -1) },
    week: { from: weekStart, to: today },
    lastWeek: { from: addDays(weekStart, -7), to: addDays(weekStart, -1) },
    month: { from: monthStart, to: today },
    lastMonth: { from: `${lastMonthEnd.slice(0, 8)}01`, to: lastMonthEnd },
  }[period]
}
export function eachDay(from: string, to: string): string[] {
  const days: string[] = []
  for (let d = from; d <= to; d = addDays(d, 1)) days.push(d)
  return days
}
