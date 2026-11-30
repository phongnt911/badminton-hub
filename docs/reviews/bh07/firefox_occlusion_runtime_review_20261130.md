# Review độc lập báo cáo Firefox occlusion ngày 30/11/2026

**Chưa đạt** trong phạm vi báo cáo trung thực, bằng chứng khớp và diễn giải đúng mức. Số đếm 12 ca được xác nhận từ artefact gốc. Còn 5 phát hiện P2 về chữ ký lỗi, nguồn gốc driver, tiêu chí phân loại, giới hạn an toàn của script và mức kết luận về cơ chế.

## Phát hiện

- **OC1 (P2)** [firefox_occlusion_runtime_20261130.md:18](firefox_occlusion_runtime_20261130.md#L18) — “field for field” và “zero trusted pointer/mouse/click events” sai với A. Các ca `run-03-default-baseline`, `run-05-default-baseline` và `run-06-software-baseline` đều có `pointerdown_trusted=1` và `mousedown_trusted=1` trong `probe_result.steps.account_tab_click.event_delta`. Cả tám ca FAIL đều có zero trusted up/click. Năm ca còn lại có zero trusted down, khớp ca default baseline 17/11 về các trường dấu hiệu chính. Sửa thành chữ ký stall chung và ghi hai biến thể sự kiện, bỏ khẳng định trùng từng trường.
- **OC2 (P2)** [firefox_occlusion_runtime_20261130.md:15](firefox_occlusion_runtime_20261130.md#L15) — Hai hash config khớp 17/11. Cả bốn hash driver thực thi khớp receipt 30/11 và đều khác hash driver lịch sử. Đảo thay thế tên ca trong từng driver thu lại đúng hash của driver nguồn `occlusion-off-final` ngày 17/11, kể cả hai ca pref-on. Sửa báo cáo để ghi rõ C dùng cùng driver nguồn 17/11 cho cả hai nhánh, đổi tên artefact trước khi chạy, và công bố riêng hash nguồn, hash driver đã chạy và hash config.
- **OC3 (P2)** [firefox_occlusion_runtime_20261130.md:20](firefox_occlusion_runtime_20261130.md#L20) — Quy tắc dựa vào việc vắng chuỗi timeout và có ảnh login có thể nhận nhầm một ca lỗi khác hoặc ảnh còn sót là PASS. Cả bốn lệnh CLI C đều trả exit 0, trong đó hai ca có JSON `status=FAIL`. Phân loại từ JSON ngay sau `### Result` trong từng probe log. Yêu cầu `ok=true`, `status=PASS`, mọi bước bắt buộc PASS và safety checks đạt để tính PASS. Ghi riêng lỗi thu thập khi thiếu JSON hoặc JSON mâu thuẫn. Dùng ảnh và hash để đối chiếu bổ sung. Áp dụng cách đọc này cho dữ liệu hiện có vẫn cho 2 PASS và 2 FAIL.
- **OC4 (P2)** [pref_experiment.ps1:14](firefox_occlusion_20261130_evidence/pref_experiment.ps1#L14), [pref_experiment.ps1:21](firefox_occlusion_20261130_evidence/pref_experiment.ps1#L21), [pref_experiment.ps1:42](firefox_occlusion_20261130_evidence/pref_experiment.ps1#L42), [occluder.ps1:17](firefox_occlusion_20261130_evidence/occluder.ps1#L17), [báo cáo:7](firefox_occlusion_runtime_20261130.md#L7) — Occluder giới hạn tham số 10–900 giây và tự đóng nhờ timer WinForms khi vòng lặp UI tiếp tục xử lý thông điệp. Đây là timer phụ thuộc UI. Script C chỉ gọi `Stop-Process` theo PID lấy từ tiến trình occluder do nó mở. Tuy nhiên, các lệnh open, observe, probe và close chạy đồng bộ, thiếu timeout bên ngoài. `WaitForExit(10000)` bỏ qua kết quả, còn `close` gọi theo tên cố định kể cả khi open thất bại. Kiểm tra Firefox đang chạy trước vòng lặp chưa chứng minh quyền sở hữu session cùng tên. Dùng tên session duy nhất cho mỗi invocation, xác minh session do invocation tạo trước khi đóng, áp deadline riêng cho các lệnh con và xác minh kết quả cleanup. Nếu giữ claim “hard bound”, cần watchdog độc lập với UI. Với script hiện tại, sửa báo cáo thành tự đóng bằng timer tối đa 900 giây khi UI còn đáp ứng.
- **OC5 (P2)** [firefox_occlusion_runtime_20261130.md:18](firefox_occlusion_runtime_20261130.md#L18), [firefox_occlusion_runtime_20261130.md:24](firefox_occlusion_runtime_20261130.md#L24) — Kết quả hỗ trợ giả thuyết native occlusion tracking góp phần gây stall trong setup này. Observer C chỉ lấy mẫu `after_open`, dùng phần giao hình chữ nhật theo z-order và không định danh cửa sổ che trong snapshot. Probe đo RAF timeout, chưa đo trực tiếp quyết định throttling nội bộ của Firefox. Ghi rõ 100% che phủ hình học tại bốn thời điểm mở C, tình trạng trong lúc probe C chưa được lấy mẫu và throttling là cơ chế phù hợp với quan sát. Nêu A chạy trước B và C theo thứ tự cố định off/on/off/on. Giữ nguyên nguyên nhân lịch sử 17/11 ở mức chưa xác định.

## Đối chiếu bằng chứng

| Nhóm | Kết quả reviewer đọc từ dữ liệu gốc | Native observer |
|---|---|---|
| A `9385d2d1` | 6/6 FAIL `account_tab_click`, 3 default và 3 software xen kẽ. | 74/74 mẫu trong probe có Firefox foreground và có cửa sổ che. |
| B `c15fd978` | 2/2 PASS, một default và một software. | 6/6 mẫu trong probe có Firefox foreground và không ghi nhận cửa sổ che. |
| C `prefoff-1`, `prefoff-2` | JSON cuối của mỗi probe ghi `ok=true`, `status=PASS`, cả 7 bước PASS và RAF committed. | Mỗi ca một mẫu `after_open`, foreground và tỷ lệ che phủ hình học 1,0. |
| C `prefon-1`, `prefon-2` | JSON cuối của mỗi probe ghi `ok=false`, `status=FAIL`, lỗi `ACCOUNT_TAB_CLICK_TIMEOUT` ở `account_tab_click`, sáu bước sau NOT RUN. | Cùng kết quả observer tại `after_open` như pref-off. |

Hai summary công bố khớp JSON gốc và phần JSON trong `occluded-run.log`, `control-run.log`. Cả 12 JSON probe ghi zero auth/mutation requests. Tám ca FAIL có click timeout 15.031–15.504 ms, RAF timeout 5.003–5.460 ms, DOM visible và có focus, target enabled trong viewport với exact hit. Ca default baseline 17/11 ghi tương ứng 15.070 ms và 5.013 ms. Cả 16 ảnh home/failure của tám ca FAIL trùng SHA-256 với ảnh trắng 6.104 byte của default baseline 17/11. Hash bốn log C, tám PNG C và bốn bản observer C khớp artefact công bố.

39/39 bộ hash expected/disk/HTTP trong receipt khớp nhau, đồng thời 39 hash expected khớp bảng 17/11. Quan hệ với build `7614c6a` dựa trên provenance kế thừa. Hai tệp fingerprint gốc giống từng byte và cùng khớp SHA-256 trong receipt. Tính lại cả SHA-256 chuẩn hóa theo công thức receipt, giữ nguyên số nguyên 64-bit, cho đúng `033af7d4b349b24c0261948d845f0a6addbd78d73f444c43e0890eaf58c9b20c`. Có 21 bảng public, tổng 94 dòng, Auth 98→98. Đây là đối chiếu đầu/cuối toàn thí nghiệm. Trạng thái cleanup lúc 16:08:28 UTC khớp bản ghi cục bộ của điều phối viên.

Đọc nội dung gói công bố và quét mẫu token, email thật, đường dẫn hồ sơ Windows trong gói và log/JSON probe được đối chiếu. Không thấy thông tin xác thực thật hoặc dữ liệu cá nhân theo phạm vi kiểm này. Ảnh C hiển thị màn hình khách, màn hình đăng nhập với email tổng hợp, hoặc khung trắng. Tệp công bố chứa metadata kỹ thuật cục bộ, gồm PID và handle cửa sổ. Log và ảnh gốc vẫn nằm trong đường dẫn Git ignore.

## Kết luận và NOT RUN

**Chưa đạt** cho báo cáo hiện tại. Tái hiện stall no-submit trên máy thử có bằng chứng. Kết quả A 6 FAIL, B 2 PASS và C 2 PASS/2 FAIL giữ nguyên sau khi đọc kết quả probe. Nguyên nhân của sự cố 17/11 chưa được xác định.

**NOT RUN trong lượt review** — chạy lại Firefox/occluder/pref script, đo trạng thái che phủ trong probe C hoặc đo throttling nội bộ, Docker/DB và fingerprint live, kiểm HTTP/build live, Flutter analyze/test, xác minh cleanup live, Guest authorization, lifecycle/offline/retry và kiểm thử trên thiết bị hoặc môi trường khác. Toàn V2/V2b/BH-07/V8 vẫn chưa nghiệm thu.


## Kiểm lại sau sửa

- **OC1 — Đã đóng.** Sáu JSON của A và hai JSON FAIL của C khớp hai biến thể trong báo cáo sửa. A `run-03`, `run-05`, `run-06` có một trusted pointerdown và một trusted mousedown, năm ca còn lại đều có số đếm down bằng 0. Cả tám ca có số đếm trusted up/click bằng 0. Báo cáo giới hạn đối chiếu với 17/11 ở các trường chính của chữ ký stall. [Summary A](firefox_occlusion_20261130_evidence/occluded-repro-summary.json)
- **OC2 — Đã đóng.** Tính lại SHA-256 driver nguồn 17/11 cho `a1e0bf44…9c28`. Bốn bản thực thi khớp phép thay tiền tố ảnh trên cùng nguồn và khớp 4/4 hash driver trong receipt. Hai hash config tính lại khớp receipt và `occlusion-repeats.json` ngày 17/11. [Receipt C](firefox_occlusion_20261130_evidence/pref-invocations.json)
- **OC3 — Đã đóng.** Đọc trực tiếp JSON sau `### Result` trong bốn probe log và xác minh 4/4 hash log. Hai ca off có `ok=true`, `status=PASS` và 7/7 bước PASS. Hai ca on có `ok=false`, `status=FAIL` tại `account_tab_click`, sáu bước sau NOT RUN. Cả bốn có hai bộ đếm an toàn bằng 0 và `no_submit_verified=true`. Các trường phân loại công bố khớp log gốc dù cả bốn mã thoát CLI đều bằng 0. [Kết quả C off](firefox_occlusion_20261130_evidence/occl30-prefoff-1-result.json), [kết quả C on](firefox_occlusion_20261130_evidence/occl30-prefon-1-result.json)
- **OC4 — Đã đóng.** Báo cáo khai timer 900 giây phụ thuộc vòng lặp UI, các lệnh đồng bộ thiếu deadline riêng, tên session cố định, lệnh close vẫn được gọi khi open lỗi và kết quả `WaitForExit` bị bỏ qua. Pre-check chỉ kiểm Firefox ms-playwright. Cleanup là ghi nhận cuối lượt chạy. Chú thích “hard bound” trong script lịch sử được đánh giá theo giới hạn đã khai trong báo cáo. [Script C](firefox_occlusion_20261130_evidence/pref_experiment.ps1), [occluder](firefox_occlusion_20261130_evidence/occluder.ps1), [cleanup](firefox_occlusion_20261130_evidence/cleanup.json)
- **OC5 — Còn mở (P2).** Bốn snapshot C đều ghi `after_open` và foreground với tỷ lệ che phủ hình học 1,0. Báo cáo đã khai đúng thời điểm lấy mẫu, thứ tự cố định A → B → C và off/on/off/on, giới hạn phép đo RAF và nguyên nhân 17/11 chưa xác định. Tuy nhiên, phần Interpretation vẫn gộp hai ca C-on vào “8/8 occluded runs” và nói tắt tracking “makes the occluded window PASS”. Hai câu này suy rộng trạng thái che phủ sang lúc probe C. Bằng chứng hỗ trợ cách diễn đạt rằng C-off 2/2 PASS, C-on 2/2 FAIL và cả bốn cửa sổ có độ che phủ hình học 100% tại mẫu sau mở. Đối chiếu pref hỗ trợ giả thuyết tracking góp phần gây stall trong setup này. [Phần Interpretation](firefox_occlusion_runtime_20261130.md#interpretation), [mẫu observer C](firefox_occlusion_20261130_evidence/occl30-prefoff-1-observer.json)

**Kết luận: Chưa đạt.** Đóng OC1–OC4. OC5 còn cách diễn đạt vượt thời điểm đo ở phần Interpretation. Kiểm lại dựa trên bằng chứng đã lưu. Toàn V2/V2b/BH-07/V8 vẫn chưa nghiệm thu.


## Kiểm lại lần 2

**OC5 — Còn mở (P2).** Câu đầu phần Interpretation đã phân biệt đúng A lấy mẫu trong probe và C chỉ lấy mẫu sau khi mở Firefox. Kết quả C-off 2/2 PASS và C-on 2/2 FAIL khớp bằng chứng. Tuy nhiên, cụm “its process alive throughout” vượt quá receipt. Script khởi động một tiến trình occluder và ghi `occluder_alive=true` trước lệnh `open` của cả bốn ca. Lần ghi cuối diễn ra trước probe C-on cuối cùng. Receipt cũng không ghi kết quả kiểm tra tiến trình ở nhánh cleanup, nên chưa xác nhận tiến trình sống đến hết C. Phần Results vẫn gọi cả tám ca FAIL là “occluded FAILs”, trong khi C-on chỉ có mẫu che phủ sau khi mở. [Báo cáo](firefox_occlusion_runtime_20261130.md#interpretation), [script C](firefox_occlusion_20261130_evidence/pref_experiment.ps1#L22), [receipt C](firefox_occlusion_20261130_evidence/pref-invocations.json)

**Kết luận — Chưa đạt.** Cần giới hạn claim về tiến trình ở bốn lần kiểm tra trước `open` và mô tả trạng thái che phủ của C theo thời điểm lấy mẫu. Lượt review đối chiếu bằng chứng đã lưu.


## Kiểm lại lần 3

**OC5 — Còn mở (P2).** Receipt ghi `occluder_alive=true` trước `open` ở cả bốn ca C. Script lấy một mẫu `after_open` trước mỗi probe và chạy cleanup sau vòng lặp, chỉ gọi `Stop-Process` nếu tiến trình còn sống. Receipt ghi trạng thái trước mỗi ca nhưng thiếu kết quả nhánh cleanup, nên chỉ xác nhận được thời điểm script thực hiện cleanup. Phần Interpretation đã nêu giới hạn lấy mẫu trong probe C. Phần Results vẫn gọi cả tám ca là “occluded FAILs”, gộp hai ca C-on chỉ có mẫu che phủ sau khi mở. [Báo cáo](firefox_occlusion_runtime_20261130.md#interpretation), [script C](firefox_occlusion_20261130_evidence/pref_experiment.ps1#L22), [receipt C](firefox_occlusion_20261130_evidence/pref-invocations.json)

**Kết luận — Chưa đạt** trong phạm vi báo cáo. Lượt kiểm lại dựa trên bằng chứng đã lưu.

## Codex tự sửa OC5

Codex trực tiếp sửa câu chữ theo ủy quyền của chủ dự án sau ba vòng. Đây là Codex tự sửa, **KHÔNG phải review độc lập**.

- **OC1–OC4 — Đã đóng** theo kết quả review trước.
- **OC5 — Đã sửa trong phạm vi câu chữ.** Báo cáo phân biệt sáu ca A có mẫu che phủ trong probe với hai ca C-on chỉ có mẫu `after_open` trước probe. Receipt C chỉ ghi `occluder_alive=true` trước mỗi `open` và không ghi kết quả nhánh cleanup. [Báo cáo đã sửa](firefox_occlusion_runtime_20261130.md#results)

Số liệu và kết luận thực nghiệm giữ nguyên. Toàn V2/V2b/BH-07/V8 vẫn chưa nghiệm thu.
