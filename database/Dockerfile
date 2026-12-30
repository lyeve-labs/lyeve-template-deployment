# PostgreSQL for LyEve, with a user for the engine that owns its own database
# and nothing else. Set POSTGRES_PASSWORD, and mount a disk at
# /var/lib/postgresql/data.
FROM postgres:16-alpine
# A new disk can hold a lost+found folder, and PostgreSQL wants an empty one.
ENV PGDATA=/var/lib/postgresql/data/pgdata
COPY create-user.sh /docker-entrypoint-initdb.d/
HEALTHCHECK --interval=5s --timeout=5s --retries=20 \
    CMD pg_isready -q -h 127.0.0.1 -U lyeve -d lyeve
