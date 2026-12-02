# Bàn giao kỹ thuật: Harness kiểm thử vòng đời Android emulator (BH-07 V2 Giai đoạn 1 — Chờ review)

- **Trạng thái** — Runtime r4 dừng tại step a với `UI_ADB_TIMEOUT`, cleanup đạt và fingerprint DB khớp. Bản sửa sau r4 mới kiểm tĩnh, xem mục 9. Toàn V2 Android/BH-07/V8 chưa nghiệm thu.
- **Người triển khai** — AGY thực hiện vòng sửa 2/2. Codex sửa trực tiếp, không độc lập, sau vòng 3 và các lượt runtime đến r4.
- **Nhánh và mốc lịch sử:**
  - Nhánh: `feat/bh07-completion-local`
  - Base trước giai đoạn 1 (lịch sử): `bd7ffed1f70f8d8ac6731af7cbc9e00651ba8620` (`bd7ffed`)
  - Mốc code review R1 (lịch sử): `f11d4f77582d77b32a93d8d491819fc6e4037b13` (`f11d4f7`)
  - Mốc bàn giao Vòng 1 (lịch sử): `9e94cf8bef9c910b2691e4cfc36f1c34a9d577e4` (`9e94cf8`)
  - Mốc review R2 (lịch sử, tại đó còn mở `6 P1 + 8 P2`: `AN1–AN9, AN11–AN15`; `AN10` đã đóng): `6c827540ae1f2f6c02dde203945613b6950d0ceb` (`6c82754`)
  - **Mốc bàn giao trước commit:** AGY giao bản sửa từ working tree trên `456508b`.
  - **Mốc AGY được review vòng 3:** `44af3a89f7daeaf591524dd0c82ceaa03af362f5` (`44af3a8`), parent `8f8ab20`. Commit này chứa đúng 5 file trong phạm vi. Bốn hash bên dưới là của mốc này, khớp `.build/android-review/controls_r2_44af3a8.log` (40/40, exit 0).
- **Ngày cập nhật:** 2026-12-02
- **Phạm vi lịch sử của AGY** — Năm file tại `44af3a8` được liệt kê ở mục 1. Các bản sửa sau runtime nằm ở mục 8–9 và báo cáo review.

---

## 1. Danh sách file và SHA-256 tại `44af3a8` (sau vòng sửa 2/2)

| File | Mục đích | SHA-256 (khớp `-DryRun` và `controls.ps1` `40/40 PASS`) |
| --- | --- | --- |
| [`scripts/bh07_android/android_lifecycle_fixture.py`](../../../scripts/bh07_android/android_lifecycle_fixture.py) | Fixture & DB oracle riêng (`preflight\|seed\|offline\|completed\|cleanup`), khóa OS tự nhả (`msvcrt.locking`/`fcntl.flock`), atomic `os.replace` trong `private/` có NTFS DACL / `0700` xác minh được, guard Docker/Kong endpoint + network + pin `db_container_id`, SQL timeout, một transaction `cleanup` khóa `FOR UPDATE` trước kiểm marker + kiểm `distinct_mapped_audit_keys`/`orphan_session_operations` + strict schema `collection` exit `1` vs `oracle` exit `2` | `3d8a49aecf29d7ba9ebc4e0b5bf25df56d35e352d78d135793f53e63906c5180` |
| [`scripts/bh07_android/android_ui.ps1`](../../../scripts/bh07_android/android_ui.ps1) | Thư viện UI `adb` (allowlist AVD `bh07_api36`, xác minh `android-apk-manifest.json` gắn `apk_sha256` + `anon_key_sha12` với `flutter-local.json`, parse `NodeId`/`ParentId`/`Depth`, bỏ `sh -c` lồng ở `Remove-AndroidUiDumpFile`, shared `DeadlineUtc` + `UtcNowBlock` từ `dump`/`cat`/`parse`/`tap`/`swipe`/`wait` tới hậu kiểm cuộn) | `b2af21ca577ec9d75fce7bb15d820c85eabed3335d216adb8270bbbd85b0784e` |
| [`scripts/bh07_android/android_lifecycle_run.ps1`](../../../scripts/bh07_android/android_lifecycle_run.ps1) | Kịch bản E2E Owner (a–f), guard AVD/manifest/`preflight` trước `reverse`/`pm clear`, khóa cross-process `($DeviceSerial, tcp:54321)`, kiểm `Get-AndroidReverse54321Snapshot` trước `--remove`, điểm danh chứng minh hàng theo `ParentId`/biên kín + `height >= 48`, cửa sổ offline giữ nguyên thời lượng + poll UI bất đồng bộ trong lúc gate DB chạy (`offline_observation`), chạy lại gate `completed` ở bước (f) (`post_logout_completed`), đọc journal từ `private/`, redaction + exit `0/1/2` | `69732cb16e134afa23c3e814089a462dc7a71021a4706708b9ee17d43bc10edd` |
| [`scripts/bh07_android/android_lifecycle_controls.ps1`](../../../scripts/bh07_android/android_lifecycle_controls.ps1) | Bộ controls offline (`40/40 PASS`, `failed_controls: 0`) gồm 13 ca mới `android_r2_an1..an15` (cộng M1–M6, kill tiến trình thật sau SQL `COMMIT`, nested container XML, clipped 26px stub, async gate flag, NTFS DACL, ADB shell arg-joining) | `bd80ccc52c64f38d050284797eb8891ba3d9a684f4df7c751f3c2851db5d49c7` |
| [`docs/reviews/bh07/android_lifecycle_handoff_20261202.md`](android_lifecycle_handoff_20261202.md) | Tài liệu bàn giao Chờ review cập nhật cho Vòng sửa 2/2 (chính file này) | *(tài liệu bàn giao)* |

---

## 2. Thiết kế và bảo đảm kỹ thuật (tại sao -> làm thế nào)

### 2.1. `android_lifecycle_fixture.py`
- **Tại sao:** Bản Web (`docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py`) gán cứng đường dẫn `docker.exe` cũ, chỉ nhận `edge|firefox`, đọc wire log Playwright để đối chiếu `request_id`/`payload`, và xuất ra `.build/web-lifecycle-20261113/`. Android chạy app native debug không qua Playwright và cần tách biệt hoàn toàn, đồng thời đóng các kẽ hở về khóa chết sau kill, transaction `cleanup`, đếm cặp 1:1 và schema hỏng.
- **Làm thế nào:**
  - **Guard Docker/Kong local (`AN4`):** Trước mọi lệnh `psql`, từ chối `DOCKER_CONTEXT`/`DOCKER_HOST` trỏ ngoài local, chạy mọi lệnh với `--context default`, kiểm endpoint context là local (`npipe://` / `unix://`), kiểm network `bh07-android-network` chứa cả `db`, `rest`, `auth`, `kong`, kiểm `kong` mở `127.0.0.1:54321` cùng `NetworkID` và `rest`/`auth` trỏ `bh07-android-db:5432/postgres`, rồi ghim 64-hex `db_container_id` vào `docker exec -i <cid> psql -X -q`. Hỗ trợ action `preflight` chỉ đọc để runner kiểm trước khi động tới emulator.
  - **Khóa OS tự nhả + ACL riêng + thay file nguyên tử (`AN2`, `AN9`):** Dùng `_LabelFileLock` trên vùng `private/` bằng `msvcrt.locking(LK_NBLCK)` trên Windows và `fcntl.flock(LOCK_EX | LOCK_NB)` trên POSIX (OS tự thu hồi khóa ngay khi tiến trình chết/bị `Kill`). Trước khi ghi ownership journal, `_ensure_private_acl` thiết lập và xác minh ACL: `icacls /inheritance:r /grant:r *<SID>` + đọc Win32 `advapi32` DACL/SDDL `D:P` chỉ chứa user SID hiện hành trên Windows (`0700`/`0600` + `stat` trên POSIX, không nuốt `OSError`). Cập nhật journal bằng ghi sibling temp file + `os.replace` (**không** dùng `O_TRUNC`). SQL đặt `SET lock_timeout = '5s'; SET statement_timeout = '20s';`; giữ nguyên journal thô đến khi `cleanup` xác minh đủ schema `targets` và `remaining`.
  - **Khóa `FOR UPDATE` trong một transaction + PK tổng hợp `(actor_user_id, operation, request_id)` (`AN3`, `AN15`):** `cleanup` chạy trong một khối `BEGIN ... COMMIT` đơn nhất: `SELECT description INTO v_desc FROM sessions WHERE id=... FOR UPDATE;` thực hiện **trước** khi kiểm `v_desc <> marker` (nếu marker lệch hoặc hàng sở hữu biến mất khi `expect_owned_flag=1` thì ném ngoại lệ `ROLLBACK`, không xóa `audit_events` hay `operation_requests`), chụp bộ 3 khóa vào `TEMP TABLE _bh07_op_targets ON COMMIT DROP`, xóa đúng bộ đó rồi trả `targets` cho bước hậu kiểm `remaining` kiểm đủ cả 7 khóa (`sessions`, `players`, `expenses`, `revisions`, `charges`, `audits`, `operations` kiểu `int` thật `== 0`).
  - **Phạm vi oracle completion hai snapshot & tách lỗi (`AN1`, `AN11`):** Bổ sung `distinct_mapped_audit_keys == total_session_audits == total_session_operations == matched_session_op_audit_pairs` và `orphan_session_operations == 0` để khóa ánh xạ 1:1 giữa `operation_requests` và `audit_events` tại thời điểm chạy gate (**chỉ** bảo đảm tại snapshot `offline`, snapshot `completed` bước (d) và snapshot `post_logout_completed` bước (f) trước `cleanup`; **không** thay thế đối chiếu `request_id`/`payload`). Mọi JSON gate thiếu trường/sai kiểu (`{}`, `int` thành `str`/`bool`) đều trả `CollectionError` (`error_kind: "collection"`, exit `1`).

### 2.2. `android_ui.ps1`
- **Tại sao:** Flutter Android xuất semantics qua `uiautomator dump`, dễ lộ kẽ hở về target APK/AVD build nhầm endpoint, deadline trôi khi `cat`/`parse`/cuộn, và lỗi ghép đối số `adb shell` khi xóa xác minh file XML.
- **Làm thế nào:**
  - **Guard thiết bị/AVD/manifest/APK/local-config (`AN4`):** `Assert-AndroidDeviceReady` bắt buộc `ExpectedAvdName` thuộc allowlist (`bh07_api36`, không rỗng), khớp `device`, `ro.kernel.qemu=1`, AVD thật là `bh07_api36`, `flutter-local.json` (`APP_ENV=test`, `SUPABASE_URL=http://127.0.0.1:54321`, có `SUPABASE_ANON_KEY`), **và** `.build/android-local-runtime/android-apk-manifest.json` khớp `package_name`, `build_mode=debug`, `app_env=test`, `supabase_url=http://127.0.0.1:54321`, `apk_sha256` với `app-debug.apk` cài đặt qua `pm path` + `sha256sum`, và `anon_key_sha12` với `flutter-local.json`.
  - **Shared `DeadlineUtc` + `UtcNowBlock` (`AN8`):** Truyền chung `DeadlineUtc` và `UtcNowBlock` qua `Get-RemainingDeadlineMs` tới `Get-AndroidUiDump` (kiểm lại deadline sau cả `exec-out cat` lẫn `Parse-AndroidUiXml`), `Invoke-AndroidTapPoint`, `Invoke-AndroidTapNode` (chặn trước side-effect `adb input tap` nếu đã quá hạn), `Invoke-AndroidSwipe`, `Wait-AndroidUiCondition` (bỏ nới tối thiểu `100ms` khi có `DeadlineUtc`), và `Find-AndroidUiNodeWithScroll` (từ chối match nếu vượt `DeadlineUtc` sau parse).
  - **Cấu trúc cây (`AN6`) & bỏ `sh -c` lồng (`AN14`, `AN9`):** `Parse-AndroidUiXml` gắn `NodeId`, `ParentId`, `Depth` cho mọi node. `Remove-AndroidUiDumpFile` dùng lệnh `if [ ! -e '$dumpPath' ]; then echo ABSENT; else echo PRESENT; fi` truyền thẳng vào `adb shell`, tránh bẫy tách chữ `sh -c test ...`.

### 2.3. `android_lifecycle_run.ps1`
- **Nhãn UI đối chiếu từ `lib/`:** `home_screen.dart`, `account_screen.dart`, `auth_screen.dart`, `session_detail_screen.dart`, `session_finance_screen.dart`, `domain_error.dart`, `session_summary_screen.dart` (giữ đúng từng nhãn tiếng Việt exact/regex đã đối chiếu Vòng 1).
- **Cập nhật Vòng 2/2 (`AN1`, `AN4`, `AN5`, `AN6`, `AN7`, `AN8`, `AN9`, `AN11`):**
  - **Target & khóa `adb reverse` (`AN4`, `AN5`):** Chặn `GUARD_INVALID_AVD` nếu ngoài `bh07_api36`, giữ khóa cross-process độc quyền `.build/bh07-android-lifecycle/<DeviceSerial>-tcp54321.lock` (`REVERSE_PORT_LOCKED` exit `1`) từ trước guard/snapshot tới cuối `finally` sau khi khôi phục mapping; chạy `preflight` Docker/Kong (`DOCKER_TARGET_GUARD_FAILED`) trước `reverse` và `pm clear`; `Remove-AndroidReverse54321` gọi lại `Get-AndroidReverse54321Snapshot` ngay trước `--remove` để chặn `REVERSE_CONFLICT`.
  - **Điểm danh chứng minh hàng (`AN6`):** `Get-ScopedPlayerRowRegion` ưu tiên leo `ParentId` tìm container hàng kín (chiều cao hợp lệ, nằm trọn trong `viewportBottom`, chứa `PlayerName`, đúng 1 nhãn `^Đã xác nhận`, 0 peer, 0 section header) và trả về `DescendantIds`; chỉ dùng fallback biên Y phẳng khi hoặc mọi peer đều có mặt trên cây hoặc có biên dưới kín + đúng 1 nhãn `^Đã xác nhận`. `Complete-PlayerCheckIn` đòi nút `Có mặt` không bị cắt mép (`height >= 48`, nằm trên `viewportBottom`), từ chối nếu vừa hiện trạng thái đã điểm danh vừa có nút `Có mặt`, và truyền `DeadlineUtc`/`UtcNowBlock` xuyên suốt tới `Invoke-AndroidTapNode` và `Wait-AndroidUiCondition`.
  - **Quan sát offline giữ đủ thời lượng + poll đồng thời khi gate DB chạy (`AN7`):** Bỏ hẳn `$clockStatic` và trần 40 mẫu ở bước (c), buộc đủ `OfflineObserveWindowMs` (`1500ms`), chạy `offline` gate bằng `-StartOnly` để tiếp tục poll XML UI trong khi tiến trình `python` chạy gate (dọn kill/wait tiến trình con nếu bắt được `OFFLINE_FAKE_SUCCESS` trong lúc gate đang chạy), cộng kiểm `pre_reconnect`, rồi ghi `offline_observation` (`window_target_ms`, `observed_duration_ms`, `pre_gate_samples`, `during_gate_samples`, `sample_count`, `max_gap_ms`) vào receipt.
  - **Gate sau logout (`AN1`) & phân loại `ERROR` vs `FAIL` (`AN11`):** Cuối bước (f) sau kiểm residual UI và trước cleanup, chạy lại `completed` gate vào `gates.post_logout_completed` (cùng yêu cầu vào `$allStepsPassed`). `Test-AndroidGateOutcome` + `Complete-AndroidGateEvaluation` xác thực toàn bộ schema/kiểu/identity (`GATE_OUTPUT_INVALID` exit `1`) trước khi kiểm oracle (`GATE_RESULT_MISMATCH` exit `2`). `finally` dọn kiểm ownership từ `.build/bh07-android-lifecycle/private/<label>-ownership.json`.

---

## 3. Lệnh đã chạy và kết quả thật (Vòng sửa 2/2)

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
Kết quả (Exit code `0`, SHA-256 `ui_lib` và `fixture_script` khớp kết quả controls):
```json
{
  "schema_version": 1,
  "dry_run": true,
  "ok": true,
  "invocation_id": "529aa1afdecb",
  "run_id": "arun-529aa1afdecb",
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
  "ui_lib_sha256": "b2af21ca577ec9d75fce7bb15d820c85eabed3335d216adb8270bbbd85b0784e",
  "fixture_script_path": "scripts/bh07_android/android_lifecycle_fixture.py",
  "fixture_script_sha256": "3d8a49aecf29d7ba9ebc4e0b5bf25df56d35e352d78d135793f53e63906c5180",
  "planned_reverse_spec": "tcp:54321",
  "offline_observe_window_ms": 1500,
  "keep_alive_drain_sec": 16,
  "planned_steps": [
    "target_guards_emulator_avd_apk_manifest_local_config_docker_kong",
    "acquire_reverse_port_lock_and_snapshot_no_rebind",
    "seed_fixture_pre_journal",
    "a_cold_start_pm_clear_owner_login",
    "b_open_fixture_start_dynamic_checkin_finalize",
    "c_offline_remove_reverse_observe_window_async_db_gate",
    "d_restore_reverse_retry_same_session_and_db_gate",
    "e_force_stop_reopen_still_authenticated",
    "f_logout_guest_state_no_session_residual_and_post_logout_gate",
    "cleanup_restore_initial_reverse_delete_fixture_verify_private_dump_absent"
  ],
  "declared_limits": {
    "offline_simulation": "adb reverse --remove tcp:54321 removes emulator loopback tunnel for tcp:54321 across all processes on emulator-5554; does not disable OS Wi-Fi/cellular interfaces",
    "device_scope": "Android emulator (bh07_api36) used in place of physical device; requires owner scope acceptance per bh07_readiness.md section 4.3",
    "request_id_and_payload_continuity": "NOT RUN in UI-only mode: unmodified debug APK + Kong do not emit client p_request_id or payload for failed offline HTTP call; DB gate verifies 0 -> 1 completion transition and 1:1 session audit/operation integrity only",
    "offline_ui_sampling": "Polled XML UI across fixed 1500ms observation window, concurrently while offline DB gate runs, plus final pre-reconnect dump; transient success toast strictly between two XML polls stays NOT RUN",
    "test_credential_argv_telemetry": "Synthetic local test credential temporarily crosses adb shell input text argv; excluded from harness logs and receipts",
    "ui_prep_scope": "Start, dynamic row-scoped attendance check-in, and charge finalization run via real Android app UI before offline completion test"
  },
  "exit_code_convention": "0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=FAIL"
}
```

### 3.3. Bộ controls offline (Vòng sửa 2/2)
Lệnh:
```powershell
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_controls.ps1
```
Output đầy đủ (Exit code `0`, `40/40 PASS`, `failed_controls: 0`):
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
android_r2_an1_distinct_audit_keys_orphan_ops_and_post_logout_gate PASS
android_r2_an2_real_kill_after_commit_lock_release_and_atomic_replace PASS
android_r2_an3_for_update_lock_before_marker_and_single_tx_capture PASS
android_r2_an4_avd_manifest_endpoint_and_kong_stack_guards PASS
android_r2_an5_cross_process_reverse_lock_and_pre_remove_conflict PASS
android_r2_an6_row_proof_missing_peer_and_clipped_26px_stub PASS
android_r2_an7_async_gate_sampling_duration_gaps_and_transient_during_gate PASS
android_r2_an8_shared_deadline_for_tap_wait_and_post_scroll_match PASS
android_r2_an9_windows_acl_verified_private_journal_storage PASS
android_r2_an11_malformed_or_bad_type_gate_json_exits_1 PASS
android_r2_an12_redacted_native_xml_selectors PASS
android_r2_an14_adb_shell_argument_joining_dump_verify PASS
android_r2_an15_cleanup_strict_targets_and_remaining_schema PASS
{"total_controls":40,"failed_controls":0,"file_sha256":{"android_ui":"b2af21ca577ec9d75fce7bb15d820c85eabed3335d216adb8270bbbd85b0784e","android_lifecycle_fixture":"3d8a49aecf29d7ba9ebc4e0b5bf25df56d35e352d78d135793f53e63906c5180","android_lifecycle_run":"69732cb16e134afa23c3e814089a462dc7a71021a4706708b9ee17d43bc10edd","android_lifecycle_controls":"bd80ccc52c64f38d050284797eb8891ba3d9a684f4df7c751f3c2851db5d49c7"}}
```

---

## 4. Sửa vòng 2 (2026-12-02)

### 4.1. Kiểm chứng RED -> GREEN trước khi sửa
Sau khi đọc toàn bộ review R1 & R2 (`6c82754`), AGY viết 13 control tái hiện mới (`android_r2_an1..an15`) và tái tạo lỗi `AN14` trên bộ chạy Vòng 1 trước khi sửa code thực thi (`total_controls=40, failed_controls=28`, mọi control mới `r2_an1..r2_an15` cùng các ca E2E dính `UI_DUMP_CLEANUP_FAILED` do `sh -c test` trong ADB đều FAIL đỏ). Sau khi hoàn tất sửa cả 6 P1 + 8 P2 còn mở (`AN1–AN9, AN11–AN15`; `AN10` giữ trạng thái đã đóng ở R2), bộ control đạt **40/40 PASS (`failed_controls: 0`)**.

### 4.2. Bảng đối chiếu `AN1–AN9, AN11–AN15` (`ANx` -> cách sửa -> control)

| ID | Mức (R2) | Cách sửa | Control kiểm chứng |
| --- | --- | --- | --- |
| `AN1` | P1 | Thêm `distinct_mapped_audit_keys` & `orphan_session_operations` vào SQL/oracle `validate_gate`, buộc khớp 1:1 hoàn chỉnh không cho hai audit trùng khóa cộng operation mồ côi lọt qua tổng; chạy lại gate `completed` ở cuối bước (f) (`gates.post_logout_completed`) sát cleanup; thu hẹp câu bảo đảm bàn giao về hai snapshot gate. | `android_r2_an1_distinct_audit_keys_orphan_ops_and_post_logout_gate`, `android_an1_scope_and_completed_extra_operation_check` |
| `AN2` | P1 | Đổi `_LabelFileLock` sang khóa OS không chặn tự nhả khi process chết (`msvcrt.locking` `LK_NBLCK` / `fcntl.flock`); đổi `_write_json_atomic` (`exclusive=False`) sang temp sibling + `os.replace` (loại bỏ `O_TRUNC`); đặt SQL timeout (`lock_timeout=5s`, `statement_timeout=20s`); giữ nguyên ownership journal tới khi `cleanup` xác minh đủ vắng mặt. | `android_r2_an2_real_kill_after_commit_lock_release_and_atomic_replace`, `android_an2_partial_seed_crash_recovery_and_hash_parity` |
| `AN3` | P1 | Viết lại `cleanup` thành một transaction `BEGIN ... COMMIT` khóa `sessions ... FOR UPDATE` **trước** khi kiểm `v_desc <> marker` (xử lý tường minh cả mất hàng sở hữu `vanish`), chụp `_bh07_op_targets` (`ON COMMIT DROP`) trong cùng khóa, xóa đúng tập đã chụp rồi truyền chính tập đó qua kiểm `remaining`. | `android_r2_an3_for_update_lock_before_marker_and_single_tx_capture`, `android_an3_duplicate_request_id_composite_pk_isolation` |
| `AN4` | P1 | Buộc `ExpectedAvdName` thuộc allowlist (`bh07_api36`, cấm rỗng), kiểm `android-apk-manifest.json` ràng buộc `package_name`/`build_mode=debug`/`app_env=test`/`supabase_url`/`apk_sha256`/`anon_key_sha12`, kiểm `DOCKER_CONTEXT`/`DOCKER_HOST`, `--context default`, network `bh07-android-network` chứa `db`/`rest`/`auth`/`kong` (`127.0.0.1:54321`), ghim 64-hex `db_container_id` cho `docker exec`, và chạy `preflight` trước `reverse`/`pm clear`. | `android_r2_an4_avd_manifest_endpoint_and_kong_stack_guards`, `android_an4_target_guards_block_unintended_targets_before_state_changes` |
| `AN5` | P2 | Giữ khóa cross-process `.build/bh07-android-lifecycle/<DeviceSerial>-tcp54321.lock` (`REVERSE_PORT_LOCKED` exit `1`) từ trước guard/snapshot tới cuối `finally` sau khôi phục; `Remove-AndroidReverse54321` kiểm `Get-AndroidReverse54321Snapshot` ngay trước `--remove` để chặn `REVERSE_CONFLICT`. | `android_r2_an5_cross_process_reverse_lock_and_pre_remove_conflict`, `android_an5_reverse_initial_absent_and_conflict_handling` |
| `AN6` | P2 | Thêm `NodeId`/`ParentId`/`Depth` khi parse XML; `Get-ScopedPlayerRowRegion` chứng minh container hàng theo `ParentId` (hoặc biên dưới kín nếu cây phẳng + đúng 1 nhãn `^Đã xác nhận`); từ chối nút bị cắt (`height < 48` hoặc `bottom >= viewportBottom`), từ chối hàng mơ hồ đồng thời hiện đã điểm danh và nút `Có mặt`, lọc theo `DescendantIds`. | `android_r2_an6_row_proof_missing_peer_and_clipped_26px_stub`, `android_an6_checkin_swapped_order_and_clipped_row` |
| `AN7` | P1 | Bỏ `$clockStatic` và trần 40 mẫu ở bước (c), giữ đủ thời lượng `OfflineObserveWindowMs`, chạy `offline` gate `-StartOnly` và tiếp tục poll UI trong lúc gate DB chạy (kill tiến trình con trong `finally` nếu thấy `OFFLINE_FAKE_SUCCESS`), cộng kiểm `pre_reconnect`, ghi telemetry `offline_observation` vào receipt. | `android_r2_an7_async_gate_sampling_duration_gaps_and_transient_during_gate`, `android_an7_late_offline_fake_success_with_merged_summary`, `M1` |
| `AN8` | P2 | Truyền cùng `DeadlineUtc` + `UtcNowBlock` qua `Get-RemainingDeadlineMs` cho `Get-AndroidUiDump` (sau `cat` lẫn `parse`), `Invoke-AndroidTapPoint`, `Invoke-AndroidTapNode`, `Invoke-AndroidSwipe`, `Wait-AndroidUiCondition` (bỏ nới 100ms khi có `DeadlineUtc`), `Find-AndroidUiNodeWithScroll` (kiểm deadline sau match), và `Complete-PlayerCheckIn`. | `android_r2_an8_shared_deadline_for_tap_wait_and_post_scroll_match`, `android_an8_shared_deadline_rejects_overtime_dump_and_passes_remaining_timeout`, `M6` |
| `AN9` | P2 | Chuyển lock + ownership journal vào `.build/bh07-android-lifecycle/private/`, thiết lập và xác minh ACL chủ sở hữu trước khi tạo journal (`icacls /inheritance:r` + kiểm Win32 `advapi32` SDDL `D:P` chỉ chứa user SID trên Windows; `0700`/`0600` + `stat` trên POSIX; không nuốt lỗi). | `android_r2_an9_windows_acl_verified_private_journal_storage`, `android_an9_private_dump_path_and_cleanup_verification_error` |
| `AN11` | P2 | Siết schema JSON/kiểu thật tại cả `validate_gate` (`android_lifecycle_fixture.py`) và `Test-AndroidGateOutcome` (`android_lifecycle_run.ps1`) trước khi chấm oracle: JSON `{}` hoặc sai kiểu trả `collection` (`GATE_OUTPUT_INVALID` exit `1`), chỉ receipt hợp lệ sai đếm mới trả exit `2`. | `android_r2_an11_malformed_or_bad_type_gate_json_exits_1`, `android_an11_collection_error_at_gate_exits_1_vs_oracle_exits_2` |
| `AN12` | P2 | Kill tiến trình thật tại mốc `COMMIT` do mock Docker mô phỏng, kiểm ghép đối số `adb shell` trong mock, và chạy các ca hàng trùng khóa, XML tổng hợp và mutant M1–M6. | `android_r2_an12_redacted_native_xml_selectors` (tên control tại `44af3a8`), `android_isolated_single_line_mutants`, `android_an12_sql_filter_contract_and_native_ui_variants` |
| `AN13` | P2 | `456508b` là mốc working tree khi AGY bàn giao. `44af3a8` là commit được review vòng 3 và được gắn với bốn hash của log điều phối viên. | Mục đầu, bảng SHA-256 ở mục 1 và log `controls_r2_44af3a8.log` |
| `AN14` | P1 | Sửa `Remove-AndroidUiDumpFile` bỏ `sh -c test ...` lồng, truyền đúng chuỗi `if [ ! -e '$dumpPath' ]; then echo ABSENT; else echo PRESENT; fi` qua một lớp `adb shell`; cập nhật mock `adbRunner` mô phỏng chính xác quy tắc nối đối số dấu cách của `adb`. | `android_r2_an14_adb_shell_argument_joining_dump_verify`, toàn bộ ca E2E qua cleanup |
| `AN15` | P2 | Buộc `targets` là danh sách bộ 3 khóa hợp lệ và `remaining` chứa đủ 7 khóa đếm (`int` thật `== 0`) ở cả `cleanup` lẫn SQL; giữ nguyên ownership journal (không scrub) và trả exit `1` nếu `{}` hoặc thiếu trường. | `android_r2_an15_cleanup_strict_targets_and_remaining_schema` |

---

## 5. Lịch sử sửa vòng 1 (2026-12-02 — tham chiếu)

Vòng sửa 1 (mốc `6c82754`) có `27/27 PASS` ở controls và còn mở `6 P1 + 8 P2` (`AN1–AN9, AN11–AN15`, đã đóng `AN10`). Mục 3–4 ghi kết quả controls và phản hồi của AGY ở vòng sửa 2/2. Trạng thái từng phát hiện sau vòng 3 nằm trong báo cáo review. [Review vòng 3](android_lifecycle_review_r1_20261202.md#vòng-3-44af3a8)

---

## 6. Giới hạn đã khai và phần `NOT RUN`

### Giới hạn đã khai
1. **Mô phỏng offline bằng gỡ `adb reverse tcp:54321`:** Thao tác `adb reverse --remove tcp:54321` cắt đường hầm loopback tới stack local trên host và ảnh hưởng mọi tiến trình dùng cổng `54321` trên `emulator-5554`; **không** tắt Wi-Fi/dữ liệu di động mức OS.
2. **Dùng Android emulator (`bh07_api36`) thay cho thiết bị thật:** Theo [`bh07_readiness.md`](bh07_readiness.md) §4.3, việc chấp nhận emulator thay cho ít nhất một thiết bị Android thật thuộc quyền quyết định phạm vi bằng văn bản của chủ dự án.
3. **Không quan sát được `request_id` / `payload` của lần bấm offline ở chế độ UI-only:** Gate DB chỉ chứng minh buổi chuyển `0 -> 1`, ánh xạ 1:1 PK tổng hợp `(actor_user_id, operation, request_id)` tại các snapshot gate (`offline`, `completed` bước d, `post_logout_completed` bước f trước cleanup); **không** xác minh tính đồng nhất `request_id == retry_request_id` hay `payload` cấp HTTP, và **không** theo dõi phát sinh sau khi `cleanup` xóa fixture.
4. **Cửa sổ quan sát UI dùng polling XML:** Runner lấy mẫu XML suốt `OfflineObserveWindowMs` (`1500ms`) và đồng thời trong lúc gate DB offline chạy (`offline_observation`), cộng kiểm `pre_reconnect`, nhưng **không** bắt được thành công/toast thoáng qua nếu xuất hiện và tự biến mất hoàn toàn giữa hai lần poll XML.
5. **Credential test qua `adb shell input text`:** Mật khẩu fixture (`ownera@example.test`) đi qua tham số dòng lệnh của `adb shell input text` trong lúc nhập liệu (không dùng secret thật; không ghi vào log, error JSON hay receipt).

### Danh mục `NOT RUN` tại thời điểm bàn giao AGY
- **Đối chiếu `request_id` và `payload` giống hệt nhau giữa lần bấm hoàn tất offline (request A) và lần retry online (request B):** `NOT RUN`.
- **Thành công thoáng qua xuất hiện và biến mất hoàn toàn giữa hai lần poll XML trong pha offline / giữa gate DB:** `NOT RUN`.
- **Chưa chạy runtime thật trên Android emulator (`emulator-5554` / `bh07_api36`) hoặc `adb` thật** (gồm guard AVD/manifest/APK thật, luồng a–f, cây native thực tế, khóa cross-process thật, thao tác `reverse` và xóa kiểm XML qua `adb.exe` thật).
- **Chưa chạy Docker/Kong/PostgreSQL thật cho `preflight`, `seed`, `offline`, `completed`, `cleanup`** (bao gồm cạnh tranh 2 kết nối PostgreSQL thật khi đổi marker dưới khóa `FOR UPDATE` và hard kill thật tiến trình ngay sau `COMMIT` trên Postgres 17 thật).
- **Chưa chạy `flutter analyze`, `flutter test`, thiết bị Android vật lý, iOS, hay matrix đa actor / deep link / copy-QR trên Android.**
- **Toàn V2 / BH-07 / V8 vẫn chưa nghiệm thu.**

## 7. Sửa trực tiếp sau `44af3a8`

**Codex sửa trực tiếp, không độc lập.** Hash và 40/40 ở mục 1–3 thuộc bản AGY. Lệnh kiểm lại bản sửa nằm trong báo cáo review vòng 3. Control PostgreSQL tùy chọn dùng cùng SQL cleanup trên bảng tạm và kiểm mutant bỏ điều kiện actor. XML selector trong controls được dựng từ mã. Cây `uiautomator` trên emulator và ca tranh chấp hai kết nối PostgreSQL vẫn `NOT RUN`. [Review vòng 3](android_lifecycle_review_r1_20261202.md#vòng-3-44af3a8)

Trước lượt runtime, tạo manifest ngay sau khi build APK debug bằng `flutter build apk --debug --dart-define-from-file=.build/android-local-runtime/flutter-local.json`. Dùng `package_name=com.badmintonhub.badminton_hub`, `build_mode=debug`, `app_env` và `supabase_url` từ chính file build vừa dùng, SHA-256 của `build/app/outputs/flutter-apk/app-debug.apk`, cùng 12 ký tự đầu SHA-256 của anon key theo UTF-8. Ghi các trường `package_name`, `build_mode`, `app_env`, `supabase_url`, `apk_sha256`, `anon_key_sha12` vào `.build/android-local-runtime/android-apk-manifest.json`. Cài đúng APK vừa băm lên `bh07_api36`. Manifest là chứng từ build do điều phối viên tạo.

Nếu seed mất phản hồi và cleanup chưa thấy hàng sở hữu, giữ journal trong `private/` đến khi điều phối viên xác minh trạng thái SQL của lượt đó. Khi hàng có marker đã xuất hiện, chạy lại `cleanup` bằng run ID của journal trên DB container đã seed. Journal tạo trước bản sửa thiếu ID container cần đối chiếu riêng trên instance ban đầu trước khi xử lý.

## Điều phối viên kiểm sau Codex sửa trực tiếp vòng 3 (02/12/2026)

Trên working tree chứa bản sửa trực tiếp của Codex (không độc lập), controls 40/40 PASS exit 0, `-DryRun` exit 0 và `py_compile` OK. Controls `-WithPostgres` 41/41 PASS exit 0, gồm `android_r3_an12_postgres_composite_cleanup` trên bảng TEMP (`search_path = pg_temp`, UUID tổng hợp) với fingerprint DB trước/sau giống hệt (21 bảng/92 dòng, sha256 `9c0430c7721e`). Kết quả này có trước runtime r1–r3 và bản sửa ở mục 8.

## 8. Sửa trực tiếp sau runtime r1–r3

**Codex sửa trực tiếp, không độc lập.** r1 và r2b dừng ở `UI_XML_PARSE_FAILED` tại step a. r2 dừng `SEED_FAILED` vì trùng nhãn fixture với r1. r3 có watcher adb chạy song song và dừng `UI_ADB_TIMEOUT`. Mẫu native màn Khách đã đọc được. AN12 P2 còn mở cho kiểm selector trên XML native đã lọc từ các màn hình cần kiểm. [Đối chiếu step a trong review](android_lifecycle_review_r1_20261202.md#sửa-trực-tiếp-sau-runtime-r1r3)

### Chạy kiểm chứng

Từ thư mục gốc repo, ghi exit code và SHA-256 của bốn script cho từng kết quả. Kỳ vọng 42 controls, `failed_controls=0` và DryRun có `ok=true`. Bản sửa mục này chưa chạy PowerShell.

```powershell
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_controls.ps1
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_run.ps1 -DryRun
Get-FileHash -Algorithm SHA256 scripts/bh07_android/android_ui.ps1,scripts/bh07_android/android_lifecycle_run.ps1,scripts/bh07_android/android_lifecycle_controls.ps1,scripts/bh07_android/android_lifecycle_fixture.py
```

Nếu mẫu Khách còn trên máy điều phối, kiểm parser trực tiếp. Lệnh chỉ in số node, kỳ vọng 25 với mẫu đã báo cáo.

```powershell
pwsh -NoProfile -Command '. ./scripts/bh07_android/android_ui.ps1; (Parse-AndroidUiXml -XmlText ([IO.File]::ReadAllText((Join-Path (Get-Location).Path ".build/android-runtime/diag/native_dump.xml")))).NodeCount'
```

**Mỗi lượt runtime phải dùng `-FixtureLabel` riêng.** Chọn một nhãn chưa dùng trong `android`, `android-r1` đến `android-r9`, kể cả khi lượt trước đã xác minh fixture vắng. Journal đã scrub và receipt cũ vẫn chặn seed lại cùng nhãn. Giữ các chứng từ đó để đối chiếu. Nếu hết nhãn, dừng trước khi gọi runner. Chạy một runner trên emulator, tắt watcher adb, chuẩn bị APK/manifest theo mục 7 và chụp fingerprint trước/sau theo runbook. `android-r4` đã dùng. Lệnh dưới đây là tham chiếu lịch sử, lệnh lượt tiếp theo nằm ở mục 9.

```powershell
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_run.ps1 -FixtureLabel android-r4 -Label android-runtime-r4
```

### Artifact XML private

Kiểm `ui_xml_parse_failures` trong receipt nếu có retry hoặc lỗi parse. `artifact_path` tính từ gốc repo. File nằm tại `.build/bh07-android-lifecycle/private/run-<invocation>/ui-xml-<n>.xml` dưới ACL/mode riêng đã xác minh ở preflight và được ghi sau cleanup. Chỉ giữ bản dựng XML đã che trong `.build/` bị Git bỏ qua, kể cả khi retry thành công. Xóa các file chẩn đoán của lượt sau khi điều phối viên phân tích xong. Giữ receipt và journal đã scrub theo quy trình hiện có. `cleanup.ui_dump_verified_absent` vẫn chứng minh xóa file XML thô trên emulator. `artifact_error` có mã cố định nếu ghi hoặc kiểm che thất bại.

**Cập nhật sau controls r4.** Codex sửa trực tiếp sau lượt 41/42 PASS của điều phối viên. XML bị cắt giữa giá trị thuộc tính trả `XML_UNEXPECTED_EOF`. Tài liệu thiếu phần tử gốc trả `XML_EMPTY` khi .NET báo `Root element is missing.` Hai mẫu này đã vào control đơn vị. Codex chạy lại 42/42 PASS (`failed_controls=0`, exit 0) và `-DryRun` trả exit 0, `ok=true`. Hai SHA-256 thay đổi so với log r4 là `android_ui` `9fd09838ced01b2a15d7a9be6941a29a7f1a74d1568bcea2144a7caa184a00b7` và `android_lifecycle_controls` `546663765cd6d990cfa890e479f2eb70acfbeb487f2a2e95d890d22507d33fa5`. Runtime emulator vẫn `NOT RUN` với bản sửa này.

## 9. Sửa trực tiếp sau runtime r4

Codex sửa trực tiếp trên working tree tại `135ad3d`. Runner chờ lại nếu `uiautomator` chưa có root hoặc thiếu xác nhận đúng path, giữ deadline gốc và dừng nếu hết giờ. Chẩn đoán `cat` bị chặn trước parser. Controls, DryRun và runtime emulator của bản sửa này còn `NOT RUN`. [Phân tích receipt r4 và luồng deadline](android_lifecycle_review_r1_20261202.md#sửa-trực-tiếp-nguyên-nhân-gốc-dump-null-root)

Từ thư mục gốc repo, ghi log và exit code mỗi lệnh. Kỳ vọng 45 controls, `failed_controls=0` và DryRun `ok=true`, cả hai exit 0. Control tùy chọn `-WithPostgres` thêm một ca trên bảng tạm, tổng 46 khi chạy với stack local đã chuẩn bị.

```powershell
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_controls.ps1
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_run.ps1 -DryRun
Get-FileHash -Algorithm SHA256 scripts/bh07_android/android_ui.ps1,scripts/bh07_android/android_lifecycle_run.ps1,scripts/bh07_android/android_lifecycle_controls.ps1,scripts/bh07_android/android_lifecycle_fixture.py
# Tùy chọn với stack local đang chạy
pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_controls.ps1 -WithPostgres
```

Khi controls và DryRun đạt, chạy một lượt trên `bh07_api36` với APK/manifest local theo mục 7 và tắt watcher adb. Ví dụ dùng `android-r5` nếu cả nhãn fixture và thư mục log còn trống. Nếu đã dùng, đổi cả hai sang lượt chưa dùng trong phạm vi mục 8.

```powershell
$runDir = '.build/android-runtime/r5'
$fingerprint = 'docs/reviews/bh07/machine_handoff_20261201_tools/db_fingerprint.py'
New-Item -ItemType Directory -Path $runDir -ErrorAction Stop | Out-Null
python -I $fingerprint "$runDir/before.json"
if ($LASTEXITCODE -ne 0) { throw 'Baseline fingerprint failed' }
try {
    pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_run.ps1 -FixtureLabel android-r5 -Label android-lifecycle-r5 | Tee-Object -FilePath "$runDir/run.log"
    $runtimeExit = $LASTEXITCODE
} finally {
    python -I $fingerprint "$runDir/after.json"
    if ($LASTEXITCODE -ne 0) { throw 'Final fingerprint failed' }
}
"runtime_exit=$runtimeExit"
git diff --no-index -- "$runDir/before.json" "$runDir/after.json"
```

Đọc `steps.step_a` và `ui_xml_parse_failures` trong receipt. Nếu chờ hết hạn, giữ nguyên mã cuối. Chẩn đoán `cat` chỉ được ghi nhận qua `UI_DUMP_FAILED`. Xác minh `cleanup.cleanup_ok`, `cleanup.ui_dump_verified_absent`, `cleanup.fixture_verified_absent` và việc khôi phục reverse. Đối chiếu dữ liệu public, schema, roles và sequences với baseline, ghi riêng thay đổi Auth refresh sequence nếu đã đăng nhập. Ghi các bước b–f theo chính verdict của lượt. AN12 P2 và nghiệm thu toàn V2 Android/BH-07/V8 vẫn mở.

## 10. Runtime r5 sau bản sửa null-root (`05be8fe`)

Điều phối viên chạy `-FixtureLabel android-r5 -Label android-lifecycle-r5` trên `emulator-5554`/`bh07_api36` (02/12, 04:51:47→04:52:15 UTC, khoảng 28 giây). Kết quả **FAIL**, `case_error=UI_WAIT_TIMEOUT` tại step a (`a_cold_start_and_login`); seed PASS, step b–f `NOT_RUN`. `ui_xml_parse_failures` rỗng, tức lỗi parse/null-root của r1–r4 không còn xuất hiện. Receipt không ghi selector nào hết hạn, nên điểm chờ cụ thể trong step a còn `UNKNOWN`. Cleanup OK (reverse khôi phục, dump vắng, fixture vắng), fingerprint DB trước/sau giống byte. Chưa chẩn đoán tiếp theo yêu cầu tạm dừng của chủ dự án. Android lifecycle vẫn chưa PASS; AN12 vẫn mở.

## 11. Điều phối viên sửa trực tiếp selector và runtime r6–r14 (không độc lập)

Theo yêu cầu chủ dự án xử lý nhanh, điều phối viên Claude Code chẩn đoán bằng UI thật trên emulator và sửa trực tiếp harness. Đây **không phải review độc lập**; cần Codex review delta trước khi ghi Đạt.

Nguyên nhân chung: `Card`/`ListTile` của Flutter gộp semantics con thành một `content-desc` nhiều dòng (ví dụ `"Trạng thái phí\nChưa chốt phí\n..."`, hàng người chơi `"G\nGuest A\nĐã xác nhận · Chưa điểm danh"`). Selector khớp nguyên chuỗi chờ mãi tới hết giờ. Ở kiểm tra phủ định (guard mất phiên khi mở lại app, dữ liệu còn sót sau logout), kiểu khớp này còn **không bao giờ kích hoạt**, tức fail-open.

Các thay đổi:
- `android_ui.ps1`: thêm `Get-AndroidLineRegex` (khớp đúng một dòng). Wait lưu cây cuối vào biến script để chẩn đoán local.
- `android_lifecycle_run.ps1`:
  - 26 lời gọi `Test-AndroidUiHasNode` dùng nhãn cố định (không clickable, không SearchFields) chuyển sang khớp theo dòng, cùng với tên buổi, tên người chơi, email Owner và "Đã xác thực". Nút bấm giữ khớp chính xác.
  - Logic điểm danh: thêm nhánh hàng gộp (node tên chứa đúng một dòng trạng thái, các nút là con). Nút phải nằm trọn trong màn hình và cao ≥ 48px, thay cho ngưỡng 92%, vì hàng cuối danh sách không thể cuộn thêm.
  - Ô lý do chốt phí: gõ sau khi focus ổn định, đọc lại ô để xác minh đúng nội dung rồi mới bấm Xác nhận, thử tối đa 3 lần, sau đó fail-closed.
  - Khi lỗi, cây UI cuối được ghi vào `.build/android-local-private/ui-diag/` (gitignored, không vào receipt).
  - Nhãn fixture mở rộng lên `android-r1..r99` (runner và fixture).
- `android_lifecycle_controls.ps1`: mock hiển thị lý do đã gõ trong ô, control nhãn không hợp lệ đổi `r10`→`r100`. Controls **45/45**, DryRun 0.

Môi trường: Gboard bật màn hướng dẫn "Try out your stylus" chiếm input, khiến chữ gõ không vào ô của app. Đã đóng màn này và đặt `settings secure stylus_handwriting_enabled 0` trên AVD `bh07_api36`. Đây là thay đổi cấu hình emulator, không phải lỗi app.

| Lượt | Kết quả | Ghi chú |
|---|---|---|
| r6 | FAIL `UI_WAIT_TIMEOUT` step a | đăng nhập thành công phía server, `owner_authenticated` không khớp Card |
| r7 | **không hợp lệ** | đổi nghĩa khớp chính xác toàn cục làm 23 controls fail, script vẫn chạy runtime; đã hoàn tác, từ r8 script dừng nếu controls fail |
| r8 | FAIL step b `session_detail_published` | tiêu đề buổi gộp nhiều dòng |
| r9 | FAIL step b `checked_in:Member A` | hàng sát đáy màn hình |
| r10 | FAIL step b `UI_NODE_NOT_FOUND` | nút Guest A dưới ngưỡng 92% |
| r11 | FAIL step b `finance_pre_finalize` | trạng thái phí trong Card |
| r12 | FAIL step b `finance_finalized` | lý do không vào ô |
| r13 | FAIL step b `UI_NODE_NOT_FOUND` | xác minh mới bắt đúng lỗi lý do; nguyên nhân là màn stylus của Gboard |
| **r14** | **PASS a–f**, exit 0 | 07:15:45→07:17:33 UTC |

r14: gate offline PASS (`in_progress`, `completed_audits` 0, `complete_operations` 0). Gate completed PASS (`completed`, đúng 1 audit/1 operation, `owner_request_matched_pairs` 1, 5/5 cặp operation/audit, không orphan, `payments` 0, `charge_total` 200000). Gate sau logout giữ nguyên. Cửa sổ quan sát offline 8843.8ms, 4 mẫu (khoảng cách lớn nhất 2295.5ms). Cleanup OK, fixture vắng, reverse khôi phục. Fingerprint trước/sau chỉ khác `auth.refresh_tokens_id_seq` 19→20 do đăng nhập; public 21 bảng/92 dòng giữ nguyên. r6–r13 đều cleanup OK, mỗi lượt có đăng nhập tăng Auth seq thêm 1.

Giới hạn giữ nguyên theo receipt: emulator thay thiết bị thật; request_id/payload continuity `NOT RUN` ở chế độ UI-only; offline mô phỏng bằng `adb reverse --remove`. AN12 P2 và nghiệm thu V2 Android/BH-07/V8 vẫn mở, chờ Codex review delta này.

## 12. Codex sửa trực tiếp AO1–AO7 sau vòng sửa AGY 2/2

Codex sửa trên nền `379020a` theo ủy quyền của chủ dự án. Đây là lượt sửa trực tiếp của reviewer.

- AO1–AO2 dùng khớp theo dòng cho banner Khách và marker đọc trạng thái. Wait đăng nhập trả về chính nút có nhãn khớp nguyên trường, clickable, enabled và có bounds hợp lệ. Tile mở tổng kết vẫn dùng nhãn ở dòng đầu và yêu cầu clickable/enabled.
- AO3 đếm từng dòng trạng thái của hàng và kiểm tra toàn bộ cây con trước khi chọn nút. Nhãn người chơi khác, tiêu đề section hoặc nhiều dòng trạng thái làm mất căn cứ chọn hàng. Sau tap, harness xác minh lại chính hàng của người chơi đó.
- AO4 kiểm tra tâm nút điểm danh bằng cửa sổ trên display 0 trong `dumpsys input`. Nút vẫn phải đủ chiều cao tối thiểu 48 px và nằm trong bounds màn hình. Điểm chạm phải thuộc frame và touchable region của cửa sổ app, sau khi xét các cửa sổ phía trước. Nếu chưa chứng minh được vùng chạm, harness lấy mẫu lại trong ngân sách chờ rồi trả `UI_TAP_REGION_UNSAFE`.
- AO5 chỉ gõ vào `EditText` có nhãn `Lý do *` trong dialog chốt phí khi dump xác nhận focus. Harness kiểm tra ô đã trống sau thao tác xoá và chỉ bấm `Xác nhận` khi dump xác nhận đúng nội dung trong chính ô đó. Tối đa ba lần thử.
- AO6–AO7 dùng XML cấu trúc đã khử dữ liệu từ lần đọc dump gần nhất trong lượt, gồm cả các lần đọc trực tiếp ở bước lý do và quan sát offline. Mẫu được đặt lại đầu lượt và chỉ ghi khi lượt lỗi đã thu được mẫu. Đích là `.build/android-local-private/ui-diag/run-<invocation_id>.xml` dưới repo. Writer từ chối reparse point và đích đã tồn tại. Diagnostic này nằm ngoài receipt và stdout.

Control mới có tiền tố `AO1_` đến `AO7_`. Sandbox của Codex kiểm tra tĩnh và probe Python tổng hợp. PowerShell 7, kết quả đỏ/xanh của controls, DryRun và runtime mới trên `bh07_api36` vẫn `NOT RUN`. Điều phối viên cần kiểm tra định dạng cửa sổ hiện tại của AVD, nút Guest sát đáy, focus và thao tác xoá trên Gboard, cùng đường ghi diagnostic khi chạy từ thư mục khác. Các giới hạn của mục 11 vẫn áp dụng. AN12 P2 và nghiệm thu V2 Android/BH-07/V8 vẫn mở.

### 12.1 Điều phối viên kiểm và chạy lại (02/12/2026)

Lần chạy controls đầu sau bản sửa Codex ra 56/58. Điều phối viên sửa thêm hai chỗ:

- Vòng nhập lý do có hai lần chờ cố định 400 ms và 300 ms mỗi lần thử. Hạn chót cũ chỉ bằng `StepTimeoutMs`, nên control có `StepTimeoutMs` 250 ms báo `UI_WAIT_TIMEOUT` giả. Hạn chót mới là `3 * (StepTimeoutMs + 700)` ms. Mỗi lần đọc dump vẫn dùng ngân sách của nó.
- Control AO7 chạy ba lượt trong cùng workspace mock với cùng nhãn fixture, nên lượt thứ ba báo `SEED_FAILED`. Mỗi lượt giờ dùng nhãn riêng: `android-r1`, `android-r2` và `android-r3`.

Kết quả kiểm:

- `git diff --check` sạch.
- Controls 58/58 PASS, DryRun exit 0.
- Kiểm đỏ: chạy controls mới với script production tại `379020a` cho 13/13 control AO FAIL.

Runtime r15 (`android-r15`, 09:47:16→09:49:10 UTC) exit 0, PASS seed và các bước a–f:

- Không có lỗi parse XML. Cleanup OK, fixture được xác minh đã vắng.
- Gate offline: `in_progress`, 0 audit/operation hoàn tất.
- Gate completed: đúng 1 audit và 1 operation hoàn tất. `owner_request_matched_pairs` 1, 5/5 cặp, không có operation hay audit lẻ, payments 0, `charge_total` 200000.
- Gate sau logout không đổi.
- Quan sát offline: 4 mẫu trong 8836,5 ms, khoảng cách lớn nhất 2299,7 ms.
- Fingerprint DB: public 21 bảng / 92 dòng không đổi, chỉ `auth.refresh_tokens_id_seq` tăng 20→21.

Đây vẫn là một lượt trên emulator do điều phối viên chạy, không phải QA độc lập. Delta Codex cùng hai chỉnh sửa trên cần review độc lập trước khi ghi Đạt. Các giới hạn của mục 11 vẫn áp dụng.

### 12.2 AGY review và sửa AR-A1 (02/12/2026)

AGY review độc lập delta `379020a..3ea61dc` và ghi kết quả vào [android_lifecycle_review_agy_ao_20261202.md](android_lifecycle_review_agy_ao_20261202.md). AO1–AO7 được xác nhận đã đóng, nhưng còn một phát hiện mới AR-A1 (P2), nên kết luận là Chưa đạt. Điều phối viên sửa trực tiếp AR-A1; đây không phải sửa độc lập.

- `Test-AndroidAppTapTarget` gặp lỗi `adb dumpsys input` (exit khác 0 hoặc có stderr) giờ trả `UI_ADB_COMMAND_FAILED`, tức lỗi thu thập exit 1. Trước đây trường hợp này bị gộp thành `UI_TAP_REGION_UNSAFE` exit 2. Runner không còn nuốt `UI_ADB_TIMEOUT` hay `UI_WAIT_TIMEOUT` của phép kiểm này.
- Khi một mẫu cho thấy nút bị che, harness vẫn tiếp tục các lần cuộn còn lại. Trước đây nó chỉ chờ tại chỗ. Nếu nút vẫn bị che sau các lần cuộn, kết quả vẫn là `UI_TAP_REGION_UNSAFE`.
- Có 2 control mới tiền tố `ARA1_`. Cả hai FAIL khi chạy với script production tại `3ea61dc` và PASS sau khi sửa.

Kết quả kiểm sau sửa:

- Controls 60/60 PASS, DryRun exit 0.
- Runtime r16 (`android-r16`, 10:13:52→10:15:45 UTC) exit 0. Seed và các bước a–f đều PASS. Không có lỗi parse XML, cleanup OK.
- Gate offline: chưa ghi nhận lần hoàn tất nào (0/0).
- Gate completed: 1 audit và 1 operation hoàn tất, `owner_request_matched_pairs` 1, 5/5 cặp operation/audit, payments 0, `charge_total` 200000.
- Quan sát offline: 4 mẫu trong 8776,4 ms, khoảng cách lớn nhất 2306,7 ms.
- Fingerprint DB: public 21 bảng / 92 dòng không đổi. Chỉ `auth.refresh_tokens_id_seq` tăng 21→22.

Bản sửa AR-A1 cần AGY review lại trước khi ghi Đạt.
