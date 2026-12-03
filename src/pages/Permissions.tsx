import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'
import { BackLink, Card, Screen } from '../components/ui'
import { rpc } from '../lib/api'
import { ADMIN_ONLY, EVERYONE, PERM_GROUPS, type Perm } from '../lib/permissions'
import { supabase } from '../lib/supabase'

type Role = 'manager' | 'member'
type Matrix = Record<string, boolean>   // "manager:reports" → true
const ROLES: [Role, string][] = [['manager', 'Manager'], ['member', 'Staff']]

function Toggle({ on, label, busy, onChange }: { on: boolean; label: string; busy: boolean; onChange: () => void }) {
  return (
    <button role="switch" aria-checked={on} aria-label={label} disabled={busy} onClick={onChange}
      className={`relative h-8 w-14 shrink-0 rounded-full transition-colors disabled:opacity-60 ${on ? 'bg-green-600' : 'bg-gray-300'}`}>
      <span className={`absolute top-1 size-6 rounded-full bg-white shadow transition-all ${on ? 'left-7' : 'left-1'}`} />
    </button>
  )
}

function List({ title, items, tone }: { title: string; items: string[]; tone: string }) {
  return (
    <Card className="space-y-2">
      <div className="font-semibold">{title}</div>
      <ul className={`space-y-1 text-sm ${tone}`}>{items.map((i) => <li key={i}>• {i}</li>)}</ul>
    </Card>
  )
}

// Admin: switch each power on or off for Managers and for Staff.
export default function Permissions() {
  const qc = useQueryClient()
  const [error, setError] = useState('')
  const matrix = useQuery({
    queryKey: ['role-permissions'],
    queryFn: async () => {
      const { data, error } = await supabase.from('role_permissions').select('role,perm,allowed')
      if (error) throw new Error(error.message)
      return Object.fromEntries((data ?? []).map((r) => [`${r.role}:${r.perm}`, r.allowed])) as Matrix
    },
  })
  const flip = useMutation({
    mutationFn: (v: { role: Role; perm: Perm; allowed: boolean }) => rpc('set_permission', { p_role: v.role, p_perm: v.perm, p_allowed: v.allowed }),
    onMutate: (v) => {
      setError('')
      qc.setQueryData<Matrix>(['role-permissions'], (m) => ({ ...m, [`${v.role}:${v.perm}`]: v.allowed }))
    },
    onError: (e: Error) => { setError(e.message); void qc.invalidateQueries({ queryKey: ['role-permissions'] }) },
  })
  const m = matrix.data

  return (
    <Screen title="Who can do what" back={<BackLink to="/more" />}>
      <p className="px-1 text-sm text-gray-600">
        Switch each power on or off for Managers and for Staff. You (the admin) can always do everything.
        Changes apply the next time they open the app.
      </p>
      {matrix.isError && <p className="text-sm text-red-600">Could not load. Run the 0016_permissions.sql migration in Supabase first.</p>}
      {error && <p className="text-sm text-red-600">{error}</p>}

      {m && PERM_GROUPS.map((g) => (
        <section key={g.title} className="space-y-2">
          <div className="flex items-end justify-between px-1">
            <h2 className="text-xs font-semibold uppercase tracking-wider text-gray-500">{g.title}</h2>
            <div className="flex gap-3 text-xs font-medium text-gray-500">
              {ROLES.map(([, l]) => <span key={l} className="w-14 text-center">{l}</span>)}
            </div>
          </div>
          <div className="overflow-hidden rounded-2xl border bg-white">
            {g.items.map((it) => (
              <div key={it.key} className="flex items-center gap-3 border-b px-4 py-3 last:border-b-0">
                <div className="min-w-0 flex-1">
                  <div className="font-medium">{it.label}</div>
                  <div className="text-xs text-gray-500">{it.detail}</div>
                </div>
                <div className="flex gap-3">
                  {ROLES.map(([role, l]) => {
                    const on = !!m[`${role}:${it.key}`]
                    return <Toggle key={role} on={on} label={`${it.label} for ${l}`} busy={flip.isPending}
                      onChange={() => flip.mutate({ role, perm: it.key, allowed: !on })} />
                  })}
                </div>
              </div>
            ))}
          </div>
        </section>
      ))}

      <List title="Everyone can always" items={EVERYONE} tone="text-gray-700" />
      <List title="Only you (admin)" items={ADMIN_ONLY} tone="text-gray-700" />
    </Screen>
  )
}
