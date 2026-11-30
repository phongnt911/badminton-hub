# BH-07 · Review độc lập vòng 1 của Firefox headed guarded runner

**Chưa đạt.** Phạm vi là delta working tree của AGY trên `53c2799` (HEAD). Review theo [vai trò reviewer](../../ai/REVIEWER.md), đối chiếu [review native R4](firefox_native_repro_review_r4_20261130.md) và [thí nghiệm occlusion](firefox_occlusion_runtime_20261130.md).

## Phát hiện

### GH1 · P1 — Chạm trần lấy mẫu vẫn có thể báo PASS

Vị trí [guarded runner:692](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L692), [guarded runner:720](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L720), [guarded runner:890](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L890).

Chạy `precondition -MaxSamples 1` với driver đủ dài. Sau mẫu đầu sạch, runner tiếp tục đợi driver nhưng ngừng gọi observer và chỉ đặt `duringCapped=true`. Nếu Firefox bị che trong phần còn lại và driver trả thành công, gate vẫn chấp nhận một mẫu sạch và ghi `PASS`. Dùng cờ chạm trần để chặn PASS khi đã bỏ qua một lượt lấy mẫu trong lúc driver còn sống. Thêm control với một mẫu sạch, driver sống qua lượt tiếp theo và exit 0.

Trong `pref_off`, cả gate tại dòng 761 lẫn dòng 891 đều cho phép không có mẫu trong lúc chạy. Driver kết thúc trước tick đầu vẫn có thể nhận PASS chỉ với hai mẫu trước/sau. Theo yêu cầu PASS cần có mẫu during-run, áp dụng gate số mẫu cho cả hai mode. `pref_off` vẫn có thể chấp nhận mẫu đầy đủ ghi nhận occlusion, với deviation trong receipt. Thêm control riêng cho ca `pref_off` không có mẫu.

### GH2 · P1 — Mẫu bắt đầu khi driver còn sống có thể bị loại dù đã quan sát occlusion

Vị trí [guarded runner:690](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L690), [guarded runner:697](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L697), [guarded runner:846](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L846).

Sau một mẫu sạch, observer kế tiếp có thể đọc cửa sổ đang bị che trước khi driver thoát, rồi trả JSON sau khi CLI thoát do thời gian tổng hợp hoặc chuyển dữ liệu qua pipe. Runner chỉ so thời điểm nhận xong với thời điểm CLI thoát, đưa mẫu vào `boundary_or_post_exit_samples` và bỏ khỏi gate. Nếu cửa sổ đã sạch ở lượt sau, receipt có thể báo PASS dù mẫu bị loại ghi nhận occlusion. Giữ phân loại ranh giới của native runner, nhưng với wrapper cần ghi thời điểm capture đáng tin cậy để xác định mẫu thuộc lúc chạy, hoặc chặn PASS ở `precondition` khi mẫu ranh giới có occlusion và chưa thể xác định thời điểm quan sát. Thêm control với một mẫu sạch và một mẫu occluded bắt đầu trước, trả về sau khi CLI thoát.

### GH3 · P1 — Driver có thể báo FAIL ở `### Result` và wrapper vẫn trả PASS

Vị trí [common:497](../../../scripts/bh07_browser/firefox_headed_common.ps1#L497), [guarded runner:290](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L290), [guarded controls:620](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L620).

Parser chung chỉ trả JSON object. Với exit 0, `### Result` chứa `"FAIL"` (JSON string) hoặc `FAIL` cho kết quả parse null, sau đó wrapper mặc định `driver_ok=true`. Object `{"status":"fail"}` cũng lọt do so sánh phân biệt hoa thường. Control hiện tại đặt cả `ok=false` và `status=FAIL` trong cùng fixture nên vẫn xanh nếu bỏ gate `status`. Định nghĩa hợp đồng kết quả của wrapper và chặn PASS nếu có result mà không thể phân loại thành công. Kiểm riêng status-only FAIL, giá trị scalar báo FAIL, output thiếu/hỏng và kết quả thành công đúng hợp đồng. Giữ nguyên parser của native repro nếu cần bảo toàn tương thích.

### GH4 · P1 — Kết quả thô của driver đi thẳng vào log và receipt

Vị trí [guarded runner:737](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L737), [guarded runner:752](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L752), [guarded runner:959](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L959), [guarded runner:1088](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L1088).

`-Driver` nhận JS tùy ý trong `.build/`. Khi driver vô tình trả contact, thông tin ngân hàng hoặc token trong object kết quả hoặc trong thông báo lỗi, wrapper ghi output nguyên văn vào file và đưa toàn bộ object kết quả vào receipt lẫn stdout. Ràng buộc đường dẫn không giới hạn nội dung này. Chỉ giữ các trường receipt an toàn theo allowlist, lọc giá trị trước khi lưu hoặc in, và áp dụng cùng chính sách cho output ở nhánh lỗi/timeout. Dùng canary tổng hợp để kiểm log, receipt và stdout.

### GH5 · P2 — Kiểm schema observer chưa bắt buộc một số trường của snapshot live

Vị trí [guarded runner:232](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L232), [guarded runner:259](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L259), [common:855](../../../scripts/bh07_browser/firefox_headed_common.ps1#L855).

Mẫu có summary sạch và `ok/data_complete=true` vẫn qua precondition nếu thiếu cả `enum_capped` lẫn `snapshot_stable`. Mẫu thiếu hoặc sai kiểu `screen_locked_suspected` cũng có thể qua khi `input_desktop_accessible=true`. Observer live hiện sinh các trường này. Tuy nhiên, gate tiếp nhận không phát hiện thiếu trường khi schema bị lệch, còn rollup during-run không tái kiểm `snapshot_stable`. Dùng một validator riêng của wrapper cho metadata observer bắt buộc, trước open guard và cho từng mẫu during-run. Thêm đối chứng bỏ từng trường và đổi sai kiểu, giữ kiểm trên observer thật trong lượt runtime.

### GH6 · P2 — Handoff dẫn đề xuất làm bằng chứng phê duyệt

Vị trí [handoff:5](firefox_headed_guarded_handoff_20261130.md#L5), [báo cáo occlusion:32](firefox_occlusion_runtime_20261130.md#L32), [guarded runner:218](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L218).

Handoff nói báo cáo thí nghiệm chứa phê duyệt của chủ dự án. Báo cáo được dẫn ghi đây là đề xuất cần phê duyệt. Receipt cũng gọi cùng đường dẫn là `approved_reference`. Dẫn quyết định phê duyệt riêng nếu có và dùng tài liệu thí nghiệm làm nguồn cho lý do của deviation. Handoff dòng 17 cũng cần giới hạn claim độ phủ theo những ca đã kiểm, gồm thiếu mẫu ở `precondition` và fixture kết hợp `ok=false/status=FAIL`.

## Đối chiếu delta và bằng chứng

- Đã đọc `git diff` của hai script native và so nội dung hàm với base. 20 hàm chuyển sang common khớp nguyên văn sau chuẩn hóa xuống dòng. `Expand-OwnedLauncherMap` là hàm mới. Giai đoạn sau open vẫn mở rộng đến điểm cố định. Trong lúc open, một lượt quét cũ thành mở rộng đến điểm cố định ngay trên cùng snapshot. Điều kiện thứ tự thời điểm cha–con, bỏ qua `firefox.exe` và không ghi đè PID đã có vẫn giữ. Không thấy hồi quy NR1–NR16 trong delta native qua đọc mã, với thay đổi thời điểm mở rộng cây như trên. Diff controls đổi nguồn import AST và thêm kiểm common. Observer và probe nằm ngoài delta. Cleanup NR16 trong native giữ nguyên cách ghi nhận thử kill, xác minh process gốc và giới hạn descendant.
- Khi `Test-GuardedPreconditionSample` trả `passed=false` ở mode `precondition`, nhánh tại [guarded runner:598](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L598) đặt lỗi và bỏ qua toàn bộ nhánh khởi chạy driver. `finally` vẫn thử đóng session đã mở. GH5 nằm tại bước phân loại đầu vào của gate.
- Control mutant thực sự thay nội dung hàm trong bộ nhớ và gọi bản đã biến đổi. Có chín trường hợp, gồm hai ca chạy luồng wrapper biến đổi cho occluder và mất foreground. RED 8/8 do file wrapper chưa tồn tại chỉ chứng minh suite phụ thuộc file đó. Các ca GH1–GH5 cần đối chứng riêng. [Mã mutant](../../../scripts/bh07_browser/firefox_headed_guarded_controls.ps1#L807)
- Log điều phối viên `.build/agy-logs/guarded-controls-r0.log` ghi 8/8 và `.build/agy-logs/native-controls-after-harness.log` ghi 16/16, cả hai có exit 0 theo điều phối viên. Reviewer đọc hai log và tự đối chiếu SHA-256 của cả bảy script được liệt kê trong hai log, các hash đều khớp working tree. `git diff --check` exit 0. Các phát hiện trên dựa vào đọc mã và luồng điều kiện.

## NOT RUN

- Hai suite PowerShell 7 độc lập của reviewer. Cả hai lệnh `pwsh -NoProfile -File ...` bị sandbox từ chối khởi chạy với `Access is denied`. Các ca GH chưa được chạy độc lập.
- Firefox headed và Playwright CLI thật, desktop/Win32 live, hiệu lực preference trong trình duyệt thật, lifecycle/offline/retry, cleanup toàn bộ descendants và fixture file symlink thật.
- Flutter analyze/test, Python tests, Docker, runner DB, local/staging runtime và kiểm thử pilot.

**Chưa đạt vòng 1.** Còn bốn P1 và hai P2 trong delta được giao. V2, V2b, BH-07 và V8 vẫn chưa nghiệm thu.
