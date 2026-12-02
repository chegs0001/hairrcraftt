import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'
import { rpc } from '../lib/api'
import { clock, minutesText, timeOf } from '../lib/attendance'
import { DAYS, shortDate } from '../lib/format'
import { Button, Card, GhostButton } from './ui'

interface Request {
  id: string; kind: 'overtime' | 'shift' | 'weekly_off' | 'attendance'; date: string
  payload: Record<string, string | number | null>; reason: string | null; created_at: string
  staff_id: string; staff_name: string; salon: string | null; requested_by: string | null
}

const t = (v: unknown) => (typeof v === 'string' && v ? clock(v) : '—')

function describe(r: Request): { title: string; detail: string } {
  const p = r.payload
  switch (r.kind) {
    case 'overtime':
      return { title: `Overtime ${minutesText(Number(p.minutes))}`,
        detail: `${shortDate(r.date)} · checked out ${timeOf(String(p.out_at))}, shift ended ${t(p.shift_end)}` }
    case 'shift':
      return { title: 'New shift', detail: `${t(p.from_start)}–${t(p.from_end)} → ${t(p.start)}–${t(p.end)}` }
    case 'weekly_off':
      return { title: 'New weekly off', detail: `${p.from_day != null ? DAYS[Number(p.from_day)] : 'None'} → ${DAYS[Number(p.day)]}` }
    case 'attendance':
      return { title: `Attendance ${shortDate(r.date)}`, detail: `In ${t(p.from_in)} → ${t(p.in)} · Out ${t(p.from_out)} → ${t(p.out)}` }
  }
}

// Admin Home: everything waiting for a yes or no (overtime, and managers' schedule and attendance changes).
export default function Approvals() {
  const qc = useQueryClient()
  const [error, setError] = useState('')
  const list = useQuery({ queryKey: ['pending-requests'], queryFn: () => rpc<Request[]>('pending_requests') })
  const decide = useMutation({
    mutationFn: (v: { id: string; approve: boolean }) => rpc('decide_request', { p_id: v.id, p_approve: v.approve, p_note: null }),
    onSuccess: () => { setError(''); void qc.invalidateQueries({ queryKey: ['pending-requests'] }) },
    onError: (e: Error) => setError(e.message),
  })
  const items = list.data ?? []

  return (
    <Card className="space-y-3">
      <div className="flex items-baseline justify-between">
        <div className="text-lg font-semibold">Approvals</div>
        {items.length > 0 && <span className="rounded-full bg-red-100 px-2.5 py-0.5 text-sm font-semibold text-red-700">{items.length}</span>}
      </div>
      {list.isSuccess && items.length === 0 && <p className="text-sm text-green-700">Nothing waiting for approval.</p>}
      {items.map((r) => {
        const { title, detail } = describe(r)
        return (
          <div key={r.id} className="space-y-2 border-t pt-3">
            <div>
              <div className="font-medium">{r.staff_name}{r.salon && <span className="text-xs text-gray-400"> {r.salon}</span>} · {title}</div>
              <div className="text-sm text-gray-600">{detail}</div>
              {r.reason && <div className="text-sm text-gray-500">“{r.reason}”</div>}
              {r.requested_by && <div className="text-xs text-gray-400">Asked by {r.requested_by}</div>}
            </div>
            <div className="grid grid-cols-2 gap-2">
              <GhostButton className="min-h-11 text-sm" disabled={decide.isPending} onClick={() => decide.mutate({ id: r.id, approve: false })}>Reject</GhostButton>
              <Button className="min-h-11 text-sm" disabled={decide.isPending} onClick={() => decide.mutate({ id: r.id, approve: true })}>Approve</Button>
            </div>
          </div>
        )
      })}
      {error && <p className="text-sm text-red-600">{error}</p>}
    </Card>
  )
}
