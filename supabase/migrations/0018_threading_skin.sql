-- Threading (renamed from "Enhancements" in the live data) is a face service: Prime skin rate.
update public.service_categories set prime_group = 'skin'
 where name in ('Threading', 'Enhancements') and prime_group = 'none';
