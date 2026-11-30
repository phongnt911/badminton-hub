---
name: db-test
description: Chạy runner DB của một ticket Badminton Hub (bh02..bh07) trên PostgreSQL cô lập. Dùng khi đang sửa migration/RPC và cần kiểm nhanh một ticket thay vì toàn bộ.
---

# Chạy runner DB một ticket

Tham số: ticket `bh02`…`bh07` hoặc `all`.

```bash
scripts/dev/setup_db.sh
scripts/dev/db_test.sh <ticket>
```

- Runner nằm ở `docs/reviews/<ticket>/run_*.py`: tạo 2 DB mới (CLEAN và LEGACY có dữ liệu demo cũ), áp **toàn bộ** `supabase/migrations/`, chạy test bằng role `anon`/`authenticated` + auth stub (`request.jwt.claim.sub`).
- JSON kết quả được chuyển vào `build/test-results/`. Khi cần commit làm bằng chứng (thay đổi DB), chạy với `BH_KEEP_RESULTS=1` rồi chuyển JSON vào `docs/reviews/<ticket>/`.
- Thêm test cho ticket mới: tạo `docs/reviews/<ticket>/run_<ticket>_tests.py` theo mẫu `bh07`, rồi thêm vào mảng `RUNNERS` trong `scripts/dev/db_test.sh`.
- Viết test tái hiện lỗi trước khi sửa; kiểm đối chứng âm (test phải FAIL khi bỏ thay đổi).

Đây là kiểm thử SQL/PostgreSQL, không phải HTTP/JWT qua Supabase thật.
