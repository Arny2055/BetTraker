-- #113. Replace only the two known predicates. Abort atomically on drift.
do $patch$
declare
  r record;
  ddl text;
begin
  for r in select * from (values
    ('scanner.poisson_window_fixture(integer,integer,integer,integer,timestamptz,integer,timestamptz)'::regprocedure,
     $src$if found and v_hn = p_win and v_an = p_win
     and f.maher_status = 'ready' and f.trained_at < p_kick and f.trained_at <= eff_cut then$src$,
     $dst$if found and f.maher_status = 'ready' and f.trained_at < p_kick and f.trained_at <= eff_cut then$dst$),
    ('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure,
     $src$case when b.poisson_window=0 then h.home_n>=scanner.model_min_samples(0) and h.away_n>=scanner.model_min_samples(0)
        else h.home_n=b.poisson_window and h.away_n=b.poisson_window end$src$,
     $dst$h.home_n>=scanner.model_min_samples(b.poisson_window) and h.away_n>=scanner.model_min_samples(b.poisson_window)$dst$)
  ) as guards(fn, before_sql, after_sql)
  loop
    ddl := pg_get_functiondef(r.fn);
    if cardinality(string_to_array(ddl, r.before_sql)) = 2 and strpos(ddl, r.after_sql) = 0 then
      execute replace(ddl, r.before_sql, r.after_sql);
    elsif strpos(ddl, r.before_sql) <> 0 or cardinality(string_to_array(ddl, r.after_sql)) <> 2 then
      raise exception 'Unexpected definition for %', r.fn;
    end if;
  end loop;
end
$patch$;
