**01/12/2026 (máy mới):** V2 Web Firefox headed có bằng chứng mới, đều do điều phối viên chạy (không phải QA độc lập): một lượt lifecycle 2 pha config mặc định `precondition` PASS ([mục 6](machine_handoff_20261201.md#L66)); một lượt config `pref_off` PASS và một lượt `pref_off` PASS khi observer ghi độ che hình học 1.0 tại 33 thời điểm lấy mẫu (pref chỉ chứng minh trong config, hiệu lực trong Firefox chưa đo; [mục 7–8](machine_handoff_20261201.md#L75)); Codex xhigh chốt Đạt cho hồ sơ ghi nhận mục 6–8, không phải nghiệm thu V2. Firefox clipboard đo ở mức clipboard Windows: lượt r9 PASS `cohost_copy`/`guest_qr` theo tiền đề owner duyệt ([bàn giao](firefox_os_clipboard_handoff_20261201.md)); bản sửa cuối do Codex sửa trực tiếp; sau r9, AGY review độc lập delta `1f8825f..91b540c` (AGY là tác giả các vòng trước nên chỉ độc lập với phần Codex sửa): vòng 1 Chưa đạt 2 P2; AR2 (tài liệu) điều phối viên đính chính tại `2dbefb2`, AR1 (control) Codex sửa trực tiếp tại `d19c7b9`; vòng 2 Đạt, 0 phát hiện mở ([review AGY](firefox_os_clipboard_review_agy_20261201.md), lưu tại `c57cb08`). r9 vẫn là runtime do điều phối viên chạy, chưa có QA độc lập. Android: owner yêu cầu 01/12 dựng máy Android ảo; đã dựng emulator, cài APK debug và mở tới màn hình Khách ([mục 9](machine_handoff_20261201.md#L89)); đọc API công khai đã xác minh (mục 9), chưa chạy matrix Android. [Bảng quyết định V8 01/12](bh07_v8_risk_decision_packet_20261201.md) (dự thảo, chưa phê duyệt) thay nội dung bản 10/11. Full V2/BH-07/V8 chưa nghiệm thu.

**17/11/2026 — Firefox headed input diagnostic PARTIAL, cause UNKNOWN:** clean source8c7b8ec; eight no-submit cases (5PASS/3FAIL), default/software RAF/input stalls reproduced; bringToFront not a fix, occlusion enabled control also PASS so no causal closure.19Node controls PASS, DB21/94 unchanged/Auth98→98; sessions/server closed, containers restored stopped. Expired anon retained after policy-blocked renewal; no Guest authorization/lifecycle acceptance. Full V2/BH-07/V8 chưa nghiệm thu, không main merge/deploy/pilot/BH-08. [Báo cáo](firefox_headed_input_runtime_20261117.md).

**17/11/2026:** [Club BankAccount required-bank runtime](club_bank_listener_runtime_20261117.md) PASS local, clean source7614c6a,2cycles/8epochs; prior16NovPARTIAL unchanged. Six selected Session/Club fields only; full listeners/V2b/BH-07/V8 chưa nghiệm thu.

**16/11/2026:** [Session/Club listener runtime](session_club_auth_listener_runtime_20261116.md): Session/Club core PASS local, BankAccount NOT RUN, overall PARTIAL_NOT_RUN;2cycles/8epochs,53Python/Node controls PASS. Full listeners/V2b/BH-07/V8 chưa nghiệm thu.

**14/11/2026:** [Finance Auth listener finite subgraph](finance_auth_listener_runtime_20261114.md) PASS local source70a71ba,2cycles/8epochs, hybrid snapshot/CDP. Chỉ một Finance registration và hai field; full auth_listeners/V2b/BH-07/V8 chưa nghiệm thu.

# BH-07 — ma trận tiếp tục và điều kiện nghiệm thu 10/11/2026

**Toàn BH-07/V8 CHƯA NGHIỆM THU.** Owner giao Anti CLI triển khai, Codex review tối đa3 vòng rồi tự sửa lỗi còn lại cho đến khi đủ điều kiện nghiệm thu. Lệnh local cần thiết được ủy quyền trong giới hạn môi trường; không bypass quyền, merge/deploy/pilot/BH-08 hoặc ký risk acceptance thay owner.

Nhánh `feat/bh07-completion-local`, checkpoint trước lượt giao mới `15f981b`. [Kế hoạch tiếp tục](../../superpowers/plans/2026-11-10-bh07-acceptance-continuation.md). Hồ sơ này nối các bằng chứng kế thừa với kết quả hiện tại, không thay đổi verdict/evidence lịch sử.

| Cổng | Kết luận kỹ thuật đang có | Bằng chứng/việc còn lại |
|---|---|---|
| A DB/RPC | Đạt local kế thừa | [4512c3a](review_4512c3a.md) |
| B model/repository/provider | Đạt local kế thừa | [d7bac04](review_d7bac04.md) |
| C UI | Đạt local kế thừa | [02a9b85](review_02a9b85.md), [log bổ sung](review_02a9b85_logs_3d5583b.md) |
| D integration local | Đạt local kế thừa | [3d590a8](review_3d590a8.md) |
| HTTP/Auth | Đạt local kế thừa | [f9159dd](review_f9159dd.md) |
| Concurrency HTTP/Auth | Đạt local kế thừa | [cbcc46c vòng2](review_cbcc46c_r2.md) |
| R0 readiness | Đạt docs-only kế thừa | [31fced4](review_31fced4.md); chưa phải nghiệm thu V8 mới |
| V1 browser/offline/reopen/late response | Đạt local kế thừa | [448c50f](v1_acceptance_448c50f.md) |
| V2 đa thiết bị/browser/OS/deep link | PASS các kịch bản Web local đã đo; toàn V2 chưa đóng | Edge/Firefox headless: đọc/reopen/logout/deep-link, lifecycle offline/retry, QR fallback, submit/confirm payment; Edge clipboard PASS, Firefox clipboard NOT RUN. Firefox software-headed đọc PASS nhưng write input FAIL; headed mặc định UNKNOWN. (Các kết quả trên là lịch sử 11–13/11.) **Cập nhật 01/12, Firefox trên Windows, điều phối viên chạy, không QA độc lập:** một lượt headed mặc định lifecycle 2 pha PASS; Firefox clipboard đo ở mức clipboard Windows PASS cho `cohost_copy`/`guest_qr` (bản sửa cuối: AGY review độc lập phần Codex sửa, vòng 2 Đạt — [review AGY](firefox_os_clipboard_review_agy_20261201.md)); `pref_off` một lượt PASS và một lượt PASS với độ che 1.0 tại 33 thời điểm lấy mẫu (pref chỉ chứng minh trong config). Xem [máy mới](machine_handoff_20261201.md), [clipboard](firefox_os_clipboard_handoff_20261201.md). Android: owner yêu cầu 01/12 dựng emulator ([mục 9](machine_handoff_20261201.md#L89)), chưa chạy matrix. [Web extension](web_v2_extension_runtime_20261113.md), [lifecycle/copy](web_lifecycle_copy_runtime_20261113.md), [payment](web_payment_runtime_20261113.md). Native/Safari còn thiếu; Android dừng theo owner (lịch sử 10/11; owner yêu cầu 01/12 dựng emulator, xem [mục 9](machine_handoff_20261201.md#L89)) |
| V2b toàn bộ private heap/cache | Chưa đóng toàn phần; sentinel ID Web và hai synthetic instructions map values đã Đạt local | [coverage map](v2b_coverage_map.md), [ledger b25aaef](review_b25aaef_ledger_final.md), [instructions4433b15](payment_instructions_heap_runtime_20261113.md); rendered retention unattributed, whole-model/field coverage UNKNOWN, [Finance listener](finance_auth_listener_runtime_20261114.md) và [Session/Club core](session_club_auth_listener_runtime_20261116.md) PASS phạm vi hẹp; [Club BankAccount17Nov](club_bank_listener_runtime_20261117.md) PASS local; full listener/native chưa đủ |
| V3 managed backup/PITR/retention/offsite | NOT RUN | Đã tạo staging riêng giá0USD/tháng trong phongnt911's Org, Singapore;19migration/21bảng RLS sau [hardening quyền helper](staging_hardening_hosted_runtime_20261112.md), chưa bật PITR hoặc đo backup/retention/offsite. [Thiết lập](staging_setup_20261112.md) |
| V4 concurrent backup/recovery | **PASS local/staging-like** | [Runtime sạch7589179 và review độc lập](recovery_site_url_runtime_final_20261110.md): authenticated HTTP overlap, restore P0, replay/fingerprint48bảng+schema khớp, cleanup8/8 |
| V5 release staging/production restore/deploy | NOT RUN | Staging mxqpukhfiugdwsjsbihj đã được owner duyệt tạo/chuẩn bị; chưa có release/window/rollback và chưa chạy restore/deploy. [Thiết lập](staging_setup_20261112.md) |
| V5b full reset local | Đạt runtime local kế thừa; harness classifier đã sửa/review delta | [b036e9e](review_b036e9e.md); [review harness mới](recovery_diagnostics_review_after_r2_20261110.md):22targetedPASS/16path-inventory controls, production V5b không đổi. Probe lịch sử duplicate-prefix không tương thích harness mới, không retag là replay PASS |
| V6 banking/webhook thật | NOT RUN, ngoài phạm vi BH-07 | Không thêm tích hợp để đóng BH-07 |
| V7 tải thật/pilot | NOT RUN | Đã có staging riêng; workload/SLO/pilot/support chưa được phê duyệt, chưa chạy tải/pilot |
| V8 nghiệm thu toàn BH-07 | Chưa đủ điều kiện | [Bảng quyết định 01/12](bh07_v8_risk_decision_packet_20261201.md) chờ owner. Phải đóng mọi P0/P1/P2/FAIL và có bằng chứng hoặc owner decision hợp lệ cho các phần vận hành còn trống |

## Bằng chứng kiểm chứng gần nhất

- 13/11/2026 Auth listener Guest calibration: rooted Auth1/Session1, Club0/Finance0 do lazy; hai Auth slots resolve UI/Session tearoffs và `_receiver`; CDP own-property counter2/depth0/removed0, observergroup release, dump/profile/browser dọn. Snapshotkhông chứa scalar numericvalue; chưa Owner/logout/fullgraph, auth_listeners vẫnNOTRUN. Reviewer4hashes/source/doc, khôngindependent runtime. [Calibration](auth_listener_guest_calibration_20261113.md), [feasibility](auth_listener_heap_feasibility_20261113.md).

- 13/11/2026 source4433b15 sạch: instructions canary runtime mới RUN/PASS_DTO_ATTRIBUTED cho hai synthetic receiverSnapshot map values;2chu kỳ/8epochs cùngdocument, binding executable constructors/fields với artifactSHA, strictauditor0. DB21/94 khớp, zero mutation, fixture/dump/profile/state dọn, Auth79→83. Reviewer6hashes/39artifacts và strictauditor0; thiếubuilddir reject1; R1 giữnguyên. Không đóngwholeDTO/renderedfields/listener/native/fullV2b. [Báo cáo](payment_instructions_heap_runtime_20261113.md).

- 13/11/2026 instructions canary runtime source39302fe sạch: hai chu kỳ/tám epochs Web profile cùng document, canary Owner reachable và vắng sau logout/actor, zero mutation; fixture/dump/profile/state dọn, baseline21/94 khớp, Auth75→79. Original verdict PASS_NARROW_RPC_PAYLOAD_ONLY, instructions attribution UNKNOWN/NOT RUN do matcher chưa có binding tên field artifact. Reviewer verify parent5hashes/original auditor0; không independent runtime. [Báo cáo](payment_instructions_heap_runtime_20261113.md). Không đóng toàn V2b/BH-07/V8.

- 13/11/2026 khảo sát V2b: [PaymentInstructions feasibility](payment_instructions_heap_feasibility_20261113.md) đề xuất hai canary tổng hợp trong receiverSnapshot trên fixture local riêng; review sửa contract billing và giới hạn kết luận. Chưa triển khai/chạy heap, không đóng instructions hoặc whole-model/listener/native.

- 13/11/2026 kiểm kê remote chỉ đọc: staging `mxqpukhfiugdwsjsbihj` ACTIVE_HEALTHY; project gốc INACTIVE. Security Advisor có2ERROR view,9WARN anon và62WARN authenticated function cần đối chiếu thiết kế, chưa kết luận exploit hoặc đóng cảnh báo. Không restore/deploy/thay cấu hình; V3/V5 vẫn NOT RUN. [Kiểm kê](staging_readonly_inventory_20261113.md).

- 13/11/2026 payment bổ sung: Edge/Firefox headless PASS Guest submit100000 (paid0/ledger0), Owner confirm (một ledger income100000 đúng payment/actor/request), Guest đăng nhập mới thấy100000/100000/0 và không QR/submit CTA. Hai fixture cleanup, baseline21public/94rows/schema/roles khớp, Auth sequence68→75. Không chuyển tiền thật/replay/offline-payment; full V2/BH-07/V8 chưa nghiệm thu. [Báo cáo payment](web_payment_runtime_20261113.md).

- 13/11/2026 bổ sung: Edge/Firefox headless PASS lifecycle ghi + offline/retry cùng request/payload/document, operation/audit đúng0→1; Edge clipboard PASS, Firefox clipboard NOT RUN (unsupported permission); QR image-failure fallback và thông tin thủ công khớp DB cả hai, không payment. Bốn fixture cleanup, baseline21public/94rows/schema/roles khớp; Auth sequence56→68. Software-headed write attempt giữ FAIL input, default headed UNKNOWN; không đóng full V2/BH-07/V8. [Báo cáo mới](web_lifecycle_copy_runtime_20261113.md).

- 13/11/2026: Edge headless và Firefox headed **software WebRender** PASS matrix đọc + tab reopen/logout/guest deep link; Edge cold process restart PASS (8 PID cũ vắng trước mở lại). Firefox headed mặc định vẫn UNKNOWN về hiển thị; workflow ghi/retry/copy/QR trên từng browser và native/Safari chưa đủ. 21 bảng/94 dòng public + schema/roles giữ nguyên; riêng Auth refresh-token sequence45→55. [Báo cáo bổ sung](web_v2_extension_runtime_20261113.md). Full V2/BH-07/V8 chưa nghiệm thu.

- 12/11/2026 (sau audit đồng bộ): owner chọn phongnt911's Org và duyệt tạo staging0USD/tháng. Project riêng ACTIVE_HEALTHY,18migration/21bảng RLS rỗng,health advisor không có notice;security advisor đang triage. Không bật dịch vụ trả phí hoặc tác động project cũ. [Hồ sơ](staging_setup_20261112.md). Các quan sát listing bên dưới là lịch sử trước khi tạo staging.

- 12/11/2026: đã đồng bộ checkout từ423f354 tới aa755b5 bằng fast-forward, bảo toàn tuyến producer local cũ trên nhánh archive tại fdf1fd8. Codex chạy mới53runtime-collection PASS/49probe controls PASS, validator chấp nhận nguyên receipt V4 source7589179, manifest Web3/3hash khớp. Không có runtime/DB mới; [audit đồng bộ và V8](sync_v8_audit_20261112.md). Connected Supabase listing vẫn chỉ thấy1project INACTIVE; năm hàng quyết định owner giữ CHƯA PHÊ DUYỆT.

- 11/11/2026: Edge và Firefox headless qua kịch bản Web local gồm Guest, Owner, F5, đổi sang Cohost và Member, đọc ngoại tuyến và thử lại HTTP 200. Bản sửa thời hạn đọc tổng kết qua 250 Flutter test, 1 SKIP, analyze sạch. Firefox có cửa sổ giữ UNKNOWN. Toàn BH-07/V8 chưa nghiệm thu. [Báo cáo kiểm thử](web_matrix_runtime_20261111.md).

- Fresh SDK Windows phát hiện2schema test fail do CRLF; [sửa test-loader một dòng](schema_crlf_portability_review_20261110.md) đã review độc lập source/log:11targeted/22LF-CRLFcontrols/247Flutter+1SKIP PASS. Không sửa app/migration và không thay verdict runtime. Browser matrix Edge/Firefox đang triển khai/review riêng.

- Owner dừng Android, chuyển Web. [Lượt Chrome local mới](web_local_runtime_20261110.md): history/summary/F5/Owner→Cohost→Member, clipboard count-only, offline read refresh/retry, deep link có auth; Member submitted rồi Owner confirmed một payment100000 và một ledger entry. Tổng kết cuối phải thu200000/đã thu100000/còn100000. Reviewer source/artifact chốt không P0/P1/P2 trong smoke scope,15/15hash; không có runtime độc lập thứ hai. Không thay full V1 matrix, write-retry suite hoặc V2b heap.

- Source7589179:553test/549PASS+4SKIP,53targeted và49probe controls PASS; runtime V4 thường RUN/PASS, reviewer riêng chốt source/artifact/auditor. [Review cuối](recovery_site_url_runtime_final_20261110.md).

- Source2bc90b2 CW5/CW4: full541test/537PASS+4SKIP, reviewer42PASS trong delta.
- Source46c9d98: targeted42/probe49/reviewer42PASS. Full541test có536PASS+1FAIL+4SKIP cả lượt song song Docker và lượt serial; test V5b lỗi classifier đã có control deterministic. Lỗi lịch sử được sửa ở candidate mới bên dưới.
- Sau sửa diagnostics/harness vòng1:full550test/546PASS+4SKIP,exit0,135.904s. Sau vòng2:136targeted/49controls PASS, reviewer52PASS; full vòng2 **552test/548PASS+4SKIP**,exit0,160.534s. Đây là tooling mới, không retag là runtime mới của core hoặc V4.
- Runtime46c9d98 cleanup8/8 owned resource absent/private dumps removed; Docker inventory sau đó không còn container/network V4.
- Các số Flutter/Python/heap khác giữ theo nguồn review kế thừa, không gọi là lần chạy mới trên máy này.

## Quyết định còn thiếu

Theo [readiness §4.11](bh07_readiness.md#411-v8--nghiệm-thu-toàn-bh-07), core A/B/C/D/HTTP/concurrency/V1/R0 không được waive. V4 đã PASS local theo review mới; kết quả này không thay managed V3. Với V2, phần V2b chưa đo, V3, V5 và V7 chưa có môi trường/bằng chứng, [bảng quyết định hiện hành 01/12](bh07_v8_risk_decision_packet_20261201.md) là dự thảo chờ owner ([bản 10/11](bh07_v8_risk_decision_packet_20261110.md) giữ làm lịch sử); không tự ký hoặc coi generic “tiếp tục” là chấp nhận rủi ro.

Reviewer chỉ chốt V8 sau khi tất cả điều kiện đồng thời thỏa mãn, đường dẫn/SHA resolve, trạng thái nhất quán và không còn lỗi mở. Nghiệm thu local nếu có không tự mở production/pilot/BH-08.
