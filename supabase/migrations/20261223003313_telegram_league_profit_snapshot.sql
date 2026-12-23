-- Snapshot settled league performance at delivery for the same bot, model and selection.
-- Units are normalized to stake 1u per signal; pending, void and changed fixtures are excluded.
create function scanner.alert_league_profit(p_bot uuid,p_model text,p_lid int,p_market text,p_fid int)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object(
  'league',jsonb_build_object('n',count(*),'fixtures',count(distinct p.fid),'profit',round(sum(p.profit),2),'yield',round(100*sum(p.profit)/nullif(count(*),0),2)),
  'market',jsonb_build_object('n',count(*) filter(where p.market=p_market),'fixtures',count(distinct p.fid) filter(where p.market=p_market),
   'profit',round(sum(p.profit) filter(where p.market=p_market),2),
   'yield',round(100*(sum(p.profit) filter(where p.market=p_market))/nullif(count(*) filter(where p.market=p_market),0),2)))
 from public.sc_picks p join public.sc_games g on g.id=p.fid and g.kick=p.entry_kick
 where p.bot=p_bot and p.rules->>'model'=p_model and g.lid=p_lid and p.fid<>p_fid
 and p.eval_state='eligible' and p.profit<>0 and p.created<=now()
 and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
$$;
revoke all on function scanner.alert_league_profit(uuid,text,int,text,int) from public,anon,authenticated;

-- Compute once for the single claimed alert, only for an account with league-profit permission.
-- Preserve the immutable delivery snapshot in original_signal (also used when editing the result).
do $patch$
declare ddl text:=pg_get_functiondef('public.sc_telegram(text,text,bigint,bigint,int)'::regprocedure);
 marker text:=$old$if payload is not null then
update scanner.alerts set original_signal=payload$old$;
 replacement text:=$new$if payload is not null then
 payload:=payload||coalesce((select jsonb_build_object('league_profit',scanner.alert_league_profit(a.bot,a.model,g.lid,a.market,a.fid))
  from scanner.alerts a join public.sc_bots b on b.id=a.bot
  join public.sc_games g on g.id=a.fid and g.kick=a.kick
  where a.id=(payload->>'id')::bigint and scanner.has_access(b.owner,'league_profit')),'{}'::jsonb);
update scanner.alerts set original_signal=payload$new$;
begin
 if (length(ddl)-length(replace(ddl,marker,'')))/length(marker)<>1 then raise exception 'Unexpected Telegram claim definition';end if;
 execute replace(ddl,marker,replacement);
end $patch$;

-- Live stats are kept separate by model, HT/FT and league, as of the entry's recording time.
create function scanner.live_alert_league_profit(p scanner.live_paper_picks) returns text
language sql stable set search_path='' as $$
 select '📈 Profit liga · OMG '||p.period||': '||case when count(*)=0 then 'Sin muestra liquidada'
 else (case when sum(x.profit)>0 then '+' else '' end)||round(sum(x.profit),2)::text||' u · Yield '||
  (case when sum(x.profit)>0 then '+' else '' end)||round(100*sum(x.profit)/count(*),2)::text||'% · '||count(*)::text||' señales'
 end
 from scanner.live_paper_picks x
 where x.model=p.model and x.period=p.period and x.lid=p.lid and x.fid<>p.fid
 and x.result_state in ('won','lost') and x.profit<>0 and x.settled_at<=p.recorded_at
$$;
revoke all on function scanner.live_alert_league_profit(scanner.live_paper_picks) from public,anon,authenticated;

-- This shared payload is used by the independent Telegram LIVE worker and existing phone notifications.
do $patch$
declare ddl text:=pg_get_functiondef('scanner.live_paper_push_payload(scanner.live_paper_picks)'::regprocedure);
 marker text:=$old$'body',p.home_name$old$;
 replacement text:=$new$'body',coalesce((select l.name||' · '||l.country from public.sc_leagues l where l.id=p.lid),'Liga '||p.lid::text)||E'\n'||p.home_name$new$;
 tail_marker text:=$old$||E'\nSimulación · Cuota capturada '$old$;
 tail_new text:=$new$||E'\n'||scanner.live_alert_league_profit(p)||E'\nSimulación · Cuota capturada '$new$;
begin
 if (length(ddl)-length(replace(ddl,marker,'')))/length(marker)<>1 or (length(ddl)-length(replace(ddl,tail_marker,'')))/length(tail_marker)<>1 then
  raise exception 'Unexpected live payload definition';
 end if;
 execute replace(replace(ddl,marker,replacement),tail_marker,tail_new);
end $patch$;
