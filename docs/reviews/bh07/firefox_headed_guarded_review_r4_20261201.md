# BH-07 · Review độc lập Firefox headed guarded sau sửa vòng 3/3

**Chưa đạt phạm vi harness offline.** Hai ca GH10 của R3 đã được sửa. GH13 (P1) tái hiện verdict FAIL sai khi CLI in lại driver hợp lệ có ví dụ Markdown trong comment. GH14 (P2) ghi nhận sai metadata ở nhánh timeout/abort.

Review ngày 01/12/2026 tại HEAD 4910fb0e35d12f6b6eb684f5a050638a341aa059, trên delta working tree gồm ba script firefox_headed_*.ps1, hai script native repro/controls và handoff. Phạm vi kết luận là mã và kiểm thử offline của harness. [Review R3](firefox_headed_guarded_review_r3_20261201.md) · [Handoff](firefox_headed_guarded_handoff_20261130.md) · [Quy trình reviewer](../../ai/REVIEWER.md)

## Trạng thái GH1–GH12

| Mã | Trạng thái | Bằng chứng đối chiếu |
|---|---|---|
| GH1 · P1 | Đã đóng, không thấy hồi quy | Có một mẫu sạch rồi chạm trần trả ERROR/DURING_RUN_SAMPLES_CAPPED. pref_off thiếu mẫu during-run trả ERROR/MISSING_DURING_RUN_SAMPLES. Cả hai exit 1. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1497) |
| GH2 · P1 | Đã đóng, không thấy hồi quy | precondition với một mẫu sạch và mẫu ranh giới chưa xác minh thời điểm capture cho thấy bị che trả RUN_INVALID_OCCLUDED, exit 4. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1430) |
| GH3 · P1 | Còn mở theo GH13 | Hai mẫu output thật lần lượt cho PASS/0 và FAIL/2. Object thiếu trường phân loại, status lạ, error_code khác null, heading lỗi ngoài khối mã và CLI nonzero đều bị từ chối. Một driver trả object hợp lệ vẫn báo FAIL trong ca GH13. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L690) |
| GH4 · P1 | Đã đóng, không thấy hồi quy | Canary vắng trong log driver chuẩn hóa và receipt ở ca success, nonzero, timeout tiến trình, timeout qua runner tiêm, abort do snapshot và abort trong finally. SHA-256 của log và output được kiểm lại trên bytes UTF-8 trong bộ nhớ. [Chuẩn hóa log](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L650) · [Nhánh timeout](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1232) · [Nhánh finally](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1348) |
| GH5 · P2 | Đã đóng, không thấy hồi quy | after_open không ổn định ở pref_off trả ERROR/OBSERVER_SCHEMA_INVALID, chưa chạy driver và có gọi close. Mẫu during-run không ổn định cũng trả ERROR/OBSERVER_SCHEMA_INVALID. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1070) · [Gate schema](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1420) |
| GH6 · P2 | Đã đóng, không thấy hồi quy | Receipt pref_off có approval_source và rationale_reference. Khóa approved_reference vắng. Nguồn phê duyệt triển khai là thông tin handoff ghi nhận từ phiên. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L213) · [Handoff](firefox_headed_guarded_handoff_20261130.md#L5) |
| GH7 · P1 | Đã đóng, không thấy hồi quy | Thay riêng JSON kết quả trong mẫu PASS bằng mảng một object cho json_array, DRIVER_RESULT_NON_OBJECT, FAIL, exit 2. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L539) |
| GH8 · P1 | Đã đóng, không thấy hồi quy | Sau một mẫu during-run sạch, ExitTime vượt deadline trả ERROR/RUN_CODE_TIMEOUT, exit 1. Đối chứng thoát đúng hạn có thêm mẫu ranh giới hợp lệ vẫn PASS. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1213) |
| GH9 · P1 | Đã đóng, không thấy hồi quy | pref_off có mẫu ranh giới thiếu dữ liệu trả ERROR/BOUNDARY_OBSERVER_DATA_INCOMPLETE, exit 1. Mẫu ranh giới hợp lệ nhưng bị che vẫn PASS. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1430) |
| GH10 · P1 | Hai ca R3 đã đóng, còn GH13 | Không return và chỉ có heading giả trong comment cho FAIL/2, missing_result_header. Có return và cùng kiểu comment cho PASS/0. Dấu rào Markdown ngay trong comment vẫn làm hỏng việc nhận diện section. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L404) |
| GH11 · P2 | Đã đóng | Hai vị trí SHA-256 lịch sử của guarded controls R2 khớp log R2. Số mutant GH1–GH6 là 12 theo 2 + 1 + 4 + 1 + 3 + 1. Bảy hash hiện hành trong handoff khớp bytes working tree. [Handoff](firefox_headed_guarded_handoff_20261130.md#L16) · [Đính chính](firefox_headed_guarded_handoff_20261130.md#L134) · [Controls](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1524) |
| GH12 · P2 | Đã đóng trong phạm vi yêu cầu | Canary open/close vắng trong nội dung log và receipt ở ca thành công, open timeout và close nonzero. SHA của output khớp bytes UTF-8 đầu vào. Handoff ghi rõ log riêng của CLI có thể chứa dữ liệu thô và loại .playwright-cli/ khỏi gói công bố. [Open](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1011) · [Close](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1390) · [Quy tắc đóng gói](firefox_headed_guarded_handoff_20261130.md#L52) |

## Phát hiện mới

### GH13 · P1 · Ví dụ Markdown trong driver hợp lệ làm wrapper báo FAIL sai

CLI 0.1.22 đưa nguyên văn mã driver vào section Ran Playwright code và bọc section bằng dấu ba backtick cố định. Nếu comment chứa một ví dụ Markdown có dòng đóng bằng ba backtick, parser đóng nhầm khối mã tại dòng đó. Dấu đóng do CLI sinh ra sau đó bị đọc thành dấu mở mới và parser trả unclosed_code_fence khi hết output. Hợp đồng đầu vào hiện nhận driver JavaScript UTF-8 hợp lệ chứa comment này. [Kiểm đầu vào](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L33) · [Nhận diện rào](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L404) · [Gate EOF](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L514)

Reviewer chạy các đoạn renderCode, addCode, đoạn gọi driver và serialize Markdown lấy từ gói CLI cài local trong bộ nhớ với page giả lập. Driver có block comment chứa một ví dụ JSON giữa hai dòng rào Markdown, rồi trả { ok: true }. Cả ca này và đối chứng bỏ riêng cặp rào đều có section Result thật với cùng JSON. Tiêm output vào wrapper với CLI exit 0, một mẫu during-run sạch và close thành công cho kết quả sau. [Gọi parser](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1288) · [Chọn verdict](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1520)

| Comment driver | Verdict kỳ vọng | Verdict quan sát |
|---|---|---|
| Ví dụ JSON không có rào Markdown | PASS, exit 0 | PASS, exit 0 |
| Cùng ví dụ JSON có rào ba backtick | PASS, exit 0 | FAIL, exit 2, DRIVER_RESULT_MISSING_OR_INVALID, unclosed_code_fence |

**Cách sửa.** Dùng output có cấu trúc của phiên bản CLI được kiểm, chẳng hạn --json sau khi xác nhận schema thực tế của run-code. Chỉ phân loại trường kết quả và cờ lỗi, đồng thời giữ gate CLI exit code. Thêm ca comment có rào Markdown qua wrapper và giữ các đối chứng GH3, GH7, GH10.

### GH14 · P2 · Receipt timeout/abort đếm heading trong mã in lại

New-GuardedAbortedDriverOutcome vẫn đếm heading bằng regex trên toàn output. Khi tiêm output của driver có một Result thật và comment có thêm Result cùng Error, receipt timeout ghi result_header_count=2 và has_error_header=true. Với output abort chỉ có các heading trong comment, receipt vẫn ghi result_header_count=1 và has_error_header=true. Cả hai verdict vẫn trả ERROR đúng nguyên nhân timeout hoặc lỗi snapshot. Sai lệch nằm ở metadata dùng để đọc bằng chứng. [Helper](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L631) · [Nhánh timeout/abort](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1232)

**Cách sửa.** Để metadata heading ở trạng thái chưa đánh giá khi output bị cắt do timeout/abort, hoặc chỉ điền từ envelope đã xác thực. Giữ nguyên verdict ERROR do timeout/abort và thêm ca có heading trong mã in lại.

## Bằng chứng và NOT RUN

- **Reviewer độc lập.** Đọc nguyên hai mẫu .build/agy-samples/runcode-pass-sample.log và runcode-fail-sample.log, gồm Result, Ran Playwright code, Page và Events. Phát lại các ca qua hàm trích từ AST trên Windows PowerShell 5.1, với bộ giải mã tương thích cho -AsHashtable/-NoEnumerate, process/snapshot/observer giả lập và I/O log trong bộ nhớ. Đoạn render CLI 0.1.22 dùng phần source cài local tại coreBundle.js:65393, :67307 và :69204. AST sáu script PowerShell có 0 lỗi. git diff --check HEAD cho delta tracked có exit 0.
- **Điều phối viên.** .build/agy-logs/guarded-controls-r3.log ghi 23/23 PASS và .build/agy-logs/native-controls-r3h.log ghi 16/16 PASS, cả hai exit 0 theo điều phối viên. Reviewer đối chiếu 10/10 mục SHA-256 trong hai log với 7 file phân biệt trong working tree.
- **NOT RUN bởi reviewer.** Hai suite đầy đủ và replay mutant nguyên suite trên PowerShell 7 vì khởi chạy pwsh bị Access is denied. Observer Win32 thật, ghi log thật qua wrapper, junction/reparse point và xác minh đầy đủ Firefox/CLI descendants cũng chưa chạy trong lượt này.
- **NOT RUN trong review offline.** Firefox headed và CLI/daemon thật, hiệu lực preference trong Firefox, lifecycle/offline/retry, Flutter analyze/test, Docker, runner DB, staging và pilot.

**Chưa đạt sau vòng sửa 3/3.** GH13 còn làm sai verdict của harness offline. V2, V2b, BH-07 và V8 vẫn chưa nghiệm thu.

## Codex tự sửa GH13/GH14

Codex trực tiếp sửa sau ba vòng AGY theo ủy quyền của chủ dự án. **Đây là Codex tự sửa và tự kiểm, KHÔNG phải review độc lập.**

- **GH13 (P1).** Runner yêu cầu dòng đầu chính xác là `### Result` và đọc đúng một giá trị JSON theo cú pháp chuẩn tới heading đầu tiên hoặc EOF. Heading ngay tại ranh giới là `### Result` lặp hoặc `### Error` vẫn làm kết quả bị từ chối. Toàn bộ nội dung sau ranh giới bị bỏ qua. Controls bổ sung ca qua wrapper cho kết quả hợp lệ kèm comment có rào Markdown và heading giả, cùng ca JSON bị cắt dù phía sau có heading giả. Các đối chứng còn lại bao gồm JSON nhiều dòng, hai giá trị JSON, khóa trùng, JSON sai cú pháp và CLI exit khác 0. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L380) · [Controls](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L2179)
- **GH14 (P2).** Receipt và log chuẩn hóa ghi `result_kind=not_evaluated`, hai cờ heading bằng `false` và số heading bằng `0` khi timeout/abort, với verdict `ERROR` và nguyên nhân tương ứng. Controls kiểm tra hash để xác nhận output thu được thực sự có các heading thử nghiệm. [Runner](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L495) · [Controls](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L1262)

Trước khi sửa, kiểm tra hàm trích từ AST tái hiện ca GH13 trả FAIL sai và GH14 đếm heading 2/1 ở timeout/abort. Sau sửa, AST hai script có 0 lỗi. Windows PowerShell 5.1 với bộ giải mã tương thích đã chạy qua các assertion đơn vị GH10/GH13, phân loại đúng hai mẫu AGY PASS/FAIL và kiểm tra hai trạng thái của helper GH14. Sandbox chặn khởi chạy `pwsh`, nên bộ controls PowerShell 7 chờ điều phối viên chạy. Firefox runtime chưa chạy. V2, V2b, BH-07 và V8 vẫn chưa nghiệm thu. [Handoff](firefox_headed_guarded_handoff_20261130.md#codex-tự-sửa-gh13gh14)
