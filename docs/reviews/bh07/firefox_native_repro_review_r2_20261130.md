# Review độc lập R2 — Firefox native-window repro

**Chưa đạt Phase 1 sau vòng sửa 1/3.** Runner vẫn có thể gán nhầm cây Firefox, tính mẫu ngoài thời gian probe và kẹt trong truy vấn CIM. Observer vẫn suy ra z-order từ thứ tự callback. Nguyên nhân stall ngày 17/11 giữ **UNKNOWN**.

## Phạm vi và bằng chứng

- HEAD khớp `a0c933391c13e36d047a3c9a3d7b170d96190f04`, không có delta tracked so với base. Review ba script untracked và handoff theo [R1](firefox_native_repro_review_r1_20261130.md) và [kế hoạch Phase 1](../../superpowers/plans/2026-11-30-bh07-firefox-native-window-repro.md).
- Điều phối viên chạy `pwsh -NoProfile -File scripts/bh07_browser/firefox_native_controls.ps1` trên máy thật, exit 0, **12/12 PASS**. Tôi đọc `.build/agy-logs/controls-after-r1.log` và tự tính SHA-256 từ bytes hiện tại. Cả bốn mục observer, runner, controls và probe đều khớp log. Lượt chạy độc lập của tôi dừng khi Windows từ chối khởi chạy `pwsh.exe` với `Access is denied`.
- Tôi trích hàm bằng PowerShell AST và thử dữ liệu giả trong bộ nhớ. Bảng dưới ghi kết quả dự đoán của mutant dựa trên fixture và assertion hiện tại, trừ các phép thử được ghi rõ là đã thực hiện. RED trước sửa trong handoff có ca thiếu helper và ca lệch enum, nên không chứng minh từng guard riêng lẻ nhạy với hồi quy.

## NR1–NR10

Các tên script trong bảng nằm dưới `scripts/bh07_browser/`. `runner` là `firefox_native_repro.ps1`, `observer` là `firefox_native_window_observer.ps1` và `controls` là `firefox_native_controls.ps1`.

| Mã | Kết luận | Bằng chứng và độ nhạy của control |
|---|---|---|
| NR1 | **Còn mở · P1** | `runner:141–162,183–215,298–341,1146–1205` đã siết cache/thời gian và từ chối hai root cùng snapshot. Ownership launcher vẫn dùng PID số và chấp nhận một quan hệ cha bất khả thi theo thời gian. Vòng poll dừng ở root đầu tiên và những lần update sau chỉ tìm descendants, nên root thứ hai sinh muộn không được xét. `controls:789–851` sẽ đỏ nếu nhận luôn root ngoài hoặc bỏ nhánh ambiguity. Fixture gắn launcher hợp lệ và đưa hai root vào cùng snapshot, nên bỏ riêng cutoff có thể vẫn xanh vì ứng viên cũ đã bị lọc bằng điều kiện khác. Xem NR11. |
| NR2 | **Đã đóng** | `runner:955,983–984,1143–1167,1347–1367` cấp tên theo invocation và bật cleanup sau snapshot, trước open. Bỏ ID làm kiểm hai dry run đỏ. Bỏ close thật làm assertion AST đỏ, còn bỏ close trong đường launcher giả làm ca mở dở đỏ. Bật cleanup trước snapshot làm case B đỏ. `controls:907–910,1047–1088,1273–1287`. |
| NR3 | **Còn mở · P1** | `runner:714–788,1143–1158,1182–1188,1248–1260,1319–1325`. Child CLI/observer có timeout và lỗi close được ghi. Truy vấn CIM vẫn chạy đồng bộ trong và ngoài vòng chờ, kể cả trước khi deadline open được lập. `WaitForExit` chỉ xác nhận process gốc đã thoát sau `Kill(true)`. `controls:1090–1129,1249–1257` đỏ nếu bỏ timeout child run-code hoặc observer. Hai ca dùng snapshot giả hoặc gọi riêng observer, nên vẫn xanh nếu truy vấn CIM thật bị treo. |
| NR4 | **Đã đóng** | `runner:344–379,924–947,989–1002,1088–1097` cố định đường vào live, kiểm schema software, ghi bản config riêng và so hash trước open. `controls:751–785,866–870` đỏ nếu nhận tham số thay thế hoặc cho phép thêm args/prefs. Dry-run kiểm config riêng, còn mutant chỉ bỏ so hash ngay trước open có thể vẫn xanh vì fixture ghi file nguyên vẹn. Kết luận áp dụng cho checkout Phase 2 sạch theo kế hoạch. |
| NR5 | **Còn mở · P2** | `runner:380–468,471–535,663–698,1000–1002` đã chặn junction, dùng thư mục riêng, JSON-encode screenshot và cố định cwd. Đường dẫn hợp lệ chứa `%TEMP%` vẫn bị `cmd.exe` mở rộng trước khi npx nhận tham số. Bỏ kiểm junction, JSON encode hoặc cwd sẽ làm các assertion tương ứng đỏ. `controls:875–905,1201–1222` kiểm dấu nháy đơn và argv/cwd giả, nên lỗi qua shell vẫn xanh. Xem NR13. |
| NR6 | **Còn mở · P1** | `runner:565–627,1231–1264,1304–1315,1381–1398,1480–1503` sửa kiểu dữ liệu và verdict/exit. Mẫu được tính là `during_probe` dù CLI có thể đã thoát trong lúc lấy CIM hoặc khởi động observer. `controls:912–932,1015–1044,1131–1161,1215–1247` đỏ khi đảo exit FAIL, bỏ gate 0 mẫu hoặc cả gate kiểu của fixture. Bỏ riêng từng kiểm tra kiểu có thể vẫn xanh vì fixture trộn chuỗi bool và chuỗi số. Xem NR12. |
| NR7 | **Còn mở · P1** | `observer:350–375,855–905,939–975` đã đưa lỗi PID/DWM/rect trong callback và enum cap tới trạng thái incomplete. Lỗi đọc PID của foreground ở lối đọc riêng có thể thành `foreground_in_target_tree=false` với HWND foreground vẫn khác null và snapshot hợp lệ. `controls:480–597` sẽ đỏ nếu bỏ reason tương ứng ở lớp kết quả hoặc cho enum cap qua, nhưng vẫn có thể xanh khi bỏ tăng bộ đếm tại callback C# vì fixture tiêm trạng thái đã tổng hợp. |
| NR8 | **Còn mở · P2** | `observer:835–850,865–898,971–1017` tách visibility, geometry và trạng thái desktop. Cả hai lượt vẫn lấy index từ `EnumWindows`; cùng một thứ tự callback qua hai lượt chưa xác minh quan hệ z-order. `controls:600–679` đỏ nếu dùng thứ tự mảng thay index giả hoặc đưa target cloaked vào shown. Bỏ kiểm ổn định trong Win32 vẫn có thể xanh vì fixture cấp sẵn `snapshot_stable=false`. Xem NR14. |
| NR9 | **Còn mở · P2** | `controls:466–477,480–679,789–851,1250–1287` đã dùng enum chính xác, gọi cleanup giả có kiểm hành vi, và kiểm AST cho close thật. Các mutant live ở NR1/3/5/7/8 vẫn lọt qua fixture hiện tại. Smoke PID sentinel vẫn chỉ là smoke ABI theo tên mới. |
| NR10 | **Còn mở · P2** | `firefox_native_repro_handoff_20261130.md:9–21,33–41,52–82` sửa mô tả về PID ngoài target, ABI smoke, provenance và NOT RUN. Cụm “z-order đã xác minh” và “kiểm lại ... trước mỗi mẫu” vượt bằng chứng của hai lượt callback và của vòng lấy mẫu. Cần ghi rõ giới hạn deadline CIM, xác minh process gốc và thời điểm lấy mẫu. Handoff là tài liệu nên không có mutant thực thi riêng. |

## Phát hiện trong delta sửa

### NR11 · P1 — Quan hệ cha dựa vào PID đã tái sử dụng có thể gán sai Firefox

`firefox_native_repro.ps1:183–215,241–249,315–331,1146–1156,1183–1196`. Trong bộ nhớ, tôi đưa Firefox PID 300 tạo ở T+1, ghi parent PID 500, và launcher hiện tại PID 500 tạo ở T+2. Helper vẫn tạo `pid_created_map` có khóa 300 khi 500 có trong tập launcher. Cha hiện tại sinh sau con, nên đây là một liên kết sai có thể phát sinh khi cha cũ đã thoát. Cơ chế mở rộng cây cũng chấp nhận số PID cha mà chưa kiểm mốc sinh theo cạnh. Việc này có thể gán HWND của phiên ngoài vào receipt.

**Cách sửa.** Giữ nhận diện launcher và các mắt xích gồm PID kèm thời điểm sinh. Từ chối cạnh có cha hiện tại sinh sau con và từ chối candidate nếu không còn bằng chứng liên kết đáng tin. Thử cạnh đảo thời gian và root cạnh tranh đến sau lần poll đầu. Với cây chạm trần, ghi rõ phần thu thập thiếu nếu vẫn dùng kết quả để đối chiếu cửa sổ.

### NR12 · P1 — Mẫu lấy sau khi CLI thoát vẫn đủ để báo thu thập thành công

`firefox_native_repro.ps1:1231–1264,1312–1313,1381–1398`. CLI còn sống lúc dòng 1239, nhưng có thể hoàn tất trước khi CIM trả về. Observer chạy sau đó vẫn được ghi thành `during_probe`, kể cả khi đây là mẫu duy nhất. Ca có thể PASS với số liệu native hoàn toàn ngoài khoảng probe. Ngân sách observer còn tính từ trước CIM, nên cũng có thể kéo sang sau deadline. Case E chỉ kiểm tình huống CLI hoàn tất trước lần lấy mẫu đầu, không kiểm hoàn tất giữa snapshot và observer.

**Cách sửa.** Kiểm lại thời gian còn lại và trạng thái CLI sau snapshot, trước gọi observer và sau khi lấy mẫu. Chỉ tính mẫu có khoảng quan sát được xác nhận nằm trong khoảng chạy hoặc ghi rõ mẫu giao biên và loại khỏi gate. Tiêm fixture làm child hoàn tất trong bước snapshot hoặc observer. Đặt giới hạn cho CIM bằng tác vụ có thể hủy hoặc child có handle, tính từ cùng deadline và kiểm cleanup ngay cả khi đường polling lỗi.

### NR13 · P2 — Đường dẫn đã xác thực có thể đổi khi qua CMD

`firefox_native_repro.ps1:380–444,663–698,1000–1002,1088–1097`. OutDir như `.build/qa-%TEMP%/run` là tên thư mục Windows hợp lệ. `cmd.exe /d /s /c` vẫn mở rộng `%TEMP%` trong tham số có dấu nháy kép, nên config/driver CLI nhận khác đường dẫn đã đọc lại và hash. Tình huống thông thường làm lệnh lỗi dù dry run hợp lệ.

**Cách sửa.** Truyền argv trực tiếp đến Node/CLI hoặc chặn rõ ký tự không thể giữ nguyên qua launcher hiện tại ở bước guard. Kiểm argument round-trip bằng launcher giả dạng `.cmd` trên Windows, không cần Firefox.

### NR14 · P2 — Chữ ký nén bỏ sót cả dịch chuyển hình chữ nhật một pixel

`firefox_native_window_observer.ps1:895–898,997–1016`. Tôi tính trực tiếp công thức trong bộ nhớ. Hai rect `(10,20,110,120)` và `(10,21,110,121)` cùng cho chữ ký `683628` vì bit thay đổi của top và bottom triệt tiêu nhau. Khi HWND và chuỗi callback vẫn như cũ, snapshot có thể được đánh dấu ổn định dù overlap đã đổi. Fixture hiện cấp cờ ổn định sẵn.

**Cách sửa.** So từng tọa độ rect, giữ thứ tự HWND và kiểm lỗi khi đọc lượt hai. Dùng truy vấn quan hệ z-order trực tiếp có giới hạn hoặc ghi kết quả hiện tại là thứ tự callback chưa xác minh. Kiểm hai snapshot giả với cùng HWND và cặp rect trên, rồi kiểm cửa sổ thật khi Phase 2 được phép.

## NOT RUN

- Suite PowerShell 7 độc lập, Win32 ABI smoke độc lập và các mutant chạy toàn suite. `pwsh.exe` bị sandbox từ chối khởi chạy.
- Firefox headed/Playwright thật, click/RAF, đo cửa sổ trên desktop tương tác, cleanup phiên thật, web server, Docker, DB và toàn bộ Phase 2.

**Kết luận — Chưa đạt Phase 1.** Toàn V2/V2b/BH-07/V8 vẫn chưa nghiệm thu.
