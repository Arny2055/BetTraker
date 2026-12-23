-- New bots always start paused. Activation remains an explicit UPDATE and all existing rows are unchanged.
alter table public.sc_bots alter column active set default false;
create function scanner.pause_new_bot()
returns trigger language plpgsql set search_path='' as $$
begin
 new.active:=false;
 return new;
end $$;
revoke all on function scanner.pause_new_bot() from public,anon,authenticated;
create trigger aa_pause_new_bot before insert on public.sc_bots
 for each row execute function scanner.pause_new_bot();
