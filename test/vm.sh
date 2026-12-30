#!/usr/bin/env bash
# Runs vm/setup.sh on this machine, in a copy of vm/ on ports of its own, and
# takes one install through its three shapes. Needs Docker, curl and jq.
set -uo pipefail
cd "$(dirname "$0")/.." || exit

export COMPOSE_PROJECT_NAME="${PREFIX:-lyeve-vm-test}"
export HTTP_PORT=4780 HTTPS_PORT=4743 PRIVATE_PORT=4788 LYEVE_SUBNET=10.231.47.0/24
# Caddy signs a .localhost name itself.
DOMAIN=lyeve.localhost
PUBLIC="https://$DOMAIN:$HTTPS_PORT"
PRIVATE="http://localhost:$PRIVATE_PORT"
PASSWORD='Correct-horse-41-staple'
work="$(mktemp -d)"
cp -R vm database "$work/"
cp test/in-memory.compose.yaml "$work/vm/"
export COMPOSE_FILE=compose.yaml:in-memory.compose.yaml
fails=0

cleanup() {
  docker rm -f "$COMPOSE_PROJECT_NAME-other" >/dev/null 2>&1
  (cd "$work/vm" && docker compose --profile '*' down >/dev/null 2>&1)
}
trap cleanup EXIT

is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected $3, got $2"; fails=$((fails + 1)); fi; }
get() { curl -sk -m 20 --resolve "$DOMAIN:$HTTPS_PORT:127.0.0.1" -o "$work/body" -w '%{http_code}' "$@"; }
setup() {
  "$work/vm/setup.sh" "$@" >"$work/out" 2>&1 && return 0
  echo "FAIL  setup.sh $*"; tail -20 "$work/out"; fails=$((fails + 1)); return 1
}
kept() { grep -E '^(DATABASE_URL|DB_PASSWORD|JWT_SECRET|ENCRYPTION_KEY|LYEVE_(AUDIT_HMAC|CONSOLE)_KEY|LYEVE_SETUP_TOKEN)=' "$1" | sha256sum; }
# form <origin> <path> <fields...>: a console form, as a browser on that origin sends it.
form() {
  local origin="$1" path="$2"; shift 2
  get "$origin$path" -H "Origin: $origin" -H 'Accept: application/json' -H 'x-sveltekit-action: true' -c "$work/jar" "$@" >/dev/null
  jq -r .type "$work/body" 2>/dev/null
}

echo "== values setup.sh refuses"
for bad in http://cms.example.com cms.example.com/admin "cms'example.com" 'a b.com'; do
  "$work/vm/setup.sh" --domain "$bad" >/dev/null 2>&1
  is "--domain $bad" "$?:$(ls "$work/vm/.env" 2>/dev/null)" 1:
done

echo "== everything on the server"
if setup --domain "$DOMAIN"; then
  is "the console answers" "$(get "$PUBLIC/setup")" 200
  is "the engine is ready" "$(get "$PUBLIC/readyz")" 200
  token="$(sed -n "s/^LYEVE_SETUP_TOKEN='\(.*\)'/\1/p" "$work/vm/.env")"
  is "the setup form creates the first administrator" \
    "$(form "$PUBLIC" '/setup?/create' -F "setup_token=$token" -F email=admin@example.test \
      -F "password=$PASSWORD" -F "confirm_password=$PASSWORD" -F "confirm=$PASSWORD")" redirect
  is "only its owner reads .env" "$(stat -c %a "$work/vm/.env")" 600
  secrets="$(kept "$work/vm/.env")"
  is "the engine is no superuser in the database" \
    "$(cd "$work/vm" && docker compose exec -T db psql -U postgres -Atc "select rolsuper from pg_roles where rolname = 'lyeve'")" f
fi

echo "== the Content API alone in public"
# Keys a shell happens to export, and a line a person added by hand.
export ENCRYPTION_KEY=0000000000000000000000000000000000000000 DATABASE_URL=postgres://other/db
printf 'MY_NOTE=kept\nLYEVE_LICENSE_KEY="abc"' >>"$work/vm/.env"
if setup --run content; then
  unset ENCRYPTION_KEY DATABASE_URL
  is "a line added by hand stays" "$(grep -c '^MY_NOTE=kept$' "$work/vm/.env")" 1
  is "a last line with no newline is read, without its quotes" "$(grep '^LYEVE_LICENSE_KEY' "$work/vm/.env")" "LYEVE_LICENSE_KEY='abc'"
  is "the file from before is kept" "$(stat -c %a "$work/vm/.env.bak")" 600
  is "the Content API answers" "$(get "$PUBLIC/.well-known/jwks.json")" 200
  is "the Admin API is closed" "$(get "$PUBLIC/api/admin/setup")" 404
  is "the console is closed" "$(get "$PUBLIC/login")" 404
  is "the console answers on the server itself" "$(get "$PRIVATE/login")" 200
  is "the administrator signs in there" "$(form "$PRIVATE" /login -F email=admin@example.test -F "password=$PASSWORD")" redirect
  is "and opens the dashboard" "$(get "$PRIVATE/admin" -b "$work/jar")" 200
  is "no secret changed, whatever the shell exports" "$(kept "$work/vm/.env")" "$secrets"
  is "the private port is on loopback only" "$(cd "$work/vm" && docker compose port proxy 8080)" "127.0.0.1:$PRIVATE_PORT"
fi

echo "== the engine alone"
if setup --run engine; then
  is "the Admin API answers" "$(get "$PUBLIC/api/admin/setup")" 200
  is "no console runs" "$(cd "$work/vm" && docker compose ps -a --services | grep -c console)" 0
fi

echo "== a database elsewhere"
docker run -d --name "$COMPOSE_PROJECT_NAME-other" --network "${COMPOSE_PROJECT_NAME}_default" --tmpfs /var/lib/postgresql/data \
  -e POSTGRES_USER=lyeve -e 'POSTGRES_PASSWORD=p$HOME-4' -e POSTGRES_DB=lyeve postgres:16-alpine >/dev/null
timeout 30 bash -c "until docker exec $COMPOSE_PROJECT_NAME-other psql -U lyeve -c 'select 1' >/dev/null 2>&1; do sleep 1; done"
if setup --database-url "postgres://lyeve:p\$HOME-4@$COMPOSE_PROJECT_NAME-other:5432/lyeve?sslmode=disable"; then
  get "$PUBLIC/api/admin/setup" >/dev/null
  is "the engine starts empty on it" "$(jq -r .setup_required "$work/body")" true
  is "the database on the server is stopped" "$(cd "$work/vm" && docker compose --profile database ps --services --status running | grep -c '^db$')" 0
fi

if [ "$fails" -eq 0 ]; then echo "all checks passed"; else echo "$fails failed"; exit 1; fi
