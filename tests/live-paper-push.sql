do $$
declare
  p scanner.live_paper_picks;
  x jsonb;
begin
  -- Verify original price precision (>2 decimals) is preserved without rounding, along with model label and expiry timestamps.
  p := jsonb_populate_record(
    null::scanner.live_paper_picks,
    '{"fid":123,"lid":39,"period":"HT","model":"dixon_robinson_minute_v1","kick":"2026-12-20T15:00:00Z","home_name":"Local","away_name":"Visitante","hg":1,"ag":0,"minute":35,"line":1.5,"price":2.456,"probability":0.45,"ev":0.1025,"provider_at":"2026-12-20T15:35:00Z","captured_at":"2026-12-20T15:35:05Z","recorded_at":"2026-12-20T15:35:06Z"}'
  );
  x := scanner.live_paper_push_payload(p);
  if x->>'title' <> '⚽ OMG HT · Dixon–Robinson · Simulación'
     or x->>'fid' <> '123'
     or x->>'lid' <> '39'
     or x->>'day' <> '2026-12-20'
     or x->>'body' not like '%Over 1.5 HT%Cuota 2.456%Prob. 45.0%EV 10.3%Cuota capturada %Vence %' then
    raise exception 'Unexpected default payload: %', x;
  end if;
  if (x ? 'uid') or (x ? 'device') then
    raise exception 'private data exposed';
  end if;

  -- Verify pilot model labels (Cox and Consensus Live) and two-decimal price formatting.
  p.model := 'cox_live_pilot_v1';
  p.price := 2.45;
  x := scanner.live_paper_push_payload(p);
  if x->>'title' <> '⚽ OMG HT · Cox (piloto) · Simulación'
     or x->>'body' not like '%Cuota 2.45%' then
    raise exception 'Unexpected Cox payload: %', x;
  end if;

  p.model := 'consensus_live_pilot_v1';
  x := scanner.live_paper_push_payload(p);
  if x->>'title' <> '⚽ OMG HT · Consensus Live (piloto) · Simulación' then
    raise exception 'Unexpected Consensus payload: %', x;
  end if;
end $$;
select 'notification payload verified (latest precision, model labels, timestamps, privacy)' result;
