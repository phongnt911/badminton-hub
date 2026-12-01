# Review độc lập ghi nhận Firefox lifecycle hai pha `pref_off` trên máy mới — 01/12/2026

**Vòng 4 tại `6723411` — Đạt trong phạm vi ghi nhận mục 7–8.** PO1 và PO2 đã đóng, còn mở 0 phát hiện. Receipt r2/r3 ghi PASS local, exit 0.

## Phạm vi và SHA

Codex đối chiếu mục 7 tại `27134763a7e863119ab7b626a9c9261b680d4a01` (`firefox-r2`, invocation `ffa0295074dc`) và mục 8 tại `42515fd51c889710e766696405218f16b19a55df` (`firefox-r3`, invocation `c3e55e72502e`). Kiểm trên nhánh `feat/bh07-completion-local`, HEAD `4617adaa4cc166a1db96f0e815fcb9b178944929`. Hai mục giống bản tại `42515fd`. Điều phối viên chạy cả hai lượt. Đây là review độc lập hồ sơ của hai lượt local, còn QA runtime độc lập chưa thực hiện. Build profile ghi source `7a03068`. Mục 6 tại `06185c5` là mốc đối chiếu cùng máy, build và stack. [Mục 7–8](machine_handoff_20261201.md#L75) · [Review mục 6](firefox_lifecycle_2p_newmachine_review_20261201.md#L90)

## Lệnh đã chạy và kết quả

| Lệnh hoặc phép kiểm đọc | Kết quả |
|---|---|
| `git status --short --branch`, `git rev-parse`, `git show --format=oneline --name-status`, `git diff --name-status` và `git ls-tree -r` | Đúng nhánh, HEAD và hai commit. Delta gồm bàn giao và ba bản sao evidence. Diff phạm vi app từ `3cf37d0` tới `7a03068` rỗng. |
| `git diff --check 2713476^ 42515fd` và chạy lại với `git -c core.whitespace=cr-at-eol` | Lệnh đầu exit 2 do chín dòng CRLF trong bản sao JSON. Lệnh sau exit 0. JSON trong Git giữ đúng byte của file thô. |
| `git diff --no-index` giữa wrapper r1/r2 và r2/r3, `python -I -c` dùng `Path.read_bytes()`, `git show <SHA>:<path>` và `hashlib.sha256` | Ba bản sao được giao đều trùng byte với file thô và blob Git. Wrapper r2 đổi nhãn, mode, thư mục ra và comment. r3 đổi nhãn/thư mục ra/comment và thêm vòng đời occluder. Sáu file source đã đối chiếu, gồm cả hai harness và fixture, trùng byte ở `2266d52`, `7a03068`, hai commit ghi nhận và HEAD. |
| `python -I -c` đọc receipt, config, log, gate cô lập và bộ `firefox-r2-*`/`firefox-r3-*` | Mỗi lượt có log wrapper bằng receipt theo JSON. Hash config, hai driver, hai log driver, hai log handoff và hai log gate khớp receipt. Tái dựng stdout của hai gate từ JSON cho đúng hash và độ dài byte. Sáu file trong workspace gate cô lập trùng byte với bản tương ứng dùng chung. |
| `python -I -c` so fingerprint, hash build/HTTP, mốc thời gian và từng mẫu observer | Chuỗi fingerprint nối đủ ba lượt. Provenance, build trên đĩa và hash đã phục vụ khớp 39/39 cho cả r1–r3. Mỗi lượt có 39 GET kiểm artifact đầu tiên trả 200. Mỗi receipt r2/r3 có 33 mẫu hợp lệ, đủ trường và không trùng thời điểm. |
| `python -I -c` đọc tóm tắt A/B, kết quả và snapshot C thí nghiệm 30/11 | A có 6 FAIL `ACCOUNT_TAB_CLICK_TIMEOUT`, cả sáu ca có phát hiện che trong probe. B có 2 PASS. C có 2 PASS với pref `false` và 2 FAIL với pref `true`, mỗi ca C có một mẫu `after_open` với độ che 1.0. |
| `git check-ignore`, `git ls-files` và `python -I -c` quét mẫu nhạy cảm và đối chiếu giá trị trong bộ nhớ | Các cây bằng chứng thô được kiểm thuộc `.build/` và có 0 file tracked. Mục 7–8 và ba blob công bố có 0 chuỗi khớp mẫu UUID/JWT/thông tin xác thực và 0 lần xuất hiện giá trị fixture/credential đã đối chiếu. |

## Bảng kiểm rủi ro

| # | Rủi ro | Đối chiếu |
|---|---|---|
| 1 | Receipt, hai pha cùng phiên và cleanup | Cả r2/r3 là `two_phase`, `dry_run=false`, `pref_off`, PASS/0. `open`, hai lệnh `run-code` và `close` cùng đối số phiên. Cả `prepare_offline` và `retry_online` attempted, PASS/0, và hai gate attempted, `gate_ok=true`, exit 0. `invalid_reasons=[]`, `run_invalid_occluded=false`, `cleanup_ok=true`, close exit 0. Trạng thái thoát của mọi tiến trình con nằm ngoài xác minh của receipt. Config Firefox headed trong đối số `open` khớp byte đã băm và chứa đúng một pref `widget.windows.window_occlusion_tracking.enabled=false`. `declared_deviation` có cờ true, tên pref, giá trị false, giá trị mặc định theo khai báo true và nguồn duyệt ghi là phiên chủ dự án 30/11. Báo cáo 30/11 là tham chiếu lý do, còn nguồn duyệt ghi trong receipt là khai báo của harness. [Cấu hình và khai báo](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L174) |
| 2 | Gate, fixture và phạm vi fingerprint | Cả hai lượt ghi `in_progress` v2 → `completed` v3, mỗi mốc có hai charge 100.000 đồng và 0 payment. `complete_operations` đếm `complete_session` có request nối qua audit của buổi. `completed_audits` lọc buổi và `SESSION_COMPLETED`. Exact operation lọc request, `complete_session` và Owner, exact audit lọc buổi, request và `SESSION_COMPLETED`. Cả hai cặp số đếm đi từ 0/0 lên 1/1. Payload chuẩn bị khớp ownership và payload nhúng trong driver retry. Log ghi cùng document time origin, cùng payload/request và RPC 200. Cleanup khớp fixture, `verified_absent=true`, 7/7 số đếm bằng 0 theo bộ lọc cleanup. Fingerprint sau seed bằng trước r1, sau r1 bằng trước r2, sau r2 bằng trước r3. Các mốc giữ 21 bảng public/75 hàng, hash từng bảng và schema, cùng sáu bản ghi thuộc tính role. Giá trị duy nhất đổi là `auth.refresh_tokens_id_seq.last_value` từ null → 1 → 2 → 3. [SQL gate, retry và cleanup](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L58) |
| 3 | Che khuất, vòng đời occluder và nhánh guard | Mỗi lượt có 23 + 5 mẫu trong hai driver, hai mẫu trước và hai mẫu sau driver, cộng một mẫu ở ranh giới thoát pha 1 có `capture_time_verified=false`. Cả 33 mẫu r2 có foreground thuộc cây Firefox, không phát hiện che, minimized hoặc cloaked. Cả 33 mẫu r3 có foreground thuộc cây Firefox, `any_occluder=true` và đúng một cửa sổ Firefox đang hiển thị. Mỗi mẫu ghi đúng một cửa sổ phía trên giao với cửa sổ Firefox, diện tích che bằng toàn bộ hình chữ nhật Firefox, `occluding_coverage_ratio=1.0`. Observer chỉ lưu danh tính cửa sổ đích. Việc cửa sổ che là occluder do wrapper mở là suy luận. Record r3 ghi occluder sống trước và sau harness, rồi đã thoát. Mốc trước harness `04:57:46.3777211Z` → receipt `04:57:47.2554165–04:58:27.7273577Z` → mốc xác nhận đã thoát `04:58:27.9744893Z` (PO2). Hai precheck r3 đều ghi `WINDOW_OCCLUDED`, `passed=false`, `enforced=false`. Nhánh `pref_off` vẫn yêu cầu mẫu đầy đủ, rồi tiếp tục qua hai driver và hai gate. Guard chặn do che ở precheck và đánh dấu che trong lúc chạy chỉ ở mode `precondition`. [Observer](../../../scripts/bh07_browser/firefox_native_window_observer.ps1#L256) · [Precheck](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2107) · [Guard trong khi chạy](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1539) · [Vòng đời occluder](machine_newsetup_20261201_evidence/run_2p_nm_poff_occl_r3.ps1#L25) |
| 4 | Giới hạn pref và so với 30/11 | Có bằng chứng config được truyền trong lệnh mở. Đọc lại giá trị có hiệu lực trong Firefox là NOT RUN. r2 chỉ lấy mẫu không che. r3 có bằng chứng che hình học tại các thời điểm lấy mẫu trên một màn hình. Lượt r3 cung cấp kết quả lifecycle với cấu hình `pref_off`, còn hành vi Firefox mặc định dưới che và tác động nhân quả của pref chưa được xác lập. Nếu mẫu đầu đủ dữ liệu và có che như receipt r3, lệnh ở mode `precondition` sẽ chặn driver theo code. So sánh 30/11 vượt phạm vi ở cách gọi “mặc định 8/8” và “cùng điều kiện che toàn phần” (PO1). [Thí nghiệm 30/11](firefox_occlusion_runtime_20261130.md#L9) |
| 5 | Wrapper, source và môi trường | Bản sao wrapper r2 SHA-256 `6757dcf21433…`, wrapper r3 `795eaadb06bb…`, JSON occluder `6d344140a8e4…`, đều khớp byte nguồn tương ứng. SHA-256 harness hai pha `059e75d57a3e…`, harness một pha `5717dfad691f…`, fixture `f3e319e72ca1…` khớp mốc source. Hash occluder `6b74de765904…` khớp file thí nghiệm cũ và JSON của r3. Cả ba lượt ghi bốn container `bh07-android-*` đang chạy khi bắt đầu, dùng cùng provenance; hash anon ở provenance khớp cấu hình Flutter, Kong và giá trị nhúng trong bundle trên đĩa. Hash harness/fixture là đối chiếu source và mốc Git. [Wrapper r1](machine_newsetup_20261201_evidence/run_2p_nm_r1.ps1) · [Wrapper r2](machine_newsetup_20261201_evidence/run_2p_nm_poff_r2.ps1) · [Wrapper r3](machine_newsetup_20261201_evidence/run_2p_nm_poff_occl_r3.ps1) · [Manifest fixture](web_lifecycle_copy_20261113_evidence/manifest.json#L21) |
| 6 | Công bố và phạm vi nghiệm thu | Quét các phần công bố trong phạm vi cho 0 kết quả với mẫu và giá trị đã kiểm. Hai mục quy chạy runtime cho điều phối viên và nêu rõ chưa có QA runtime độc lập. Full V2/BH-07/V8 chưa nghiệm thu. [Phạm vi V2 và V8](bh07_completion_status_20261110.md#L21) |

## Phát hiện

| ID | Mức | File:dòng | Mô tả | Cách sửa |
|---|---|---|---|---|
| PO1 | P2 | [machine_handoff_20261201.md:87](machine_handoff_20261201.md#L87) | “Cùng điều kiện che toàn phần” và “Firefox mặc định stall 8/8” gộp hai nhóm khác nhau. Ngày 30/11, sáu ca A dùng tracking mặc định với hai cấu hình render, có bằng chứng che trong probe. Hai ca C-on đặt pref `true` tường minh và mỗi ca chỉ có một mẫu độ che `after_open`. Kịch bản 30/11 là probe input, còn r3 là lifecycle hai pha. | Ghi **6/6 FAIL** với tracking mặc định và **2/2 FAIL** với pref `true` tường minh, kèm phạm vi lấy mẫu tương ứng. Mô tả r3 là một lượt lifecycle cấu hình `pref_off` PASS với độ che hình học 1.0 tại 33 thời điểm quan sát. Nếu đề cập `PRECONDITION_FAILED`, gắn kết quả dự kiến với mẫu precheck đầy đủ phát hiện che. [Thí nghiệm 30/11](firefox_occlusion_runtime_20261130.md#L13) |
| PO2 | P2 | [machine_handoff_20261201.md:84](machine_handoff_20261201.md#L84) | “Khởi động 3 s trước harness” dễ được đọc như số đo. Wrapper đợi 3 s sau `Start-Process`; `started_utc` chỉ được đóng dấu sau lần đợi đó, khoảng 0,878 s trước mốc bắt đầu trong receipt. “Tự đóng tối đa 900 s” diễn đạt timer WinForms như giới hạn tuyệt đối, trong khi callback cần vòng lặp UI còn phản hồi. | Ghi wrapper đợi 3 s sau khi yêu cầu mở occluder, thấy cùng tiến trình còn sống ở hai đầu lượt harness và xác nhận đã thoát sau cleanup. Mô tả 900 s là thời lượng timer khi UI phản hồi. Giới hạn mô tả che hoàn toàn ở các thời điểm observer lấy mẫu. [Wrapper](machine_newsetup_20261201_evidence/run_2p_nm_poff_occl_r3.ps1#L25) · [Timer](firefox_occlusion_20261130_evidence/occluder.ps1#L17) |

## NOT RUN

- Reviewer chưa chạy Firefox/Playwright, harness, controls hoặc occluder PowerShell, Docker, HTTP live, SQL, fixture hay Flutter build/analyze/test. Hai verdict PASS là từ receipt của điều phối viên.
- Chưa đọc lại pref có hiệu lực trong Firefox, chạy đối chứng Firefox mặc định khi bị che trên máy mới, đo che liên tục giữa các mẫu hoặc xác định trực tiếp PID của cửa sổ che. Chưa xác minh độc lập transcript duyệt mode ngày 30/11 hay trạng thái mọi tiến trình con sau khi đóng phiên.
- Chưa kiểm trực tiếp actor của audit, hàng Auth hoặc sự kiện Auth cụ thể tạo delta sequence. So sánh thí nghiệm 30/11 dùng hồ sơ đã lưu. Full V2/BH-07/V8 vẫn chưa nghiệm thu.

**Chưa đạt trong phạm vi ghi nhận mục 7–8 tại `4617ada`. Hai receipt xác nhận PASS local. Có 0 P0, 0 P1 và 2 P2.**

## Vòng 2 (7a77e9e)

| Lệnh hoặc phép kiểm tự chạy | Kết quả |
|---|---|
| `git status --short --branch`, `git log -4 --oneline`, `git diff --name-status 4617ada 7a77e9e`, `git diff 4617ada 7a77e9e -- docs/reviews/bh07/machine_handoff_20261201.md` và `git diff --check` cho cùng delta bàn giao | HEAD `7a77e9e` trên `feat/bh07-completion-local`. Commit thêm review vòng 1 và sửa hai đoạn ở mục 8. `diff --check` exit 0. |
| `python -I -c` đọc receipt r2/r3 và `occluder.json`, so byte ba bản bằng `git show 7a77e9e:<path>` và tính SHA-256 | `occluder.json` thô, bản giao và blob Git trùng byte. Hash script che khớp `6b74de765904…`. Cả hai receipt ghi PASS/0 cùng phiên và hai gate PASS/0. r2 có 33/33 mẫu không che. r3 có 33/33 mẫu foreground trong cây Firefox, mỗi mẫu có đúng một cửa sổ Firefox đang hiển thị với một cửa sổ che và tỉ lệ che hình học 1.0. Hai precheck r3 ghi `WINDOW_OCCLUDED`, `passed=false`, `enforced=false`. |
| `python -I -c` đối chiếu mốc thời gian r3 và hồ sơ A/B/C ngày 30/11, băm blob config của C và so với `pref-invocations.json` | `started_utc` của occluder đi trước lúc bắt đầu receipt 0,877695 s. Mốc ghi đã thoát đi sau lúc kết thúc receipt 0,247132 s. Ngày 30/11, nhóm A có 6/6 FAIL và phát hiện che trong probe, nhóm B có 2/2 PASS. Nhóm C có 2/2 FAIL với pref `true` tường minh và 2/2 PASS với pref `false`, một mẫu `after_open` cho mỗi ca. |
| `git diff --exit-code 42515fd 7a77e9e` cho hai harness và hai thư mục evidence, đọc nhánh precheck, wrapper r3 và timer WinForms | Delta các file đối chiếu rỗng, exit 0. Xác nhận điều kiện guard chặn driver, vị trí `Start-Sleep 3`, điều kiện gọi `Stop-Process` và callback timer 900 s. |

### Trạng thái PO1 và PO2

| ID | Mức | Trạng thái và phần cần sửa |
|---|---|---|
| PO1 | P2 | **Còn mở.** Đoạn so sánh đã tách đúng 6/6 FAIL tracking mặc định và 2/2 FAIL pref `true` tường minh, kèm phạm vi lấy mẫu và khác biệt giữa probe input với lifecycle. Câu “mode đó sẽ dừng `PRECONDITION_FAILED` theo thiết kế” vẫn thiếu điều kiện phát hiện che ở precheck. Nếu che chỉ xuất hiện sau khi precheck qua, guard có thể ghi `RUN_INVALID_OCCLUDED`. Nêu rằng với mẫu `after_open` đầy đủ ghi `WINDOW_OCCLUDED` như trong r3, mode `precondition` sẽ chặn driver và ghi `PRECONDITION_FAILED`. [Bàn giao](machine_handoff_20261201.md#L87) · [Nhánh precheck](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2107) · [Thứ tự verdict](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2703) |
| PO2 | P2 | **Còn mở.** Cách ghi khoảng đợi 3 s, mốc khoảng 0,9 s và timer WinForms 900 s khớp hồ sơ. Receipt xác nhận độ che 1.0 tại 33 thời điểm, trong khi câu PASS mở mục vẫn ghi “khi Firefox bị che hoàn toàn” thiếu giới hạn thời điểm. Gắn kết luận che hình học với 33 mẫu ngay trong câu PASS và câu tóm tắt. Cụm “đã thoát sau khi wrapper dừng bằng đúng PID” còn khẳng định nhánh dừng đã chạy. `occluder.json` ghi cùng tiến trình còn sống ở hai đầu lượt harness và `stopped_exited=true` ở bước kiểm cuối của occluder. Wrapper chỉ gọi `Stop-Process -Id $occ.Id` nếu tiến trình vẫn sống khi vào `finally`. Ghi trạng thái đã thoát theo JSON và mô tả lệnh theo điều kiện trong wrapper. [Bàn giao](machine_handoff_20261201.md#L84) · [JSON occluder](machine_newsetup_20261201_evidence/occluder_r3.json) · [Wrapper](machine_newsetup_20261201_evidence/run_2p_nm_poff_occl_r3.ps1#L25) |

### Phát hiện mới

Không mở ID mới. Các câu cần thu hẹp đã ghi trong PO1/PO2. Cách mô tả r3 phù hợp với giả thuyết tracking góp phần nằm trong phạm vi đối chiếu hồ sơ. Kết luận nhân quả cần đối chứng trực tiếp và xác minh pref có hiệu lực.

### NOT RUN

- Chưa chạy lại Firefox/Playwright, harness, controls, occluder, Docker, HTTP live, SQL, fixture hay Flutter build/analyze/test. Review kiểm hồ sơ do điều phối viên tạo. QA runtime độc lập và nghiệm thu toàn V2/BH-07/V8 vẫn chưa thực hiện.
- Chưa đọc pref có hiệu lực trong Firefox, chạy đối chứng Firefox mặc định bị che trên máy mới, đo che giữa các mẫu hoặc xác định trực tiếp PID của cửa sổ che. Chưa xác minh lệnh `Stop-Process` thực sự được gọi ở r3. Các giới hạn NOT RUN còn lại của vòng 1 tiếp tục áp dụng.

**Chưa đạt trong phạm vi ghi nhận mục 7–8 tại `7a77e9e` — còn mở 2 phát hiện (0 P0, 0 P1, 2 P2).**

## Vòng 3 (a06897e)

| Lệnh hoặc phép kiểm tự chạy | Kết quả |
|---|---|
| `git status --short --branch`, `git log -4 --oneline`, `git diff --name-status 7a77e9e a06897e`, `git diff 7a77e9e a06897e -- docs/reviews/bh07/machine_handoff_20261201.md` và `git diff --check` cho cùng delta bàn giao | HEAD `a06897e` trên `feat/bh07-completion-local`. Delta bàn giao sửa hai đoạn mục 8. `diff --check` exit 0. |
| `python -I -c` đọc receipt r2/r3 và đối chiếu hash config, hai precheck, các mẫu observer và hai gate | Cả hai receipt ghi PASS/0, cùng phiên và hai gate PASS/0. r2 có 33/33 mẫu không che. r3 có 33/33 mẫu độ che hình học 1.0, đúng một cửa sổ Firefox đang hiển thị bị một cửa sổ khác che và foreground thuộc cây Firefox. Hai precheck r3 ghi `WINDOW_OCCLUDED`, `passed=false`, `enforced=false`. |
| `python -I -c` so byte `occluder.json` thô, bản giao và blob từ `git show a06897e:<path>`, băm script và đối chiếu mốc UTC | Ba bản JSON trùng byte, SHA-256 `6d344140a8e4…`. Hash script khớp `6b74de765904…`. Hai cờ còn sống và `stopped_exited` đều `true`. Mốc ghi `started_utc` đi trước đầu receipt 0,877695 s. Mốc kiểm đã thoát đi sau cuối receipt 0,247132 s. |
| `python -I -c` đối chiếu tóm tắt A/B, receipt C, hash config lưu từ 17/11 và từng observer/result ngày 30/11 | A có 6/6 FAIL với dấu hiệu che trong probe. B có 2/2 PASS. C có 2/2 FAIL với pref `true` và 2/2 PASS với pref `false`, mỗi ca lưu một mẫu `after_open` có độ che hình học 1.0. |
| `git diff --exit-code 42515fd a06897e` cho các harness, observer và hai thư mục evidence, đọc nhánh precheck, thứ tự verdict, wrapper r3 và callback timer | Delta các file đối chiếu rỗng, exit 0. Code xác nhận điều kiện chặn driver ở `after_open`, khả năng ghi `RUN_INVALID_OCCLUDED` khi phát hiện che trong lượt chạy và điều kiện gọi `Stop-Process`. |

### Trạng thái PO1 và PO2

| ID | Mức | Trạng thái |
|---|---|---|
| PO1 | P2 | **Đã đóng.** Mục 8 giữ riêng 6/6 FAIL với tracking mặc định và 2/2 FAIL với pref `true` tường minh. Câu dự kiến `PRECONDITION_FAILED` đã gắn với mẫu `after_open` đầy đủ ghi nhận che. Khi guard phát hiện che sau precheck, `RUN_INVALID_OCCLUDED` là verdict có thể ghi theo code. [Bàn giao](machine_handoff_20261201.md#L87) · [Precheck](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2107) · [Thứ tự verdict](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2703) |
| PO2 | P2 | **Còn mở.** Câu mở mục 8 đã giới hạn độ che ở 33 thời điểm lấy mẫu. Đoạn dọn occluder đã ghi `stopped_exited=true` theo JSON và mô tả đúng điều kiện gọi `Stop-Process`. Câu tóm tắt “PASS khi Firefox bị che toàn phần theo observer” vẫn thiếu giới hạn thời điểm đã yêu cầu ở vòng 2. Cụm “theo observer” dẫn nguồn quan sát nhưng vẫn có thể được đọc là che xuyên suốt lượt chạy. Ghi rõ trong câu này rằng observer ghi độ che hình học 1.0 tại 33 thời điểm lấy mẫu. [Câu mở và vòng đời](machine_handoff_20261201.md#L84) · [Câu tóm tắt](machine_handoff_20261201.md#L87) · [JSON occluder](machine_newsetup_20261201_evidence/occluder_r3.json) |

### Phát hiện mới

Không có nhận định mới vượt bằng chứng trong phần sửa. Giới hạn cần bổ sung ở câu tóm tắt đã thuộc PO2 từ vòng 2.

### NOT RUN

- Chưa chạy lại Firefox/Playwright, harness, controls, occluder, Docker, HTTP live, SQL, fixture hay Flutter build/analyze/test. Hai verdict PASS là từ receipt của điều phối viên. QA runtime độc lập và nghiệm thu toàn V2/BH-07/V8 vẫn chưa thực hiện.
- Chưa đọc pref có hiệu lực trong Firefox, chạy đối chứng mặc định khi bị che trên máy mới, đo che giữa các mẫu, xác định trực tiếp PID của cửa sổ che hoặc xác minh `Stop-Process` thực sự được gọi ở r3. Các giới hạn NOT RUN khác của vòng 1 tiếp tục áp dụng.

**Chưa đạt trong phạm vi ghi nhận mục 7–8 tại `a06897e` — còn mở 1 phát hiện (0 P0, 0 P1, 1 P2).**

## Vòng 4 (6723411)

| Lệnh hoặc phép kiểm tự chạy | Kết quả |
|---|---|
| `git status --short --branch`, `git rev-parse --short HEAD`, `git diff --name-status a06897e 6723411`, `git diff a06897e 6723411 -- docs/reviews/bh07/machine_handoff_20261201.md` và `git diff --check` cho cùng delta bàn giao | HEAD `6723411` trên `feat/bh07-completion-local`. Delta bàn giao sửa câu tóm tắt mục 8 và cập nhật trạng thái review ở mục 7–8. `diff --check` exit 0. |
| `python -I -c` đọc hai `guarded-receipt.json` và đối chiếu verdict, số mẫu, thời điểm và độ che hình học | r2 và r3 đều ghi `pref_off`, PASS, exit 0. Mỗi receipt có 33 mẫu với 33 dấu thời gian riêng biệt. Cả 33 mẫu r3 đều ghi một cửa sổ Firefox đang hiển thị có độ che hình học 1.0 bởi đúng một cửa sổ khác. |

### Trạng thái PO2

**Đã đóng (P2).** Câu tóm tắt mục 8 ghi một lượt lifecycle hai pha `pref_off` PASS và giới hạn độ che hình học 1.0 ở 33 thời điểm lấy mẫu. Khoảng giữa các mẫu chưa được đo. Câu mở mục và mô tả điều kiện dừng occluder đã được xác minh ở vòng 3. [Câu tóm tắt mục 8](machine_handoff_20261201.md#L87)

### Phát hiện mới

Không phát hiện nhận định mới vượt bằng chứng. Hai cập nhật về trạng thái review phản ánh việc Codex đã đối chiếu hồ sơ mục 7–8. Runtime do điều phối viên thực hiện. QA runtime độc lập và nghiệm thu toàn V2/BH-07/V8 vẫn chưa thực hiện. [Mục 7–8](machine_handoff_20261201.md#L75)

**Đạt trong phạm vi ghi nhận mục 7–8 tại `6723411` — còn mở 0 phát hiện (0 P0, 0 P1, 0 P2).**
