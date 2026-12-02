# Review độc lập bản sửa AO1–AO7 — BH-07 Android lifecycle harness

Ngày 02/12/2026. Reviewer độc lập: Antigravity (AGY). Nhánh `feat/bh07-completion-local`.

- **Base SHA:** `379020a` (mốc sau vòng sửa điều phối viên; AGY không là tác giả delta sau `379020a`).
- **Tested SHA:** `3ea61dc` (gồm bản sửa trực tiếp của Codex cho AO1–AO7 và 2 chỉnh sửa của điều phối viên Claude Code).
- **Phạm vi (`git diff 379020a 3ea61dc`):**
  - [`scripts/bh07_android/android_ui.ps1`](../../../scripts/bh07_android/android_ui.ps1) (`sha256: 617f86dc5b4fd88718e548a3c8b6ea676b15a53e53d31c7bba7c4062eac70b95`)
  - [`scripts/bh07_android/android_lifecycle_run.ps1`](../../../scripts/bh07_android/android_lifecycle_run.ps1) (`sha256: eedbd977e02ddd18dd82853cb81762a638cfbaea6433187c774975318c40e962`)
  - [`scripts/bh07_android/android_lifecycle_controls.ps1`](../../../scripts/bh07_android/android_lifecycle_controls.ps1) (`sha256: 667e0ed45cca85f0da65f8be275d2c1188cf61b9225df164560c24a0adac2754`)
  - [`docs/reviews/bh07/android_lifecycle_handoff_20261202.md`](android_lifecycle_handoff_20261202.md) (mục 12 và 12.1)
  - Đối chiếu với phát hiện gốc tại [`docs/reviews/bh07/android_lifecycle_review_orch_20261202.md`](android_lifecycle_review_orch_20261202.md) (`AO1` P1, `AO2–AO7` P2).

---

## 1. Lệnh đã chạy và kết quả

| Lệnh | Kết quả |
|---|---|
| `git diff 379020a 3ea61dc --stat` | Exit `0`. Đúng 4 file trong phạm vi (`687 insertions(+)`, `166 deletions(-)`). |
| `git diff 379020a 3ea61dc` | Exit `0`. Đã đọc toàn bộ diff (`84.126` bytes). |
| `git diff --check 379020a 3ea61dc` | Exit `0`. Không có lỗi khoảng trắng hay xung đột. |
| `pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_controls.ps1` | Exit `0`. `total_controls: 58`, `failed_controls: 0` (gồm `13/13` control `AO1_..AO7_` và `45/45` control nền). |
| `pwsh -NoProfile -File scripts/bh07_android/android_lifecycle_run.ps1 -DryRun` | Exit `0`. `dry_run: true`, `ok: true`; `ui_lib_sha256` (`617f86dc...`) và `fixture_script_sha256` (`bce0dbba...`) khớp đầu ra controls. |
| `python -m py_compile scripts/bh07_android/android_lifecycle_fixture.py` | Exit `0`. Kiểm tra cú pháp Python sạch (script này giữ nguyên so với `379020a`). |

**Bằng chứng do điều phối viên cung cấp (không phải lượt chạy của reviewer):**
- Kiểm đỏ tại `379020a`: điều phối viên báo `13/13` control `AO` mới FAIL khi chạy với script production ở `379020a`. Đối chiếu mã nguồn cho thấy cả 13 control đều đánh vào đúng kẽ hở thực có ở `379020a` (không xanh giả).
- Runtime r15 (`android-r15`, 09:47:16→09:49:10 UTC) trên `bh07_api36`: mục 12.1 ghi PASS seed và a–f, cleanup OK, DB public 21 bảng / 92 dòng giữ nguyên (`auth.refresh_tokens_id_seq` `20→21`).

---

## 2. Trạng thái từng phát hiện AO1–AO7

### AO1 (P1) — **Đóng**
- **Tại sao & làm thế nào:** Flutter gộp nhiều nhãn con vào cùng một `content-desc` cách nhau bằng xuống dòng (`\n`), nên regex neo đầu chuỗi (`^...`) sẽ bỏ sót nhãn nằm từ dòng thứ hai trở đi; ở các phép kiểm phủ định (guard mất phiên hoặc phát hiện thành công giả lúc offline), việc bỏ sót này gây **fail-open** (cho qua lỗi). Bản sửa đã chuyển toàn bộ banner Khách (`android_lifecycle_run.ps1:1135,1142,1525,1571,1584`) và 4 marker thành công giả offline (`1340–1343`, cùng tiêu đề tổng kết `1498`) sang `Get-AndroidLineRegex` (`(?:^|\n)<literal>(?:\r?\n|$)`). Trong `Wait-AndroidUiCondition` (`android_ui.ps1:1125–1128`), `$ForbiddenCondition` chạy trước `$Condition`, nên cây hỗn hợp có cả marker Owner lẫn banner Khách ở dòng sau vẫn kích hoạt `UI_FORBIDDEN_STATE` (`REOPEN_NOT_LOGGED_IN`), và vòng offline kiểm `$testOfflineForbidden` ở cả pha chờ trước gate, trong lúc gate chạy và trước reconnect (`1379,1431,1459`).
- **Control không xanh giả:** `AO1_guest_home_banner_on_second_line`, `AO1_reopen_mixed_owner_guest_tree_fails_closed`, `AO1_offline_success_markers_on_second_line_after_error` đều bắt lỗi trực tiếp logic neo `^` của `379020a`.

### AO2 (P2) — **Đóng**
- **Tại sao & làm thế nào:** Trước đây bước chờ `account_guest` chỉ kiểm nhãn theo dòng nên có thể thoát wait sớm khi gặp node gộp, rồi lệnh tìm nút đăng nhập bằng `-ExactContentDesc` ngay sau đó bị lỗi. Tại `android_lifecycle_run.ps1:1140–1147`, điều kiện chờ gọi trực tiếp `Find-AndroidUiNodes -ExactContentDesc 'Đăng Nhập / Đăng Ký' -RequireClickable -RequireEnabled`, bác nếu có >1 nút enabled (`UI_NODE_AMBIGUOUS`), đòi `bounds_valid`, và trả chính đối tượng nút tìm được qua `$accountGuestWait.Result` để `Invoke-AndroidTapNode` bấm đúng node đó.
- **Control không xanh giả:** `AO2_login_wait_requires_exact_clickable_enabled_node` chuyển dần qua 4 trạng thái (node gộp → không clickable → disabled → 1 enabled + 1 disabled) và đòi lần chạm đầu rơi đúng lượt dump 4 (ở `379020a` sẽ thoát wait ở dump 1 rồi nổ `UI_NODE_NOT_FOUND`).

### AO3 (P2) — **Đóng**
- **Tại sao & làm thế nào:** Kiểm tra cây con và trạng thái theo từng dòng tránh trường hợp một node cha gộp tên `Member A` bao bọc luôn hàng/nút của `Guest A`, hoặc hai dòng trạng thái nằm trong một node. `Get-AndroidPlayerRowStatus` (`android_ui.ps1:489–506`) duyệt toàn bộ hậu duệ (`Get-AndroidUiSubtree`, `479–487`), hủy ngay (`$null`) nếu thấy tiêu đề section (`$HeaderRegex`), thấy tên người chơi khác trên bất kỳ dòng nào (`$OtherPlayers -ccontains $line`), hoặc đếm được nhiều hơn 1 dòng trạng thái. `Get-ScopedPlayerRowRegion` (`android_lifecycle_run.ps1:678–757`) chặn luôn việc rơi về chế độ hàng phẳng nếu `$pNode` có dấu hiệu gộp cấu trúc (`$mergedName`), đồng thời buộc nút `Có mặt` nằm trong `$region.DescendantIds` và biên ngang/dọc của hàng (`792–804`). Sau khi tap, vòng chờ `checked_in:$PlayerName` (`854–862`) gọi lại `Get-ScopedPlayerRowRegion` cho đúng `$PlayerName`, đòi `Attendance -ceq 'Có mặt'` và `0` nút `Có mặt` còn sót trong `$reg.DescendantIds`.
- **Control không xanh giả:** `AO3_merged_member_cannot_borrow_nested_peer_button_or_status` (cả lúc chọn nút và lúc kiểm chứng sau tap) và `AO3_rejects_two_status_lines_and_section_in_row` đều fail ở `379020a`.

### AO4 (P2) — **Đóng** (nhưng phát sinh 1 phát hiện mới `AR-A1` P2)
- **Tại sao & làm thế nào:** `ScreenHeight` ở `Parse-AndroidUiXml` không biết các cửa sổ hệ thống (thanh điều hướng, bàn phím IME, overlay) đang che phía trên app. Hàm `Test-AndroidAppTapTarget` (`android_ui.ps1:508–574`) gọi `adb shell dumpsys input`, cắt bỏ phần lịch sử ANR (`525`), kiểm `DispatchEnabled: true` và `DispatchFrozen: false`, lấy `Display: 0`, kiểm `Node.Bounds` nằm gọn trong `logicalSize`, rồi duyệt danh sách `Windows:` từ trước ra sau (`0, 1, 2...`).
- **Trả lời các điểm kiểm riêng cho AO4:**
  - *Parser có fail-closed khi định dạng lạ không?* **Có.** Chỉ số cửa sổ không liên tiếp (`$line.Groups[1].Value -cne [string]$index`), thiếu `Display: 0`/`logicalSize`/`Windows:`, `touchableRegion=<unknown>`, thiếu `displayId=0`, `Rotation -cne '0'`, hay sai regex `$head`/`$region` đều trả `$false` (không bao giờ cho tap).
  - *Có thể PASS sai khi cửa sổ che không?* **Không thấy đường fail-open.** Mọi cửa sổ phía trên `MainActivity` (trừ `NOT_VISIBLE`) nếu nhận chạm (`!NOT_TOUCHABLE` và `!SPY`, có `(x,y)` trong `touchableRegion`) sẽ dừng ngay với `$false` vì tên không khớp `$appName` — kể cả khi `alpha=0`. Các cửa sổ không nhận chạm trực tiếp (hoặc `SPY`) nhưng `frame` che tâm nút, `alpha > 0` và thiếu `TRUSTED_OVERLAY` cũng bị chặn ở dòng `569`. Trên cửa sổ `MainActivity`, hàm đòi đủ `frameCoversTap`, `hasOpacity`, không dính các cờ chặn/bỏ chạm (`NO_INPUT_CHANNEL`, `PAUSE_DISPATCHING`, `DROP_INPUT`, `DROP_INPUT_IF_OBSCURED`) và có token hợp lệ.
  - *Có thể chặn oan khi an toàn không?* Trường hợp `SPY | TRUSTED_OVERLAY` (như vùng cử chỉ hệ thống) đã được loại khỏi `$receivesTouch` và bỏ qua ở dòng `569`, nên không chặn oan. Điều này nhất quán với việc r15 đã PASS thực tế trên AVD `bh07_api36` và ca `'safe'` trong `AO4_bottom_button_requires_proven_touch_target` (nút có `bottom = 2400` chạm mép nhưng tâm `y = 2360 < 2390` vẫn được cho tap). Tuy nhiên phần xử lý lỗi/timeout ADB khi gọi `Test-AndroidAppTapTarget` và khóa cuộn sau `$unsafeTapSeen` phát sinh lỗi phân loại ở phát hiện mới **`AR-A1` (P2)**.

### AO5 (P2) — **Đóng**
- **Tại sao & làm thế nào:** Trước đây runner chỉ tìm bất kỳ `EditText` nào khớp chữ đã gõ, nên dễ xác nhận nhầm nếu chữ rơi vào ô khác, hoặc nối chồng chữ khi gõ thiếu. `Get-AndroidFinalizeReasonDialog` (`android_ui.ps1:896–952`) neo đúng dialog có 1 tiêu đề `Chốt phí` không clickable và 1 nút `Xác nhận` clickable+enabled thuộc `$PackageName`, tìm đúng `EditText` có nhãn `Lý do *` (hoặc bám theo `$TextOnlyFieldPath` nếu nhãn chỉ là placeholder biến mất sau khi gõ và là `EditText` duy nhất), và chỉ tính `Focused = $true` khi duy nhất `EditText` đó có `focused="true"`. Vòng thử 3 lần (`android_lifecycle_run.ps1:1272–1308`) kiểm focus trước khi gõ, nếu ô còn nội dung khác `''` / `'Lý do *'` thì gửi `KEYCODE_CTRL_LEFT + KEYCODE_A` rồi `KEYCODE_DEL` và dump kiểm lại ô đã trống + còn focus, sau đó mới gõ và kiểm `Field.Text -ceq $finalizeReason` + `Focused` trước khi bấm `Xác nhận`.
- **Hạn chót `3 * ($StepTimeoutMs + 700)` có hợp lý không?** **Hợp lý.** Mỗi vòng thử có tối đa `400 ms` + `300 ms = 700 ms` ngủ cố định (`1276, 1297`) cộng 1 ngân sách dump; trước đây đặt chung `1 * $StepTimeoutMs` khiến control dùng `StepTimeoutMs = 250 ms` (ca `OfflineNoError`) chết oan ngay ở `sleep(400)`. Công thức mới vừa cho phép hoàn thành tối đa 3 lần thử khi timeout nhỏ trong unit/E2E control, vừa giữ cận trên xác định ở production (`3 * (25000 + 700) = 77.1s`, và từng lệnh ADB vẫn bị chặn trong ngân sách `$StepTimeoutMs`).
- **Mock focus / ô riêng có trung thực không?** **Trung thực.** Mock (`android_lifecycle_controls.ps1:832–838,1058–1070,1229–1250,1323–1335`) tách riêng `ReasonTexts.reason` và `ReasonTexts.other`, buộc tap trúng mới đặt `ReasonFocus`, `wrong-field` đẩy chữ vào `other` và để trống `reason`, `partial` chỉ ghi 4 ký tự ở lần gõ đầu rồi đòi đủ `Ctrl+A` + `DEL` mới xóa `reason`, và nút `Xác nhận` chỉ chốt khi `ReasonTexts.reason` khớp chính xác chuỗi mong đợi.

### AO6 (P2) — **Đóng**
- **Khử dữ liệu:** `ConvertTo-AndroidUiDiagnosticXml` (`android_ui.ps1:576–622`) chỉ tái tạo thẻ cấu trúc `<ui-dump-prefix>` tối đa 512 dòng với `depth`, `class` (allowlist `android(x)?.*`), `bounds` (`[d,d][d,d]`), thay mọi `text`/`content-desc` ngoài `EditText` bằng hằng `&lt;redacted&gt;` (bỏ hẳn ở `EditText`), bỏ `hint`/`resource-id`/comment/CDATA và cắt an toàn phần XML lỗi — không thể lọt email, UUID hay mật khẩu vào tệp diagnostic.
- **Neo repo root & từ chối reparse point:** `Save-AndroidUiLastDiagnostic` (`android_ui.ps1:624–661`) nhận `$RepoRoot` (bám `$PSScriptRoot` khi chạy CLI, không phụ thuộc `Get-Location`), kiểm tra thuộc tính `Directory` và từ chối `ReparsePoint` ở từng tầng `$RepoRoot`, `.build`, `android-local-private`, `ui-diag`, kiểm tra đích chưa tồn tại (`GetAttributes`) rồi mở với `[IO.FileMode]::CreateNew`.
- **Ngoài receipt/stdout & chạy cả với mock:** `android_lifecycle_run.ps1:1605–1609` bỏ điều kiện `$null -eq $InjectedAdbRunner`, ghi im lặng trong `catch` và không đưa đường dẫn hay XML vào `$receiptObj` hoặc `stdout`. Hai control `AO6_` xác minh đủ các nhánh này (gồm `Push-Location` sang thư mục khác và `Junction` cho cả thư mục lẫn file đích).

### AO7 (P2) — **Đóng**
- **Cập nhật ở đường thu dump chung & đặt lại đầu lượt:** `Get-AndroidUiDump` (`android_ui.ps1:737–744`) xóa giá trị cũ rồi cập nhật `$script:AndroidUiRunDiagnostic.Xml` cho mọi lệnh dump (gồm các dump trực tiếp ở bước nhập lý do `1277,1290,1298` và pha offline `1369,1414,1452`), còn `$script:AndroidUiLastWait` trong `Wait-AndroidUiCondition` đã bị xóa. `Invoke-AndroidLifecycleRun` đặt lại biến về `$null` ngay đầu hàm (`891`), khởi tạo `@{ Xml = $null }` trước `try` (`1053`), và xóa lại trong `finally` (`1618`). Tệp đặt tên theo `run-<invocation_id>.xml`.
- **Control AO7 dùng `-FixtureLabel` riêng (`android-r1`, `android-r2`, `android-r3`) có làm yếu kiểm tra "cùng label → hai tệp riêng" không?** **Không.** Trước bản sửa, tệp diagnostic ghi theo tham số `-Label` (`$Label.txt`), không phải `-FixtureLabel`. Trong `AO7_latest_direct_sample_and_same_label_isolation` (`controls.ps1:1557–1576`), cả ba lần gọi `Invoke-AoLifecycleControlRun` vẫn dùng **cùng một `-Label 'ao-control'`** (`1400`); việc đổi `-FixtureLabel` chỉ để tuân thủ rule "mỗi `-FixtureLabel` dùng một lần" của `android_lifecycle_fixture.py` trong cùng workspace mock (tránh `SEED_FAILED` ở lượt 3). Hai lượt lỗi sau dump vẫn tạo ra 2 tệp `run-<invocation_id>.xml` tách biệt dưới cùng `-Label`.

### Tài liệu mục 12 và 12.1 — **Khớp bằng chứng**
- [`docs/reviews/bh07/android_lifecycle_handoff_20261202.md:337–371`](android_lifecycle_handoff_20261202.md#L337-L371) mô tả đúng cơ chế thực tế trong code ở từng AO1–AO7, giải thích chính xác lý do và công thức của 2 chỉnh sửa bởi điều phối viên (hạn chót `3 * (StepTimeoutMs + 700)` và 3 `-FixtureLabel` trong AO7), ghi nhận đầy đủ giới hạn môi trường của Codex (mục 12) và giữ rõ r15 là lượt emulator do điều phối viên chạy (không phải QA độc lập), giữ các giới hạn mục 11 và trạng thái mở của AN12 P2 / V2 Android / BH-07 / V8. Không có claim vượt bằng chứng.

---

## 3. Phát hiện mới

- **AR-A1 — P2 — `scripts/bh07_android/android_ui.ps1:521-522` và `scripts/bh07_android/android_lifecycle_run.ps1:787,805-815,826-830,846-848` — Lỗi hoặc timeout `adb dumpsys input` ở lần thử đầu bị gán nhầm thành `UI_TAP_REGION_UNSAFE` (`FAIL` exit `2` thay vì `ERROR` exit `1`), và cờ `$unsafeTapSeen` khóa cuộn ngay cả khi nút ở vùng che có thể cuộn lên.**
  - **Mô tả:** Tại `android_ui.ps1:522`, nếu lệnh `adb shell dumpsys input` trả `ExitCode -ne 0` hoặc `StdErr` khác rỗng, `Test-AndroidAppTapTarget` trả về `$false` giống như khi bị cửa sổ che, thay vì ném `UI_ADB_COMMAND_FAILED`. Tại `android_lifecycle_run.ps1:805–815`, khối `try/catch` nuốt cả `UI_ADB_TIMEOUT` và `UI_WAIT_TIMEOUT` ngay cả khi `$unsafeTapSeen` vẫn là `$false` (chưa từng chứng minh được cửa sổ che nào) rồi bật `$unsafeTapSeen = $true`. Cuối vòng lặp (`846–848`), runner luôn gọi `Fail-LifecycleCheck 'UI_TAP_REGION_UNSAFE'`. Ngoài ra, khi `$unsafeTapSeen = $true` ở lần đầu, dòng `826–830` bỏ qua mọi lượt `swipe` tiếp theo.
  - **Tình huống lỗi:** (1) Khi `adbd` rớt/trả lỗi hoặc `dumpsys input` treo `UI_ADB_TIMEOUT`, hoặc khi người chơi thứ nhất (`Member A`) dùng vừa cạn `$checkInDeadline` ngay trước lúc `Guest A` gọi `Test-AndroidAppTapTarget` (`UI_WAIT_TIMEOUT`), runner không báo `ERROR` (`exit 1`, `UI_ADB_COMMAND_FAILED` / `UI_ADB_TIMEOUT`) hay `UI_WAIT_TIMEOUT`, mà kết luận sai là `UI_TAP_REGION_UNSAFE` (`FAIL`, `exit 2`) — vi phạm quy ước phân tách lỗi thu thập và lỗi app (`AN11`). (2) Nếu một nút cao ≥ 48 px nằm sau thanh điều hướng ở một danh sách còn cuộn xuống được, chỉ một mẫu thấy che ở đầu vòng lặp sẽ khiến 5 lượt còn lại đứng chờ tại chỗ rồi báo `UI_TAP_REGION_UNSAFE` thay vì thử cuộn lên.
  - **Cách sửa:** Trong `Test-AndroidAppTapTarget`, ném `Fail-AndroidUi 'UI_ADB_COMMAND_FAILED'` khi `$res.ExitCode -ne 0` hoặc `StdErr` không rỗng. Trong `Complete-PlayerCheckIn`, không nuốt `UI_ADB_TIMEOUT`, và chỉ chuyển `UI_WAIT_TIMEOUT` sang `break` giữ `UI_TAP_REGION_UNSAFE` khi `$unsafeTapSeen` đã là `$true` từ một mẫu `dumpsys` hợp lệ trước đó; cân nhắc cho phép cuộn nếu chưa chạm đáy hoặc tách riêng cơ chế chờ overlay vs cuộn. Bổ sung control kiểm tra lỗi/timeout `dumpsys input` thoát `1` (`ERROR`) / `UI_WAIT_TIMEOUT` thay vì `UI_TAP_REGION_UNSAFE`.

---

## 4. NOT RUN

- **Emulator / thiết bị thật / ADB thật:** Reviewer không chạy `bh07_api36`, không chạy runtime r15, không kiểm tra thực tế định dạng `dumpsys input` của AVD, không chạy kiểm đỏ `379020a` trong shell (chỉ đối chiếu code tĩnh và ghi nhận báo cáo 13/13 FAIL của điều phối viên), không kiểm tra thao tác xóa `KEYCODE_CTRL_LEFT+KEYCODE_A`/`KEYCODE_DEL` trên Gboard thật hay ghi tệp diagnostic ngoài thư mục repo khi chạy CLI thật gặp lỗi.
- **PostgreSQL / Docker thật:** Không chạy `-WithPostgres` hay stack Docker/Kong/Postgres local.
- **Kiểm chứng ngoài phạm vi:** Không chạy `flutter analyze`, `flutter test`, đối chiếu `request_id`/`payload` continuity, thiết bị Android vật lý, iOS; toàn V2 Android / BH-07 / V8 vẫn chưa nghiệm thu.

Kết luận: Chưa đạt
