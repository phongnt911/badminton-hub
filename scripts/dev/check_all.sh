#!/usr/bin/env bash
# Cổng trước khi bàn giao: flutter analyze + flutter test + toàn bộ runner DB.
# BH_SKIP_DB=1 để bỏ DB (ghi rõ NOT RUN trong bàn giao).
set -uo pipefail
source "$(dirname "$0")/common.sh"
cd "$REPO_ROOT"
mkdir -p "$RESULTS_DIR"
status=0
echo "== HEAD $(git rev-parse --short HEAD) $( [ -n "$(git status --porcelain)" ] && echo '(worktree có thay đổi chưa commit)')"
echo "== flutter analyze"
flutter analyze --no-pub >"$RESULTS_DIR/analyze.log" 2>&1 || status=1
tail -1 "$RESULTS_DIR/analyze.log"
echo "== flutter test"
flutter test --no-pub >"$RESULTS_DIR/flutter.log" 2>&1 || status=1
tail -1 "$RESULTS_DIR/flutter.log"
if [ "${BH_SKIP_DB:-0}" = 1 ]; then
  echo "== DB: NOT RUN (BH_SKIP_DB=1)"
else
  echo "== DB runners"
  "$(dirname "$0")/setup_db.sh" >/dev/null || { echo "Không dựng được PostgreSQL"; exit 1; }
  "$(dirname "$0")/db_test.sh" all || status=1
fi
[ $status -eq 0 ] && echo "== KẾT QUẢ: XANH" || echo "== KẾT QUẢ: CÓ LỖI"
exit $status
