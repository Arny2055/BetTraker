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
    # The synthetic suite already opens a transaction; keep all fixtures atomic.
    def inside_transaction(sql):
        assert sql.count('\nbegin;\n')==1 and sql.endswith('commit;\n')
        return sql.replace('\nbegin;\n','\n',1).removesuffix('commit;\n')
    assert suite.count('__EV_TODAY__')==1 and suite.count('__EV_TODAY_ROLLBACK__')==1
    run(test_dsn,suite.replace('__MIGRATION__',migration).replace('__EV_TODAY__',inside_transaction(proposal)).replace('__EV_TODAY_ROLLBACK__',inside_transaction(rollback)))
    print('PASS: actual bot preview RPC in disposable PostgreSQL; rules, dates, ownership, permissions, deduplication.')
finally:
    run(dsn,'drop database '+db+' with (force);')
