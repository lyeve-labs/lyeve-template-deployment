# LyEve in one container: the engine, LyEve Console and a proxy that puts
# both engine APIs and the console on one port. Hosts that publish a single
# port per service can run it as it is.
#
# The two LyEve tags below are the releases a deploy of this repository runs.
FROM ghcr.io/lyeve-labs/lyeve-core:0.70.0@sha256:af570758afb3388902997dc22990cdffddaf6b5bd43c4db6275f78caee20587d AS engine
FROM caddy:2.11.4-alpine@sha256:6aeddd44c3078b0f9a35206472a11420648a79c184603ef95957d0a20044cb2b AS proxy

FROM ghcr.io/lyeve-labs/lyeve-console:0.36.0@sha256:d2d9e051141730596cd3c3deb7907515704b4995124057f4fe46f7da717a2ea9
USER root
COPY --from=engine /app/lyeve /opt/lyeve/lyeve
COPY --from=engine /app/migrations /opt/lyeve/migrations
COPY --from=engine /usr/share/doc/lyeve /usr/share/doc/lyeve
COPY --from=proxy /usr/bin/caddy /usr/local/bin/caddy
COPY Caddyfile start.mjs /opt/lyeve/

# The signing key and uploaded media. Mount a disk here to keep both.
RUN install -d -m 0700 -o 65532 -g 65532 /var/lib/lyeve

ENV PORT=8080
EXPOSE 8080

# It starts as root to hand a mounted disk to the engine's user, then runs
# each program under a user of its own.
HEALTHCHECK --interval=15s --timeout=5s --start-period=60s --retries=3 \
    CMD wget -q -O /dev/null "http://127.0.0.1:$PORT/readyz" || exit 1
ENTRYPOINT ["node", "/opt/lyeve/start.mjs"]
CMD []
