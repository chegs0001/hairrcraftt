-- Offers. One discount per bill, never combined:
--   * Birthday: birthday % (default 20%) off services, not products or packages. On the birthday it is used
--     instead of the Prime discount, even for Prime members.
--   * Prime: a percentage off each line by kind (hair services 10%, skin services 20%, products 10%),
--     only when the bill is above ₹250. This replaces the old fixed Prime price per service/product.
--   * A staff discount (₹ or %) replaces the offer only when it is bigger.

-- which Prime rate each service category gets
alter table public.service_categories add column prime_group text not null default 'none'
  check (prime_group in ('hair','skin','none'));

update public.service_categories set prime_group = 'hair' where name in (
  'Haircut', 'Basic Service', 'Color Services', 'Hairwash', 'Temporary Styling',
  'Permanent Texture Service - Straightening / Smoothening', 'Permanent Texture Service - Keratin Treatment',
  'Permanent Texture Service - Botox Treatment', 'Nano Plastia Treatment',
  'Hair Color - Touchup', 'Hair Color - Global', 'Hair Color - Balayage / Ombre', 'Hair Color - Highlights',
  'Hair & Scalp Treatment - Loreal Hair Spa', 'Hair & Scalp Treatment - Anti Dandruff Hair Spa',
  'Hair & Scalp Treatment - Botox / Keratin Argan Hair Spa', 'Head Massage', 'Add-ons');
update public.service_categories set prime_group = 'skin' where name in (
  'Face Services', 'Facial', 'Enhancements', 'Beauty Services',
  'Facials - Shahnaz', 'Facials - Lotus', 'Facials - Vlcc', 'Facials - O3', 'Facials - Aroma', 'Facials - Korean',
  'Bleach', 'Manicure & Pedicure', 'Waxing - Normal Areas', 'Basic Bee Wax', 'Chocolate Wax', 'Rica Wax');
-- Nails, Makeup and packages get no Prime discount unless the admin changes them on the Services screen.

insert into public.settings(key, value) values
  ('prime_hair_pct', '10'), ('prime_skin_pct', '20'), ('prime_product_pct', '10'), ('prime_min_bill_paise', '25000')
on conflict do nothing;

-- the Prime % for one bill line (0 for packages and categories set to none)
create or replace function public.prime_line_pct(p_kind text, p_item uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(case
    when p_kind = 'product' then public.setting_num('prime_product_pct')
    when p_kind = 'service' then (
      select case c.prime_group when 'hair' then public.setting_num('prime_hair_pct')
                                when 'skin' then public.setting_num('prime_skin_pct') end
        from public.services s join public.service_categories c on c.id = s.category_id
       where s.id = p_item and not s.is_package) end, 0)
$$;

-- visits still open were priced at the old fixed Prime prices; put them back to the normal price
-- so the new Prime discount is not taken twice
update public.visit_lines vl set list_price = sv.standard_price, price = sv.standard_price
  from public.visits v, public.services sv
 where v.id = vl.visit_id and v.status = 'open' and vl.status = 'active' and vl.kind = 'service'
   and sv.id = vl.item_id and sv.standard_price is not null and sv.prime_price is not null
   and vl.list_price = sv.prime_price and vl.price = vl.list_price;
update public.visit_lines vl set list_price = pr.selling_price, price = pr.selling_price
  from public.visits v, public.products pr
 where v.id = vl.visit_id and v.status = 'open' and vl.status = 'active' and vl.kind = 'product'
   and pr.id = vl.item_id and pr.prime_price is not null
   and vl.list_price = pr.prime_price and vl.price = vl.list_price;

-- lines are now always added at the normal price; Prime is a discount at billing

-- from 0013
create or replace function public.add_line(
  p_visit uuid, p_service uuid, p_qty int default 1, p_price bigint default null, p_reason text default null)
returns public.visit_lines language plpgsql security definer set search_path = public as $$
declare
  s public.staff := public.require_staff();
  v public.visits; svc public.services; l public.visit_lines;
  list_p bigint; unit_p bigint; is_flagged boolean := false;
begin
  select * into v from public.visits where id = p_visit for update;
  if not found then raise exception 'Visit not found'; end if;
  perform public.require_branch(v.branch_id);
  if v.status <> 'open' then raise exception 'Visit is not open'; end if;
  select * into svc from public.services where id = p_service and active;
  if not found then raise exception 'Service not found'; end if;
  if coalesce(p_qty, 0) < 1 then raise exception 'Quantity must be at least 1'; end if;

  if svc.standard_price is null then
    if coalesce(p_price, 0) <= 0 then raise exception 'Enter the price for %', svc.name; end if;
    list_p := greatest(p_price, coalesce(svc.min_price, 0));     -- the minimum acts as the list price
  else
    list_p := svc.standard_price;
  end if;
  unit_p := coalesce(p_price, list_p);

  if unit_p < list_p then
    if coalesce(btrim(p_reason), '') = '' then
      raise exception 'A reason is needed to charge below the % price', case when svc.standard_price is null then 'minimum' else 'list' end;
    end if;
    is_flagged := true;
  end if;

  insert into public.visit_lines(visit_id, kind, item_id, name, qty, list_price, price, flagged, flag_reason, created_by)
  values (p_visit, 'service', svc.id, svc.name, p_qty, list_p, unit_p, is_flagged,
          case when is_flagged then p_reason end, auth.uid())
  returning * into l;
  insert into public.visit_line_staff(line_id, staff_id, share) values (l.id, s.id, 1);
  if is_flagged then
    insert into public.flags(type, branch_id, staff_id, amount, ref_table, ref_id, note, created_by)
    values ('price_below_list', v.branch_id, s.id, (list_p - unit_p) * p_qty, 'visit_lines', l.id, p_reason, auth.uid());
  end if;
  return l;
end $$;

-- from 0011
create or replace function public.add_product_line(
  p_visit uuid, p_product uuid, p_qty int default 1, p_price bigint default null, p_reason text default null)
returns public.visit_lines language plpgsql security definer set search_path = public as $$
declare
  s public.staff := public.require_staff(); v public.visits; pr public.products; l public.visit_lines;
  list_p bigint; unit_p bigint; is_flagged boolean := false;
begin
  select * into v from public.visits where id = p_visit for update;
  if not found then raise exception 'Visit not found'; end if;
  perform public.require_branch(v.branch_id);
  if v.status <> 'open' then raise exception 'Visit is not open'; end if;
  select * into pr from public.products where id = p_product and active;
  if not found then raise exception 'Product not found'; end if;
  if coalesce(p_qty, 0) < 1 then raise exception 'Quantity must be at least 1'; end if;

  list_p := pr.selling_price;
  unit_p := coalesce(p_price, list_p);
  if unit_p < list_p then
    if coalesce(btrim(p_reason), '') = '' then raise exception 'A reason is needed to charge below the list price'; end if;
    is_flagged := true;
  end if;

  insert into public.visit_lines(visit_id, kind, item_id, name, qty, list_price, price, flagged, flag_reason, created_by, done_at, done_by)
  values (p_visit, 'product', pr.id, pr.name, p_qty, list_p, unit_p, is_flagged,
          case when is_flagged then p_reason end, auth.uid(), now(), auth.uid())      -- products need no completed tick
  returning * into l;
  insert into public.visit_line_staff(line_id, staff_id, share) values (l.id, s.id, 1);   -- the seller
  if is_flagged then
    insert into public.flags(type, branch_id, staff_id, amount, ref_table, ref_id, note, created_by)
    values ('price_below_list', v.branch_id, s.id, (list_p - unit_p) * p_qty, 'visit_lines', l.id, p_reason, auth.uid());
  end if;
  return l;
end $$;

-- from 0011
create or replace function public.close_bill(
  p_visit uuid,
  p_cash bigint default 0,
  p_upi bigint default 0,
  p_discount bigint default 0,
  p_discount_reason text default null,
  p_sell_prime boolean default false,
  p_upi_ref text default null)
returns public.bills language plpgsql security definer set search_path = public as $$
declare
  s public.staff := public.require_staff();
  v public.visits; b public.branches; bill public.bills;
  svc_total bigint; prod_total bigint; lines_total bigint; n_svc int; n_prod int; pl record; stk bigint; disc bigint; manual bigint; bday_disc bigint := 0; bday_pct numeric; prime_disc bigint := 0; is_prime boolean; offer_kind text; offer bigint := 0; use_manual boolean; disc_reason text; fee bigint := 0; bal bigint; payable bigint; paid bigint;
  new_bal bigint; remaining bigint; allocated bigint := 0; n_lines int; i int := 0; line_val bigint; d bigint;
  l record; svc public.services; prime_until date; start_d date; end_d date; validity int; mem_line uuid;
begin
  select * into v from public.visits where id = p_visit for update;
  if not found then raise exception 'Visit not found'; end if;
  perform public.require_branch(v.branch_id);
  if v.status <> 'open' then raise exception 'Visit is already closed'; end if;
  if coalesce(p_cash, 0) < 0 or coalesce(p_upi, 0) < 0 or coalesce(p_discount, 0) < 0 then
    raise exception 'Amounts cannot be negative';
  end if;

  select count(*) filter (where kind = 'service'), count(*) filter (where kind = 'product')
    into n_svc, n_prod from public.visit_lines where visit_id = v.id and status = 'active';
  n_lines := n_svc + n_prod;
  if n_lines = 0 then raise exception 'Add at least one service or product before billing'; end if;
  if exists (select 1 from public.visit_lines where visit_id = v.id and status = 'active' and kind = 'service' and done_at is null) then
    raise exception 'Mark every service as completed before billing';
  end if;

  if p_sell_prime then
    fee := public.setting_num('prime_fee_paise')::bigint;
    validity := public.setting_num('prime_validity_days')::int;
  end if;

  select coalesce(sum(price * qty) filter (where kind = 'service'), 0), coalesce(sum(price * qty) filter (where kind = 'product'), 0)
    into svc_total, prod_total from public.visit_lines where visit_id = v.id and status = 'active';
  lines_total := svc_total + prod_total;
  manual := coalesce(p_discount, 0);
  if manual > lines_total then raise exception 'Discount cannot exceed the bill'; end if;

  -- Offers are never combined; one discount per bill:
  --   birthday: birthday % off services (not products or packages); on the birthday it is used instead of Prime
  --   Prime: hair services 10%, skin services 20%, products 10% (settings), only when the bill is above ₹250
  --   a staff discount replaces the offer only when it is bigger
  bday_pct := coalesce(public.setting_num('birthday_discount_pct'), 0);
  is_prime := p_sell_prime or public.prime_end(v.client_id) is not null;
  select coalesce(sum(round(vl.price * vl.qty * bday_pct / 100)) filter (where vl.kind = 'service' and not coalesce(sv.is_package, false)), 0)::bigint,
         coalesce(sum(round(vl.price * vl.qty * public.prime_line_pct(vl.kind, vl.item_id) / 100)), 0)::bigint
    into bday_disc, prime_disc
    from public.visit_lines vl left join public.services sv on vl.kind = 'service' and sv.id = vl.item_id
   where vl.visit_id = v.id and vl.status = 'active' and vl.kind in ('service','product');
  if bday_pct <= 0 or not public.is_birthday(v.client_id) then bday_disc := 0; end if;
  if not is_prime or lines_total <= coalesce(public.setting_num('prime_min_bill_paise'), 25000) then prime_disc := 0; end if;
  if bday_disc > 0 then offer_kind := 'birthday'; offer := bday_disc;
  elsif prime_disc > 0 then offer_kind := 'prime'; offer := prime_disc;
  end if;
  use_manual := manual > offer;
  disc := greatest(manual, offer);
  disc_reason := case when use_manual then nullif(btrim(coalesce(p_discount_reason, '')), '')
                      when offer_kind = 'birthday' then 'Birthday ' || bday_pct::text || '% off services'
                      when offer_kind = 'prime' then 'Prime discount' end;

  -- a staff discount is spread over the lines in proportion to value (remainder on the last line);
  -- an offer is worked out line by line, exactly as it was totalled above
  for l in select vl.id, vl.kind, vl.item_id, vl.price * vl.qty as val, coalesce(sv.is_package, false) pkg
             from public.visit_lines vl left join public.services sv on vl.kind = 'service' and sv.id = vl.item_id
            where vl.visit_id = v.id and vl.status = 'active' and vl.kind in ('service','product') order by vl.created_at, vl.id loop
    i := i + 1;
    d := case when use_manual then
                case when i = n_lines then disc - allocated
                     when lines_total = 0 then 0
                     else round(disc::numeric * l.val / lines_total)::bigint end
              when offer_kind = 'birthday' then case when l.kind = 'service' and not l.pkg then round(l.val * bday_pct / 100)::bigint else 0 end
              when offer_kind = 'prime' then round(l.val * public.prime_line_pct(l.kind, l.item_id) / 100)::bigint
              else 0 end;
    allocated := allocated + d;
    update public.visit_lines set net_price = l.val - d where id = l.id;
  end loop;

  bal := public.client_balance(v.client_id);
  payable := greatest(0, lines_total - disc + fee + bal);
  paid := coalesce(p_cash, 0) + coalesce(p_upi, 0);
  new_bal := bal + (lines_total - disc + fee) - paid;

  select * into b from public.branches where id = v.branch_id for update;
  update public.branches set next_bill_no = next_bill_no + 1 where id = b.id;

  insert into public.bills(bill_no, branch_id, visit_id, client_id, business_date, subtotal, discount, discount_reason,
                           membership_fee, previous_due, total_payable, paid, new_due, created_by)
  values (b.code || '-' || lpad(b.next_bill_no::text, 6, '0'), v.branch_id, v.id, v.client_id, public.business_date(),
          lines_total, disc, disc_reason, fee, greatest(bal, 0), payable, paid, greatest(new_bal, 0), auth.uid())
  returning * into bill;

  if p_sell_prime then
    prime_until := public.prime_end(v.client_id);
    start_d := coalesce(prime_until + 1, public.business_date());
    end_d := coalesce(prime_until, public.business_date()) + validity;
    insert into public.memberships(client_id, start_date, end_date, fee, bill_id, source, created_by)
    values (v.client_id, start_d, end_d, fee, bill.id, 'sold', auth.uid());
    insert into public.visit_lines(visit_id, kind, name, qty, list_price, price, net_price, created_by, done_at, done_by)
    values (v.id, 'membership', 'Prime Membership', 1, fee, fee, fee, auth.uid(), now(), auth.uid());
  end if;

  if coalesce(p_cash, 0) > 0 then
    insert into public.payments(branch_id, client_id, bill_id, mode, amount, kind, created_by)
    values (v.branch_id, v.client_id, bill.id, 'cash', p_cash, 'bill', auth.uid());
  end if;
  if coalesce(p_upi, 0) > 0 then
    insert into public.payments(branch_id, client_id, bill_id, mode, amount, upi_ref_last4, kind, created_by)
    values (v.branch_id, v.client_id, bill.id, 'upi', p_upi, nullif(right(coalesce(p_upi_ref, ''), 4), ''), 'bill', auth.uid());
  end if;

  insert into public.client_ledger(client_id, branch_id, bill_id, type, amount, reason, created_by)
  values (v.client_id, v.branch_id, bill.id, 'due_added', lines_total - disc + fee, 'Bill ' || bill.bill_no, auth.uid());
  if paid > 0 then
    insert into public.client_ledger(client_id, branch_id, bill_id, type, amount, reason, created_by)
    values (v.client_id, v.branch_id, bill.id, 'due_paid', -paid, 'Payment on ' || bill.bill_no, auth.uid());
  end if;

  -- retail stock leaves this salon's shelf; selling more than is on hand is allowed but flagged
  for pl in select item_id, name, sum(qty)::int qty from public.visit_lines
             where visit_id = v.id and status = 'active' and kind = 'product' group by item_id, name loop
    insert into public.stock_movements(branch_id, product_id, type, qty, ref, created_by)
    values (v.branch_id, pl.item_id, 'sale', -pl.qty, bill.id, auth.uid());
    select coalesce(sum(qty), 0) into stk from public.stock_movements where branch_id = v.branch_id and product_id = pl.item_id;
    if stk < 0 then
      insert into public.flags(type, branch_id, staff_id, amount, ref_table, ref_id, note, created_by)
      values ('stock_negative', v.branch_id, s.id, stk, 'bills', bill.id, pl.name || ' is now ' || stk, auth.uid());
    end if;
  end loop;

  update public.visits set status = 'billed' where id = v.id;

  if use_manual and manual > 0 then
    insert into public.flags(type, branch_id, staff_id, amount, ref_table, ref_id, note, created_by)
    values ('bill_discount', v.branch_id, s.id, manual, 'bills', bill.id, disc_reason, auth.uid());
  end if;
  return bill;
end $$;
