-- Stock tracking is switched off for now. Products can still be sold and stock movements
-- are still recorded quietly, but "stock went negative" flags are not raised.
-- To switch it back on: update public.settings set value = 'true' where key = 'stock_tracking';

insert into public.settings(key, value) values ('stock_tracking', 'false') on conflict do nothing;

create or replace function public.skip_stock_flags() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.type = 'stock_negative'
     and coalesce((select value from public.settings where key = 'stock_tracking'), 'false'::jsonb) <> 'true'::jsonb then
    return null;
  end if;
  return new;
end $$;
revoke execute on function public.skip_stock_flags() from public, authenticated;

drop trigger if exists flags_skip_stock on public.flags;
create trigger flags_skip_stock before insert on public.flags
  for each row execute function public.skip_stock_flags();
