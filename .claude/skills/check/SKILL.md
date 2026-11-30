---
name: check
description: Chạy toàn bộ cổng kiểm thử Badminton Hub (flutter analyze, flutter test, runner DB BH-02..07) và tóm tắt kết quả. Dùng trước khi bàn giao, sau khi sửa code/migration, hoặc khi được hỏi "test có xanh không".
---

# Chạy toàn bộ kiểm thử

1. Nếu `flutter` hoặc PostgreSQL chưa có, chạy skill `setup-dev` trước.
2. Chạy (mất vài phút, nên chạy nền):
   ```bash
   scripts/dev/check_all.sh
   ```
   `BH_SKIP_DB=1` để bỏ DB khi chỉ đổi UI/tài liệu — khi đó ghi DB là NOT RUN.
3. Log ở `build/test-results/` (`analyze.log`, `flutter.log`, `<runner>.log`, JSON kết quả).
4. Báo cáo bằng tiếng Việt, đúng số thật: SHA, analyze, số Flutter test PASS/FAIL, từng runner DB PASS/TOTAL, chế độ DB (docker/local), và các dòng FAIL nếu có. Nếu worktree có thay đổi chưa commit thì nói rõ kết quả không gắn với một SHA.

Không sửa test để cho xanh; test FAIL thì tìm nguyên nhân hoặc báo lại.
