# BH-07 · Review độc lập Firefox headed guarded sau sửa vòng 2/3

**Chưa đạt.** GH3 còn mở vì wrapper có thể đọc đoạn mã do Playwright CLI in lại như kết quả thật. GH7 đã đóng lỗi mảng một phần tử. Phát hiện mới gồm GH10 (P1), GH11 và GH12 (P2).

Review ngày 01/12/2026 trên HEAD `4910fb0e35d12f6b6eb684f5a050638a341aa059` và delta working tree được giao. Phạm vi gồm `firefox_headed_{common,guarded_run,guarded_controls}.ps1`, `firefox_native_{repro,controls}.ps1` và handoff. Các liên kết `runner`, `controls` và `common` trỏ tới script tương ứng trong `scripts/bh07_browser/`. [Review R2](firefox_headed_guarded_review_r2_20261201.md) · [Handoff AGY](firefox_headed_guarded_handoff_20261130.md) · [Quy trình reviewer](../../ai/REVIEWER.md)

## Trạng thái GH1–GH9

| Mã | Trạng thái | Bằng chứng |
|---|---|---|
| GH1 · P1 | **Đã đóng, không hồi quy** | Chạm trần sau một mẫu sạch trả `ERROR/DURING_RUN_SAMPLES_CAPPED`. `pref_off` thiếu mẫu during-run trả `ERROR/MISSING_DURING_RUN_SAMPLES`. Cả hai mutant trả `PASS`. [runner:1390](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1390) |
| GH2 · P1 | **Đã đóng, không hồi quy** | `precondition` với một mẫu during-run sạch và một mẫu ranh giới bị che, chưa xác minh thời điểm capture, trả `RUN_INVALID_OCCLUDED`, exit 4. Bỏ gate ranh giới cho `PASS`. [runner:1087](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1087) · [runner:1323](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1323) |
| GH3 · P1 | **Còn mở** | Các ca R2 về status, scalar, object thiếu trường, thiếu header và mảng một phần tử đã chặn. Ca GH10 vẫn báo `PASS` khi CLI chưa có section kết quả thật. [runner:394](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L394) · [runner:632](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L632) |
| GH4 · P1 | **Đã đóng** | Cả bốn điểm gọi ghi driver log qua helper chuẩn hóa. Ca success, nonzero exit, timeout, abort do lỗi collection và abort trong `finally` đều giữ canary ngoài nội dung log, receipt và JSON xuất từ receipt. SHA khớp bytes UTF-8 của nội dung ghi giả lập ở 5/5 ca. Log điều phối kiểm thêm file thật trên đĩa. Bỏ allowlist của kết quả hoặc ghi `$rawStr` làm canary xuất hiện đúng tại bề mặt tương ứng. GH12 ghi nhận phạm vi log khác. [runner:549](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L549) · [runner:1143](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1143) · [runner:1169](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1169) · [runner:1189](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1189) · [runner:1255](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1255) · [runner:1596](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1596) · [controls:1262](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1262) |
| GH5 · P2 | **Đã đóng** | `after_open` không ổn định ở `pref_off` trả `ERROR/OBSERVER_SCHEMA_INVALID`, `driver_attempted=false` và có gọi `close`. Bỏ gate thì driver đã chạy trước khi lỗi được phát hiện. Mẫu `after_open` hợp lệ nhưng bị che vẫn cho `pref_off` chạy. Mẫu during-run không ổn định trả `ERROR`. [runner:965](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L965) · [runner:1317](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1317) · [controls:1749](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1749) |
| GH6 · P2 | **Đã đóng, không hồi quy** | Receipt deviation giữ `approval_source` và `rationale_reference`, không có `approved_reference`. Mutant khôi phục khóa cũ bị phát hiện. Nguồn phê duyệt trong phiên là thông tin handoff ghi nhận. [runner:213](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L213) · [handoff:5](firefox_headed_guarded_handoff_20261130.md#L5) |
| GH7 · P1 | **Đã đóng** | Với CLI exit 0 và mẫu sạch, `[ {"ok":true} ]` cho `json_array`, `DRIVER_RESULT_NON_OBJECT`, verdict `FAIL`, exit 2. Object `{"ok":true}` cho `PASS`, exit 0. Bỏ `-NoEnumerate` làm mảng thành `json_object` và báo `PASS`. [runner:439](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L439) · [controls:1692](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1692) |
| GH8 · P1 | **Đã đóng** | Sau khi có mẫu during-run sạch, ca tiêm CLI exit 0 sau deadline trả `ERROR/RUN_CODE_TIMEOUT`. CLI thoát trước deadline vẫn `PASS` dù observer trả mẫu ranh giới sau deadline. Bỏ so sánh `ExitTime` làm ca muộn báo `PASS`. [runner:1108](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1108) · [controls:1832](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1832) |
| GH9 · P1 | **Đã đóng** | `pref_off` với một mẫu during-run sạch và một mẫu ranh giới timeout hoặc thiếu `enum_capped` trả `ERROR/BOUNDARY_OBSERVER_DATA_INCOMPLETE`, exit 1. Mẫu ranh giới hợp lệ bị che vẫn cho `PASS`. Bỏ validator mẫu ranh giới làm ca timeout báo `PASS`. [runner:1323](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1323) · [controls:1918](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1918) |

## Phát hiện mới

### GH10 · P1 · Heading trong mã driver in lại làm sai verdict

`run-code` dùng output văn bản. Parser đếm `^### Result` và tìm `^### Error` trên toàn bộ output, kể cả bên trong khối mã của `### Ran Playwright code`. Playwright CLI `0.1.22` cài trên máy đọc driver rồi đưa nguyên văn vào `addCode`, giữ nguyên các dòng của chuỗi mã khi render và bọc chúng trong khối `js`. CLI chỉ tạo section kết quả thật khi `JSON.stringify` trả chuỗi. Một comment nhiều dòng ghi ví dụ output có thể chứa lần lượt `### Result`, `{"ok":true}` và `### Notes` ở đầu dòng. [runner:755](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L755) · [runner:394](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L394) · [runner:420](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L420)

Reviewer chạy trong bộ nhớ các đoạn lấy từ `playwright-core/lib/coreBundle.js` của gói cài local, gồm handler `run-code` (dòng 69204, 69220–69225), `renderCode` (65393–65407) và nhánh serialize Markdown (67307–67324). Dùng `page` giả lập để dựng hai output, rồi tiêm từng output vào wrapper với CLI exit 0 và một mẫu during-run sạch. Không mở browser hay chạy CLI daemon.

| Kết quả thật của driver | Verdict quan sát | Verdict theo hợp đồng |
|---|---|---|
| Không `return`, `### Result` chỉ nằm trong comment in lại | `PASS`, exit 0, `json_object` | `FAIL` vì thiếu section kết quả |
| `return { ok: true }`, giữ nguyên comment | `FAIL`, exit 2, `DRIVER_RESULT_AMBIGUOUS` | `PASS` vì có đúng một section kết quả |

**Cách sửa.** Chỉ đọc kết quả từ envelope có cấu trúc của phiên bản CLI được kiểm, hoặc parse các heading thực sự ở cấp section và bỏ qua nội dung trong khối mã. Thêm cả hai ca trên qua wrapper, dùng output mang định dạng CLI thực tế. Khi đổi định dạng, giữ ca một phần tử là mảng, ca CLI nonzero và ca có lỗi CLI thật.

### GH11 · P2 · Handoff ghi sai SHA-256 và số mutant

Hai vị trí trong handoff ghi SHA của `firefox_headed_guarded_controls.ps1` thiếu ký tự `8` trong đoạn `97d82a`. SHA-256 đúng là `a60534e1751cc4c68d02866097d82a884d4a2603c9d4ca9924a2ea64e1e1a04c`, khớp working tree và log điều phối. Handoff đếm 11 mutant vòng trước, trong khi bảng R2 và control hiện hành có 12 phép thay riêng theo tổng `2 + 1 + 4 + 1 + 3 + 1`. Cần sửa hai vị trí hash và số đếm trong handoff, đồng thời giữ nguyên log gốc. [handoff:16](firefox_headed_guarded_handoff_20261130.md#L16) · [handoff:121](firefox_headed_guarded_handoff_20261130.md#L121) · [controls:1524](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1524)

### GH12 · P2 · Phạm vi chuẩn hóa chưa bao gồm các log cục bộ khác

Wrapper ghi nguyên văn output `open` và `close` ra hai log. Khi tiêm canary vào hai lệnh này, cả hai nội dung file đích giả lập giữ canary, trong khi driver log và receipt sạch. Ngoài ra, mã CLI `0.1.22` chuyển console/page error ở mức được cấu hình vào logger riêng và ghi ra thư mục output CLI, mặc định `.playwright-cli` trong workspace có quyền ghi. Đường này nằm ngoài helper chuẩn hóa `run-code` của wrapper. Đối chiếu source và phép tiêm chỉ xác nhận đường lưu cục bộ. Chưa có bằng chứng hai loại log này mang dữ liệu riêng tư ra ngoài máy hoặc đi vào artifact công bố. Cần ghi rõ bề mặt log local trong handoff và giới hạn tập file được đưa vào gói bằng chứng. [runner:909](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L909) · [runner:1286](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1286) · [gitignore:51](../../../.gitignore#L51) · [handoff:51](firefox_headed_guarded_handoff_20261130.md#L51)

## Phát lại mutant trong bảng cuối R2

Reviewer trích hàm theo AST và chạy từng bản gốc, mutant trên Windows PowerShell 5.1. Dùng bộ giải mã tương thích để mô phỏng `-AsHashtable` và quy tắc mở mảng trên pipeline của PowerShell 7. Case wrapper tiêm process, thời điểm thoát, snapshot và observer. I/O file giả lập trong bộ nhớ, giữ phép tính SHA trên bytes UTF-8. Các mutant chỉ thay điều kiện được nêu trong từng ca. [Bảng R2](firefox_headed_guarded_review_r2_20261201.md) · [controls:1524](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1524) · [controls:2016](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L2016)

| Mã | Điều kiện bỏ hoặc thay | Bản gốc → mutant |
|---|---|---|
| GH1 (2) | Bỏ cap, hoặc miễn số mẫu cho `pref_off` | Cả hai `ERROR → PASS`. |
| GH2 (1) | Bỏ gate mẫu ranh giới chưa xác minh thời điểm | `RUN_INVALID_OCCLUDED → PASS`. |
| GH3 (4) | Bỏ lần lượt gate status, object không phân loại, non-object và header/parse | Hai ca đầu `driver_ok=false → true`. Scalar `"FAIL"` giữ `false`, mã `DRIVER_REPORTED_FAIL → DRIVER_RESULT_UNCLASSIFIED`. Thiếu header giữ `false`, mã `DRIVER_RESULT_MISSING_OR_INVALID → DRIVER_RESULT_NON_OBJECT`. |
| GH4 (1) | Trả object driver thô trong `driver_result` nhánh `PASS` | Canary vắng → có trong kết quả serialize. |
| GH5 (3) | Bỏ riêng validator `after_open` hoặc kiểm `snapshot_stable` trong hàm precondition, rồi bỏ validator during-run ở ca riêng | Hai kiểm tra cấp hàm `passed=false → true`. Ca during-run `ERROR → PASS`. |
| GH6 (1) | Thay `approval_source` bằng `approved_reference` | Khóa đúng → khóa cũ xuất hiện, khóa mới vắng. |

Năm mutant bổ sung của vòng sửa 2 cũng tái hiện kỳ vọng khi phát lại độc lập. Bỏ `-NoEnumerate` làm mảng báo `PASS` (GH7). Ghi raw thay cho JSON chuẩn hóa làm canary vào nội dung driver log (GH4). Bỏ gate `after_open` làm `pref_off` chạy driver trước khi báo `ERROR` (GH5). Bỏ lần lượt so sánh deadline hoặc validator ranh giới làm hai ca tương ứng báo `PASS` (GH8, GH9). [controls:2040](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L2040)

## Bằng chứng và NOT RUN

- Reviewer kiểm AST 6 script PowerShell, 0 lỗi, và `git diff --check HEAD` exit 0 cho delta tracked. Đối chiếu độc lập 10/10 mục SHA-256 trong hai log điều phối với 7 script phân biệt. Log `.build/agy-logs/guarded-controls-r2.log` ghi 20/20 PASS và `.build/agy-logs/native-controls-r2h.log` ghi 16/16 PASS, cả hai exit 0 theo điều phối viên. Handoff khớp 6/7 hash vì lỗi GH11.
- **NOT RUN bởi reviewer** trên PowerShell 7 gồm hai suite đầy đủ, replay mutant nguyên suite, observer Win32 thật, ghi driver log thật và thử junction/reparse point. Khởi chạy `pwsh` bị `Access is denied`. Đối chứng trong bộ nhớ không thay cho các lần chạy này.
- **NOT RUN** gồm Firefox headed, Playwright CLI/daemon chạy thật, xác minh preference trong Firefox, lifecycle/offline/retry, đóng browser và kiểm mọi descendant, Flutter analyze/test, Docker, runner DB, staging và pilot.

**Chưa đạt vòng sửa 2/3 của guarded harness.** GH10 còn tạo được cả `PASS` sai và `FAIL` sai. V2, V2b, BH-07 và V8 vẫn chưa nghiệm thu.
