do $$ declare p scanner.live_paper_picks; x jsonb; begin
p:=jsonb_populate_record(null::scanner.live_paper_picks,'{"fid":123,"lid":39,"period":"HT","kick":"2026-12-20T15:00:00Z","home_name":"Local","away_name":"Visitante","hg":1,"ag":0,"minute":35,"line":1.5,"price":2.45,"probability":0.45,"ev":0.1025}');
x:=scanner.live_paper_push_payload(p);
if x->>'title'<>'⚽ OMG HT · Señal experimental' or x->>'fid'<>'123' or x->>'lid'<>'39' or x->>'day'<>'2026-12-20' or x->>'body' not like '%Over 1.5 HT%Cuota 2.45%Prob. 45.0%EV 10.3%Simulación%' then raise exception 'Unexpected payload: %',x;end if;
if (x ? 'uid') or (x ? 'device') then raise exception 'private data exposed';end if;
end $$;select 'notification payload verified without storing or sending test signals' result;
