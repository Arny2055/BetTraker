-- The owner can use the full 200-league catalog; preserve account isolation and other existing limits.
alter policy own on public.sc_bots
 with check (
  owner=(select scanner.verified_account())
  and cardinality(leagues)<=case when owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then 200 else 100 end
  and cardinality(markets)<=7
  and abs(emin)<=1000000::numeric
  and abs(emax)<=1000000::numeric
  and omax<=100000::numeric
 );