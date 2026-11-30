# Rà soát đặc tả, thiết kế và khung dự án — đề xuất 30/11/2026

Người rà soát: AI triển khai (Claude), phiên `claude/keen-hopper-cjcj6c`. Phạm vi: docs/01, 02, 03, 08, 10, 11, 09 (phần đầu), AGENTS/README, đối chiếu với `supabase/migrations/` và `lib/` trên main `62d2c67`.
**Cập nhật 30/11/2026:** chủ dự án duyệt làm gọn tài liệu và quy trình. Đã áp dụng: A1–A3, B2, B3, B6, C1–C8 (C5: script dùng chung `scripts/dev/`, runner cũ giữ nguyên chỗ). Còn mở: B1 (BH-10), B4 (cursor cho list cũ), B7, B8, B9 và câu hỏi D1/D2.

## A. Quyết định chủ dự án đã nêu trong phiên (chờ ghi vào tài liệu chuẩn)

| # | Quyết định | Ảnh hưởng tài liệu |
|---|---|---|
| A1 | **Thu tiền = QR + số tiền; host tự kiểm tra ngân hàng và cập nhật trạng thái.** Không liên kết/webhook ngân hàng, kể cả để nghiệm thu pilot. | PRD §5/FR-09, ADR-05 (ghi rõ "không chỉ MVP mà là hướng sản phẩm đến khi có yêu cầu mới"), 02 §6, cổng "ngân hàng thật" trong docs/00/09/25 |
| A2 | **Phạm vi lịch sử:** quản lý/tài chính thấy buổi thuộc quyền; người chơi thấy buổi mình có đăng ký. Tổng kết tiền từng người chỉ cho quyền tài chính; người chơi chỉ thấy khoản của mình. | 08 §5 (contract đọc), 10 §2 (Danh sách buổi/Tổng kết) |
| A3 | Vai trò Claude trong phiên này: **người triển khai**; Codex vẫn là reviewer độc lập. | Không đổi quy trình |

## B. Lệch giữa đặc tả và thiết kế/code (đề xuất sửa)

| # | Vấn đề | Bằng chứng | Đề xuất | Mức |
|---|---|---|---|---|
| B1 | Theo A1, host phải ghi nhận được **chuyển khoản đã thấy trong sao kê** mà không chờ người chơi bấm "đã chuyển". Hiện finance chỉ ghi trực tiếp được `cash` (`record_cash_payment`); `bank_transfer` chỉ sinh từ `submit_payment` của chính người chơi. Khách host thêm (không account) **không thể** có khoản chuyển khoản. | migrations `20261016120000` (`submit_payment` method cố định, `record_cash_payment` method `cash`) | Thêm RPC finance `record_manual_payment(player, amount, method ∈ {cash, bank_transfer}, note?, request_id)` (hoặc mở rộng record_cash_payment bằng forward migration), cùng gate current/không vượt outstanding/ledger. Giữ `submit_payment` là tùy chọn "báo đã chuyển". Sửa PRD §5 câu "Người chơi bấm đã chuyển là chờ xác nhận" thành luồng chính là host đối chiếu. | **Cần quyết định**; đề xuất làm như ticket nhỏ sau BH-07A |
| B2 | Cổng pilot "ngân hàng thật" mơ hồ, dễ hiểu là tích hợp ngân hàng. | docs/00, 04, 09, 25 | Đổi thành: "quét QR bằng 2–3 app ngân hàng phổ biến cho ra đúng STK/tên/số tiền/nội dung `BH-xxxxxxxxxx`; host đối chiếu sao kê thủ công". | Tài liệu |
| B3 | Biên lai (`receipt_path`, Storage private bucket) vẫn nằm trong kiến trúc đích. Với A1 không cần. | 02 §1, §6; 03 payments | Ghi "hoãn, không thuộc MVP"; giữ cột để không phải đổi schema. | Tài liệu |
| B4 | Danh sách dùng **offset**, contract ghi **cursor thời gian+ID, mặc định 20**. | 08 §5; `list_my_sessions`/`list_public_sessions` (BH-04) limit 50 + offset | Ghi nhận lệch; RPC mới của BH-07A dùng cursor. Sửa 08 để ghi rõ RPC nào dùng gì; chuyển public list sang cursor khi có ticket. | Tài liệu (+ code sau) |
| B5 | `list_my_sessions` không có tab sắp tới/lịch sử, sắp tăng dần, không gồm người chơi → lịch sử trang chủ sẽ hiện buổi cũ nhất trước. | BH-04 migration | BH-07A thêm `list_session_history` (đã soạn), giữ RPC cũ cho tương thích. | Đang làm |
| B6 | Cấu trúc thư mục ở 02 §3 lệch code: không còn `supabase_service.dart`, không có `session_detail_provider.dart`, `supabase/tests/`, `seed.sql`; `core/routing/`, `core/money/` thực tế là file. Runner DB nằm ở `docs/reviews/bh0X/*.py`. | `find lib`, `ls supabase` | Cập nhật 02 §3 theo hiện trạng + ghi rõ chỗ đặt test DB. | Tài liệu |
| B7 | 03 §3 bank accounts không nêu `account_name` hiển thị trong QR phải khớp tên ngân hàng trả về; người chơi không thể kiểm khi QR sai. | 03, `vietqr_helper.dart` | Thêm yêu cầu nhỏ: host xem trước QR của chính mình khi cấu hình tài khoản (BH-07C/D). | Đề xuất |
| B8 | Buổi đang diễn ra nhưng **hủy** (mưa, mất sân): PRD yêu cầu "hành động riêng có lý do và xử lý phần đã chơi"; code cho cancel từ `in_progress` qua `set_session_lifecycle` — chưa đối chiếu có bắt lý do/chặn khi đã có payment. | PRD §4; migration `20261016091000` dòng 67 | Ghi thành điểm rà ở BH-07A/D; nếu thiếu, tạo ticket riêng, không gộp vào BH-07A. | Cần kiểm |
| B9 | Payment `reference` khi người chơi không nhập là `PAY-<32 hex>`, khác mã QR `BH-xxxxxxxxxx` mà host thấy trong sao kê. | `submit_payment`, `get_payment_instructions` | Khi host đối chiếu, UI nên hiển thị mã QR theo người (BH-…) cạnh khoản; cân nhắc dùng mã đó làm reference mặc định. | Đề xuất |

## C. Khung tài liệu/quy trình (chủ dự án đã chọn: chỉ đề xuất)

1. **Một nguồn trạng thái.** Đoạn "Hiện hành 20/10/2026 …" được chép gần nguyên văn ở AGENTS, README, 00, 01, 02, 03, 04, 08, 09, 10, 11, 25. Đề xuất `docs/STATUS.md` là nơi duy nhất ghi trạng thái/baseline/NOT RUN; các file khác chỉ một dòng link. Mỗi lần đổi trạng thái chỉ sửa 1 file + docs/09.
2. **Tách đặc tả khỏi nhật ký.** Đưa 13, 15–24 và phần nhật ký của docs/09 (~500 dòng) vào `docs/archive/`; docs/09 chỉ giữ bảng ticket + tiêu chí nghiệm thu. Giữ anchor/đường dẫn cũ bằng file stub nếu cần.
3. **README lỗi thời**: còn "tiếp theo là BH-06", "Bắt đầu AG-00". Sửa theo STATUS.
4. **`doc-update-pack/` đang được commit** trái với hướng dẫn trong chính nó → bỏ khỏi git (giữ bản trong archive nếu cần lịch sử).
5. **Runner DB**: 7 file Python trong `docs/reviews/`, mỗi file tự chép helper, cứng `docker exec`. Đề xuất `supabase/tests/` + một `run_all.py` (biến `PG_MODE=docker|local`) và giữ bản cũ để tái hiện bằng chứng lịch sử.
6. **CI**: chưa có. GitHub Actions chạy `flutter analyze`, `flutter test`, runner DB trên service PostgreSQL; không chạm production.
7. **Đặt tên nhánh**: quy trình yêu cầu `feat/bh07a-…`; môi trường cloud của Claude chỉ được push nhánh `claude/…`. Đề xuất cho phép nhánh `claude/*` với điều kiện ghi rõ trong handoff.
8. **Đánh số tài liệu**: file mới không đánh số tiếp (26, 27…); dùng `docs/handoffs/BH-07.md`, `docs/proposals/…`.

## D. Câu hỏi còn mở cho chủ dự án

1. B1: làm `record_manual_payment` (host ghi chuyển khoản) ngay sau BH-07A hay gộp vào BH-07B/C?
2. Có giữ nút "Tôi đã chuyển" cho người chơi không (giúp host biết ai cần đối chiếu), hay bỏ hẳn?
3. Áp dụng mục C theo thứ tự 1→8 trong một nhánh tài liệu riêng, sau khi Codex review BH-07A?
