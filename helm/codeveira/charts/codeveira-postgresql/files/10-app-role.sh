#!/bin/sh
# Runs once, when the postgres container starts on an empty data directory
# (a new install). POSTGRES_USER is the cluster's superuser; the app gets a
# role of its own, APP_DB_USER, with the same password, that owns the
# database and nothing more -- no SUPERUSER, so a hole at the SQL level
# can't run programs in this container (COPY ... TO PROGRAM) or read its
# files. An install from before this keeps its superuser app role.
set -eu
psql -v ON_ERROR_STOP=1 -v app="$APP_DB_USER" -v pw="$POSTGRES_PASSWORD" -v db="$POSTGRES_DB" \
  --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<'SQL'
CREATE ROLE :"app" LOGIN PASSWORD :'pw' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER DATABASE :"db" OWNER TO :"app";
ALTER SCHEMA public OWNER TO :"app";
SQL
