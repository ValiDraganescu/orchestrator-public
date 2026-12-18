#!/usr/bin/env bash
# A throwaway Postgres for the Databases tool window tests and Lab trials.
#
#   scripts/dbx-test-postgres.sh start   # initdb (once) + start on $PORT
#   scripts/dbx-test-postgres.sh stop
#   scripts/dbx-test-postgres.sh env     # prints the DBX_TEST_* exports
#
# Postgres 17 from nixpkgs (never Homebrew), data under
# .build/dbx-postgres (git-ignored), pg_stat_statements preloaded,
# track_io_timing on, md5 + SCRAM users so both auth paths are exercised,
# TLS on with a self-signed certificate (so sslmode require / verify-* are
# exercised too). Never touches any other server on the machine.
set -euo pipefail

PORT="${DBX_TEST_PORT:-55432}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DATA="$ROOT/.build/dbx-postgres/data"
LOG="$ROOT/.build/dbx-postgres/server.log"
# Resolve the nixpkgs build once; every tool runs from its bin/.
BIN="$(nix --extra-experimental-features 'nix-command flakes' build nixpkgs#postgresql_17 --no-link --print-out-paths | grep -Ev -- '-(man|doc|lib|dev)$' | head -1)/bin"
pg() { local tool="$1"; shift; "$BIN/$tool" "$@"; }

case "${1:-start}" in
start)
  mkdir -p "$(dirname "$DATA")"
  if [ ! -f "$DATA/PG_VERSION" ]; then
    pg initdb -D "$DATA" -U postgres --auth=trust --encoding=UTF8 --locale=C >/dev/null
    cat >>"$DATA/postgresql.conf" <<CONF
port = $PORT
listen_addresses = '127.0.0.1'
unix_socket_directories = ''
shared_preload_libraries = 'pg_stat_statements'
pg_stat_statements.track = top
track_io_timing = on
password_encryption = 'scram-sha-256'
CONF
    # No Unix socket (a worktree's path is over the 103-byte limit); TCP
    # only: trust for the superuser, passwords for the others.
    cat >"$DATA/pg_hba.conf" <<HBA
host  all postgres 127.0.0.1/32 trust
host  all md5user 127.0.0.1/32 md5
host  all all 127.0.0.1/32 scram-sha-256
HBA
  fi
  # TLS with a self-signed certificate (also added to data dirs made before
  # it existed; a running server picks it up on reload).
  if ! grep -q '^ssl = on' "$DATA/postgresql.conf"; then
    /usr/bin/openssl req -new -x509 -days 3650 -nodes -subj "/CN=localhost" \
      -keyout "$DATA/server.key" -out "$DATA/server.crt" >/dev/null 2>&1
    chmod 600 "$DATA/server.key"
    echo "ssl = on" >>"$DATA/postgresql.conf"
    if pg pg_ctl -D "$DATA" status >/dev/null 2>&1; then pg pg_ctl -D "$DATA" reload >/dev/null; fi
  fi
  if ! pg pg_ctl -D "$DATA" status >/dev/null 2>&1; then
    pg pg_ctl -D "$DATA" -l "$LOG" -w start >/dev/null
  fi
  pg psql -h 127.0.0.1 -p "$PORT" -U postgres -d postgres -v ON_ERROR_STOP=1 -q <<'SQL'
SELECT 'CREATE DATABASE dbx_test' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'dbx_test')\gexec
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'scramuser') THEN
    CREATE ROLE scramuser LOGIN PASSWORD 'scram-secret' IN ROLE pg_monitor;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'md5user') THEN
    SET password_encryption = 'md5';
    CREATE ROLE md5user LOGIN PASSWORD 'md5-secret';
  END IF;
END $$;
SQL
  pg psql -h 127.0.0.1 -p "$PORT" -U postgres -d dbx_test -q -c "CREATE EXTENSION IF NOT EXISTS pg_stat_statements; GRANT ALL ON SCHEMA public TO scramuser, md5user;" >/dev/null
  echo "dbx test postgres on 127.0.0.1:$PORT (db dbx_test; users postgres/trust, scramuser/scram-secret, md5user/md5-secret)"
  ;;
stop)
  pg pg_ctl -D "$DATA" -m fast stop >/dev/null 2>&1 || true
  ;;
env)
  echo "export DBX_TEST_PORT=$PORT DBX_TEST_HOST=127.0.0.1 DBX_TEST_DB=dbx_test"
  ;;
*)
  echo "usage: $0 start|stop|env" >&2; exit 2 ;;
esac
