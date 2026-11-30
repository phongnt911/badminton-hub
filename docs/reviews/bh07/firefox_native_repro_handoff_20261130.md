# BH-07 Phase 1 Handoff (Sửa vòng 3/3): Firefox Native Window Observer & Repro Runner — 30/11/2026

**Trạng thái: `Chờ review` (sau sửa vòng 3/3 theo [review R3](firefox_native_repro_review_r3_20261130.md); browser runtime, Docker và DB giữ `NOT RUN`; chưa nghiệm thu).** Tài liệu này cập nhật gói bàn giao "AGY phase 1" theo [kế hoạch 30/11/2026](../../superpowers/plans/2026-11-30-bh07-firefox-native-window-repro.md), tiếp nối [báo cáo chẩn đoán 17/11/2026](firefox_headed_input_runtime_20261117.md). Nhánh hiện tại: `feat/bh07-completion-local`, base `a0c933391c13e36d047a3c9a3d7b170d96190f04` (`a0c9333`), chưa commit/push.

Không chỉnh sửa [firefox_headed_input_probe.js](../../../scripts/bh07_browser/firefox_headed_input_probe.js) (SHA256 `fdb794afe2b2509186408c7fa4e62d0ea087c25ee9b4c33c85a79ef67c9d64a8`), `app`/`lib`, backend, `supabase`, schema, `AGENTS.md` hay các gói bằng chứng cũ. Mọi giới hạn kế thừa từ 17/11 giữ nguyên: local anon key đã hết hạn (lệnh gia hạn bị policy chặn), nên luồng chẩn đoán chỉ thực hiện UI no-submit, không nghiệm thu Guest authorization/read-success hay lifecycle; nguyên nhân stall 17/11 giữ `UNKNOWN`; toàn bộ V2, V2b, BH-07 và V8 vẫn chưa nghiệm thu; không merge `main`, không deploy, không pilot, không BH-08, không ký chấp nhận rủi ro.

## 1. Thành phần bàn giao Phase 1 và SHA256 bytes đã kiểm (vòng 3/3)

1. [firefox_native_window_observer.ps1](../../../scripts/bh07_browser/firefox_native_window_observer.ps1) — SHA256: `88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d`
   - Chỉ đọc Win32 qua `Add-Type` C# (`Bh07NativeObserver.Win32V3`, biên dịch qua `Initialize-Win32ObserverType`): `CaptureSnapshot` gọi qua một đường chung `CaptureWithResolver` dùng `RealWin32Call` với các API được phép (`GetForegroundWindow`, `GetTopWindow`, `GetWindow` `GW_HWNDNEXT = 2`, `GetWindowThreadProcessId`, `IsWindowVisible`, `IsIconic`, `IsZoomed`, `GetWindowRect`, `DwmGetWindowAttribute` `DWMWA_CLOAKED = 14`, `MonitorFromWindow` + `GetMonitorInfoW`, `GetSystemMetrics` `SM_CMONITORS = 80`, `OpenInputDesktop` + `CloseDesktop`).
   - Thứ tự z-order thực tế đi trực tiếp bằng `GetTopWindow(IntPtr.Zero)` + `GetWindow(..., GW_HWNDNEXT)` với cycle guard `HashSet<long>`, kiểm lỗi `Marshal.GetLastWin32Error()` (`ERROR_INVALID_WINDOW_HANDLE = 1400` -> `SnapshotStable = false`; lỗi khác -> `EnumOk = false`) và trần `4096`; xuất `z_order_source` (`"win32_gettopwindow_gw_hwndnext"` hoặc `"self_test_injected"`).
   - Không ghi/xuất PID, HWND, tiêu đề, tên hay đường dẫn tiến trình khác; không chụp màn hình. Nếu `GetForegroundWindow() != IntPtr.Zero` mà PID đọc ra `<= 0` hoặc `> int.MaxValue`, tăng `pid_read_errors` để fail-closed (`INCOMPLETE_WIN32_SNAPSHOT` / `PID_READ_ERROR`). So sánh ổn định 2 lượt trong `CaptureWithResolver` qua `[Bh07NativeObserver.Win32V3]::ArePassesConsistent(...)` kiểm từng trường (`Hwnd`, `ZOrder`, `Visible`, `Iconic`, `HasRect`, `Left`, `Top`, `Right`, `Bottom`).
   - **Tổng hợp trước khi cắt danh sách (`NR15`):** `Build-ObserverOutput` tính đối tượng `target_summary` (`scope: "all_target_windows_before_truncation"`) trên **toàn bộ** `$targetRecords` trước khi cắt `windows` theo `-MaxWindows`: `hwnd_count`, `ws_visible_hwnd_count`, `effectively_shown_hwnd_count`, `foreground_in_target_tree`, `any_occluder`, `any_dwm_cloaked`, `any_iconic`, `any_zero_visible_hwnd`.
   - Giới hạn giữ nguyên: `occlusion_geometry_mode: "window_rect_bounding_box"` dùng `GetWindowRect` (chưa đo `DWMWA_EXTENDED_FRAME_BOUNDS`) và `enum_windows_desktop_match_verified: false`.

2. [firefox_native_repro.ps1](../../../scripts/bh07_browser/firefox_native_repro.ps1) — SHA256: `39a9fcfe5f14ba63ea3bc0b6b460f8049b329e9efbf417b7a60bdd1c2d74e3ff`
   - **NR15 rollup an toàn:** `Build-ObserverRollup` (tự khép kín, không phụ thuộc helper ngoài để trích AST độc lập) **chỉ** đọc `target_summary` với đúng `scope: "all_target_windows_before_truncation"` (không bao giờ quét `windows[]`). Nếu bất kỳ mẫu nào thiếu `target_summary` hợp lệ hoặc `ok != true` / `data_complete != true`, mẫu đó làm tăng `incomplete_sample_count` (+ `missing_target_summary_count`), bị **loại khỏi kết luận âm tính** (`excluded_missing_summary_sample_count`), và mọi cờ chịu ảnh hưởng (`any_foreground_false_during_probe`, `any_occluder_during_probe`, `any_dwm_cloaked_during_probe`, `any_iconic_during_probe`, `any_zero_visible_hwnd_during_probe`) trả `"unknown"` nếu chưa có mẫu hợp lệ nào quan sát được giá trị `$true`.
   - **NR3 giới hạn hủy & xác minh cleanup:** `Invoke-ProcessSnapshotBounded` áp đặt timeout `-ProcessQueryTimeoutMs` (`200..15000`, mặc định `5000`) cho **lượt chờ** (`AsyncWaitHandle.WaitOne`); khi quá hạn sẽ gọi `BeginStop` (đợi `200 ms`) rồi `CloseAsync` **best-effort** để trả `PROCESS_QUERY_TIMEOUT` mà không chặn runner, và không gọi `close` nếu lỗi xảy ra trước `open`. Việc gọi `CloseAsync` **không xác nhận** CIM/WMI provider đang kẹt ở tầng OS đã dừng thực sự; kết quả ghi `StopSignalCompleted` và thống kê vào `cleanup_scope.cim_timeout_unverified_stop_count` trong receipt. Khi ngắt child timeout, `Complete-BoundedChildProcess` gọi `Kill($true)` nhưng `WaitForExit(3000)` **chỉ xác minh thoát đối với process gốc** (`cleanup_scope.root_wait_verified`); trạng thái thoát của process con/cháu giữ `cleanup_scope.descendants_exit_verified: false`. Truy vấn CIM là snapshot tại thời điểm quét, không phải atomic kernel snapshot.
   - Ràng buộc sở hữu PID (`OwnedLauncherMap` với kiểm tra cạnh `childCreated >= parentCreated`, re-poll tìm root cạnh tranh muộn, `pids_capped` fail-closed `PID_TREE_CAPPED`), rào `.cmd` (`Test-SafeCmdArgument`, `Format-CmdArgument`), và loại mẫu hoàn tất tại/sau thời điểm CLI thoát khỏi `during_probe_sample_count` (`boundary_or_post_exit_samples`) giữ nguyên từ vòng 2.

3. [firefox_native_controls.ps1](../../../scripts/bh07_browser/firefox_native_controls.ps1) — SHA256: `0768d56762ecb4e19606555d85e3941612ee174d762095f5c73116b6e999df19`
   - Bộ **15** offline controls PowerShell 7 (không Pester, không mở trình duyệt/Docker/DB), bao phủ đầy đủ các ca hành vi và mutant đơn dòng cho vòng 1, vòng 2 và vòng 3.

4. [firefox_native_repro_handoff_20261130.md](../../../docs/reviews/bh07/firefox_native_repro_handoff_20261130.md)
   - Tài liệu bàn giao này.

## 2. Sửa vòng 3/3 (ánh xạ NR15, NR3, NR9, NR10 → thay đổi → control)

| Mã review R3 | Nội dung sửa trong vòng 3/3 | Control kiểm chứng hành vi & mutant |
|---|---|---|
| **NR15 (P1)** | `Build-ObserverOutput` xuất `target_summary` tính trên toàn bộ target trước khi cắt theo `MaxWindows`; `Build-ObserverRollup` chỉ đọc `target_summary`, tăng `incomplete_sample_count` + `missing_target_summary_count`, loại mẫu thiếu khỏi kết luận âm tính và xuất `"unknown"` cho các cờ thiếu bằng chứng. | `nr15_pretruncation_summary_and_unknown_rollup` (2 target HWND với `-MaxWindows 1` trong đó HWND bị cắt là HWND duy nhất bị che phủ/cloaked/iconic; giả lập sample thiếu `target_summary` kiểu AST R3; hỗn hợp thiếu + âm tính => `"unknown"`, hỗn hợp thiếu + dương tính => `$true`, end-to-end `Invoke-ReproSchedule`) + mutant đơn dòng trong `nr9_*` |
| **NR3 (P2)** | `Invoke-ProcessSnapshotBounded` trả thêm `StopSignalCompleted`; `Invoke-ReproSchedule` ghi rõ `cleanup_scope` vào receipt (`cim_timeout_count`, `cim_timeout_unverified_stop_count`, `kill_tree_requested`, `root_wait_verified`, `descendants_exit_verified: false`); chuẩn hóa mô tả timeout lượt chờ và hủy best-effort trong handoff. | `nr2_nr3_nr4_nr5_nr6_live_runner_end_to_end_behaviors` Case D & Case I (`cleanup_scope` + `StopSignalCompleted`) + tài liệu mục 1 |
| **NR9 (P2)** | Sửa fixture `-1s` cutoff dùng cha `500` sinh tại `-2s` (trước con `200` tại `-1s`) để cô lập hoàn toàn điều kiện cutoff; tách C# `CaptureWithResolver` + `Convert-Win32SnapshotToInputData` để test trực tiếp luồng C# `fgPid=0` và 1px shift từ capture tới receipt; chạy 4 mutant đơn dòng trong bộ nhớ (`cutoff`, C# foreground `PidReadErrors++`, ngắt nối `ArePassesConsistent` khỏi capture dù comparator còn đúng, và bỏ `$cannotConcludeNegative` trong rollup). | `nr1_pid_session_binding_ambiguity_and_timestamp` (fixture cha `-2s` / con `-1s`) + `nr9_isolated_mutants_and_capture_to_receipt` |
| **NR10 (P2)** | Đính chính nhận định RED vòng 2/3 trong mục 3 (nêu rõ 2 ca thiếu type/helper chỉ kiểm tra hợp đồng API mới), cập nhật mô tả lượt chờ runspace + hủy best-effort + phạm vi chỉ wait process gốc của `NR3`, ghi đầy đủ kết quả RED/GREEN và SHA256 vòng 3/3. | Tài liệu này |

## 3. Lịch sử vòng 1/3 – 2/3 và đính chính NR10

- **Vòng 1/3:** chạy `pwsh -NoProfile -File scripts/bh07_browser/firefox_native_controls.ps1`: RED `6 FAIL / 12` → GREEN `12/12 PASS`. Review R2 chốt `Chưa đạt` (đóng `NR2`, `NR4`).
- **Vòng 2/3 (đính chính theo NR10 R3):**
  - Lần chạy RED vòng 2/3 (`13` controls / `5 FAIL`) gồm 3 ca tái hiện sai lệch hành vi trực tiếp trên bản R1 (`observer_win32_abi_compile_smoke` thiếu `z_order_source`, `runner_guard_rejections_fail_closed_exact_enums` chưa chặn `-OutDir` có `%TEMP%`, `nr1_pid_session_binding_ambiguity_and_timestamp` chưa hỗ trợ `OwnedLauncherMap`) và 2 ca dừng ở mức thiếu symbol/type mới của vòng 2 (`nr7_fg_pid_error_and_nr14_exact_rect_stability_collision` thiếu `Win32V3`, `nr2_...` thiếu `Test-SafeCmdArgument`) — nên 2 ca này ở mốc RED vòng 2 chỉ phản ánh chưa có API mới chứ chưa phải hồi quy đơn dòng.
  - GREEN vòng 2/3 đạt `13/13 PASS`; smoke desktop thật của điều phối viên trên `TargetPids=explorer` (`.build/agy-logs/observer-real-desktop-r2.json` đọc ở R3) ghi nhận `ok=true, data_complete=true, hwnd_count=89, z_order_source=win32_gettopwindow_gw_hwndnext, windows_truncated=true`. Review R3 đóng `NR1`, `NR5–NR8`, `NR11–NR14` và mở `NR15 (P1)` cùng `NR3`, `NR9`, `NR10 (P2)`.

## 4. Kết quả chạy control thật vòng 3/3 (RED → GREEN, lượt tác giả)

Lệnh duy nhất được phép chạy và đã chạy:

```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_native_controls.ps1
```

### RED vòng 3/3 (trên mã R2 sau khi cập nhật `firefox_native_controls.ps1`, trước khi sửa `observer` và `repro`)
- Exit code: `1`
- Kết quả: `{"total_controls":15,"failed_controls":3}` (`12 PASS / 3 FAIL`):
  1. `nr15_pretruncation_summary_and_unknown_rollup FAIL: Assertion failed: observer emits target_summary` — tái hiện trực tiếp thiếu trường tổng hợp toàn bộ trên R2.
  2. `nr2_nr3_nr4_nr5_nr6_live_runner_end_to_end_behaviors FAIL: Cannot index into a null array.` — thiếu `cleanup_scope` trong receipt R2 (`NR3`).
  3. `nr9_isolated_mutants_and_capture_to_receipt FAIL: Missing function 'Initialize-Win32ObserverType' in ...` — thiếu biên tách hàm live capture C# trên bản R2; tính nhạy hồi quy đơn dòng của từng dòng sửa được kiểm chứng trực tiếp bằng các mutant trong bộ nhớ của control này khi chạy bản đã tách biên.

*(Ghi chú gỡ lỗi giữa chừng trong vòng 3/3: lần chạy trung gian của control `nr9_isolated_mutants_and_capture_to_receipt` phát hiện thêm 3 lỗi tự kiểm trong harness test (`Add-Type` không tham chiếu assembly động nên chuyển sang `Func<string, long, long, long[]>` via `CaptureWithResolver`, cú pháp `(if ...)` trong `@(...)` của PowerShell, và `CS0162` unreachable code của mutant `if (false)` đổi sang runtime false `maxTargetZ < -999`), toàn bộ đã được sửa trước lượt chạy cuối.)*

### GREEN vòng 3/3 (chạy lại sau lần chỉnh sửa cuối cùng)
- Exit code: `0`
- Kết quả JSON:
  `{"total_controls":15,"failed_controls":0,"file_sha256":{"observer":"88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d","repro":"39a9fcfe5f14ba63ea3bc0b6b460f8049b329e9efbf417b7a60bdd1c2d74e3ff","controls":"0768d56762ecb4e19606555d85e3941612ee174d762095f5c73116b6e999df19","probe":"fdb794afe2b2509186408c7fa4e62d0ea087c25ee9b4c33c85a79ef67c9d64a8"}}`
- Toàn bộ **15/15 PASS** (lượt tác giả):
  1. `observer_selftest_redaction_and_bounds PASS`
  2. `observer_selftest_foreground_cloaked_iconic_occluder_and_monitor_math PASS`
  3. `observer_selftest_locked_desktop_and_iconic_target PASS`
  4. `observer_fail_closed_invalid_inputs_without_raw_exceptions PASS`
  5. `observer_win32_abi_compile_smoke PASS`
  6. `nr7_fg_pid_error_and_nr14_exact_rect_stability_collision PASS`
  7. `nr7_observer_win32_read_errors_and_enum_cap_fail_closed PASS`
  8. `nr8_observer_zorder_cloaked_target_and_lock_unknown PASS`
  9. `runner_dry_run_default_and_software_baseline_plan_and_driver PASS`
  10. `runner_guard_rejections_fail_closed_exact_enums PASS`
  11. `nr1_pid_session_binding_ambiguity_and_timestamp PASS`
  12. `nr2_nr3_nr4_nr5_nr6_live_runner_end_to_end_behaviors PASS`
  13. `nr15_pretruncation_summary_and_unknown_rollup PASS`
  14. `nr9_isolated_mutants_and_capture_to_receipt PASS`
  15. `static_safety_ast_finally_close_and_no_unowned_kill PASS`

## Codex tự sửa NR16

Codex trực tiếp sửa sau ba vòng AGY theo ủy quyền chủ dự án. Đây là bản tự sửa, không phải review độc lập. Các kết quả và tên trường ở trên ghi lại bản AGY trước sửa.

- Helper trả `KillAttempted=false` khi process đã thoát trước cleanup và `true` khi thực sự thử gọi `Kill(true)`. `RootExitVerified` ghi trạng thái thoát quan sát được của process gốc.
- Hai đường cleanup run-code ghi `cleanup_scope.run_code_kill_attempted` và `cleanup_scope.run_code_root_exit_verified`. Cờ xác minh process gốc là `null` nếu đường cleanup run-code chưa trả kết quả. `cleanup_scope.run_code_descendants_exit_verified` là `false`.
- Control NR16 kiểm hai trạng thái process. Case D kiểm cả ba trường receipt. Suite PowerShell 7 sau sửa chờ điều phối viên chạy.

## 5. Phần NOT RUN và giới hạn

- **Browser runtime, Docker, DB local: `NOT RUN`** trong Phase 1 (chưa chạy Firefox thật, chưa gọi `npx.cmd --no-install playwright-cli`, chưa khởi động server loopback hay container/DB).
- **Giới hạn kiểm chứng:** các ca Win32 nhiều cửa sổ, C# `CaptureWithResolver`, CIM timeout và runner end-to-end chạy qua `-SelfTestJson`, resolver tiêm vào C#, `.cmd` `echo-args.cmd` cục bộ và `InjectedProcessSnapshot`; chưa kiểm chứng đường CIM live không hợp tác ở tầng OS, chưa kiểm chứng thoát toàn bộ descendant process, và chưa kiểm chứng hành vi Firefox/z-order thật trên desktop tương tác `WinSta0\Default`.
- **Phạm vi dự kiến Phase 2 (chỉ chạy sau khi review Phase 1 Đạt):**

```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_native_repro.ps1 -Cases default-baseline,software-baseline -Repeat 5 -Interleaved
```
