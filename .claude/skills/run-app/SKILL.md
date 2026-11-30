---
name: run-app
description: Chạy app Flutter Badminton Hub trên web (hoặc thiết bị) với cấu hình Supabase qua dart-define. Dùng khi cần xem giao diện, chụp màn hình hoặc thử luồng thật.
---

# Chạy app

1. Cần `SUPABASE_URL` và `SUPABASE_ANON_KEY` của project **dev/staging** (anon key public). Nếu người dùng chưa cung cấp, hỏi; không dùng production để thử, không dùng service-role, không ghi key vào repo.
2. Chạy:
   ```bash
   SUPABASE_URL=... SUPABASE_ANON_KEY=... scripts/dev/run_app.sh web-server   # mở http://localhost:8080
   SUPABASE_URL=... SUPABASE_ANON_KEY=... scripts/dev/run_app.sh chrome
   ```
   Tùy chọn: `APP_ENV` (mặc định dev), `APP_BASE_URL` (link chia sẻ trên mobile), `PORT`.
3. Trong container cloud: chạy `web-server` ở chế độ nền, dùng Playwright có sẵn để mở trang và chụp màn hình.
4. Không có Supabase dev: app chỉ hiện lỗi cấu hình. Khi đó dùng widget test (`flutter test test/screens/...`) để kiểm UI và báo phần chưa chạy được.
