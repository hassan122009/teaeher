#!/usr/bin/env bash
# أدوات قاعدة البيانات المحلية للتطوير: ./db.sh reset | psql | apply <file>
export PGHOST=127.0.0.1 PGPORT=54329 PGUSER=postgres
DB=${PLATFORM_DB:-platform}
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../supabase/src"
case "$1" in
  start)
    if ! pg_isready -q; then
      su pgrun -c "/usr/lib/postgresql/16/bin/pg_ctl -D /home/pgrun/data -o '-p 54329 -k /tmp -c listen_addresses=127.0.0.1 -c fsync=off -c synchronous_commit=off -c full_page_writes=off' -l /home/pgrun/pg.log -w start" >/dev/null
    fi ;;
  reset)
    "$0" start
    psql -q -d postgres -c "drop database if exists $DB with (force)" -c "create database $DB"
    psql -q -v ON_ERROR_STOP=1 -d $DB -f "$HERE/supabase_shim.sql"
    for f in $(ls "$SRC"/*.sql | sort); do
      echo "== $(basename $f)"
      psql -q -v ON_ERROR_STOP=1 -d $DB -f "$f" || exit 1
    done
    psql -q -v ON_ERROR_STOP=1 -d $DB -f "$HERE/post_shim.sql" ;;
  psql) shift; psql -d $DB "$@" ;;
  apply) shift; psql -q -v ON_ERROR_STOP=1 -d $DB -f "$1" ;;
  *) echo "usage: db.sh start|reset|psql|apply <file>" ;;
esac
