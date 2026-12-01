# BH-07/V8 — bảng quyết định rủi ro còn lại, 01/12/2026

**DỰ THẢO, CHƯA ĐƯỢC OWNER PHÊ DUYỆT.** Điều phối viên (Claude Code) soạn theo yêu cầu chủ dự án 01/12 ("Theo bước đề xuất 1-2"), từ [ma trận hiện hành](bh07_completion_status_20261110.md). Thay thế bản [10/11](bh07_v8_risk_decision_packet_20261110.md) về nội dung; bản 10/11 giữ nguyên làm lịch sử. Không điền người ký/ngày quyết định, không đổi NOT RUN/UNKNOWN thành PASS thay owner. Lệnh "tiếp tục", "chạy", hoặc ủy quyền chạy lệnh không phải quyết định trong bảng này.

## Thay đổi so với 10/11

- **V2 Web Firefox headed** có bằng chứng mới trên máy mới (01/12), đều do điều phối viên chạy, không phải QA độc lập: lifecycle 2 pha mặc định `precondition` PASS ([mục 6](machine_handoff_20261201.md), Codex Đạt sau NM1–NM6); `pref_off` PASS và `pref_off` khi bị che toàn phần PASS ([mục 7–8](machine_handoff_20261201.md), Codex Đạt sau PO1–PO2); **Firefox clipboard đo ở mức clipboard Windows** PASS cho `cohost_copy` và `guest_qr` ([bàn giao](firefox_os_clipboard_handoff_20261201.md), [review](firefox_os_clipboard_review_r1_20261201.md); các bản sửa cuối do Codex sửa trực tiếp, đang được AGY neon-high review độc lập phần sửa đó).
- **V2 Android**: chủ dự án 01/12 yêu cầu tạo máy Android ảo để kiểm môi trường Android (đảo lại quyết định dừng Android trước đây cho phạm vi emulator). Chưa có kết quả.
- V2b, V3, V5, V7: không có bằng chứng mới so với 10/11–17/11.

## Phạm vi khi owner chấp nhận

Nếu owner chấp nhận một cổng, phạm vi chỉ là nghiệm thu phần phát triển/kiểm chứng **Web local với dữ liệu thử**, sau khi core có independent PASS, mọi P0/P1/P2 đóng, không gate đã chạy nào FAIL và link/SHA/provenance nhất quán. Không phát hành native, không deploy/restore staging/production, không phục vụ dữ liệu vận hành thật, không mở pilot hay BH-08. V4 đã PASS local/staging-like, V5b đạt kế thừa, V6 ngoài phạm vi BH-07.

## Bảng quyết định

| Cổng | Hiện trạng | Lựa chọn A — đo tiếp (chi phí/điều kiện) | Lựa chọn B — chấp nhận rủi ro (giới hạn bắt buộc) | Quyết định owner |
|---|---|---|---|---|
| V2 Safari/iOS | NOT RUN; máy hiện tại là Windows | Cần máy macOS/iPhone hoặc dịch vụ thiết bị đám mây (có thể tốn phí); chạy matrix đọc/lifecycle/offline/copy/QR rồi review | Chỉ tuyên bố hỗ trợ Web đã đo (Edge, Firefox trên Windows); ghi Safari/iOS chưa kiểm; không cam kết người dùng iOS | **CHƯA PHÊ DUYỆT** |
| V2 Android | Smoke cũ do owner thao tác rồi dừng; emulator đang được dựng theo yêu cầu 01/12 | Chạy app trên emulator với stack local (`adb reverse`), matrix tương tự Web, review; không tốn phí | Chỉ Web; ghi Android chưa nghiệm thu | **CHƯA PHÊ DUYỆT** (đang đo bằng emulator) |
| V2 QA độc lập Web | Mọi runtime Firefox 01/12 do điều phối viên chạy | Một người/agent không tham gia sửa harness chạy lại lifecycle + clipboard trên máy này theo bàn giao | Chấp nhận bằng chứng do điều phối viên chạy kèm review Codex | **CHƯA PHÊ DUYỆT** |
| V2b phần chưa đo | Nhiều lát hẹp PASS (sentinel ID, instructions map values, listener Finance/Session/Club/BankAccount); whole-model/rendered fields UNKNOWN | Tiếp tục đo từng model/field; công sức lớn, giá trị giảm dần | Chỉ dữ liệu thử, profile riêng, không dùng chung actor trên máy có dữ liệu thật; đo thêm trước khi mở rộng | **CHƯA PHÊ DUYỆT** |
| V3 backup/PITR/retention/offsite | NOT RUN; staging gói 0 USD không có PITR | Bật PITR/add-on trả phí trên staging hoặc diễn tập backup/restore thủ công trên staging; cần owner duyệt chi phí | Chỉ dữ liệu thử tái tạo được; trước remote release phải có chính sách + drill managed restore | **CHƯA PHÊ DUYỆT** |
| V5 release/restore/deploy staging | NOT RUN | Diễn tập release + rollback bản Web trỏ vào staging (cần duyệt nơi host, cửa sổ, kế hoạch rollback; có thể 0 USD) | Không deploy/restore ngoài local; trước release cần ủy quyền riêng + smoke + RTO/RPO | **CHƯA PHÊ DUYỆT** |
| V7 tải thật/pilot | NOT RUN | Chốt workload/SLO/support, chạy load + rollback drill trên target được duyệt | Không mở pilot, không cam kết SLO | **CHƯA PHÊ DUYỆT** |

## Cách ghi nhận quyết định

Owner chọn rõ từng hàng: A (cung cấp môi trường/duyệt chi phí để đo), B (chấp nhận với đúng giới hạn ở hàng đó), hoặc từ chối. Ghi nguyên văn lời quyết định, thời điểm và phạm vi vào bản ban hành liên kết ma trận. Không dùng một chữ "đồng ý" chung cho mọi hàng. Quyết định chỉ được dùng ở bước chốt V8 khi đủ điều kiện ở mục "Phạm vi khi owner chấp nhận"; hiện chưa đủ.
