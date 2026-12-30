#!/bin/sh
# Runs once, when the database is first created. The engine signs in as lyeve
# with POSTGRES_PASSWORD. The superuser loses its password, so it signs in from
# inside the container only.
set -e
psql -v ON_ERROR_STOP=1 -v password="$POSTGRES_PASSWORD" --username "$POSTGRES_USER" --dbname postgres <<'SQL'
CREATE ROLE lyeve LOGIN PASSWORD :'password';
CREATE DATABASE lyeve OWNER lyeve;
ALTER ROLE CURRENT_USER PASSWORD NULL;
SQL
