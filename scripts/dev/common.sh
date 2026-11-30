#!/usr/bin/env bash
# Biến dùng chung cho các script dev. source file này, không chạy trực tiếp.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export BH02_TEST_CONTAINER="${BH02_TEST_CONTAINER:-bh02-test-postgres}"
# BH_DB_MODE=docker: runner gọi `docker exec` vào container test.
# BH_DB_MODE=local : dùng PostgreSQL có sẵn qua shim (PGHOST, mặc định socket /tmp).
if [ -z "${BH_DB_MODE:-}" ]; then
  if docker info >/dev/null 2>&1; then BH_DB_MODE=docker; else BH_DB_MODE=local; fi
fi
export BH_DB_MODE
export PGHOST="${PGHOST:-/tmp}"
if [ "$BH_DB_MODE" = local ]; then
  export PATH="$REPO_ROOT/scripts/dev/shim:$PATH"
fi
RESULTS_DIR="${BH_RESULTS_DIR:-$REPO_ROOT/build/test-results}"
