#!/bin/sh
# Copies a PostgreSQL 16 database (what PC Doctor used until December 2026)
# into the PostgreSQL 19 server, once.
#
# Runs in the postgres:16 image with the old data mounted at
# /var/lib/postgresql/data, before the API starts. It does nothing when there
# is no old data (a fresh install) or when the new database already has
# tables (already copied, or in use).
#
# The copy and its check are one transaction: the dump is streamed into the
# new server followed by a check of every table's row count, and a wrong
# count, a failed or cut-off dump, or any error rolls the whole copy back. So
# the new database is either a complete, checked copy or empty; on failure
# this exits non-zero, the API does not start, and the next start tries
# again. No dump file is written. The old data is left as it was, as a backup.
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

# The new server may still be finishing its first start: wait up to a minute.
tries=0
until tables=$(new_psql -tA -c "select count(*) from pg_tables where schemaname = 'public'" 2>/dev/null); do
    tries=$((tries + 1))
    if [ "$tries" -ge 30 ]; then
        new_psql -tA -c "select 1" >/dev/null # prints why it cannot connect
        exit 1
    fi
    sleep 2
done
if [ "$tables" != "0" ]; then
    say "the PostgreSQL 19 database already has tables - nothing to copy."
    exit 0
fi

say "copying the PostgreSQL $old_version database into PostgreSQL 19 (the old data is kept)."
mkdir -p "$SOCKET"
chown postgres:postgres "$SOCKET"
# A private server on the old data: no network, socket in /tmp only, and
# small buffers so it fits beside the copy in a small container.
su-exec postgres pg_ctl -D "$OLD_PGDATA" -l /tmp/pg16-upgrade.log -w \
    -o "-c listen_addresses='' -c unix_socket_directories=$SOCKET -c shared_buffers=16MB" start >/dev/null
stop_old() { su-exec postgres pg_ctl -D "$OLD_PGDATA" -m fast -w stop >/dev/null 2>&1 || true; }
trap stop_old EXIT

# The old server's only role is the one the image created (POSTGRES_USER).
old_user=$(su-exec postgres psql -h "$SOCKET" -d postgres -X -tA \
    -c "select rolname from pg_roles where rolsuper and rolname not like 'pg\\_%' order by oid limit 1" 2>/dev/null ||
    echo "$NEW_USER")
old_psql() { su-exec postgres psql -h "$SOCKET" -U "$old_user" -d "$NEW_DB" -X -tA -v ON_ERROR_STOP=1 "$@"; }

# Count every table first (nothing else writes to the private server).
counts=/tmp/pg16-upgrade-counts
old_psql -c "select tablename from pg_tables where schemaname = 'public' order by 1" >"$counts.tables"
: >"$counts"
while read -r table; do
    [ -n "$table" ] || continue
    echo "$table $(old_psql -c "select count(*) from public.\"$table\"")" >>"$counts"
done <"$counts.tables"

# Dump, then the checks, in one stream and one transaction. If pg_dump fails,
# a statement that always fails is sent instead of the checks, so nothing is
# committed.
{
    if ! su-exec postgres pg_dump -h "$SOCKET" -U "$old_user" -d "$NEW_DB" --no-owner --no-privileges; then
        echo "do \$\$ begin raise exception 'pg_dump of the old database failed'; end \$\$;"
    fi
    while read -r table rows; do
        echo "do \$\$ begin if (select count(*) from public.\"$table\") <> $rows then raise exception 'row count in $table does not match ($rows before)'; end if; end \$\$;"
    done <"$counts"
} | new_psql --single-transaction -f - >/dev/null

while read -r table rows; do
    say "$table: $rows rows, checked"
done <"$counts"
say "done. The old volume is kept as a backup and can be removed once PC Doctor works."
