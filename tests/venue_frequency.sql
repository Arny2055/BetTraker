-- Run after the venue-frequency migration. No writes.
do $test$
declare good jsonb := '{"home_n":10,"away_n":8,"O":70,"U":30,"Y":60,"N":40}';
bad jsonb := '{"home_n":3,"away_n":8,"O":70,"U":30,"Y":60,"N":40}';
begin
 assert scanner.frequency_pass(jsonb_populate_record(null::public.sc_bots,'{}'),null), 'Legacy bots must pass';
 assert scanner.frequency_pass(jsonb_populate_record(null::public.sc_bots,'{"freq_over_min":70,"freq_yes_max":60}'),good), 'Inclusive boundaries';
 assert not scanner.frequency_pass(jsonb_populate_record(null::public.sc_bots,'{"freq_under_min":40}'),good), 'Under filter';
 assert not scanner.frequency_pass(jsonb_populate_record(null::public.sc_bots,'{"freq_no_min":40}'),bad), 'Four matches per venue';
 assert not scanner.frequency_pass(jsonb_populate_record(null::public.sc_bots,'{"freq_over_min":0}'),null), 'Missing data must not pass';
 assert not scanner.frequency_pass(jsonb_populate_record(null::public.sc_bots,'{"freq_yes_max":59.99}'),good), 'BTTS upper bound';
end $test$;
