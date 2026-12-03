import { useQuery } from '@tanstack/react-query'
import { supabase } from './supabase'
import type { Branch, Category, Client, Service, Staff } from './types'

// Call a Postgres function; money and permission rules live there.
export async function rpc<T = unknown>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await supabase.rpc(fn, args)
  if (error) throw new Error(error.message)
  return data as T
}

export const useCatalogue = () =>
  useQuery({
    queryKey: ['catalogue'],
    staleTime: 5 * 60_000,
    queryFn: async () => {
      const [c, s] = await Promise.all([
        supabase.from('service_categories').select('*').order('sort'),
        supabase.from('services').select('*').order('sort'),
      ])
      if (c.error) throw c.error
      if (s.error) throw s.error
      return { categories: c.data as Category[], services: s.data as Service[] }
    },
  })

export const useTeam = () =>
  useQuery({
    queryKey: ['team'],
    queryFn: async () =>
      (await supabase.from('staff').select('*').eq('status', 'active').order('name')).data as Staff[],
  })

export const useBranches = () =>
  useQuery({
    queryKey: ['branches'],
    queryFn: async () => (await supabase.from('branches').select('*').order('code')).data as Branch[],
  })

export interface ClientCardData {
  balance: number
  prime_until: string | null
}
export interface HistoryRow { service_name: string; price: number; qty: number; billed_on: string; branch_code: string }

export const useClientCard = (client?: Client | null) =>
  useQuery({
    queryKey: ['client-card', client?.id],
    enabled: !!client,
    queryFn: async () => {
      const [card, history] = await Promise.all([
        rpc<ClientCardData[]>('client_card', { p_client: client!.id }),
        rpc<HistoryRow[]>('client_history', { p_client: client!.id, p_limit: 3 }),
      ])
      return { card: card[0], history }
    },
  })

export const useBirthdayPct = () =>
  useQuery({
    queryKey: ['birthday-pct'],
    staleTime: 5 * 60_000,
    queryFn: async () =>
      Number((await supabase.from('settings').select('value').eq('key', 'birthday_discount_pct').maybeSingle()).data?.value ?? 20),
  })

// Prime discount rates (percent) and the bill size it starts above (paise). See 0017_no_stacked_offers.sql.
export const usePrimeRules = () =>
  useQuery({
    queryKey: ['prime-rules'],
    staleTime: 5 * 60_000,
    queryFn: async () => {
      const { data } = await supabase.from('settings').select('key,value')
        .in('key', ['prime_hair_pct', 'prime_skin_pct', 'prime_product_pct', 'prime_min_bill_paise'])
      const m = Object.fromEntries((data ?? []).map((r) => [r.key, Number(r.value)]))
      return { hair: m.prime_hair_pct ?? 10, skin: m.prime_skin_pct ?? 20, product: m.prime_product_pct ?? 10, minBill: m.prime_min_bill_paise ?? 25000 }
    },
  })

export const useProducts = () =>
  useQuery({
    queryKey: ['products'],
    staleTime: 5 * 60_000,
    queryFn: async () => (await supabase.from('products').select('*').order('name')).data as import('./types').Product[],
  })

export const useStock = (branch: string | null, enabled = true) =>
  useQuery({
    queryKey: ['stock', branch],
    enabled,
    queryFn: () => rpc<import('./types').StockRow[]>('stock_levels', { p_branch: branch }),
  })
