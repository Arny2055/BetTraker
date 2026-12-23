create or replace function scanner.copilot_supervisor_assess()
returns trigger language plpgsql security definer set search_path='' as $$
declare p public.sc_picks%rowtype; live scanner.live_paper_picks%rowtype; sig text; a numeric[]; h jsonb; issue text; original text:=new.decision;
begin
 if new.owner is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then return new;end if;
 if new.modality='prematch' then
  select * into p from public.sc_picks where bot::text=new.bot_key and fid=new.fid and market=new.selection and entry_kick=new.kick
    and rules->>'model'=new.model order by created desc limit 1;
  if not found then return new;end if;
  sig:=scanner.copilot_strategy_signature(p.rules);
  select array_agg(profit order by signal_at desc,fid desc) into a from (
   select profit,signal_at,fid from scanner.copilot_supervisor_evidence
   where bot_key=new.bot_key and lid=new.lid and selection=new.selection and model=new.model and signature=sig
    and known_at<new.signal_at and signal_at<new.signal_at and fid<>new.fid
   order by signal_at desc,fid desc limit 100) x;
  if p.price is null or p.price<=1 or p.prob is null or p.prob<0 or p.prob>1 then issue:='invalid_quote';
  elsif p.seen is null or p.seen>new.signal_at+interval '5 seconds' or p.seen<new.signal_at-interval '6 hours' then issue:='stale_quote';end if;
 elsif new.modality='live' then
  select * into live from scanner.live_paper_picks lp where 'omg:'||lp.period||':'||lp.model=new.bot_key and lp.fid=new.fid and lp.kick=new.kick and lp.model=new.model;
  if not found then return new;end if;
  sig:=scanner.copilot_live_signature(live.period,live.model,live.min_ev,live.minute_min_at,live.minute_max_at,live.price_min_at,live.price_max_at,live.min_probability_at);
  select array_agg(profit order by signal_at desc,fid desc) into a from (
   select profit,signal_at,fid from scanner.copilot_supervisor_live_evidence
   where bot_key=new.bot_key and lid=new.lid and selection=new.selection and model=new.model and signature=sig
    and known_at<new.signal_at and signal_at<new.signal_at and fid<>new.fid
   order by signal_at desc,fid desc limit 100) x;
  if live.price is null or live.price<=1 or live.probability is null or live.probability<0 or live.probability>1 then issue:='invalid_quote';
  elsif live.provider_at is null or live.provider_at>new.signal_at+interval '5 seconds' or live.provider_at<new.signal_at-interval '90 seconds' then issue:='stale_quote';end if;
 else return new;end if;
 h:=scanner.copilot_supervisor_health(a);
 new.supervisor:=jsonb_build_object('version',1,'original_decision',original,'health',h,'quality',coalesce(issue,'checked'));
 if original='candidate' then
  if issue is not null then new.decision:='watch';new.reason:=issue;
  elsif h->>'state'='deteriorated' then new.decision:='negative';new.reason:='operational_deterioration';end if;
 end if;
 return new;
exception when others then
 new.supervisor:=jsonb_build_object('version',1,'quality','assessment_unavailable','original_decision',original);
 -- If the new supervisor fails, preserve the original verdict; don't even interrupt pick generation.
 raise warning 'Copilot supervisor skipped: %',sqlstate;
 return new;
end $$;
