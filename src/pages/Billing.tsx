import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'
import { Link, useParams } from 'react-router-dom'
import { ActionBar, BackLink, Button, Card, inputCls, Screen, Sheet } from '../components/ui'
import { rpc, useBirthdayPct, useBranches, useCatalogue, useClientCard, usePrimeRules } from '../lib/api'
import { isBirthdayToday, rupees, rupeesExact, toPaise } from '../lib/format'
import { receiptText, whatsappLink } from '../lib/receipt'
import { supabase } from '../lib/supabase'
import type { Bill, Visit, VisitLine } from '../lib/types'

export default function Billing() {
  const { id } = useParams()
  const qc = useQueryClient()
  const cat = useCatalogue()
  const prime = usePrimeRules()
  const branches = useBranches()

  const { data } = useQuery({
    queryKey: ['visit', id],
    queryFn: async () => {
      const v = await supabase.from('visits').select('*,clients(*)').eq('id', id!).single()
      const l = await supabase.from('visit_lines').select('*,visit_line_staff(staff_id,share)').eq('visit_id', id!).eq('status', 'active').order('created_at')
      if (v.error) throw v.error
      return { visit: v.data as unknown as Visit, lines: (l.data ?? []) as VisitLine[] }
    },
  })
  const card = useClientCard(data?.visit.clients)
  const fee = useQuery({
    queryKey: ['prime-fee'],
    queryFn: async () => Number((await supabase.from('settings').select('value').eq('key', 'prime_fee_paise').single()).data?.value ?? 0),
  })

  const bdayPct = useBirthdayPct()
  const birthdayPct = bdayPct.data ?? 20
  const [discMode, setDiscMode] = useState<'amt' | 'pct'>('amt')
  const [discIn, setDiscIn] = useState('')
  const [discReason, setDiscReason] = useState('')
  const [sellPrime, setSellPrime] = useState(false)
  const [cash, setCash] = useState('')
  const [upi, setUpi] = useState('')
  const [upiRef, setUpiRef] = useState('')
  const [confirming, setConfirming] = useState(false)
  const [error, setError] = useState('')
  const [done, setDone] = useState<{ bill: Bill; lines: VisitLine[] } | null>(null)

  const close = useMutation({
    mutationFn: async () => {
      const bill = await rpc<Bill>('close_bill', {
        p_visit: id, p_cash: toPaise(Number(cash || 0)), p_upi: toPaise(Number(upi || 0)),
        p_discount: manualDiscount, p_discount_reason: manualDiscount > 0 ? discReason.trim() || null : null,
        p_sell_prime: sellPrime, p_upi_ref: upiRef || null,
      })
      const l = await supabase.from('visit_lines').select('*,visit_line_staff(staff_id,share)').eq('visit_id', id!).eq('status', 'active').order('created_at')
      return { bill, lines: (l.data ?? []) as VisitLine[] }
    },
    onSuccess: (r) => { setDone(r); setConfirming(false); void qc.invalidateQueries({ queryKey: ['open-visits'] }); void qc.invalidateQueries({ queryKey: ['client-card'] }) },
    onError: (e: Error) => { setError(e.message); setConfirming(false) },
  })

  if (!data) return <Screen title="Billing">{null}</Screen>
  const { visit, lines } = data
  const client = visit.clients

  if (done) {
    const salon = branches.data?.find((b) => b.id === visit.branch_id)?.name ?? 'HairrCraftt'
    const text = receiptText({
      salon, billNo: done.bill.bill_no, date: new Date().toISOString(),
      lines: done.lines.filter((l) => l.kind !== 'membership').map((l) => ({ name: l.name, qty: l.qty, total: l.price * l.qty })),
      discount: done.bill.discount, discountReason: done.bill.discount_reason, membershipFee: done.bill.membership_fee, previousDue: done.bill.previous_due,
      paid: done.bill.paid, balanceDue: done.bill.new_due,
    })
    return (
      <Screen title="Bill closed">
        <Card className="space-y-1 text-center">
          <div className="text-sm text-gray-500">Bill number</div>
          <div className="text-2xl font-bold">{done.bill.bill_no}</div>
          <div>Paid {rupees(done.bill.paid)}</div>
          {done.bill.new_due > 0 && <div className="font-semibold text-red-600">Balance due {rupees(done.bill.new_due)}</div>}
        </Card>
        <a href={whatsappLink(client.phone, text)} target="_blank" rel="noreferrer"
          className="flex min-h-12 w-full items-center justify-center rounded-xl bg-green-600 font-semibold text-white">Send on WhatsApp</a>
        <Link to="/" className="flex min-h-12 w-full items-center justify-center rounded-xl border font-medium">Done</Link>
      </Screen>
    )
  }

  // Preview only. The server recalculates every number when the bill is closed (same rules, close_bill).
  const primeNow = !!card.data?.card?.prime_until
  const rules = prime.data ?? { hair: 10, skin: 20, product: 10, minBill: 25000 }
  const svcOf = (l: VisitLine) => (l.kind === 'service' ? cat.data?.services.find((s) => s.id === l.item_id) : undefined)
  const groupOf = (l: VisitLine) => {
    const s = svcOf(l)
    return s && !s.is_package ? cat.data?.categories.find((c) => c.id === s.category_id)?.prime_group ?? 'none' : 'none'
  }
  const primePct = (l: VisitLine) => (l.kind === 'product' ? rules.product : ({ hair: rules.hair, skin: rules.skin, none: 0 } as const)[groupOf(l)])
  const bdayPctOf = (l: VisitLine) => (l.kind === 'service' && !svcOf(l)?.is_package ? birthdayPct : 0)

  const billable = lines.filter((l) => l.kind !== 'membership')
  const subtotal = billable.reduce((n, l) => n + l.price * l.qty, 0)
  const cutTotal = billable.reduce((n, l) => n + Math.max(0, l.list_price - l.price) * l.qty, 0)
  const fullTotal = subtotal + cutTotal

  // One discount per bill, never combined: birthday (used instead of Prime), else Prime above the minimum bill;
  // a staff discount replaces the offer only when it is bigger.
  const birthday = isBirthdayToday(client.birthday)
  const isPrime = primeNow || sellPrime
  const lineOff = (l: VisitLine, pct: number) => Math.round((l.price * l.qty * pct) / 100)
  const bdayTotal = birthday ? billable.reduce((n, l) => n + lineOff(l, bdayPctOf(l)), 0) : 0
  const primeAbove = subtotal > rules.minBill
  const primeTotal = isPrime && primeAbove ? billable.reduce((n, l) => n + lineOff(l, primePct(l)), 0) : 0
  const offerKind: 'birthday' | 'prime' | null = bdayTotal > 0 ? 'birthday' : primeTotal > 0 ? 'prime' : null
  const offer = offerKind === 'birthday' ? bdayTotal : offerKind === 'prime' ? primeTotal : 0
  const manualDiscount = Math.min(subtotal, discMode === 'pct' ? Math.round((subtotal * Number(discIn || 0)) / 10000) * 100 : toPaise(Number(discIn || 0)))
  const useManual = manualDiscount > offer
  const discount = Math.max(manualDiscount, offer)
  const offPerLine = (l: VisitLine) => (useManual || !offerKind ? 0 : lineOff(l, offerKind === 'birthday' ? bdayPctOf(l) : primePct(l)))
  const offerName = offerKind === 'birthday' ? `Birthday ${birthdayPct}%` : 'Prime'
  const totalSaved = cutTotal + discount
  const feeNow = sellPrime ? fee.data ?? 0 : 0
  const balance = card.data?.card?.balance ?? 0
  const payable = Math.max(0, subtotal - discount + feeNow + balance)
  const paid = toPaise(Number(cash || 0)) + toPaise(Number(upi || 0))
  const remaining = payable - paid
  const fullRupees = Math.ceil(payable / 100)   // a % discount can leave paise; round up, the extra stays as credit

  // One line telling staff which offer is used and why the others are not.
  const offerNote = (() => {
    const lost = (what: string, amt: number) => `${what} (${rupees(amt)})`
    if (useManual && offer > 0) return `The extra discount (${rupees(manualDiscount)}) is bigger, so it replaces the ${lost(offerKind === 'birthday' ? 'birthday discount' : 'Prime discount', offer)}. Only one applies.`
    if (manualDiscount > 0 && offer > 0) return `The ${offerKind === 'birthday' ? 'birthday' : 'Prime'} discount (${rupees(offer)}) is bigger, so the extra discount is not used. Only one applies.`
    if (offerKind === 'birthday') return `🎂 Birthday: ${birthdayPct}% off services = ${rupees(offer)}, added automatically.${isPrime ? ' It is used instead of the Prime discount; offers can\'t be combined.' : ''}`
    if (birthday && bdayTotal === 0) return '🎂 Birthday today, but only products or packages are on this bill, so there is no birthday discount.'
    if (offerKind === 'prime') return `Prime discount ${rupees(offer)}: hair ${rules.hair}%, skin ${rules.skin}%, products ${rules.product}%.`
    if (isPrime && !primeAbove) return `Prime discount starts when the bill is above ${rupees(rules.minBill)}.`
    return null
  })()

  return (
    <Screen title="Billing" back={<BackLink to={`/visit/${visit.id}`} />}>
      <Card>
        <div className="font-semibold">{client.name}</div>
        <div className="mt-2 space-y-2 text-sm">
          {billable.map((l) => {
            const full = Math.max(l.list_price, l.price) * l.qty
            const off = offPerLine(l)
            const final = l.price * l.qty - off
            return (
              <div key={l.id}>
                <div className="flex justify-between gap-3">
                  <span>{l.name}{l.qty > 1 && ` ×${l.qty}`}</span>
                  <span className="shrink-0">
                    {final < full && <s className="mr-1.5 text-gray-400">{rupees(full)}</s>}
                    {rupeesExact(final)}
                  </span>
                </div>
                {l.list_price > l.price && <div className="text-xs text-red-600">⚑ Price cut {rupees((l.list_price - l.price) * l.qty)}{l.flag_reason ? ` · ${l.flag_reason}` : ''}</div>}
                {off > 0 && <div className={`text-xs ${offerKind === 'birthday' ? 'text-pink-700' : 'text-violet-700'}`}>
                  {offerName} off{offerKind === 'prime' ? ` (${primePct(l)}%)` : ''} · {rupeesExact(off)}</div>}
              </div>
            )
          })}
        </div>
      </Card>

      <Card className="space-y-3">
        {offerNote && <p className={`rounded-xl p-3 text-sm font-medium ${offerKind === 'birthday' || birthday ? 'bg-pink-50 text-pink-700' : 'bg-violet-50 text-violet-700'}`}>{offerNote}</p>}
        <div className="font-semibold">Extra discount <span className="font-normal text-gray-500">(optional)</span></div>
        <div className="flex gap-2">
          <input className={inputCls} inputMode="numeric" placeholder={discMode === 'amt' ? 'Amount in ₹' : 'Percent of the bill'} value={discIn}
            onChange={(e) => setDiscIn(e.target.value.replace(/\D/g, ''))} />
          <div className="flex shrink-0 overflow-hidden rounded-xl border">
            {(['amt', 'pct'] as const).map((m) => (
              <button key={m} onClick={() => setDiscMode(m)} aria-pressed={discMode === m}
                className={`min-h-12 w-12 text-base font-semibold ${discMode === m ? 'bg-violet-600 text-white' : 'bg-white text-gray-600'}`}>{m === 'amt' ? '₹' : '%'}</button>
            ))}
          </div>
        </div>
        {manualDiscount > 0 && discMode === 'pct' && <p className="text-sm text-gray-600">{discIn}% of {rupees(subtotal)} = <b>{rupees(manualDiscount)} off</b></p>}
        {useManual && <input className={inputCls} placeholder="Why the discount? (shown to the owner)" value={discReason} onChange={(e) => setDiscReason(e.target.value)} />}
        {(fee.data ?? 0) > 0 && (
          <label className="flex min-h-12 items-center gap-3">
            <input type="checkbox" className="size-6" checked={sellPrime} onChange={(e) => setSellPrime(e.target.checked)} />
            {primeNow ? `Renew Prime (${rupees(fee.data ?? 0)})` : `Sell Prime membership (${rupees(fee.data ?? 0)}); the Prime discount applies to this bill too`}
          </label>
        )}
      </Card>

      <Card className="space-y-1 text-sm">
        <Row l="Full price" v={rupees(fullTotal)} />
        {cutTotal > 0 && <Row l="⚑ Price cuts by staff" v={`−${rupees(cutTotal)}`} cls="text-red-600" />}
        {discount > 0 && <Row
          l={useManual ? `Extra discount${discMode === 'pct' ? ` (${discIn}%)` : ''}${discReason.trim() ? ` · ${discReason.trim()}` : ''}`
            : offerKind === 'birthday' ? `Birthday discount (${birthdayPct}% on services)` : 'Prime discount'}
          v={`−${rupeesExact(discount)}`} cls={useManual ? 'text-red-600' : offerKind === 'birthday' ? 'text-pink-700' : 'text-violet-700'} />}
        {totalSaved > 0 && <div className="flex justify-between border-t pt-1 font-medium"><span>Bill after discounts</span><span>{rupeesExact(subtotal - discount)}</span></div>}
        {feeNow > 0 && <Row l="Prime membership" v={rupees(feeNow)} />}
        {balance !== 0 && <Row l={balance > 0 ? 'Previous dues' : 'Credit applied'} v={rupees(balance)} />}
        <div className="flex justify-between border-t pt-2 text-lg font-bold"><span>Total payable</span><span>{rupeesExact(payable)}</span></div>
        {totalSaved > 0 && <div className="text-right text-xs text-gray-500">Total off full price: {rupeesExact(totalSaved)}</div>}
      </Card>

      {payable > 0 && (
        <div className="space-y-2">
          <div className="text-sm font-medium text-gray-700">Paid in full ({rupees(fullRupees * 100)}) by</div>
          <div className="grid grid-cols-2 gap-3">
            {([['Cash', cash, setCash, setUpi], ['GPay', upi, setUpi, setCash]] as const).map(([label, val, set, clear]) => {
              const on = val === String(fullRupees) && (label === 'Cash' ? upi === '' : cash === '')
              return (
                <button key={label} onClick={() => { set(String(fullRupees)); clear('') }}
                  className={`min-h-14 rounded-xl border-2 text-lg font-semibold ${on ? 'border-green-600 bg-green-600 text-white' : 'border-gray-300 bg-white'}`}>
                  {on ? '✓ ' : ''}{label}
                </button>
              )
            })}
          </div>
          {fullRupees * 100 !== payable && <div className="text-xs text-gray-500">Rounded up from {rupeesExact(payable)}. The {fullRupees * 100 - payable} paise is kept as the client's credit.</div>}
          <div className="pt-1 text-xs text-gray-500">Part payment, or some cash and some GPay? Type the amounts:</div>
        </div>
      )}
      <div className="grid grid-cols-2 gap-3">
        <label className="block text-sm">Cash (₹)
          <input className={inputCls} inputMode="numeric" value={cash} onChange={(e) => setCash(e.target.value.replace(/\D/g, ''))} />
        </label>
        <label className="block text-sm">GPay (₹)
          <input className={inputCls} inputMode="numeric" value={upi} onChange={(e) => setUpi(e.target.value.replace(/\D/g, ''))} />
        </label>
      </div>
      {Number(upi) > 0 && (
        <label className="block text-sm">GPay reference, last 4 digits (optional)
          <input className={inputCls} inputMode="numeric" maxLength={4} value={upiRef} onChange={(e) => setUpiRef(e.target.value.replace(/\D/g, ''))} />
        </label>
      )}
      <p className={`text-sm font-medium ${cash === '' && upi === '' ? 'text-gray-500' : remaining > 0 ? 'text-red-600' : 'text-green-700'}`}>
        {cash === '' && upi === '' ? 'Enter what the client paid in cash, GPay or both.' : remaining > 0 ?`Balance ${rupees(remaining)} will be added to the client's due` : remaining < 0 ? `${rupees(-remaining)} extra will be kept as credit` : 'Fully paid'}
      </p>
      {error && <p className="text-sm text-red-600">{error}</p>}

      <ActionBar>
        <Button onClick={() => { setError(''); setConfirming(true) }}>Close bill</Button>
      </ActionBar>

      <Sheet open={confirming} onClose={() => setConfirming(false)} title="Confirm bill">
        <div className="space-y-1 text-center">
          <div className="text-sm text-gray-500">Total payable</div>
          <div className="text-4xl font-extrabold">{rupeesExact(payable)}</div>
          {totalSaved > 0 && <div className="text-sm text-gray-500">Includes {rupees(totalSaved)} off full price</div>}
          <div className="text-gray-600">Cash {rupees(toPaise(Number(cash || 0)))} · GPay {rupees(toPaise(Number(upi || 0)))}</div>
          {remaining !== 0 && <div className={remaining > 0 ? 'font-semibold text-red-600' : 'text-green-700'}>
            {remaining > 0 ? `Due ${rupees(remaining)}` : `Credit ${rupees(-remaining)}`}</div>}
        </div>
        <Button className="mt-5" disabled={close.isPending} onClick={() => close.mutate()}>Confirm and close</Button>
      </Sheet>
    </Screen>
  )
}

const Row = ({ l, v, cls = '' }: { l: string; v: string; cls?: string }) => <div className={`flex justify-between gap-3 ${cls}`}><span>{l}</span><span className="shrink-0">{v}</span></div>
