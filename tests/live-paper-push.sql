create or replace function pg_temp.assert_push_payload(
  x jsonb,
  expected_title text,
  expected_body_pattern text,
  label text
) returns void language plpgsql as $$
begin
  if x is null or jsonb_typeof(x) is distinct from 'object' then
    raise exception '%: payload must be a non-null JSON object, got %', label, coalesce(x::text, 'NULL');
  end if;
  if (x ?& array['fid','lid','day','title','body']) is not true then
    raise exception '%: payload missing required keys: %', label, x;
  end if;
  if (x ? 'uid') is not false or (x ? 'device') is not false then
    raise exception '%: private data exposed: %', label, x;
  end if;
  if (x->>'fid') is distinct from '123'
     or (x->>'lid') is distinct from '39'
     or (x->>'day') is distinct from '2026-12-20'
     or (x->>'title') is distinct from expected_title
     or ((x->>'body') like expected_body_pattern) is not true then
    raise exception '%: unexpected payload values: %', label, x;
  end if;
end $$;

do $$
declare
  p scanner.live_paper_picks;
  x jsonb;
  bad_case jsonb;
  caught boolean;
begin
  -- Verify original price precision (>2 decimals) is preserved without rounding, along with model label and expiry timestamps.
  p := jsonb_populate_record(
    null::scanner.live_paper_picks,
    '{"fid":123,"lid":39,"period":"HT","model":"dixon_robinson_minute_v1","kick":"2026-12-20T15:00:00Z","home_name":"Local","away_name":"Visitante","hg":1,"ag":0,"minute":35,"line":1.5,"price":2.456,"probability":0.45,"ev":0.1025,"provider_at":"2026-12-20T15:35:00Z","captured_at":"2026-12-20T15:35:05Z","recorded_at":"2026-12-20T15:35:06Z"}'
  );
  x := scanner.live_paper_push_payload(p);
  perform pg_temp.assert_push_payload(
    x,
    '⚽ OMG HT · Dixon–Robinson · Simulación',
    '%Over 1.5 HT%Cuota 2.456%Prob. 45.0%EV 10.3%Cuota capturada %Vence %',
    'dixon_robinson_minute_v1'
  );

  -- Verify pilot model labels (Cox and Consensus Live) with full null-safe payload checks.
  p.model := 'cox_live_pilot_v1';
  p.price := 2.45;
  x := scanner.live_paper_push_payload(p);
  perform pg_temp.assert_push_payload(
    x,
    '⚽ OMG HT · Cox (piloto) · Simulación',
    '%Over 1.5 HT%Cuota 2.45%Prob. 45.0%EV 10.3%Cuota capturada %Vence %',
    'cox_live_pilot_v1'
  );

  p.model := 'consensus_live_pilot_v1';
  x := scanner.live_paper_push_payload(p);
  perform pg_temp.assert_push_payload(
    x,
    '⚽ OMG HT · Consensus Live (piloto) · Simulación',
    '%Over 1.5 HT%Cuota 2.45%Prob. 45.0%EV 10.3%Cuota capturada %Vence %',
    'consensus_live_pilot_v1'
  );

  -- Negative synthetic self-check: missing keys, NULL payload, empty object, JSON nulls, and private keys MUST fail.
  foreach bad_case in array array[
    null::jsonb,
    '{}'::jsonb,
    '{"fid":123,"lid":39,"day":"2026-12-20","title":"⚽ OMG HT · Dixon–Robinson · Simulación"}'::jsonb,
    '{"fid":123,"lid":39,"day":"2026-12-20","title":"⚽ OMG HT · Dixon–Robinson · Simulación","body":null}'::jsonb,
    '{"fid":123,"lid":39,"day":"2026-12-20","title":null,"body":"Over 1.5 HT Cuota 2.456 Prob. 45.0 EV 10.3 Cuota capturada 09:35:00 Vence 09:36:00"}'::jsonb,
    '{"fid":123,"lid":39,"day":"2026-12-20","title":"⚽ OMG HT · Dixon–Robinson · Simulación","body":"Over 1.5 HT Cuota 2.456 Prob. 45.0 EV 10.3 Cuota capturada 09:35:00 Vence 09:36:00","uid":"leak"}'::jsonb
  ] loop
    caught := false;
    begin
      perform pg_temp.assert_push_payload(
        bad_case,
        '⚽ OMG HT · Dixon–Robinson · Simulación',
        '%Over 1.5 HT%Cuota 2.456%Prob. 45.0%EV 10.3%Cuota capturada %Vence %',
        'negative_check'
      );
    exception when raise_exception then
      caught := true;
    end;
    if not caught then
      raise exception 'Negative self-check FAILED to reject bad payload: %', coalesce(bad_case::text, 'NULL');
    end if;
  end loop;
end $$;
select 'notification payload verified (null-safe checks, 3 models, negative self-check, precision, privacy)' result;
