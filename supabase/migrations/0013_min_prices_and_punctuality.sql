-- 1. Minimum prices for services that have no fixed price (ranges and "onwards").
--    Charging below the minimum needs a reason and raises a flag, exactly like charging below a list price.
-- 2. Clear names for services that only made sense under their category ("Upto Shoulder", "Basic", "Under Arms").
--    Old bills keep the name they were billed with.
-- 3. Hairwash and oiled-hair add-ons, which were only notes on the price list.
-- 4. my_day(): today's lateness and this month's pay cuts for the signed-in person, from the same rules payroll uses.

alter table public.services add column min_price bigint check (min_price >= 0);
comment on column public.services.min_price is 'Open-price services only: charging less needs a reason and is flagged';

-- ---------------------------------------------------------------- 1. minimum prices (low end of each range on the price list)
update public.services s set min_price = v.min
  from public.service_categories c,
       (values
         ('Permanent Texture Service - Straightening / Smoothening', 'Mid Length',  350000),
         ('Permanent Texture Service - Straightening / Smoothening', 'Below Waist', 450000),
         ('Permanent Texture Service - Keratin Treatment',           'Mid Length',  500000),
         ('Permanent Texture Service - Keratin Treatment',           'Below Waist', 600000),
         ('Permanent Texture Service - Botox Treatment',             'Mid Length',  550000),
         ('Permanent Texture Service - Botox Treatment',             'Below Waist', 650000),
         ('Nano Plastia Treatment',                                  'Mid Length',  600000),
         ('Nano Plastia Treatment',                                  'Below Waist', 800000),
         ('Hair Color - Global',                                     'Base Shade',  250000),
         ('Hair Color - Global',                                     'Fashion Shade', 400000),
         ('Hair Color - Balayage / Ombre',                           'Balayage / Ombre', 450000),
         ('Hair Color - Highlights',                                 'Global Highlights', 450000),
         ('Nails - Removal',                                         'Gel Polish Removal', 20000),
         ('Nails - Removal',                                         'Acrylic Polish Removal', 30000)
       ) as v(cat, name, min)
 where c.id = s.category_id and c.name = v.cat and s.name = v.name and s.standard_price is null and s.min_price is null;

-- ---------------------------------------------------------------- 2a. "<prefix> - <name>" for every service in these categories
update public.services s set name = v.prefix || ' - ' || s.name
  from public.service_categories c,
       (values
         ('Basic Bee Wax', 'Bee Wax'),
         ('Chocolate Wax', 'Chocolate Wax'),
         ('Rica Wax', 'Rica Wax'),
         ('Permanent Texture Service - Straightening / Smoothening', 'Smoothening'),
         ('Permanent Texture Service - Keratin Treatment', 'Keratin'),
         ('Permanent Texture Service - Botox Treatment', 'Botox'),
         ('Nano Plastia Treatment', 'Nano Plastia'),
         ('Hair & Scalp Treatment - Loreal Hair Spa', 'Loreal Hair Spa'),
         ('Hair & Scalp Treatment - Anti Dandruff Hair Spa', 'Anti Dandruff Hair Spa'),
         ('Hair & Scalp Treatment - Botox / Keratin Argan Hair Spa', 'Argan Hair Spa'),
         ('Head Massage', 'Head Massage')
       ) as v(cat, prefix)
 where c.id = s.category_id and c.name = v.cat and c.gender = 'women' and not s.is_package
   and s.name not like v.prefix || ' - %';

-- ---------------------------------------------------------------- 2b. one-off renames
update public.services s set name = v.new_name
  from public.service_categories c,
       (values
         -- women
         ('Hairwash', 'women', 'Hair Shoulder Length', 'Hairwash - Shoulder Length'),
         ('Hairwash', 'women', 'Hair Upto Waist', 'Hairwash - Upto Waist'),
         ('Hairwash', 'women', 'Hair Below Waist', 'Hairwash - Below Waist'),
         ('Hairwash', 'women', 'Oiled Hair', 'Hairwash - Oiled Hair'),
         ('Facials - Shahnaz', 'women', 'Basic', 'Shahnaz Basic Facial'),
         ('Facials - Shahnaz', 'women', 'Gold', 'Shahnaz Gold Facial'),
         ('Facials - Shahnaz', 'women', 'Diamond', 'Shahnaz Diamond Facial'),
         ('Facials - Lotus', 'women', 'Basic', 'Lotus Basic Facial'),
         ('Facials - Lotus', 'women', 'Insta Fair', 'Lotus Insta Fair Facial'),
         ('Facials - Lotus', 'women', 'Gold Sheen', 'Lotus Gold Sheen Facial'),
         ('Facials - Vlcc', 'women', 'Basic', 'VLCC Basic Facial'),
         ('Facials - Vlcc', 'women', 'Pearl', 'VLCC Pearl Facial'),
         ('Facials - Vlcc', 'women', 'Gold', 'VLCC Gold Facial'),
         ('Facials - O3', 'women', 'Shine & Glow', 'O3 Shine & Glow Facial'),
         ('Facials - O3', 'women', 'Bridal Glow', 'O3 Bridal Glow Facial'),
         ('Facials - Aroma', 'women', 'Silver', 'Aroma Silver Facial'),
         ('Facials - Korean', 'women', 'Glass Skin', 'Korean Glass Skin Facial'),
         ('Waxing - Normal Areas', 'women', 'Upper lip/ Lower Lip', 'Face Wax - Upper / Lower Lip'),
         ('Waxing - Normal Areas', 'women', 'Chin', 'Face Wax - Chin'),
         ('Waxing - Normal Areas', 'women', 'Sidelocks', 'Face Wax - Sidelocks'),
         ('Waxing - Normal Areas', 'women', 'Full Face ( Normal )', 'Face Wax - Full Face (Normal)'),
         ('Waxing - Normal Areas', 'women', 'Full Face ( Rica )', 'Face Wax - Full Face (Rica)'),
         ('Waxing - Normal Areas', 'women', 'Full Face ( Bead )', 'Face Wax - Full Face (Bead)'),
         ('Basic Bee Wax', 'women', 'Bee Wax - B. Wax', 'Bee Wax - Bikini (B. Wax)'),
         ('Chocolate Wax', 'women', 'Chocolate Wax - B.Wax', 'Chocolate Wax - Bikini (B. Wax)'),
         ('Rica Wax', 'women', 'Rica Wax - B.Wax', 'Rica Wax - Bikini (B. Wax)'),
         ('Hair Color - Global', 'women', 'Base Shade', 'Global Color - Base Shade'),
         ('Hair Color - Global', 'women', 'Fashion Shade', 'Global Color - Fashion Shade'),
         ('Hair Color - Highlights', 'women', 'Per Foil Placement', 'Highlights - Per Foil'),
         -- men
         ('Facial', 'men', 'Pearl', 'Pearl Facial'),
         ('Facial', 'men', 'Silver', 'Silver Facial'),
         ('Facial', 'men', 'Gold Vlcc', 'VLCC Gold Facial'),
         ('Facial', 'men', 'Lotus Gold Sheen / Shahnaz Gold', 'Lotus Gold Sheen / Shahnaz Gold Facial'),
         ('Facial', 'men', 'Diamond', 'Diamond Facial'),
         ('Facial', 'men', 'O3 Shine & Glow', 'O3 Shine & Glow Facial'),
         ('Facial', 'men', 'O3 Bridal Glow', 'O3 Bridal Glow Facial'),
         ('Facial', 'men', 'Korean', 'Korean Facial'),
         ('Color Services', 'men', 'Global', 'Global Hair Color'),
         ('Color Services', 'men', 'Ammonia Free Global', 'Ammonia Free Global Color'),
         ('Color Services', 'men', 'Moustache', 'Moustache Color')
       ) as v(cat, gender, old_name, new_name)
 where c.id = s.category_id and c.name = v.cat and c.gender = v.gender and s.name = v.old_name;

-- ---------------------------------------------------------------- 3. add-ons from the price-list notes
insert into public.service_categories(name, gender, sort)
select 'Add-ons', 'women', coalesce(max(sort), 0) + 1 from public.service_categories
on conflict (name, gender) do nothing;

insert into public.services(category_id, name, gender, standard_price, price_hint, sort)
select c.id, v.name, 'women', v.price, v.hint, (select coalesce(max(sort), 0) from public.services) + v.n
  from public.service_categories c,
       (values (1, 'Hairwash Add-on', 20000, 'With a haircut or styling'),
               (2, 'Oiled Hair Add-on', 30000, 'With a haircut or styling')) as v(n, name, price, hint)
 where c.name = 'Add-ons' and c.gender = 'women'
   and not exists (select 1 from public.services x where x.category_id = c.id and x.name = v.name);

-- ---------------------------------------------------------------- 1b. billing respects the minimum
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
  elsif svc.prime_price is not null and public.prime_end(v.client_id) is not null then
    list_p := svc.prime_price;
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

-- an open-price line is checked against the service minimum, not the first amount typed
create or replace function public.update_line(p_line uuid, p_qty int, p_price bigint, p_reason text default null)
returns public.visit_lines language plpgsql security definer set search_path = public as $$
declare l public.visit_lines := public.line_guard(p_line, true); v public.visits; s public.staff := public.require_staff();
        is_flagged boolean; list_p bigint := l.list_price; svc public.services;
begin
  if p_qty < 1 or p_price < 0 then raise exception 'Invalid quantity or price'; end if;
  if l.kind = 'service' then
    select * into svc from public.services where id = l.item_id;
    if found and svc.standard_price is null then
      if p_price <= 0 then raise exception 'Enter the price for %', svc.name; end if;
      list_p := greatest(p_price, coalesce(svc.min_price, 0));
    end if;
  end if;
  is_flagged := p_price < list_p;
  if is_flagged and coalesce(btrim(p_reason), '') = '' then
    raise exception 'A reason is needed to charge below the list price';
  end if;
  update public.visit_lines set qty = p_qty, price = p_price, list_price = list_p, flagged = is_flagged,
         flag_reason = case when is_flagged then p_reason end
   where id = p_line returning * into l;
  if is_flagged then
    select * into v from public.visits where id = l.visit_id;
    insert into public.flags(type, branch_id, staff_id, amount, ref_table, ref_id, note, created_by)
    values ('price_below_list', v.branch_id, s.id, (list_p - p_price) * p_qty, 'visit_lines', l.id, p_reason, auth.uid());
  end if;
  return l;
end $$;

-- ---------------------------------------------------------------- 4. my day: lateness and pay cuts, for the person signed in
-- Pay maths mirrors payroll_math: day rate = salary / working days this month; short time is charged per minute
-- of the required hours. Amounts are null when no salary is set.
create or replace function public.my_day() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  s public.staff := public.require_staff();
  d date := public.business_date();
  ms date := date_trunc('month', d)::date;
  me date := (date_trunc('month', d) + interval '1 month - 1 day')::date;
  req int := (coalesce(public.setting_num('required_hours'), 9) * 60)::int;
  grace int := coalesce(public.setting_num('grace_minutes'), 15)::int;
  a public.attendance; off smallint; kind text := 'work';
  sal bigint; dr numeric; mr numeric; start_ts timestamptz; end_ts timestamptz;
  end_status text; end_short int; m record; late_days int; today_j jsonb := null;
begin
  select * into a from public.attendance
   where staff_id = s.id and (date = d or (out_at is null and date >= d - 1))
   order by date desc limit 1;

  select weekly_off_day into off from public.staff_terms
   where staff_id = s.id and effective_from <= d order by effective_from desc limit 1;
  if exists (select 1 from public.holidays where branch_id = s.branch_id and date = d and status = 'active') then kind := 'holiday';
  elsif exists (select 1 from public.leaves where staff_id = s.id and date = d and status = 'active') then kind := 'leave';
  elsif off is not null and extract(dow from d)::int = off then kind := 'off';
  end if;

  sal := public.salary_on(s.id, d);
  if sal > 0 then
    dr := sal::numeric / greatest(public.payroll_expected_days(s.id, s.branch_id, ms, me), 1);
    mr := dr / req;
  end if;

  if a.id is not null then
    start_ts := (a.date + s.shift_start) at time zone 'Asia/Kolkata';
    end_ts := (a.date + s.shift_end) at time zone 'Asia/Kolkata';
    if a.out_at is null then
      select x.status, x.short_minutes into end_status, end_short
        from public.attendance_status(s.id, a.date, a.in_at, greatest(end_ts, a.in_at)) x;
    end if;
    today_j := jsonb_build_object(
      'date', a.date, 'in_at', a.in_at, 'out_at', a.out_at, 'status', a.status, 'short_minutes', a.short_minutes,
      'auto_closed', a.auto_closed,
      'late_minutes', greatest(0, floor(extract(epoch from (a.in_at - start_ts)) / 60))::int,
      'full_day_at', a.in_at + make_interval(mins => req),
      'no_cut_after', a.in_at + make_interval(mins => greatest(0, req - grace)),
      'cut', case when a.out_at is not null and dr is not null then
               round(case a.status when 'present_short' then mr * a.short_minutes when 'half_day' then dr * 0.5
                                   when 'absent' then dr else 0 end)::bigint end,
      'leave_at_shift_end', case when a.out_at is null then jsonb_build_object(
               'status', end_status,
               'cut', case when dr is not null then
                        round(case end_status when 'present_short' then mr * end_short when 'half_day' then dr * 0.5
                                              when 'absent' then dr else 0 end)::bigint end) end);
  end if;

  select count(*) filter (where g.status = 'absent') absent,
         count(*) filter (where g.status = 'half_day') half,
         coalesce(sum(case g.status when 'extra_day' then 1 when 'extra_half' then 0.5 else 0 end), 0) extra,
         coalesce(sum(g.short_minutes), 0)::int short
    into m from public.attendance_grid(ms, d, null, s.id) g;

  select count(*)::int into late_days from public.attendance x
   where x.staff_id = s.id and x.date between ms and d
     and x.in_at > (x.date + s.shift_start) at time zone 'Asia/Kolkata' + interval '1 minute';

  return jsonb_build_object(
    'date', d, 'kind', kind,
    'shift_start', to_char(s.shift_start, 'HH24:MI'), 'shift_end', to_char(s.shift_end, 'HH24:MI'),
    'required_minutes', req, 'grace_minutes', grace,
    'day_rate', round(dr)::bigint, 'minute_rate', round(mr, 2),
    'today', today_j,
    'month', jsonb_build_object(
      'absent', m.absent, 'half', m.half, 'extra', m.extra, 'short_minutes', m.short, 'late_days', late_days,
      'cut', case when dr is not null then round(dr * (m.absent + 0.5 * m.half) + mr * m.short)::bigint end,
      'extra_pay', case when dr is not null then round(dr * m.extra)::bigint end));
end $$;
