# Trạng thái hiện hành

**Đây là nơi duy nhất ghi trạng thái dự án.** Các tài liệu khác không chép lại trạng thái; khi trạng thái đổi chỉ sửa file này (và dòng ticket trong [09](09_IMPLEMENTATION_PLAN.md)). Cập nhật lần cuối: **30/11/2026**.

## Đang ở đâu

- **Nhánh làm việc:** `claude/keen-hopper-cjcj6c` (từ main `62d2c67`). Main chứa BH-01..06 (merge BH-06 tại `e7f7627`).
- **Ticket hiện tại:** BH-07A — **Chờ review** tại code/test `908e184`. [Bàn giao và bằng chứng](reviews/bh07/bh07a_handoff.md), [đầu bài BH-07](25_BH07_IMPLEMENTATION_HANDOFF.md).
- **Việc tiếp theo:** Codex review BH-07A → BH-07B+C chung một nhánh (client + UI lịch sử/tổng kết) → D (staging/thiết bị/pilot). Không làm B/C khi A chưa Đạt.

## Ticket

| Ticket | Trạng thái | Bằng chứng mới nhất |
|---|---|---|
| BH-01 Auth | Đã triển khai | Flutter test; chưa kiểm Auth HTTP thật |
| BH-02 Schema/RLS | Đạt | 33 + 14 DB PASS |
| BH-03 CLB/thành viên | Đạt | 48 + 22 DB PASS |
| BH-04 Buổi/chia sẻ | Đạt | 44 DB PASS |
| BH-05 Đăng ký/điểm danh | Đạt tích hợp | 90 DB PASS, [review](reviews/bh05/review_d769531.md) |
| BH-06 Phí/QR/quỹ | Đạt tích hợp, merge main | 84 DB + 7 tích hợp + 3 nâng cấp, [review](reviews/bh06/review_318bc52.md) |
| BH-07A Lịch sử/tổng kết/complete | **Chờ review** | 25/25 BH-07 + 335/335 hồi quy DB + 190/190 Flutter, analyze sạch tại `908e184` |
| BH-07B/C/D | Chưa làm | — |
| BH-10 trở đi | Chưa giao | Xem lộ trình ở [09](09_IMPLEMENTATION_PLAN.md) |

Tất cả kết quả DB chạy trên PostgreSQL cô lập + auth stub. Lượt `908e184` dùng PostgreSQL 16 local (container không có Docker); các lượt trước dùng Docker `postgres@sha256:b0f9…`.

## Chưa kiểm chứng (NOT RUN)

PostgREST HTTP/JWT/Supabase Auth thật · mobile/web/deep link e2e · quét QR bằng app ngân hàng thật · apply staging/production · backup/restore · concurrency qua HTTP. **Chưa deploy; merge code không phải apply DB.**

## Quyết định của chủ dự án

| Ngày | Quyết định | Đã ghi vào |
|---|---|---|
| 30/11/2026 | Tầm nhìn 5 mảng và thứ tự: (1) quản lý CLB → (2) thành tích trận → (3) danh sách CLB/tuyển vãng lai → (4) shop/ưu đãi → (5) affiliate | [01 §1, §7](01_PRD_SPEC.md), [09](09_IMPLEMENTATION_PLAN.md) |
| 30/11/2026 | Kèo theo trận chỉ là **kèo giao lưu bằng hiện vật**, không tiền | [01 §7](01_PRD_SPEC.md), ADR-10 |
| 30/11/2026 | Thu tiền: QR + số tiền; host tự đối chiếu ngân hàng và cập nhật trạng thái; không liên kết/webhook ngân hàng | [01 §5](01_PRD_SPEC.md), [ADR-05](11_ARCHITECTURE_DECISIONS.md) |
| 30/11/2026 | Lịch sử: quản lý/tài chính thấy buổi thuộc quyền, người chơi thấy buổi mình đăng ký | [08 BH-07A](08_DOMAIN_CONTRACTS.md) |
| 30/11/2026 | Làm gọn tài liệu: một file trạng thái, lưu trữ handoff cũ | File này, [archive](archive/README.md) |
| 30/11/2026 | Quy trình mới: review theo rủi ro, một nhánh/tính năng, bàn giao gọn, CI tự động; skill Claude Code | [AGENTS.md](../AGENTS.md), `.github/workflows/ci.yml`, `.claude/skills/` |

Câu hỏi còn mở: (1) host tự ghi khoản **chuyển khoản** đã thấy trong sao kê (hiện chỉ ghi được tiền mặt) — làm sau review A hay gộp vào B/C; (2) giữ nút "Tôi đã chuyển" của người chơi hay không. Chi tiết: [đề xuất rà soát](proposals/2026-11-30_spec_review.md).

Nhật ký trạng thái trước 30/11/2026: [archive/STATUS_HISTORY.md](archive/STATUS_HISTORY.md) và [archive/09_LOG_2026-10.md](archive/09_LOG_2026-10.md).
