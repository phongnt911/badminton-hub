# BH-07 · Review độc lập R1 harness Firefox headed hai pha · 01/12/2026

**Chưa đạt trong phạm vi harness.** Có 4 P1 và 3 P2. Hai probe độc lập tái hiện nhánh retry gửi POST trước khi phát hiện document đổi và gate thoát muộn vẫn được nhận thành công.

Phạm vi là ba file AGY chưa track tại HEAD `dba790898c827c4df709d9de978cc12f0acd97a9`. Reviewer đối chiếu luồng `prepare_offline → offline → retry_online → completed → finally close` với báo cáo pha 1, harness một pha sau sửa GH13/GH14 và fixture ngày 13/11. [Handoff AGY](firefox_headed_twophase_handoff_20261201.md) · [Runtime pha 1](firefox_lifecycle_p1_runtime_20261201.md) · [Review harness một pha R4](firefox_headed_guarded_review_r4_20261201.md)

## Phát hiện

### TP1 · P1 · Phát hiện document đổi sau khi retry đã gửi POST

`firefox_headed_guarded_twophase.ps1:1659,1682,1735` kiểm cửa sổ trước retry, nhưng chỉ so `document_time_origin` với pha 1 sau khi chạy xong driver. `web_lifecycle_scenario.js:611–612,662–665,686–695,725–727` lấy mốc document của chính pha 2, bấm xác nhận và chờ HTTP 200 trước khi so payload. Khi trang được tải lại trong khoảng giữa hai pha rồi trở về màn tài chính phù hợp, cửa sổ vẫn có thể đạt guard. Retry có thể ghi một completion trước khi harness phát hiện document đổi hoặc driver phát hiện request ID mới. [Harness](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1657) · [Driver retry](../../../scripts/bh07_browser/web_lifecycle_scenario.js#L610)

Probe Node chạy nguyên nhánh retry của template với page và HTTP 200 giả lập. Cùng document gửi một POST và trả `ok:true`. Document mới với cùng request gửi một POST, trả `ok:true`, sau đó validator PowerShell từ chối time origin mới. Document mới với request mới cũng gửi một POST trước khi driver báo lệch request ID. Probe đo thứ tự gọi trên mock.

**Cách sửa.** Truyền time origin đã xác thực của pha 1 vào driver retry và kiểm ngay khi vào driver, rồi kiểm lại trước xác nhận. Giữ đối chiếu cuối pha. Thêm đối chứng document đổi nhưng màn tài chính vẫn hợp lệ, yêu cầu số confirm/POST bằng 0.

### TP2 · P1 · Retry có thể dùng file khác với file vừa được gate tạo

`firefox_headed_guarded_twophase.ps1:1217–1221,1568–1571,1602–1606,631–636` dùng đường dẫn cố định theo label cho cả hai log và retry driver. SHA của prepare log được ghi vào receipt. Harness lấy SHA retry lần đầu từ bất kỳ file hợp lệ nào đang có sau gate rồi so lại với chính SHA đó trước khi chạy. Nếu một thao tác cùng label ghi đè prepare log trước khi Python đọc, gate có thể kiểm request khác. Nếu retry JS bị thay sau khi gate ghi nhưng trước lần lấy SHA đầu tiên, file thay thế vẫn được chạy. Hai đường này có thể chạy retry khi gate chưa xác nhận đúng request của pha 1. Kiểm payload sau POST không ngăn lần ghi đó. Positive control hiện còn cho phase 2 chạy với file retry chỉ trả `ok:true`, vì launcher giả lập cung cấp output độc lập với nội dung file. [Ghi handoff](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1567) · [Nhận retry driver](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1602) · [Fixture sinh retry](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L54) · [Control](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L483)

**Cách sửa.** Giữ quyền sử dụng độc quyền fixture label cho cả lượt hoặc cấp workspace riêng cho gate và driver. Ràng buộc file Python đọc với prepare log của lượt chạy, xác minh retry JS được sinh từ template, session và payload đó trước khi thực thi, rồi giữ bản đã xác minh để chạy. Thêm ca log bị thay trước gate và retry JS bị thay trước lần lấy SHA đầu tiên. Cả hai phải dừng trước retry.

### TP3 · P1 · Gate thoát sau deadline vẫn có thể mở pha 2

`firefox_headed_guarded_twophase.ps1:520,523–534,1595–1600` dựa vào `TimedOut` của `firefox_headed_common.ps1:778–799`. Helper chỉ kiểm thời gian khi `HasExited` còn false. Nếu tiến trình thoát quá hạn nhưng đã thoát khi wrapper tiếp tục sau lần chờ, vòng lặp kết thúc với `TimedOut=false`. Exit 0 và JSON đúng sau deadline vẫn mở retry, hoặc cho verdict PASS ở gate `completed`. Hai pha browser có kiểm `ExitTime` riêng tại `firefox_headed_guarded_twophase.ps1:758–775`. [Helper process](../../../scripts/bh07_browser/firefox_headed_common.ps1#L778) · [Gate](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L516) · [Chuyển pha](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1595)

Probe PowerShell dùng hai helper nguyên bản từ AST và tiến trình giả lập. Với ngân sách 500 ms, đối chứng thoát sau 62 ms và ca thoát sau 855 ms đều trả exit 0, `TimedOut=false`, `CleanupOk=true`. Các số đo tính từ lúc tạo handle giả lập. Ca muộn mô phỏng wrapper tiếp tục sau deadline khi process đã thoát.

**Cách sửa.** Sau vòng chờ, xác minh root đã thoát trong deadline trước khi xét exit code và stdout. Coi thời điểm thoát không xác minh được là lỗi. Thêm control có exit 0 và JSON hợp lệ nhưng `ExitTime` muộn cho cả hai action.

### TP4 · P1 · File handoff riêng có thể ghi xuyên sang artifact khác

`firefox_headed_guarded_twophase.ps1:128–137,1568–1569` cho phép ghi đè leaf hiện hữu nếu nó không phải reparse point. `firefox_headed_common.ps1:488–494` ghi trực tiếp bằng `WriteAllText`. Một hard link NTFS không có cờ `ReparsePoint`, nên nếu prepare log trỏ cùng file với artifact đang được lưu để công bố, request ID thô sẽ xuất hiện ở cả đường dẫn đó. Python còn cập nhật `<label>-ownership.json` bằng request ID thô, và ghi `<label>-offline-db.json` / `<label>-completed-db.json`. Ba leaf này nằm ngoài danh sách kiểm tra của harness. Đây là đường ghi xác định từ source, chưa chạy thử filesystem. [Kiểm leaf](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L128) · [Ghi file](../../../scripts/bh07_browser/firefox_headed_common.ps1#L476) · [File Python đọc và ghi](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L51)

**Cách sửa.** Chỉ ghi vào file riêng thuộc lượt chạy. Với file buộc dùng tên cũ, chặn alias hoặc dùng ghi file mới rồi thay nguyên leaf, đồng thời kiểm mọi đường dẫn Python sẽ đọc và ghi, kể cả ownership receipt. Khi đóng gói, lấy receipt và log chuẩn hóa theo allowlist. Prepare log, retry JS, ownership receipt và output riêng của CLI chứa dữ liệu cần giữ nội bộ.

### TP5 · P2 · JSON gate thiếu mảng `charges` vẫn qua validator

`firefox_headed_guarded_twophase.ps1:425–435` chỉ kiểm mảng nếu key tồn tại. Gate gốc luôn sinh mảng và bắt buộc đúng hai giá trị 100000. Thiếu key trong JSON vẫn qua validator nếu các trường còn lại hợp lệ. Fixture hiện hành luôn in key này khi chạy thành công. [Validator](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L425) · [Hợp đồng fixture](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L15)

**Cách sửa.** Bắt buộc có `charges` trong JSON đầu vào, kiểm đủ hai phần tử. Receipt chuẩn hóa vẫn có thể lược mảng. Thêm control riêng cho key vắng ở cả hai action.

### TP6 · P2 · Controls dùng đường dẫn tạm cố định và xóa đệ quy

`firefox_headed_twophase_controls.ps1:12–13,1359–1360` dùng chung một tên scratch rồi xóa cả thư mục trong `finally`. Hai lần chạy đồng thời có thể xóa workspace của nhau. Ca CLI tại `firefox_headed_twophase_controls.ps1:299–305,392–396` còn tạo và xóa prepare JS theo tên fixture thật khi file chưa có, nên có thể đụng lượt seed khởi chạy song song. [Scratch](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L12) · [Tên fixture thật](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L294) · [Dọn scratch](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L1358)

**Cách sửa.** Cấp scratch riêng mỗi lần chạy và chỉ dọn tài nguyên do lần đó tạo. Chạy các ca CLI cần fixture trong workspace kiểm thử riêng.

### TP7 · P2 · Receipt và handoff mô tả rộng hơn bằng chứng

`firefox_headed_guarded_twophase.ps1:1888` luôn ghi `same_session_for_phases:true`, kể cả khi precondition chặn trước pha 1 hoặc offline gate chặn pha 2. `firefox_headed_twophase_handoff_20261201.md:43` gộp mất foreground, occlusion và schema lỗi thành lý do chặn ở cả hai mode. Code ở `firefox_headed_guarded_twophase.ps1:1664–1678` cho `pref_off` chạy với mẫu đầy đủ dù bị che hoặc mất foreground. [Receipt](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1887) · [Precondition pha 2](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1657) · [Handoff](firefox_headed_twophase_handoff_20261201.md#L43)

**Cách sửa.** Mô tả rõ điều kiện theo mode. Để trạng thái cùng session là chưa đo khi chưa chạy cả hai pha, hoặc đặt tên field thể hiện đây là cấu hình dự kiến.

## Kiểm chứng và NOT RUN

- Reviewer trích helper từ AST và phát lại probe trong bộ nhớ bằng Windows PowerShell 5.1 và Node. Tám script PowerShell có 0 lỗi AST. Probe handoff in tên khóa và số dòng. Hai log mô phỏng đều là một dòng JSON bắt đầu bằng `{`. Prepare có `ok`, `FIRST_COMPLETE_PAYLOAD` với đúng `p_session_id`, `p_expected_version`, `p_request_id`, và `document_time_origin`. Retry có `ok`, `document_time_origin`, `full_payload_same`, `request_id_same`, `rpc_status`. Đối chiếu nguồn xác nhận Python đọc UTF-8 có hoặc không BOM, hoặc UTF-16 có BOM, chọn duy nhất dòng bắt đầu bằng `{` với `ok is True`, rồi kiểm payload và quan hệ giữa hai mốc document. Probe không in giá trị payload. [Đọc prepare](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L54) · [Đọc retry](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L85)
- Log điều phối viên `.build/agy-logs/*-controls-tp1.log` ghi twophase 9/9, guarded 23/23 và native 16/16, mỗi bộ 0 fail và exit 0 theo điều phối viên. Reviewer tự đếm dòng PASS và đối chiếu 18/18 mục SHA-256 cho 10 file phân biệt với working tree.
- **NOT RUN bởi reviewer** gồm ba suite đầy đủ và replay mutant trên PowerShell 7. Cả ba lần gọi `pwsh -NoProfile -File` bị từ chối khởi chạy với `Access is denied`.
- **NOT RUN trong lượt review** gồm Firefox headed hai pha ở cả hai mode, Playwright CLI/daemon thật, observer Win32 và xác minh đóng Firefox thật, `python -I lifecycle_fixture.py` với Docker/DB, exact-request/actor 0→1 trên DB, các ca filesystem và đồng thời ở TP2/TP4/TP6, Flutter analyze/test và runner DB tổng.

**Kết luận R1: Chưa đạt.** Còn TP1–TP4 (P1) và TP5–TP7 (P2). Kết quả runtime hai pha giữ **NOT RUN**. Toàn V2/V2b/BH-07/V8 vẫn chưa nghiệm thu.
