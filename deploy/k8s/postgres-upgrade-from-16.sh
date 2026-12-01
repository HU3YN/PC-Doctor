#!/bin/sh
# Copies a PostgreSQL 16 database (what PC Doctor used until December 2026)
# into the PostgreSQL 19 server, once.
#
# Runs in the postgres:16 image with the old data mounted at
# /var/lib/postgresql/data, before the API starts. It does nothing when there
# is no old data (a fresh install) or when the new database already has
# tables (already copied, or in use). The copy is one transaction: if
# anything fails, the new database stays empty, this exits non-zero so the
# API does not start, and the next start tries again. The old data is left
# as it was, as a backup.
#
# Settings (environment):
#   OLD_PGDATA       old data folder         (default /var/lib/postgresql/data)
#   NEW_HOST         PostgreSQL 19 host      (default db)
#   NEW_USER, NEW_DB user and database        (default pcdoctor, pcdoctor)
#   PGPASSWORD       password for NEW_USER on NEW_HOST
set -eu

OLD_PGDATA=${OLD_PGDATA:-/var/lib/postgresql/data}
NEW_HOST=${NEW_HOST:-db}
NEW_USER=${NEW_USER:-pcdoctor}
NEW_DB=${NEW_DB:-pcdoctor}
SOCKET=/tmp/pg16-upgrade

say() { echo "postgres upgrade: $*"; }
new_psql() { psql -h "$NEW_HOST" -U "$NEW_USER" -d "$NEW_DB" -v ON_ERROR_STOP=1 -X -q "$@"; }

if [ ! -s "$OLD_PGDATA/PG_VERSION" ]; then
    say "no PostgreSQL 16 data found - nothing to copy."
    exit 0
fi
old_version=$(cat "$OLD_PGDATA/PG_VERSION")

tables=$(new_psql -tA -c "select count(*) from pg_tables where schemaname = 'public'")
if [ "$tables" != "0" ]; then
    say "the PostgreSQL 19 database already has tables - nothing to copy."
    exit 0
fi

say "copying the PostgreSQL $old_version database into PostgreSQL 19 (the old data is kept)."
mkdir -p "$SOCKET"
chown postgres:postgres "$SOCKET"
# A private server on the old data: no network, socket in /tmp only.
su-exec postgres pg_ctl -D "$OLD_PGDATA" -l /tmp/pg16-upgrade.log -w \
    -o "-c listen_addresses='' -c unix_socket_directories=$SOCKET" start >/dev/null
stop_old() { su-exec postgres pg_ctl -D "$OLD_PGDATA" -m fast -w stop >/dev/null 2>&1 || true; }
trap stop_old EXIT

# The old server's only role is the one the image created (POSTGRES_USER).
old_user=$(su-exec postgres psql -h "$SOCKET" -d postgres -X -tA \
    -c "select rolname from pg_roles where rolsuper and rolname not like 'pg\\_%' order by oid limit 1" 2>/dev/null ||
    echo "$NEW_USER")
old_psql() { su-exec postgres psql -h "$SOCKET" -U "$old_user" -d "$NEW_DB" -X -tA "$@"; }

su-exec postgres pg_dump -h "$SOCKET" -U "$old_user" -d "$NEW_DB" --no-owner --no-privileges \
    >/tmp/pcdoctor-16.sql
new_psql --single-transaction -f /tmp/pcdoctor-16.sql >/dev/null

# Check: every table has the same number of rows on both sides.
mismatch=0
for table in $(old_psql -c "select tablename from pg_tables where schemaname = 'public' order by 1"); do
    old_rows=$(old_psql -c "select count(*) from public.\"$table\"")
    new_rows=$(new_psql -tA -c "select count(*) from public.\"$table\"")
    if [ "$old_rows" != "$new_rows" ]; then
        say "MISMATCH in $table: $old_rows rows before, $new_rows after."
        mismatch=1
    else
        say "$table: $new_rows rows"
    fi
done
rm -f /tmp/pcdoctor-16.sql
if [ "$mismatch" != 0 ]; then
    say "the copy does not match. The old data is untouched; nothing was deleted."
    exit 1
fi
say "done. The old volume is kept as a backup and can be removed once PC Doctor works."
