# Bàn giao kỹ thuật: Đo clipboard Firefox headed mặc định qua OS clipboard Windows (Chờ review)

**Trạng thái:** Chờ review  
**Vai trò triển khai:** Antigravity (AGY)  
**Nhánh / Commit gốc:** `feat/bh07-completion-local` tại `42515fd51c889710e766696405218f16b19a55df`  
**Ngày bàn giao:** 2026-12-01  
**Phạm vi:** Chỉ thêm 4 file mới (3 file script/controls + 1 tài liệu bàn giao này); **không** sửa app/backend/migration, `AGENTS.md`, hoặc bất kỳ script/evidence hiện có nào. Không chạy trình duyệt thật, Docker hay SQL trong lượt triển khai này; không commit.

---

## 1. Danh sách file mới và SHA-256

### File mới được tạo

| File | Mục đích | SHA-256 (từ output controls/DryRun) |
| --- | --- | --- |
| `scripts/bh07_browser/web_copy_os_clipboard_scenario.js` | Template driver Playwright nhiều bước (`cohost_copy`, `guest_copy_account`, `guest_copy_reference`) | `24b81a23c3ba9da82ab9a1c60e31cd5fb803a0e7dd5d7b13a6c8c69180255476` |
| `scripts/bh07_browser/firefox_headed_os_clipboard.ps1` | Harness Firefox headed có guard đo clipboard hệ điều hành Windows | `a99b81b2274f9026b135a130f62a37be5303c792144f28b1706b5c0e5ef55bcd` |
| `scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` | Bộ controls offline (14 controls gồm guard, oracle, redaction, pin/tamper, Node probe, C# compile, 8 mutant 1 dòng) | `a24e795effe50e27a65a452673be103de92863683004b73ce1db1af7685d3c46` |
| `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md` | Tài liệu bàn giao Chờ review này | *(file tài liệu đang bàn giao)* |

### File tái sử dụng giữ nguyên byte (SHA-256 tham chiếu từ controls)

- `scripts/bh07_browser/firefox_headed_common.ps1`: `ba38388b21eae72e4e8894ba5c8142fefe66b8553f2c131ad99c704abf91d6a1`
- `scripts/bh07_browser/firefox_headed_guarded_run.ps1`: `5717dfad691f53000eab1ece06483295ea307fd90f1f45803d80c8c2b822fdc8`
- `scripts/bh07_browser/firefox_headed_guarded_twophase.ps1`: `059e75d57a3e6a7288c53741bd1a8509c329c47a07653738b7022fc8a0e1dc76`
- `scripts/bh07_browser/firefox_native_window_observer.ps1`: `88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d`

---

## 2. Thiết kế và cơ chế bảo vệ

### 2.1. Đo ở mức OS clipboard Windows với cấu hình Firefox headed mặc định

- Lý do kỹ thuật: kịch bản cũ `scripts/bh07_browser/web_copy_qr_scenario.js` gọi `context.grantPermissions(['clipboard-read', 'clipboard-write'])` rồi `navigator.clipboard.readText()`, dẫn tới lỗi `Unknown permission` trên Firefox Playwright (xem `docs/reviews/bh07/web_lifecycle_copy_runtime_20261113.md`).
- Hướng xử lý mới:
  - Harness ghi cấu hình Firefox headed mặc định: `{"browser":{"browserName":"firefox","launchOptions":{"headless":false}}}` (không `firefoxUserPrefs`, không `grantPermissions`, không `clearPermissions`).
  - Template driver `web_copy_os_clipboard_scenario.js` không gọi `navigator.clipboard`; thay vào đó driver kích hoạt nút sao chép trong UI và chờ snackbar xác nhận, còn harness PowerShell đọc/xác minh clipboard trực tiếp qua Windows OS Win32 API (`Bh07OsClipboard.Win32Clipboard` gọi `user32.dll` cho `GetClipboardSequenceNumber`, `CF_UNICODETEXT` và `EmptyClipboard`).

### 2.2. Template driver 3 bước (`web_copy_os_clipboard_scenario.js`)

- Hằng `STEP` được harness thay thế trong bản sao driver tạo bên trong `.build/...` (giá trị riêng tư và expected `performance.timeOrigin` chỉ được nhúng vào bản sao driver ở `.build/`, không xuất hiện trong template).
- Ba bước được hỗ trợ:
  1. `cohost_copy`: đăng nhập Cohost (`cohosta@example.test`), mở buổi `UI Flow Session published to complete` (`10000000-0000-4000-8000-000000000099`), kiểm giao diện count-only như kịch bản cũ, bấm `"Sao chép tổng kết"`, chờ snackbar `"Đã sao chép tổng kết buổi."`, trả JSON `{ok, step, document_time_origin, copy_clicked: true}`.
  2. `guest_copy_account`: đăng nhập Guest (`guesta@example.test`), mở màn hình phí/QR, chặn `https://img.vietqr.io/**`, kiểm QR fallback + các trường chuyển khoản kỳ vọng (so khớp trong bản sao driver được nhúng), xác nhận nút `"Tôi đã chuyển khoản"` hiển thị nhưng **không** bấm, bấm `"Sao chép Số tài khoản"`, chờ snackbar, trả `{ok, step, document_time_origin, copy_clicked: true}`.
  3. `guest_copy_reference`: chạy cùng phiên `playwright-cli` (`-s=...`), **không** điều hướng (`goto` không được gọi), kiểm tra URL phiên và đối chiếu `performance.timeOrigin` bằng đúng giá trị của bước `guest_copy_account`, bấm `"Sao chép Nội dung"`, chờ snackbar, trả `{ok, step, document_time_origin, copy_clicked: true}`.
- Không in giá trị riêng tư (`bank_code`, `account_number`, `account_name`, `reference`) ra console/output; thông điệp lỗi dùng chuỗi cố định; template không chứa triple-backtick markdown fence hay marker `### Result` / `### Error`.

### 2.3. Harness có guard (`firefox_headed_os_clipboard.ps1`)

- Tham số & chặn biên:
  - `-Mode` bắt buộc phải khớp phân biệt hoa/thường chính xác `cohost_copy` hoặc `guest_qr` (sai/thiếu trả `GUARD_MISSING_MODE` hoặc `GUARD_INVALID_MODE`).
  - `-OutDir` chỉ cho phép nằm trong `.build/` và không phải reparse/junction (`GUARD_INVALID_OUT_DIR`); `-Label` hợp lệ; timeout được chặn cận trên/dưới (`GUARD_INVALID_CLIPBOARD_TIMEOUT`, `GUARD_INVALID_CLIPBOARD_POLL_INTERVAL`, `GUARD_INVALID_DRIVER_TIMEOUT`, v.v.); từ chối tham số thừa hoặc `-Driver` tự truyền (`GUARD_UNEXPECTED_ARGS`).
  - Mode `guest_qr` đọc file kỳ vọng riêng tư `.build/web-lifecycle-20261113/copy-qr-private-expected.json` (fail-closed `GUARD_MISSING_EXPECTED_RECEIVER` hoặc `GUARD_INVALID_EXPECTED_RECEIVER` nếu thiếu/hardlink/thiếu khoá hoặc giá trị rỗng khi chạy thật; `-DryRun -Mode guest_qr` cho phép chạy khô ngay cả khi file chưa được sinh và ghi nhận `expected_receiver_file_present: false`).
  - Fail-closed nếu template JS thiếu hoặc có hardlink (`GUARD_MISSING_SCENARIO_TEMPLATE`).
- Quy trình chạy thật một session (`open` → 1 hoặc 2 lần `run-code` → `finally close`):
  - Tái sử dụng `firefox_headed_common.ps1` và AST-import các hàm chuẩn từ `firefox_headed_guarded_run.ps1` và `firefox_headed_guarded_twophase.ps1` (observer `after_open` / `during_probe` / `after_probe`, precondition fail trả exit `3` `PRECONDITION_FAILED` và không chạy driver, occlusion khi đang chạy trả exit `4` `RUN_INVALID_OCCLUDED`, ghim driver `FileShare.Read` + `IsReadOnly` + kiểm single-link & SHA-256 trước/sau khi CLI chạy).
  - Trước mỗi bước copy: đặt OS clipboard Windows bằng sentinel ngẫu nhiên `bh07-clip-sentinel-<16 hex>`, đọc lại xác nhận đúng sentinel (`CLIPBOARD_SENTINEL_VERIFY_FAILED` nếu sai/lỗi), ghi nhận `GetClipboardSequenceNumber` trước bước.
  - Sau khi `run-code` hoàn tất: thăm dò clipboard OS có deadline (`-ClipboardTimeoutMs`, khoảng thăm dò `-ClipboardPollIntervalMs`) tới khi khác sentinel và khác rỗng (`CLIPBOARD_NOT_WRITTEN` / `CLIPBOARD_EMPTY` nếu hết hạn; `CLIPBOARD_READ_FAILED` nếu lỗi đọc OS clipboard/sequence number — không bao giờ PASS mặc định).
  - Kiểm tra `document_time_origin` bước 2 của Guest phải bằng đúng bước 1 (`DOCUMENT_CHANGED` nếu lệch hoặc driver báo đổi document).
  - Oracle:
    - `cohost_copy`: chứa đúng tiêu đề `"UI Flow Session published to complete"`, khớp dòng đếm `Có mặt: 2 · Vắng: 0 · Đã xác nhận: 2` (tùy chọn prefix `👥 ` và khoảng trắng cuối dòng, từ chối sai số như `20`/`23`/`200`/`1`), và không khớp bất kỳ mẫu nào trong danh sách 25 forbidden patterns (`COHOST_FORBIDDEN_CONTENT`).
    - `guest_qr`: so sánh chuỗi `System.StringComparison.Ordinal` chính xác tuyệt đối với `account_number` (bước 1) và `reference` (bước 2) theo quy tắc `exact_ordinal_no_trim_no_crlf_normalization` (không `.Trim()`, không chuẩn hoá CRLF/LF; lệch 1 ký tự hoặc dư khoảng trắng/xuống dòng ⇒ `CLIPBOARD_VALUE_MISMATCH`).
  - Redaction & receipt: chỉ ghi boolean, `clipboard_length`, `expected_length`, `clipboard_sha256_12`, `expected_sha256_12`, `sequence_delta`, `sequence_delta_is_one` và cờ cấu trúc; **tuyệt đối** không ghi giá trị clipboard/kỳ vọng thô vào stdout, receipt hay log.
  - Khối `finally`: luôn xoá OS clipboard và đọc lại xác nhận rỗng (`clipboard_cleared_verified`; nếu xoá lỗi hoặc vẫn còn text ⇒ `cleanup_ok: false`, `cleanup_error: CLIPBOARD_CLEAR_NOT_EMPTY`, exit `1`), luôn gọi `playwright-cli close` đóng session ngay cả khi driver lỗi hoặc timeout, không `Stop-Process`/`taskkill` ngoài cây sở hữu.
  - `exit_code_convention`: `0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=DRIVER_OR_ORACLE_FAILED, 3=PRECONDITION_FAILED, 4=RUN_INVALID_OCCLUDED`.

---

## 3. Lệnh đã chạy và kết quả quan sát được

### 3.1. Kiểm tra cú pháp template JS
Lệnh:
```powershell
node --check scripts/bh07_browser/web_copy_os_clipboard_scenario.js
```
Kết quả: Exit code `0` (không có lỗi cú pháp).

### 3.2. Bộ controls offline (`14/14 PASS`, `failed_controls: 0`)
Lệnh:
```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1
```
Output đầy đủ (exit code `0`):
```text
osclip_cli_params_mode_outdir_and_expected_receiver_guards PASS
osclip_precondition_and_during_occlusion_blocks_driver_and_closes PASS
osclip_clean_pass_cohost_and_guest_same_session PASS
osclip_clipboard_not_written_and_empty_fail_closed PASS
osclip_guest_exact_mismatch_crlf_and_whitespace_fail_closed PASS
osclip_cohost_missing_counts_title_or_forbidden_patterns_fail PASS
osclip_guest_document_change_between_steps_fails_and_node_probe PASS
osclip_clipboard_read_error_fails_closed PASS
osclip_clipboard_read_error_during_poll_returns_fail_2_and_prestep_read_err_blocks_driver PASS
osclip_finally_clears_clipboard_and_closes_on_driver_error_timeout_and_clear_failure PASS
osclip_receipt_and_logs_contain_zero_private_canaries PASS
osclip_driver_tampered_mid_run_and_hardlink_blocked PASS
osclip_template_static_invariants_and_win32_type_compile PASS
osclip_isolated_single_line_mutants PASS
{"total_controls":14,"failed_controls":0,"file_sha256":{"common":"ba38388b21eae72e4e8894ba5c8142fefe66b8553f2c131ad99c704abf91d6a1","guarded_run":"5717dfad691f53000eab1ece06483295ea307fd90f1f45803d80c8c2b822fdc8","twophase":"059e75d57a3e6a7288c53741bd1a8509c329c47a07653738b7022fc8a0e1dc76","observer":"88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d","os_clipboard_harness":"a99b81b2274f9026b135a130f62a37be5303c792144f28b1706b5c0e5ef55bcd","os_clipboard_template":"24b81a23c3ba9da82ab9a1c60e31cd5fb803a0e7dd5d7b13a6c8c69180255476","os_clipboard_controls":"a24e795effe50e27a65a452673be103de92863683004b73ce1db1af7685d3c46"}}
```

### 3.3. DryRun `-Mode cohost_copy`
Lệnh:
```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode cohost_copy
```
Kết quả: Exit code `0`, JSON `"ok": true`, `"dry_run": true`, `"mode": "cohost_copy"`, `"browser_guard_mode": "precondition"`, `"same_session_planned": false`, `"step1_name": "cohost_copy"`, `"step2_name": null`, `"config": {"browser": {"browserName": "firefox", "launchOptions": {"headless": false}}}`, `"scenario_template_sha256": "24b81a23c3ba9da82ab9a1c60e31cd5fb803a0e7dd5d7b13a6c8c69180255476"`.

### 3.4. DryRun `-Mode guest_qr`
Lệnh:
```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode guest_qr
```
Kết quả: Exit code `0`, JSON `"ok": true`, `"dry_run": true`, `"mode": "guest_qr"`, `"browser_guard_mode": "precondition"`, `"same_session_planned": true`, `"expected_receiver_path": ".build/web-lifecycle-20261113/copy-qr-private-expected.json"`, `"expected_receiver_file_present": false` (do chưa chạy runtime sinh file trên máy), `"step1_name": "guest_copy_account"`, `"step2_name": "guest_copy_reference"`, `"step1_run_code_argv"` và `"step2_run_code_argv"` dùng chung `-s=bh07-ffclip-...-gqr`, `"config": {"browser": {"browserName": "firefox", "launchOptions": {"headless": false}}}`.

---

## 4. Giới hạn đã biết và phần `NOT RUN`

- **Giới hạn đo mức OS:** Clipboard Windows là tài nguyên dùng chung toàn phiên desktop; trong suốt thời gian chạy runtime thật, người vận hành/chủ máy **không được** copy hoặc sửa clipboard.
- **Diễn giải `sequence_delta`:** `GetClipboardSequenceNumber` khác `+1` (`sequence_delta_is_one: false`) chỉ được ghi nhận trung thực trong receipt, **không** tự kết luận nguyên nhân (vì một lần copy hợp lệ có thể gọi `EmptyClipboard` + `SetClipboardData`, hoặc có tiến trình nền khác chạm clipboard).
- **Tính chất của kiểm chứng offline:** 14 controls hiện dùng mock CLI runner, mock observer và `MockClipboardAdapter` (không gọi vào clipboard thật của người dùng; chỉ biên dịch tĩnh kiểu C# `Bh07OsClipboard.Win32Clipboard` và chạy Node trên bản driver `guest_copy_reference` với mock `page`).
- **Điều kiện tiên quyết runtime cho `guest_qr`:** Trước khi chạy thật `-Mode guest_qr`, điều phối viên cần chạy `docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/read_copy_qr_expected.py` để tạo `.build/web-lifecycle-20261113/copy-qr-private-expected.json` từ stack local đang chạy.
- **NOT RUN:**
  - Chạy runtime Firefox headed thật qua `playwright-cli` (`-Mode cohost_copy` và `-Mode guest_qr`).
  - Khởi động/thao tác Docker, Supabase local/staging, Flutter web app, hoặc `read_copy_qr_expected.py`.
  - Nghiệm thu V2 / V2b / BH-07 / V8 (vẫn chưa nghiệm thu; không merge/deploy/pilot/BH-08).
