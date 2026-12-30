#!/usr/bin/env bash
# Runs container/ in each of its shapes against a throwaway Postgres and checks
# what a visitor, an editor and a site would do with it. Needs Docker, curl and
# jq. Prints one line per check and exits 1 when any fails.
#
#   test/container.sh            build and test
#   PREFIX=name test/container.sh   name the containers, for two runs at once
set -uo pipefail
cd "$(dirname "$0")/.." || exit

PREFIX="${PREFIX:-lyeve-container-test}"
IMAGE="$PREFIX:local"
NET="$PREFIX-net"
HOST=cms.example.test
PASSWORD='Correct-horse-41-staple'
SECRET="$(openssl rand -base64 32)"
work="$(mktemp -d)"
fails=0

cleanup() {
  docker ps -aq --filter "name=^$PREFIX-" | xargs -r docker rm -f >/dev/null 2>&1
  docker network rm "$NET" >/dev/null 2>&1
}
trap cleanup EXIT
cleanup

ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1: $2"; fails=$((fails + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected $3, got $2"; fi; }

# start <name> <docker args...>: one LyEve container on a free local port.
start() {
  local name="$PREFIX-$1"; shift
  docker run -d --name "$name" --network "$NET" -p 127.0.0.1::8080 --memory 512m \
    -e "LYEVE_SECRET=$SECRET" -e "PUBLIC_URL=https://$HOST" "$@" "$IMAGE" >/dev/null
}
port() { docker port "$PREFIX-$1" 8080 | head -1 | sed 's/.*://'; }
db() { echo "postgres://lyeve:lyeve-test@$PREFIX-db:5432/$1?sslmode=disable"; }
# call <name> <path> [curl args]: the request as the host's load balancer sends it.
call() {
  local p; p="$(port "$1")"; local path="$2"; shift 2
  curl -sS -m 20 -H "Host: $HOST" -H "Origin: https://$HOST" "$@" "http://127.0.0.1:$p$path"
}
code() { call "$@" -o /dev/null -w '%{http_code}'; }
ready() {
  for _ in $(seq 60); do
    [ "$(code "$1" /readyz 2>/dev/null)" = 200 ] && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$PREFIX-$1")" = true ] || break
    sleep 1
  done
  bad "$1 becomes ready" "it stopped, or /readyz gave no 200 in 60 seconds"
  docker logs "$PREFIX-$1" 2>&1 | tail -20
  return 1
}
# limited <name> <check> [curl args]: 25 quick requests, of which some have to
# answer 429. An N in an argument becomes the request's number.
limited() {
  local name="$1" what="$2" n=0 i; shift 2
  for i in $(seq 25); do [ "$(code "$name" /.well-known/jwks.json "${@//N/$i}")" = 429 ] && n=$((n + 1)); done
  if [ "$n" -gt 0 ]; then ok "$what ($n of 25)"; else bad "$what" "no 429 in 25 requests"; fi
}
token_of() { docker logs "$PREFIX-$1" 2>&1 | sed -n 's/.*setup_token=\([0-9a-f]*\).*/\1/p' | tail -1; }

docker build -q -t "$IMAGE" container >/dev/null || { echo "the image does not build"; exit 1; }
docker network create "$NET" >/dev/null
docker build -q -t "$IMAGE-db" database >/dev/null || { echo "the database image does not build"; exit 1; }
docker run -d --name "$PREFIX-db" --network "$NET" --tmpfs /var/lib/postgresql/data \
  -e POSTGRES_PASSWORD=lyeve-test "$IMAGE-db" >/dev/null
for _ in $(seq 30); do
  docker exec "$PREFIX-db" pg_isready -qh 127.0.0.1 -U lyeve -d lyeve && break
  sleep 1
done
for name in engine content; do
  docker exec "$PREFIX-db" psql -qU postgres -c "create database $name owner lyeve"
done

start console -e "DATABASE_URL=$(db lyeve)"
start engine -e "DATABASE_URL=$(db engine)" -e LYEVE_RUN=engine -e RATE_LIMIT_RPS=3 -e RATE_LIMIT_BURST=3
start content -e "DATABASE_URL=$(db content)" -e LYEVE_RUN=content -e RATE_LIMIT_RPS=3 -e RATE_LIMIT_BURST=3 \
  -e CLIENT_IP_HEADER=Fly-Client-IP

echo "== engine and console"
if ready console; then
  is "a new install sends a visitor to the setup page" \
    "$(call console / -o /dev/null -w '%{redirect_url}' | sed 's#^[a-z]*://[^/]*##')" /setup
  is "the setup page answers" "$(code console /setup)" 200
  is "the setup form creates the first administrator" \
    "$(call console '/setup?/create' -o "$work/create.json" -w '%{http_code}' -c "$work/jar" \
      -H 'Accept: application/json' -H 'x-sveltekit-action: true' \
      -F "setup_token=$(token_of console)" -F email=admin@example.test \
      -F "password=$PASSWORD" -F "confirm_password=$PASSWORD" -F "confirm=$PASSWORD" \
      | tr -d '\n')$(jq -r '"-" + .type' "$work/create.json" 2>/dev/null)" "200-redirect"
  call console /api/v1/auth/token -H 'Content-Type: application/json' \
    -d "{\"email\":\"admin@example.test\",\"password\":\"$PASSWORD\"}" >"$work/token.json"
  token="$(jq -r '.token // .access_token // empty' "$work/token.json")"
  if [ -n "$token" ]; then ok "the administrator signs in through the API"; else bad "the administrator signs in through the API" "$(head -c 300 "$work/token.json")"; fi
  is "a content type is created" \
    "$(call console /api/admin/schemas -o "$work/schema.json" -w '%{http_code}' -H "Authorization: Bearer $token" \
      -H 'Content-Type: application/json' \
      -d '{"name":"note","fields":[{"name":"title","field_type":"text","required":true}]}')" 200
  kid="$(call console /.well-known/jwks.json | jq -r '.keys[0].kid')"

  # A host with no disk starts each deploy from the image alone.
  docker rm -f "$PREFIX-console" >/dev/null
  start console -e "DATABASE_URL=$(db lyeve)"
  if ready console; then
    is "the signing key survives a deploy with no disk" "$(call console /.well-known/jwks.json | jq -r '.keys[0].kid')" "$kid"
    is "a session from before the deploy still works" "$(code console /api/admin/schemas/note -H "Authorization: Bearer $token")" 200
    is "the console page answers a signed-out visitor" "$(code console /login)" 200
  fi
  docker exec "$PREFIX-console" sh -c 'cat /var/lib/lyeve/jwt_key.json' | jq -r .kid >"$work/kid"
  changed="$(docker run --rm --network "$NET" --entrypoint sh -e "LYEVE_SECRET=$SECRET" -e DATABASE_URL=postgres://nobody@127.0.0.1:1/x "$IMAGE" -c '
    timeout 3 node /opt/lyeve/start.mjs >/dev/null 2>&1; cat /var/lib/lyeve/jwt_key.json
    LYEVE_SECRET="another-$LYEVE_SECRET" timeout 3 node /opt/lyeve/start.mjs >/dev/null 2>&1; cat /var/lib/lyeve/jwt_key.json' | jq -r .kid)"
  is "the same secret makes the same key" "$(echo "$changed" | head -1)" "$(cat "$work/kid")"
  is "another secret replaces the key on a disk" "$(echo "$changed" | sort -u | wc -l)" 2
  is "the engine does not run as root" \
    "$(docker exec "$PREFIX-console" sh -c 'for p in /proc/[0-9]*; do case "$(tr "\0" " " <"$p/cmdline")" in /opt/lyeve/lyeve*) awk "/^Uid/{print \$2}" "$p/status";; esac; done')" 65532
  echo "      memory after start: $(docker stats --no-stream --format '{{.MemUsage}}' "$PREFIX-console")"
fi

echo "== engine alone"
if ready engine; then
  is "the Admin API answers" "$(code engine /api/admin/setup -H 'X-Forwarded-For: 203.0.113.1')" 200
  is "no console answers" "$(code engine /setup -H 'X-Forwarded-For: 203.0.113.1')" 404
  limited engine "one busy visitor is limited" -H 'X-Forwarded-For: 203.0.113.7'
  is "another visitor is not" "$(code engine /.well-known/jwks.json -H 'X-Forwarded-For: 203.0.113.8')" 200
  limited engine "a made-up X-Forwarded-For does not escape the limit" -H 'X-Forwarded-For: 198.51.100.N, 203.0.113.9'
fi

echo "== Content API alone"
n=20
if ready content; then
  is "the Content API answers" "$(code content /.well-known/jwks.json -H 'Fly-Client-IP: 203.0.113.1')" 200
  # Fly.io, Render and DigitalOcean put a public address of their own last.
  hop='X-Forwarded-For: 203.0.113.7, 66.241.124.1'
  limited content "behind a public proxy, one busy visitor is limited" -H 'Fly-Client-IP: 203.0.113.7' -H "$hop"
  is "behind a public proxy, another visitor is not" \
    "$(code content /.well-known/jwks.json -H 'Fly-Client-IP: 203.0.113.8' -H "$hop")" 200
  for path in /api/admin/setup /api/admin /api//admin/setup /api/%61dmin/setup /API/admin/setup /api/v1/../admin/setup; do
    got="$(code content "$path" --path-as-is -H "Fly-Client-IP: 203.0.113.$((n += 1))")"
    case "$got" in 401 | 404) ok "the Admin API is closed at $path ($got)" ;; *) bad "the Admin API is closed at $path" "$got" ;; esac
  done
fi

echo "== the bundled database"
is "the engine's user is no superuser" "$(docker exec "$PREFIX-db" psql -U postgres -Atc "select rolsuper from pg_roles where rolname = 'lyeve'")" f
is "nobody signs in as postgres over the network" \
  "$(docker exec -e PGPASSWORD=lyeve-test "$PREFIX-db" psql -h "$PREFIX-db" -U postgres -Atc 'select 1' 2>/dev/null | grep -c 1)" 0

echo "== a wrong setup says so"
said() { docker run --rm --network "$NET" "${@:2}" "$IMAGE" 2>&1 | grep -c "$1"; }
is "no database" "$(said 'DATABASE_URL is not set' -e "LYEVE_SECRET=$SECRET")" 1
is "no secret" "$(said 'Set LYEVE_SECRET' -e DATABASE_URL=postgres://x)" 1
is "an unknown LYEVE_RUN" "$(said 'Set it to console, engine or content' -e LYEVE_RUN=all)" 1
docker exec "$PREFIX-console" sh -c 'kill -9 $(pidof caddy)'
is "a program that dies stops the container" "$(timeout 30 docker wait "$PREFIX-console")" 1

if [ "$fails" -eq 0 ]; then echo "all checks passed"; else echo "$fails failed"; exit 1; fi
