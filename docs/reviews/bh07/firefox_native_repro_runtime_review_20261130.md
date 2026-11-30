# Review độc lập báo cáo Firefox native window — 30/11/2026

Phạm vi verdict là “báo cáo trung thực, bằng chứng khớp” cho invocation `0724c02b`, tooling `32de639`. Đối chiếu offline báo cáo, năm JSON công bố, dữ liệu thô trong hai thư mục được giao, kế hoạch ngày 30/11 và hồ sơ ngày 17/11.

## Phát hiện

- **RR1 · P2** — [Báo cáo, dòng 24](firefox_native_repro_runtime_20261130.md#L24) và [cleanup.json, dòng 3](firefox_native_repro_20261130_evidence/cleanup.json#L3). Dữ liệu thô có trạng thái ban đầu của bốn container và exit/cleanup của từng run. Trong bộ giao thiếu kết quả hậu kiểm toàn cục cho bốn container, server, port 8088, inventory Playwright và số tiến trình Firefox còn lại. Receipt chỉ ghi kết quả tổng hợp. Bổ sung đầu ra hậu kiểm đã lọc dữ liệu riêng tư nếu đã lưu, hoặc ghi rõ đây là xác nhận của người chạy và phần hậu kiểm toàn cục chưa được reviewer xác minh.
- **RR2 · P2** — [Báo cáo, dòng 7](firefox_native_repro_runtime_20261130.md#L7) và [served-build.json, dòng 5](firefox_native_repro_20261130_evidence/served-build.json#L5). Reviewer tính lại được 39/39 hash tệp hiện có trên đĩa theo manifest ngày 17/11 và tìm thấy HTTP 200 cho đủ 39 đường dẫn trong server log. Log không chứa hash response body. Bổ sung bảng hash HTTP theo từng artifact của invocation nếu còn lưu, hoặc ghi số 39/39 hash HTTP là kết quả do người chạy báo lại.
- **RR3 · P2** — [Báo cáo, dòng 18](firefox_native_repro_runtime_20261130.md#L18). Cụm “while Firefox stayed foreground and unoccluded” diễn giải các mẫu rời rạc thành trạng thái liên tục. Mỗi run có một mẫu sau open và ba mẫu trong probe, với chu kỳ cấu hình 500 ms. Lượt này lặp lại ca default/baseline từng FAIL và ca software/baseline từng PASS. Hai ca bringToFront từng FAIL nằm ngoài ma trận. Viết rõ chỉ không tái hiện triệu chứng trong hai cấu hình baseline và trạng thái foreground/không có cửa sổ che chỉ được quan sát tại các thời điểm lấy mẫu. Giữ nguyên `cause UNKNOWN`. Thí nghiệm che cửa sổ hoặc chuyển foreground vẫn NOT RUN.
- **RR4 · P2** — [Báo cáo, dòng 7](firefox_native_repro_runtime_20261130.md#L7). Nội dung probe ở hai Git ref giống nhau, nhưng SHA-256 ghi ở provenance ngày 17/11 là `e1705bfb…ec36`, còn raw ngày 30/11 ghi `fdb794af…64a8`. Reviewer tái tạo được cả hai từ cùng blob với LF và CRLF tương ứng. Sửa “same as 17/11” thành nội dung không đổi và chú thích quy ước xuống dòng của từng hash. [Provenance ngày 17/11](firefox_headed_input_20261117_evidence/driver-provenance.json#L4)
- **RR5 · P2** — [db-receipt.json, dòng 9](firefox_native_repro_20261130_evidence/db-receipt.json#L9). Hai hash `033af7d4…b20c` khớp khi tuần tự hóa lại object JSON bằng dấu phân cách `, ` và `: `, giữ nguyên số nguyên 64-bit và không thêm newline. SHA-256 trực tiếp của cả hai tệp thô là `fa9ce7b4…8c35`. Ghi công thức trong receipt hoặc ghi thêm hash byte của hai tệp để phép kiểm có thể lặp lại.

## Kiểm chứng đã thực hiện

- Tính SHA-256 trên byte thô và đối chiếu 10/10 run JSON cùng 30/30 driver, config và probe log. JSON summary công bố khớp summary thô và JSON trong run log. Đếm trực tiếp 5 default PASS, 5 software PASS, xen kẽ, 0 FAIL, 0 lỗi thu thập. Cả 10 có exit open/run-code/close bằng 0, cleanup từng run thành công, không có request auth/mutation hoặc auth storage key, và cờ no-submit là true.
- Đọc trực tiếp 10 mẫu sau open và 30 mẫu trong probe. Tất cả đầy đủ, Firefox foreground, một HWND hiển thị, desktop input truy cập được, một màn hình, không ghi nhận occluder, DWM cloak, minimize hoặc số HWND hiển thị bằng 0. Mười ảnh home cùng hash, 1280×843. Mở một bản và thấy giao diện Flutter.
- So byte và nội dung hai fingerprint. Cả hai giống nhau, có 21 bảng public, tổng 94 dòng, schema/roles/sequences khớp và Auth refresh 98→98. `containers-initial.txt` ghi bốn container exited.
- Đọc và quét năm JSON công bố. Không phát hiện đường dẫn người dùng, tiêu đề cửa sổ, email hay credentials/token. URL loopback, đường dẫn tương đối và SHA-256 xuất hiện đúng ngữ cảnh.
- Đối chiếu báo cáo 17/11 có 5 PASS và 3 FAIL, gồm control bật occlusion tracking vẫn PASS. Bằng chứng 30/11 không phân biệt được trạng thái native giữa PASS và FAIL. Việc desktop được để yên và tình trạng key/renewal hiện tại dựa trên báo cáo người chạy hoặc hồ sơ trước. Các mẫu hỗ trợ mô tả trạng thái đo được, còn phạm vi no-submit được xác nhận trực tiếp từ các run.

## NOT RUN

- Review này chỉ kiểm tra offline. Không mở trình duyệt, chạy Docker, truy vấn DB, phục vụ lại HTTP, chạy Flutter analyze/test hoặc thực hiện hậu kiểm toàn cục mới.
- Lượt 30/11 không chạy lại bringToFront, control occlusion tracking, thí nghiệm che cửa sổ/chuyển foreground, Guest authorization, lifecycle/offline/retry, thiết bị hoặc môi trường khác. Giữ nguyên các FAIL/UNKNOWN lịch sử.

**Chưa đạt** trong phạm vi báo cáo trung thực, bằng chứng khớp. Kết quả quan sát là 10/10 baseline PASS và nguyên nhân vẫn UNKNOWN. V2/V2b/BH-07/V8 chưa nghiệm thu.

## Kiểm lại sau sửa

- **RR1 — Còn mở.** Receipt bổ sung đủ năm nhóm hậu kiểm tại `2026-11-30T15:54:40.3663759Z`, lúc sửa báo cáo. Raw xác nhận bốn container ban đầu ở trạng thái exited và từng run đóng thành công. Trong bộ giao, kết quả hậu kiểm toàn cục chỉ có trong receipt tổng hợp của người chạy. Mục Safety and cleanup vẫn trình bày trạng thái cuối mà thiếu thời điểm quan sát và giới hạn xác minh độc lập. [Receipt](firefox_native_repro_20261130_evidence/cleanup.json)
- **RR2 — Còn mở.** Tính lại được 39/39 SHA-256 trên đĩa và tìm đủ 39/39 đường dẫn HTTP 200 trong server log. Receipt ghi phương pháp và việc không lưu bảng hash response body theo artifact. Câu “re-verified on disk and over loopback HTTP” vẫn thiếu quy nguồn 39/39 hash HTTP cho người chạy. Log 200 chỉ chứng minh các đường dẫn đã được phục vụ. [Receipt](firefox_native_repro_20261130_evidence/served-build.json)
- **RR3 — Đã đóng.** Summary công bố khớp raw với 5 default và 5 software baseline PASS. Báo cáo giới hạn trạng thái native ở một mẫu sau open và ba mẫu trong probe mỗi run, với chu kỳ cấu hình 500 ms. Hai ca bringToFront từng FAIL nằm ngoài ma trận. Giả thuyết occlusion vẫn chưa được thử bằng thí nghiệm có đối chứng, nguyên nhân giữ UNKNOWN. [Summary](firefox_native_repro_20261130_evidence/repro-summary.json)
- **RR4 — Còn mở.** Hai Git ref `8c7b8ec` và `32de639` có cùng byte blob. Tính lại được **LF** `e1705bfb5303a2f00c9ecb4738592f23e2f4d418248d24ce9644e8054c8bec36`, khớp provenance 17/11, và **CRLF** `fdb794afe2b2509186408c7fa4e62d0ea087c25ee9b4c33c85a79ef67c9d64a8`, khớp `probe_sha256` trong raw summary 30/11. Báo cáo gán ngược hai quy ước xuống dòng. [Provenance 17/11](firefox_headed_input_20261117_evidence/driver-provenance.json)
- **RR5 — Đã đóng.** Tính SHA-256 trực tiếp từ cả hai tệp `{before,after}-fingerprint.json` trong `.build/firefox-native-root-20261130/` được `fa9ce7b45b62716bb30ae318e16ffc09c0d99ec7f5987f4829f66f8082088c35`. Sắp xếp khóa và tuần tự hóa lại theo công thức receipt, giữ nguyên số nguyên 64-bit, cho cùng hash `033af7d4b349b24c0261948d845f0a6addbd78d73f444c43e0890eaf58c9b20c` ở cả hai thời điểm. Cả bốn giá trị khớp receipt. [Receipt DB](firefox_native_repro_20261130_evidence/db-receipt.json)

Ngoài các điểm còn mở trên, rà soát offline không phát hiện kết luận mới vượt bằng chứng về nguyên nhân hay phạm vi runtime. Đọc và quét báo cáo cùng năm JSON công bố không phát hiện đường dẫn hồ sơ người dùng, tiêu đề cửa sổ riêng tư, email, thông tin đăng nhập hoặc token.

**Chưa đạt** trong phạm vi “báo cáo trung thực, bằng chứng khớp”. RR1, RR2 và RR4 còn mở. Kết quả 10/10 baseline PASS và nguyên nhân UNKNOWN được giữ nguyên.

## Kiểm lại lần 2

- **RR1 — Đã đóng.** Báo cáo quy hậu kiểm toàn cục cho điều phối viên, phân biệt quan sát ngay sau cleanup với lần ghi nhận lại lúc 15:54:40 UTC ngày 30/11/2026 và nêu giới hạn xác minh độc lập. Receipt lúc `2026-11-30T15:54:40.3663759Z` khớp cả năm nhóm hậu kiểm. Quan sát ngay sau cleanup là xác nhận của điều phối viên. [Receipt](firefox_native_repro_20261130_evidence/cleanup.json)
- **RR2 — Đã đóng.** Báo cáo quy kết quả SHA-256 của 39/39 HTTP response body cho điều phối viên và ghi rõ bảng hash từng response không còn lưu. Kiểm lại offline khớp 39/39 SHA-256 tệp trên đĩa theo manifest 17/11 và đủ 39/39 đường dẫn có HTTP 200 trong server log. [Receipt](firefox_native_repro_20261130_evidence/served-build.json)
- **RR4 — Đã đóng.** Hai Git ref `8c7b8ec` và `32de639` có cùng blob probe. Tính lại SHA-256 cho LF được `e1705bfb…ec36`, khớp provenance 17/11, và cho CRLF được `fdb794af…64a8`, khớp raw summary của invocation `0724c02b`. Báo cáo gán đúng cả hai. [Provenance 17/11](firefox_headed_input_20261117_evidence/driver-provenance.json)

**Đạt** trong phạm vi “báo cáo trung thực, bằng chứng khớp”. RR3 và RR5 đã đóng ở lượt trước. Kết quả 10/10 baseline PASS, nguyên nhân UNKNOWN. V2/V2b/BH-07/V8 chưa nghiệm thu.
