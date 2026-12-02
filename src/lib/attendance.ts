import { useQuery } from '@tanstack/react-query'
import { rpc } from './api'
import { useAuth } from './auth'

export interface GridRow {
  staff_id: string; name: string; branch_id: string; date: string; status: string
  in_at: string | null; out_at: string | null; worked_minutes: number | null; short_minutes: number
  auto_closed: boolean; corrected: boolean; in_photo: string | null; out_photo: string | null; in_accuracy: number | null
}

export const STATUS: Record<string, { label: string; cls: string }> = {
  present: { label: 'Present', cls: 'bg-green-100 text-green-800' },
  present_short: { label: 'Present (short)', cls: 'bg-lime-100 text-lime-800' },
  half_day: { label: 'Half day', cls: 'bg-amber-100 text-amber-800' },
  absent: { label: 'Absent', cls: 'bg-red-100 text-red-700' },
  extra_day: { label: 'Extra day', cls: 'bg-blue-100 text-blue-800' },
  extra_half: { label: 'Extra half', cls: 'bg-sky-100 text-sky-800' },
  leave: { label: 'Leave', cls: 'bg-purple-100 text-purple-800' },
  holiday: { label: 'Holiday', cls: 'bg-purple-100 text-purple-800' },
  off: { label: 'Weekly off', cls: 'bg-gray-100 text-gray-600' },
  open: { label: 'Working', cls: 'bg-emerald-100 text-emerald-800' },
  pending: { label: 'Not in yet', cls: 'bg-gray-100 text-gray-600' },
}

export const timeOf = (iso: string | null) =>
  iso ? new Date(iso).toLocaleTimeString('en-IN', { hour: '2-digit', minute: '2-digit', hour12: true, timeZone: 'Asia/Kolkata' }) : '—'

export const istToday = () => new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Kolkata' })

// "11:00" on a given IST date, as an ISO timestamp
export const istAt = (date: string, hhmm: string) => new Date(`${date}T${hhmm}:00+05:30`).toISOString()

export const minutesText = (m: number) => (m >= 60 ? `${Math.floor(m / 60)} h${m % 60 ? ` ${m % 60} min` : ''}` : `${m} min`)

// Server-computed (my_day): today's lateness and this month's pay cuts for the signed-in person.
// Amounts are paise and null when no salary is set.
export interface MyDay {
  date: string
  kind: 'work' | 'off' | 'holiday' | 'leave'
  shift_start: string; shift_end: string            // "11:00", IST
  grace_minutes: number; overtime_block_minutes: number; overtime_max_minutes: number
  day_rate: number | null
  today: null | {
    date: string; in_at: string; out_at: string | null; status: string; short_minutes: number; auto_closed: boolean
    shift_start: string; shift_end: string
    late_minutes: number; late_cut_minutes: number; late_cut: number | null
    overtime_ok: boolean; overtime_after: string; overtime_minutes: number; overtime_pending: number | null
    cut: number | null
  }
  month: {
    absent: number; half: number; extra: number; short_minutes: number; late_days: number
    cut: number | null; extra_pay: number | null
    overtime_minutes: number; overtime_pending_minutes: number; overtime_pay: number | null
  }
}

// "20:00" → "08:00 pm"
export const clock = (hhmm: string) => timeOf(istAt(istToday(), hhmm))

export const useMyDay = () => {
  const { staff } = useAuth()
  return useQuery({
    queryKey: ['my-day', staff?.id],
    enabled: !!staff,
    staleTime: 60_000,
    queryFn: () => rpc<MyDay>('my_day'),
  })
}
