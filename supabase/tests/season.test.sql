-- Seasonal look: the admin's switch for everyone and for one account. Any failure stops the run.
\set ON_ERROR_STOP 1
\set QUIET 1
create or replace function expect(cond boolean, msg text) returns void language plpgsql as $$
begin if not coalesce(cond, false) then raise exception 'FAIL: %', msg; end if; raise notice 'ok - %', msg; end $$;
create or replace function refused(q text, part text, msg text) returns void language plpgsql as $$
begin execute q; raise exception 'FAIL: % (no error)', msg;
exception when others then if position(part in sqlerrm) > 0 then raise notice 'ok - %', msg; else raise exception 'FAIL: % (%)', msg, sqlerrm; end if; end $$;
insert into accounts (account) values ('aa'), ('bb') on conflict do nothing;
select expect(meyor_control()->'season' = '{"on": true, "people": {}}', 'on for everyone at first');
select meyor_admin('{"type":"season","account":"aa","on":false,"seq":1}');
select expect(meyor_control()->'season' = '{"on": true, "people": {"aa": false}}', 'off for one person');
select expect(meyor_admin('{"type":"season","on":false,"seq":2}')->'stats'->'season' = '{"on": false, "people": {}}', 'off for everyone; the same answer is not kept twice');
select meyor_admin('{"type":"season","account":"bb","on":true,"seq":3}');
select expect(meyor_control()->'season' = '{"on": false, "people": {"bb": true}}', 'one person keeps it');
select meyor_admin('{"type":"season","account":"bb","on":false,"seq":4}');
select expect(meyor_control()->'season'->'people' = '{}', 'back to the common answer');
select refused($$select meyor_admin('{"type":"season","account":"zz","on":true,"seq":5}')$$, 'refuse:404', 'unknown account');
select refused($$select meyor_admin('{"type":"season","on":"yes","seq":6}')$$, 'refuse:400', 'wrong value');
select refused($$select meyor_admin('{"type":"season","on":true,"seq":4}')$$, 'refuse:409', 'an old command is not repeated');
select refused($$select meyor_admin('{"type":"nima","seq":7}')$$, 'refuse:400', 'other commands as before');
select expect(not has_function_privilege('anon', 'meyor_season(jsonb)', 'execute') and not has_function_privilege('authenticated', 'meyor_admin(jsonb)', 'execute') and not has_function_privilege('anon', 'meyor_control()', 'execute'), 'only the server may call them');
\echo ALL season tests passed
