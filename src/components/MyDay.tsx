import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { clock, istAt, minutesText, STATUS, timeOf, useMyDay } from '../lib/attendance'
import { rupees } from '../lib/format'
import { Card } from './ui'

const OFF_TEXT = {
  off: 'Today is your weekly off. Working today earns an extra day.',
  holiday: 'Today is a salon holiday.',
  leave: 'You are on paid leave today.',
}

const addMinutes = (hhmm: string, m: number) => {
  const [h, mm] = hhmm.split(':').map(Number)
  const t = h * 60 + mm + m
  return `${String(Math.floor(t / 60) % 24).padStart(2, '0')}:${String(t % 60).padStart(2, '0')}`
}

// Minutes since the shift started, ticking while the person has not checked in yet
function useMinutesLate(start: string | null) {
  const calc = () => (start ? Math.floor((Date.now() - new Date(start).getTime()) / 60000) : 0)
  const [m, setM] = useState(calc)
  useEffect(() => {
    if (!start) return
    setM(calc())
    const t = setInterval(() => setM(calc()), 30_000)
    return () => clearInterval(t)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [start])
  return m
}

// Shown inside the check-in card: lateness, what it costs, and overtime.
export function TodayNote() {
  const { data: d } = useMyDay()
  const t = d?.today ?? null
  const waiting = !!d && d.kind === 'work' && !t
  const late = useMinutesLate(waiting ? istAt(d.date, d.shift_start) : null)
  if (!d) return null

  if (!t) {
    if (d.kind !== 'work') return <p className="text-center text-sm text-gray-500">{OFF_TEXT[d.kind]}</p>
    const freeUntil = clock(addMinutes(d.shift_start, d.grace_minutes))
    if (late > d.grace_minutes) {
      return <p className="text-center text-sm font-semibold text-red-600">You are {minutesText(late)} late. Your salary will be adjusted accordingly.</p>
    }
    if (late > 0) return <p className="text-center text-sm font-semibold text-amber-700">Your shift started at {clock(d.shift_start)}. Check in by {freeUntil} to avoid a pay cut.</p>
    return <p className="text-center text-sm text-gray-500">Your shift is {clock(d.shift_start)} to {clock(d.shift_end)}.</p>
  }

  const overtime = t.overtime_minutes > 0
    ? <p className="text-blue-700">Overtime {minutesText(t.overtime_minutes)} approved.</p>
    : t.overtime_pending
      ? <p className="text-blue-700">Overtime {minutesText(t.overtime_pending)} sent to the admin for approval.</p>
      : null

  if (!t.out_at) {
    const otFrom = t.late_minutes > 0 ? timeOf(t.overtime_after) : clock(t.shift_end)
    return (
      <div className="space-y-1 text-center text-sm">
        {t.late_cut_minutes > 0
          ? <p className="text-base font-semibold text-red-600">{minutesText(t.late_minutes)} late · {t.late_cut ? rupees(t.late_cut) : minutesText(t.late_cut_minutes)} cut</p>
          : t.late_minutes > 0
            ? <p className="text-base font-semibold text-amber-700">{minutesText(t.late_minutes)} late · no cut</p>
            : <p className="text-base font-semibold text-green-700">On time ✓</p>}
        <p className="text-gray-600">Shift ends <b>{clock(t.shift_end)}</b>{t.overtime_ok && <> · overtime after <b>{otFrom}</b></>}</p>
        <details className="text-gray-500">
          <summary className="cursor-pointer text-violet-700">How cuts and overtime work</summary>
          <ul className="mt-1 space-y-0.5 text-left">
            <li>• Late more than {d.grace_minutes} min: every minute after that is cut.</li>
            <li>• Leaving before {clock(t.shift_end)}: cut in 15-minute blocks.</li>
            {t.overtime_ok && <li>• Overtime: every full {d.overtime_block_minutes} min after {otFrom} is paid, up to {minutesText(d.overtime_max_minutes)} a day, once the admin approves.{t.late_minutes > 0 && ' (Late time is made up first.)'}</li>}
          </ul>
        </details>
      </div>
    )
  }

  const cut = t.cut ?? 0
  return (
    <div className="space-y-1 text-center text-sm">
      {cut > 0
        ? <p className="font-semibold text-red-600">{STATUS[t.status]?.label ?? t.status}{t.short_minutes > 0 && `, ${minutesText(t.short_minutes)} cut`} · {rupees(cut)} cut today</p>
        : t.status === 'present' || t.status.startsWith('extra')
          ? <p className="font-semibold text-green-700">{STATUS[t.status]?.label}. No pay cut today.</p>
          : <p className="text-gray-600">{STATUS[t.status]?.label ?? t.status}{t.short_minutes > 0 && `, ${minutesText(t.short_minutes)} cut`}</p>}
      {overtime}
    </div>
  )
}

// Home screen card: what lateness and absences have cost, and overtime earned, so far this month.
export function MonthCuts() {
  const { data: d } = useMyDay()
  if (!d) return null
  const m = d.month
  const parts = [
    `${m.late_days} late check-in${m.late_days === 1 ? '' : 's'}`,
    m.absent > 0 && `${m.absent} absent`,
    m.half > 0 && `${m.half} half day${m.half === 1 ? '' : 's'}`,
    m.short_minutes > 0 && `${minutesText(m.short_minutes)} cut`,
  ].filter(Boolean)
  const clean = (m.cut ?? 0) === 0 && m.late_days === 0
  return (
    <Link to="/attendance/me" className="block">
      <Card className="space-y-1">
        <div className="flex items-baseline justify-between gap-3">
          <span className="text-sm text-gray-500">This month</span>
          <span className="text-sm text-violet-700">See days ›</span>
        </div>
        {m.cut !== null && (
          <div className={`text-2xl font-bold ${m.cut > 0 ? 'text-red-600' : 'text-green-700'}`}>
            {m.cut > 0 ? `${rupees(m.cut)} cut from salary` : 'No pay cut so far'}
          </div>
        )}
        <div className={`text-sm ${clean ? 'text-green-700' : 'text-gray-600'}`}>{parts.join(' · ')}</div>
        {m.overtime_minutes > 0 && (
          <div className="text-sm text-blue-700">+{m.overtime_pay !== null ? `${rupees(m.overtime_pay)} ` : ''}overtime ({minutesText(m.overtime_minutes)})</div>
        )}
        {m.overtime_pending_minutes > 0 && <div className="text-sm text-gray-500">{minutesText(m.overtime_pending_minutes)} overtime waiting for approval</div>}
        {!!m.extra_pay && <div className="text-sm text-blue-700">+{rupees(m.extra_pay)} for extra days worked</div>}
      </Card>
    </Link>
  )
}
