# Bàn giao kỹ thuật: Harness kiểm thử vòng đời Android emulator (BH-07 V2 Giai đoạn 1 — Chờ review)

- **Trạng thái:** Chờ review (người triển khai không tự ghi Đạt; runtime thật chưa chạy)
- **Người triển khai:** Antigravity (AGY)
- **Nhánh và mốc lịch sử:**
  - Nhánh: `feat/bh07-completion-local`
  - Base trước giai đoạn 1: `bd7ffed1f70f8d8ac6731af7cbc9e00651ba8620` (`bd7ffed`)
  - Mốc code được Codex review R1 (trạng thái trước khi commit): `f11d4f77582d77b32a93d8d491819fc6e4037b13` (`f11d4f7`)
  - HEAD hiện tại (chứa báo cáo review R1): `9e94cf8bef9c910b2691e4cfc36f1c34a9d577e4` (`9e94cf8`)
  - Bản sửa Vòng 1/2: working tree chưa commit trên `9e94cf8`
- **Ngày cập nhật:** 2026-12-02
- **Phạm vi thay đổi:** Chỉ cập nhật đúng 5 file của gói dưới `scripts/bh07_android/` và `docs/reviews/bh07/`. **Không** sửa app (`lib/`), backend/migration (`supabase/`), `AGENTS.md`, hay bất kỳ script/evidence hiện có nào.

---

## 1. Danh sách file và SHA-256 hiện hành (sau Vòng sửa 1)

| File | Mục đích | SHA-256 (từ output controls `27/27 PASS`) |
| --- | --- | --- |
| [`scripts/bh07_android/android_lifecycle_fixture.py`](../../../scripts/bh07_android/android_lifecycle_fixture.py) | Fixture & DB oracle riêng cho Android (`seed\|offline\|completed\|cleanup`, nhãn `android(-r[1-9])?`, guard Docker context/container local, atomic ownership pre-journal, khóa `FOR UPDATE`, PK tổng hợp `(actor_user_id, operation, request_id)`, scrub UUID sau cleanup, tách lỗi `collection` exit `1` vs `oracle` exit `2`) | `97fd0f4e40ee82b1b64fb44a6bd38d9e4d88448fdb60909c087ddda75637c2c2` |
| [`scripts/bh07_android/android_ui.ps1`](../../../scripts/bh07_android/android_ui.ps1) | Thư viện điều khiển UI Android qua `adb` (guard emulator/AVD/APK/local-config, `uiautomator dump` vào path riêng tư `/data/local/tmp/bh07_ui_dump_<token>.xml` + xóa xác minh vắng mặt, parse XML chống XXE, tìm `content-desc` exact/regex, tap tâm `bounds`, `input text` thoát shell/`%s`, shared `DeadlineUtc` cho cả `dump`/`cat`/cuộn) | `ba39d79fc9b38be9f9e4837854d4b19ff19b2ee782002ec24880e00d1acbeb3f` |
| [`scripts/bh07_android/android_lifecycle_run.ps1`](../../../scripts/bh07_android/android_lifecycle_run.ps1) | Kịch bản E2E Owner (a–f), guard target trước đổi trạng thái, chụp/khôi phục đúng trạng thái `adb reverse` ban đầu (`--no-rebind`), điểm danh động theo hàng, cửa sổ quan sát offline đa mẫu + kiểm tra trước reconnect, `DryRun`/receipt/error JSON nhất quán redaction + không nhận `-Label` chứa UUID, exit `0/1/2` | `07bd675511edd398f8cdc1db12be18dc2f27945f88cc62192bb8590297cfcf94` |
| [`scripts/bh07_android/android_lifecycle_controls.ps1`](../../../scripts/bh07_android/android_lifecycle_controls.ps1) | Bộ controls offline (`27/27 PASS`, `failed_controls: 0`) gồm mock `docker.cmd` đánh giá bảng SQL/khóa tổng hợp thật, mock `adbRunner`, bộ tái hiện `AN1–AN12` và 7 mutant (`M1–M3, M4a, M4b, M5, M6`) | `b51af904fb5e8c82d2a4fccd955b833b56f4349d9a4ab255ff6fcd855f1670ab` |
| [`docs/reviews/bh07/android_lifecycle_handoff_20261202.md`](android_lifecycle_handoff_20261202.md) | Tài liệu bàn giao Chờ review (chính file này) | *(tài liệu bàn giao)* |

---

## 2. Thiết kế và bảo đảm kỹ thuật (tại sao -> làm thế nào)

### 2.1. `android_lifecycle_fixture.py`
- **Tại sao:** Bản Web (`docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py`) gán cứng đường dẫn `docker.exe` cũ, chỉ nhận `edge|firefox`, đọc wire log Playwright để đối chiếu `request_id`/`payload`, và xuất ra `.build/web-lifecycle-20261113/`. Android chạy app native debug không qua Playwright và cần tách biệt hoàn toàn.
- **Làm thế nào:**
  - **Guard Docker local (`AN4`):** Trước mọi lệnh `psql`, kiểm tra `docker context show == 'default'`, `docker context inspect` trỏ endpoint local (`npipe://` hoặc `unix://`), và `docker inspect bh07-android-db` khớp `Running=True`, `Image=postgres:17`, network `bh07-android-network`, có `POSTGRES_PASSWORD=`.
  - **Atomic lock + pre-journal (`AN2`):** Dùng khóa file độc quyền `<label>.op.lock` (`O_CREAT | O_EXCL`). Sau preflight DB `collision == 0` và `title_collision == 0`, tạo file `<label>-ownership.json` một cách nguyên tử (`O_CREAT | O_EXCL`, `0600`, `fsync`) với `sql_attempted: True`, `created: False`, `run_id`, `session_sha12` **trước** khi gửi `INSERT`. Nếu DB đã `COMMIT` nhưng `read_back` lỗi hoặc tiến trình sập giữa chừng, `cleanup` chấp nhận marker của chính `run_id` có `sql_attempted: True` để thu hồi hàng DB.
  - **Khóa tổng hợp `(actor_user_id, operation, request_id)` & khóa hàng (`AN3`):** CTE `session_mapped_audits` ánh xạ tường minh từng `audit_events.action` (`START_SESSION`, `ADD_SESSION_PLAYER`, `DECIDE_REGISTRATION`, `RECORD_ATTENDANCE`, `BILLING_FINALIZED`, `SESSION_COMPLETED`) sang `operation` tương ứng và đối chiếu đủ 3 thành phần `(actor_user_id, operation, request_id)` — **không** dùng `request_id IN (...)` trần. Trong `cleanup`, khóa hàng `sessions` bằng `FOR UPDATE` (kiểm tra `description = marker`), chụp danh sách bộ 3 khóa tổng hợp trước giao dịch xóa, xóa đúng bộ khóa đó rồi kiểm lại cả `result`/`payload_hash` lẫn danh sách bộ 3 khóa tổng hợp `VALUES (...)` sau khi `audit_events` đã xóa. Sau khi `verified_absent == True`, ghi đè xóa sạch UUID thô/marker trong ownership receipt (`scrubbed_after_cleanup: True`).
  - **Phạm vi oracle completion & tách lỗi (`AN1`, `AN11`):** Bổ sung `unmapped_session_audits == 0` và `total_session_audits == total_session_operations == matched_session_op_audit_pairs` để bảo đảm suốt lượt chạy chỉ có đúng 1 `complete_session` và 1 `SESSION_COMPLETED` cho buổi (không có operation/audit thừa). Lỗi Docker/SQL/preflight/JSON trả `error_kind: "collection"` (exit `1`); sai số đếm/trạng thái DB trả `error_kind: "oracle"` (exit `2`).

### 2.2. `android_ui.ps1`
- **Tại sao:** Flutter Android xuất semantics qua `uiautomator dump`, đồng thời bản gốc dùng `/sdcard/` (nhiều app đọc được), kiểm deadline sau khi dump xong, và chưa khóa target emulator/APK trước khi `pm clear`.
- **Làm thế nào:**
  - **Guard thiết bị/APK/local-config (`AN4`):** `Assert-AndroidDeviceReady` bắt buộc `$DeviceSerial` dạng `emulator-\d+`, `get-state == device`, `ro.kernel.qemu == 1`, AVD khớp `bh07_api36` (`ro.boot.qemu.avd_name` / `ro.kernel.qemu.avd_name` / `adb emu avd name`), `.build/android-local-runtime/flutter-local.json` có `APP_ENV == test`, `SUPABASE_URL == http://127.0.0.1:54321` và có `SUPABASE_ANON_KEY`, và `sha256sum` của APK cài qua `pm path` khớp SHA-256 file `build/app/outputs/flutter-apk/app-debug.apk`.
  - **Shared `DeadlineUtc` (`AN8`):** `Wait-AndroidUiCondition`, `Find-AndroidUiNodeWithScroll` và `Get-AndroidUiDump` dùng chung một mốc `[datetime]$DeadlineUtc`: tính `Get-RemainingDeadlineMs` trước mỗi lệnh `uiautomator dump`, `exec-out cat`, `input swipe` và `Sleep`, đồng thời từ chối mẫu XML hoàn thành sau `$DeadlineUtc` bằng `UI_WAIT_TIMEOUT`.
  - **Path dump riêng tư & xác minh xóa (`AN9`):** Đổi từ `/sdcard/...` sang `/data/local/tmp/bh07_ui_dump_<token>.xml` theo từng `invocation_id`; `Remove-AndroidUiDumpFile` chạy `rm -f` và kiểm `test ! -e` trả `ABSENT`, ném `UI_DUMP_CLEANUP_FAILED` nếu xóa hoặc xác minh thất bại.

### 2.3. `android_lifecycle_run.ps1`
- **Nhãn UI đối chiếu từ `lib/`:** `home_screen.dart` (`Buổi Chơi`, `Bạn đang xem dưới dạng khách`, `Đăng nhập`, `Buổi tôi quản lý`, `Đã công bố`, `Đã kết thúc`), `account_screen.dart` & `auth_screen.dart` (`Tài Khoản`, `Đăng Nhập / Đăng Ký`, nút exact `Đăng Nhập` vs tab `Đăng Nhập\nTab 1 of 3`, tile `Đăng xuất`, hộp thoại nút `Đăng Xuất`), `session_detail_screen.dart` (`Chi tiết buổi chơi`, `Bắt đầu buổi chơi`, `Đang diễn ra`, hàng `_PlayerRow` chứa tên người chơi + `Đã xác nhận · Có mặt` / nút `Có mặt`, `Tài chính & thu tiền`, `Tổng kết buổi`), `session_finance_screen.dart` & `domain_error.dart` (`Tài chính buổi`, `Chốt phí`, `Lý do *`, `Xác nhận`, `Đang hiệu lực`, `Kết thúc buổi chơi`, `Đồng ý`, lỗi offline `Đã xảy ra lỗi. Vui lòng thử lại sau.`), `session_summary_screen.dart` (`Tổng kết buổi`, `Tài chính tổng hợp`, `200,000 VNĐ`).
- **Sửa lỗi vận hành & hợp đồng:**
  - **`adb reverse` (`AN5`):** Chụp mapping ban đầu qua `Get-AndroidReverse54321Snapshot`; từ chối ngay (`REVERSE_CONFLICT` exit `1`) nếu `tcp:54321` đang trỏ đích khác; dùng `--no-rebind` khi tạo mapping; khối `finally` khôi phục đúng trạng thái ban đầu (giữ hoặc `--remove tcp:54321` và xác minh `--list`).
  - **Điểm danh động theo hàng (`AN6`):** Xác định thứ tự hiện có trên UI (hỗ trợ `Guest A` đứng trước `Member A`), khoanh vùng Y từ tiêu đề người chơi tới người chơi kế tiếp / tiêu đề phần tiếp theo (`Get-ScopedPlayerRowRegion`), đòi **đúng 1** nút `Có mặt` hợp lệ không bị cắt mép (`height >= 24`, nằm trọn trong vùng hàng), tự cuộn xuống khi hàng bị cắt ở mép dưới, và xác minh `Đã xác nhận · Có mặt` nằm trong chính vùng hàng vừa bấm.
  - **Cửa sổ quan sát offline đa mẫu (`AN7`):** Sau khi bấm `Đồng ý` khi offline, lấy mẫu XML liên tục hết cửa sổ cố định `OfflineObserveWindowMs` (`1500ms` mặc định khi chạy thật), **không** dừng ở mẫu lỗi đầu tiên, cộng thêm một lần kiểm `pre_reconnect` ngay trước khi khôi phục `adb reverse`; matcher thành công cấm nhận cả dạng gộp `^Tổng kết buổi(?:\r?\n|$)` và `^Hoàn tất buổi thành công(?:\r?\n|$)`.
  - **Redaction & exit code (`AN10`, `AN11`):** `Test-AndroidRunLabel` chặn UUID/32-hex trong `-Label`; `DryRun`, runtime receipt và outer `catch` đều qua `Assert-TextRedacted` (fallback lỗi chỉ ghi `label_sha12`, không lặp raw `-Label`). Gate kiểm chặt khớp `session_sha12`, `run_id`, `verified_absent -is [bool]`, phân biệt `FIXTURE_COLLECTION_ERROR` (exit `1`) với `GATE_NONZERO_EXIT` (exit `2`).
  - **Điều kiện khối `finally` (ghi đúng phạm vi code):** `finally` chỉ khôi phục trạng thái `adb reverse` ban đầu nếu guard target và snapshot ban đầu đã chạy; luôn chạy `Remove-AndroidUiDumpFile` (lỗi xóa/xác minh => `cleanupErrors`, ép exit `1`) nếu thiết bị đã qua guard; luôn gọi `cleanup` fixture khi `$fixtureSeedAttempted` là `true` (bật **trước** khi gọi `seed`) hoặc đã tồn tại `<label>-ownership.json`.

---

## 3. Lệnh đã chạy và kết quả thật (Vòng sửa 1)

### 3.1. Kiểm tra cú pháp Python fixture
Lệnh:
```powershell
python -I -m py_compile scripts/bh07_android/android_lifecycle_fixture.py
```
Kết quả: Exit code `0` (không có output lỗi).

### 3.2. DryRun runner chính
Lệnh:
```powershell
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_run.ps1 -DryRun
```
Kết quả (Exit code `0`):
```json
{
  "schema_version": 1,
  "dry_run": true,
  "ok": true,
  "invocation_id": "fa04639bd9c1",
  "run_id": "arun-fa04639bd9c1",
  "fixture_label": "android",
  "label": "android-lifecycle",
  "label_sha12": "f4d1948a407f",
  "device_serial": "emulator-5554",
  "expected_avd": "bh07_api36",
  "package_name": "com.badmintonhub.badminton_hub",
  "actor_role": "owner_a",
  "password_source": "local_test_default",
  "out_dir": ".build/bh07-android-lifecycle-run",
  "ui_lib_path": "scripts/bh07_android/android_ui.ps1",
  "ui_lib_sha256": "ba39d79fc9b38be9f9e4837854d4b19ff19b2ee782002ec24880e00d1acbeb3f",
  "fixture_script_path": "scripts/bh07_android/android_lifecycle_fixture.py",
  "fixture_script_sha256": "97fd0f4e40ee82b1b64fb44a6bd38d9e4d88448fdb60909c087ddda75637c2c2",
  "planned_reverse_spec": "tcp:54321",
  "offline_observe_window_ms": 1500,
  "keep_alive_drain_sec": 16,
  "planned_steps": [
    "target_guards_emulator_avd_apk_local_config_docker",
    "snapshot_reverse_no_rebind",
    "seed_fixture_pre_journal",
    "a_cold_start_pm_clear_owner_login",
    "b_open_fixture_start_dynamic_checkin_finalize",
    "c_offline_remove_reverse_observe_window_and_db_gate",
    "d_restore_reverse_retry_same_session_and_db_gate",
    "e_force_stop_reopen_still_authenticated",
    "f_logout_guest_state_no_session_residual",
    "cleanup_restore_initial_reverse_delete_fixture_verify_private_dump_absent"
  ],
  "declared_limits": {
    "offline_simulation": "adb reverse --remove tcp:54321 removes emulator loopback tunnel for tcp:54321 across all processes on emulator-5554; does not disable OS Wi-Fi/cellular interfaces",
    "device_scope": "Android emulator (bh07_api36) used in place of physical device; requires owner scope acceptance per bh07_readiness.md section 4.3",
    "request_id_and_payload_continuity": "NOT RUN in UI-only mode: unmodified debug APK + Kong do not emit client p_request_id or payload for failed offline HTTP call; DB gate verifies 0 -> 1 completion transition and 1:1 session audit/operation integrity only",
    "offline_ui_sampling": "Polled XML UI across fixed 1500ms observation window plus final pre-reconnect dump; transient success toast strictly between two XML polls stays NOT RUN",
    "test_credential_argv_telemetry": "Synthetic local test credential temporarily crosses adb shell input text argv; excluded from harness logs and receipts",
    "ui_prep_scope": "Start, dynamic row-scoped attendance check-in, and charge finalization run via real Android app UI before offline completion test"
  },
  "exit_code_convention": "0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=FAIL"
}
```

### 3.3. Bộ controls offline (sau sửa)
Lệnh:
```powershell
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_controls.ps1
```
Output đầy đủ (Exit code `0`, `27/27 PASS`):
```text
android_cli_params_dryrun_and_guards PASS
android_ui_xml_parse_multiline_entities_and_bounds PASS
android_ui_node_lookup_exact_regex_missing_ambiguous_disabled PASS
android_ui_input_text_escaping_and_privacy PASS
android_ui_wait_deadline_and_forbidden_state PASS
android_fixture_preflight_collision_and_gate_controls PASS
android_e2e_clean_pass_with_mock_adb_and_mock_docker PASS
android_e2e_node_not_found_fails_with_fixed_code_and_runs_cleanup PASS
android_e2e_offline_fake_success_and_missing_error_fail_exit_2 PASS
android_e2e_offline_gate_has_operation_fails_exit_2 PASS
android_e2e_completed_gate_count_not_1_fails_exit_2 PASS
android_e2e_reopen_lost_session_and_logout_residual_fail_exit_2 PASS
android_e2e_cleanup_always_restores_reverse_and_blocks_pass_on_cleanup_fail PASS
android_e2e_redaction_no_private_canaries_in_receipt_or_logs PASS
android_isolated_single_line_mutants PASS
android_an1_scope_and_completed_extra_operation_check PASS
android_an2_partial_seed_crash_recovery_and_hash_parity PASS
android_an3_duplicate_request_id_composite_pk_isolation PASS
android_an4_target_guards_block_unintended_targets_before_state_changes PASS
android_an5_reverse_initial_absent_and_conflict_handling PASS
android_an6_checkin_swapped_order_and_clipped_row PASS
android_an7_late_offline_fake_success_with_merged_summary PASS
android_an8_shared_deadline_rejects_overtime_dump_and_passes_remaining_timeout PASS
android_an9_private_dump_path_and_cleanup_verification_error PASS
android_an10_uuid_label_and_dryrun_redaction_blocked PASS
android_an11_collection_error_at_gate_exits_1_vs_oracle_exits_2 PASS
android_an12_sql_filter_contract_and_native_ui_variants PASS
{"total_controls":27,"failed_controls":0,"file_sha256":{"android_ui":"ba39d79fc9b38be9f9e4837854d4b19ff19b2ee782002ec24880e00d1acbeb3f","android_lifecycle_fixture":"97fd0f4e40ee82b1b64fb44a6bd38d9e4d88448fdb60909c087ddda75637c2c2","android_lifecycle_run":"07bd675511edd398f8cdc1db12be18dc2f27945f88cc62192bb8590297cfcf94","android_lifecycle_controls":"b51af904fb5e8c82d2a4fccd955b833b56f4349d9a4ab255ff6fcd855f1670ab"}}
```

---

## 4. Sửa vòng 1 (2026-12-02)

### 4.1. Kiểm chứng RED -> GREEN trước khi sửa
Trước khi sửa 4 file thực thi, bộ control tái hiện `AN1–AN11` chạy trên code `9e94cf8` cho kết quả **15 PASS / 11 FAIL RED** đúng từng lỗi (`total_controls=26, failed_controls=11`). Sau khi sửa và bổ sung `AN12` + `M4b` + `M6`, bộ control đạt **27/27 PASS** (`failed_controls: 0`).

### 4.2. Bảng đối chiếu AN1–AN13

| ID | Cách sửa ngắn gọn | Control kiểm chứng (từ RED -> GREEN) |
| --- | --- | --- |
| AN1 | Mở rộng gate DB kiểm `unmapped_session_audits == 0` và `total_session_audits == total_session_operations == matched_session_op_audit_pairs`; khóa verdict ở chuyển trạng thái `0 -> 1` và khai rõ `request_id_continuity: "not_observed_ui_only"` trong gate/receipt/`DryRun`/bàn giao. | `android_an1_scope_and_completed_extra_operation_check` |
| AN2 | Khóa file độc quyền `<label>.op.lock`; ghi ownership file nguyên tử (`O_CREAT\|O_EXCL`, `sql_attempted: True`, gắn `run_id`) trước khi gửi `INSERT`; đánh dấu `$fixtureSeedAttempted` trước `seed`; `cleanup` thu hồi hàng mang marker khi `sql_attempted: True`; ép khớp `session_sha12`, `run_id` và `verified_absent -is [bool]`. | `android_an2_partial_seed_crash_recovery_and_hash_parity` |
| AN3 | Khóa hàng `sessions` bằng `FOR UPDATE` (đòi `description = marker`); thay mọi truy vấn `request_id IN` trần bằng CTE ánh xạ đầy đủ `(actor_user_id, operation, request_id)`; giữ tập bộ 3 khóa chụp được sang bước kiểm lại `remaining` sau xóa `audit_events`. | `android_an3_duplicate_request_id_composite_pk_isolation` |
| AN4 | Runner kiểm serial `emulator-\d+`, `ro.kernel.qemu=1`, AVD `bh07_api36`, `flutter-local.json` (`test` + `http://127.0.0.1:54321`) và khớp `sha256sum` APK cài với `app-debug.apk` trước `reverse`/`pm clear`; fixture kiểm `docker context` local + `docker inspect bh07-android-db` trước mọi SQL. | `android_an4_target_guards_block_unintended_targets_before_state_changes` |
| AN5 | `Get-AndroidReverse54321Snapshot` chụp trạng thái ban đầu, chặn `REVERSE_CONFLICT` nếu `tcp:54321` trỏ cổng khác; dùng `--no-rebind` khi tạo mapping; khối `finally` khôi phục đúng trạng thái ban đầu rồi kiểm `--list`. | `android_an5_reverse_initial_absent_and_conflict_handling` |
| AN6 | Xác định thứ tự người chơi động từ cây UI; `Get-ScopedPlayerRowRegion` giới hạn `[MinTop, MaxTop)` theo hàng kế tiếp/heading; đòi đúng 1 nút `Có mặt` không bị cắt (`height >= 24`); cuộn có kiểm soát và xác minh `Đã xác nhận · Có mặt` trong chính vùng hàng đó. | `android_an6_checkin_swapped_order_and_clipped_row` |
| AN7 | Sau bấm offline, lấy mẫu XML suốt cửa sổ `OfflineObserveWindowMs` (`1500ms`), không dừng ở mẫu lỗi đầu tiên, cộng kiểm tra ngay trước reconnect; nhận cả nhãn gộp `^Tổng kết buổi(?:\r?\n|$)` và `^Hoàn tất buổi thành công(?:\r?\n|$)`. | `android_an7_late_offline_fake_success_with_merged_summary` |
| AN8 | Dùng chung `[datetime]$DeadlineUtc` qua `Get-AndroidUiDump`, `Wait-AndroidUiCondition`, `Find-AndroidUiNodeWithScroll`; tính `Get-RemainingDeadlineMs` trước `dump`/`cat`/`swipe`/sleep và loại mọi mẫu về trễ sau deadline (`UI_WAIT_TIMEOUT`). | `android_an8_shared_deadline_rejects_overtime_dump_and_passes_remaining_timeout`, `M6` |
| AN9 | Dump UI vào path riêng tư theo lượt `/data/local/tmp/bh07_ui_dump_<token>.xml`, xác minh vắng mặt sau `rm -f` (`UI_DUMP_CLEANUP_FAILED` => exit `1`); scrub UUID thô khỏi ownership sau `cleanup`; khai rõ giới hạn credential qua `adb` argv. | `android_an9_private_dump_path_and_cleanup_verification_error` |
| AN10 | `Test-AndroidRunLabel` từ chối chuỗi chứa UUID/32-hex; chạy `Assert-TextRedacted` cho `DryRun`, runtime receipt và error JSON; fallback lỗi dùng `label_sha12` thay cho `-Label` thô. | `android_an10_uuid_label_and_dryrun_redaction_blocked` |
| AN11 | Fixture trả `error_kind: "collection"` (exit `1`) cho lỗi Docker/SQL/preflight/JSON và `error_kind: "oracle"` (exit `2`) cho sai đếm DB; runner giữ tách biệt exit `1` (`FIXTURE_COLLECTION_ERROR`) vs `2` (`GATE_NONZERO_EXIT`), ưu tiên exit `1` nếu cleanup lỗi. | `android_an11_collection_error_at_gate_exits_1_vs_oracle_exits_2` |
| AN12 | Nâng cấp `mock_docker.py` đánh giá bảng mock `audit_events`/`operation_requests` theo SQL filter thật; thêm kiểm tĩnh hợp đồng SQL (`FOR UPDATE`, bộ 3 khóa PK, `VALUES`), biến thể dialog/summary, mutant `M4b` (cắt `actor_user_id` khỏi CTE SQL) và `M6`. | `android_isolated_single_line_mutants` (`M1–M6`), `android_an12_sql_filter_contract_and_native_ui_variants` |
| AN13 | Cập nhật chính xác mốc SHA (`bd7ffed` / `f11d4f7` / `9e94cf8` / working tree), giới hạn bảo đảm khối `finally`, bảng `AN1–AN13`, output mới và đưa đối chiếu `request_id`/`payload` cùng success thoáng qua giữa hai dump vào `NOT RUN`. | Rà soát đối chiếu trực tiếp mục 1–5 của tài liệu này |

---

## 5. Giới hạn đã khai và phần `NOT RUN`

### Giới hạn đã khai
1. **Mô phỏng offline bằng gỡ `adb reverse tcp:54321`:** Thao tác `adb reverse --remove tcp:54321` cắt đường hầm loopback tới stack local trên host (tạo lỗi kết nối TCP thật từ app tới `127.0.0.1:54321`) và ảnh hưởng mọi tiến trình dùng cổng `54321` trên `emulator-5554`; **không** tắt Wi-Fi/dữ liệu di động mức OS.
2. **Dùng Android emulator (`bh07_api36`) thay cho thiết bị thật:** Theo [`bh07_readiness.md`](bh07_readiness.md) §4.3, việc chấp nhận emulator thay cho ít nhất một thiết bị Android thật thuộc quyền quyết định phạm vi bằng văn bản của chủ dự án.
3. **Không quan sát được `request_id` / `payload` của lần bấm offline ở chế độ UI-only:** Khác với harness Web (chặn request từ trình duyệt), APK debug không sửa source app và Kong không log POST body không cho thấy `p_request_id` khi tunnel bị gỡ trước kết nối. Gate DB chỉ chứng minh buổi chuyển `0 -> 1` và toàn buổi trong lượt chạy chỉ có đúng 1 `complete_session` khớp 1:1 với `audit_events`.
4. **Cửa sổ quan sát UI dùng polling XML:** Runner lấy mẫu XML liên tục trong `OfflineObserveWindowMs` (`1500ms`) + kiểm lại trước reconnect, không thu được sự kiện toast thoáng qua nếu xuất hiện và tự tắt hoàn toàn giữa hai lần `uiautomator dump`.
5. **Credential test qua `adb shell input text`:** Mật khẩu fixture (`ownera@example.test`) đi qua tham số dòng lệnh của `adb shell input text` trong lúc nhập liệu (không dùng secret thật; không ghi vào log, error JSON hay receipt).

### Danh mục `NOT RUN`
- **Đối chiếu `request_id` và `payload` giống hệt nhau giữa lần bấm hoàn tất offline (request A) và lần retry online (request B):** `NOT RUN` (chưa có bằng chứng A == B ở cấp HTTP/RPC).
- **Thành công thoáng qua giữa hai lần poll XML trong pha offline:** `NOT RUN`.
- **Chưa chạy runtime thật trên Android emulator (`emulator-5554` / `bh07_api36`) hoặc `adb` thật** (gồm luồng a–f, cây native thực tế và thao tác `reverse`/xóa dump thật).
- **Chưa chạy Docker thật hay SQL thật trên `bh07-android-db`** (`seed`, `offline`, `completed`, `cleanup` với Postgres 17 thật và dữ liệu lân cận).
- **Chưa chạy `flutter analyze`, `flutter test`, thiết bị Android vật lý, iOS, hay deep link / matrix đa actor trên Android.**
- **Chưa commit; toàn V2 / BH-07 / V8 vẫn chưa nghiệm thu; không merge main, deploy, pilot hay chuyển BH-08.**
