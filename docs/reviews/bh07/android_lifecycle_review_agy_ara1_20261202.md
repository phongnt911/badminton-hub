# Review độc lập bản sửa AR-A1 — BH-07 Android lifecycle harness

Ngày 02/12/2026. Reviewer độc lập: Antigravity (AGY). Nhánh `feat/bh07-completion-local`.

- **Base SHA:** `3ea61dc`
- **Tested SHA:** `a9af37b` (điều phối viên sửa trực tiếp AR-A1 sau báo cáo review trước)
- **Phạm vi (`git diff 3ea61dc a9af37b`):**
  - [`scripts/bh07_android/android_ui.ps1`](../../../scripts/bh07_android/android_ui.ps1) (`sha256: 301f7f96a4fa0a88a8a4284d184c414f1c2a2d67c2ea839f6fe7406d8424647d`) — `Test-AndroidAppTapTarget`
  - [`scripts/bh07_android/android_lifecycle_run.ps1`](../../../scripts/bh07_android/android_lifecycle_run.ps1) (`sha256: b6b3e2e21249bc136293f37eff1148465750a9a0b609312346157ae25917c72c`) — vòng lặp `Complete-PlayerCheckIn`
  - [`scripts/bh07_android/android_lifecycle_controls.ps1`](../../../scripts/bh07_android/android_lifecycle_controls.ps1) (`sha256: 75b7e9ec34de4c1e441f9e7ef2d9251e47df580e41fd8ae74ba6db06b74aad44`) — bổ sung 2 control tiền tố `ARA1_` và nhánh mock `'adbfail'`
  - [`docs/reviews/bh07/android_lifecycle_handoff_20261202.md`](android_lifecycle_handoff_20261202.md) (mục `12.2`)
  - [`docs/reviews/bh07/android_lifecycle_review_agy_ao_20261202.md`](android_lifecycle_review_agy_ao_20261202.md) (báo cáo vòng trước được commit vào `a9af37b`)
  - Đối chiếu với phát hiện gốc `AR-A1` tại [`docs/reviews/bh07/android_lifecycle_review_agy_ao_20261202.md`](android_lifecycle_review_agy_ao_20261202.md#L75-L78).

---

## 1. Lệnh đã chạy và kết quả

| Lệnh | Kết quả |
|---|---|
| `git diff 3ea61dc a9af37b --stat` | Exit `0`. 5 file trong diff (`134 insertions(+)`, `13 deletions(-)`). |
| `git diff 3ea61dc a9af37b` | Exit `0`. Đã đọc toàn bộ diff (`213` dòng output). |
| `git diff --check 3ea61dc a9af37b` | Exit `0`. Không có lỗi khoảng trắng hay xung đột. |
| `pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_controls.ps1` | Exit `0`. `total_controls: 60`, `failed_controls: 0` (gồm `2/2` control `ARA1_` mới và `58/58` control cũ; `android_lifecycle_fixture` giữ `bce0dbba642a2a757e8e9605cfe66d969ff7af52b792734d11f66734a7cc05a8`). |
| `pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_run.ps1 -DryRun` | Exit `0`. `dry_run: true`, `ok: true`; `ui_lib_sha256` (`301f7f96...`) và `fixture_script_sha256` (`bce0dbba...`) khớp đầu ra controls. |

**Bằng chứng do điều phối viên cung cấp (không phải lượt chạy của reviewer):**
- Kiểm đỏ tại `3ea61dc`: điều phối viên báo `2/2` control `ARA1_` FAIL khi chạy với script production ở `3ea61dc`.
- Runtime r16 (`android-r16`, `10:13:52→10:15:45 UTC`) trên emulator `bh07_api36`: mục `12.2` ghi PASS seed và các bước `a–f`, cleanup OK, DB public 21 bảng / 92 dòng giữ nguyên (`auth.refresh_tokens_id_seq` `21→22`).

---

## 2. Trạng thái AR-A1 và các điểm kiểm tra

### AR-A1 (P2) — **Đóng**

- **Tại sao & làm thế nào — phân tách lỗi thu thập ADB và cho phép cuộn khi bị che:**
  1. **Lỗi `adb dumpsys input` (`android_ui.ps1:522-524`):** Lỗi từ công cụ thu thập (`ExitCode -ne 0` hoặc `StdErr` khác rỗng) phải dừng với lỗi thu thập (`ERROR`, exit `1`) thay vì giả định là vùng chạm không an toàn của app (`FAIL`, exit `2`). Hiện `Test-AndroidAppTapTarget` ném `Fail-AndroidUi 'UI_ADB_COMMAND_FAILED'`, được `Get-RunnerExceptionInfo` (`android_lifecycle_run.ps1:63`) phân loại `ERROR` (`exit 1`).
  2. **Không nuốt `UI_ADB_TIMEOUT` / `UI_WAIT_TIMEOUT` (`android_lifecycle_run.ps1:787, 805`):** Bỏ hẳn khối `try/catch` quanh `Test-AndroidAppTapTarget` ở dòng `805`. Vì không còn `catch` tại lời gọi này, `UI_ADB_TIMEOUT` thoát `1` (`ERROR`) và `UI_WAIT_TIMEOUT` thoát `2` với `case_error = 'UI_WAIT_TIMEOUT'` (không gán nhầm `UI_TAP_REGION_UNSAFE`). Nhánh `catch` ở dòng `787` trên `Get-AndroidUiDump` chỉ chuyển `UI_WAIT_TIMEOUT` sang `break` giữ `UI_TAP_REGION_UNSAFE` khi `$unsafeTapSeen` đã là `$true` từ một lần `Test-AndroidAppTapTarget` trả `$false` hợp lệ trước đó; `UI_ADB_TIMEOUT` và `UI_ADB_COMMAND_FAILED` từ dump vẫn ném ra thành `ERROR` (`exit 1`).
  3. **Cuộn khi mẫu thấy che (`android_lifecycle_run.ps1:820-828`):** Xóa khối `if ($unsafeTapSeen)` đứng chờ tại chỗ, để các lượt `$scrollAttempt -lt 5` tiếp tục gọi `Invoke-AndroidSwipe` kéo danh sách lên. Nếu sau tối đa 5 lần cuộn vẫn chưa có mẫu nào an toàn (`$null -eq $chosenBtn` và `$unsafeTapSeen = $true`), dòng `835-837` vẫn fail-closed với `UI_TAP_REGION_UNSAFE` (`exit 2`).

- **Kiểm tra control `ARA1_` (không xanh giả):**
  - `ARA1_touch_target_adb_failure_is_collection_error` (`controls.ps1:1485-1492`): dùng `BottomCheckInMode = 'adbfail'` trả `ExitCode = 1`, `StdErr = 'error: closed'`. Ở `3ea61dc`, `Member A` gặp lỗi `dumpsys input` bị chuyển thành `$false` → `$unsafeTapSeen = $true` → `UI_TAP_REGION_UNSAFE` (`ExitCode = 2`), nên control FAIL ở cả `case_error` lẫn `ExitCode`. Ở `a9af37b`, control nhận `UI_ADB_COMMAND_FAILED` và `ExitCode = 1` và không tap.
  - `ARA1_unsafe_sample_does_not_block_scroll` (`controls.ps1:1494-1503`): dùng `BottomCheckInMode = 'covered'` (`Member A` an toàn được tap không cần swipe; `Guest A` ở `2320..2400` bị `NavigationBar0` `2310..2400` che). Ở `3ea61dc`, `$unsafeTapSeen = $true` chặn mọi `swipe` nên không có `'swipe'` trong `AdbActions` (`$lastSwipe = -1`), control FAIL. Ở `a9af37b`, `swipe` chạy sau `checkin_touch_target` và vẫn fail-closed với `UI_TAP_REGION_UNSAFE`.
  - *Lưu ý độ phủ kiểm thử (không chặn Đạt):* Chưa có control riêng mô phỏng `TimedOut = $true` (`UI_ADB_TIMEOUT`) hoặc `UI_WAIT_TIMEOUT` ngay tại `Test-AndroidAppTapTarget`, hay ca cuộn thành công từ trạng thái bị che. Tuy nhiên qua đọc mã trực tiếp, không còn nhánh `try/catch` nào quanh `Test-AndroidAppTapTarget` nên việc giữ nguyên `UI_ADB_TIMEOUT` (`exit 1`) và `UI_WAIT_TIMEOUT` (`exit 2`) được bảo đảm về cấu trúc.

- **Đánh giá việc bỏ `try/catch` với timeout trong ngân sách check-in:**
  - **Hành vi mới:** Một lần `UI_ADB_TIMEOUT` tại `Test-AndroidAppTapTarget` (ngân sách mặc định `3000 ms`, cắt theo phần còn lại của `$checkInDeadline`) giờ dừng ngay toàn lượt với `verdict = 'ERROR'`, `case_error = 'UI_ADB_TIMEOUT'`, `exit_code = 1` và vẫn chạy `finally` cleanup thay vì nuốt lỗi rồi thử lại đến 5 lần.
  - **Có fail-closed không?** **Có.** Khi có timeout, runner không bao giờ tap nút chưa được chứng minh, không thể báo `PASS` hay gán nhầm lỗi UI `UI_TAP_REGION_UNSAFE`, và vẫn dọn reverse/dump/fixture trong `finally`.
  - **Có chấp nhận được không?** **Chấp nhận được.** Thời lượng bình thường của `adb shell dumpsys input` thấp hơn nhiều so với ngưỡng `3000 ms`; nếu lệnh bị treo đủ `3000 ms`, giữ `ERROR` (`exit 1`) nhất quán với `Wait-AndroidUiCondition` (`android_ui.ps1:1122`), `Invoke-AndroidSwipe` (`1040`) và `Invoke-AndroidTapPoint` (`1002`), vốn đều không nuốt `UI_ADB_TIMEOUT`.
  - *Lưu ý biên cuối hạn chót (không chặn Đạt):* Nếu `$checkInDeadline` chỉ còn vài trăm ms (do `Member A` dùng gần hết ngân sách) trước khi gọi `Test-AndroidAppTapTarget` (`520-521`) hoặc `Invoke-AndroidSwipe` (`821, 825`), `Get-RemainingDeadlineMs` cắt `$budget` xuống nhỏ hơn thời gian chạy thật của lệnh ADB nên có thể phát sinh `UI_ADB_TIMEOUT` (`ERROR`, `exit 1`) thay vì quy đổi về `UI_WAIT_TIMEOUT` (`FAIL`, `exit 2`) như `Get-AndroidUiDump` (`android_ui.ps1:705-708`). Đây cũng là hành vi có sẵn ở `Invoke-AndroidTapPoint`/`Invoke-AndroidSwipe`, không làm suy giảm tính fail-closed.

- **Việc cuộn khi nút bị che có thể làm bấm nhầm hàng/nút không?**
  - **Không.** Mỗi lần cuộn đều không giữ tọa độ cũ: vòng lặp thu `Get-AndroidUiDump` mới (`785`), chạy lại `Get-ScopedPlayerRowRegion` (`790`) để buộc đúng tên `$PlayerName`, kiểm tra toàn bộ subtree không lẫn tên peer, không lẫn tiêu đề section, chỉ có 1 dòng trạng thái, kiểm tra nút `Có mặt` nằm trong `$region.DescendantIds` và biên ngang/dọc của hàng với `height >= 48` (`792-804`), rồi kiểm tra lại `Test-AndroidAppTapTarget` (`805`) trên tọa độ mới trước khi gọi `Invoke-AndroidTapNode` (`840`) và xác minh hậu tap trên chính hàng đó (`843-851`). Ở layout phẳng nếu `Member A` bị cuộn khuất khỏi cây XML, `Get-ScopedPlayerRowRegion` (`727-728`) trả `$null` (từ chối đoán) thay vì bấm nhầm nút còn lại.

- **Tác động lên AO1–AO7:**
  - Delta chỉ sửa `Test-AndroidAppTapTarget` (phục vụ AO4) và vòng check-in trong `Complete-PlayerCheckIn` (AO3/AO4). Các bảo chứng từ chối cửa sổ che/định dạng lạ của AO4 và xác định phạm vi hàng của AO3 vẫn giữ nguyên; AO1, AO2, AO5, AO6, AO7 không bị chạm tới.

- **Tài liệu mục 12.2 (`docs/reviews/bh07/android_lifecycle_handoff_20261202.md:373-390`):**
  - **Không vượt bằng chứng.** Mục `12.2` ghi đúng kết quả vòng review trước, nêu rõ điều phối viên sửa trực tiếp (không độc lập), mô tả đúng thay đổi của `Test-AndroidAppTapTarget`, vòng cuộn và 2 control `ARA1_`, tách đúng số liệu controls/DryRun với lượt emulator r16 của điều phối viên, và giữ yêu cầu review lại từ AGY trước khi ghi Đạt (cùng các giới hạn ở mục 11/12.1).

---

## 3. Phát hiện mới

- Không có phát hiện mới (`P0`/`P1`/`P2`).

---

## 4. NOT RUN

- **Emulator / thiết bị thật / ADB thật:** Reviewer không chạy `bh07_api36`, không chạy runtime r16, không kiểm tra thực tế trên ADB thật việc cuộn gỡ che một nút `Có mặt` đang nằm sau thanh điều hướng.
- **Kiểm đỏ `3ea61dc` và tình huống timeout mô phỏng:** Reviewer không chạy shell checkout về `3ea61dc` để tái lập đỏ (chỉ đối chiếu mã tĩnh và ghi nhận báo cáo `2/2` FAIL của điều phối viên), chưa chạy test mock riêng cho `UI_ADB_TIMEOUT`/`UI_WAIT_TIMEOUT` trong `Test-AndroidAppTapTarget`.
- **PostgreSQL / Docker thật và kiểm chứng ngoài phạm vi:** Không chạy `-WithPostgres`, stack Docker/Kong/Postgres local, thiết bị Android vật lý, `flutter analyze`, `flutter test`, hay đối chiếu `request_id`/`payload` continuity; toàn V2 Android / BH-07 / V8 vẫn chưa nghiệm thu.

Kết luận: Đạt
