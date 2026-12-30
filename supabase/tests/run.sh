#!/usr/bin/env bash
# Throwaway local Postgres -> Supabase stub -> migrations (applied twice) -> tests.
# Never touches a live Supabase project. KEEP=1 leaves the cluster running and prints its URL.
set -euo pipefail
cd "$(dirname "$0")"
PGBIN=$(ls -d /usr/lib/postgresql/*/bin | tail -1)
DATA=$(mktemp -d)
PORT=${PORT:-55434}
chown postgres "$DATA" 2>/dev/null || true
run() { if [ "$(id -u)" = 0 ]; then su postgres -s /bin/bash -c "$*"; else bash -c "$*"; fi; }
run "$PGBIN/initdb -D $DATA -A trust -U postgres >/dev/null"
run "$PGBIN/pg_ctl -D $DATA -o '-p $PORT -k /tmp' -l $DATA/log -w start >/dev/null"
stop() { run "$PGBIN/pg_ctl -D $DATA -m fast stop >/dev/null" || true; rm -rf "$DATA"; }
[ "${KEEP:-}" = 1 ] || trap stop EXIT
export PGOPTIONS="-c client_min_messages=warning"
PSQL="psql -h /tmp -p $PORT -U postgres -X -q -v ON_ERROR_STOP=1"
DB=hustler_test
$PSQL -c "create database $DB" >/dev/null
$PSQL -d $DB -f stub-supabase.sql >/dev/null
$PSQL -d $DB -f stub-meyor.sql >/dev/null
# Every migration twice, in order: the second pass proves they are re-runnable.
shopt -s nullglob
for pass in 1 2; do
  for m in ../migrations/*.sql; do
    $PSQL -d $DB -f "$m" >/dev/null
  done
done
if [ "${KEEP:-}" = 1 ]; then echo "postgres://postgres@localhost:$PORT/$DB?host=/tmp DATA=$DATA"; exit 0; fi
status=0
for t in ${TESTS:-*.test.sql}; do
  out=$(PGOPTIONS= $PSQL -d $DB -f "$t" 2>&1) && rc=0 || rc=$?
  printf '%s\n' "$out" | sed "s/^psql:$t:[0-9]*: //; s/^NOTICE:  //" | grep -E "^(ok -|FAIL|ERROR|ALL)" || true
  [ "$rc" = 0 ] || status=1
done
exit $status
