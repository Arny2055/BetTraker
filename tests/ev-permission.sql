-- Assertions run after the exact #67 versioned migration, always in an isolated transaction.
do $$
declare
 owner_id constant uuid := '11111111-1111-4111-8111-111111111111';
 a constant uuid := '22222222-2222-4222-8222-222222222222';
 other_id constant uuid := '33333333-3333-4333-8333-333333333333';
 bid constant uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0067';
 old_perms jsonb := '{"vip":true,"consensus":false,"frequency":false,"league_profit":false,"comparisons":false,"yield_filter":false,"league_mutes":false,"ev_filter":false}';
 b public.sc_bots%rowtype;
 st jsonb;
 report jsonb;
begin
 assert scanner.has_access(owner_id,'ev_filter');
 assert not scanner.has_access(a,'ev_filter');
 assert not scanner.has_access(other_id,'ev_filter');
 assert not (select active from public.sc_bots where id=bid), 'Migration pauses existing incompatible bot';
 assert (select enabled and seed_buckets ? '5_10' from scanner.bot_ev_filter where bot=bid),'Seed/config retained';
 assert not has_table_privilege('authenticated','scanner.account_access','UPDATE');
 assert not has_function_privilege('anon','public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint,numeric)','EXECUTE');
 perform set_config('test.ev_uid',a::text,true);
 begin
   perform public.sc_bot_ev_filter(bid,'get'); raise exception 'Denied RPC was accepted';
 exception when insufficient_privilege then null; end;
 begin
   update public.sc_bots set active=true where id=bid; raise exception 'Denied reactivation accepted';
 exception when insufficient_privilege then null; end;
 select * into b from public.sc_bots where id=bid;
 assert scanner.ev_range_silent(b,b.model,8),'Defense in depth: permission absent blocks filtered alert';
 begin
   perform public.sc_owner_permissions(a,0,old_perms); raise exception 'Non-admin granted own access';
 exception when insufficient_privilege then null; end;
 perform set_config('test.ev_uid',owner_id::text,true);
 st:=public.sc_owner_permissions(a,0,old_perms);
 assert (st->'permissions'->>'vip')::boolean and not (st->'permissions'->>'ev_filter')::boolean;
 assert not scanner.has_access(a,'ev_filter'), 'VIP alone grants no EV access';
 st:=public.sc_owner_permissions(a,1,old_perms||'{"ev_filter":true}'::jsonb);
 assert scanner.has_access(a,'ev_filter');
 assert not scanner.has_access(a,'yield_filter') and not scanner.has_access(a,'comparisons');
 perform set_config('test.ev_uid',a::text,true);
 report:=public.sc_backtest_prices(bid,current_date-5,current_date-1,null,0);
 assert (report->'series'->0->7) is not null and jsonb_typeof(report->'series'->0->9)='array';
 assert not (report->>'allow_yield')::boolean and not (report->>'premium_report')::boolean;
 st:=public.sc_bot_ev_filter(bid,'get');
 st:=public.sc_bot_ev_filter(bid,'seed_and_enable',true,30,current_date-5,current_date-1,null,(st->>'revision')::bigint,5);
 assert (st->>'seed_valid')::boolean;
 assert exists(select from jsonb_array_elements(st->'buckets') x where x->>'key'='5_10' and (x->>'total_n')::int=30 and (x->>'active')::boolean);
 update public.sc_bots set active=true where id=bid;
 perform set_config('test.ev_uid',owner_id::text,true);
 perform public.sc_owner_permissions(other_id,0,old_perms||'{"ev_filter":true}'::jsonb);
 perform set_config('test.ev_uid',other_id::text,true);
 begin
   perform public.sc_bot_ev_filter(bid,'get'); raise exception 'Cross-account RPC accepted';
 exception when insufficient_privilege then null; end;
 perform set_config('test.ev_uid',owner_id::text,true);
 begin
   perform public.sc_owner_permissions(a,1,old_perms); raise exception 'Stale revision accepted';
 exception when others then
   if sqlerrm not like 'Los permisos cambiaron.%' then raise; end if;
 end;
 st:=public.sc_owner_permissions(a,2,old_perms);
 assert (st->>'paused')::integer=1;
 assert not scanner.has_access(a,'ev_filter') and not (select active from public.sc_bots where id=bid);
 assert (select enabled and seed_signature like 'v2:%' from scanner.bot_ev_filter where bot=bid);
end $$;
