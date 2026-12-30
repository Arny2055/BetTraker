#!/usr/bin/env python3
"""Run the EV model Profit RPC verbatim in a fresh disposable localhost CI database."""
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
db='ci_ev_profit_'+uuid.uuid4().hex[:10]
test_dsn=urllib.parse.urlunparse(parts._replace(path='/'+db))
def run(url,sql):
    subprocess.run(['psql','-X',url,'-v','ON_ERROR_STOP=1','-q','-f','-'],input=sql,text=True,check=True,env=env)
run(dsn,'create database '+db+';')
try:
    suite=(root/'tests/ev-profit-by-model.sql').read_text()
    proposal=(root/'docs/proposals/ev-profit-by-model.sql').read_text()
    rollback=(root/'docs/proposals/ev-profit-by-model-rollback.sql').read_text()
    ack=(root/'docs/proposals/ev-profit-by-model-ack.sql').read_text()
    ack_rollback=(root/'docs/proposals/ev-profit-by-model-ack-rollback.sql').read_text()
    def inside_transaction(sql):
        assert sql.count('\nbegin;\n')==1 and sql.endswith('commit;\n')
        return sql.replace('\nbegin;\n','\n',1).removesuffix('commit;\n')
    assert suite.count('__EV_MODEL_PROFIT__')==1 and suite.count('__EV_MODEL_PROFIT_ROLLBACK__')==1
    assert suite.count('__EV_MODEL_PROFIT_ACK__')==2 and suite.count('__EV_MODEL_PROFIT_ACK_ROLLBACK__')==1
    run(test_dsn,suite.replace('__EV_MODEL_PROFIT__',inside_transaction(proposal)).replace('__EV_MODEL_PROFIT_ROLLBACK__',inside_transaction(rollback)).replace('__EV_MODEL_PROFIT_ACK__',inside_transaction(ack)).replace('__EV_MODEL_PROFIT_ACK_ROLLBACK__',inside_transaction(ack_rollback)))
    print('PASS: EV Profit aggregated by recorded model, real matching delivery and positive Telegram acknowledgement, active account bots and markets, ACL, rollback.')
    combination_suite=(root/'tests/filter-combination-profit.sql').read_text()
    combination=(root/'docs/proposals/filter-combination-profit.sql').read_text()
    combination_rollback=(root/'docs/proposals/filter-combination-profit-rollback.sql').read_text()
    assert combination_suite.count('__FILTER_COMBINATION_PROFIT__')==1 and combination_suite.count('__FILTER_COMBINATION_PROFIT_ROLLBACK__')==1
    run(test_dsn,combination_suite.replace('__FILTER_COMBINATION_PROFIT__',inside_transaction(combination)).replace('__FILTER_COMBINATION_PROFIT_ROLLBACK__',inside_transaction(combination_rollback)))
    print('PASS: recorded filter combinations, matched deliveries, classification coverage, deduplication, permissions and rollback.')
finally:
    run(dsn,'drop database '+db+' with (force);')
