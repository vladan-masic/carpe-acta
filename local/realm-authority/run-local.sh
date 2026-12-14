#!/usr/bin/env bash
# Disposable local-only rehearsal. No connection strings, secrets, Docker or hosted CLI.
set -euo pipefail
cd "$(dirname "$0")/../.."
pg_bin="${REALM8_PG_BIN:-/usr/lib/postgresql/18/bin}"
node_bin="${REALM8_NODE:-node}"
if [[ $(id -u) == 0 ]]; then echo 'Run as an ordinary OS user, not root.' >&2; exit 1; fi
for executable in "$pg_bin/initdb" "$pg_bin/pg_ctl" "$pg_bin/psql"; do
  if [[ ! -x "$executable" ]]; then echo "Missing PostgreSQL executable: $executable" >&2; exit 1; fi
done
run_dir=$(mktemp -d /tmp/carpe-realm8b1.XXXXXXXX)
chmod 700 "$run_dir"
mkdir "$run_dir/socket"
started=0
cleanup() {
  if [[ "$started" == 1 ]]; then "$pg_bin/pg_ctl" -D "$run_dir/data" -m immediate -w stop >/dev/null; fi
  # Only the unique directory created by this invocation, never an existing DB.
  if [[ "$run_dir" == /tmp/carpe-realm8b1.* && -f "$run_dir/owned-by-stage8b1" ]]; then rm -rf -- "$run_dir"; fi
}
trap cleanup EXIT
: > "$run_dir/owned-by-stage8b1"
"$pg_bin/initdb" -D "$run_dir/data" -A trust --no-locale -E UTF8 > "$run_dir/init.log"
"$pg_bin/pg_ctl" -D "$run_dir/data" -l "$run_dir/server.log" -o "-k $run_dir/socket -p 55481 -c listen_addresses=''" -w start
started=1
psql_args=(-X -h "$run_dir/socket" -p 55481 -v ON_ERROR_STOP=1)
"$pg_bin/psql" "${psql_args[@]}" -d postgres -c 'CREATE DATABASE realm8_local' >/dev/null
for draft in local/realm-authority/00{1-core,2-accounting,3-world,4-boundary}.sql; do
  "$pg_bin/psql" "${psql_args[@]}" -d realm8_local -f "$draft" > "$run_dir/schema.log"
done
"$node_bin" --import ./local/realm-authority/loader.mjs local/realm-authority/verify.mjs "$run_dir/socket"
echo 'Disposable cluster, accounts and data will now be removed by the cleanup trap.'
