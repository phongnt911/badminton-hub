#!/usr/bin/env bash
# Chạy app Flutter web. Cần SUPABASE_URL và SUPABASE_ANON_KEY (anon key public, không dùng service-role).
#   SUPABASE_URL=... SUPABASE_ANON_KEY=... scripts/dev/run_app.sh [chrome|web-server]
set -euo pipefail
source "$(dirname "$0")/common.sh"
cd "$REPO_ROOT"
: "${SUPABASE_URL:?Thiếu SUPABASE_URL}"; : "${SUPABASE_ANON_KEY:?Thiếu SUPABASE_ANON_KEY}"
DEVICE="${1:-web-server}"
ARGS=(--dart-define=APP_ENV="${APP_ENV:-dev}" --dart-define=SUPABASE_URL="$SUPABASE_URL" --dart-define=SUPABASE_ANON_KEY="$SUPABASE_ANON_KEY")
[ -n "${APP_BASE_URL:-}" ] && ARGS+=(--dart-define=APP_BASE_URL="$APP_BASE_URL")
if [ "$DEVICE" = web-server ]; then
  exec flutter run -d web-server --web-port "${PORT:-8080}" --web-hostname 0.0.0.0 "${ARGS[@]}"
fi
exec flutter run -d "$DEVICE" "${ARGS[@]}"
