create table public.betags_v25_user_telegram (
 user_id uuid primary key references auth.users(id) on delete cascade,
 chat_id bigint not null unique check(chat_id>0),
 verified_at timestamptz not null,
 enabled boolean not null default false,
 created_at timestamptz not null default now()
);
alter table public.betags_v25_user_telegram enable row level security;
revoke all on public.betags_v25_user_telegram from public, anon, authenticated;
grant select on public.betags_v25_user_telegram to authenticated;
grant select,insert,update,delete on public.betags_v25_user_telegram to service_role;
create policy v25_own_telegram_read on public.betags_v25_user_telegram for select to authenticated using ((select auth.uid())=user_id);
create table public.betags_v25_user_alert_outbox (
 id bigint generated always as identity primary key,
 user_id uuid not null references auth.users(id) on delete cascade,
 fixture_id bigint not null,
 kickoff timestamptz not null,
 market text not null check(market in ('1X2','OU25','BTTS')),
 selection text not null,
 bookmaker_id bigint not null,
 prediction_id bigint not null,
 snapshot_id bigint not null,
 payload jsonb not null check(jsonb_typeof(payload)='object'),
 state text not null default 'STAGED' check(state in ('STAGED','CLAIMED','SENT','FAILED','UNCERTAIN','CANCELLED')),
 chat_id bigint not null check(chat_id>0),
 message_id bigint,
 created_at timestamptz not null default now(),
 unique(user_id,fixture_id,kickoff,market,selection,bookmaker_id),
 check(state <> 'SENT' or message_id>0 and message_id is not null)
);
alter table public.betags_v25_user_alert_outbox enable row level security;
revoke all on public.betags_v25_user_alert_outbox from public,anon,authenticated;
grant select on public.betags_v25_user_alert_outbox to authenticated;
grant select,insert,update,delete on public.betags_v25_user_alert_outbox to service_role;
grant usage,select on sequence public.betags_v25_user_alert_outbox_id_seq to service_role;
create policy v25_own_alert_read on public.betags_v25_user_alert_outbox for select to authenticated using ((select auth.uid())=user_id);
create index betags_v25_outbox_state_created on public.betags_v25_user_alert_outbox(state,created_at);
create unique index betags_v25_outbox_message on public.betags_v25_user_alert_outbox(chat_id,message_id) where message_id is not null;
comment on table public.betags_v25_user_telegram is 'Verified private Telegram destinations. Only server may register verified links. Disabled by default. Legacy owner route unchanged.';
comment on table public.betags_v25_user_alert_outbox is 'Staging only: per-user deduplication and destination-specific message identity. No cron or dispatcher installed by this migration.';
