-- LOCAL TESTS ONLY: the account tables and functions as they were on the server before the season migration.
create table if not exists meta (k text primary key, v jsonb not null);
insert into meta values ('admin_seq', '0') on conflict do nothing;
create table if not exists accounts (account text primary key, email text, name text, avatar text, username text, username_at bigint, username_error text,
  blocked_reason text, blocked_at bigint, last_skill_error text, created bigint, seen bigint default 0);
create table if not exists devices (id text primary key, account text, os text, apps jsonb, seen bigint);
create table if not exists updates (id text primary key, product text, min text, targets jsonb, message text, at bigint);
create table if not exists skills (key text primary key, account text, name text, author text, status text, version text, reason text, published text, donate text, updated bigint);
create table if not exists reports (id serial, at bigint); create table if not exists support (id serial, at bigint);
create or replace function meyor_now() returns bigint language sql stable as $$ select (extract(epoch from now()) * 1000)::bigint $$;
create or replace function public.meyor_stats() returns jsonb language sql stable security definer set search_path to 'public' as $function$
  with n as (select meyor_now() as t)
  select jsonb_build_object('generatedAt', to_jsonb(now()), 'total', (select count(*) from accounts))
$function$;
create or replace function public.meyor_control() returns jsonb language sql stable security definer set search_path to 'public' as $function$
  select jsonb_build_object('v', 1, 'seq', meyor_now(), 'issuedAt', to_jsonb(now()), 'telegram', '@Abdulaziz_kbv', 'source', 'supabase',
    'blocked', coalesce((select jsonb_agg(jsonb_build_object('account', account, 'reason', blocked_reason)) from accounts where blocked_reason is not null), '[]'::jsonb))
$function$;
create or replace function public.meyor_admin(cmd jsonb) returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  now_ms bigint := meyor_now(); seq bigint; t text := cmd->>'type'; n int; note text := cmd->>'type';
begin
  select (v)::text::bigint into seq from meta where k = 'admin_seq' for update;
  if (cmd->>'seq')::bigint is null or (cmd->>'seq')::bigint <= seq then raise exception 'refuse:409:Bu buyruq allaqachon bajarilgan.'; end if;
  update meta set v = to_jsonb((cmd->>'seq')::bigint) where k = 'admin_seq';
  if t in ('block', 'unblock') then
    update accounts set blocked_reason = case when t = 'block' then 'x' end where account = cmd->>'account';
  elsif t = 'cancel-update' then delete from updates where id = cmd->>'id';
  else raise exception 'refuse:400:Noma’lum buyruq: %', t;
  end if;
  return jsonb_build_object('ok', true, 'note', note, 'stats', meyor_stats());
end $function$;
revoke execute on function meyor_admin(jsonb), meyor_control(), meyor_stats() from public, anon, authenticated;
