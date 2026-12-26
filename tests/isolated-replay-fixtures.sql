-- Synthetic-only managed-schema stubs for isolated PostgreSQL 17 replay diagnosis (Issue #21 / T1).
-- IMPORTANT: These stubs are ONLY for diagnosing migration dependencies in an ephemeral container.
-- They are NOT evidence of functional parity with managed Supabase Auth, Vault, pg_net, or pg_cron.
-- Never run against production, staging, SSH tunnels, or persistent local databases.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema if not exists auth;
create schema if not exists vault;
create schema if not exists net;
create schema if not exists cron;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end $$;

create table if not exists auth.users (
  id uuid primary key default gen_random_uuid(),
  email text,
  email_confirmed_at timestamptz,
  deleted_at timestamptz,
  is_anonymous boolean not null default false,
  raw_app_meta_data jsonb default '{}'::jsonb
);
create or replace function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
create or replace function auth.role() returns text language sql stable as $$ select 'anon'::text $$;
create or replace function auth.jwt() returns jsonb language sql stable as $$ select '{}'::jsonb $$;

create table if not exists vault.secrets (
  id uuid default gen_random_uuid(),
  name text primary key,
  secret text
);
create table if not exists vault.decrypted_secrets (
  id uuid default gen_random_uuid(),
  name text primary key,
  decrypted_secret text
);
create or replace function vault.create_secret(
  p_secret text,
  p_name text default null,
  p_description text default null
) returns uuid language plpgsql as $$
declare i uuid := gen_random_uuid();
begin
  insert into vault.decrypted_secrets(id, name, decrypted_secret)
  values (i, coalesce(p_name, i::text), p_secret)
  on conflict (name) do update set decrypted_secret = excluded.decrypted_secret;
  return i;
end $$;

create or replace function net.http_post(
  url text,
  headers jsonb default '{}'::jsonb,
  body text default '{}',
  timeout_milliseconds int default 5000
) returns bigint language sql as $$ select 0::bigint $$;
create or replace function net.http_post(
  url text,
  body jsonb default '{}'::jsonb,
  params jsonb default '{}'::jsonb,
  headers jsonb default '{}'::jsonb,
  timeout_milliseconds int default 5000
) returns bigint language sql as $$ select 0::bigint $$;

create or replace function cron.schedule(job_name text, schedule text, command text) returns bigint language sql as $$ select 0::bigint $$;
create or replace function cron.schedule(schedule text, command text) returns bigint language sql as $$ select 0::bigint $$;
create or replace function cron.unschedule(job_name text) returns boolean language sql as $$ select true $$;
create or replace function cron.unschedule(job_id bigint) returns boolean language sql as $$ select true $$;
create table if not exists cron.job (
  jobid bigint primary key,
  jobname text,
  schedule text,
  command text,
  active boolean default true
);
create table if not exists cron.job_run_details (
  runid bigint primary key,
  jobid bigint,
  status text,
  start_time timestamptz,
  end_time timestamptz,
  return_message text
);
