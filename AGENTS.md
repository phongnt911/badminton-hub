# Hướng dẫn cho AI làm việc trong repo

Badminton Hub: Flutter + Provider + Supabase, công cụ cho host quản lý CLB và buổi cầu lông ở Nha Trang. Báo cáo bằng tiếng Việt.

## Đọc gì trước

1. [docs/STATUS.md](docs/STATUS.md): trạng thái, ticket hiện tại, quyết định của chủ dự án. **Nguồn trạng thái duy nhất.**
2. [docs/00_START_HERE.md](docs/00_START_HERE.md): bản đồ tài liệu.
3. [docs/04_LLM_RULES.md](docs/04_LLM_RULES.md): quy tắc kỹ thuật bắt buộc.
4. Vai trò được giao: [người triển khai](docs/ai/IMPLEMENTER.md) hoặc [người review](docs/ai/REVIEWER.md). Chỉ làm đúng vai trò trong yêu cầu.

## Quy tắc không được vi phạm

- Quyền, slot và tiền do DB/RPC quyết định; client không ghi bộ đếm, số dư, role, confirmed_by hoặc actor.
- Không gộp dữ liệu theo tên/SĐT. Không đưa secret/service-role vào repo hoặc log.
- Không chạy SQL trong `docs/archive/` (legacy). Chỉ thêm forward migration, không sửa migration đã merge.
- Không tự apply Supabase staging/production, đổi Auth settings hoặc deploy khi chưa được giao.
- Không ghi "Đạt" cho việc của chính mình; ghi "Chờ review" kèm lệnh đã chạy và phần NOT RUN.

## Quy trình làm việc (từ 30/11/2026)

1. **Một nhánh cho mỗi tính năng/ticket** (`feat/<ticket>-<tên>`, hoặc `claude/*` khi môi trường cloud bắt buộc). Commit tách theo lớp (DB → model/repository/provider → UI) nhưng bàn giao một lần khi tính năng chạy được từ DB tới UI.
2. **Trước khi bàn giao phải xanh:** `scripts/dev/check_all.sh` (analyze + Flutter test + runner DB). CI GitHub Actions chạy lại trên mỗi push và PR.
3. **Review theo rủi ro:**
   - Đụng **tiền, quyền, RLS/RPC, migration, slot**: bắt buộc reviewer độc lập (Codex hoặc AI khác người triển khai) ghi Đạt trước khi merge.
   - Chỉ UI/tài liệu/công cụ: người triển khai tự kiểm, CI xanh, chủ dự án xem nhanh rồi merge.
4. **Bàn giao gọn:** một file `docs/reviews/<ticket>/handoff.md` (≤ 1 trang): phạm vi, file chính, lệnh + số PASS/FAIL, NOT RUN, điểm cần reviewer xem. Chỉ lưu JSON/log khi có thay đổi DB.
5. **Sửa theo review:** viết test tái hiện trước, sửa mọi P0/P1/P2, tối đa 2 vòng; quá 2 vòng thì dừng, báo chủ dự án.
6. **Cập nhật trạng thái:** chỉ sửa [docs/STATUS.md](docs/STATUS.md) (và dòng ticket trong docs/09 nếu phạm vi đổi). Không chép trạng thái vào tài liệu khác.
7. **Quyết định của chủ dự án:** ghi vào bảng quyết định trong STATUS.md và sửa đặc tả liên quan trong cùng commit. Duyệt tài liệu không phải nghiệm thu code hay deploy.

## Skill

Skill cho Claude Code nằm ở `.claude/skills/`: `setup-dev` (cài môi trường), `check` (chạy toàn bộ kiểm thử), `db-test` (một runner DB), `run-app` (chạy app web), `handoff` (viết bàn giao + cập nhật STATUS). Các skill gọi script trong `scripts/dev/`, nên AI khác hoặc người dùng cũng chạy được trực tiếp.
