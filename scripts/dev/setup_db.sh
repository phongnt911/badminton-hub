#!/usr/bin/env bash
# Dựng PostgreSQL cô lập cho runner DB. Không kết nối Supabase thật.
#   scripts/dev/setup_db.sh docker   # container tmpfs, không mạng
#   scripts/dev/setup_db.sh local    # PostgreSQL cài sẵn (initdb vào BH_PGDATA, socket /tmp)
set -euo pipefail
source "$(dirname "$0")/common.sh"
MODE="${1:-$BH_DB_MODE}"

create_roles() {
  "$@" -U postgres -v ON_ERROR_STOP=1 -qc "DO \$\$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  END \$\$;"
}

if [ "$MODE" = docker ]; then
  if ! docker ps --format '{{.Names}}' | grep -qx "$BH02_TEST_CONTAINER"; then
    docker run -d --name "$BH02_TEST_CONTAINER" --network none --tmpfs /var/lib/postgresql/data \
      -e POSTGRES_HOST_AUTH_METHOD=trust postgres:16 >/dev/null
  fi
  until docker exec "$BH02_TEST_CONTAINER" pg_isready -U postgres >/dev/null 2>&1; do sleep 1; done
  create_roles docker exec -i "$BH02_TEST_CONTAINER" psql
  echo "PostgreSQL Docker sẵn sàng: container $BH02_TEST_CONTAINER"
  exit 0
fi

# local
if pg_isready -h "$PGHOST" -U postgres >/dev/null 2>&1; then
  create_roles psql -h "$PGHOST"
  echo "PostgreSQL local đã chạy tại $PGHOST"; exit 0
fi
BIN="$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1 || true)"
[ -n "$BIN" ] || BIN="$(dirname "$(command -v pg_ctl || true)")"
[ -x "$BIN/pg_ctl" ] || { echo "Không tìm thấy pg_ctl/initdb. Cài PostgreSQL hoặc dùng mode docker." >&2; exit 1; }
PGDATA_DIR="${BH_PGDATA:-/var/lib/bh-pgdata}"
RUN=(bash -c)
if [ "$(id -u)" = 0 ]; then
  id postgres >/dev/null 2>&1 || useradd -m postgres
  RUN=(su postgres -c)
fi
if [ ! -f "$PGDATA_DIR/PG_VERSION" ]; then
  mkdir -p "$PGDATA_DIR"; [ "$(id -u)" = 0 ] && chown postgres "$PGDATA_DIR"; chmod 700 "$PGDATA_DIR"
  "${RUN[@]}" "$BIN/initdb -D $PGDATA_DIR -A trust -U postgres >/dev/null"
fi
"${RUN[@]}" "$BIN/pg_ctl -D $PGDATA_DIR -o '-k $PGHOST -c listen_addresses= -c max_connections=200' -l $PGDATA_DIR/log -w start >/dev/null"
create_roles psql -h "$PGHOST"
echo "PostgreSQL local sẵn sàng: data $PGDATA_DIR, socket $PGHOST"
