# Review độc lập R4 — Firefox native-window repro

**Đạt Phase 1 sau vòng sửa cuối 3/3 của AGY, trong phạm vi công cụ chẩn đoán local offline.** NR15 đã đóng. Có một P2 về cách diễn giải receipt cleanup. Nguyên nhân stall ngày 17/11 vẫn **UNKNOWN**.

## Phạm vi và bằng chứng

- HEAD khớp base `a0c933391c13e36d047a3c9a3d7b170d96190f04`. Ba script và handoff là file untracked nên tôi đọc trực tiếp bản làm việc. Probe gốc không có delta so với base và SHA-256 tự tính là `fdb794afe2b2509186408c7fa4e62d0ea087c25ee9b4c33c85a79ef67c9d64a8`.
- **Lượt review độc lập.** Parser báo 0 lỗi ở cả ba script. Windows từ chối khởi chạy `pwsh.exe` với `Access is denied`. Tôi trích riêng `Build-ObserverRollup` bằng AST và chạy trong PowerShell hiện có. Cả 7 ca PASS gồm mẫu cắt thiếu summary, mẫu cắt có summary dương và âm, mẫu thiếu trộn với âm và dương, cờ summary sai kiểu, và danh sách mẫu rỗng. Các ca kiểm cả giá trị, kiểu cờ occlusion và bộ đếm mẫu incomplete.
- **Bằng chứng điều phối viên.** `.build/agy-logs/controls-after-r3.log` ghi exit 0 theo bàn giao, 15/15 PASS và 0 FAIL. Tôi đọc log và đối chiếu bốn SHA-256 với bytes hiện tại, tất cả khớp. Smoke `.build/agy-logs/observer-real-desktop-r3.json` có `ok=true`, `data_complete=true`, 89 HWND, `windows_truncated=true`, nguồn `win32_gettopwindow_gw_hwndnext`, summary trên đủ 89 HWND và không có khóa title.

## Đối chiếu các phát hiện còn mở ở R3

`observer`, `runner` và `controls` chỉ ba script `firefox_native_window_observer.ps1`, `firefox_native_repro.ps1` và `firefox_native_controls.ps1` trong `scripts/bh07_browser/`.

| Mã | Trạng thái | Đối chiếu |
|---|---|---|
| NR15 · P1 | **Đã đóng** | `observer:331–367,419` tính cờ trên toàn bộ target rồi mới cắt danh sách chi tiết. `runner:1027–1119,1753–1766` đọc summary đúng scope và đúng kiểu, loại mẫu thiếu hoặc không hợp lệ khỏi kết luận âm tính, giữ quan sát dương hợp lệ và đánh fail collection nếu có mẫu incomplete. `controls:1587–1709` kiểm HWND bị cắt là cửa sổ duy nhất có occluder, kiểm cloaked/iconic ở fixture riêng và kiểm receipt khi thiếu summary. |
| NR3 · P2 | **Đã đóng** | `runner:765–827,899–925,1361–1372,1801–1807` phân biệt timeout lượt chờ, tín hiệu dừng pipeline và phạm vi xác minh process gốc. Handoff dòng 18 và 84 khai rõ CIM/WMI không hợp tác và descendant exit chưa xác minh. Case D/I kiểm các trường receipt trên đường đã tiêm dữ liệu. Phạm vi nhãn receipt có ghi chú riêng tại NR16. |
| NR9 · P2 | **Đã đóng** | Fixture cutoff dùng cha sinh trước con. Control `nr9_isolated_mutants_and_capture_to_receipt` kiểm bốn mutant trong bộ nhớ cho cutoff, bộ đếm lỗi PID foreground, nối comparator vào capture và chặn kết luận âm tính. Hai ca C# dùng cùng `CaptureWithResolver` với đường live, đi qua chuyển đổi snapshot, output và receipt. Đây là kiểm hành vi qua resolver tiêm, còn ABI thật dựa vào smoke điều phối viên. |
| NR10 · P2 | **Đã đóng** | Handoff dòng 39–55 phân biệt RED do thiếu type/helper với kiểm hành vi trên bản đã có API, và dòng 18, 83–84 ghi rõ timeout lượt chờ, hủy best-effort và phạm vi xác minh cleanup. |

## Kiểm hồi quy các NR đã đóng

| Mã | Kết quả đối chiếu source và controls |
|---|---|
| NR1, NR11 | Giữ ràng buộc PID và thời điểm sinh, thứ tự thời gian cha–con, phát hiện root cạnh tranh ở lần poll sau và fail-closed khi cap cây. Fixture cutoff mới tách điều kiện cutoff khỏi thứ tự cha–con. |
| NR2, NR4 | Giữ session theo invocation, chỉ mở đường close sau khi chuẩn bị thử open, close trong finally, đường vào live cố định, schema software nghiêm ngặt, hash config và driver trước open. |
| NR5, NR13 | Giữ rào metacharacter ở output path và biên CMD, cùng quoting cho đối số có dấu bằng, phẩy hay khoảng trắng. Suite có batch echo và ca từ chối tham số chứa ký tự mở rộng. |
| NR6, NR12 | Giữ gate kiểu và số lượng mẫu, phân biệt collection với PASS của probe, kiểm lại CLI sau CIM và trước observer, loại mẫu hoàn tất tại hoặc sau thời điểm CLI thoát. Case J/K giữ đối chứng ranh giới. |
| NR7, NR8, NR14 | Đường Win32 đi qua resolver thật tới capture chung. PID foreground lỗi vẫn làm snapshot incomplete. Z-order vẫn đi theo chuỗi HWND có giới hạn và guard vòng lặp. Comparator vẫn so tọa độ chính xác và làm snapshot incomplete khi có lệch 1 px trong control. |

## Phát hiện mới

**NR16 · P2 — Phạm vi cờ cleanup trong receipt.** `runner:905–912,1620–1623,1706–1710,1801–1807`. Nếu CLI `run-code` thoát giữa lúc xác định timeout và gọi cleanup, caller vẫn ghi `kill_tree_requested=true`, còn helper thấy `HasExited` và bỏ qua `Kill(true)` lẫn `WaitForExit(3000)`. Receipt vẫn có thể ghi `root_wait_verified=true` vì helper xác nhận process đã thoát. Các cờ này cũng chỉ theo nhánh dọn `run-code` và không ghi nhận thao tác tương tự ở timeout của `open`, `close` hoặc observer. Sai lệch nằm ở cách đọc telemetry trên ca timeout, vốn đã bị đánh fail hoặc có lỗi. Nên trả cờ thử gọi kill và xác nhận process gốc đã thoát từ helper, rồi đặt tên hoặc ghi rõ phạm vi `run-code` ở receipt.

## Codex tự sửa NR16

**Codex trực tiếp sửa sau ba vòng AGY theo ủy quyền chủ dự án. Đây là bản tự sửa, không phải review độc lập.** Phát hiện trên và bằng chứng R4 mô tả bản trước sửa. Helper nay trả `KillAttempted` khi thực sự thử gọi `Kill(true)` và `RootExitVerified` theo trạng thái thoát quan sát được của process gốc. Hai đường cleanup run-code ghi các cờ này vào `cleanup_scope.run_code_kill_attempted` và `cleanup_scope.run_code_root_exit_verified`. `cleanup_scope.run_code_descendants_exit_verified` vẫn là `false`.

Controls kiểm process đã thoát trước cleanup, process còn sống và receipt của Case D. Suite PowerShell 7 sau sửa chờ điều phối viên chạy.

## NOT RUN

- Suite PowerShell 7 đầy đủ và smoke desktop riêng của reviewer. Lượt PowerShell 7 bị chặn ở bước khởi chạy.
- CIM live không hợp tác, xác minh thoát toàn bộ descendant, đối chứng Win32 nhiều cửa sổ Firefox trên desktop tương tác.
- Phase 2 gồm Firefox headed, Playwright CLI thật, click/RAF, cleanup phiên browser thật, loopback server, Docker và DB. Flutter analyze, Flutter test và runner DB ngoài phạm vi kiểm offline này.

**Kết luận — Đạt Phase 1 trong phạm vi offline.** Phase 2 và toàn V2/V2b/BH-07/V8 chưa nghiệm thu.
