create policy consensus_owner_only on public.sc_consensus_weights as restrictive for select to anon, authenticated using ((select auth.uid())='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid);
alter table public.sc_bots add constraint sc_bots_consensus_owner check (model <> 'consensus_v1' or owner is not distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid or deleted_at is not null);
CREATE OR REPLACE FUNCTION public.sc_consensus_probs(geo jsonb, force_p jsonb, maher jsonb, dixon jsonb, cmp jsonb, weights jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE STRICT
 SET search_path TO ''
AS $function$
declare ps jsonb[]:=array[geo,force_p,maher,dixon,cmp]; a float8:=0;d float8:=0;o float8:=0;y float8:=0;w float8;p jsonb;
begin
 if current_user not in ('postgres','service_role','supabase_admin') and auth.uid() is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then return null;end if;
 for i in 1..5 loop
  p:=ps[i]; if not(p ?& array['1','X','2','O','U','Y','N']) then return null;end if;
  w:=(weights->'1X2'->'w'->>(i-1))::float8;
  a:=a+w*(p->>'1')::float8;d:=d+w*(p->>'X')::float8;
  o:=o+(weights->'OU'->'w'->>(i-1))::float8*(p->>'O')::float8;
  y:=y+(weights->'BTTS'->'w'->>(i-1))::float8*(p->>'Y')::float8;
 end loop;
 if a is null or d is null or o is null or y is null or least(a,d,o,y)<0 or greatest(a+d,o,y)>1.0000001 then return null;end if;
 a:=least(a,1);d:=least(d,1-a);o:=least(o,1);y:=least(y,1);
 return jsonb_build_object('1',a,'X',d,'2',1-a-d,'O',o,'U',1-o,'Y',y,'N',1-y);
end $function$
;
CREATE OR REPLACE FUNCTION public.sc_capacity()
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
SELECT jsonb_build_object('allow_consensus',coalesce(auth.uid()='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,false),'full',scanner.account_full(),'bot_limit',scanner.bot_cap(auth.uid()),
'allow_multi_selection',coalesce(auth.uid()='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,false))
$function$
;
notify pgrst,'reload schema';