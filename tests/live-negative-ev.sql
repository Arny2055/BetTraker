-- Disposable PG17 only: no provider requests, Telegram or production data.
begin;
-- Synthetic permission context for real configuration RPCs. Rolled back.
create or replace function public.sc_capacity() returns jsonb
language sql stable as $$select jsonb_build_object('manage_accounts',current_setting('betags.test_ev_owner',true)='yes')$$;
do $test$
declare
 b scanner.live_paper_bots%rowtype;
 saved timestamptz;
begin
 select * into strict b from scanner.live_paper_bots where period='HT' and model='dixon_robinson_minute_v1';
 perform set_config('betags.test_ev_owner','no',true);
 begin
   perform public.sc_live_paper_config_v3(b.model,55,b.period,b.active,-5,15,25,1.01,100,b.updated_at);
   raise exception 'Non-owner allowed';
 exception when raise_exception then if sqlerrm<>'Denied' then raise; end if; end;
 perform set_config('betags.test_ev_owner','yes',true);
 perform public.sc_live_paper_config(b.period,b.active,-5);
 assert (select min_ev=-5 from scanner.live_paper_bots where period=b.period and model=b.model);
 select updated_at into saved from scanner.live_paper_bots where period=b.period and model=b.model;
 perform public.sc_live_paper_config_v2(b.period,b.active,-10,15,25,1.01,100,saved);
 assert (select min_ev=-10 from scanner.live_paper_bots where period=b.period and model=b.model);
 select updated_at into saved from scanner.live_paper_bots where period=b.period and model=b.model;
 perform public.sc_live_paper_config_v3(b.model,55,b.period,b.active,-100,15,25,1.01,100,saved);
 assert (select min_ev=-100 and active=b.active and min_probability=55 from scanner.live_paper_bots where period=b.period and model=b.model);
 -- Concurrency guard still prevents use of the stale timestamp.
 begin
   perform public.sc_live_paper_config_v3(b.model,55,b.period,b.active,-5,15,25,1.01,100,saved-interval '1 day');
   raise exception 'Stale config allowed';
 exception when raise_exception then if sqlerrm<>'Las reglas cambiaron. Actualiza y vuelve a guardar' then raise; end if; end;
 select updated_at into saved from scanner.live_paper_bots where period=b.period and model=b.model;
 begin
   perform public.sc_live_paper_config_v3(b.model,55,b.period,b.active,-100.01,15,25,1.01,100,saved);
   raise exception 'Out-of-range negative accepted';
 exception when raise_exception then if sqlerrm<>'Reglas inválidas' then raise; end if; end;
 begin
   perform public.sc_live_paper_config_v3(b.model,55,b.period,b.active,100.01,15,25,1.01,100,saved);
   raise exception 'Out-of-range positive accepted';
 exception when raise_exception then if sqlerrm<>'Reglas inválidas' then raise; end if; end;
 begin
   update scanner.live_paper_bots set min_ev=-101 where period=b.period and model=b.model;
   raise exception 'Constraint bypassed';
 exception when check_violation then null; end;
 perform public.sc_live_paper_config_v3(b.model,55,b.period,b.active,100,15,25,1.01,100,saved);
 assert (select min_ev=100 from scanner.live_paper_bots where period=b.period and model=b.model);
 -- Pre-match range and live threshold are signed comparisons, not absolute values.
 assert (-7::numeric between -10 and -5);
 assert not (3::numeric between -10 and -5);
 assert not (-11::numeric between -10 and -5);
 assert (0.45::numeric*2-1)*100 >= -10;
 assert (0.45::numeric*2-1)*100 < 0;
 assert position('ev between b.emin and b.emax' in pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure))>0;
 assert position('ev between emin and emax' in pg_get_functiondef('scanner.scan()'::regprocedure))>0;
 assert position('<b.min_ev' in pg_get_functiondef('public.sc_live_paper_record(text,bigint)'::regprocedure))>0;
end $test$;
rollback;
