# Bàn giao kỹ thuật: Harness kiểm thử vòng đời Android emulator (BH-07 V2 Giai đoạn 1 — Chờ review)

**Trạng thái:** Chờ review (người triển khai không tự ghi Đạt; runtime thật chưa chạy)  
**Người triển khai:** Antigravity (AGY)  
**Nhánh / Base SHA:** `feat/bh07-completion-local` @ `bd7ffed1f70f8d8ac6731af7cbc9e00651ba8620` (`bd7ffed`; chưa tạo commit mới)  
**Ngày bàn giao:** 2026-12-02  
**Phạm vi thay đổi:** Chỉ thêm 5 file mới dưới `scripts/bh07_android/` và `docs/reviews/bh07/`. **Không** sửa app (`lib/`), backend/migration (`supabase/`), `AGENTS.md`, hay bất kỳ script/evidence hiện có nào.

---

## 1. Danh sách file mới và SHA-256

| File | Mục đích | SHA-256 (từ output controls `15/15 PASS`) |
| --- | --- | --- |
| [`scripts/bh07_android/android_lifecycle_fixture.py`](../../../scripts/bh07_android/android_lifecycle_fixture.py) | Fixture & DB oracle riêng cho Android (`seed\|offline\|completed\|cleanup`, nhãn `android(-r[1-9])?`, dùng `docker` trong `PATH`) | `55df9ca86c79d9b88810cf79c21d9f4bfd06f43d28d3e1fc78353e9f2e26d88d` |
| [`scripts/bh07_android/android_ui.ps1`](../../../scripts/bh07_android/android_ui.ps1) | Thư viện điều khiển UI Android qua `adb` (`uiautomator dump`, parse XML chống XXE, tìm `content-desc` exact/regex, tap tâm `bounds`, `input text` thoát shell/`%s`, wait có deadline) | `58d2dfb144bdd6567538bf6d11d0e57ea7382b89b631f1c07d780013c5fe90d9` |
| [`scripts/bh07_android/android_lifecycle_run.ps1`](../../../scripts/bh07_android/android_lifecycle_run.ps1) | Kịch bản E2E Owner trên app Android thật (a–f), `DryRun`, receipt redacted, exit `0/1/2`, `finally` luôn khôi phục `adb reverse` + dọn fixture | `7dcbc7dc71986479b58d38404476bfedcc98821d2fbd8e87fc22e47f822520c6` |
| [`scripts/bh07_android/android_lifecycle_controls.ps1`](../../../scripts/bh07_android/android_lifecycle_controls.ps1) | Bộ controls offline (`15/15 PASS`, `failed_controls: 0`) bơm `adb`/mock `docker.cmd` qua `PATH` và 5 mutant một dòng `M1–M5` | `3e8f0cde7f25c8135ad2c6f595f9ba434a2798e8969df472a205a4a4b8cd89eb` |
| [`docs/reviews/bh07/android_lifecycle_handoff_20261202.md`](android_lifecycle_handoff_20261202.md) | Tài liệu bàn giao Chờ review (chính file này) | *(tài liệu bàn giao)* |

---

## 2. Thiết kế (tại sao → làm thế nào)

### 2.1. `android_lifecycle_fixture.py` (tách biệt hoàn toàn khỏi bản Web)
- **Tại sao:** Bản Web (`docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py`) gán cứng đường dẫn `docker.exe` cũ, chỉ nhận nhãn `edge|firefox`, đọc log Playwright để lấy `FIRST_COMPLETE_PAYLOAD`, và xuất ra `.build/web-lifecycle-20261113/`. Android chạy app native không có Playwright wire log và cần tách riêng byte/evidence.
- **Làm thế nào:**
  - Dùng `shutil.which('docker')` từ `PATH`, chạy SQL tới container `bh07-android-db`.
  - Nhận duy nhất nhãn `android(-r[1-9])?`; thư mục riêng `.build/bh07-android-lifecycle/` (kiểm tra không phải symlink).
  - **`seed`:** Preflight từ chối khi đã tồn tại ownership receipt hoặc bất kỳ file output cũ (`*-seed.json`, `*-offline-db.json`, `*-completed-db.json`, `*-cleanup.json`), sinh 5 UUIDv4 mới (`session`, `member`, `guest`, `expense`, `marker`), kiểm tra DB `collision == 0` và `title_collision == 0` trước khi `INSERT`. Tiêu đề cố định độc lập `'BH07 Android V2 lifecycle'` (không chứa UUID/ID); `starts_at = '2026-10-01 10:00:00+00'` để đứng đầu danh sách `list_my_sessions` (`ORDER BY starts_at ASC, id ASC`). Stdout và `*-seed.json` chỉ in `session_sha12` (không in UUID thô).
  - **`offline` / `completed` gates:** Xác minh quyền sở hữu (`description = marker`) trước khi kiểm đếm: `players_present == 2`, `revision_count == 1`, `charge_count == 2`, `charge_total == 200000`, `charges == [100000, 100000]`, `payments == 0`, `billing_current == True`; `offline` yêu cầu `lifecycle == 'in_progress'`, `version == 2`, `completed_audits == complete_operations == owner_request_matched_pairs == 0`; `completed` yêu cầu `lifecycle == 'completed'`, `version == 3`, cả 3 bộ đếm `== 1`. Ngoài lọc theo `audit_events.request_id`, `complete_operations` còn kiểm tra `result->>'id'`, `result->'session'->>'id'` và `payload_hash = md5(jsonb_build_array(sid, 2)::text)` để bắt cả dòng `operation_requests` mồ côi khi offline.
  - **`cleanup`:** Kiểm tra quyền sở hữu `description = marker`, xóa theo giao dịch trên `operation_requests`, `audit_events`, `sessions`, và xác minh 7/7 bộ đếm còn lại `== 0`, ghi `*-cleanup.json` (`verified_absent: true`).

### 2.2. `android_ui.ps1` (thư viện điều khiển UI fail-closed)
- **Tại sao:** Flutter trên Android xuất cây semantics qua `uiautomator dump` (gồm nhãn nhiều dòng `&#10;`, entity XML, thuộc tính `enabled`, `clickable`, `bounds`) và nhận sự kiện qua `adb shell input`. Lệnh `adb shell` đi qua `/system/bin/sh` trên thiết bị nên ký tự đặc biệt hoặc khoảng trắng trong `input text` dễ gãy hoặc lộ mật khẩu nếu log nguyên văn.
- **Làm thế nào:**
  - `Get-AndroidUiDump` xuất ra `/sdcard/bh07_ui_dump.xml` và đọc bằng `adb exec-out cat` (tránh biến đổi CRLF của PTY Windows).
  - `Parse-AndroidUiXml` dùng `XmlReader` với `DtdProcessing.Prohibit` và `XmlResolver = $null` (chặn XXE/DTD), giải mã `&#10;` và entity, kiểm tra `bounds` dạng `[l,t][r,b]` (`width > 0 && height > 0`), tính tâm `(floor((l+r)/2), floor((t+b)/2))`.
  - `Find-AndroidUiNode` / `Find-AndroidUiNodes` mặc định khớp trên `content-desc` (exact hoặc regex; hỗ trợ thêm `-SearchFields @('ContentDesc','Hint','Text')` và `-ClassName 'android.widget.EditText'` cho ô nhập liệu), hỗ trợ lọc vùng Y (`-MinTop`/`-MaxBottom`) để phân biệt 2 nút `Có mặt` của `Member A` và `Guest A`. Mọi lỗi ném mã cố định (`UI_NODE_NOT_FOUND`, `UI_NODE_AMBIGUOUS`, `UI_NODE_DISABLED`, `UI_BOUNDS_INVALID`, `UI_WAIT_TIMEOUT`, `UI_FORBIDDEN_STATE`, `UI_DUMP_FAILED`, `UI_XML_PARSE_FAILED`, `UI_INVALID_INPUT_TEXT`, `UI_ADB_*`).
  - `Format-AndroidInputTextArg` từ chối ký tự điều khiển / non-ASCII / `%`, mã hóa khoảng trắng thành `%s` cho Android `input text`, rồi bọc nháy đơn POSIX (`'...'`, thay `'` thành `'\''`). `Send-AndroidText -Sensitive` không bao giờ đưa giá trị nhập vào tag hay thông báo lỗi.
  - `Wait-AndroidUiCondition` đo deadline bằng `Stopwatch`, hỗ trợ `ForbiddenCondition` dừng ngay khi thấy trạng thái cấm (như success giả lúc offline).

### 2.3. `android_lifecycle_run.ps1` (kịch bản V2 Android a–f)
- **Nhãn UI đối chiếu từ source `lib/`:**
  - `lib/screens/home_screen.dart`: `Buổi Chơi`, `Khám phá buổi công khai`, `Bạn đang xem dưới dạng khách`, `Đăng nhập`, `Buổi tôi quản lý`, `Lịch sử buổi`, `Đã công bố`, `Đã kết thúc`.
  - `lib/screens/account_screen.dart` & `lib/screens/auth_screen.dart`: tab `Tài Khoản`, `Đăng Nhập / Đăng Ký`, ô `Email` / `Mật khẩu`, nút exact `Đăng Nhập` (phân biệt với tab `Đăng Nhập\nTab 1 of 3`), `Đã xác thực`, tile `Đăng xuất`, hộp thoại `Xác Nhận Đăng Xuất` → nút `Đăng Xuất`.
  - `lib/screens/session_detail_screen.dart`: `Chi tiết buổi chơi`, `Bắt đầu buổi chơi`, `Đang diễn ra`, `Danh sách đăng ký`, `Đã xác nhận · Có mặt`, nút `Có mặt`, mục `Tài chính & thu tiền`, `Tổng kết buổi`.
  - `lib/screens/session_finance_screen.dart` & `lib/core/domain_error.dart`: `Tài chính buổi`, `Trạng thái phí`, `Chưa chốt phí`, `Chi phí (200,000 VNĐ)`, nút `Chốt phí`, ô `Lý do *`, nút `Xác nhận`, `Đang hiệu lực`, `Chốt lại phí`, nút `Kết thúc buổi chơi`, hộp thoại `Đồng ý`, thông báo lỗi transport offline `Đã xảy ra lỗi. Vui lòng thử lại sau.`, thông báo thành công cấm xuất hiện khi offline `Đã kết thúc buổi chơi.`.
  - `lib/screens/session_summary_screen.dart`: `Tổng kết buổi`, `Tài chính tổng hợp`, `200,000 VNĐ`.
- **Thoát HTTP keep-alive trước pha offline:** Mặc định chờ `-KeepAliveDrainSeconds 16` sau khi chốt phí rồi mới gỡ `adb reverse tcp:54321` và bấm hoàn tất, nhằm đảm bảo pool keep-alive 15s mặc định của Dart `HttpClient` đóng hết socket cũ nếu `adbd` chưa đóng ngay socket đang mở.
- **Contract `finally`, redaction và exit code:**
  - `0 = PASS`, `1 = GUARD_OR_COLLECTION_ERROR` (gồm cả lỗi guard CLI, lỗi `adb`/XML, hoặc lỗi cleanup — luôn ưu tiên `1` nếu cleanup thất bại), `2 = FAIL` (thiếu node UI, `OFFLINE_FAKE_SUCCESS`, `OFFLINE_ERROR_MISSING`, DB gate `offline`/`completed` sai, `REOPEN_NOT_LOGGED_IN`, `LOGOUT_RESIDUAL_DATA`).
  - Khối `finally` **luôn** chạy: khôi phục `adb reverse tcp:54321 tcp:54321` + kiểm lại `--list`, xóa dump tạm `/sdcard/bh07_ui_dump.xml`, và chạy `android_lifecycle_fixture.py cleanup <label>` xác minh `verified_absent`.
  - `Assert-TextRedacted` quét toàn bộ JSON receipt trước khi ghi ra `.build/bh07-android-lifecycle-run/run-<id>/<label>-receipt.json` để bảo đảm 0 UUID thô, 0 JWT, 0 mật khẩu/email người test.

### 2.4. `android_lifecycle_controls.ps1`
- 15 control offline độc lập không cần emulator hay Docker thật (bơm mock `adbRunner` stateful và mock `docker.cmd` viết bằng Python vào `PATH` trong thư mục scratch tạm `.build/bh07-android-controls-<id>`, dọn sạch ở `finally`), bao gồm 5 mutant một dòng (`M1–M5`):
  - `M1`: bỏ phân loại `OFFLINE_FAKE_SUCCESS` trong `step_c`
  - `M2`: bỏ guard `Test-AndroidFixtureLabel` làm lọt nhãn `firefox-r1`
  - `M3`: bỏ bước khôi phục `Set-AndroidReverse54321` trong `finally`
  - `M4`: bỏ assertion `complete_operations == expected_done` trong `android_lifecycle_fixture.py`
  - `M5`: thay so khớp exact `-ceq` bằng `.Contains` trong `Find-AndroidUiNodes` làm nút `Đăng Nhập` khớp nhầm tab `Đăng Nhập\nTab 1 of 3`.

---

## 3. Lệnh đã chạy và kết quả thật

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
  "invocation_id": "bec70b613857",
  "fixture_label": "android",
  "label": "android-lifecycle",
  "device_serial": "emulator-5554",
  "package_name": "com.badmintonhub.badminton_hub",
  "actor_role": "owner_a",
  "password_source": "local_test_default",
  "out_dir": ".build/bh07-android-lifecycle-run",
  "ui_lib_path": "scripts/bh07_android/android_ui.ps1",
  "ui_lib_sha256": "58d2dfb144bdd6567538bf6d11d0e57ea7382b89b631f1c07d780013c5fe90d9",
  "fixture_script_path": "scripts/bh07_android/android_lifecycle_fixture.py",
  "fixture_script_sha256": "55df9ca86c79d9b88810cf79c21d9f4bfd06f43d28d3e1fc78353e9f2e26d88d",
  "planned_reverse_spec": "tcp:54321",
  "keep_alive_drain_sec": 16,
  "planned_steps": [
    "seed_fixture",
    "a_cold_start_pm_clear_owner_login",
    "b_open_fixture_start_checkin_finalize",
    "c_offline_remove_reverse_error_and_db_gate",
    "d_restore_reverse_retry_same_session_and_db_gate",
    "e_force_stop_reopen_still_authenticated",
    "f_logout_guest_state_no_session_residual",
    "cleanup_always_restore_reverse_and_delete_fixture"
  ],
  "declared_limits": {
    "offline_simulation": "adb reverse --remove tcp:54321 removes emulator loopback tunnel; does not disable OS Wi-Fi/cellular interfaces",
    "device_scope": "Android emulator (bh07_api36) used in place of physical device; requires owner scope acceptance per bh07_readiness.md section 4.3",
    "ui_prep_scope": "Start, attendance check-in, and charge finalization run via real Android app UI before offline completion test"
  },
  "exit_code_convention": "0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=FAIL"
}
```

### 3.3. Bộ controls offline
Lệnh:
```powershell
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_controls.ps1
```
Output đầy đủ (Exit code `0`):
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
{"total_controls":15,"failed_controls":0,"file_sha256":{"android_ui":"58d2dfb144bdd6567538bf6d11d0e57ea7382b89b631f1c07d780013c5fe90d9","android_lifecycle_fixture":"55df9ca86c79d9b88810cf79c21d9f4bfd06f43d28d3e1fc78353e9f2e26d88d","android_lifecycle_run":"7dcbc7dc71986479b58d38404476bfedcc98821d2fbd8e87fc22e47f822520c6","android_lifecycle_controls":"3e8f0cde7f25c8135ad2c6f595f9ba434a2798e8969df472a205a4a4b8cd89eb"}}
```

---

## 4. Giới hạn đã khai và phần `NOT RUN`

### Giới hạn đã khai
1. **Mô phỏng offline bằng gỡ `adb reverse tcp:54321`:** Thao tác `adb reverse --remove tcp:54321` cắt đường hầm loopback tới stack local trên host (tạo lỗi kết nối TCP thật từ app tới `127.0.0.1:54321`), **không** tắt Wi-Fi/dữ liệu di động mức OS hay kiểm thử connectivity receiver mức hệ điều hành.
2. **Dùng Android emulator (`bh07_api36`) thay cho thiết bị thật:** Theo [`bh07_readiness.md`](bh07_readiness.md) §4.3, việc chấp nhận emulator thay cho ít nhất một thiết bị Android thật thuộc quyền quyết định phạm vi bằng văn bản của chủ dự án.
3. **Quan sát `request_id` ở pha Android:** Khác với harness Playwright Web vốn chặn trực tiếp body POST `/rest/v1/rpc/complete_session` trên trình duyệt, harness Android dùng UI native + kiểm tra cặp `operation_requests` ↔ `audit_events` (`SESSION_COMPLETED`, `actor = Owner A`, `payload_hash`) ở phía Postgres; không giải mã HTTPS/TLS hoặc đọc bộ nhớ tiến trình Dart khi chạy.

### Danh mục `NOT RUN`
- **Chưa chạy runtime thật trên Android emulator (`emulator-5554`) hoặc `adb` thật.**
- **Chưa chạy Docker thật hay SQL thật trên `bh07-android-db` (`seed`, `offline`, `completed`, `cleanup`).**
- **Chưa chạy `flutter analyze`, `flutter test`, iOS, hay deep link / matrix đa actor trên Android (thuộc các giai đoạn sau).**
- **Chưa commit; toàn V2 / BH-07 / V8 vẫn chưa nghiệm thu; không merge main, deploy, pilot hay chuyển BH-08.**
