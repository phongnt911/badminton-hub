# Bàn giao kỹ thuật: Đo clipboard Firefox headed mặc định qua OS clipboard Windows (Chờ review — Vòng sửa 2/2)

**Trạng thái vòng 3:** Có bản sửa trực tiếp của Codex trên `1f8825f`, chờ điều phối viên chạy lại controls, DryRun và smoke. Các mục ghi vòng sửa 2 giữ mốc bằng chứng của AGY.

**Vai trò triển khai:** Antigravity (AGY) — Vòng sửa 2/2 (vòng cuối của AGY)  
**Nhánh / Commit nền trước gói:** `feat/bh07-completion-local` tại `ee5325c183c4152a5582a72a02c44b811d482812` (R0 đã review tại `a62ee1e670773a46b81f7df677c59485af4587e5`; gốc trước gói tại `42515fd51c889710e766696405218f16b19a55df`; không tạo commit mới)  
**Ngày cập nhật vòng sửa 2:** 2026-12-01  
**Phạm vi sửa/thêm:** Chỉ 4 file trong gói (`web_copy_os_clipboard_scenario.js`, `firefox_headed_os_clipboard.ps1`, `firefox_headed_os_clipboard_controls.ps1`, tài liệu bàn giao này) và 1 script smoke mới được yêu cầu (`scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1`). **Không** sửa app/backend/migration, `AGENTS.md`, hoặc bất kỳ script/evidence/review hiện có nào. Không chạy trình duyệt thật, Docker hay SQL.

---

## 1. Quyết định chủ dự án — tiền đề chạy

Chủ dự án đã chốt ngày 01/12/2026 (trích nguyên văn):

> "Thu hẹp bằng tiền đề khai báo: chủ dự án chấp nhận tiền đề chạy: máy thử riêng, chủ dự án không thao tác/không copy, không phiên playwright-cli/clipboard khác chạy cùng. Sửa lỗi thật và đơn giản hóa; ghi các rủi ro tiến trình đồng thời là giới hạn đã khai."

### Giới hạn đã khai theo tiền đề chạy & đặc thù hạ tầng

- **Tiến trình đồng thời ngoài session / thao tác desktop (`OC2`/`OC3`/`OC5`):** Toàn bộ lần chạy runtime giả định máy thử Windows riêng biệt, chủ dự án không thao tác bàn phím/chuột/copy, và không chạy phiên `playwright-cli` hoặc app quản lý clipboard khác song song. Trên cùng desktop ở cùng mức UIPI, Win32 `GetClipboardOwner` → `GetWindowThreadProcessId` chỉ nhận diện cửa sổ sở hữu tại thời điểm snapshot nên về mặt kỹ thuật vẫn tồn tại rủi ro tiến trình ngang quyền race `OpenClipboard`, dùng HWND giả hoặc đọc clipboard bất đồng bộ; rủi ro từ tiến trình đồng thời được ghi nhận là giới hạn đã khai, không thêm cơ chế khoá đa tiến trình ngoài phạm vi.
- **Dọn `.playwright-cli/` (`OC5`/`OC11`):** Harness **không** tự xoá bất kỳ file nào trong `.playwright-cli/` (tránh rủi ro xoá nhầm khi có file sink); nếu phát hiện canary nhạy cảm nằm trên đĩa sau phiên chạy, verdict bị chặn `PASS` (`CLI_SINK_CANARY_DETECTED`, exit `1`) và liệt kê đường dẫn tương đối để người vận hành kiểm tra/dọn thủ công.
- **Quan sát VietQR sau lệnh `close` (`OC14`):** `playwright-cli close` đóng browser context JS làm `ctx[Symbol.for('bh07.vietqrGuard')]` kết thúc cùng context; mọi hoạt động mạng sau khi `close` đã chạy xong không còn đo được từ bên trong driver JS (`vietqr_post_close_telemetry: not_observable_after_cli_close_declared_limit`).

---

## 2. Danh sách file bàn giao và SHA-256

### 5 file thuộc gói bàn giao (SHA-256 lịch sử tại vòng sửa 2 — xem SHA hiện hành ngay dưới bảng)

| File | Mục đích | SHA-256 (từ output controls `30/30 PASS`) |
| --- | --- | --- |
| `scripts/bh07_browser/web_copy_os_clipboard_scenario.js` | Template driver Playwright 3 bước (`cohost_copy`, `guest_copy_account`, `guest_copy_reference`), chặn VietQR cấp context | `7d2a2c4fda4e0ddad23408db1805a39bf621d89c96c0bed17f8bce062ba36531` |
| `scripts/bh07_browser/firefox_headed_os_clipboard.ps1` | Harness Firefox headed có guard đo clipboard OS Windows qua `Win32Clipboard` | `b069e1b145a7d0340ebbf6ba0e4d2ec5401b409fedb533479fb0ad05e845e3b7` |
| `scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1` | Script smoke Win32 clipboard độc lập dùng lại adapter từ harness (`-DryRun` & tổng hợp) | `26f19548ad339ab732369fb445d405ede7984adb71002acefbd25f84fa996d28` |
| `scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` | Bộ controls offline (`30/30 PASS`, seam C# `OC1`/`OC3`/`OC7`/`OC13` và 15 mutant `M1–M15`) | `770a385e5b4fa776884299e211bbaa85bd81acd31396b258c80c44ca698f136d` |
| `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md` | Tài liệu bàn giao Chờ review (Vòng sửa 2/2) | *(chính file này)* |

**SHA-256 hiện hành** (sau các bản sửa trực tiếp của Codex, file cuối đổi ở `d19c7b9`; đính chính theo QA2 của [QA độc lập 02/12](firefox_independent_qa_20261202.md)):

| File | SHA-256 |
| --- | --- |
| `scripts/bh07_browser/firefox_headed_os_clipboard.ps1` | `7872f58c03f9e45664774af8d09b245a3905396c57e1f2e0ec4a67a282611327` |
| `scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` | `538dbd2d7a905f6627719cbb51ca63904f94f49fa256a9e48229df7c48869312` |
| `scripts/bh07_browser/web_copy_os_clipboard_scenario.js` | `bf726458f6da984c1acad94cdde4940882c3cc310608283c371c9f9b3ab35e2c` |
| `scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1` | `2818d07e9c8bf1530dcf06928e76159b9e8cec1f9ace49ee5058a7529ef5eca9` |

### File tái sử dụng giữ nguyên byte (SHA-256 tham chiếu từ controls)

- `scripts/bh07_browser/firefox_headed_common.ps1`: `ba38388b21eae72e4e8894ba5c8142fefe66b8553f2c131ad99c704abf91d6a1`
- `scripts/bh07_browser/firefox_headed_guarded_run.ps1`: `5717dfad691f53000eab1ece06483295ea307fd90f1f45803d80c8c2b822fdc8`
- `scripts/bh07_browser/firefox_headed_guarded_twophase.ps1`: `059e75d57a3e6a7288c53741bd1a8509c329c47a07653738b7022fc8a0e1dc76`
- `scripts/bh07_browser/firefox_native_window_observer.ps1`: `88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d`

---

## 3. Sửa vòng 2 (Đáp ứng review R2 `OC1–OC15`)

Tham chiếu báo cáo review R2: [firefox_os_clipboard_review_r1_20261201.md](firefox_os_clipboard_review_r1_20261201.md) (mục `## Vòng 2`). Các mục đã đóng ở R1 (`OC4`, `OC8`, `OC9` `M1–M15`, `OC10`) được giữ nguyên hành vi và bảo toàn toàn bộ kiểm thử hồi quy.

### 3.1. Bảng ánh xạ đầy đủ `OC1–OC15` → Cách sửa / thu gọn → Control kiểm chứng

| ID | Trạng thái từ R2 | Cách sửa thực tế / đơn giản hoá ở Vòng 2 | Control & Mutant kiểm chứng | Mốc RED (`task-606`) → GREEN (`task-764`) |
| --- | --- | --- | --- | --- |
| `OC1` | P1 mở R2 | `RealClipboardWin32Api.SetUnicodeTextBytes(byte[], out int win32Error)` chụp `Marshal.GetLastWin32Error()` **ngay lập tức** khi `SetClipboardData == IntPtr.Zero` trước `GlobalFree`/cleanup để không làm mất mã Win32 thật; `SetTextWithApi` giữ `HarnessOwnerHwndHex` và truyền đúng mã lỗi qua `SetResult`. | `osclip_oc1_win32_owner_hwnd_required_and_null_owner_blocked` (seam trả `win32_err = 5` dù cleanup vẫn chạy) | RED (`task-606`): mất `win32_err = 5` → GREEN (`PASS`) |
| `OC2` | P1 mở R2 | Lúc arm sentinel trước mỗi step, `Invoke-OsClipboardStep` đòi hỏi đồng thời `preSnap.sequence > 0`, `armedPid == $PID` (từ chối PID `0`), `armedHwnd == HarnessOwnerHwndHex` (`!= 0x00000000`), và hiệu `sequence` wrapped uint32 `>= 1` (`CLIPBOARD_SENTINEL_VERIFY_FAILED`). Ghi nhận giới hạn race tiến trình ngoài vào mục 1. | `osclip_oc2_arm_requires_harness_pid_hwnd_and_seq_increase`, `osclip_oc2_writer_pid_provenance_and_sequence_strictness`, `M9`, `M10` | RED (`task-606`): chấp nhận `owner_pid=0`/`delta=0` lúc arm → GREEN (`PASS`, M9/M10 `PASS`) |
| `OC3` | P1 mở R2 | Bổ sung `ClearIfExpected` nguyên tử (`ClearIfExpectedWithApi` / `Invoke-OsClipboardAtomicClear`): đọc `GetClipboardOwner`, `CountClipboardFormats`, `IsClipboardFormatAvailable` và gọi `EmptyClipboard` + kiểm `CountClipboardFormats == 0 && !CF_UNICODETEXT` **trong cùng một lần mở `OpenClipboard`/`CloseClipboard`**. Bảo toàn dữ liệu nếu thuộc owner ngoài hoặc `owner_pid == 0` còn format (chỉ bỏ lỗi cleanup nếu step trước đó đã bắt đúng mã `CLIPBOARD_WRITER_NOT_FIREFOX` / `CLIPBOARD_OWNER_UNKNOWN`). Khi `close` lỗi/timeout vẫn thử xoá clipboard nếu `Touched == $true` nhưng giữ verdict `ERROR` (exit `1`). | `osclip_oc3_conditional_cleanup_order_formats_and_verdict_priority`, `M11`, `M12` | RED (`task-606`): 2 lần mở rời + `close` lỗi bỏ qua xoá → GREEN (`PASS`, M11/M12 `PASS`) |
| `OC4` | Đóng R1 + gia cố `OC12` | Giữ nguyên tạo driver tạm trong `.build/bh07-osclip-private/inv-<id>/`, ẩn `driver_path` ở receipt Guest, xoá + xác minh vắng mặt trong `finally`; gia cố điều kiện sở hữu thư mục qua `OC12`. Vòng đời `copy-qr-private-expected.json` vẫn giữ ngoài gói (producer `read_copy_qr_expected.py`). | `osclip_oc4_private_driver_ephemeral_cleanup_across_all_exits`, `M13` | Duy trì GREEN (`PASS` + M13 `PASS`) |
| `OC5` + `OC11` | P2 mở + P1 mới R2 | **Thu gọn code:** Xoá bỏ logic tự xoá file trong `.playwright-cli/` khỏi `Complete-PlaywrightCliSinkAudit`; chỉ kiểm kê file mới/đổi so với `pre-inventory` và quét canary nhạy cảm. Phát hiện canary còn trên đĩa ⇒ gắn `private_canary_detected = $true`, ghi `canary_relative_paths`, chặn `PASS` bằng mã `CLI_SINK_CANARY_DETECTED` (exit `1`) để người vận hành tự dọn. `pre-inventory` thất bại ⇒ trả `CLI_SINK_PREINVENTORY_FAILED` (`ERROR`, exit `1`) trước khi gọi `open`. | `osclip_oc5_cli_sink_audit_and_canary_scan`, `osclip_oc11_cli_sink_preserves_files_and_preinventory_error_blocks_run` | RED (`task-606`): tự xoá sink / cho `open` khi pre-inventory lỗi → GREEN (`PASS`) |
| `OC6` | P2 mở R2 | Wrapper `Write-GuardedNormalizedDriverLog` bọc `Write-GuardedNormalizedDriverLogBase` theo policy `$script:OsClipPrivateLogPolicy`: ở Guest bước 1 **không bao giờ ghi `raw_output_sha256` xuống đĩa ngay từ đầu** (chỉ ghi `raw_output_hmac_12` + `raw_output_sha256 = $null`, bỏ kiểu ghi rồi scrub sau). Bắt buộc xác minh file log tồn tại & sạch digest sau step (`DRIVER_LOG_REDACTION_FAILED`). Di chuyển `finally { Array.Clear($ephemeralHmacKey, 0, ...) }` ra **ngoài cùng** bọc cả cleanup, sink audit và ghi receipt. | `osclip_oc6_no_unkeyed_hashes_and_per_run_hmac_key_discarded` | RED (`task-606`): Guest step 1 còn `raw_output_sha256` thô lúc vừa ghi hoặc thiếu outer `finally` → GREEN (`PASS`) |
| `OC7` | P2 mở R2 | `GetSnapshotWithApi` dò NUL 2 byte trên biên chẵn UTF-16LE trước rồi giải mã `[0..nulByteOffset]` bằng `new UnicodeEncoding(false, false, true)` (`throwOnInvalidBytes: true`), từ chối buffer có surrogate đơn (`0xD800`) hoặc byte lỗi với mã `CLIPBOARD_READ_FAILED`. | `osclip_oc7_win32_native_error_checks_and_clear_semantics` (thêm ca C# seam surrogate đơn `0xD800`) | RED (`task-606`): silent replacement cho surrogate đơn → GREEN (`PASS`) |
| `OC8` | Đóng R1 | Giữ nguyên regex biên ASCII JS (`(?<![A-Za-z0-9_])0[0-9]{8,10}(?![A-Za-z0-9_])`, `\+[0-9]{8,15}(?![A-Za-z0-9_])`), kiểm đúng 1 dòng đếm `2/0/2`, bác CR đơn. | `osclip_oc8_js_equivalent_phone_regex_and_counts_summary_structure`, `M14` | Duy trì GREEN (`PASS` + M14 `PASS`) |
| `OC9` | Đóng R1 | Duy trì 15 mutant `M1–M15` khẳng định trạng thái trung gian + outcome thay thế. Cập nhật `M9` (không giả clobber `OwnerPid=0` ở `close`, kiểm `step1` `PASS` giả cho PID `8888` và `ClearIfExpected` giữ nguyên `8888`) và `M11` (`-PreExistingOwnerPid $PID` để cô lập đúng guard `$Touched` thay vì đụng nhánh owner `0` của `OC3`). | `osclip_isolated_single_line_mutants` (`M1–M15`) | Duy trì GREEN (`15/15 PASS`) |
| `OC10` | Đóng R1 | Giữ nguyên `ensureGuestContextVietqrGuard` cài route ở mức `browserContext` từ trước `guest_copy_account` qua `guest_copy_reference` tới hết session. | `osclip_oc10_vietqr_route_continuous_across_guest_session`, `M15` | Duy trì GREEN (`PASS` + M15 `PASS`) |
| `OC12` | P1 mới R2 | Kiểm overlap `-OutDir` với `.build/bh07-osclip-private` trước khi tạo (`GUARD_INVALID_OUT_DIR`); chỉ đánh dấu `$privateSubDirCreated` / `$privateDriverPathsCreated` **sau** khi tự tạo thành công; `Remove-VerifiedPrivateRunArtifacts` chỉ xoá file thuộc danh sách sở hữu đã xác minh trong root và chỉ gọi `Directory.Delete($canonDir, $false)` không đệ quy khi `$DirCreatedByRun == $true`. | `osclip_oc12_private_dir_overlap_and_unowned_cleanup_blocked` | RED (`task-606`): nhận `OutDir` chồng lấn hoặc xoá thư mục chưa do lượt tạo → GREEN (`PASS`) |
| `OC13` | P1 mới R2 | Đánh dấu `$touchState['Touched'] = $true` **trước** lời gọi Win32 có thể ghi/xoá clipboard trong `SetTextWithApi` & `ClearIfExpectedWithApi`, đồng thời thêm `Test-ClipboardModifiedException` duyệt toàn bộ chuỗi `.InnerException` nhằm không đánh rơi cờ khi PowerShell bọc exception vào `MethodInvocationException`. | `osclip_oc13_touched_survives_powershell_method_invocation_exception` (ném thật qua `[Invoke()]` MethodInvocationException) | RED (`task-606`): `TargetInvocationException`/`MethodInvocationException` nuốt dấu chạm → GREEN (`PASS`) |
| `OC14` | P1 mới R2 | `web_copy_os_clipboard_scenario.js` chỉ tăng `routeAbortCount++` **sau** khi `await route.abort()` thành công (`try/catch/finally` cập nhật `pendingReqs = new Set()` và `abortFailedCount`), `finalizeGuestVietqrBlock` đòi `abortFailedCount === 0 && escapedCount === 0 && pendingReqs.size === 0 && seenCount === routeAbortCount`; harness xác nhận đủ 5 trường đếm và `seen == abort` (`VIETQR_ROUTE_INCOMPLETE`). Post-close telemetry ghi là giới hạn đã khai (mục 1). | `osclip_oc14_vietqr_abort_after_await_and_strict_counters` | RED (`task-606`): đếm abort trước `await` / thiếu `pendingReqs` → GREEN (`PASS`) |
| `OC15` | P2 mới R2 | Thêm `New-SanitizedVietqrReceiptBlock` chỉ sao chép đúng allowlist trường đã ép kiểu (`schema_valid`, enum `route_scope` `'context'|'invalid'`, `[bool]`, 5 `[int64]`), áp dụng đồng đều cả nhánh `PASS` và nhánh `FAIL` trong `Test-OsClipboardDriverPayload` và khi tạo receipt `step1`/`step2`. | `osclip_oc15_vietqr_block_allowlist_only_on_pass_and_fail` | RED (`task-606`): sót field lạ injected `url`/`secret` khi FAIL → GREEN (`PASS`) |
| Smoke Win32 | Yêu cầu mới R2 | Tạo `scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1` dot-source adapter trực tiếp từ `firefox_headed_os_clipboard.ps1` (guard `$MyInvocation.InvocationName -ne '.'`, lưu `$smokeDryRun` trước dot-source), kiểm 6 bước tổng hợp Unicode+CRLF (`Win32_err=5` lock đa tiến trình, bảo toàn owner ngoài, `CountClipboardFormats==0`). | `osclip_win32_smoke_script_dryrun_and_contract` | RED (`task-606`): chưa có file smoke → GREEN (`PASS`) |

---

## 4. Lệnh kiểm chứng Vòng 2 (TDD RED → GREEN)

### 4.1. Mốc RED trước khi sửa (`task-606`, chạy controls R2 trên code R1)

- Lệnh: `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1`
- Kết quả: Exit code `1`, `{"total_controls":30,"failed_controls":12}` — fail đúng 12 kiểm tra R2 (`oc1`, `oc2_arm`, `oc3`, `oc5`, `oc11`, `oc6`, `oc7`, `oc12`, `oc13`, `oc14`, `oc15`, `win32_smoke`), trong khi các mục đã đóng ở R1 đều giữ PASS.

### 4.2. Kiểm chứng GREEN cuối cùng sau toàn bộ chỉnh sửa cuối

#### Bộ controls offline (`30/30 PASS`, `failed_controls: 0`, `M1–M15 PASS`, `task-764`)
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
osclip_oc2_arm_requires_harness_pid_hwnd_and_seq_increase PASS
osclip_oc3_conditional_cleanup_order_formats_and_verdict_priority PASS
osclip_oc4_private_driver_ephemeral_cleanup_across_all_exits PASS
osclip_oc5_cli_sink_audit_and_canary_scan PASS
osclip_oc11_cli_sink_preserves_files_and_preinventory_error_blocks_run PASS
osclip_oc6_no_unkeyed_hashes_and_per_run_hmac_key_discarded PASS
osclip_oc7_win32_native_error_checks_and_clear_semantics PASS
osclip_oc8_js_equivalent_phone_regex_and_counts_summary_structure PASS
osclip_oc10_vietqr_route_continuous_across_guest_session PASS
osclip_oc12_private_dir_overlap_and_unowned_cleanup_blocked PASS
osclip_oc13_touched_survives_powershell_method_invocation_exception PASS
osclip_oc14_vietqr_abort_after_await_and_strict_counters PASS
osclip_oc15_vietqr_block_allowlist_only_on_pass_and_fail PASS
osclip_win32_smoke_script_dryrun_and_contract PASS
  mutant M1 PASS: weak mode check accepted Cohost_Copy with ExitCode=0
  mutant M2 PASS: sentinel unchanged reached Cohost oracle and produced COHOST_TITLE_MISSING
  mutant M3 PASS: Trim() mutant falsely accepted trailing CRLF
  mutant M4 PASS: dropped counts check leaked wrong count 20
  mutant M5 PASS: dropped forbidden increment leaked 200,000 VND
  mutant M6 PASS: dropped document_time_origin check accepted mismatched origin
  mutant M7 PASS: dropped clipReadErr misclassified injected read exception as CLIPBOARD_EMPTY
  mutant M8 PASS: dropped finally Clear left written clipboard text intact
  mutant M9 PASS: dropped Firefox PID ownership check caused step1 to PASS rogue PID 8888
  mutant M10 PASS: dropped sequence_delta>=1 check accepted delta=0 as PASS
  mutant M11 PASS: dropped Touched guard wiped untouched pre-existing clipboard
  mutant M12 PASS: reordered verdict precedence masked cleanup ERROR behind exit 4
  mutant M13 PASS: stubbed private cleanup left M13_ACCT_777 inside disk .js driver
  mutant M14 PASS: .NET \b boundary mutant missed Unicode-adjacent phone digits
  mutant M15 PASS: dropped vietqr_escaped_count>0 check accepted escaped VietQR request
osclip_isolated_single_line_mutants PASS
{"total_controls":30,"failed_controls":0,"file_sha256":{"common":"ba38388b21eae72e4e8894ba5c8142fefe66b8553f2c131ad99c704abf91d6a1","guarded_run":"5717dfad691f53000eab1ece06483295ea307fd90f1f45803d80c8c2b822fdc8","twophase":"059e75d57a3e6a7288c53741bd1a8509c329c47a07653738b7022fc8a0e1dc76","observer":"88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d","os_clipboard_harness":"b069e1b145a7d0340ebbf6ba0e4d2ec5401b409fedb533479fb0ad05e845e3b7","os_clipboard_template":"7d2a2c4fda4e0ddad23408db1805a39bf621d89c96c0bed17f8bce062ba36531","os_clipboard_win32_smoke":"26f19548ad339ab732369fb445d405ede7984adb71002acefbd25f84fa996d28","os_clipboard_controls":"770a385e5b4fa776884299e211bbaa85bd81acd31396b258c80c44ca698f136d"}}
```

#### Cú pháp JS template
```powershell
node --check scripts/bh07_browser/web_copy_os_clipboard_scenario.js
```
Kết quả: Exit code `0` (không có lỗi cú pháp).

#### DryRun script smoke Win32
```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1 -DryRun
```
Kết quả (exit code `0`):
```json
{"dry_run":true,"ok":true,"adapter_source":"scripts/bh07_browser/firefox_headed_os_clipboard.ps1","synthetic_only":true,"checks":0,"failed":0,"planned_checks":["create_owner_hwnd","write_and_read_synthetic_unicode_crlf","repeat_read_stable","second_process_lock_fails_with_win32_error_and_preserves_clipboard","external_owner_preserved_by_conditional_clear","owned_clear_verifies_zero_formats_and_destroy_hwnd"]}
```

*(Ghi chú minh bạch: trong lúc phát triển bản đầu trước khi sửa lỗi lưu `$smokeDryRun = [bool]$DryRun` trước lệnh dot-source harness, một lượt gọi `-DryRun` đã vô tình kích hoạt 6 bước smoke live trên chuỗi tổng hợp và trả `6/6` đạt cùng `win32_err: 5`, dọn sạch `format_after: 0`. Sau khi sửa dứt điểm lỗi scope `$DryRun`, bản smoke cuối chỉ chạy `-DryRun` như trên để giữ đúng kỷ luật không tự ý chạy smoke live trên bản cuối trước review.)*

#### DryRun harness `-Mode cohost_copy`
```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode cohost_copy
```
Kết quả: Exit code `0`, `invocation_id: "b5c1e9b20af4"`, `"ok": true`, `"dry_run": true`, `"mode": "cohost_copy"`, `"same_session_planned": false`, `"scenario_template_sha256": "7d2a2c4fda4e0ddad23408db1805a39bf621d89c96c0bed17f8bce062ba36531"`, `"config_sha256": "73e8993e44d750674a60985ec3716720048821d081598d56e84a4527cd917362"`, cùng khối `measurement_contract` mới (`cli_sink_audit_policy: "inventory_and_canary_scan_only_never_delete"`, `vietqr_post_close_telemetry: "not_observable_after_cli_close_declared_limit"`, `operator_host_clipboard_constraint`).

#### DryRun harness `-Mode guest_qr`
```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode guest_qr
```
Kết quả: Exit code `0`, `invocation_id: "ac714af5105b"`, `"ok": true`, `"dry_run": true`, `"mode": "guest_qr"`, `"same_session_planned": true`, `"expected_receiver_path": ".build/web-lifecycle-20261113/copy-qr-private-expected.json"`, `"expected_receiver_file_present": false`, `"scenario_template_sha256": "7d2a2c4fda4e0ddad23408db1805a39bf621d89c96c0bed17f8bce062ba36531"`.

---

## 5. Danh mục `NOT RUN` (chờ review & điều phối viên chạy)

- Điều phối viên đã chạy Win32 smoke thật tại `1f8825f`, log `.build/osclip-review/win32_smoke_real.log` ghi 6/6, exit `0`. Smoke trên bản sửa Codex ở mục 6 còn **NOT RUN**.
- **Chưa chạy runtime Firefox headed thật (`-Mode cohost_copy` và `-Mode guest_qr`) qua `playwright-cli`:** Chưa đo hành vi viết OS clipboard thật của Firefox, chặn `https://img.vietqr.io/**` trên Flutter web thật hay kiểm sink `.playwright-cli/` thật sau một phiên live.
- **Chưa chạy Docker, Supabase local/staging, Flutter analyze/test, hoặc `read_copy_qr_expected.py`.**
- **V2 / V2b / BH-07 / V8 vẫn chưa nghiệm thu; không merge/deploy/pilot/BH-08.**

## 6. Vòng 3 trên `1f8825f`

Codex sửa trực tiếp, không độc lập. Bằng chứng 30/30 controls và 6/6 smoke của điều phối viên thuộc `1f8825f`. Bản sửa cục bộ cần log mới. Lệnh và tiêu chí kiểm lại nằm trong [review vòng 3](firefox_os_clipboard_review_r1_20261201.md#vòng-3-1f8825f).

- Clipboard đã được lượt chạy chạm sẽ được dọn theo owner trước khi đóng Firefox, rồi được kiểm và dọn lại sau `close`. Cả hai lần dùng cùng thao tác kiểm owner và xóa trong một lần mở clipboard. Receipt ghi hành động trước `close` ở `clipboard_pre_close_action`. Lỗi `close` vẫn cho exit `1`.
- Cả hai lượt copy Guest vẫn dùng cùng tài liệu qua lần bấm copy thứ hai. Driver chuyển sang `about:blank` sau khi xác nhận snackbar và `timeOrigin`, rồi mới lấy bộ đếm VietQR cuối. Route giữ đến khi đóng context. `requestfailed` khi `abort()` đang chờ không tự tăng số request thoát. Promise reject, request hoàn tất, request chưa phân loại hoặc bộ đếm lệch đều chặn bước.
- Driver tạm được đăng ký ngay sau khi mở bằng `CreateNew`. Nếu ghi hoặc xác minh SHA lỗi, cleanup vẫn có đường dẫn do chính lượt chạy tạo. Cleanup kiểm thư mục và file trước khi xóa và chỉ xóa thư mục rỗng.
- Smoke dùng cùng adapter C# trên desktop và kiểm thêm PID, HWND, sequence đổi, nội dung tổng hợp còn nguyên sau lần từ chối dọn, exit tiến trình con và hủy HWND thành công. Log chỉ ghi cờ, mã lỗi và metadata. Seam OC1 dùng `1418` và `0` cho lỗi lúc ghi. Mã `5` trong log smoke cũ là lỗi mở khi tiến trình con giữ khóa.

## Điều phối viên kiểm sau sửa trực tiếp vòng 3 của Codex (01/12/2026)

Trên working tree chứa bản sửa trực tiếp OC16–OC19 của Codex (không độc lập), điều phối viên chạy đúng các lệnh Codex yêu cầu: controls `firefox_headed_os_clipboard_controls.ps1` 30/30 PASS exit 0; `node --check` template exit 0; DryRun `cohost_copy` và `guest_qr` exit 0; smoke `-DryRun` exit 0; smoke Win32 thật (dữ liệu tổng hợp, chủ dự án đã cho phép chạy không cần hỏi) 6/6 PASS exit 0. Điều kiện của kết luận "Đạt có điều kiện" vòng 3 đã đáp ứng. Runtime Firefox headed hai mode trên fixture app vẫn NOT RUN; Firefox clipboard chưa được nghiệm thu, full V2/BH-07/V8 chưa nghiệm thu.

## Runtime thật lần đầu (01/12/2026, điều phối viên chạy, không phải QA độc lập)

- **Chuẩn bị fixture (chủ dự án chọn "Chạy RPC app dưới quyền Owner"):** stack mới có seed `0099` ở `published` (lỗi `BILLING_NOT_FINALIZED`). Script dùng một lần [prep_session_0099.py](firefox_os_clipboard_runtime_20261201_evidence/prep_session_0099.py) (không qua review AGY/Codex) gọi với claims Owner A: `start_session` → `record_attendance` present ×2 → `finalize_session_charges` → `complete_session` → `record_cash_payment` 100000 cho Member A. Kết quả `completed` v3 / billing_input_version 3; `read_copy_qr_expected.py` xác nhận Guest A 100000/0/100000 + receiver. DB local 75→92 dòng (ghi lâu dài, chỉ stack local). Câu query in thông tin cuối script lỗi tên cột sau khi mọi RPC đã chạy (không ghi gì).
- **r1:** cả hai mode `PRECONDITION_FAILED` exit 3 — Firefox không foreground, bị 1 cửa sổ che 100% (chủ dự án đang dùng máy); driver không chạy, DB không đổi.
- **r2 ([script](firefox_os_clipboard_runtime_20261201_evidence/run_osclip_r2.ps1)):**
  - `cohost_copy` **PASS exit 0**: clipboard Windows đổi khỏi sentinel, owner thuộc cây Firefox (`verified_firefox_tree`), sequence delta 9 (≥1; ≠1 chỉ ghi nhận), oracle tiêu đề/đếm/forbidden OK, 8/8 mẫu foreground/không che, sink `.playwright-cli/` không canary, clipboard đã xoá và xác minh.
  - `guest_qr` **ERROR exit 1**: bước 1 (copy Số tài khoản) PASS — so khớp chính xác, owner thuộc cây Firefox, VietQR seen 1 / abort 1 / escaped 0; bước 2 (copy Nội dung) driver thoát nonzero (`DRIVER_NONZERO_EXIT`, `MISSING_DURING_RUN_SAMPLES`), thông điệp lỗi gốc không được giữ do chuẩn hóa log ⇒ nguyên nhân bước 2 UNKNOWN. Cleanup báo `CLI_SINK_CANARY_DETECTED`: Firefox ghi lỗi CORS của request VietQR bị chặn kèm nguyên URL (mã NH, số TK, số tiền, nội dung, tên chủ TK — dữ liệu fixture tổng hợp) vào console, `playwright-cli` lưu vào `.playwright-cli/console-*.log`. Điều phối viên đã xoá đúng file đó và xác minh vắng mặt, không còn file nào trong sink khớp mẫu.
  - Fingerprint trước/sau r2: 21 bảng / 92 dòng, chỉ khác `auth.refresh_tokens_id_seq` 3→5 (hai lần đăng nhập). File expected riêng tư đã xoá sau lượt chạy.
- **Kết luận runtime:** Firefox clipboard đo được ở mức hệ điều hành cho Cohost (PASS) và Guest bước 1 (PASS); Guest bước 2 chưa đo được; kênh console của Firefox làm lộ URL VietQR vào sink CLI. Firefox clipboard chưa nghiệm thu đầy đủ; full V2/BH-07/V8 chưa nghiệm thu.

## Codex sửa trực tiếp sau runtime r2

**Codex sửa trực tiếp, không độc lập.** Bản sửa nằm trong working tree trên `90570b1`. Receipt và log r2 được đọc để xác nhận driver bước 2 thoát `1`, có header lỗi và thiếu mẫu trong lúc chạy. Nguyên nhân lỗi driver r2 vẫn `UNKNOWN`.

- Khi driver thoát nonzero, receipt của bước có thêm `driver_error_code` và log chuẩn hóa ghi mã trong `driver_result`. `DRIVER_NONZERO_EXIT` vẫn phân loại kết quả. Harness chỉ nhận thông điệp một dòng trong phần `### Error` khớp chính xác mã cố định của template, ví dụ `GUEST_REF_COPY_BUTTON_NOT_VISIBLE`. Mọi nội dung khác cho `UNLISTED_DRIVER_ERROR`. Receipt và log chuẩn hóa chỉ nhận mã, không ghi thông điệp thô, stack hoặc lỗi Playwright.
- Route `https://img.vietqr.io/**` trả HTTP 404 cục bộ với body rỗng, `Content-Type: text/plain` và `Access-Control-Allow-Origin: http://127.0.0.1:8088`. Route ở cấp context qua hai bước và đến lúc đóng phiên. Gate vẫn yêu cầu `vietqr_seen_count = route_fulfilled_count`, không có request thoát, pending hoặc lỗi fulfill, và bước 1 phải có ít nhất một lần fulfill. Cả hai bước vẫn đòi thông báo “Không tải được ảnh QR...” cùng hướng dẫn chuyển khoản thủ công. Khi thiếu fallback, driver báo `GUEST_QR_FALLBACK_OR_FEE_UI_MISSING` ở bước 1 hoặc `GUEST_REF_QR_FALLBACK_OR_FEE_UI_MISSING` ở bước 2.
- Controls bổ sung ca nonzero có mã hợp lệ, thông điệp nối canary và `error_code` kiểu mảng chứa canary. Hai ca canary phải ra `UNLISTED_DRIVER_ERROR` và không để lại canary trong receipt hay log. Các probe Node kiểm timeout nút sao chép nội dung, phản hồi 404, route liên tục qua hai bước, thứ tự sự kiện và `fulfill()`, request thoát/lỗi, và trường hợp UI thiếu fallback. `node --check` và ba probe Node trích từ controls đã chạy exit `0` với mock.
- Codex chưa chạy PowerShell hoặc Firefox headed thật trên bản sửa. Điều phối viên cần xác nhận trên runtime rằng Firefox hiện đúng fallback, các bộ đếm khớp và console `.playwright-cli/` không chứa canary VietQR. Sink audit canary vẫn là gate bắt buộc. Firefox clipboard, V2, V2b, BH-07 và V8 vẫn chưa nghiệm thu.

Điều phối viên chạy từ thư mục gốc repo. Ghi log mới cho 30 nhóm controls (gồm M1–M15), hai DryRun harness và smoke DryRun.

```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode cohost_copy
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode guest_qr
pwsh -NoProfile -File scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1 -DryRun
```

## Codex sửa trực tiếp sau runtime r8

Điều phối viên chạy r8 trên `aa638b5`. Receipt gốc ghi `cohost_copy` PASS. Guest bước 1 PASS với `exact_equal`, `verified_firefox_tree`, VietQR fulfilled 1 / seen 1 / escaped 0 và sink audit có 0 canary. Guest bước 2 dừng ở `VIETQR_CONTEXT_ROUTE_INACTIVE` vì wrapper context của lần `run-code` thứ hai thiếu thuộc tính JS của lần đầu. Codex đối chiếu các trường trạng thái trên receipt r8 ở chế độ chỉ đọc.

- Bước 1 vẫn cài route 404 cục bộ ở cấp context trước khi điều hướng và yêu cầu ít nhất một lần fulfill. Ngay khi vào bước 2, driver cài route và listener mới trước khi đọc URL, đọc `timeOrigin` hoặc thao tác UI. Bước 2 dùng bộ đếm riêng, có thể bằng 0, và chốt sau khi tài liệu phí chuyển sang `about:blank`. Receipt bước 2 yêu cầu `steps.step2.vietqr_block.guard_reinstalled_in_step2` là boolean `true`.
- `measurement_contract.vietqr_inter_step_coverage` ghi rằng phạm vi route từ khi `run-code` bước 1 kết thúc đến khi guard bước 2 được cài chưa được xác minh. `route_kept_active_after_step` ghi việc driver để nguyên đăng ký route khi trả về. API `BrowserContext` không có phương thức tra handler đã đăng ký và `playwright-cli route-list` của bản cài chỉ đọc danh sách route do lệnh CLI quản lý. [Playwright BrowserContext](https://playwright.dev/docs/api/class-browsercontext#browser-context-route) · [Playwright CLI](https://github.com/microsoft/playwright-cli#network)
- `node --check` và ba probe Node với mock exit `0`. Probe wrapper mới tái hiện lỗi r8 trên template cũ. Trên template sửa, bước 2 hoàn tất copy, ghi bộ đếm riêng và chặn mutant bỏ cài guard trước thao tác đầu tiên trên trang. Controls PowerShell, DryRun và runtime Firefox headed trên bản sửa còn **NOT RUN**. Đây là lượt Codex sửa trực tiếp, không độc lập.

Điều phối viên chạy controls và DryRun từ gốc repo. Khi chạy live, dùng tiền đề r8 với fixture local, file expected riêng tư, build đã đối chiếu và cửa sổ Firefox foreground/không che. Dùng nhãn và thư mục log mới cho r9, rồi đối chiếu fingerprint trước/sau theo quy trình r8.

```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode guest_qr
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -Mode cohost_copy -Label osclip-r9-cohost-copy -DriverTimeoutSeconds 300 -MaxSamples 600
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -Mode guest_qr -Label osclip-r9-guest-qr -DriverTimeoutSeconds 300 -MaxSamples 600
```

Đối chiếu hai bước Guest cùng session và cùng tài liệu tới lần copy thứ hai, clipboard so khớp chính xác và owner thuộc cây Firefox. Kiểm cờ cài guard bước 2, `seen = fulfilled` ở từng bước, zero escaped/pending/fulfill-failed, sink 0 canary và cleanup. Firefox clipboard, V2, V2b, BH-07 và V8 vẫn chưa nghiệm thu.

## Runtime r3–r9 và kết quả cuối (01/12/2026, điều phối viên chạy, không phải QA độc lập)

- **r3–r7 `PRECONDITION_FAILED` (exit 3, driver không chạy, DB/clipboard không đổi):** guard từ chối đúng. Nguyên nhân quan sát được bằng z-order (chỉ tên process, không tiêu đề): (a) cửa sổ PowerShell phóng to đang foreground che Firefox; (b) cửa sổ `NVIDIA Overlay` toàn màn hình nằm trên Firefox (chủ dự án tắt overlay trong NVIDIA App; thử dừng process theo cho phép của chủ dự án không hiệu quả vì process tự khởi động lại); (c) sau Win+D, foreground thuộc desktop nên Firefox khởi chạy nền không được Windows cho lên foreground. Điều kiện chạy được: terminal chạy phiên điều phối đang active (Firefox là tiến trình con của nó), NVIDIA Overlay tắt, chủ dự án không thao tác. Guard không bị nới.
- **r8:** `cohost_copy` PASS; `guest_qr` bước 1 PASS, sink không canary (fulfill-404 đã đóng rò URL qua console); bước 2 `VIETQR_CONTEXT_ROUTE_INACTIVE` do trạng thái guard gắn vào wrapper context không tồn tại qua các lần `run-code` → Codex sửa trực tiếp (`91b540c`, không độc lập): bước 2 cài lại guard trước mọi thao tác.
- **r9 — PASS cả hai mode** ([script](firefox_os_clipboard_runtime_20261201_evidence/run_osclip_r9.ps1)), Firefox headed cấu hình mặc định, harness tại `91b540c`. Chú thích đầu script (`runtime r1`, `247abaa`) kế thừa nguyên văn từ mẫu r1 vì bản r9 chỉ đổi đường dẫn/nhãn bằng `sed`; script được giữ nguyên byte như đã chạy, harness thực tế lúc chạy r9 là `91b540c`:
  - `cohost_copy` PASS exit 0: oracle tiêu đề/đếm/forbidden OK, owner clipboard thuộc cây Firefox, sequence delta 9, 8/8 mẫu foreground/không che, sink được kiểm kê nhưng KHÔNG quét canary (`private_canary_scan_performed=false`, vì mode này không nạp file expected receiver), clipboard xoá và xác minh.
  - `guest_qr` PASS exit 0: bước 1 Số tài khoản và bước 2 Nội dung đều so khớp chính xác (ordinal, không cắt/chuẩn hóa), owner thuộc cây Firefox; VietQR bước 1 fulfilled 1/seen 1/escaped 0, bước 2 guard cài lại, seen 0; 7 + 15 mẫu foreground/không che; sink không canary; clipboard xoá và xác minh.
  - Fingerprint trước/sau r9: 21 bảng/92 dòng, chỉ khác `auth.refresh_tokens_id_seq` 7→9 (hai lần đăng nhập). File expected riêng tư đã xoá; không file nào trong `.playwright-cli/` khớp mẫu dữ liệu receiver.
- **Giới hạn:** một lượt PASS, một máy/màn hình; tiền đề chạy do chủ dự án duyệt (tiến trình đồng thời là giới hạn đã khai); khoảng giữa hai bước Guest không chứng minh có route chặn VietQR; các bản sửa sau review vòng 3 do Codex sửa trực tiếp, chưa có review độc lập sau sửa; fixture `0099` được chuẩn bị bằng script dùng một lần chưa review. Firefox clipboard có bằng chứng runtime local cho hai luồng copy; full V2/BH-07/V8 chưa nghiệm thu, không merge/deploy/pilot/BH-08.


## Sửa tài liệu sau review AGY (AR2, 01/12/2026)

Điều phối viên sửa câu chữ r9 theo AR2 của [review AGY](firefox_os_clipboard_review_agy_20261201.md): `cohost_copy` không quét canary sink; quét canary chỉ có ở `guest_qr` (`private_canary_scan_performed=true`, 0 khớp); chú thích đầu script r9 là kế thừa từ mẫu r1. AR1 (control OC14) giao Codex sửa trực tiếp.

## Codex sửa trực tiếp AR1

- OC14 thêm ca `stuck`, giữ `fulfill()` pending suốt vòng chờ và đòi đúng `VIETQR_ROUTE_COUNTERS_INCOMPLETE`. Điểm đọc bộ đếm chỉ được gắn vào bản driver trong bộ nhớ của probe. Khi `fulfill()` đang chờ, bộ đếm phải bằng `0`. Mutant dời phép tăng lên trước `await route.fulfill(...)` phải bị bắt tại chính kiểm tra này với giá trị thực tế `1`, kỳ vọng `0`.
- Codex tự kiểm bằng Node v24.21.0 với probe trích từ OC14 và driver `guest_copy_account` dựng từ template. Probe cũ lọt mutant. Probe đã sửa in `OC14_FULFILL_AWAIT_AND_FALLBACK_OK` và từ chối bản driver mutant ở kiểm tra bộ đếm. Bộ controls PowerShell đầy đủ còn **NOT RUN**.

Điều phối viên chạy từ gốc repo và kiểm tra `failed_controls: 0` cùng kết quả PASS của `osclip_oc14_vietqr_fulfill_after_await_and_strict_counters`.

```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1
```
