-- New daily attendance rules (replace the "work 9 hours" rule), overtime, and admin approvals.
--
-- On a working day, once the person worked at least half the shift:
--   Late arrival  : the first 15 minutes after shift start are free; every minute after that is cut.
--   Early leaving : minutes before shift end are cut in 15-minute blocks (1–15 min early = 15 min cut).
--   Overtime      : every completed 30 minutes worked beyond the usual hours, up to 1 hour a day, paid at the
--                   normal rate after an admin approves it. Someone who came in late first makes up the late
--                   minutes after shift end (that time earns nothing; the late cut still applies), then overtime starts.
--   Under half the shift is still a half day, under 2 hours absent; working on the weekly off is an extra day.
--
-- Approvals: an admin changes shifts, weekly offs and check-in/out times directly. When a manager does,
-- it becomes a request that an admin approves or rejects on the Home screen; nothing changes until then.
-- Overtime requests are created automatically at check-out and go to the same list.

insert into public.settings(key, value) values
  ('early_block_minutes', '15'), ('overtime_block_minutes', '30'), ('overtime_max_minutes', '60')
on conflict do nothing;

-- the shift in force on the day (so a later shift change does not rewrite history) and approved overtime
alter table public.attendance
  add column shift_start time,
  add column shift_end time,
  add column overtime_minutes int not null default 0 check (overtime_minutes >= 0);

alter table public.payroll_lines
  add column overtime_minutes int not null default 0,
  add column overtime_pay bigint not null default 0;

-- ---------------------------------------------------------------- approval requests
create table public.change_requests (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  created_by uuid,                                   -- null when the system raised it (overtime at check-out)
  kind text not null check (kind in ('overtime','shift','weekly_off','attendance')),
  staff_id uuid not null references public.staff(id),
  date date not null,                                -- the attendance day, or the day the change was asked for
  payload jsonb not null default '{}',               -- what to apply, plus the current value ("from") for display
  reason text,
  status text not null default 'pending' check (status in ('pending','approved','rejected','replaced')),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text
);
create index change_requests_pending on public.change_requests(status) where status = 'pending';
create unique index change_requests_one_overtime on public.change_requests(staff_id, date)
  where kind = 'overtime' and status = 'pending';

create trigger audit_change_requests after insert or update or delete on public.change_requests
  for each row execute function public.audit_row();
create trigger change_requests_no_delete before delete on public.change_requests
  for each row execute function public.block_mutation();

alter table public.change_requests enable row level security;
-- admins see everything; managers see what they asked for; staff see requests about themselves. Writes go through functions.
create policy requests_read on public.change_requests for select
  using (public.is_admin() or created_by = auth.uid() or staff_id = (select id from public.me()));

-- ---------------------------------------------------------------- daily rules
create or replace function public.attendance_calc(
  p_staff uuid, p_date date, p_in timestamptz, p_out timestamptz, p_start time default null, p_end time default null)
returns table (status text, short_minutes int, late_minutes int, overtime_minutes int)
language plpgsql stable security definer set search_path = public as $$
declare
  s public.staff; st_ts timestamptz; en_ts timestamptz; worked int; shift_len int; late int; early int; cut int; ot int;
  grace int := coalesce(public.setting_num('grace_minutes'), 15)::int;
  half_pct numeric := coalesce(public.setting_num('half_day_pct'), 50);
  min_half int := (coalesce(public.setting_num('min_hours_for_half_day'), 2) * 60)::int;
  e_block int := greatest(1, coalesce(public.setting_num('early_block_minutes'), 15)::int);
  o_block int := greatest(1, coalesce(public.setting_num('overtime_block_minutes'), 30)::int);
  o_max int := coalesce(public.setting_num('overtime_max_minutes'), 60)::int;
  off smallint;
begin
  select * into s from public.staff where id = p_staff;
  st_ts := (p_date + coalesce(p_start, s.shift_start)) at time zone 'Asia/Kolkata';
  en_ts := (p_date + coalesce(p_end, s.shift_end)) at time zone 'Asia/Kolkata';
  worked := greatest(0, floor(extract(epoch from (p_out - p_in)) / 60)::int);
  shift_len := greatest(1, floor(extract(epoch from (en_ts - st_ts)) / 60)::int);
  late := greatest(0, floor(extract(epoch from (p_in - st_ts)) / 60)::int);

  select weekly_off_day into off from public.staff_terms t
   where t.staff_id = p_staff and t.effective_from <= p_date order by t.effective_from desc limit 1;

  if off is not null and extract(dow from p_date)::int = off then
    return query select case when worked >= shift_len * half_pct / 100 then 'extra_day'
                             when worked >= min_half then 'extra_half' else 'off' end, 0, late, 0;
  elsif worked < min_half then
    return query select 'absent'::text, 0, late, 0;
  elsif worked < shift_len * half_pct / 100 then
    return query select 'half_day'::text, 0, late, 0;
  else
    early := greatest(0, floor(extract(epoch from (en_ts - p_out)) / 60)::int);
    cut := case when late > grace then late - grace else 0 end
         + case when early > 0 then ceil(early::numeric / e_block)::int * e_block else 0 end;
    ot := least(o_max, floor(greatest(0, extract(epoch from (p_out - en_ts)) / 60 - late) / o_block)::int * o_block);
    return query select case when cut > 0 then 'present_short' else 'present' end, cut, late, ot;
  end if;
end $$;

-- kept for callers that only need the status
create or replace function public.attendance_status(p_staff uuid, p_date date, p_in timestamptz, p_out timestamptz)
returns table (status text, short_minutes int)
language sql stable security definer set search_path = public as $$
  select c.status, c.short_minutes from public.attendance_calc(p_staff, p_date, p_in, p_out) c
$$;

-- ---------------------------------------------------------------- check in / out
create or replace function public.check_in(p_lat double precision, p_lng double precision, p_accuracy double precision, p_photo text)
returns public.attendance language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); a public.attendance;
begin
  if coalesce(btrim(p_photo), '') = '' then raise exception 'A selfie is needed to check in'; end if;
  perform public.assert_in_fence(s.branch_id, p_lat, p_lng, p_accuracy);
  begin
    insert into public.attendance(staff_id, branch_id, date, in_at, in_lat, in_lng, in_accuracy, in_photo, shift_start, shift_end, created_by)
    values (s.id, s.branch_id, public.business_date(), now(), p_lat, p_lng, p_accuracy, p_photo, s.shift_start, s.shift_end, auth.uid())
    returning * into a;
  exception when unique_violation then
    raise exception 'You have already checked in today';
  end;
  if p_accuracy > coalesce(public.setting_num('gps_flag_accuracy_m'), 100) then
    insert into public.flags(type, branch_id, staff_id, ref_table, ref_id, note, created_by)
    values ('poor_gps', s.branch_id, s.id, 'attendance', a.id, 'Check-in accuracy ' || round(p_accuracy) || ' m', auth.uid());
  end if;
  return a;
end $$;

create or replace function public.check_out(p_lat double precision, p_lng double precision, p_accuracy double precision, p_photo text)
returns public.attendance language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); a public.attendance; c record;
begin
  if coalesce(btrim(p_photo), '') = '' then raise exception 'A selfie is needed to check out'; end if;
  perform public.assert_in_fence(s.branch_id, p_lat, p_lng, p_accuracy);
  select * into a from public.attendance
   where staff_id = s.id and out_at is null and date >= public.business_date() - 1
   order by date desc limit 1 for update;
  if not found then raise exception 'You have not checked in'; end if;
  select * into c from public.attendance_calc(s.id, a.date, a.in_at, now(), a.shift_start, a.shift_end);
  update public.attendance set out_at = now(), out_lat = p_lat, out_lng = p_lng, out_accuracy = p_accuracy,
         out_photo = p_photo, status = c.status, short_minutes = c.short_minutes
   where id = a.id returning * into a;
  if c.overtime_minutes > 0 then
    insert into public.change_requests(kind, staff_id, date, payload)
    values ('overtime', s.id, a.date, jsonb_build_object('minutes', c.overtime_minutes, 'in_at', a.in_at, 'out_at', a.out_at,
                                                         'shift_end', to_char(coalesce(a.shift_end, s.shift_end), 'HH24:MI')))
    on conflict do nothing;
  end if;
  if p_accuracy > coalesce(public.setting_num('gps_flag_accuracy_m'), 100) then
    insert into public.flags(type, branch_id, staff_id, ref_table, ref_id, note, created_by)
    values ('poor_gps', s.branch_id, s.id, 'attendance', a.id, 'Check-out accuracy ' || round(p_accuracy) || ' m', auth.uid());
  end if;
  return a;
end $$;

-- forgotten check-outs close at shift end: no overtime
create or replace function public.auto_close_attendance() returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0; r record; c record; out_ts timestamptz;
begin
  for r in select a.*, s.shift_end as staff_end from public.attendance a join public.staff s on s.id = a.staff_id
            where a.out_at is null and a.date <= public.business_date() loop
    out_ts := greatest(r.in_at, (r.date + coalesce(r.shift_end, r.staff_end)) at time zone 'Asia/Kolkata');
    select * into c from public.attendance_calc(r.staff_id, r.date, r.in_at, out_ts, r.shift_start, r.shift_end);
    update public.attendance set out_at = out_ts, auto_closed = true, status = c.status, short_minutes = c.short_minutes
     where id = r.id;
    insert into public.flags(type, branch_id, staff_id, ref_table, ref_id, note)
    values ('auto_closed_checkout', r.branch_id, r.staff_id, 'attendance', r.id, 'Closed at shift end');
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------- the changes themselves (internal: run by an admin, directly or on approval)
create or replace function public.apply_attendance(p_staff uuid, p_date date, p_in time, p_out time, p_reason text)
returns public.attendance language plpgsql security definer set search_path = public as $$
declare t public.staff; a public.attendance; c record; in_ts timestamptz; out_ts timestamptz;
        v_status text := 'open'; v_short int := 0; v_ot int := 0; st time; en time;
begin
  select * into t from public.staff where id = p_staff;
  select coalesce(x.shift_start, t.shift_start), coalesce(x.shift_end, t.shift_end) into st, en
    from (select 1) one left join public.attendance x on x.staff_id = p_staff and x.date = p_date;
  in_ts := (p_date + p_in) at time zone 'Asia/Kolkata';
  out_ts := case when p_out is null then null else (p_date + p_out) at time zone 'Asia/Kolkata' end;
  if out_ts is not null then
    select * into c from public.attendance_calc(p_staff, p_date, in_ts, out_ts, st, en);
    v_status := c.status; v_short := c.short_minutes; v_ot := c.overtime_minutes;   -- an admin set these times, so overtime counts
  end if;

  insert into public.attendance(staff_id, branch_id, date, in_at, out_at, status, short_minutes, overtime_minutes,
                                shift_start, shift_end, corrected_reason, created_by)
  values (p_staff, t.branch_id, p_date, in_ts, out_ts, v_status, v_short, v_ot, st, en, p_reason, auth.uid())
  on conflict (staff_id, date) do update
    set in_at = excluded.in_at, out_at = excluded.out_at, status = excluded.status,
        short_minutes = excluded.short_minutes, overtime_minutes = excluded.overtime_minutes,
        corrected_reason = excluded.corrected_reason, auto_closed = false
  returning * into a;
  update public.change_requests set status = 'replaced', decided_at = now(), decided_by = auth.uid(),
         decision_note = 'Replaced by an attendance correction'
   where kind = 'overtime' and status = 'pending' and staff_id = p_staff and date = p_date;
  insert into public.flags(type, branch_id, staff_id, ref_table, ref_id, note, created_by)
  values ('attendance_corrected', a.branch_id, p_staff, 'attendance', a.id, p_reason, auth.uid());
  return a;
end $$;

create or replace function public.apply_shift(p_staff uuid, p_start time, p_end time) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.staff set shift_start = p_start, shift_end = p_end where id = p_staff;
end $$;

create or replace function public.apply_weekly_off(p_staff uuid, p_day int) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into public.staff_terms(staff_id, monthly_salary, weekly_off_day, effective_from, created_by)
  values (p_staff, public.salary_on(p_staff, public.business_date()), p_day, public.business_date(), auth.uid())
  on conflict (staff_id, effective_from) do update set weekly_off_day = excluded.weekly_off_day;
end $$;

-- ---------------------------------------------------------------- what managers and admins call
-- Admin: applied now, returns the record. Manager: sent for approval, returns null.
create or replace function public.correct_attendance(
  p_staff uuid, p_date date, p_in time, p_out time, p_reason text)
returns public.attendance language plpgsql security definer set search_path = public as $$
declare m public.staff := public.require_manager(); t public.staff; cur public.attendance;
begin
  if coalesce(btrim(p_reason), '') = '' then raise exception 'A reason is needed to correct attendance'; end if;
  if p_in is null then raise exception 'Check-in time is needed'; end if;
  if p_date > public.business_date() then raise exception 'Date cannot be in the future'; end if;
  if p_out is not null and p_out <= p_in then raise exception 'Check-out must be after check-in'; end if;
  select * into t from public.staff where id = p_staff;
  if not found then raise exception 'Staff member not found'; end if;
  if m.is_admin then return public.apply_attendance(p_staff, p_date, p_in, p_out, p_reason); end if;

  select * into cur from public.attendance where staff_id = p_staff and date = p_date;
  insert into public.change_requests(kind, staff_id, date, payload, reason, created_by)
  values ('attendance', p_staff, p_date, jsonb_build_object(
            'in', to_char(p_in, 'HH24:MI'), 'out', to_char(p_out, 'HH24:MI'),
            'from_in', to_char(cur.in_at at time zone 'Asia/Kolkata', 'HH24:MI'),
            'from_out', to_char(cur.out_at at time zone 'Asia/Kolkata', 'HH24:MI')), p_reason, auth.uid());
  return null;
end $$;

create or replace function public.set_shift(p_staff uuid, p_start time, p_end time, p_reason text default null) returns text
language plpgsql security definer set search_path = public as $$
declare m public.staff := public.require_manager(); t public.staff;
begin
  if p_start is null or p_end is null or p_end <= p_start then raise exception 'Shift end must be after shift start'; end if;
  select * into t from public.staff where id = p_staff;
  if not found then raise exception 'Staff member not found'; end if;
  if t.shift_start = p_start and t.shift_end = p_end then return 'unchanged'; end if;
  if m.is_admin then perform public.apply_shift(p_staff, p_start, p_end); return 'applied'; end if;
  insert into public.change_requests(kind, staff_id, date, payload, reason, created_by)
  values ('shift', p_staff, public.business_date(), jsonb_build_object(
            'start', to_char(p_start, 'HH24:MI'), 'end', to_char(p_end, 'HH24:MI'),
            'from_start', to_char(t.shift_start, 'HH24:MI'), 'from_end', to_char(t.shift_end, 'HH24:MI')), p_reason, auth.uid());
  return 'requested';
end $$;

drop function public.set_weekly_off(uuid, int);
create function public.set_weekly_off(p_staff uuid, p_day int, p_reason text default null) returns text
language plpgsql security definer set search_path = public as $$
declare m public.staff := public.require_manager(); cur smallint;
begin
  if p_day not between 0 and 6 then raise exception 'Choose a day of the week'; end if;
  if not exists (select 1 from public.staff where id = p_staff) then raise exception 'Staff member not found'; end if;
  select weekly_off_day into cur from public.staff_terms
   where staff_id = p_staff and effective_from <= public.business_date() order by effective_from desc limit 1;
  if cur = p_day then return 'unchanged'; end if;
  -- a new joiner's first weekly off is part of approving them, like their first shift
  if m.is_admin or cur is null then perform public.apply_weekly_off(p_staff, p_day); return 'applied'; end if;
  insert into public.change_requests(kind, staff_id, date, payload, reason, created_by)
  values ('weekly_off', p_staff, public.business_date(), jsonb_build_object('day', p_day, 'from_day', cur), p_reason, auth.uid());
  return 'requested';
end $$;

-- managers cannot edit an active person's shift directly any more (a new joiner's first shift is part of approving them)
create or replace function public.staff_guard() returns trigger
language plpgsql as $$
begin
  new.email := lower(new.email);
  if auth.uid() is not null and not public.is_admin() then
    if tg_op = 'INSERT' then
      if new.role <> 'member' or new.is_admin then raise exception 'Only an admin can create managers or admins'; end if;
    else
      if old.is_admin then raise exception 'Only an admin can change an admin'; end if;
      if new.role is distinct from old.role or new.is_admin is distinct from old.is_admin then
        raise exception 'Only an admin can change roles';
      end if;
      if new.last_working_on is distinct from old.last_working_on or new.joined_on is distinct from old.joined_on then
        raise exception 'Only an admin can change joining or last working dates';
      end if;
      if new.status = 'inactive' and old.status <> 'inactive' then raise exception 'Only an admin can deactivate staff'; end if;
      if old.status = 'inactive' and new.status <> 'inactive' then raise exception 'Only an admin can reactivate staff'; end if;
      if old.status <> 'pending' and (new.shift_start, new.shift_end) is distinct from (old.shift_start, old.shift_end) then
        raise exception 'A shift change needs admin approval. Save it from the Staff screen to send it to the admin.';
      end if;
    end if;
  end if;
  if tg_op = 'UPDATE' and new.status = 'active' and new.branch_id is null and new.role = 'member' then
    raise exception 'A team member needs a home salon before activation';
  end if;
  if new.last_working_on is not null and new.last_working_on < public.business_date() and new.status = 'active' then
    new.status := 'inactive';
  end if;
  if tg_op = 'UPDATE' and new.joined_on is distinct from old.joined_on and exists (
       select 1 from public.payroll_lines l join public.payroll_runs r on r.id = l.run_id
        where l.staff_id = new.id and r.status = 'final' and not l.void
          and (r.month + interval '1 month - 1 day')::date >= new.joined_on) then
    raise exception 'Pay for that period is already settled. Choose a joining date after the last settled month.';
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------- admin: the approvals list and the decision
create or replace function public.pending_requests() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_admin();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', r.id, 'kind', r.kind, 'date', r.date, 'payload', r.payload, 'reason', r.reason, 'created_at', r.created_at,
             'staff_id', r.staff_id, 'staff_name', coalesce(nullif(s.name, ''), s.email), 'salon', b.code,
             'requested_by', coalesce(nullif(rb.name, ''), rb.email))
           order by r.created_at)
      from public.change_requests r
      join public.staff s on s.id = r.staff_id
      left join public.branches b on b.id = s.branch_id
      left join public.staff rb on rb.auth_user_id = r.created_by
     where r.status = 'pending'), '[]');
end $$;

create or replace function public.decide_request(p_id uuid, p_approve boolean, p_note text default null)
returns public.change_requests language plpgsql security definer set search_path = public as $$
declare a public.staff := public.require_admin(); r public.change_requests;
begin
  select * into r from public.change_requests where id = p_id for update;
  if not found then raise exception 'Request not found'; end if;
  if r.status <> 'pending' then raise exception 'This request was already handled'; end if;
  if p_approve then
    if r.kind = 'overtime' then
      update public.attendance set overtime_minutes = (r.payload->>'minutes')::int where staff_id = r.staff_id and date = r.date;
    elsif r.kind = 'shift' then
      perform public.apply_shift(r.staff_id, (r.payload->>'start')::time, (r.payload->>'end')::time);
    elsif r.kind = 'weekly_off' then
      perform public.apply_weekly_off(r.staff_id, (r.payload->>'day')::int);
    elsif r.kind = 'attendance' then
      perform public.apply_attendance(r.staff_id, r.date, (r.payload->>'in')::time, (r.payload->>'out')::time,
                                      coalesce(r.reason, 'Approved correction'));
    end if;
  end if;
  update public.change_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         decided_by = auth.uid(), decided_at = now(), decision_note = p_note
   where id = p_id returning * into r;
  return r;
end $$;

-- ---------------------------------------------------------------- payroll: approved overtime is paid at the normal rate
drop function public.payroll_math(bigint, int, int, int, int, numeric, int, bigint, bigint, bigint);
create function public.payroll_math(
  p_salary bigint, p_expected_full int, p_expected_window int, p_absent int, p_half int, p_extra numeric,
  p_short_min int, p_incentive bigint, p_advances bigint, p_carry_in bigint, p_ot_min int default 0)
returns table (day_rate bigint, absent_deduction bigint, extra_pay bigint, short_deduction bigint,
               base_pay bigint, net_pay bigint, carry_out bigint, overtime_pay bigint)
language plpgsql stable security definer set search_path = public as $$
declare dr numeric; hr numeric; req numeric := coalesce(public.setting_num('required_hours'), 9);
        ded numeric; ext numeric; sht numeric; ot numeric; base numeric; raw numeric;
begin
  dr := p_salary::numeric / greatest(p_expected_full, 1);
  hr := dr / req;
  ded := dr * (p_absent + 0.5 * p_half);
  ext := dr * p_extra;
  sht := hr * p_short_min / 60.0;
  ot := hr * coalesce(p_ot_min, 0) / 60.0;
  base := greatest(0, dr * p_expected_window - ded + ext - sht + ot);
  raw := base + p_incentive - p_advances - p_carry_in;
  return query select round(dr)::bigint, round(ded)::bigint, round(ext)::bigint, round(sht)::bigint, round(base)::bigint,
                      case when raw > 0 then (round(raw / 100) * 100)::bigint else 0::bigint end,
                      case when raw < 0 then round(-raw)::bigint else 0::bigint end,
                      round(ot)::bigint;
end $$;

create or replace function public.payroll_calc_line(p_run uuid, p_staff uuid, p_ms date, p_end date, p_exit boolean)
returns void language plpgsql security definer set search_path = public as $$
declare
  s public.staff; me date := (date_trunc('month', p_ms) + interval '1 month - 1 day')::date;
  sales bigint; credit bigint; adv bigint; carry bigint; sal bigint; e_full int; e_win int; a record; inc bigint;
  calc record; prev_makeup numeric; mk numeric; ot int;
begin
  select * into s from public.staff where id = p_staff;
  sal := public.salary_on(p_staff, p_end);
  e_full := public.payroll_expected_days(p_staff, s.branch_id, p_ms, me);
  e_win := public.payroll_expected_days(p_staff, s.branch_id, greatest(p_ms, s.joined_on), p_end);

  select coalesce(sum(l.net_price), 0) into sales
    from public.bills b join public.visit_lines l on l.visit_id = b.visit_id and l.status = 'active' and l.kind in ('service','product')
   where b.status = 'final' and b.branch_id = s.branch_id and b.business_date between p_ms and p_end;

  select count(*) filter (where g.status in ('present','present_short')) present,
         count(*) filter (where g.status = 'absent') absent,
         count(*) filter (where g.status = 'half_day') half,
         coalesce(sum(case g.status when 'extra_day' then 1 when 'extra_half' then 0.5 else 0 end), 0) extra,
         count(*) filter (where g.status in ('leave','holiday')) leave,
         coalesce(sum(g.short_minutes), 0)::int short
    into a from public.attendance_grid(p_ms, p_end, null, p_staff) g;

  select coalesce(sum(x.overtime_minutes), 0)::int into ot
    from public.attendance x where x.staff_id = p_staff and x.date between p_ms and p_end;

  select coalesce(sum(round(vl.net_price * vls.share)), 0)::bigint into credit
    from public.visit_line_staff vls
    join public.visit_lines vl on vl.id = vls.line_id and vl.kind = 'service' and vl.status = 'active'
    join public.bills bb on bb.visit_id = vl.visit_id and bb.status = 'final' and bb.business_date between p_ms and p_end
   where vls.staff_id = p_staff;

  select coalesce(sum(amount), 0) into adv from public.salary_advances
   where staff_id = p_staff and status = 'active' and business_date between p_ms and p_end;

  select coalesce(pl.carry_out, 0), coalesce(pl.makeup_days, 0) into carry, prev_makeup
    from public.payroll_lines pl join public.payroll_runs pr on pr.id = pl.run_id
   where pl.staff_id = p_staff and pr.status = 'final' and not pl.void and pr.month < p_ms
   order by pr.month desc limit 1;
  carry := coalesce(carry, 0); prev_makeup := coalesce(prev_makeup, 0);

  inc := case when p_exit or s.last_working_on is not null then 0 else public.incentive_amount(credit, sal, sales) end;
  select * into calc from public.payroll_math(sal, e_full, e_win, a.absent::int, a.half::int, a.extra, a.short, inc, adv, carry, ot);
  mk := greatest(0, prev_makeup + a.absent + 0.5 * a.half - a.extra);

  insert into public.payroll_lines(run_id, staff_id, salary, expected_days_full, expected_days, day_rate, present_days,
      absent_days, half_days, extra_days, leave_days, short_minutes, absent_deduction, extra_pay, short_deduction, base_pay,
      credit, salon_sales, target, incentive, advances, carry_in, net_pay, carry_out, makeup_days, window_end,
      overtime_minutes, overtime_pay)
  values (p_run, p_staff, sal, e_full, e_win, calc.day_rate, a.present, a.absent, a.half, a.extra, a.leave, a.short,
      calc.absent_deduction, calc.extra_pay, calc.short_deduction, calc.base_pay, credit, sales,
      sal * coalesce(public.setting_num('incentive_multiple'), 3)::bigint, inc, adv, carry, calc.net_pay, calc.carry_out, mk, p_end,
      ot, calc.overtime_pay)
  on conflict (run_id, staff_id) do update set
      salary = excluded.salary, expected_days_full = excluded.expected_days_full, expected_days = excluded.expected_days,
      day_rate = excluded.day_rate, present_days = excluded.present_days, absent_days = excluded.absent_days,
      half_days = excluded.half_days, extra_days = excluded.extra_days, leave_days = excluded.leave_days,
      short_minutes = excluded.short_minutes, absent_deduction = excluded.absent_deduction, extra_pay = excluded.extra_pay,
      short_deduction = excluded.short_deduction, base_pay = excluded.base_pay, credit = excluded.credit,
      salon_sales = excluded.salon_sales, target = excluded.target, incentive = excluded.incentive,
      advances = excluded.advances, carry_in = excluded.carry_in, net_pay = excluded.net_pay, carry_out = excluded.carry_out,
      makeup_days = excluded.makeup_days, window_end = excluded.window_end,
      overtime_minutes = excluded.overtime_minutes, overtime_pay = excluded.overtime_pay, void = false;
end $$;

-- ---------------------------------------------------------------- my day, under the new rules
create or replace function public.my_day() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  s public.staff := public.require_staff();
  d date := public.business_date();
  ms date := date_trunc('month', d)::date;
  me date := (date_trunc('month', d) + interval '1 month - 1 day')::date;
  req int := (coalesce(public.setting_num('required_hours'), 9) * 60)::int;
  grace int := coalesce(public.setting_num('grace_minutes'), 15)::int;
  a public.attendance; off smallint; day_kind text := 'work';
  sal bigint; dr numeric; mr numeric; late int; late_cut int; st time; en time;
  m record; late_days int; ot_month int; ot_pending_month int; ot_pending int; today_j jsonb := null;
begin
  select * into a from public.attendance
   where staff_id = s.id and (date = d or (out_at is null and date >= d - 1))
   order by date desc limit 1;

  select weekly_off_day into off from public.staff_terms
   where staff_id = s.id and effective_from <= d order by effective_from desc limit 1;
  if exists (select 1 from public.holidays where branch_id = s.branch_id and date = d and status = 'active') then day_kind := 'holiday';
  elsif exists (select 1 from public.leaves where staff_id = s.id and date = d and status = 'active') then day_kind := 'leave';
  elsif off is not null and extract(dow from d)::int = off then day_kind := 'off';
  end if;

  sal := public.salary_on(s.id, d);
  if sal > 0 then
    dr := sal::numeric / greatest(public.payroll_expected_days(s.id, s.branch_id, ms, me), 1);
    mr := dr / req;
  end if;

  if a.id is not null then
    st := coalesce(a.shift_start, s.shift_start); en := coalesce(a.shift_end, s.shift_end);
    late := greatest(0, floor(extract(epoch from (a.in_at - (a.date + st) at time zone 'Asia/Kolkata')) / 60))::int;
    late_cut := case when late > grace then late - grace else 0 end;
    select (payload->>'minutes')::int into ot_pending from public.change_requests
     where change_requests.kind = 'overtime' and status = 'pending' and staff_id = s.id and date = a.date;
    today_j := jsonb_build_object(
      'date', a.date, 'in_at', a.in_at, 'out_at', a.out_at, 'status', a.status, 'short_minutes', a.short_minutes,
      'auto_closed', a.auto_closed, 'shift_start', to_char(st, 'HH24:MI'), 'shift_end', to_char(en, 'HH24:MI'),
      'late_minutes', late, 'late_cut_minutes', late_cut,
      'late_cut', case when mr is not null then round(mr * late_cut)::bigint end,
      'overtime_ok', day_kind = 'work',
      'overtime_after', (a.date + en) at time zone 'Asia/Kolkata' + make_interval(mins => late),
      'overtime_minutes', a.overtime_minutes, 'overtime_pending', ot_pending,
      'cut', case when a.out_at is not null and dr is not null then
               round(case a.status when 'present_short' then mr * a.short_minutes when 'half_day' then dr * 0.5
                                   when 'absent' then dr else 0 end)::bigint end);
  end if;

  select count(*) filter (where g.status = 'absent') absent,
         count(*) filter (where g.status = 'half_day') half,
         coalesce(sum(case g.status when 'extra_day' then 1 when 'extra_half' then 0.5 else 0 end), 0) extra,
         coalesce(sum(g.short_minutes), 0)::int short
    into m from public.attendance_grid(ms, d, null, s.id) g;

  select count(*) filter (where x.in_at > (x.date + coalesce(x.shift_start, s.shift_start)) at time zone 'Asia/Kolkata'
                                         + make_interval(mins => grace))::int,
         coalesce(sum(x.overtime_minutes), 0)::int
    into late_days, ot_month
    from public.attendance x where x.staff_id = s.id and x.date between ms and d;
  select coalesce(sum((payload->>'minutes')::int), 0)::int into ot_pending_month from public.change_requests
   where change_requests.kind = 'overtime' and status = 'pending' and staff_id = s.id and date between ms and d;

  return jsonb_build_object(
    'date', d, 'kind', day_kind,
    'shift_start', to_char(s.shift_start, 'HH24:MI'), 'shift_end', to_char(s.shift_end, 'HH24:MI'),
    'grace_minutes', grace,
    'overtime_block_minutes', coalesce(public.setting_num('overtime_block_minutes'), 30)::int,
    'overtime_max_minutes', coalesce(public.setting_num('overtime_max_minutes'), 60)::int,
    'day_rate', round(dr)::bigint, 'minute_rate', round(mr, 2),
    'today', today_j,
    'month', jsonb_build_object(
      'absent', m.absent, 'half', m.half, 'extra', m.extra, 'short_minutes', m.short, 'late_days', late_days,
      'cut', case when dr is not null then round(dr * (m.absent + 0.5 * m.half) + mr * m.short)::bigint end,
      'extra_pay', case when dr is not null then round(dr * m.extra)::bigint end,
      'overtime_minutes', ot_month, 'overtime_pending_minutes', ot_pending_month,
      'overtime_pay', case when mr is not null then round(mr * ot_month)::bigint end));
end $$;

-- ---------------------------------------------------------------- internal helpers are not callable from the app
revoke execute on function public.apply_attendance(uuid, date, time, time, text) from public, anon, authenticated;
revoke execute on function public.apply_shift(uuid, time, time) from public, anon, authenticated;
revoke execute on function public.apply_weekly_off(uuid, int) from public, anon, authenticated;
revoke execute on function public.attendance_calc(uuid, date, timestamptz, timestamptz, time, time) from public, anon;
revoke execute on function public.set_weekly_off(uuid, int, text) from public, anon;
revoke execute on function public.payroll_math(bigint, int, int, int, int, numeric, int, bigint, bigint, bigint, int) from public, anon;
