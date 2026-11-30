# Review độc lập R3 — Firefox native-window repro

**Chưa đạt Phase 1 sau vòng sửa 2/3 của AGY, theo mốc chốt được giao.** NR15 có thể báo không có cửa sổ bị che trong khi observer đã bỏ cửa sổ đó khỏi danh sách xuất. Nguyên nhân stall 17/11 giữ **UNKNOWN**.

## Phạm vi và bằng chứng

- HEAD khớp base `a0c933391c13e36d047a3c9a3d7b170d96190f04`. Ba script và handoff là file untracked được đọc trực tiếp. Probe `firefox_headed_input_probe.js` không có delta so với base. SHA-256 tự tính là `fdb794afe2b2509186408c7fa4e62d0ea087c25ee9b4c33c85a79ef67c9d64a8`.
- Lượt điều phối viên chạy `pwsh -NoProfile -File scripts/bh07_browser/firefox_native_controls.ps1` exit 0, **13/13 PASS**. Tôi đọc `.build/agy-logs/controls-after-r2.log` và xác nhận SHA-256 của cả ba script và probe khớp log. Tôi cũng đọc `.build/agy-logs/observer-real-desktop-r2.json` của smoke `TargetPids=explorer`. JSON có `ok=true`, `data_complete=true`, `hwnd_count=89`, `z_order_source=win32_gettopwindow_gw_hwndnext`, `windows_truncated=true` và không có khóa title.
- Lượt chạy suite độc lập bị Windows từ chối khởi chạy `pwsh.exe` với `Access is denied`. Parser PowerShell sẵn có báo 0 lỗi cho cả ba script. Tôi chạy riêng helper rollup qua AST trong bộ nhớ cho NR15. Các nhận xét về độ nhạy dưới đây dựa trên mã và assertion, trừ lượt thử được ghi rõ.

## Đối chiếu review R2

`runner`, `observer` và `controls` lần lượt chỉ `firefox_native_repro.ps1`, `firefox_native_window_observer.ps1` và `firefox_native_controls.ps1` trong `scripts/bh07_browser/`. `handoff` chỉ `firefox_native_repro_handoff_20261130.md`.

| Mã | Trạng thái | Đối chiếu và độ nhạy control |
|---|---|---|
| NR1 | **Đã đóng** | `runner:140–159,185–246,375–391,1484–1505,1611–1627` đối chiếu PID kèm thời điểm sinh, loại root cạnh tranh ở các lần cập nhật và đánh dấu cây vượt cap. `controls:967–985,1497–1530` kiểm root đến muộn, cap ở helper và verdict khi cây vượt cap. Fixture cutoff tại `controls:898–905` có cha sinh sau con, nên bỏ riêng cutoff vẫn bị chặn bởi kiểm cạnh tại `runner:198–205`. Xem NR9. |
| NR3 | **Còn mở · P2** | `runner:732–824,1309–1325,1474–1478` giới hạn lượt chờ snapshot, trả timeout và yêu cầu dừng runspace bất đồng bộ khi cần. Case I (`controls:1417–1441`) bắt hồi quy chờ đồng bộ đối với pipeline ngủ và kiểm pre-open timeout không gọi close. Ca này chưa xác nhận CIM không hợp tác đã dừng. `runner:893–917` chỉ đợi process gốc sau `Kill(true)`; trạng thái descendant chưa được xác minh. Phần còn lại là giới hạn xác minh cleanup, chưa có tình huống treo vô hạn hoặc kill nhầm được xác nhận. Ghi rõ phạm vi receipt và trạng thái hủy chưa xác nhận. |
| NR5 | **Đã đóng** | `runner:445–464,834–871` kiểm metacharacter ở output path và biên gọi CMD, bọc argv có dấu bằng, phẩy hoặc khoảng trắng. `controls:837–857,1079–1086` nhạy với việc bỏ guard `%TEMP%` và mất quoting cho `-s=...` hoặc đường dẫn có nháy đơn. |
| NR6 | **Đã đóng** | `runner:640–702,1585–1603,1689–1707` giữ kiểm kiểu từng trường, phân biệt thu thập thành công với probe PASS và đòi ít nhất một mẫu trong CLI. `controls:1045–1068,1118–1195,1288–1319` có bẫy từng trường độc lập, probe FAIL hợp lệ và ca 0 mẫu. Khiếm khuyết tổng hợp trên danh sách bị cắt được ghi riêng ở NR15. |
| NR7 | **Đã đóng** | `observer:905–915,939–943,352–367` tăng bộ đếm khi HWND foreground khác 0 nhưng PID đọc lỗi, rồi trả incomplete. `controls:480–506,540–656` bắt lỗi nếu tầng xuất bỏ lý do hoặc vẫn báo thành công. Fixture foreground đi qua self-test nên có thể vẫn xanh nếu bỏ riêng lệnh tăng bộ đếm trong C# live. |
| NR8 | **Đã đóng** | `observer:917–937,1039–1071` dùng quan hệ z-order trực tiếp với cap, phát hiện vòng lặp và xử lý lỗi handle. `controls:466–477,660–738` bắt sai nhãn nguồn, thứ tự trong fixture và việc tính cửa sổ cloaked vào tập hiện. Smoke desktop thực xác nhận đường gọi hiện tại trả dữ liệu, còn thứ tự nhiều cửa sổ có đối chứng chưa đo. |
| NR9 | **Còn mở · P2** | `controls:898–905,1418–1423,480–506,508–537` vẫn để lọt các hồi quy cục bộ, gồm bỏ riêng cutoff, bỏ tăng lỗi foreground trong C# live hoặc bỏ nối kiểm ổn định vào capture trong khi comparator còn đúng. Tách fixture cutoff bằng cha hợp lệ sinh trước con và thêm ca kiểm đường truyền từ capture đến receipt. RED do thiếu helper hoặc thiếu type chỉ xác nhận bất tương thích phiên bản. |
| NR10 | **Còn mở · P2** | `handoff:9–24,48–60,77–82` đã mô tả nguồn z-order, CIM không atomic, thời gian quan sát và phạm vi offline. Dòng mô tả “5 thất bại đều tái hiện đúng lỗi vòng 2” quá rộng vì ít nhất hai ca dừng ở thiếu type/helper. Phần runspace nên nói rõ timeout của lượt chờ và hủy best-effort, cùng phạm vi xác minh process gốc ở NR3. Đây là đối chiếu tài liệu, không có control thực thi riêng. |
| NR11 | **Đã đóng** | `runner:189–225,262–300,323–370` kiểm timestamp ở cạnh launcher và Firefox con. `controls:907–933,946–972` nhạy với launcher PID tái dùng cách xa thời điểm cũ, cạnh đảo thời gian và root muộn. Dung sai 50 ms, ảnh chụp không atomic và quan sát theo lượt poll là giới hạn nhận diện local. |
| NR12 | **Đã đóng** | `runner:1464–1482,1514–1550,1599–1600` kiểm lại CLI sau CIM và trước observer, loại mẫu hoàn tất tại hoặc sau thời điểm CLI thoát. Case J/K (`controls:1442–1495`) kiểm lần lượt CLI thoát trong snapshot và trong observer. Bỏ guard sau CIM có thể vẫn xanh nếu guard trước observer còn hiệu lực. Bỏ phân loại mẫu biên làm Case K sai verdict. Mẫu chỉ có độ phân giải theo khoảng chạy CLI. |
| NR13 | **Đã đóng** | `runner:445–464,856–871` từ chối ký tự mở rộng ở cả đường dẫn output và cửa gọi CMD. `controls:1079–1086` kiểm argv qua batch thật với dấu bằng và nháy đơn, đồng thời yêu cầu từ chối tham số chứa `%TEMP%`. |
| NR14 | **Đã đóng** | `observer:836–868,1058–1112` so sánh từng tọa độ và HWND theo thứ tự ở hai lượt. `controls:508–537` gọi comparator C# với đúng cặp lệch 1 px từng va chạm XOR. Control bắt sai comparator nhưng chưa bắt việc ngắt nối comparator khỏi capture. Hai lượt vẫn chỉ xác minh các trường đã so. |

## NR15 · P1 — Rollup có thể báo không có occlusion khi danh sách HWND đã bị cắt

`observer:331–360` ưu tiên HWND foreground, sau đó cắt danh sách theo `MaxWindows` và vẫn có thể trả `data_complete=true`. `runner:1031–1039,1052–1060,1689–1702` bỏ qua `windows_truncated`, quét riêng các HWND được xuất và chấp nhận ca là thu thập đầy đủ. `runner:1892–1893` cho phép `-MaxWindows 1`.

Tình huống cụ thể là Firefox có hai cửa sổ, một cửa sổ foreground không bị che và một cửa sổ phía sau bị cửa sổ ứng dụng khác che. Với `-MaxWindows 1`, cửa sổ foreground được giữ. Rollup có thể ghi `any_occluder_during_probe=false` dù cửa sổ Firefox còn lại có occluder. Cờ này xuất thẳng ra tóm tắt ca để đối chiếu PASS/FAIL (`runner:1775–1779`). Cùng đường dữ liệu ảnh hưởng cờ cloaked và iconic. Smoke của điều phối viên đã đi qua trạng thái cắt danh sách với Explorer, còn tình huống hai cửa sổ Firefox chưa chạy.

Tôi trích `Build-ObserverRollup` bằng AST và gọi với một mẫu giả có hai HWND hiện, một HWND được xuất, `windows_truncated=true`, `data_complete=true` và HWND được xuất không có occluder. Helper trả `incomplete_sample_count=0` và `any_occluder_during_probe=false`. Đây là xác nhận độc lập ở tầng rollup. Control observer kiểm việc cắt output (`controls:212–240`), còn control runner chưa bắt kết luận âm tính từ mẫu bị cắt.

**Cách sửa.** Tính các cờ tổng hợp từ toàn bộ cửa sổ target trước khi cắt danh sách chi tiết. Nếu thiếu tổng hợp toàn bộ, đánh dấu các cờ chịu ảnh hưởng là chưa xác định và loại mẫu khỏi kết luận âm tính. Control cần hai HWND với `MaxWindows=1`, trong đó HWND bị loại là HWND duy nhất có occluder.

## NOT RUN

- Suite PowerShell 7 và Win32 ABI smoke độc lập, mutant toàn suite, đường CIM live không hợp tác.
- Firefox headed và Playwright CLI thật, click/RAF, cleanup browser thật, server loopback, Docker, DB và toàn bộ Phase 2.

**Kết luận — Chưa đạt Phase 1.** Chốt tại vòng được giao. Toàn V2/V2b/BH-07/V8 vẫn chưa nghiệm thu.
