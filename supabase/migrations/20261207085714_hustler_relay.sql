-- Hustler remote MCP relay: a per-user queue between the AI-facing Edge Function and the user's Hustler.
-- Does not touch Hustler's public tables or the montaj schemas. Re-runnable.
--
-- Security model:
--   * hustler_relay.*          tables: RLS on, no policies, no table grants to anon/authenticated.
--                              Functions: SECURITY DEFINER, set search_path = '', explicit auth checks inside.
--                              The schema is not exposed through PostgREST.
--   * public.hustler_relay_*   thin SECURITY INVOKER wrappers (the only API); EXECUTE revoked from public/anon.
--   * "App session" = Hustler's own session: (auth.jwt() ->> 'client_id') is null. OAuth (AI) tokens carry
--     client_id and may only use state/submit/result; register/disable/heartbeat/take/finish raise APP_ONLY.
-- Limits: request/response/catalog JSON <= 1 048 576 bytes; <= 60 submits per user per rolling 60 s;
-- online = enabled and last_seen within 90 s; not-done calls older than 150 s are expired; calls older
-- than 1 hour are deleted by hustler_relay.cleanup() (pg_cron, every 10 minutes, when pg_cron is installed).

create schema if not exists hustler_relay;
revoke all on schema hustler_relay from public, anon;
grant usage on schema hustler_relay to authenticated;

-- ---------------------------------------------------------------- tables

create table if not exists hustler_relay.devices (
  user_id     uuid primary key references auth.users (id) on delete cascade,
  device_id   text not null,
  device_name text not null,
  enabled     boolean not null default false,
  last_seen   timestamptz,
  tools       jsonb,
  tools_at    timestamptz
);

create table if not exists hustler_relay.calls (
  id         bigint generated always as identity primary key,
  user_id    uuid not null,
  device_id  text not null,
  request    jsonb not null,
  response   jsonb,
  status     text not null default 'pending' check (status in ('pending', 'taken', 'done', 'expired')),
  created_at timestamptz default now(),
  taken_at   timestamptz,
  done_at    timestamptz
);
create index if not exists calls_user_created_idx on hustler_relay.calls (user_id, created_at);
create index if not exists calls_user_status_idx on hustler_relay.calls (user_id, status, created_at)
  where status in ('pending', 'taken');
create index if not exists calls_created_idx on hustler_relay.calls (created_at);

create table if not exists hustler_relay.denied_tools (
  name text primary key
);
insert into hustler_relay.denied_tools (name) values ('swible_run_extendscript') on conflict (name) do nothing;

alter table hustler_relay.devices enable row level security;
alter table hustler_relay.calls enable row level security;
alter table hustler_relay.denied_tools enable row level security;
revoke all on all tables in schema hustler_relay from public, anon, authenticated;
revoke all on all sequences in schema hustler_relay from public, anon, authenticated;

-- ---------------------------------------------------------------- internal helpers

-- Any signed-in user (app session or OAuth token).
create or replace function hustler_relay.uid() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare u uuid := (select auth.uid());
begin
  if u is null then raise exception 'AUTH_REQUIRED' using errcode = 'P0001'; end if;
  return u;
end $$;

-- Hustler's own session only: OAuth (AI) tokens carry client_id.
create or replace function hustler_relay.app_uid() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare u uuid := hustler_relay.uid();
begin
  if ((select auth.jwt()) ->> 'client_id') is not null then
    raise exception 'APP_ONLY' using errcode = 'P0001';
  end if;
  return u;
end $$;

create or replace function hustler_relay.check_device_id(p_device_id text) returns void
language plpgsql immutable security definer set search_path = '' as $$
begin
  if p_device_id is null or length(btrim(p_device_id)) = 0 or length(p_device_id) > 200 then
    raise exception 'INVALID' using errcode = 'P0001';
  end if;
end $$;

create or replace function hustler_relay.check_size(p_json jsonb) returns void
language plpgsql immutable security definer set search_path = '' as $$
begin
  if octet_length(p_json::text) > 1048576 then raise exception 'TOO_LARGE' using errcode = 'P0001'; end if;
end $$;

-- ---------------------------------------------------------------- app-only (Hustler)

-- Enables the relay on this computer. The last registered computer wins (takes over from another one).
create or replace function hustler_relay.register(p_device_id text, p_device_name text) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid := hustler_relay.app_uid(); v_name text := btrim(p_device_name);
begin
  perform hustler_relay.check_device_id(p_device_id);
  if v_name is null or length(v_name) not between 1 and 80 then
    raise exception 'INVALID' using errcode = 'P0001';
  end if;
  insert into hustler_relay.devices as d (user_id, device_id, device_name, enabled, last_seen)
  values (u, p_device_id, v_name, true, now())
  on conflict (user_id) do update
    set device_id   = excluded.device_id,
        device_name = excluded.device_name,
        enabled     = true,
        last_seen   = excluded.last_seen,
        -- another computer's catalog does not describe this one
        tools       = case when d.device_id = excluded.device_id then d.tools end,
        tools_at    = case when d.device_id = excluded.device_id then d.tools_at end;
end $$;

create or replace function hustler_relay.disable(p_device_id text) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid := hustler_relay.app_uid();
begin
  update hustler_relay.devices set enabled = false where user_id = u and device_id = p_device_id;
end $$;

-- false: another computer took over, or the relay was disabled. p_tools is stored only when it is a JSON array.
create or replace function hustler_relay.heartbeat(p_device_id text, p_tools jsonb default null) returns boolean
language plpgsql security definer set search_path = '' as $$
declare u uuid := hustler_relay.app_uid(); v_array boolean := jsonb_typeof(p_tools) = 'array';
begin
  if v_array then perform hustler_relay.check_size(p_tools); end if;
  update hustler_relay.devices d
     set last_seen = now(),
         tools     = case when v_array then p_tools else d.tools end,
         tools_at  = case when v_array then now() else d.tools_at end
   where d.user_id = u and d.device_id = p_device_id and d.enabled;
  return found;
end $$;

-- Claims this user's fresh pending calls for the active device (oldest first); expires stale pending ones.
-- Claimed calls are re-targeted to the taking device so finish() can match them after a takeover.
create or replace function hustler_relay.take(p_device_id text) returns table (id bigint, request jsonb)
language plpgsql security definer set search_path = '' as $$
declare u uuid := hustler_relay.app_uid();
begin
  if not exists (select 1 from hustler_relay.devices d
                  where d.user_id = u and d.device_id = p_device_id and d.enabled) then
    return;
  end if;
  update hustler_relay.calls c set status = 'expired'
   where c.user_id = u and c.status = 'pending' and c.created_at <= now() - interval '150 seconds';
  return query
    with picked as (
      select c.id from hustler_relay.calls c
       where c.user_id = u and c.status = 'pending' and c.created_at > now() - interval '150 seconds'
       order by c.created_at, c.id
         for update skip locked
    ), upd as (
      update hustler_relay.calls c
         set status = 'taken', taken_at = now(), device_id = p_device_id
        from picked where c.id = picked.id
      returning c.id, c.request, c.created_at
    )
    select upd.id, upd.request from upd order by upd.created_at, upd.id;
end $$;

-- Own taken row (claimed by this device) -> done. Any other state or owner: no-op.
create or replace function hustler_relay.finish(p_device_id text, p_id bigint, p_response jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid := hustler_relay.app_uid();
begin
  if p_response is null then raise exception 'INVALID' using errcode = 'P0001'; end if;
  perform hustler_relay.check_size(p_response);
  update hustler_relay.calls c
     set status = 'done', response = p_response, done_at = now()
   where c.id = p_id and c.user_id = u and c.device_id = p_device_id and c.status = 'taken';
end $$;

-- ---------------------------------------------------------------- any signed-in session (incl. OAuth)

-- One row. No device -> online=false and nulls. A disabled/stale device keeps its name and cached catalog.
create or replace function hustler_relay.state()
returns table (online boolean, device_name text, tools jsonb, denied text[])
language plpgsql stable security definer set search_path = '' as $$
declare u uuid := hustler_relay.uid();
begin
  return query
    select coalesce(d.enabled and d.last_seen > now() - interval '90 seconds', false),
           d.device_name, d.tools,
           coalesce((select array_agg(t.name order by t.name) from hustler_relay.denied_tools t), '{}')
      from (select 1) one
      left join hustler_relay.devices d on d.user_id = u;
end $$;

create or replace function hustler_relay.submit(p_request jsonb) returns bigint
language plpgsql security definer set search_path = '' as $$
declare u uuid := hustler_relay.uid(); v_device text; v_id bigint;
begin
  if jsonb_typeof(p_request) is distinct from 'object' or jsonb_typeof(p_request -> 'method') is distinct from 'string' then
    raise exception 'INVALID' using errcode = 'P0001';
  end if;
  perform hustler_relay.check_size(p_request);
  if p_request ->> 'method' = 'tools/call'
     and exists (select 1 from hustler_relay.denied_tools t where t.name = p_request -> 'params' ->> 'name') then
    raise exception 'FORBIDDEN_TOOL' using errcode = 'P0001';
  end if;
  select d.device_id into v_device from hustler_relay.devices d
   where d.user_id = u and d.enabled and d.last_seen > now() - interval '90 seconds';
  if v_device is null then raise exception 'OFFLINE' using errcode = 'P0001'; end if;
  -- serialize this user's submits so concurrent requests cannot overshoot the limit
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('hustler_relay.submit:' || u::text, 0));
  if (select count(*) from hustler_relay.calls c
       where c.user_id = u and c.created_at > now() - interval '60 seconds') >= 60 then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  insert into hustler_relay.calls (user_id, device_id, request) values (u, v_device, p_request)
  returning id into v_id;
  return v_id;
end $$;

create or replace function hustler_relay.result(p_id bigint) returns table (status text, response jsonb)
language plpgsql security definer set search_path = '' as $$
declare u uuid := hustler_relay.uid();
begin
  update hustler_relay.calls c set status = 'expired'
   where c.id = p_id and c.user_id = u and c.status in ('pending', 'taken')
     and c.created_at <= now() - interval '150 seconds';
  return query select c.status, c.response from hustler_relay.calls c where c.id = p_id and c.user_id = u;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
end $$;

-- ---------------------------------------------------------------- maintenance (pg_cron only)

create or replace function hustler_relay.cleanup() returns void
language sql security definer set search_path = '' as $$
  delete from hustler_relay.calls where created_at < now() - interval '1 hour'
$$;

-- ---------------------------------------------------------------- public API (security invoker wrappers)

create or replace function public.hustler_relay_register(p_device_id text, p_device_name text) returns void
language sql security invoker set search_path = '' as $$ select hustler_relay.register(p_device_id, p_device_name) $$;
create or replace function public.hustler_relay_disable(p_device_id text) returns void
language sql security invoker set search_path = '' as $$ select hustler_relay.disable(p_device_id) $$;
create or replace function public.hustler_relay_heartbeat(p_device_id text, p_tools jsonb default null) returns boolean
language sql security invoker set search_path = '' as $$ select hustler_relay.heartbeat(p_device_id, p_tools) $$;
create or replace function public.hustler_relay_take(p_device_id text) returns table (id bigint, request jsonb)
language sql security invoker set search_path = '' as $$ select * from hustler_relay.take(p_device_id) $$;
create or replace function public.hustler_relay_finish(p_device_id text, p_id bigint, p_response jsonb) returns void
language sql security invoker set search_path = '' as $$ select hustler_relay.finish(p_device_id, p_id, p_response) $$;
create or replace function public.hustler_relay_state()
returns table (online boolean, device_name text, tools jsonb, denied text[])
language sql stable security invoker set search_path = '' as $$ select * from hustler_relay.state() $$;
create or replace function public.hustler_relay_submit(p_request jsonb) returns bigint
language sql security invoker set search_path = '' as $$ select hustler_relay.submit(p_request) $$;
create or replace function public.hustler_relay_result(p_id bigint) returns table (status text, response jsonb)
language sql security invoker set search_path = '' as $$ select * from hustler_relay.result(p_id) $$;

-- ---------------------------------------------------------------- privileges

revoke execute on all functions in schema hustler_relay from public, anon, authenticated;
-- Only what the public wrappers call; helpers and cleanup() stay closed.
grant execute on function
  hustler_relay.register(text, text),
  hustler_relay.disable(text),
  hustler_relay.heartbeat(text, jsonb),
  hustler_relay.take(text),
  hustler_relay.finish(text, bigint, jsonb),
  hustler_relay.state(),
  hustler_relay.submit(jsonb),
  hustler_relay.result(bigint)
to authenticated;

do $$
declare f regprocedure;
begin
  for f in
    select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'hustler\_relay\_%'
  loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

-- ---------------------------------------------------------------- schedule (only when pg_cron is installed)

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if exists (select 1 from cron.job where jobname = 'hustler-relay-cleanup') then
      perform cron.unschedule('hustler-relay-cleanup');
    end if;
    perform cron.schedule('hustler-relay-cleanup', '*/10 * * * *', 'select hustler_relay.cleanup()');
  end if;
end $$;
