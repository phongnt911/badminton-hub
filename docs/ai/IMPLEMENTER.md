# Vai trò: người triển khai

Đọc AGENTS.md, docs/STATUS.md, docs/04_LLM_RULES.md và mục ticket trong docs/09 trước khi làm.

## Làm một ticket
1. Tạo nhánh `feat/<ticket>-<tên>` từ main mới nhất (cloud: nhánh `claude/*` được giao). Nêu phạm vi và file sẽ sửa.
2. Kiểm code/schema có thật trước; phần đã có thì giữ, chỉ bổ sung phần thiếu. Đổi DB = forward migration mới + test trong runner DB của ticket (`docs/reviews/<ticket>/run_<ticket>_tests.py`).
3. Commit theo lớp: DB → model/repository/provider → UI. Bàn giao khi tính năng chạy được từ DB tới UI (hoặc khi chủ dự án giao một lớp riêng).
4. Chạy `scripts/dev/check_all.sh` (skill `check`). Phải xanh. Kiểm thêm loading/error/empty/submitting và dữ liệu user khác.
5. Viết `docs/reviews/<ticket>/handoff.md` (skill `handoff`), đặt **Chờ review** trong docs/STATUS.md. Không ghi Đạt.
6. Báo cáo ngắn bằng tiếng Việt: đã làm gì, kết quả test, NOT RUN, câu hỏi cho chủ dự án. Rồi dừng.

## Mức review
- Tiền/quyền/RLS/RPC/migration/slot: chờ reviewer độc lập ghi Đạt rồi mới merge.
- Chỉ UI/tài liệu/công cụ: CI xanh + chủ dự án xem nhanh là đủ.

## Sửa theo review
1. Đọc review mới nhất trong docs/reviews/<ticket>/.
2. Mỗi phát hiện P0/P1/P2: viết test tái hiện (phải FAIL) → sửa → test PASS.
3. Không sửa ngoài phạm vi review. Tối đa 2 vòng, hết vòng thì báo chủ dự án.
4. Chạy lại check_all, cập nhật handoff: đã sửa gì, chưa sửa gì và lý do.
