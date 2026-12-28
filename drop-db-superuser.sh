#!/bin/bash
# For an install from before new installs got a non-superuser app role:
# the app's role was the database cluster's bootstrap superuser, which
# can't stop being one. This renames that role to `postgres` (the
# cluster's superuser from now on, as on a new install), makes a new app
# role under the old name with the same password and no SUPERUSER,
# CREATEDB, CREATEROLE, REPLICATION or BYPASSRLS, and hands it the
# database, its public schema and everything in it. A hole at the SQL
# level then can't run programs in the db container (COPY ... TO PROGRAM)
# or read its files.
#
# Run it with everything but the database stopped, after a backup:
#   ./backup.sh && docker compose stop && docker compose start db
#   ./drop-db-superuser.sh && docker compose up -d
# Running it again does nothing once the app role isn't a superuser.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

APP_ROLE="${APP_ROLE:-codereview}"
DB="${DB:-codereview}"
# DB_EXEC: how to run a command in the database container.
read -r -a db_exec <<< "${DB_EXEC:-docker compose exec -T db}"
psql() { "${db_exec[@]}" psql -v ON_ERROR_STOP=1 -At "$@"; }

# Connect as whichever exists: the app role on an old install, postgres
# once this has run.
who="$APP_ROLE"
psql -U "$who" -d "$DB" -c 'SELECT 1' >/dev/null 2>&1 || who=postgres
if ! super=$(psql -U "$who" -d "$DB" -c "SELECT rolsuper FROM pg_roles WHERE rolname = '$APP_ROLE'"); then
  echo "Can't reach the database (is the db container up?)." >&2
  exit 1
fi
if [ "$super" != "t" ]; then
  echo "$APP_ROLE isn't a superuser: nothing to do."
  exit 0
fi
others=$(psql -U "$who" -d "$DB" -c "SELECT count(*) FROM pg_stat_activity WHERE datname IS NOT NULL AND pid <> pg_backend_pid() AND backend_type = 'client backend'")
if [ "$others" != "0" ]; then
  echo "$others other connection(s) to the database: stop everything but the database first." >&2
  exit 1
fi
if [ "$(psql -U "$who" -d "$DB" -c "SELECT count(*) FROM pg_roles WHERE rolname = 'postgres'")" != "0" ]; then
  echo "A role named postgres already exists; this script expects the app role to be the only superuser." >&2
  exit 1
fi
pw=$("${db_exec[@]}" sh -c 'printf %s "$POSTGRES_PASSWORD"')
tmp="veira_tmp_$$"

# A role of its own does the renaming: a session can't rename its own role.
psql -U "$APP_ROLE" -d "$DB" -v tmp="$tmp" <<'SQL' >/dev/null
CREATE ROLE :"tmp" SUPERUSER LOGIN;
SQL
psql -U "$tmp" -d "$DB" -v app="$APP_ROLE" -v db="$DB" -v pw="$pw" <<'SQL'
ALTER ROLE :"app" RENAME TO postgres;
ALTER ROLE postgres PASSWORD :'pw';
CREATE ROLE :"app" LOGIN PASSWORD :'pw' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER DATABASE :"db" OWNER TO :"app";
ALTER SCHEMA public OWNER TO :"app";
SELECT set_config('veira.app', :'app', false);
DO $$
DECLARE
  app text := current_setting('veira.app');
  r record;
BEGIN
  -- Tables, views and the like (a table's own sequences go with it).
  FOR r IN SELECT c.oid::regclass AS obj, c.relkind FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname = 'public' AND c.relkind IN ('r','p','v','m','f')
             AND pg_get_userbyid(c.relowner) = 'postgres' LOOP
    EXECUTE format('ALTER %s %s OWNER TO %I',
      CASE r.relkind WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' WHEN 'f' THEN 'FOREIGN TABLE' ELSE 'TABLE' END, r.obj, app);
  END LOOP;
  -- Sequences no table owns.
  FOR r IN SELECT c.oid::regclass AS obj FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname = 'public' AND c.relkind = 'S' AND pg_get_userbyid(c.relowner) = 'postgres'
             AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype IN ('a','i')) LOOP
    EXECUTE format('ALTER SEQUENCE %s OWNER TO %I', r.obj, app);
  END LOOP;
  -- Functions and procedures.
  FOR r IN SELECT p.oid::regprocedure AS obj, p.prokind FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'public' AND pg_get_userbyid(p.proowner) = 'postgres' LOOP
    EXECUTE format('ALTER %s %s OWNER TO %I', CASE r.prokind WHEN 'p' THEN 'PROCEDURE' ELSE 'FUNCTION' END, r.obj, app);
  END LOOP;
  -- Enum, domain and composite types of their own (not a table's row type).
  FOR r IN SELECT t.oid::regtype AS obj FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
           WHERE n.nspname = 'public' AND t.typtype IN ('e','d','c') AND pg_get_userbyid(t.typowner) = 'postgres'
             AND (t.typrelid = 0 OR (SELECT relkind FROM pg_class WHERE oid = t.typrelid) = 'c') LOOP
    EXECUTE format('ALTER TYPE %s OWNER TO %I', r.obj, app);
  END LOOP;
END $$;
SQL
psql -U postgres -d "$DB" -v tmp="$tmp" <<'SQL' >/dev/null
DROP ROLE :"tmp";
SQL
echo "Done: $APP_ROLE owns database $DB and isn't a superuser; postgres is the cluster's superuser."
