---
name: handoff
description: Viết bàn giao ticket Badminton Hub theo quy trình gọn (≤1 trang) và cập nhật docs/STATUS.md thành "Chờ review". Dùng khi người triển khai hoàn tất một ticket hoặc vòng sửa review.
---

# Bàn giao ticket

1. Chạy skill `check` trên commit cuối; mọi bước phải xanh (hoặc ghi lý do NOT RUN).
2. Viết `docs/reviews/<ticket>/handoff.md`:
   ```markdown
   # Bàn giao <TICKET> — Chờ review
   Ngày, nhánh, base SHA, **tested SHA** (code/test/migration).
   ## Phạm vi
   Đã làm gì (gạch đầu dòng), file chính, migration/RPC mới.
   ## Kiểm thử
   | Lệnh | Kết quả |  (analyze, flutter test N/N, từng runner DB PASS/TOTAL, chế độ DB)
   ## NOT RUN / giới hạn
   ## Reviewer cần xem
   ## Câu hỏi cho chủ dự án
   ```
   Chỉ lưu JSON/log vào `docs/reviews/<ticket>/evidence_<sha>/` khi ticket đổi DB (`BH_KEEP_RESULTS=1`; log cần `git add -f` vì `*.log` bị ignore).
3. Sửa **một dòng** của ticket trong `docs/STATUS.md` → "Chờ review" + link handoff; cập nhật mục "Đang ở đâu". Không sửa trạng thái ở tài liệu khác.
4. Mức review: đụng tiền/quyền/RLS/RPC/migration/slot → ghi "cần reviewer độc lập"; chỉ UI/tài liệu → "chủ dự án xem nhanh".
5. Commit, push nhánh, báo cáo ngắn bằng tiếng Việt. Không ghi Đạt.
