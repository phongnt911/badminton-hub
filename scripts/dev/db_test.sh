#!/usr/bin/env bash
# Chạy runner DB. Tham số: all | bh02 | bh03 | ... | bh07 (mặc định all).
# Kết quả JSON chuyển vào build/test-results/ (không làm bẩn docs/reviews);
# đặt BH_KEEP_RESULTS=1 để giữ JSON tại chỗ khi cần commit làm bằng chứng.
set -uo pipefail
source "$(dirname "$0")/common.sh"
cd "$REPO_ROOT"
TARGET="${1:-all}"
declare -a RUNNERS=(
  bh02/run_rls_tests bh02/extended_tests_15ef59b
  bh03/run_bh03_tests bh03/run_bh03_retry_tests
  bh04/run_bh04_tests bh05/run_bh05_tests bh06/run_bh06_tests bh07/run_bh07_tests
)
mkdir -p "$RESULTS_DIR"
fail=0; ran=0
for r in "${RUNNERS[@]}"; do
  [ "$TARGET" = all ] || [ "${r%%/*}" = "$TARGET" ] || continue
  ran=$((ran+1))
  log="$RESULTS_DIR/$(basename "$r").log"
  python3 "docs/reviews/$r.py" >"$log" 2>&1; code=$?
  summary="$(grep -iE 'TỔNG|TOTAL' "$log" | tail -1)"
  printf '%-28s exit=%s  %s\n' "$(basename "$r")" "$code" "$summary"
  [ $code -eq 0 ] || { fail=1; grep -E '^FAIL' "$log" | head -20; }
done
[ $ran -gt 0 ] || { echo "Không có runner cho '$TARGET'" >&2; exit 2; }
if [ "${BH_KEEP_RESULTS:-0}" != 1 ]; then
  git ls-files --others --exclude-standard docs/reviews | grep -E '\.json$' | while read -r f; do mv "$f" "$RESULTS_DIR/"; done
fi
echo "Log/JSON: $RESULTS_DIR (mode $BH_DB_MODE)"
exit $fail
