#!/usr/bin/env bash
# Configures LyEve on this server and starts it. Run it again after a change:
# it keeps every value in .env that no option replaces, and leaves the file from
# before as .env.bak.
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

names=(LYEVE_DOMAIN LYEVE_RUN DATABASE_URL DB_PASSWORD JWT_SECRET ENCRYPTION_KEY
  LYEVE_AUDIT_HMAC_KEY LYEVE_CONSOLE_KEY LYEVE_SETUP_TOKEN LYEVE_LICENSE_KEY CORS_ORIGINS
  RATE_LIMIT_RPS LYEVE_SUBNET HTTP_PORT HTTPS_PORT PRIVATE_PORT)
written=(COMPOSE_PROFILES LYEVE_CONSOLE_URL) # worked out below on every run
others=()

# What .env holds wins over the shell, so a variable the shell happens to export
# never replaces a key. The first run has no file, and takes the shell's values.
if [ -f .env ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    name="${line%%=*}"
    if [[ " ${names[*]} " == *" $name "* ]]; then
      value="${line#*=}"
      case "$value" in \'*\' | \"*\") value="${value:1:-1}" ;; esac
      printf -v "$name" '%s' "$value"
    elif [[ " ${written[*]} " != *" $name "* ]]; then
      others+=("$line")
    fi
  done <.env
fi

while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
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

host='^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?([.][A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$'
if [ -n "${LYEVE_DOMAIN:-}" ] && ! [[ "$LYEVE_DOMAIN" =~ $host && "$LYEVE_DOMAIN" =~ [A-Za-z] ]]; then
  fail "--domain takes a name such as cms.example.com, with no https:// and no path"
fi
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

own_database="postgres://lyeve:$DB_PASSWORD@db:5432/lyeve?sslmode=require"
DATABASE_URL="${DATABASE_URL:-$own_database}"
profiles=()
[ "$DATABASE_URL" = "$own_database" ] && profiles+=(database)
[ "$LYEVE_RUN" != engine ] && profiles+=(console)
COMPOSE_PROFILES="$(IFS=,; echo "${profiles[*]}")"
# Mail links to the console, so it is named only where people can open it.
export LYEVE_CONSOLE_URL=""
[ "$LYEVE_RUN" = console ] && LYEVE_CONSOLE_URL="https://$LYEVE_DOMAIN"

for name in "${names[@]}"; do
  case "${!name:-}" in *\'*) fail "$name holds a ' character. In a URL, write it as %27" ;; esac
done

# Quoted, so Compose does not read a $ in a password as a variable.
umask 077
[ ! -f .env ] || cp .env .env.bak
{
  for name in "${names[@]}" "${written[@]}"; do
    [ -z "${!name:-}" ] || printf "%s='%s'\n" "$name" "${!name}"
  done
  [ ${#others[@]} -eq 0 ] || printf '%s\n' "${others[@]}"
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
