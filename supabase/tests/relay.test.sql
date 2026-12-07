-- hustler_relay: RPC scenarios. Any failure stops the run.
\set ON_ERROR_STOP 1
\set QUIET 1

-- App session (Hustler's own Supabase session): no client_id claim.
create or replace function as_app(u uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, false)
$$;
-- OAuth (AI client) token: same user, carries client_id.
create or replace function as_oauth(u uuid) returns void language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', u, 'role', 'authenticated', 'client_id', 'ai-client-1')::text, false)
$$;
create or replace function as_nobody() returns void language sql as $$
  select set_config('request.jwt.claims', '', false)
$$;
create or replace function expect(cond boolean, msg text) returns void language plpgsql as $$
begin
  if not coalesce(cond, false) then raise exception 'FAIL: %', msg; end if;
  raise notice 'ok - %', msg;
end $$;
-- Runs `q` and expects exactly the error message `code`.
create or replace function expect_error(q text, code text, msg text) returns void language plpgsql as $$
begin
  execute q;
  raise exception 'FAIL: % (no error, expected %)', msg, code;
exception when others then
  if sqlerrm = code then raise notice 'ok - %', msg;
  else raise exception 'FAIL: % (expected %, got %)', msg, code, sqlerrm; end if;
end $$;
grant execute on function as_app(uuid), as_oauth(uuid), as_nobody(), expect(boolean, text),
  expect_error(text, text, text) to authenticated;
create temporary table t_ids (k text primary key, v bigint);
grant all on t_ids to authenticated;
create or replace function id(k text) returns bigint language sql as $$ select v from t_ids where t_ids.k = id.k $$;
create or replace function keep(k text, v bigint) returns bigint language sql as $$
  insert into t_ids values (k, v) on conflict (k) do update set v = excluded.v returning v
$$;
grant execute on function id(text), keep(text, bigint) to authenticated;

\set ua '''00000000-0000-0000-0000-0000000000a1'''
\set ub '''00000000-0000-0000-0000-0000000000b1'''
\set uc '''00000000-0000-0000-0000-0000000000c1'''
\set ud '''00000000-0000-0000-0000-0000000000d1'''
insert into auth.users (id, email) values (:ua, 'a@x.uz'), (:ub, 'b@x.uz'), (:uc, 'c@x.uz'), (:ud, 'd@x.uz');

-- ---------- privileges ----------
select expect(count(*) >= 8 and bool_and(not has_function_privilege('anon', p.oid, 'execute')),
              'anon cannot execute any public.hustler_relay_* (' || count(*) || ' functions)')
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname like 'hustler\_relay\_%';
select expect(bool_and(has_function_privilege('authenticated', p.oid, 'execute')),
              'authenticated can execute every public.hustler_relay_*')
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname like 'hustler\_relay\_%';
select expect(not has_schema_privilege('anon', 'hustler_relay', 'usage'), 'anon has no usage on schema hustler_relay');
select expect(bool_and(not has_table_privilege(r, c.oid, 'select') and not has_table_privilege(r, c.oid, 'insert')
                       and not has_table_privilege(r, c.oid, 'update') and not has_table_privilege(r, c.oid, 'delete')),
              'anon/authenticated have no table privileges on hustler_relay tables')
  from pg_class c join pg_namespace n on n.oid = c.relnamespace, unnest(array['anon', 'authenticated']) r
 where n.nspname = 'hustler_relay' and c.relkind = 'r';
select expect(bool_and(c.relrowsecurity), 'RLS enabled on every hustler_relay table')
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'hustler_relay' and c.relkind = 'r';
select expect(not exists (select 1 from pg_policies where schemaname = 'hustler_relay'), 'no RLS policies');
select expect(not has_function_privilege('authenticated', 'hustler_relay.cleanup()', 'execute'),
              'authenticated cannot run cleanup()');
select expect(exists (select 1 from hustler_relay.denied_tools where name = 'swible_run_extendscript'),
              'denylist seeded with swible_run_extendscript');

set role authenticated;

-- ---------- no user ----------
select as_nobody();
select expect_error($$select public.hustler_relay_register('dev-a1', 'Laptop')$$, 'AUTH_REQUIRED', 'register without user -> AUTH_REQUIRED');
select expect_error($$select public.hustler_relay_heartbeat('dev-a1')$$, 'AUTH_REQUIRED', 'heartbeat without user -> AUTH_REQUIRED');
select expect_error($$select * from public.hustler_relay_state()$$, 'AUTH_REQUIRED', 'state without user -> AUTH_REQUIRED');
select expect_error($$select public.hustler_relay_submit('{"method":"tools/list"}')$$, 'AUTH_REQUIRED', 'submit without user -> AUTH_REQUIRED');
select expect_error($$select * from public.hustler_relay_result(1)$$, 'AUTH_REQUIRED', 'result without user -> AUTH_REQUIRED');

-- ---------- OAuth token on every app-only RPC ----------
select as_oauth(:ua);
select expect_error($$select public.hustler_relay_register('dev-a1', 'Laptop')$$, 'APP_ONLY', 'oauth register -> APP_ONLY');
select expect_error($$select public.hustler_relay_disable('dev-a1')$$, 'APP_ONLY', 'oauth disable -> APP_ONLY');
select expect_error($$select public.hustler_relay_heartbeat('dev-a1')$$, 'APP_ONLY', 'oauth heartbeat -> APP_ONLY');
select expect_error($$select public.hustler_relay_heartbeat('dev-a1', '[]')$$, 'APP_ONLY', 'oauth heartbeat with tools -> APP_ONLY');
select expect_error($$select * from public.hustler_relay_take('dev-a1')$$, 'APP_ONLY', 'oauth take -> APP_ONLY');
select expect_error($$select public.hustler_relay_finish('dev-a1', 1, '{}')$$, 'APP_ONLY', 'oauth finish -> APP_ONLY');

-- ---------- offline / no device ----------
select expect((select not online and device_name is null and tools is null
                 and 'swible_run_extendscript' = any (denied) from public.hustler_relay_state()),
              'state with no device: offline, nulls, denied list');
select expect((select count(*) = 1 from public.hustler_relay_state()), 'state returns exactly one row');
select expect_error($$select public.hustler_relay_submit('{"method":"tools/list"}')$$, 'OFFLINE', 'submit with no device -> OFFLINE');

-- ---------- register (app session) ----------
select as_app(:ua);
select expect_error($$select public.hustler_relay_register('dev-a1', '   ')$$, 'INVALID', 'blank device name -> INVALID');
select expect_error(format('select public.hustler_relay_register(%L, %L)', 'dev-a1', repeat('x', 81)), 'INVALID', '81-char device name -> INVALID');
select expect_error($$select public.hustler_relay_register('dev-a1', null)$$, 'INVALID', 'null device name -> INVALID');
select expect_error($$select public.hustler_relay_register('', 'Laptop')$$, 'INVALID', 'blank device id -> INVALID');
select public.hustler_relay_register('dev-a1', '  Laptop  ');
select expect((select online and device_name = 'Laptop' from public.hustler_relay_state()), 'register: online, name trimmed');
select public.hustler_relay_register('dev-a1', repeat('y', 80));
select public.hustler_relay_register('dev-a1', 'Laptop');
select expect(true, '80-char device name accepted');

-- heartbeat
select expect(public.hustler_relay_heartbeat('dev-a1'), 'heartbeat for the active device -> true');
select expect(public.hustler_relay_heartbeat('dev-a1', '{"tools":[]}'), 'heartbeat with non-array tools -> true');
select expect((select tools is null from public.hustler_relay_state()), 'non-array tools are not stored');
select expect(public.hustler_relay_heartbeat('dev-a1', '[{"name":"alpha_tool"}]'), 'heartbeat with tools array -> true');
select expect((select tools = '[{"name":"alpha_tool"}]' from public.hustler_relay_state()), 'tools array stored');
select expect(public.hustler_relay_heartbeat('dev-a1', null), 'heartbeat without tools keeps the catalog');
select expect((select tools = '[{"name":"alpha_tool"}]' from public.hustler_relay_state()), 'catalog kept');
select expect(not public.hustler_relay_heartbeat('dev-zz'), 'heartbeat from an unknown device_id -> false');

-- the OAuth token sees the same state
select as_oauth(:ua);
select expect((select online and device_name = 'Laptop' and tools = '[{"name":"alpha_tool"}]' from public.hustler_relay_state()),
              'oauth state sees online device and catalog');

-- ---------- submit validation ----------
select expect_error($$select public.hustler_relay_submit('[1]')$$, 'INVALID', 'submit non-object -> INVALID');
select expect_error($$select public.hustler_relay_submit('{"params":{}}')$$, 'INVALID', 'submit without method -> INVALID');
select expect_error($$select public.hustler_relay_submit('{"method":5}')$$, 'INVALID', 'submit non-string method -> INVALID');
select expect_error($$select public.hustler_relay_submit(null)$$, 'INVALID', 'submit null -> INVALID');
select expect_error(format('select public.hustler_relay_submit(%L)',
                           jsonb_build_object('method', 'tools/call', 'params', jsonb_build_object('blob', repeat('a', 1048576)))),
                    'TOO_LARGE', 'submit > 1 MB -> TOO_LARGE');
select expect_error($$select public.hustler_relay_submit('{"method":"tools/call","params":{"name":"swible_run_extendscript","arguments":{}}}')$$,
                    'FORBIDDEN_TOOL', 'denied tool -> FORBIDDEN_TOOL');
-- order: TOO_LARGE before FORBIDDEN_TOOL
select expect_error(format('select public.hustler_relay_submit(%L)',
                           jsonb_build_object('method', 'tools/call', 'params',
                             jsonb_build_object('name', 'swible_run_extendscript', 'blob', repeat('a', 1048576)))),
                    'TOO_LARGE', 'size checked before the denylist');

-- ---------- submit -> take -> finish -> result ----------
select keep('c1', public.hustler_relay_submit('{"method":"tools/list"}'));
select keep('c2', public.hustler_relay_submit('{"method":"tools/call","params":{"name":"alpha_tool","arguments":{"x":1}}}'));
select expect((select status = 'pending' and response is null from public.hustler_relay_result(id('c1'))), 'new call is pending');
reset role;
select expect((select device_id = 'dev-a1' and user_id = :ua from hustler_relay.calls where id = id('c1')), 'call targets the active device');
set role authenticated;

-- user B sees none of it
select as_app(:ub);
select expect_error(format('select * from public.hustler_relay_result(%s)', id('c1')), 'NOT_FOUND', 'user B cannot read user A''s call');
select public.hustler_relay_register('dev-b1', 'B desk');
select expect((select count(*) = 0 from public.hustler_relay_take('dev-b1')), 'user B''s take does not see user A''s calls');

select as_app(:ua);
create temporary table t_taken as select * from public.hustler_relay_take('dev-a1');
select expect((select array_agg(id order by ord) = array[id('c1'), id('c2')]
                 from (select id, row_number() over () ord from t_taken) s), 'take returns both calls, oldest first');
select expect((select request = '{"method":"tools/list"}' from t_taken where id = id('c1')), 'take returns the request');
select expect((select status = 'taken' from public.hustler_relay_result(id('c1'))), 'taken call reads as taken');
select expect((select count(*) = 0 from public.hustler_relay_take('dev-a1')), 'second take returns nothing');

-- B cannot finish A's call
select as_app(:ub);
select public.hustler_relay_finish('dev-b1', id('c1'), '{"jsonrpc":"2.0","id":1,"result":{"hacked":true}}');
select as_app(:ua);
select expect((select status = 'taken' and response is null from public.hustler_relay_result(id('c1'))), 'user B cannot finish user A''s call');

select expect_error(format('select public.hustler_relay_finish(%L, %s, %L)', 'dev-a1', id('c1'),
                           jsonb_build_object('blob', repeat('a', 1048576))), 'TOO_LARGE', 'finish > 1 MB -> TOO_LARGE');
select public.hustler_relay_finish('dev-a1', id('c1'), '{"jsonrpc":"2.0","id":0,"result":{"tools":[]}}');
select expect((select status = 'done' and response = '{"jsonrpc":"2.0","id":0,"result":{"tools":[]}}'
                 from public.hustler_relay_result(id('c1'))), 'take -> finish -> result: done with response');
select public.hustler_relay_finish('dev-a1', id('c1'), '{"other":1}');
select expect((select response = '{"jsonrpc":"2.0","id":0,"result":{"tools":[]}}' from public.hustler_relay_result(id('c1'))),
              'finish on a done row is a no-op');
select public.hustler_relay_finish('dev-zz', id('c2'), '{"wrong":"device"}');
select expect((select status = 'taken' from public.hustler_relay_result(id('c2'))), 'finish from another device_id is a no-op');
select as_oauth(:ua);
select expect((select status = 'done' from public.hustler_relay_result(id('c1'))), 'oauth token reads its own result');

-- ---------- expiry ----------
select keep('old1', public.hustler_relay_submit('{"method":"tools/list"}'));
select keep('old2', public.hustler_relay_submit('{"method":"tools/list"}'));
select keep('fresh', public.hustler_relay_submit('{"method":"tools/list"}'));
reset role;
update hustler_relay.calls set created_at = now() - interval '151 seconds' where id in (id('old1'), id('old2'), id('c2'));
set role authenticated;
select expect((select status = 'expired' from public.hustler_relay_result(id('old1'))), '151 s old pending -> expired by result');
select expect((select status = 'expired' from public.hustler_relay_result(id('c2'))), '151 s old taken -> expired by result');
select as_app(:ua);
select expect((select array_agg(id) = array[id('fresh')] from public.hustler_relay_take('dev-a1')), 'take skips old pending, takes fresh');
reset role;
select expect((select status = 'expired' and taken_at is null from hustler_relay.calls where id = id('old2')), '151 s old pending -> expired by take');
set role authenticated;
select public.hustler_relay_finish('dev-a1', id('c2'), '{"late":true}');
select expect((select status = 'expired' and response is null from public.hustler_relay_result(id('c2'))), 'finish on an expired row is a no-op');

-- ---------- takeover ----------
select public.hustler_relay_register('dev-a2', 'Desktop');
select expect(not public.hustler_relay_heartbeat('dev-a1'), 'register on device 2 -> device 1 heartbeat false');
select expect(public.hustler_relay_heartbeat('dev-a2'), 'device 2 heartbeat true');
select expect((select online and device_name = 'Desktop' from public.hustler_relay_state()), 'state names the new device');
select expect((select tools is null from public.hustler_relay_state()), 'takeover drops the old device''s catalog');
select expect(public.hustler_relay_heartbeat('dev-a2', '[{"name":"beta_tool"}]'), 'new device publishes its catalog');
select keep('t1', public.hustler_relay_submit('{"method":"tools/list"}'));
select expect((select count(*) = 0 from public.hustler_relay_take('dev-a1')), 'old device take returns nothing');
select expect((select array_agg(id) = array[id('t1')] from public.hustler_relay_take('dev-a2')), 'new device takes the call');
select public.hustler_relay_disable('dev-a1');
select expect((select online from public.hustler_relay_state()), 'disable from the old device is a no-op');
select public.hustler_relay_disable('dev-a2');
select expect((select not online and device_name = 'Desktop' and tools = '[{"name":"beta_tool"}]' from public.hustler_relay_state()),
              'disable -> offline, name and cached catalog kept');
select expect(not public.hustler_relay_heartbeat('dev-a2'), 'heartbeat after disable -> false');
select expect((select count(*) = 0 from public.hustler_relay_take('dev-a2')), 'take after disable returns nothing');
select as_oauth(:ua);
select expect_error($$select public.hustler_relay_submit('{"method":"tools/list"}')$$, 'OFFLINE', 'submit to a disabled device -> OFFLINE');

-- stale last_seen = offline
select as_app(:ub);
reset role;
update hustler_relay.devices set last_seen = now() - interval '91 seconds' where user_id = :ub;
set role authenticated;
select expect((select not online from public.hustler_relay_state()), 'last_seen 91 s ago -> offline');
select expect_error($$select public.hustler_relay_submit('{"method":"tools/list"}')$$, 'OFFLINE', 'submit to a stale device -> OFFLINE');
select expect(public.hustler_relay_heartbeat('dev-b1'), 'heartbeat brings it back');
select expect((select online from public.hustler_relay_state()), 'online again after heartbeat');

-- ---------- rate limit ----------
select as_app(:uc);
select public.hustler_relay_register('dev-c1', 'C laptop');
select as_oauth(:uc);
select count(public.hustler_relay_submit('{"method":"tools/list"}')) from generate_series(1, 60);
select expect(true, '60 submits in a minute accepted');
select expect_error($$select public.hustler_relay_submit('{"method":"tools/list"}')$$, 'RATE_LIMITED', '61st submit in a minute -> RATE_LIMITED');
select as_oauth(:ub);
select expect(public.hustler_relay_submit('{"method":"tools/list"}') > 0, 'rate limit is per user');
reset role;
update hustler_relay.calls set created_at = now() - interval '61 seconds' where user_id = :uc;
set role authenticated;
select as_oauth(:uc);
select expect(public.hustler_relay_submit('{"method":"tools/list"}') > 0, 'rolling window: allowed again after 60 s');
-- order: OFFLINE before RATE_LIMITED
select as_app(:uc);
select public.hustler_relay_disable('dev-c1');
reset role;
update hustler_relay.calls set created_at = now() where user_id = :uc;
set role authenticated;
select expect_error($$select public.hustler_relay_submit('{"method":"tools/list"}')$$, 'OFFLINE', 'offline checked before rate');

-- ---------- cleanup ----------
reset role;
update hustler_relay.calls set created_at = now() - interval '61 minutes' where id = id('c1');
select hustler_relay.cleanup();
select expect(not exists (select 1 from hustler_relay.calls where id = id('c1')), 'cleanup deletes calls older than 1 hour');
select expect(exists (select 1 from hustler_relay.calls where id = id('t1')), 'cleanup keeps recent calls');
do $$
declare scheduled boolean;
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $q$select exists (select 1 from cron.job where jobname = 'hustler-relay-cleanup'
                                and schedule = '*/10 * * * *' and command = 'select hustler_relay.cleanup()')$q$
      into scheduled;
    perform expect(scheduled, 'cleanup scheduled every 10 minutes with pg_cron');
  else
    perform expect(true, 'pg_cron not installed locally: migration loads without scheduling');
  end if;
end $$;
delete from auth.users where id = :ud;
insert into auth.users (id, email) values (:ud, 'd@x.uz');
set role authenticated;
select as_app(:ud);
select public.hustler_relay_register('dev-d1', 'D');
reset role;
delete from auth.users where id = :ud;
select expect(not exists (select 1 from hustler_relay.devices where user_id = :ud), 'deleting the auth user removes the device row');

select expect(true, 'ALL relay tests passed');
