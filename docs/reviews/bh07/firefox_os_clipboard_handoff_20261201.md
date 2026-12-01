# Bàn giao kỹ thuật: Đo clipboard Firefox headed mặc định qua OS clipboard Windows (Chờ review — Vòng sửa 1)

**Trạng thái:** Chờ review  
**Vai trò triển khai:** Antigravity (AGY)  
**Nhánh / Commit nền trước vòng sửa 1:** `feat/bh07-completion-local` tại `ee5325c183c4152a5582a72a02c44b811d482812` (R0 đã review tại `a62ee1e670773a46b81f7df677c59485af4587e5`; gốc trước gói tại `42515fd51c889710e766696405218f16b19a55df`)  
**Ngày cập nhật vòng sửa 1:** 2026-12-01  
**Phạm vi:** Chỉ chỉnh sửa đúng 4 file trong gói (`web_copy_os_clipboard_scenario.js`, `firefox_headed_os_clipboard.ps1`, `firefox_headed_os_clipboard_controls.ps1`, và tài liệu bàn giao này); **không** sửa app/backend/migration, `AGENTS.md`, hoặc bất kỳ script/evidence/review hiện có nào. Không chạy trình duyệt thật, Docker hay SQL; không commit.

---

## 1. Danh sách file trong gói và SHA-256

### 4 file thuộc gói sau Sửa vòng 1

| File | Mục đích | SHA-256 (từ output controls `23/23 PASS`) |
| --- | --- | --- |
| `scripts/bh07_browser/web_copy_os_clipboard_scenario.js` | Template driver Playwright 3 bước (`cohost_copy`, `guest_copy_account`, `guest_copy_reference`) | `b582fb0dce9e35381a893e7531df7476c860575e3ca5420fda8ea62593f44f6c` |
| `scripts/bh07_browser/firefox_headed_os_clipboard.ps1` | Harness Firefox headed có guard đo clipboard OS Windows qua `Win32Clipboard` | `c1d6b1e2ce3fa0552166771588fccc33ce7ae7a74e01788b41f795cf60ba79ee` |
| `scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` | Bộ controls offline (`23/23 PASS`, gồm C# Win32 seam `OC1`/`OC7` và 15 mutant `M1–M15`) | `d0524e18e3d69b20e87e140766c43e9f663db5659cacf220c05ad8822cb915a5` |
| `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md` | Tài liệu bàn giao Chờ review (cập nhật mục Sửa vòng 1) | *(file tài liệu đang cập nhật)* |

### File tái sử dụng giữ nguyên byte (SHA-256 tham chiếu từ controls)

- `scripts/bh07_browser/firefox_headed_common.ps1`: `ba38388b21eae72e4e8894ba5c8142fefe66b8553f2c131ad99c704abf91d6a1`
- `scripts/bh07_browser/firefox_headed_guarded_run.ps1`: `5717dfad691f53000eab1ece06483295ea307fd90f1f45803d80c8c2b822fdc8`
- `scripts/bh07_browser/firefox_headed_guarded_twophase.ps1`: `059e75d57a3e6a7288c53741bd1a8509c329c47a07653738b7022fc8a0e1dc76`
- `scripts/bh07_browser/firefox_native_window_observer.ps1`: `88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d`

---

## 2. Thiết kế và cơ chế bảo vệ hiện hành (sau Sửa vòng 1)

### 2.1. Đo ở mức OS clipboard Windows với Firefox headed cấu hình mặc định

- Kịch bản cũ `scripts/bh07_browser/web_copy_qr_scenario.js` gặp lỗi `Unknown permission` khi gọi `context.grantPermissions(['clipboard-read', 'clipboard-write'])` trên Firefox Playwright.
- Thiết kế mới giữ nguyên cấu hình mặc định `{"browser":{"browserName":"firefox","launchOptions":{"headless":false}}}` (không `firefoxUserPrefs`, không `grantPermissions`).
- Harness biên dịch lớp Win32 C# `Bh07OsClipboard.Win32Clipboard` tạo cửa sổ message-only sở hữu bởi harness (`CreateWindowExW(..., HWND_MESSAGE)`), mở clipboard bằng HWND sở hữu hợp lệ cho các thao tác đọc snapshot nguyên tử, ghi sentinel và xoá cuối phiên; template JS không gọi `navigator.clipboard`.

### 2.2. Template driver 3 bước & chặn VietQR liên tục (`web_copy_os_clipboard_scenario.js`)

- Các hằng `STEP`, `EXPECTED_RECEIVER`, `EXPECTED_DOC_TIME_ORIGIN` được thay trong bản sao tạm ở thư mục private dưới `.build/`, không lưu trong template.
- Với `guest_qr`: route `https://img.vietqr.io/**` cùng listener `request` / `requestfinished` / `requestfailed` được cài đặt ở mức **`browserContext`** (`ctx.route`) **trước** lần `page.goto` đầu tiên của `guest_copy_account`, lưu trên `ctx[Symbol.for('bh07.vietqrGuard')]`, **không** gọi `unroute` trong `finally` của từng bước mà giữ liên tục qua bước `guest_copy_reference` tới khi đóng session `playwright-cli close`. Mọi request VietQR bị lọt làm `vietqr_escaped_count > 0` sẽ ném lỗi driver / fail harness (`VIETQR_REQUEST_ESCAPED`).

### 2.3. Harness có guard, kiểm provenance, redaction HMAC và dọn sạch (`firefox_headed_os_clipboard.ps1`)

- Tham số & file đầu vào: giữ nguyên guard strict case `-Mode` (`cohost_copy` / `guest_qr`), `-OutDir` chỉ trong `.build/`, `-Label` chuẩn guarded, cận timeout, single-link check và đọc chỉ-đọc file `.build/web-lifecycle-20261113/copy-qr-private-expected.json` (bắt buộc khi chạy thật `guest_qr`, cho phép vắng khi `-DryRun`).
- Driver nhạy cảm tạm thời: sinh trong `.build/bh07-osclip-private/inv-<invocation_id>/` bên trong `try/finally`, luôn xoá đệ quy (gồm gỡ thuộc tính ReadOnly) và xác minh vắng mặt qua `Remove-VerifiedPrivateRunArtifacts` trong `finally` ở mọi nhánh thoát. Receipt bước Guest ẩn `driver_path`, `--filename` và không ghi SHA-256 không khoá của driver hay output thô.
- Ghi sentinel & kiểm nguồn ghi (Win32):
  - Trước bước: chụp pre-step snapshot; mở clipboard với HWND message-only do harness sở hữu (`CLIPBOARD_OWNER_HWND_NULL` chặn ngay trước `OpenClipboard`/`EmptyClipboard` nếu HWND bằng 0), ghi sentinel `bh07-clip-sentinel-<16 hex>`, đọc lại xác nhận đúng sentinel và `owner_pid == $PID`, ghi nhận `sequence_before`.
  - Sau `run-code`: thăm dò `Read-ClipOpsSnapshot` (`text + format_count + has_unicode_text + sequence + owner_hwnd + owner_pid`, bảo đảm `seqEnd == seqStart`) tới khi khác sentinel/rỗng; đọc lại snapshot xác nhận ngay sau vòng poll để phát hiện can thiệp tức thời.
  - Bác bỏ khi `sequence_after == 0` hoặc `sequence_delta < 1` (`CLIPBOARD_SEQUENCE_INVALID`), thiếu owner hợp lệ (`CLIPBOARD_OWNER_UNKNOWN`), hoặc `owner_pid` không thuộc cây Firefox sở hữu (`CLIPBOARD_WRITER_NOT_FIREFOX`).
- Oracle & tương quan không lộ hash tĩnh:
  - Cohost: tiêu đề `"UI Flow Session published to complete"` trên dòng riêng của summary, đúng 1 dòng đếm `Có mặt: 2 · Vắng: 0 · Đã xác nhận: 2` (từ chối CR đơn và dòng điểm danh mâu thuẫn), 25 forbidden patterns với biên ASCII tương đương JS `(?<![A-Za-z0-9_])0[0-9]{8,10}(?![A-Za-z0-9_])` và `\+[0-9]{8,15}(?![A-Za-z0-9_])`.
  - Guest: so sánh `Ordinal` chính xác tuyệt đối, giữ `document_time_origin` giống bước 1.
  - Bỏ toàn bộ SHA-256 không khoá của clipboard/expected khỏi stdout/receipt/log; chỉ phát hành `clipboard_hmac_12` / `expected_hmac_12` / `expected_receiver_hmac_12` tính từ khoá `HMACSHA256` 32 byte ngẫu nhiên sinh mới mỗi lượt và xoá zero (`Array.Clear`) trong `finally`.
- Dọn dẹp có điều kiện theo thứ tự trong `finally` và verdict precedence:
  1. Đóng session `playwright-cli close` **trước**.
  2. Chỉ gọi `EmptyClipboard` khi harness thực sự đã chạm clipboard (`Touched == $true`); bỏ qua xoá nếu phát hiện tiến trình ngoài cây Firefox đã lấy quyền sở hữu trước `Clear` (`skipped_external_owner`: giữ exit `2` nếu step đã bắt `CLIPBOARD_WRITER_NOT_FIREFOX`, ngược lại fail cleanup exit `1` `CLIPBOARD_OWNER_LOST_BEFORE_CLEAR`). Sau `Clear`, xác minh `CountClipboardFormats() == 0`, `!has_unicode_text` và rỗng (`CLIPBOARD_CLEAR_NOT_EMPTY` vs `CLIPBOARD_CLEAR_FAILED`).
  3. Huỷ `DestroyOwnerWindow` của HWND message-only.
  4. Xoá và xác minh vắng thư mục private `.build/bh07-osclip-private/inv-<id>/` (`PRIVATE_DRIVER_CLEANUP_FAILED`).
  5. Kiểm kê và quét canary thư mục `.playwright-cli/`, xoá các file do lượt chạy tạo ra trong sink CLI (`Complete-PlaywrightCliSinkAudit`).
  6. Thứ tự verdict rõ: mọi lỗi infra/cleanup (`ERROR`, exit `1`) ưu tiên đứng **trước** `RUN_INVALID_OCCLUDED` (exit `4`), `PRECONDITION_FAILED` (exit `3`), `FAIL` (exit `2`), `PASS` (exit `0`).

---

## 3. Sửa vòng 1 (Đáp ứng review R1 `OC1–OC10`)

Tham chiếu báo cáo review R1: [firefox_os_clipboard_review_r1_20261201.md](firefox_os_clipboard_review_r1_20261201.md) (`P0: 0, P1: 4, P2: 6`).

### 3.1. Bảng ánh xạ OC1–OC10 → Cách sửa → Control kiểm chứng

| ID | Mức | Cách sửa đã áp dụng (3 file script) | Control & Mutant kiểm chứng | Kết quả RED → GREEN |
| --- | --- | --- | --- | --- |
| `OC1` | P1 | Tạo message-only HWND (`CreateWindowExW`, `HWND_MESSAGE`) thuộc harness qua `RealClipboardWin32Api.NativeMethods`; mở clipboard bằng HWND sở hữu và ném `CLIPBOARD_OWNER_HWND_NULL` ngay trong `OpenWithOwnerRetry` khi `ownerHwnd == IntPtr.Zero` trước `OpenClipboard`/`EmptyClipboard`. Đóng huỷ HWND trong `finally`. | `osclip_oc1_win32_owner_hwnd_required_and_null_owner_blocked` (seam C# `Bh07Oc1SimWin32` biên dịch cùng `Win32Clipboard` + E2E `SimulateNullOwner`) | RED: có `OpenClipboard(IntPtr.Zero)`, thiếu `CreateOwnerWindow` → GREEN (`PASS`) |
| `OC2` | P1 | Snapshot nguyên tử (`GetSnapshotWithApi`: kiểm `seqEnd == seqStart`, `CF_UNICODETEXT`, `format_count`, `GetClipboardOwner` + `GetWindowThreadProcessId`); đòi hỏi `sequence != 0`, `sequence_delta >= 1` (`CLIPBOARD_SEQUENCE_INVALID`), owner hợp lệ (`CLIPBOARD_OWNER_UNKNOWN`) và `owner_pid` thuộc cây PID Firefox đã cập nhật (`CLIPBOARD_WRITER_NOT_FIREFOX`); snapshot xác nhận ngay sau poll; tôn trọng quyền sở hữu ngoài khi `skipped_external_owner`. | `osclip_oc2_writer_pid_provenance_and_sequence_strictness`, `M9`, `M10` | RED: PID `8888` thoát `0` PASS → GREEN (`PASS` + M9/M10 PASS) |
| `OC3` | P1 | Thực thi `playwright-cli close` **trước** khi dọn clipboard; chỉ dọn khi `Touched == $true` (hoặc lỗi ghi một phần đặt `ClipboardModified=true`); kiểm `CountClipboardFormats == 0` sau `EmptyClipboard`; đặt `if (-not $overallInfraOk)` (`ERROR`, exit `1`) trước `RUN_INVALID_OCCLUDED` (exit `4`) và `PRECONDITION_FAILED` (exit `3`). | `osclip_oc3_conditional_cleanup_order_formats_and_verdict_priority`, cập nhật Control 2, `M11`, `M12` | RED: xoá clipboard khi chưa ghi & xoá trước `close` → GREEN (`PASS` + M11/M12 PASS) |
| `OC4` | P1 | Tạo driver tạm dưới `.build/bh07-osclip-private/inv-<id>/` bên trong `try/finally`; gỡ ReadOnly và xoá sạch + xác minh vắng mặt mọi file/thư mục trong `finally` mọi nhánh thoát (`Remove-VerifiedPrivateRunArtifacts`), trả `driver_path = $null` cho bước Guest ở cả nhánh chạy và nhánh `PRECONDITION_FAILED`. | `osclip_oc4_private_driver_ephemeral_cleanup_across_all_exits`, nâng cấp Control 11, `M13` | RED: sót file `step1-guest-account.js` chứa canary → GREEN (`PASS` + M13 PASS) |
| `OC5` | P2 | Thu hẹp claim stdout/pipe, chuyển log `step1` Guest sang HMAC khi lưu đĩa, và thêm `Get-PlaywrightCliSinkInventory` + `Complete-PlaywrightCliSinkAudit` thống kê file mới/đổi trong `.playwright-cli/`, quét canary, dọn file tạo bởi lượt chạy và loại sink CLI khỏi bằng chứng công bố. | `osclip_oc5_cli_sink_audit_and_canary_scan` | RED: thiếu `cli_sink_audit` → GREEN (`PASS`) |
| `OC6` | P2 | Xoá hoàn toàn SHA-256 không khoá khỏi receipt/log/stdout (`clipboard_sha256_12`, `expected_sha256_12`, `expected_receiver_sha256`, `driver_sha256` & `driver_raw_output_sha256` của bước Guest); thay bằng HMAC-SHA256 rút gọn 12 hex dùng khoá 32 byte ngẫu nhiên mỗi lượt và xoá zero (`Array.Clear`) trong `finally`. | `osclip_oc6_no_unkeyed_hashes_and_per_run_hmac_key_discarded`, nâng cấp Control 11 | RED: lộ `expected_receiver_sha256` và SHA không khoá → GREEN (`PASS`) |
| `OC7` | P2 | Kiểm mã lỗi Win32 ngay sau `CountClipboardFormats`, `GlobalSize == 0`, `GlobalLock`, `GlobalUnlock` (`!ret && ulErr != 0`), `CloseClipboard` (`primaryEx == null` mới ném `Win32Exception`); bắt buộc buffer chẵn `>= 2` byte và có `\0`; phân biệt chuỗi rỗng thật còn format (`FormatCount=1`) vs trống hoàn toàn (`FormatCount=0`); đồng bộ `CLIPBOARD_CLEAR_NOT_EMPTY` và `CLIPBOARD_CLEAR_FAILED`. | `osclip_oc7_win32_native_error_checks_and_clear_semantics` (seam C# kiểm thực tế phát hiện và sửa lỗ hổng `ulErr == 0`) | RED: thiếu `IClipboardWin32Api` / xử lý sai `GlobalUnlock` → GREEN (`PASS`) |
| `OC8` | P2 | Thay `.NET \b` bằng biên ASCII tương đương JS `(?<![A-Za-z0-9_])0[0-9]{8,10}(?![A-Za-z0-9_])` và `\+[0-9]{8,15}(?![A-Za-z0-9_])`; neo dòng đếm `2/0/2` kết thúc bằng CRLF/LF/cuối chuỗi (bác CR đơn), kiểm đúng 1 dòng đếm và 1 dòng nhãn điểm danh, neo tiêu đề summary theo dòng riêng. | `osclip_oc8_js_equivalent_phone_regex_and_counts_summary_structure`, `M14` | RED: `'số0912345678'` lọt `PASS` → GREEN (`PASS` + M14 PASS) |
| `OC9` | P2 | Bổ sung assert trạng thái trung gian & outcome thay thế cụ thể cho `M2`, `M7` và thêm `M9–M15` (`M1–M15`) với dòng log stdout riêng `mutant Mx PASS: ...` cho từng mutant. | `osclip_isolated_single_line_mutants` | `M1–M15` đều chạy thật trong bộ nhớ và in đủ 15 dòng PASS |
| `OC10` | P2 | Cài route `https://img.vietqr.io/**` ở mức `browserContext` (`ctx.route`) trong `web_copy_os_clipboard_scenario.js` trước lần điều hướng đầu, giữ qua bước `guest_copy_reference` tới khi đóng browser (`route_kept_active_after_step: true`, đếm `route_abort_count`, `vietqr_seen_count`, `vietqr_escaped_count`), bác bỏ mọi request lọt ở bước 1, giữa hai bước hoặc sau bước 2. | `osclip_oc10_vietqr_route_continuous_across_guest_session` (probe Node xuyên 2 bước + request xen giữa & trước close), `M15` | RED: dùng `page.route`/`page.unroute` → GREEN (`PASS` + M15 PASS) |

### 3.2. Tài liệu hoá vòng đời file kỳ vọng, sink CLI & giới hạn còn lại

- **Vòng đời `.build/web-lifecycle-20261113/copy-qr-private-expected.json` (`OC4`):** File này do `docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/read_copy_qr_expected.py` (producer bên ngoài gói này) tạo trên máy chạy runtime. Harness chỉ đọc chỉ-đọc với kiểm tra single-link/non-reparse, không sửa/xoá file đầu vào dùng chung này và ghi rõ trách nhiệm dọn sạch nó thuộc quy trình kết thúc phiên runtime của điều phối viên.
- **Gói bằng chứng công bố (`OC4`/`OC5`):** Chỉ các file báo cáo/metadata đã được redaction trong allowlist review được phép xuất/công bố; các thư mục tạm `.build/bh07-osclip-private/`, `.build/` và `.playwright-cli/` tuyệt đối nằm ngoài danh sách đóng gói bằng chứng.
- **Giới hạn Win32 còn lại (`OC2`):** `GetClipboardOwner` → `GetWindowThreadProcessId` định danh cửa sổ giữ quyền sở hữu tại thời điểm snapshot; trên cùng desktop Windows ở cùng mức integrity (UIPI), một tiến trình khác có thể truyền HWND của tiến trình khác vào `OpenClipboard`, hoặc một clipboard monitor bên thứ ba có thể đọc clipboard bất đồng bộ. Do đó môi trường chạy runtime vẫn bắt buộc desktop riêng biệt, sạch và không có thao tác copy hoặc app quản lý clipboard nền từ bên ngoài.

---

## 4. Lệnh kiểm chứng sau Sửa vòng 1 (TDD RED → GREEN)

### 4.1. Mốc RED trước khi sửa code (`task-339`, trên code R0)

Chạy bộ controls mới (23 controls) trên script R0 trước khi sửa OC1–OC10: exit code `1`, `{"total_controls":23,"failed_controls":12}` (FAIL đúng ở Control 2 `ClearCalls`, Control 11 canary driver sót, Control 13 thiếu `CreateOwnerWindow`, `osclip_oc1`, `osclip_oc2`, `osclip_oc3`, `osclip_oc4`, `osclip_oc5`, `osclip_oc6`, `osclip_oc7`, `osclip_oc8`, `osclip_oc10`).

### 4.2. Kiểm chứng GREEN cuối cùng trên các file bàn giao

#### Cú pháp JS template
```powershell
node --check scripts/bh07_browser/web_copy_os_clipboard_scenario.js
```
Kết quả: Exit code `0` (không có lỗi cú pháp).

#### Bộ controls offline (`23/23 PASS`, `failed_controls: 0`, `M1–M15 PASS`)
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
osclip_oc1_win32_owner_hwnd_required_and_null_owner_blocked PASS
osclip_oc2_writer_pid_provenance_and_sequence_strictness PASS
osclip_oc3_conditional_cleanup_order_formats_and_verdict_priority PASS
osclip_oc4_private_driver_ephemeral_cleanup_across_all_exits PASS
osclip_oc5_cli_sink_audit_and_canary_scan PASS
osclip_oc6_no_unkeyed_hashes_and_per_run_hmac_key_discarded PASS
osclip_oc7_win32_native_error_checks_and_clear_semantics PASS
osclip_oc8_js_equivalent_phone_regex_and_counts_summary_structure PASS
osclip_oc10_vietqr_route_continuous_across_guest_session PASS
  mutant M1 PASS: weak mode check accepted Cohost_Copy with ExitCode=0
  mutant M2 PASS: sentinel unchanged reached Cohost oracle and produced COHOST_TITLE_MISSING
  mutant M3 PASS: Trim() mutant falsely accepted trailing CRLF
  mutant M4 PASS: dropped counts check leaked wrong count 20
  mutant M5 PASS: dropped forbidden increment leaked 200,000 VND
  mutant M6 PASS: dropped document_time_origin check accepted mismatched origin
  mutant M7 PASS: dropped clipReadErr misclassified injected read exception as CLIPBOARD_EMPTY
  mutant M8 PASS: dropped finally Clear left written clipboard text intact
  mutant M9 PASS: dropped Firefox PID ownership check accepted rogue PID 8888 as PASS
  mutant M10 PASS: dropped sequence_delta>=1 check accepted delta=0 as PASS
  mutant M11 PASS: dropped Touched guard wiped untouched pre-existing clipboard
  mutant M12 PASS: reordered verdict precedence masked cleanup ERROR behind exit 4
  mutant M13 PASS: stubbed private cleanup left M13_ACCT_777 inside disk .js driver
  mutant M14 PASS: .NET \b boundary mutant missed Unicode-adjacent phone digits
  mutant M15 PASS: dropped vietqr_escaped_count>0 check accepted escaped VietQR request
osclip_isolated_single_line_mutants PASS
{"total_controls":23,"failed_controls":0,"file_sha256":{"common":"ba38388b21eae72e4e8894ba5c8142fefe66b8553f2c131ad99c704abf91d6a1","guarded_run":"5717dfad691f53000eab1ece06483295ea307fd90f1f45803d80c8c2b822fdc8","twophase":"059e75d57a3e6a7288c53741bd1a8509c329c47a07653738b7022fc8a0e1dc76","observer":"88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d","os_clipboard_harness":"c1d6b1e2ce3fa0552166771588fccc33ce7ae7a74e01788b41f795cf60ba79ee","os_clipboard_template":"b582fb0dce9e35381a893e7531df7476c860575e3ca5420fda8ea62593f44f6c","os_clipboard_controls":"d0524e18e3d69b20e87e140766c43e9f663db5659cacf220c05ad8822cb915a5"}}
```

#### DryRun `-Mode cohost_copy`
```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode cohost_copy
```
Kết quả: Exit code `0`, `invocation_id: "77c443960431"`, `"ok": true`, `"dry_run": true`, `"mode": "cohost_copy"`, `"browser_guard_mode": "precondition"`, `"same_session_planned": false`, `"private_driver_dir": ".build/bh07-osclip-private/inv-77c443960431"`, `"private_driver_ephemeral": true`, `"scenario_template_sha256": "b582fb0dce9e35381a893e7531df7476c860575e3ca5420fda8ea62593f44f6c"`, `"config_sha256": "73e8993e44d750674a60985ec3716720048821d081598d56e84a4527cd917362"`, `"config": {"browser":{"browserName":"firefox","launchOptions":{"headless":false}}}` và khối `measurement_contract` cập nhật (`writer_provenance_api`, `writer_provenance_limits`, `format_empty_verification_api`, `correlation_hash_mode`, `sequence_delta_rule`, `vietqr_block_scope`).

#### DryRun `-Mode guest_qr`
```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode guest_qr
```
Kết quả: Exit code `0`, `invocation_id: "fb091ed34ec8"`, `"ok": true`, `"dry_run": true`, `"mode": "guest_qr"`, `"browser_guard_mode": "precondition"`, `"same_session_planned": true`, `"private_driver_dir": ".build/bh07-osclip-private/inv-fb091ed34ec8"`, `"private_driver_ephemeral": true`, `"expected_receiver_path": ".build/web-lifecycle-20261113/copy-qr-private-expected.json"`, `"expected_receiver_file_present": false` (do chưa chạy producer trên máy), `"step1_name": "guest_copy_account"`, `"step2_name": "guest_copy_reference"`, cùng `-s=bh07-ffclip-fb091ed34ec8-gqr`, `"scenario_template_sha256": "b582fb0dce9e35381a893e7531df7476c860575e3ca5420fda8ea62593f44f6c"`.

---

## 5. Danh mục `NOT RUN` (bắt buộc chạy kiểm chứng sau review)

- **Chưa chạy smoke Win32 clipboard thật trên desktop thử nghiệm (`OC1`/`OC2`/`OC7`):** Chưa thực thi vòng ghi sentinel → đọc snapshot nguyên tử (`GetClipboardOwner` / `GetWindowThreadProcessId` / `CF_UNICODETEXT` / `GetClipboardSequenceNumber`) → xoá + `CountClipboardFormats == 0` qua `RealClipboardWin32Api` trên phiên desktop thật; toàn bộ 23 controls chỉ chạy trên mock / seam C# `Bh07Oc1SimWin32` và mock `page` Node.
- **Chưa chạy runtime Firefox headed thật (`-Mode cohost_copy` và `-Mode guest_qr`) qua `playwright-cli`:** Chưa đo hành vi viết clipboard thật của Firefox, chặn `https://img.vietqr.io/**` trên Flutter web thật, hay sink `.playwright-cli/` thật sau một phiên live.
- **Chưa chạy Docker, Supabase local/staging, Flutter analyze/test, hoặc `read_copy_qr_expected.py`.**
- **V2 / V2b / BH-07 / V8 vẫn chưa nghiệm thu; không merge/deploy/pilot/BH-08.**
