-- Seasonal look: the admin's switch for everyone (meta 'season' → on) and for single accounts (people).
-- An account's own answer wins over the common one; an answer equal to the common one is not kept.
create or replace function public.meyor_season(cmd jsonb) returns void
language plpgsql security definer set search_path to 'public' as $function$
declare s jsonb; want boolean; who text := cmd->>'account'; people jsonb;
begin
  if jsonb_typeof(cmd->'on') is distinct from 'boolean' then raise exception 'refuse:400:Fasl buyrug‘i noto‘g‘ri.'; end if;
  want := (cmd->>'on')::boolean;
  select v into s from meta where k = 'season' for update;
  s := coalesce(s, '{"on": true, "people": {}}'::jsonb); people := coalesce(s->'people', '{}'::jsonb);
  if who is null then
    s := jsonb_build_object('on', want, 'people', coalesce((select jsonb_object_agg(key, value) from jsonb_each(people) where value <> to_jsonb(want)), '{}'::jsonb));
  else
    if not exists (select 1 from accounts where account = who) then raise exception 'refuse:404:Akkaunt topilmadi.'; end if;
    people := people - who;
    if want is distinct from (s->>'on')::boolean then people := people || jsonb_build_object(who, want); end if;
    s := jsonb_build_object('on', (s->>'on')::boolean, 'people', people);
  end if;
  insert into meta (k, v) values ('season', s) on conflict (k) do update set v = excluded.v;
end $function$;
revoke execute on function public.meyor_season(jsonb) from public, anon, authenticated;
grant execute on function public.meyor_season(jsonb) to service_role;

-- The three existing functions stay word for word; each gets one line for the season.
do $patch$
declare d text; n text;
begin
  d := pg_get_functiondef('public.meyor_admin(jsonb)'::regprocedure);
  if position('meyor_season' in d) = 0 then
    n := replace(d, 'elsif t = ''cancel-update'' then', 'elsif t = ''season'' then perform meyor_season(cmd);' || chr(10) || '  elsif t = ''cancel-update'' then');
    if n = d then raise exception 'meyor_admin: joy topilmadi'; end if; execute n;
  end if;
  d := pg_get_functiondef('public.meyor_control()'::regprocedure);
  if position('season' in d) = 0 then
    n := replace(d, '''source'', ''supabase'',', '''source'', ''supabase'', ''season'', coalesce((select v from meta where k = ''season''), ''{"on": true, "people": {}}''::jsonb),');
    if n = d then raise exception 'meyor_control: joy topilmadi'; end if; execute n;
  end if;
  d := pg_get_functiondef('public.meyor_stats()'::regprocedure);
  if position('season' in d) = 0 then
    n := replace(d, 'jsonb_build_object(''generatedAt'', to_jsonb(now()),', 'jsonb_build_object(''generatedAt'', to_jsonb(now()), ''season'', coalesce((select v from meta where k = ''season''), ''{"on": true, "people": {}}''::jsonb),');
    if n = d then raise exception 'meyor_stats: joy topilmadi'; end if; execute n;
  end if;
end $patch$;
