-- Retain failed challengers and permit a DIFFERENT configuration in a later cohort only.
alter table scanner.copilot_v2_candidates add column retired_at timestamptz;
alter table scanner.copilot_v2_candidates drop constraint copilot_v2_candidates_bot_base_signature_lid_selection_key;
alter table scanner.copilot_v2_candidates add constraint copilot_v2_candidate_memory_unique unique(bot,base_signature,lid,selection,candidate_signature);
create unique index copilot_v2_one_current_candidate on scanner.copilot_v2_candidates(bot,base_signature,lid,selection) where retired_at is null;
create or replace function scanner.copilot_v2_register(b public.sc_bots,p_first date,p_last date)
returns integer language plpgsql set search_path='' as $$
declare sig text:=scanner.copilot_strategy_signature(to_jsonb(b)); n integer;
begin
 if b.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid or b.deleted_at is not null then raise insufficient_privilege;end if;
 if exists(select 1 from scanner.copilot_v2_variants(b) v where not exists(
 select 1 from scanner.copilot_v2_trials t where t.bot=b.id and t.base_signature=sig and t.variant=v.variant and t.first_day=p_first and t.last_day=p_last and t.status='ready')) then return 0;end if;
 with exploded as (
 select t.*,g.*,to_jsonb(g) metrics
 from scanner.copilot_v2_trials t cross join lateral jsonb_to_recordset(t.groups) g(lid integer,selection text,train_n integer,test_n integer,train_yield numeric,test_yield numeric,train_lower numeric,test_lower numeric)
 where t.bot=b.id and t.base_signature=sig and t.first_day=p_first and t.last_day=p_last and t.status='ready'
 ), winners as (
 select distinct on(lid,selection) * from exploded e
 where e.variant<>'baseline' and e.candidate_signature<>sig and e.train_n>=30 and e.train_yield>=3
 and not exists(select 1 from scanner.copilot_v2_candidates c where c.bot=b.id and c.base_signature=sig and c.lid=e.lid and c.selection=e.selection and c.candidate_signature=e.candidate_signature)
 and not exists(select 1 from scanner.copilot_v2_candidates c where c.bot=b.id and c.base_signature=sig and c.lid=e.lid and c.selection=e.selection and c.retired_at is null and (c.stage<>'deteriorated' or c.last_day>=p_last))
 order by lid,selection,train_lower desc nulls last,train_n desc,variant
 ), retired as (
 update scanner.copilot_v2_candidates c set retired_at=clock_timestamp() from winners w
 where c.bot=b.id and c.base_signature=sig and c.lid=w.lid and c.selection=w.selection and c.retired_at is null and c.stage='deteriorated' and c.last_day<p_last
 returning c.id,c.lid,c.selection
 ), inserted as (
 insert into scanner.copilot_v2_candidates(bot,base_signature,candidate_signature,lid,selection,variant,candidate_config,baseline_config,first_day,last_day,training,baseline_training)
 select b.id,sig,w.candidate_signature,w.lid,w.selection,w.variant,w.config,to_jsonb(b),p_first,p_last,w.metrics,base.metrics
 from winners w left join exploded base on base.variant='baseline' and base.lid=w.lid and base.selection=w.selection
 where not exists(select 1 from scanner.copilot_v2_candidates c where c.bot=b.id and c.base_signature=sig and c.lid=w.lid and c.selection=w.selection and c.retired_at is null)
 or exists(select 1 from retired r where r.lid=w.lid and r.selection=w.selection)
 on conflict do nothing returning id,training
 )
 insert into scanner.copilot_v2_stage_log(candidate_id,stage,metrics) select id,'experimental',training from inserted;
 get diagnostics n=row_count;return n;
end $$;


create or replace function scanner.run_copilot_v2_forward()
returns void language plpgsql set search_path='' as $$
declare c scanner.copilot_v2_candidates%rowtype; cfg public.sc_bots%rowtype; side_name text; v_start timestamptz; v_end timestamptz:=now();m jsonb;next_stage text;
begin
 if not pg_try_advisory_xact_lock(714199) then return;end if;
 select cc.* into c from scanner.copilot_v2_candidates cc join public.sc_bots b on b.id=cc.bot
 where b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b.deleted_at is null
 and cc.base_signature=scanner.copilot_strategy_signature(to_jsonb(b)) and cc.retired_at is null and cc.frozen_at<v_end
 order by cc.last_checked_at nulls first,cc.id limit 1;
 if not found then return;end if;
 -- Bounded recovery window; never invent unavailable historical quotes. Previously recorded rows are retained.
 v_start:=greatest(c.frozen_at,v_end-interval '14 days');
 begin
  foreach side_name in array array['challenger','champion'] loop
   cfg:=jsonb_populate_record(null::public.sc_bots,case when side_name='challenger' then c.candidate_config else c.baseline_config end);
   insert into scanner.copilot_v2_paper(candidate_id,side,fid,kick,observed_at,seen_at,known_at,price,profit,hg,ag)
   select c.id,side_name,r.out_fid,r.out_kick,r.out_observed,r.out_seen,r.out_known,r.out_price,r.out_profit,r.out_hg,r.out_ag
   from scanner.copilot_v2_rows(cfg,v_start,v_end,c.frozen_at,c.lid,c.selection) r
   on conflict(candidate_id,side,fid,kick) do nothing;
  end loop;
  m:=scanner.copilot_v2_forward_metrics(c.id);next_stage:=scanner.copilot_v2_stage(m);
  update scanner.copilot_v2_candidates set last_checked_at=clock_timestamp(),check_error=null,stage=next_stage where id=c.id;
  if next_stage<>c.stage then insert into scanner.copilot_v2_stage_log(candidate_id,stage,metrics) values(c.id,next_stage,m);end if;
 exception when others then
  update scanner.copilot_v2_candidates set last_checked_at=clock_timestamp(),check_error=case when sqlerrm like 'Histórico en Cloudflare pendiente%' then 'archive_required' else 'failed' end where id=c.id;
  raise warning 'Copilot V2 prospective evaluation skipped: %',sqlstate;
 end;
end $$;


create or replace function public.sc_copilot_v2()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=scanner.verified_account();out jsonb;
begin
 if uid is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege;end if;
 with bots as (
 select b.*,scanner.copilot_strategy_signature(to_jsonb(b)) sig from public.sc_bots b where b.owner=uid and b.deleted_at is null
 ), plans as (
 select b.id bot,b.sig,v.variant from public.sc_bots b0 join bots b on b.id=b0.id cross join lateral scanner.copilot_v2_variants(b0) v
 ), current_trials as materialized (
 select t.*,b.name,b.model base_model,(t.config->>'model') model
 from scanner.copilot_v2_trials t join bots b on b.id=t.bot and b.sig=t.base_signature
 ), latest_period as (
 select max(last_day) last_day from current_trials
 ), weekly as (
 select t.* from current_trials t join latest_period p using(last_day)
 ), exploded as (
 select t.bot,t.name,t.base_model,t.model,t.variant,t.first_day,t.last_day,t.checked_at,g.*
 from weekly t cross join lateral jsonb_to_recordset(t.groups) g(lid integer,selection text,train_n integer,test_n integer,train_yield numeric,test_yield numeric,train_lower numeric,test_lower numeric)
 where t.status='ready'
 ), challengers as (
 select e.*,count(*) over(partition by bot,lid,selection,first_day,last_day) alternatives,
 row_number() over(partition by bot,lid,selection,first_day,last_day order by (train_n>=30 and train_yield>=3) desc,
 case when train_n>=30 and train_yield>=3 then train_lower end desc nulls last,train_n desc,variant) rnk
 from exploded e where variant<>'baseline'
 ), comparisons as (
 select x.bot,x.name,x.base_model,x.model,x.variant,x.lid,x.selection,x.first_day,x.last_day,x.alternatives,
 x.train_n,x.train_yield,x.train_lower,x.test_n,x.test_yield,x.test_lower,
 base.train_n base_train_n,base.train_yield base_train_yield,base.test_n base_test_n,base.test_yield base_test_yield,
 coalesce(l.name,x.lid::text) league
 from challengers x join exploded base on base.bot=x.bot and base.variant='baseline' and base.lid=x.lid and base.selection=x.selection and base.first_day=x.first_day and base.last_day=x.last_day
 left join public.sc_leagues l on l.id=x.lid where x.rnk=1
 order by (x.train_n>=30 and x.train_yield>=3) desc,x.train_n desc,x.name,x.lid,x.selection limit 150
 ), registered as (
 select c.id,c.variant,c.bot,c.lid,c.selection,c.frozen_at,c.last_checked_at,c.check_error,c.stage,c.training,c.baseline_training,
 c.candidate_config->>'model' model,c.baseline_config->>'model' champion_model,
 jsonb_build_object('pmin',c.candidate_config->'pmin','pmax',c.candidate_config->'pmax','emin',c.candidate_config->'emin','emax',c.candidate_config->'emax','omin',c.candidate_config->'omin','omax',c.candidate_config->'omax','scan_mode',c.candidate_config->'scan_mode','scan_hours',c.candidate_config->'scan_hours','frequency_rules',c.candidate_config->'frequency_rules') rules,
 coalesce(l.name,c.lid::text) league,b.name,scanner.copilot_v2_forward_metrics(c.id) forward
 from scanner.copilot_v2_candidates c join bots b on b.id=c.bot and b.sig=c.base_signature
 left join public.sc_leagues l on l.id=c.lid where c.retired_at is null order by c.frozen_at desc limit 150
 ), trials_memory as (
 select t.variant,t.model,t.name,t.first_day,t.last_day,t.checked_at,t.status,jsonb_array_length(t.groups) group_count,
 (select count(*) from jsonb_array_elements(t.groups) g where (g->>'train_n')::int>=30 and (g->>'train_yield')::numeric>=3) experimental,
 (select count(*) from jsonb_array_elements(t.groups) g where (g->>'train_n')::int>=30 and (g->>'train_yield')::numeric<3) below_threshold
 from current_trials t order by t.checked_at desc limit 30
 ), memory_stats as (
 select count(*) trials,count(*) filter(where status='ready') completed,count(*) filter(where status='archive_required') archive_required,count(*) filter(where status='failed') failed,
 coalesce(sum(jsonb_array_length(groups)) filter(where status='ready'),0) groups
 from scanner.copilot_v2_trials
 ), lifecycle as (
 select c.stage,count(*) n from scanner.copilot_v2_candidates c join bots b on b.id=c.bot and b.sig=c.base_signature where c.retired_at is null group by c.stage
 )
 select jsonb_build_object(
 'mode','observation','asof',clock_timestamp(),
 'planned',(select count(*) from plans),'trials_this_cohort',(select count(*) from weekly),'ready_this_cohort',(select count(*) from weekly where status='ready'),
 'period',(select jsonb_build_object('first_day',min(first_day),'last_day',max(last_day),'last_checked_at',max(checked_at)) from weekly),
 'memory',(select to_jsonb(m) from memory_stats m),
 'trial_history',(select coalesce(jsonb_agg(to_jsonb(t) order by t.checked_at desc),'[]'::jsonb) from trials_memory t),
 'comparisons',(select coalesce(jsonb_agg(to_jsonb(c) order by c.train_n desc),'[]'::jsonb) from comparisons c),
 'candidates',(select coalesce(jsonb_agg(to_jsonb(c) order by c.frozen_at desc),'[]'::jsonb) from registered c),
 'lifecycle',(select coalesce(jsonb_object_agg(stage,n),'{}'::jsonb) from lifecycle),
 'historical_registrations',(select count(*) from scanner.copilot_v2_candidates),
 'historical_transitions',(select count(*) from scanner.copilot_v2_stage_log),'retired_candidates',(select count(*) from scanner.copilot_v2_candidates where retired_at is not null),
 'health',(select coalesce(jsonb_agg(to_jsonb(h) order by h.modality,h.score desc nulls last,h.signals desc),'[]'::jsonb) from scanner.copilot_v2_health h)
 ) into out;return out;
end $$;

