# Badminton Hub

Ứng dụng Flutter + Supabase cho cộng đồng cầu lông Nha Trang: quản lý CLB và buổi chơi (đăng ký, điểm danh, chốt phí, thu tiền bằng QR, sổ quỹ), sau đó là thành tích trận, danh sách CLB/tuyển vãng lai, shop/ưu đãi và affiliate.

- **Trạng thái hiện tại:** [docs/STATUS.md](docs/STATUS.md)
- **Bản đồ tài liệu:** [docs/00_START_HERE.md](docs/00_START_HERE.md)
- **Quy trình cho AI/người đóng góp:** [AGENTS.md](AGENTS.md)

## Chạy dự án

Cần Flutter tương thích `pubspec.yaml` (đã kiểm với Flutter 3.47.7 / Dart 3.13.5).

```bash
flutter pub get
```

```bash
flutter run -d chrome --dart-define=APP_ENV=dev --dart-define=SUPABASE_URL=https://your-project.supabase.co --dart-define=SUPABASE_ANON_KEY=your-anon-key
```

Không có kết nối mặc định: bắt buộc `APP_ENV` (dev/staging/prod/test), URL và anon key qua `--dart-define`; project production chỉ chấp nhận `APP_ENV=prod`, test chỉ chấp nhận URL local. Chia sẻ link trên mobile cần thêm `--dart-define=APP_BASE_URL=https://<domain-web>`; hosting web cần fallback về `index.html`. Script đọc nhanh Supabase: `dart run scripts/supabase_client.dart ping|query <bảng>|info` (cần biến môi trường `SUPABASE_URL`, `SUPABASE_ANON_KEY`).

## Kiểm thử

```bash
scripts/dev/check_all.sh
```

Chạy `flutter analyze`, `flutter test` và toàn bộ runner DB (BH-02..07) trên PostgreSQL cô lập với auth stub. Cần PostgreSQL: Docker (`scripts/dev/setup_db.sh docker`) hoặc PostgreSQL cài sẵn (`scripts/dev/setup_db.sh local`). CI GitHub Actions chạy cùng các bước này trên mỗi push/PR. Kết quả DB local không thay cho kiểm thử HTTP/JWT trên Supabase thật.

Migration nằm ở `supabase/migrations/` và mới được kiểm trên PostgreSQL cô lập; **không tự apply lên staging/production**. SQL trong `docs/archive/` là legacy, không chạy.

## Dùng với Claude Code

Skill trong `.claude/skills/`: `setup-dev`, `check`, `db-test`, `run-app`, `handoff`. Ví dụ gõ `/check` để chạy toàn bộ kiểm thử.
