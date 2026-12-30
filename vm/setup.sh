#!/usr/bin/env bash
# Configures LyEve on this server and starts it. Run it again after a change:
# it keeps every secret it wrote before.
#
#   ./setup.sh [--domain NAME] [--run console|engine|content] [--database-url URL]
#
#   --domain        the name people open. Its DNS record has to point at this
#                   server. Left out, the server uses <its address>.sslip.io, a
#                   free name for a trial.
#   --run           console: LyEve Console and both engine APIs (the default)
#                   engine:  both engine APIs, with no console
#                   content: the Content API in public, and the console and the
#                            Admin API through an SSH tunnel only
#   --database-url  a PostgreSQL, MySQL or SQL Server database elsewhere. Left
#                   out, PostgreSQL runs on this server.
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "setup.sh: $1" >&2; exit 1; }

# The file from an earlier run fills in whatever this one leaves out.
if [ -f .env ]; then
  while IFS='=' read -r name value; do
    value="${value#\'}"
    case "$name" in '' | \#*) ;; *) [ -n "${!name:-}" ] || printf -v "$name" '%s' "${value%\'}" ;; esac
  done <.env
fi

while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
  case "$1" in
    --domain) LYEVE_DOMAIN="$2" ;;
    --run) LYEVE_RUN="$2" ;;
    --database-url) DATABASE_URL="$2" ;;
    *) fail "unknown option $1" ;;
  esac
  shift 2
done

command -v docker >/dev/null || fail "Docker is not installed. See https://docs.docker.com/engine/install/"
docker compose version >/dev/null 2>&1 || fail "the Docker Compose plugin is not installed"

LYEVE_RUN="${LYEVE_RUN:-console}"
case "$LYEVE_RUN" in console | engine | content) ;; *) fail "--run takes console, engine or content" ;; esac

if [ -z "${LYEVE_DOMAIN:-}" ]; then
  address="$(curl -4fsS -m 10 https://checkip.amazonaws.com)" || fail "could not read this server's address, so pass --domain"
  LYEVE_DOMAIN="${address//./-}.sslip.io"
fi

random() { openssl rand -hex 32; }
DB_PASSWORD="${DB_PASSWORD:-$(random)}"
JWT_SECRET="${JWT_SECRET:-$(random)}"
ENCRYPTION_KEY="${ENCRYPTION_KEY:-$(random)}"
LYEVE_AUDIT_HMAC_KEY="${LYEVE_AUDIT_HMAC_KEY:-$(random)}"
LYEVE_CONSOLE_KEY="${LYEVE_CONSOLE_KEY:-$(random)}"
LYEVE_SETUP_TOKEN="${LYEVE_SETUP_TOKEN:-$(random)}"

case "${DATABASE_URL:-}" in *\'*) fail "write the ' in the database URL as %27" ;; esac
own_database="postgres://lyeve:$DB_PASSWORD@db:5432/lyeve?sslmode=require"
DATABASE_URL="${DATABASE_URL:-$own_database}"
profiles=()
[ "$DATABASE_URL" = "$own_database" ] && profiles+=(database)
[ "$LYEVE_RUN" != engine ] && profiles+=(console)
COMPOSE_PROFILES="$(IFS=,; echo "${profiles[*]}")"
# Mail links to the console, so it is named only where people can open it.
export LYEVE_CONSOLE_URL=""
[ "$LYEVE_RUN" = console ] && LYEVE_CONSOLE_URL="https://$LYEVE_DOMAIN"

# Quoted, so Compose does not read a $ in a password as a variable.
umask 077
{
  for name in LYEVE_DOMAIN LYEVE_RUN COMPOSE_PROFILES DATABASE_URL DB_PASSWORD JWT_SECRET \
    ENCRYPTION_KEY LYEVE_AUDIT_HMAC_KEY LYEVE_CONSOLE_KEY LYEVE_SETUP_TOKEN LYEVE_CONSOLE_URL \
    LYEVE_LICENSE_KEY CORS_ORIGINS RATE_LIMIT_RPS LYEVE_SUBNET HTTP_PORT HTTPS_PORT PRIVATE_PORT; do
    [ -n "${!name:-}" ] && printf "%s='%s'\n" "$name" "${!name}"
  done
  true
} >.env.new
mv .env.new .env

# Compose leaves a part running when its profile goes away. The database is
# stopped and keeps its data.
case "$COMPOSE_PROFILES" in *console*) ;; *) docker compose --profile console rm -sf console ;; esac
case "$COMPOSE_PROFILES" in *database*) ;; *) docker compose --profile database stop db ;; esac
docker compose up -d --wait

echo
echo "LyEve is running."
case "$LYEVE_RUN" in
  console) echo "  Open       https://$LYEVE_DOMAIN" ;;
  engine) echo "  APIs       https://$LYEVE_DOMAIN/api/v1 and https://$LYEVE_DOMAIN/api/admin" ;;
  content)
    echo "  Public     https://$LYEVE_DOMAIN/api/v1"
    echo "  Console    http://localhost:${PRIVATE_PORT:-8080}, after: ssh -L ${PRIVATE_PORT:-8080}:127.0.0.1:${PRIVATE_PORT:-8080} <user>@<this server>"
    ;;
esac
echo "  Token      sudo grep LYEVE_SETUP_TOKEN $PWD/.env"
echo "The setup page asks for that token when you create the first administrator."
echo "Copy $PWD/.env to a safe place. The stored secrets cannot be read without it."
