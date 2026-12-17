alter table public.sc_bots
add column stake numeric(14,2) not null default 1 check(stake>0 and stake<='999999999999.99'::numeric),
add column stake_unit text not null default 'u' check(stake_unit in ('u','MXN'));
grant update(stake,stake_unit) on public.sc_bots to anon,authenticated;
notify pgrst,'reload schema';