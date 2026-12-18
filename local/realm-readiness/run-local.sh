#!/usr/bin/env bash
# Only creates a new marked /tmp cluster, with TCP disabled. Never reads environment credentials.
set -euo pipefail
cd "$(dirname "$0")/../.."
pg_bin=/usr/lib/postgresql/18/bin
node_bin="${REALM8_NODE:-/home/vladan/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin/node}"
postgrest_bin="${REALM8_POSTGREST:-/tmp/realm8b4-tools/postgrest}"
[[ -x "$postgrest_bin" ]] || { echo 'Install the documented, checksum-pinned PostgREST binary first.'; exit 1; }
run_dir=$(mktemp -d /tmp/carpe-realm8b4.XXXXXXXX)
chmod 700 "$run_dir"
mkdir "$run_dir/socket"
started=0
cleanup() {
 if [[ -f "$run_dir/gateway.pid" ]]; then
  gateway_pid=$(cat "$run_dir/gateway.pid")
  if [[ "$gateway_pid" =~ ^[0-9]+$ && -r "/proc/$gateway_pid/cmdline" ]] && tr '\0' '\n' < "/proc/$gateway_pid/cmdline" | rg -Fxq "$run_dir/gateway.conf"; then kill "$gateway_pid" || true; fi
 fi
 if [[ "$started" == 1 ]]; then "$pg_bin/pg_ctl" -D "$run_dir/data" -m immediate -w stop >/dev/null; fi
 if [[ "$run_dir" == /tmp/carpe-realm8b4.* && -f "$run_dir/owned-by-stage8b4" ]]; then rm -rf -- "$run_dir"; fi
}
trap cleanup EXIT
: > "$run_dir/owned-by-stage8b4"
"$pg_bin/initdb" -D "$run_dir/data" -A trust --no-locale -E UTF8 > "$run_dir/init.log"
"$pg_bin/pg_ctl" -D "$run_dir/data" -l "$run_dir/server.log" -o "-k $run_dir/socket -p 55484 -c listen_addresses=''" -w start
started=1
psql_args=(-X -h "$run_dir/socket" -p 55484 -v ON_ERROR_STOP=1)
"$pg_bin/psql" "${psql_args[@]}" -d postgres -c 'CREATE DATABASE realm8_local' >/dev/null
"$pg_bin/psql" "${psql_args[@]}" -d realm8_local -f local/realm-readiness/auth-fixture.sql > "$run_dir/schema.log"
# Reconstruct the repository's complete existing schema on an empty disposable database.
# This is NOT a hosted migration runner, and never connects to the production project.
for migration in supabase/migrations/*.sql; do
 "$pg_bin/psql" "${psql_args[@]}" -d realm8_local -f "$migration" >> "$run_dir/schema.log"
done
"$node_bin" --import ./local/realm-authority/loader.mjs local/realm-readiness/verify.mjs "$run_dir" "$postgrest_bin"
echo 'PASS: disposable local accounts, JWT signing material, gateway and PostgreSQL cluster cleaned up.'
