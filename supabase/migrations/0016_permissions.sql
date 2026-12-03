-- Who can do what: the admin switches each power on or off for Managers and for Staff.
-- The admin can always do everything. Some powers stay admin-only and are not listed here:
-- payroll and salaries, approvals, settings, salons, owner cash and float, the audit log, roles.
-- Defaults match how the app worked before: managers have every power below, staff have none.

create table public.role_permissions (
  id uuid primary key default gen_random_uuid(),
  role text not null check (role in ('manager','member')),
  perm text not null,
  allowed boolean not null,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (role, perm)
);
create trigger audit_role_permissions after insert or update or delete on public.role_permissions
  for each row execute function public.audit_row();
create trigger role_permissions_no_delete before delete on public.role_permissions
  for each row execute function public.block_mutation();
alter table public.role_permissions enable row level security;
create policy perms_read on public.role_permissions for select using (public.is_active_staff());
-- writes only through set_permission()

insert into public.role_permissions(role, perm, allowed)
select r.role, p.perm, r.role = 'manager'
  from (values ('manager'), ('member')) r(role)
 cross join (values ('dashboard'), ('reports'), ('flags'), ('attendance_all'),
                    ('void_bill'), ('adjust_due'), ('reopen_day'), ('manage_expenses'), ('advance_others'), ('backdate'),
                    ('edit_others_lines'), ('other_salon'), ('services'), ('staff')) p(perm);

create or replace function public.can(p_perm text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select case when s.is_admin then true
                else coalesce((select rp.allowed from public.role_permissions rp
                                where rp.role = s.role and rp.perm = p_perm), false) end
      from public.staff s where s.auth_user_id = auth.uid() and s.status = 'active' limit 1), false)
$$;

create or replace function public.require_perm(p_perm text) returns public.staff
language plpgsql stable security definer set search_path = public as $$
declare s public.staff := public.require_staff();
begin
  if not public.can(p_perm) then raise exception 'You are not allowed to do this. Ask the admin.'; end if;
  return s;
end $$;

-- the signed-in person's powers (an admin gets all of them)
create or replace function public.my_permissions() returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(p.perm order by p.perm), '{}')
    from (select distinct perm from public.role_permissions) p where public.can(p.perm)
$$;

create or replace function public.set_permission(p_role text, p_perm text, p_allowed boolean) returns void
language plpgsql security definer set search_path = public as $$
declare a public.staff := public.require_admin();
begin
  update public.role_permissions set allowed = p_allowed, updated_at = now(), updated_by = auth.uid()
   where role = p_role and perm = p_perm;
  if not found then raise exception 'Unknown role or permission'; end if;
end $$;

-- ---------------------------------------------------------------- table access follows the switches
drop policy staff_manager on public.staff;
create policy staff_manager on public.staff for all using (public.can('staff')) with check (public.can('staff'));

drop policy flags_manager on public.flags;
create policy flags_manager on public.flags for all using (public.can('flags')) with check (public.can('flags'));

drop policy cat_write on public.service_categories;
create policy cat_write on public.service_categories for all using (public.can('services')) with check (public.can('services'));
drop policy svc_write on public.services;
create policy svc_write on public.services for all using (public.can('services')) with check (public.can('services'));
drop policy pkg_write on public.package_items;
create policy pkg_write on public.package_items for all using (public.can('services')) with check (public.can('services'));
drop policy mem_write on public.memberships;
create policy mem_write on public.memberships for all using (public.can('adjust_due')) with check (public.can('adjust_due'));   -- adding an existing Prime member
drop policy products_write on public.products;
create policy products_write on public.products for all using (public.can('services')) with check (public.can('services'));

drop policy attendance_read on public.attendance;
create policy attendance_read on public.attendance for select
  using (public.can('attendance_all') or staff_id = (select id from public.me()));
drop policy leaves_read on public.leaves;
create policy leaves_read on public.leaves for select
  using (public.can('attendance_all') or staff_id = (select id from public.me()));
drop policy leaves_write on public.leaves;
create policy leaves_write on public.leaves for all using (public.can('attendance_all')) with check (public.can('attendance_all'));
drop policy holidays_read on public.holidays;
create policy holidays_read on public.holidays for select
  using (public.is_active_staff() and (public.can('attendance_all') or branch_id = public.my_branch()));
drop policy holidays_write on public.holidays;
create policy holidays_write on public.holidays for all using (public.can('attendance_all')) with check (public.can('attendance_all'));

drop policy advances_read on public.salary_advances;
create policy advances_read on public.salary_advances for select
  using (public.can('advance_others') or staff_id = (select id from public.me()));

-- seeing the other salon's visits, bills, payments, expenses and day closings
drop policy expenses_read on public.expenses;
create policy expenses_read on public.expenses for select
  using (public.is_active_staff() and (public.can('other_salon') or branch_id = public.my_branch()));
drop policy closings_read on public.day_closings;
create policy closings_read on public.day_closings for select
  using (public.is_active_staff() and (public.can('other_salon') or branch_id = public.my_branch()));
drop policy visits_read on public.visits;
create policy visits_read on public.visits for select
  using (public.is_active_staff() and (public.can('other_salon') or branch_id = public.my_branch()));
drop policy lines_read on public.visit_lines;
create policy lines_read on public.visit_lines for select
  using (exists (select 1 from public.visits v where v.id = visit_id
                 and public.is_active_staff() and (public.can('other_salon') or v.branch_id = public.my_branch())));
drop policy line_staff_read on public.visit_line_staff;
create policy line_staff_read on public.visit_line_staff for select
  using (exists (select 1 from public.visit_lines l join public.visits v on v.id = l.visit_id
                 where l.id = line_id and public.is_active_staff()
                   and (public.can('other_salon') or v.branch_id = public.my_branch())));
drop policy bills_read on public.bills;
create policy bills_read on public.bills for select
  using (public.is_active_staff() and (public.can('other_salon') or branch_id = public.my_branch()));
drop policy payments_read on public.payments;
create policy payments_read on public.payments for select
  using (public.is_active_staff() and (public.can('other_salon') or branch_id = public.my_branch()));

do $$
begin
  if to_regclass('storage.buckets') is not null then
    execute 'drop policy if exists selfies_read on storage.objects';
    execute $p$create policy selfies_read on storage.objects for select to authenticated
               using (bucket_id = 'selfies' and (public.can('attendance_all')
                      or (storage.foldername(name))[1] = (select id::text from public.me())))$p$;
  end if;
end $$;

-- ---------------------------------------------------------------- functions: the old "managers only" checks become switches
-- from 0011_stock_and_void.sql
create or replace function public.dashboard_today(p_branch uuid default null, p_date date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  d date := coalesce(p_date, public.business_date());
  svc bigint; prod bigint; mem bigint; nbills int; nnew int; nret int;
  cash bigint; upi bigint; due_created bigint; due_collected bigint; exp bigint; adv bigint; open_v int;
  cashs jsonb; staff_t jsonb;
begin
  perform public.require_perm('dashboard');

  select coalesce(sum(l.net_price) filter (where l.kind = 'service'), 0),
         coalesce(sum(l.net_price) filter (where l.kind = 'product'), 0),
         coalesce(sum(l.net_price) filter (where l.kind = 'membership'), 0)
    into svc, prod, mem
    from public.bills b join public.visit_lines l on l.visit_id = b.visit_id and l.status = 'active'
   where b.status = 'final' and b.business_date = d and (p_branch is null or b.branch_id = p_branch);

  select count(*), coalesce(sum(new_due), 0) into nbills, due_created
    from public.bills b where b.status = 'final' and b.business_date = d and (p_branch is null or b.branch_id = p_branch);

  select count(*) filter (where not exists (select 1 from public.bills o where o.client_id = x.client_id
                                              and o.status = 'final' and o.business_date < d)),
         count(*) filter (where exists (select 1 from public.bills o where o.client_id = x.client_id
                                          and o.status = 'final' and o.business_date < d))
    into nnew, nret
    from (select distinct client_id from public.bills b
           where b.status = 'final' and b.business_date = d and (p_branch is null or b.branch_id = p_branch)) x;

  select coalesce(sum(case when kind = 'refund' then -amount else amount end) filter (where mode = 'cash'), 0),
         coalesce(sum(case when kind = 'refund' then -amount else amount end) filter (where mode = 'upi'), 0),
         coalesce(sum(amount) filter (where kind = 'due_collection'), 0)
    into cash, upi, due_collected
    from public.payments p where p.business_date = d and (p_branch is null or p.branch_id = p_branch);

  select coalesce(sum(amount), 0) into exp from public.expenses e
   where e.business_date = d and e.status = 'active' and (p_branch is null or e.branch_id = p_branch);
  select coalesce(sum(amount), 0) into adv from public.salary_advances a
   where a.business_date = d and a.status = 'active' and (p_branch is null or a.branch_id = p_branch);
  select count(*) into open_v from public.visits v
   where v.status = 'open' and (p_branch is null or v.branch_id = p_branch);

  select coalesce(jsonb_agg(jsonb_build_object('branch_id', br.id, 'code', br.code, 'closed', sm.closed,
           'expected', sm.expected, 'counted', c.counted, 'difference', c.difference, 'open_visits', sm.open_visits)
           order by br.code), '[]')
    into cashs
    from public.branches br
    cross join lateral public.day_summary(br.id, d) sm
    left join public.day_closings c on c.branch_id = br.id and c.business_date = d and c.status = 'closed'
   where p_branch is null or br.id = p_branch;

  select coalesce(jsonb_agg(jsonb_build_object('staff_id', s.id, 'name', s.name, 'branch_id', s.branch_id,
           'status', g.status, 'in_at', g.in_at, 'services', coalesce(c.n, 0), 'credit', coalesce(c.credit, 0))
           order by s.name), '[]')
    into staff_t
    from public.staff s
    left join lateral (select * from public.attendance_grid(d, d, s.branch_id, s.id) limit 1) g on true
    left join lateral (
      select count(*) n, sum(round(vl.net_price * vls.share))::bigint credit
        from public.visit_line_staff vls
        join public.visit_lines vl on vl.id = vls.line_id and vl.kind = 'service' and vl.status = 'active'
        join public.bills bb on bb.visit_id = vl.visit_id and bb.status = 'final' and bb.business_date = d
       where vls.staff_id = s.id) c on true
   where s.status = 'active' and (p_branch is null or s.branch_id = p_branch);

  return jsonb_build_object('date', d, 'services', svc, 'products', prod, 'memberships', mem,
    'net_sales', svc + prod + mem, 'bills', nbills, 'clients_new', nnew, 'clients_returning', nret,
    'cash', cash, 'upi', upi, 'dues_created', due_created, 'dues_collected', due_collected,
    'expenses', exp, 'advances', adv, 'open_visits', open_v, 'cash_status', cashs, 'staff', staff_t);
end $$;

-- from 0012_roles.sql
create or replace function public.dashboard_month(p_branch uuid default null, p_month date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  ms date := date_trunc('month', coalesce(p_month, public.business_date()))::date;
  me date := (date_trunc('month', coalesce(p_month, public.business_date())) + interval '1 month - 1 day')::date;
  last date; elapsed int; branches_j jsonb; daily_j jsonb; cats_j jsonb; top_j jsonb;
begin
  perform public.require_perm('dashboard');
  last := least(me, public.business_date());
  elapsed := greatest(1, extract(day from last)::int);

  select coalesce(jsonb_agg(x order by x->>'code'), '[]') into branches_j from (
    select jsonb_build_object(
      'branch_id', br.id, 'code', br.code, 'name', br.name,
      'net_sales', ns.v,
      'gate', coalesce(public.setting_num('incentive_gate_paise'), 25000000)::bigint,
      'projected', case when last < me then round(ns.v::numeric / elapsed * extract(day from me))::bigint else ns.v end,
      'staff', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'staff_id', s.id, 'name', s.name, 'salary', case when public.is_admin() then public.salary_on(s.id, last) end,
          'credit', cr.v,
          'target', case when public.is_admin() then public.salary_on(s.id, last) * coalesce(public.setting_num('incentive_multiple'), 3)::bigint end,
          'incentive', case when public.is_admin() then public.incentive_amount(cr.v, public.salary_on(s.id, last), ns.v) end,
          'present', coalesce(a.present, 0), 'absent', coalesce(a.absent, 0), 'half', coalesce(a.half, 0), 'short', coalesce(a.short, 0))
          order by s.name), '[]')
        from public.staff s
        cross join lateral (
          select coalesce(sum(round(vl.net_price * vls.share)), 0)::bigint v
            from public.visit_line_staff vls
            join public.visit_lines vl on vl.id = vls.line_id and vl.kind = 'service' and vl.status = 'active'
            join public.bills bb on bb.visit_id = vl.visit_id and bb.status = 'final' and bb.business_date between ms and me
           where vls.staff_id = s.id) cr
        left join lateral (
          select count(*) filter (where g.status in ('present','present_short','extra_day','extra_half')) present,
                 count(*) filter (where g.status = 'absent') absent,
                 count(*) filter (where g.status = 'half_day') half,
                 count(*) filter (where g.short_minutes > 0) short
            from public.attendance_grid(ms, last, s.branch_id, s.id) g) a on true
        where s.status = 'active' and s.branch_id = br.id)
    ) x
    from public.branches br
    cross join lateral (
      select coalesce(sum(l.net_price), 0)::bigint v
        from public.bills b join public.visit_lines l on l.visit_id = b.visit_id and l.status = 'active' and l.kind in ('service','product')
       where b.status = 'final' and b.branch_id = br.id and b.business_date between ms and me) ns
    where p_branch is null or br.id = p_branch
  ) q;

  select coalesce(jsonb_agg(jsonb_build_object('date', dd, 'amount', coalesce(t.v, 0)) order by dd), '[]') into daily_j
    from generate_series(ms, last, interval '1 day') dd
    left join (select b.business_date dte, sum(l.net_price)::bigint v
                 from public.bills b join public.visit_lines l on l.visit_id = b.visit_id and l.status = 'active' and l.kind in ('service','product')
                where b.status = 'final' and b.business_date between ms and me and (p_branch is null or b.branch_id = p_branch)
                group by 1) t on t.dte = dd::date;

  select coalesce(jsonb_agg(jsonb_build_object('category', c.name, 'amount', s.v) order by s.v desc), '[]') into cats_j from (
    select sv.category_id, sum(l.net_price)::bigint v
      from public.bills b join public.visit_lines l on l.visit_id = b.visit_id and l.status = 'active' and l.kind = 'service'
      join public.services sv on sv.id = l.item_id
     where b.status = 'final' and b.business_date between ms and me and (p_branch is null or b.branch_id = p_branch)
     group by 1) s join public.service_categories c on c.id = s.category_id;

  select coalesce(jsonb_agg(jsonb_build_object('name', t.name, 'count', t.n, 'amount', t.v) order by t.v desc), '[]') into top_j from (
    select l.name, sum(l.qty)::int n, sum(l.net_price)::bigint v
      from public.bills b join public.visit_lines l on l.visit_id = b.visit_id and l.status = 'active' and l.kind = 'service'
     where b.status = 'final' and b.business_date between ms and me and (p_branch is null or b.branch_id = p_branch)
     group by l.name order by v desc limit 10) t;

  return jsonb_build_object('month', ms, 'days_elapsed', elapsed, 'days_in_month', extract(day from me)::int,
    'branches', branches_j, 'daily', daily_j, 'categories', cats_j, 'top_services', top_j);
end $$;

-- from 0008_dashboard.sql
create or replace function public.see_flag(p_id uuid, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_perm('flags');
begin
  update public.flags set seen_at = coalesce(seen_at, now()), seen_by = auth.uid(),
         note = case when nullif(btrim(coalesce(p_note, '')), '') is null then note
                     when note is null then 'Manager: ' || btrim(p_note)
                     else note || E'\nManager: ' || btrim(p_note) end
   where id = p_id;
end $$;

-- from 0012_roles.sql
create or replace function public.report(p_name text, p_from date, p_to date, p_branch uuid default null)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare f date := coalesce(p_from, public.business_date() - 30); t date := coalesce(p_to, public.business_date());
begin
  perform public.require_perm('reports');
  if p_name = 'audit' then perform public.require_admin(); end if;

  if p_name = 'sales' then
    return query
    select jsonb_build_object('bill_no', b.bill_no, 'date', b.business_date, 'salon', br.code, 'client', c.name,
             'services', (select string_agg(l.name || case when l.qty > 1 then ' x' || l.qty else '' end, ', ' order by l.created_at)
                            from public.visit_lines l where l.visit_id = b.visit_id and l.status = 'active' and l.kind = 'service'),
             'staff', (select string_agg(distinct st.name, ', ')
                         from public.visit_lines l join public.visit_line_staff vs on vs.line_id = l.id
                         join public.staff st on st.id = vs.staff_id where l.visit_id = b.visit_id and l.status = 'active'),
             'subtotal', b.subtotal / 100.0, 'discount', b.discount / 100.0, 'membership', b.membership_fee / 100.0,
             'total_payable', b.total_payable / 100.0,
             'cash', coalesce((select sum(amount) from public.payments p where p.bill_id = b.id and p.mode = 'cash'), 0) / 100.0,
             'gpay', coalesce((select sum(amount) from public.payments p where p.bill_id = b.id and p.mode = 'upi'), 0) / 100.0,
             'due_left', b.new_due / 100.0)
      from public.bills b join public.branches br on br.id = b.branch_id join public.clients c on c.id = b.client_id
     where b.status = 'final' and b.business_date between f and t and (p_branch is null or b.branch_id = p_branch)
     order by b.business_date, b.bill_no limit 2000;

  elsif p_name = 'staff_performance' then
    return query
    select jsonb_build_object('staff', s.name, 'salon', br.code, 'services', x.n, 'bills_worked', x.bills,
             'credit', x.credit / 100.0, 'avg_per_bill', case when x.bills > 0 then round(x.credit / 100.0 / x.bills) else 0 end,
             'discounted_bills', x.disc_bills)
      from public.staff s join public.branches br on br.id = s.branch_id
      cross join lateral (
        select count(*) n, count(distinct b.id) bills, coalesce(sum(round(l.net_price * vs.share)), 0)::bigint credit,
               count(distinct b.id) filter (where b.discount > 0) disc_bills
          from public.visit_line_staff vs
          join public.visit_lines l on l.id = vs.line_id and l.kind = 'service' and l.status = 'active'
          join public.bills b on b.visit_id = l.visit_id and b.status = 'final' and b.business_date between f and t
         where vs.staff_id = s.id) x
     where s.status = 'active' and (p_branch is null or s.branch_id = p_branch)
     order by x.credit desc;

  elsif p_name = 'discounts' then
    return query
    select u.j from (
      select jsonb_build_object('type', 'Price below list', 'date', v.business_date, 'salon', br.code, 'client', c.name,
               'staff', coalesce(st.name, ''), 'item', l.name, 'amount', (l.list_price - l.price) * l.qty / 100.0, 'reason', l.flag_reason) j, v.business_date d
        from public.visit_lines l join public.visits v on v.id = l.visit_id join public.branches br on br.id = v.branch_id
        join public.clients c on c.id = v.client_id left join public.staff st on st.auth_user_id = l.created_by
       where l.flagged and l.status = 'active' and v.business_date between f and t and (p_branch is null or v.branch_id = p_branch)
      union all
      select jsonb_build_object('type', 'Bill discount', 'date', b.business_date, 'salon', br.code, 'client', c.name,
               'staff', coalesce(st.name, ''), 'item', b.bill_no, 'amount', b.discount / 100.0, 'reason', b.discount_reason), b.business_date
        from public.bills b join public.branches br on br.id = b.branch_id join public.clients c on c.id = b.client_id
        left join public.staff st on st.auth_user_id = b.created_by
       where b.discount > 0 and b.status = 'final' and b.business_date between f and t and (p_branch is null or b.branch_id = p_branch)
    ) u order by u.d limit 2000;

  elsif p_name = 'dues' then
    return query
    select jsonb_build_object('client', c.name, 'phone', c.phone, 'due', bal.v / 100.0, 'since', bal.since)
      from public.clients c
      cross join lateral (select sum(amount) v, (min(created_at) filter (where type = 'due_added'))::date since
                            from public.client_ledger where client_id = c.id) bal
     where bal.v > 0 order by bal.since nulls last limit 2000;

  elsif p_name = 'prime' then
    return query
    select jsonb_build_object('client', c.name, 'phone', c.phone, 'start', m.start_date, 'end', m.end_date,
             'status', case when m.end_date < public.business_date() then 'Expired'
                            when m.end_date <= public.business_date() + 30 then 'Expiring in 30 days' else 'Active' end)
      from (select distinct on (client_id) * from public.memberships order by client_id, end_date desc) m
      join public.clients c on c.id = m.client_id
     order by m.end_date limit 2000;

  elsif p_name = 'expenses' then
    return query
    select jsonb_build_object('date', e.business_date, 'salon', br.code, 'category', e.category, 'title', e.title,
             'amount', e.amount / 100.0, 'paid_from', e.paid_from, 'by', coalesce(st.name, ''), 'receipt', e.receipt_path is not null)
      from public.expenses e join public.branches br on br.id = e.branch_id left join public.staff st on st.auth_user_id = e.created_by
     where e.status = 'active' and e.business_date between f and t and (p_branch is null or e.branch_id = p_branch)
     order by e.business_date limit 2000;

  elsif p_name = 'cash_closings' then
    return query
    select jsonb_build_object('date', d.business_date, 'salon', br.code, 'opening', d.opening / 100.0, 'expected', d.expected / 100.0,
             'counted', d.counted / 100.0, 'difference', d.difference / 100.0, 'gpay_expected', d.upi_expected / 100.0,
             'closed_by', coalesce(st.name, ''), 'status', d.status, 'note', d.note)
      from public.day_closings d join public.branches br on br.id = d.branch_id left join public.staff st on st.auth_user_id = d.created_by
     where d.business_date between f and t and (p_branch is null or d.branch_id = p_branch)
     order by d.business_date limit 2000;

  elsif p_name = 'attendance' then
    return query
    select jsonb_build_object('staff', g.name, 'date', g.date, 'status', g.status,
             'in', to_char(g.in_at at time zone 'Asia/Kolkata', 'HH24:MI'), 'out', to_char(g.out_at at time zone 'Asia/Kolkata', 'HH24:MI'),
             'worked_min', g.worked_minutes, 'short_min', g.short_minutes, 'auto_closed', g.auto_closed, 'corrected', g.corrected)
      from public.attendance_grid(f, t, p_branch, null) g order by g.date, g.name limit 5000;

  elsif p_name = 'audit' then
    return query
    select jsonb_build_object('when', to_char(a.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD HH24:MI'),
             'who', coalesce(st.name, st.email, ''), 'table', a.table_name, 'action', a.action,
             'reason', a.reason, 'before', a.before, 'after', a.after)
      from public.audit_log a left join public.staff st on st.auth_user_id = a.actor
     where (a.created_at at time zone 'Asia/Kolkata')::date between f and t
     order by a.created_at desc limit 500;

  else
    raise exception 'Unknown report %', p_name;
  end if;
end $$;

-- from 0011_stock_and_void.sql
create or replace function public.void_bill(p_bill uuid, p_reason text) returns public.bills
language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_perm('void_bill'); b public.bills; net bigint; p record; pl record;
begin
  if coalesce(btrim(p_reason), '') = '' then raise exception 'A reason is needed to void a bill'; end if;
  select * into b from public.bills where id = p_bill for update;
  if not found then raise exception 'Bill not found'; end if;
  if b.status = 'void' then raise exception 'This bill is already void'; end if;

  select coalesce(sum(amount), 0) into net from public.client_ledger where bill_id = b.id;
  if net <> 0 then
    insert into public.client_ledger(client_id, branch_id, bill_id, type, amount, reason, created_by)
    values (b.client_id, b.branch_id, b.id, 'adjustment', -net, 'Void ' || b.bill_no || ': ' || p_reason, auth.uid());
  end if;

  for p in select mode, sum(amount) amt from public.payments where bill_id = b.id and kind = 'bill' group by mode loop
    insert into public.payments(branch_id, client_id, bill_id, mode, amount, kind, created_by)
    values (b.branch_id, b.client_id, b.id, p.mode, p.amt, 'refund', auth.uid());
  end loop;

  for pl in select item_id, sum(qty)::int qty from public.visit_lines
             where visit_id = b.visit_id and status = 'active' and kind = 'product' group by item_id loop
    insert into public.stock_movements(branch_id, product_id, type, qty, ref, note, created_by)
    values (b.branch_id, pl.item_id, 'void_return', pl.qty, b.id, 'Void ' || b.bill_no, auth.uid());
  end loop;

  update public.memberships set void = true where bill_id = b.id;
  update public.bills set status = 'void', void_reason = p_reason where id = b.id returning * into b;
  insert into public.flags(type, branch_id, staff_id, amount, ref_table, ref_id, note, created_by)
  values ('bill_voided', b.branch_id, s.id, b.total_payable, 'bills', b.id, b.bill_no || ': ' || p_reason, auth.uid());
  return b;
end $$;

-- from 0014_overtime_and_approvals.sql
create or replace function public.correct_attendance(
  p_staff uuid, p_date date, p_in time, p_out time, p_reason text)
returns public.attendance language plpgsql security definer set search_path = public as $$
declare m public.staff := public.require_perm('attendance_all'); t public.staff; cur public.attendance;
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

-- from 0010_exit_and_makeup.sql
create or replace function public.attendance_grid(
  p_from date, p_to date, p_branch uuid default null, p_staff uuid default null)
returns table (
  staff_id uuid, name text, branch_id uuid, date date, status text, in_at timestamptz, out_at timestamptz,
  worked_minutes int, short_minutes int, auto_closed boolean, corrected boolean, in_photo text, out_photo text, in_accuracy double precision)
language plpgsql stable security definer set search_path = public as $$
declare me public.staff := public.require_staff(); last_day date := least(p_to, public.business_date());
begin
  return query
  select s.id, s.name, s.branch_id, d::date,
    case when a.id is not null then a.status
         when h.id is not null then 'holiday'
         when l.id is not null then 'leave'
         when o.off is not null and extract(dow from d)::int = o.off then 'off'
         when d::date = public.business_date() then 'pending'
         else 'absent' end,
    a.in_at, a.out_at,
    case when a.out_at is not null then floor(extract(epoch from (a.out_at - a.in_at)) / 60)::int end,
    coalesce(a.short_minutes, 0), coalesce(a.auto_closed, false), a.corrected_reason is not null,
    a.in_photo, a.out_photo, a.in_accuracy
  from public.staff s
  cross join generate_series(p_from, last_day, interval '1 day') d
  left join public.attendance a on a.staff_id = s.id and a.date = d::date
  left join public.holidays h on h.branch_id = s.branch_id and h.date = d::date and h.status = 'active'
  left join public.leaves l on l.staff_id = s.id and l.date = d::date and l.status = 'active'
  left join lateral (select t.weekly_off_day as off from public.staff_terms t
                      where t.staff_id = s.id and t.effective_from <= d::date
                      order by t.effective_from desc limit 1) o on true
  where (s.status = 'active' or (p_staff is not null and s.id = p_staff))
    and d::date >= s.joined_on and d::date <= coalesce(s.last_working_on, d::date)
    and (case when public.can('attendance_all') then (p_branch is null or s.branch_id = p_branch) and (p_staff is null or s.id = p_staff)
              else s.id = me.id end)
  order by s.name, d;
end $$;

-- from 0014_overtime_and_approvals.sql
create or replace function public.set_shift(p_staff uuid, p_start time, p_end time, p_reason text default null) returns text
language plpgsql security definer set search_path = public as $$
declare m public.staff := public.require_perm('staff'); t public.staff;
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

-- from 0014_overtime_and_approvals.sql
create or replace function public.set_weekly_off(p_staff uuid, p_day int, p_reason text default null) returns text
language plpgsql security definer set search_path = public as $$
declare m public.staff := public.require_perm('staff'); cur smallint;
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

-- from 0012_roles.sql
create or replace function public.staff_schedule() returns table (staff_id uuid, weekly_off_day smallint)
language sql stable security definer set search_path = public as $$
  select s.id, (select t.weekly_off_day from public.staff_terms t where t.staff_id = s.id
                 and t.effective_from <= public.business_date() order by t.effective_from desc limit 1)
    from public.staff s where public.can('staff')
$$;

-- from 0002_clients_billing.sql
create or replace function public.adjust_due(p_client uuid, p_amount bigint, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff();
begin
  if not public.can('adjust_due') then raise exception 'You are not allowed to change dues. Ask the admin.'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'A reason is needed'; end if;
  insert into public.client_ledger(client_id, type, amount, reason, created_by)
  values (p_client, 'adjustment', p_amount, p_reason, auth.uid());
  insert into public.flags(type, staff_id, amount, ref_table, ref_id, note, created_by)
  values ('due_adjusted', s.id, p_amount, 'clients', p_client, p_reason, auth.uid());
  return public.client_balance(p_client);
end $$;

-- from 0004_cash.sql
create or replace function public.reopen_day(p_branch uuid, p_date date, p_reason text)
returns public.day_closings language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); row public.day_closings;
begin
  if not public.can('reopen_day') then raise exception 'You are not allowed to reopen a day. Ask the admin.'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'A reason is needed to reopen a day'; end if;
  update public.day_closings set status = 'reopened', reopen_reason = p_reason
   where branch_id = p_branch and business_date = p_date and status = 'closed' returning * into row;
  if not found then raise exception 'That day is not closed'; end if;
  insert into public.flags(type, branch_id, staff_id, ref_table, ref_id, note, created_by)
  values ('day_reopened', p_branch, s.id, 'day_closings', row.id, p_reason, auth.uid());
  return row;
end $$;

-- from 0002_clients_billing.sql
create or replace function public.require_branch(p_branch uuid) returns public.staff
language plpgsql stable security definer set search_path = public as $$
declare s public.staff := public.require_staff();
begin
  if not public.can('other_salon') and s.branch_id is distinct from p_branch then
    raise exception 'That belongs to the other salon';
  end if;
  return s;
end $$;

-- from 0004_cash.sql
create or replace function public.resolve_branch(p_branch uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare s public.staff := public.require_staff();
begin
  return case when public.can('other_salon') then coalesce(p_branch, s.branch_id) else s.branch_id end;
end $$;

-- from 0002_clients_billing.sql
create or replace function public.start_visit(p_client uuid, p_branch uuid default null)
returns public.visits language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); b uuid; v public.visits;
begin
  b := case when public.can('other_salon') then coalesce(p_branch, s.branch_id) else s.branch_id end;
  if b is null then raise exception 'No salon selected'; end if;
  begin
    insert into public.visits(branch_id, client_id, created_by) values (b, p_client, auth.uid()) returning * into v;
  exception when unique_violation then
    raise exception 'This client already has an open visit';
  end;
  return v;
end $$;

-- from 0002_clients_billing.sql
create or replace function public.collect_dues(
  p_client uuid, p_cash bigint default 0, p_upi bigint default 0, p_upi_ref text default null, p_branch uuid default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); b uuid; total bigint := coalesce(p_cash,0) + coalesce(p_upi,0);
begin
  b := case when public.can('other_salon') then coalesce(p_branch, s.branch_id) else s.branch_id end;
  if total <= 0 then raise exception 'Enter an amount to collect'; end if;
  if coalesce(p_cash,0) < 0 or coalesce(p_upi,0) < 0 then raise exception 'Amounts cannot be negative'; end if;
  if coalesce(p_cash,0) > 0 then
    insert into public.payments(branch_id, client_id, mode, amount, kind, created_by)
    values (b, p_client, 'cash', p_cash, 'due_collection', auth.uid());
  end if;
  if coalesce(p_upi,0) > 0 then
    insert into public.payments(branch_id, client_id, mode, amount, upi_ref_last4, kind, created_by)
    values (b, p_client, 'upi', p_upi, nullif(right(coalesce(p_upi_ref,''), 4), ''), 'due_collection', auth.uid());
  end if;
  insert into public.client_ledger(client_id, branch_id, type, amount, reason, created_by)
  values (p_client, b, 'due_paid', -total, 'Dues collected', auth.uid());
  return public.client_balance(p_client);
end $$;

-- from 0004_cash.sql
create or replace function public.resolve_date(p_date date) returns date
language plpgsql stable security definer set search_path = public as $$
declare s public.staff := public.require_staff(); d date := coalesce(p_date, public.business_date());
begin
  if d > public.business_date() then raise exception 'Date cannot be in the future'; end if;
  if not public.can('backdate') and d <> public.business_date() then raise exception 'Only today can be used'; end if;
  return d;
end $$;

-- from 0004_cash.sql
create or replace function public.edit_expense(
  p_id uuid, p_amount bigint, p_category text, p_title text, p_paid_from text, p_reason text default null)
returns public.expenses language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); e public.expenses; closed boolean;
begin
  select * into e from public.expenses where id = p_id for update;
  if not found or e.status <> 'active' then raise exception 'Expense not found'; end if;
  perform public.require_branch(e.branch_id);
  closed := public.day_is_closed(e.branch_id, e.business_date);
  if not public.can('manage_expenses') then
    if e.created_by is distinct from auth.uid() then raise exception 'You can edit only your own expenses'; end if;
    if closed then raise exception 'The day is closed. Ask a manager to edit this'; end if;
  elsif closed and coalesce(btrim(p_reason), '') = '' then
    raise exception 'A reason is needed to edit an expense on a closed day';
  end if;
  update public.expenses set amount = p_amount, category = p_category, title = p_title, paid_from = p_paid_from
   where id = p_id returning * into e;
  if closed then
    insert into public.flags(type, branch_id, staff_id, amount, ref_table, ref_id, note, created_by)
    values ('closed_day_edited', e.branch_id, s.id, e.amount, 'expenses', e.id, p_reason, auth.uid());
  end if;
  return e;
end $$;

-- from 0004_cash.sql
create or replace function public.void_expense(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); e public.expenses; closed boolean;
begin
  select * into e from public.expenses where id = p_id for update;
  if not found or e.status <> 'active' then raise exception 'Expense not found'; end if;
  perform public.require_branch(e.branch_id);
  closed := public.day_is_closed(e.branch_id, e.business_date);
  if not public.can('manage_expenses') then
    if e.created_by is distinct from auth.uid() then raise exception 'You can remove only your own expenses'; end if;
    if closed then raise exception 'The day is closed. Ask a manager to remove this'; end if;
  elsif closed and coalesce(btrim(p_reason), '') = '' then
    raise exception 'A reason is needed on a closed day';
  end if;
  update public.expenses set status = 'void' where id = p_id;
  if closed then
    insert into public.flags(type, branch_id, staff_id, amount, ref_table, ref_id, note, created_by)
    values ('closed_day_edited', e.branch_id, s.id, e.amount, 'expenses', e.id, p_reason, auth.uid());
  end if;
end $$;

-- from 0004_cash.sql
create or replace function public.add_advance(
  p_staff uuid, p_amount bigint, p_paid_from text default 'drawer', p_note text default null,
  p_branch uuid default null, p_date date default null)
returns public.salary_advances language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); a public.salary_advances; b uuid := public.resolve_branch(p_branch);
begin
  if not public.can('advance_others') and p_staff is distinct from s.id then raise exception 'You can log an advance only for yourself'; end if;
  if not exists (select 1 from public.staff where id = p_staff and status = 'active') then raise exception 'Unknown staff member'; end if;
  insert into public.salary_advances(staff_id, branch_id, business_date, amount, paid_from, note, created_by)
  values (p_staff, b, public.resolve_date(p_date), p_amount, p_paid_from, p_note, auth.uid())
  returning * into a;
  return a;
end $$;

-- from 0002_clients_billing.sql
create or replace function public.line_guard(p_line uuid, p_owner_only boolean)
returns public.visit_lines language plpgsql security definer set search_path = public as $$
declare s public.staff := public.require_staff(); l public.visit_lines; v public.visits;
begin
  select * into l from public.visit_lines where id = p_line for update;
  if not found then raise exception 'Line not found'; end if;
  select * into v from public.visits where id = l.visit_id;
  perform public.require_branch(v.branch_id);
  if v.status <> 'open' then raise exception 'Visit is not open'; end if;
  if l.status <> 'active' then raise exception 'Line was removed'; end if;
  if not public.can('edit_others_lines') then
    if p_owner_only and l.created_by is distinct from auth.uid() then
      raise exception 'You can change only your own lines';
    elsif not p_owner_only and not exists (select 1 from public.visit_line_staff where line_id = l.id and staff_id = s.id) then
      raise exception 'You are not on this line';
    end if;
  end if;
  return l;
end $$;
