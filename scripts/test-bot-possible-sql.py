#!/usr/bin/env python3
"""Run the new RPC verbatim in a fresh disposable localhost CI database."""
import os
from pathlib import Path
import runpy
import subprocess
import sys
import urllib.parse
import uuid

root=Path(__file__).resolve().parent.parent
guard=runpy.run_path(str(root/'scripts/run-sql-ci.py'))
dsn=os.environ.get('TEST_DATABASE_URL','')
guard['validate_ephemeral_target'](dsn,dict(os.environ))
parts=urllib.parse.urlparse(dsn)
env={k:v for k,v in os.environ.items() if k not in guard['BLOCKED_PG_ENV']}
env['PGOPTIONS']='-c plpgsql.check_asserts=on'
db='ci_possible_'+uuid.uuid4().hex[:10]
test_dsn=urllib.parse.urlunparse(parts._replace(path='/'+db))
def run(url,sql):
    subprocess.run(['psql','-X',url,'-v','ON_ERROR_STOP=1','-q','-f','-'],input=sql,text=True,check=True,env=env)
run(dsn,'create database '+db+';')
try:
    suite=(root/'tests/bot-possible.sql').read_text()
    migration=(root/'supabase/migrations/20261228014500_bot_possible_signals.sql').read_text()
    assert suite.count('__MIGRATION__')==1
    proposal=(root/'docs/proposals/ev-possibles-today.sql').read_text()
    rollback=(root/'docs/proposals/ev-possibles-today-rollback.sql').read_text()
    band_today=(root/'docs/proposals/band-possibles-today.sql').read_text()
    band_today_rollback=(root/'docs/proposals/band-possibles-today-rollback.sql').read_text()
    # The synthetic suite already opens a transaction; keep all fixtures atomic.
    def inside_transaction(sql):
        assert sql.count('\nbegin;\n')==1 and sql.endswith('commit;\n')
        return sql.replace('\nbegin;\n','\n',1).removesuffix('commit;\n')
    assert suite.count('__EV_TODAY__')==1 and suite.count('__EV_TODAY_ROLLBACK__')==1
    import re
    base_bands=(root/'docs/proposals/bot-bands.sql').read_text()
    parity=(root/'docs/proposals/bot-bands-ev-parity.sql').read_text()
    key=re.search(r'create function scanner\.band_key\([\s\S]*?\$\$;',base_bands).group()
    gate=re.search(r'create or replace function scanner\.band_range_silent\([\s\S]*?\$\$;',parity).group()
    preview=(root/'docs/proposals/possibles-dynamic-filters.sql').read_text()
    preview_rollback=(root/'docs/proposals/possibles-dynamic-filters-rollback.sql').read_text()
    for marker in ('__BAND_KEY__','__BAND_GATE__','__BAND_PREVIEW__','__BAND_PREVIEW_ROLLBACK__','__BAND_TODAY__','__BAND_TODAY_ROLLBACK__'):
        assert suite.count(marker)==1
    run(test_dsn,suite.replace('__MIGRATION__',migration)
        .replace('__EV_TODAY__',inside_transaction(proposal))
        .replace('__EV_TODAY_ROLLBACK__',inside_transaction(rollback))
        .replace('__BAND_TODAY__',inside_transaction(band_today))
        .replace('__BAND_TODAY_ROLLBACK__',inside_transaction(band_today_rollback))
        .replace('__BAND_KEY__',key).replace('__BAND_GATE__',gate)
        .replace('__BAND_PREVIEW__',inside_transaction(preview))
        .replace('__BAND_PREVIEW_ROLLBACK__',inside_transaction(preview_rollback)))
    print('PASS: actual bot preview RPC in disposable PostgreSQL; rules, dates, ownership, permissions, deduplication.')
finally:
    run(dsn,'drop database '+db+' with (force);')
