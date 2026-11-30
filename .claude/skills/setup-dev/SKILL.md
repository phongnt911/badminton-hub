---
name: setup-dev
description: Cài môi trường phát triển Badminton Hub (Flutter SDK, package, PostgreSQL cô lập cho runner DB). Dùng khi checkout mới, container cloud mới, hoặc khi flutter/psql/Docker chưa có.
---

# Cài môi trường Badminton Hub

1. **Flutter.** Kiểm `flutter --version`. Nếu thiếu, cài đúng bản đã kiểm 3.47.7 (Dart 3.13.5):
   ```bash
   curl -sSfL -o /tmp/flutter.tar.xz https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.47.7-stable.tar.xz
   tar xf /tmp/flutter.tar.xz -C /opt && rm /tmp/flutter.tar.xz
   git config --global --add safe.directory /opt/flutter
   export PATH=/opt/flutter/bin:$PATH
   ```
   Trên macOS/Windows: hướng dẫn người dùng cài Flutter theo trang chính thức, không tự tải binary Linux.
2. `flutter pub get` tại gốc repo.
3. **PostgreSQL cho runner DB:** `scripts/dev/setup_db.sh` tự chọn `docker` nếu Docker daemon chạy được, ngược lại `local` (cần `/usr/lib/postgresql/*/bin` hoặc `pg_ctl` trên PATH). Ép chế độ: `scripts/dev/setup_db.sh docker|local`.
4. Báo lại: phiên bản Flutter, chế độ DB, phần nào không cài được (ghi NOT RUN, không dùng Supabase production để thay).

Không cấu hình Supabase thật, không ghi anon key/secret vào repo.
