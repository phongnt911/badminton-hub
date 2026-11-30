# Bàn giao BH-07A — Chờ review

Ngày 30/11/2026. Người triển khai: Claude (phiên cloud). Reviewer: Codex. **Không tự ghi Đạt.**

- Base: main `62d2c67` (chứa merge `eaeb209` và `e7f7627`).
- Nhánh: `claude/keen-hopper-cjcj6c` (môi trường cloud chỉ cho push nhánh `claude/*`; thay cho `feat/bh07a-db` trong docs/25 — xem đề xuất C7).
- Code/test/migration được kiểm: **`908e1846b3b1e6da476f1daf608e067c883408ac`**. Commit sau đó chỉ thêm Markdown/bằng chứng.

## 1. Bảng đã có / thiếu (bước 1 của docs/25 §3)

| Hạng mục | Trước BH-07A | Kết luận |
|---|---|---|
| `start_session`, `complete_session` + gate billing current, version, idempotency, audit | Có (BH-05/06) | Giữ nguyên; kiểm lại bằng runner BH-07 |
| Complete khi còn nợ | Có | Được phép, công nợ/revision giữ nguyên |
| Thu/confirm/cash/reject/reverse sau complete | RPC không chặn theo lifecycle | Hoạt động đúng contract; chặn thu dư/đảo hai lần |
| Đổi chi phí/điểm danh sau complete | Bị chặn `INVALID_STATE` | Bản chốt không tự stale sau complete |
| Danh sách lịch sử | `list_my_sessions`: chỉ quản lý/tài chính, offset, không tab, sắp tăng dần | **Thiếu** → thêm `list_session_history` |
| Tổng kết server-side | Chỉ `get_session_finance` (finance, phân trang) | **Thiếu** → thêm `get_session_summary` |

Contract chi tiết: [docs/08 §BH-07A](../../08_DOMAIN_CONTRACTS.md#bh-07a--lịch-sử-tổng-kết-và-công-nợ-sau-complete-chờ-review). Migration: `supabase/migrations/20261130100000_bh07a_history_summary.sql` (forward, chỉ RPC đọc, không sửa migration cũ).

## 2. Kết quả kiểm thử (chạy mới tại 908e184)

| Lệnh | Kết quả |
|---|---|
| `flutter analyze --no-pub` (Flutter 3.47.7) | No issues, exit 0 |
| `flutter test --no-pub` | 190/190 PASS, exit 0 |
| BH-02 `run_rls_tests.py` + `extended_tests_15ef59b.py` | 33/33 + 14/14 |
| BH-03 `run_bh03_tests.py` + `run_bh03_retry_tests.py` | 48/48 + 22/22 |
| BH-04 / BH-05 / BH-06 | 44/44 / 90/90 / 84/84 |
| **BH-07 `run_bh07_tests.py`** | **25/25** (12 ca × CLEAN/LEGACY + 1 ca nâng cấp LEGACY) |

Tổng hồi quy DB 335/335 + BH-07 25/25. Log và JSON: [evidence_908e184/](evidence_908e184/).

**Đối chứng âm:** chạy runner BH-07 khi bỏ migration mới — 8/13 ca CLEAN FAIL (mọi ca dùng RPC mới); 4 ca complete/sau-complete vẫn PASS vì chúng kiểm contract BH-06 có sẵn, đúng mục đích audit. Ca "Nâng cấp" trên CLEAN khi đó PASS mà không kiểm gì, nên đã giới hạn chỉ chạy trên LEGACY.

## 3. Môi trường

Container cloud không có Docker daemon. PostgreSQL 16.15 (Ubuntu) chạy local qua socket, `CREATE ROLE anon/authenticated`, auth stub như runner cũ. Một shim `docker exec <c> psql …` → `psql -h /tmp …` (ngoài repo) cho phép chạy các runner **không sửa**. Khác image `postgres@sha256:b0f9…` của các lượt trước (bản 17/latest); reviewer nên chạy lại trên Docker.

`worktree_dirty=true` trong JSON là do các file JSON kết quả chưa track sinh ra trong cùng lượt; `migration_sha256` trong JSON xác định đúng file đã chạy.

## 4. NOT RUN / giới hạn

- PostgREST HTTP/JWT/Supabase Auth thật; concurrency qua HTTP (chỉ kiểm tuần tự + khóa row trong DB).
- Client chưa gọi RPC mới (BH-07B); UI (BH-07C); mobile/web/offline/reopen, rehearsal vận hành/backup (BH-07D).
- Không apply staging/production, không đổi Auth settings, không deploy.

## 5. Điểm reviewer nên xem

1. `list_session_history` gọi `has_session_management_access`/`has_session_finance_access` từng dòng trước khi lọc — đúng nhưng O(n buổi) mỗi trang; chấp nhận cho pilot hay cần index/điều kiện sớm?
2. `get_session_summary.players` không phân trang (capacity ≤ 200).
3. Người chơi `pending/waitlisted/cancelled` cũng thấy buổi trong lịch sử của mình (kèm trạng thái) — theo quyết định A2 trong [đề xuất](../../proposals/2026-11-30_spec_review.md).
