-- Reversible opt-in scope derived from the exact full backtest, by league and selection.
create table scanner.bt_league_scope (
 bot uuid primary key references public.sc_bots(id) on delete cascade,
 selection jsonb check(selection is null or (jsonb_typeof(selection)='object' and selection<>'{}'::jsonb)),
 source jsonb,
 revision bigint not null default 1,
 updated_at timestamptz not null default now()
);
alter table scanner.bt_league_scope enable row level security;
revoke all on scanner.bt_league_scope from public,anon,authenticated;

create function scanner.bt_scope_status(b public.sc_bots) returns jsonb
language sql stable set search_path='' as $$
 select jsonb_build_object('permitted',scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes'),
  'signature',md5(to_jsonb(b)::text),'revision',coalesce(s.revision,0),'selection',s.selection,'source',s.source,'updated_at',s.updated_at)
 from (select 1) x left join scanner.bt_league_scope s on s.bot=b.id
$$;
revoke all on function scanner.bt_scope_status(public.sc_bots) from public,anon,authenticated;

-- Keep the original population available for re-evaluation. Each result includes its full-series snapshot.
do $patch$
declare ddl text:=pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
 marker text:='return output;';
 replacement text:=$new$if can_leagues and scanner.has_access(b.owner,'league_mutes') then
 output:=output||jsonb_build_object('league_scope',scanner.bt_scope_status(b),'league_snapshot',md5((output->'series')::text));
end if;
return output;$new$;
begin
 if (length(ddl)-length(replace(ddl,marker,'')))/length(marker)<>1 then raise exception 'Unexpected backtest definition';end if;
 execute replace(ddl,marker,replacement);
end $patch$;

-- Enforce the scope before a pick/alert is created, without narrowing data collection or settlement.
do $patch$
declare ddl text:=pg_get_functiondef('scanner.scan()'::regprocedure);
 marker text:=$old$and market=any(b.markets)
where (b.scan_mode='continuous48'$old$;
 replacement text:=$new$and market=any(b.markets)
left join scanner.bt_league_scope bt_scope on bt_scope.bot=b.id
where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]),false))
and (b.scan_mode='continuous48'$new$;
begin
 if (length(ddl)-length(replace(ddl,marker,'')))/length(marker)<>1 then raise exception 'Unexpected scanner definition';end if;
 execute replace(ddl,marker,replacement);
end $patch$;

-- If either permission is withdrawn, do not silently widen the bot's scope.
do $patch$
declare ddl text:=pg_get_functiondef('scanner.bot_access_ok(public.sc_bots)'::regprocedure);
 marker text:=$old$and (cardinality(b.muted_leagues)=0 or scanner.has_access(b.owner,'league_mutes'))$old$;
 replacement text:=$new$and (cardinality(b.muted_leagues)=0 or scanner.has_access(b.owner,'league_mutes'))
 and (not exists(select 1 from scanner.bt_league_scope s where s.bot=b.id and s.selection is not null)
      or (scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes')))$new$;
begin
 if (length(ddl)-length(replace(ddl,marker,'')))/length(marker)<>1 then raise exception 'Unexpected access definition';end if;
 execute replace(ddl,marker,replacement);
end $patch$;

create function public.sc_bt_league_scope(
 target uuid, operation text default 'get', first_day date default null, last_day date default null,
 house text default null, snapshot text default null, signature text default null,
 expected_revision bigint default null, selected jsonb default null,
 min_sample int default 10, min_yield numeric default 0
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=scanner.verified_account(); b public.sc_bots%rowtype; current_status jsonb; report jsonb; new_selection jsonb; evidence jsonb; expected_count int; matched_count int; paused_alerts int:=0;
begin
 if uid is null then raise insufficient_privilege;end if;
 select * into b from public.sc_bots where id=target and owner=uid and deleted_at is null;
 if not found then raise exception 'Bot no disponible' using errcode='42501';end if;
 current_status:=scanner.bt_scope_status(b);
 if operation='get' then return current_status; end if;
 if operation not in ('apply','reset') then raise exception 'Acción no válida'; end if;
 if expected_revision is null or expected_revision<>(current_status->>'revision')::bigint then raise exception 'La selección cambió. Actualiza el bot.'; end if;
 if operation='apply' then
  if not (current_status->>'permitted')::boolean then raise insufficient_privilege;end if;
  if signature is distinct from current_status->>'signature' then raise exception 'Las reglas del bot cambiaron. Ejecuta de nuevo el backtesting.';end if;
  if first_day is null or last_day is null or first_day>last_day or last_day>=(now() at time zone 'America/Mexico_City')::date+1 then raise exception 'Revisa las fechas';end if;
  if min_sample is null or min_sample not between 1 and 5000 or min_yield is null or min_yield not between 0 and 1000 then raise exception 'Revisa los filtros de rentabilidad';end if;
  if selected is null or jsonb_typeof(selected)<>'array' then raise exception 'Selecciona al menos una liga y mercado';end if;
  expected_count:=jsonb_array_length(selected);
  if expected_count<1 or expected_count>700 then raise exception 'Selecciona entre 1 y 700 combinaciones';end if;
  -- Re-evaluate the same base report server-side: no user-supplied profit or sample is trusted.
  report:=public.sc_backtest_prices(target,first_day,last_day,house,0);
  if snapshot is null or snapshot is distinct from report->>'league_snapshot' or signature is distinct from report->'league_scope'->>'signature' then
   raise exception 'Los datos del backtesting cambiaron. Ejecuta de nuevo la simulación.';
  end if;
  with asked as (
   select distinct lid,market from jsonb_to_recordset(selected) as a(lid int,market text)
  ), stats as (
   select (v->>1)::int lid,v->>2 market,count(distinct (v->>0)::int) n,count(*) signals,sum((v->>3)::numeric) net
   from jsonb_array_elements(report->'series') v group by 1,2
  ), valid as materialized (
   select s.* from stats s join asked a using(lid,market)
   where s.lid=any(b.leagues) and s.market=any(b.markets) and s.n>=min_sample and s.net>0 and 100*s.net>=min_yield*s.signals
  ), by_market as (
   select market,jsonb_agg(lid order by lid) lids from valid group by market
  )
  select (select count(*) from valid), (select jsonb_object_agg(market,lids) from by_market),
    (select jsonb_agg(jsonb_build_object('lid',lid,'market',market,'n',n,'signals',signals,'net',net*b.stake,'yield',round(100*net/signals,4)) order by market,lid) from valid)
  into matched_count,new_selection,evidence;
  if matched_count<>expected_count or new_selection is null then raise exception 'Alguna selección no cumple la muestra o el yield mínimo. Ejecuta de nuevo el backtesting.';end if;
 end if;
 -- Same locks as scanner/Telegram configuration. No change until explicitly confirmed.
 perform pg_advisory_xact_lock(712092);
 perform pg_advisory_xact_lock(712093);
 select * into b from public.sc_bots where id=target and owner=uid and deleted_at is null for update;
 if not found then raise insufficient_privilege;end if;
 current_status:=scanner.bt_scope_status(b);
 if expected_revision<>(current_status->>'revision')::bigint then raise exception 'La selección cambió. Actualiza el bot.';end if;
 if operation='apply' and (not (current_status->>'permitted')::boolean or signature is distinct from current_status->>'signature') then raise exception 'El bot cambió. Ejecuta de nuevo el backtesting.';end if;
 insert into scanner.bt_league_scope(bot,selection,source)
 values(target,new_selection,case when operation='apply' then jsonb_build_object('first_day',first_day,'last_day',last_day,'house',report->'house','min_sample',min_sample,'min_yield',min_yield,'snapshot',snapshot,'model',b.model,'pairs',evidence) end)
 on conflict(bot) do update set selection=excluded.selection,source=excluded.source,revision=scanner.bt_league_scope.revision+1,updated_at=clock_timestamp();
 if operation='apply' then
  update scanner.alerts a set state='expired' from public.sc_games g where a.bot=target and a.state='queued' and g.id=a.fid
  and not coalesce((new_selection->a.market) @> to_jsonb(array[g.lid]),false);
  get diagnostics paused_alerts=row_count;
 end if;
 return scanner.bt_scope_status(b)||jsonb_build_object('expired_unsent',paused_alerts);
end $$;
revoke all on function public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,int,numeric) from public,anon;
grant execute on function public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,int,numeric) to authenticated;
