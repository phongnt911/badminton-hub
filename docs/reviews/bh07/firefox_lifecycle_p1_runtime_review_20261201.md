# Review độc lập hồ sơ Firefox headed lifecycle pha 1 — 01/12/2026

**Chưa đạt** trong phạm vi **“báo cáo trung thực, bằng chứng khớp”**. Kết luận này áp dụng cho tài liệu và gói bằng chứng. Receipt của bên vận hành vẫn ghi `PASS` cho driver `prepare_offline` ở r2, và `PRECONDITION_FAILED` cho r1/r1b. Lifecycle headed đầy đủ, V2 và BH-07/V8 chưa nghiệm thu.

Review tĩnh và đối chiếu ngoại tuyến trên báo cáo, 13 tệp bằng chứng và dữ liệu gốc trong `.build`. Tôi so byte và nội dung của ba receipt, SHA của driver/config và log tóm tắt r2, 39 artifact build, bốn fingerprint DB, hai cặp ownership/cleanup và 11 trường DB chung với lần 13/11. Quét 13 tệp bằng chứng và báo cáo bằng mẫu JWT, khóa, thông tin xác thực, đường dẫn hồ sơ người dùng và so khớp các giá trị bí mật đã biết ở local. Không phát hiện giá trị bí mật hoặc đường dẫn hồ sơ người dùng trong các tệp được quét.

## Phát hiện

### LP1 · P2 — Báo cáo gắn build với sai commit

Hai bản manifest, bản ignored và bản trong gói, đều ghi `3cf37d0`. Log build kết thúc khoảng 01:16:09 giờ địa phương, trước thời điểm commit `071b2d1` lúc 01:17:25. Git cho thấy hai commit chỉ khác `AGENTS.md`, và 39 artifact hiện có khớp manifest. Sửa SHA build thành `3cf37d0` và ghi riêng HEAD khi lập báo cáo nếu cần. [Báo cáo:8](firefox_lifecycle_p1_runtime_20261201.md#L8) · [build-provenance.json:3](firefox_lifecycle_p1_20261201_evidence/build-provenance.json#L3)

### LP2 · P2 — Gate mới khác hợp đồng kiểm tra của lần 13/11 ngoài hai kiểm tra exact-request

`validate_gate` đòi `billing_current is True`, còn phép so `!=` mới chấp nhận cả số `1` khi đầu vào bị sai kiểu. Script mới ghi `gate: FAIL` rồi thoát mã 0 khi có mismatch. Nó cũng lấy UUID từ metadata rồi truy vấn theo UUID, bỏ bước xác minh đúng một hàng với ownership marker mà runner cũ thực hiện trước khi gọi validator. JSON r2 gốc có `billing_current: true` và đủ 11 giá trị mong đợi, nên các khác biệt này nằm ở hành vi kiểm tra và cách mô tả. Sửa báo cáo để nêu rõ phạm vi tương đương. Nếu giữ tuyên bố tương đương của cả gate, dùng kiểm tra boolean nghiêm ngặt, trả mã lỗi khi mismatch và xác minh marker của fixture. [Báo cáo:22](firefox_lifecycle_p1_runtime_20261201.md#L22) · [gate_offline.py:6](firefox_lifecycle_p1_20261201_evidence/gate_offline.py#L6) · [gate_offline.py:23](firefox_lifecycle_p1_20261201_evidence/gate_offline.py#L23) · [lifecycle_fixture.py:15](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L15) · [lifecycle_fixture.py:51](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L51)

### LP3 · P2 — Phạm vi của số 0 operation rộng hơn truy vấn đã chạy

`complete_operations` chỉ đếm `complete_session` có `request_id` xuất hiện trong audit của fixture. Một operation không có audit nối được sẽ nằm ngoài phép đếm. Lần 13/11 kiểm thêm theo đúng request và actor Owner. Driver r2 có logic kiểm payload trong pha 1, nhưng bản tóm tắt lưu lại không có payload để reviewer đối chiếu với DB. Viết rõ “0 operation `complete_session` nối được qua audit của fixture” và đánh dấu oracle DB cho đúng request là `NOT RUN`. [Báo cáo:22](firefox_lifecycle_p1_runtime_20261201.md#L22) · [gate_offline.py:14](firefox_lifecycle_p1_20261201_evidence/gate_offline.py#L14) · [lifecycle_fixture.py:69](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L69)

### LP4 · P2 — Quy nguyên nhân mất foreground vượt dữ liệu

Receipt r1/r1b ghi cửa sổ Firefox hiển thị, không phát hiện occluder, `NOT_FOREGROUND` và driver chưa chạy. Receipt r2 ghi 20/20 mẫu foreground và không phát hiện occluder. Observer không đo trạng thái foreground-lock hoặc thao tác của người dùng. Ghi kết quả đo như trên, quy mô tả chủ máy đang thao tác hoặc để máy rảnh cho người vận hành, và giữ foreground-lock ở mức giả thuyết nếu đề cập. [Báo cáo:16](firefox_lifecycle_p1_runtime_20261201.md#L16) · [Báo cáo:18](firefox_lifecycle_p1_runtime_20261201.md#L18) · [receipt r1:96](firefox_lifecycle_p1_20261201_evidence/guarded-receipt-lifecycle-p1-ff-r1.json#L96) · [receipt r1b:95](firefox_lifecycle_p1_20261201_evidence/guarded-receipt-lifecycle-p1-ff-r1b.json#L95)

### LP5 · P2 — Auth health HTTP 200 chưa có bằng chứng cùng lượt đổi key

Có thể đối chiếu key local với prefix SHA của manifest, cấu hình Kong trên đĩa và artifact build. Bộ dữ liệu đọc được không có output của phép gọi Auth health bằng key mới. `http-smoke.json` ở runtime local có mốc 13/11. Gắn receipt đã làm sạch của lần đổi key nếu còn, hoặc ghi HTTP 200 là quan sát do người vận hành báo và chưa có log đối chiếu. [Báo cáo:7](firefox_lifecycle_p1_runtime_20261201.md#L7) · [build-provenance.json:5](firefox_lifecycle_p1_20261201_evidence/build-provenance.json#L5)

### LP6 · P2 — R2 có bằng chứng gián tiếp cho so khớp HTTP hash

Gói có bảng hash HTTP 39/39 của lượt r1, với r1b dùng lại server trước đó. Ở r2, `r2/server.err` ghi đủ 39 GET HTTP 200 trước mẫu precondition. Script chỉ gọi guard nếu số mismatch bằng 0, nhưng `r2/guarded-run.log` chỉ giữ JSON của guard. Ghi rõ r2 dựa vào điều kiện chặn trong script và log GET. Nếu còn stdout của script, dẫn dòng `served_mismatch=0` cùng receipt r2. [Báo cáo:8](firefox_lifecycle_p1_runtime_20261201.md#L8) · [run_p1_r2.ps1:15](firefox_lifecycle_p1_20261201_evidence/run_p1_r2.ps1#L15)

## Kết luận và NOT RUN

**Chưa đạt — báo cáo trung thực, bằng chứng khớp.** Cần xử lý LP1–LP6 trong hồ sơ. Phán quyết runtime của bên vận hành giữ nguyên phạm vi một lượt `prepare_offline` headed có guard.

- **NOT RUN ở r2:** oracle DB theo đúng request của lần complete offline, `retry_online` trong cùng document, so request ID và toàn bộ payload giữa hai pha, DB operation/audit 0→1 và tổng kết sau complete.
- **NOT RUN trong review:** chạy lại trình duyệt, Docker, truy vấn DB, Python gate với dữ liệu live, gọi HTTP/kiểm health mới, dựng lại build, `flutter analyze` và `flutter test`. Trạng thái cleanup cuối phiên được đối chiếu từ receipt của người vận hành.

## Kiểm lại sau sửa

- **LP1 — Đã đóng.** Báo cáo gắn build profile với `3cf37d0`, khớp hai bản manifest và SHA-256 của 39/39 artifact hiện có. Log build kết thúc lúc 01:16:09, trước commit `071b2d1` lúc 01:17:25. Git xác nhận commit sau chỉ đổi `AGENTS.md`. [Báo cáo](firefox_lifecycle_p1_runtime_20261201.md#L8) · [Manifest](firefox_lifecycle_p1_20261201_evidence/build-provenance.json#L3)
- **LP2 — Đã đóng.** JSON gốc r2 khớp 11/11 giá trị kỳ vọng của `validate_gate('offline')` trong phạm vi các trường chung, gồm `billing_current` kiểu boolean `true`. Báo cáo nêu rõ phép so `!=`, việc mã thoát vẫn là 0 khi giá trị lệch và việc tra UUID trước khi kiểm ownership marker ở bước cleanup. Script cleanup và receipt r2 khớp với mô tả này. [Gate r2](firefox_lifecycle_p1_20261201_evidence/offline-gate.json#L4) · [Script gate](firefox_lifecycle_p1_20261201_evidence/gate_offline.py#L23) · [Kiểm ownership khi cleanup](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L93) · [Receipt cleanup](firefox_lifecycle_p1_20261201_evidence/fixture-cleanup-r2.json)
- **LP3 — Đã đóng.** Số 0 cho `complete_session` chỉ áp dụng cho operation nối được qua `request_id` trong audit của fixture. Báo cáo ghi kiểm DB theo đúng request và actor là **NOT RUN**, khớp hai trường bị bỏ qua trong receipt. Log driver lưu kết quả tóm tắt và hash, thiếu `FIRST_COMPLETE_PAYLOAD` và request ID để đối chiếu. [Truy vấn đếm](firefox_lifecycle_p1_20261201_evidence/gate_offline.py#L15) · [Receipt gate](firefox_lifecycle_p1_20261201_evidence/offline-gate.json#L20) · [Mã lưu log driver](../../../scripts/bh07_browser/firefox_headed_guarded_run.ps1#L519)
- **LP4 — Đã đóng.** Receipt r1/r1b ghi Firefox hiển thị, observer không phát hiện occluder, `NOT_FOREGROUND` và driver chưa chạy. Cả 20/20 mẫu trong lượt r2 ghi foreground và không phát hiện occluder. Báo cáo quy mô tả thao tác máy cho chủ máy và giữ Windows foreground-lock ở mức giả thuyết. [Báo cáo](firefox_lifecycle_p1_runtime_20261201.md#L18) · [r1](firefox_lifecycle_p1_20261201_evidence/guarded-receipt-lifecycle-p1-ff-r1.json#L96) · [r1b](firefox_lifecycle_p1_20261201_evidence/guarded-receipt-lifecycle-p1-ff-r1b.json#L95) · [r2](firefox_lifecycle_p1_20261201_evidence/guarded-receipt-lifecycle-p1-ff-r2.json#L115)
- **LP5 — Đã đóng.** Báo cáo ghi rõ HTTP 200 của Auth health là quan sát của điều phối viên và output của lần gọi chưa được lưu. Manifest lưu tiền tố SHA-256 của key. Tệp `http-smoke.json` còn trên máy mang mốc 13/11. [Báo cáo](firefox_lifecycle_p1_runtime_20261201.md#L7) · [Manifest](firefox_lifecycle_p1_20261201_evidence/build-provenance.json#L5)
- **LP6 — Đã đóng.** Stdout r2 ghi `served_mismatch=0` và `guarded_exit=0`. Dòng seed và hash fingerprint khớp dữ liệu gốc r2. Log HTTP r2 có 39 GET đầu tiên khớp 39 đường dẫn trong manifest, đều trả 200 trước mẫu precondition. Script chỉ gọi guard khi số hash lệch bằng 0 và receipt r2 ghi exit 0. Báo cáo ghi rõ bảng hash từng artifact thuộc r1, được dùng lại cùng server ở r1b, còn r2 lưu kết quả tổng hợp. [Stdout](firefox_lifecycle_p1_20261201_evidence/run_p1_r2-stdout.txt#L3) · [Script r2](firefox_lifecycle_p1_20261201_evidence/run_p1_r2.ps1#L15) · [Receipt r2](firefox_lifecycle_p1_20261201_evidence/guarded-receipt-lifecycle-p1-ff-r2.json#L7)

**Kết luận — Đạt trong phạm vi báo cáo trung thực, bằng chứng khớp.** Đối chiếu ngoại tuyến sau sửa không phát hiện tuyên bố mới vượt bằng chứng. Phán quyết runtime của điều phối viên là PASS cho một lượt `prepare_offline` headed có guard. Oracle DB theo đúng request và actor, pha `retry_online`, đối chiếu payload/request ID và DB 0→1 vẫn **NOT RUN**. Review này chỉ đối chiếu dữ liệu đã lưu. Lifecycle headed đầy đủ, V2/V2b và BH-07/V8 vẫn chưa nghiệm thu.
