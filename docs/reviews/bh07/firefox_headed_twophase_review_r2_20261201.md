# BH-07 · Review độc lập R2 harness Firefox headed hai pha · 01/12/2026

**Chưa đạt trong phạm vi harness sau sửa vòng 1/2.** TP1, TP2 và TP4 (P1) còn mở. TP3, TP5, TP6 và TP7 đã đóng theo tiêu chí R1. Phát hiện mới gồm TP8 (P1) và TP9 (P2).

Phạm vi gồm hai script và handoff AGY chưa track trên nhánh `feat/bh07-completion-local`, HEAD `dba790898c827c4df709d9de978cc12f0acd97a9`. Mức P1 giữ theo R1: harness có thể khởi chạy thao tác ghi khi điều kiện bắt buộc chưa được xác nhận, hoặc ghi xuyên sang file ngoài dự kiến. [Review R1](firefox_headed_twophase_review_r1_20261201.md) · [Handoff AGY](firefox_headed_twophase_handoff_20261201.md)

## Đối chiếu TP1–TP7

| Mục | Trạng thái | Bằng chứng |
| --- | --- | --- |
| TP1 · P1 | **Còn mở** | Doccheck riêng chặn ca document đổi trước lúc kiểm, với 0 POST giả lập. Nếu document đổi sau doccheck, retry vẫn lấy time origin mới làm mốc và có thể gửi 1 POST. Harness chỉ đối chiếu lại với pha 1 sau khi driver trả kết quả. [Chuyển pha](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2313) · [Đối chiếu cuối pha](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2402) · [Driver](../../../scripts/bh07_browser/web_lifecycle_scenario.js#L610) |
| TP2 · P1 | **Còn mở** | Lock theo label và kiểm prepare SHA sau gate chặn một số thay đổi. Validator template trả boolean sau khi đọc retry JS, rồi resolver đọc đường dẫn lần nữa để lấy SHA. Probe PowerShell chạy đoạn chuyển tiếp nguyên bản với hai helper giả lập. Khi đổi file giữa hai lần đọc, byte được đối chiếu và byte được ghim khác nhau, `canProceedPhase2=true`. Gate Python cũng tự mở prepare log theo tên, nên hash sau gate chưa xác nhận chính byte Python đã đọc. [Đọc so template](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L523) · [Ghim SHA](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2221) · [Python đọc prepare log](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L54) |
| TP3 · P1 | **Đã đóng** | Phát lại probe R1 trên helper chung với ngân sách 500 ms vẫn cho `TimedOut=false` ở ca thoát 855 ms. Hai gate nay dùng helper riêng. Với ngân sách 1000 ms, cả hai ca đúng hạn (~16 ms) trả `TimedOut=false`, cả hai ca muộn (1204 và 1216 ms) trả `TimedOut=true` dù process giả lập exit 0. Validator xét timeout trước stdout và trả `GATE_TIMEOUT`. [Deadline](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L802) · [Validator](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L631) |
| TP4 · P1 | **Còn mở** | Guard từ chối hard link có sẵn. Hai log do wrapper ghi dùng file mới và move không ghi đè. Python vẫn mở `ownership.json`, `*-db.json` và `retry.js` theo tên để ghi sau khi guard đã kiểm xong. Probe NTFS cô lập xác nhận leaf vắng qua guard, hard link xuất hiện sau đó có link count 2, và thao tác ghi mô phỏng cập nhật cả file đích của link. Kiểm hậu gate không ngăn được lần ghi đó. [Guard](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L124) · [Ghi handoff](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L187) · [Ghi file trong gate](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L59) |
| TP5 · P2 | **Đã đóng** | Chạy phần validator sau parse cho cả `offline` và `completed`. Mỗi action từ chối 4 ca thiếu key, sai độ dài, sai giá trị và số dạng chuỗi. Cả hai đối chứng `[100000,100000]` qua và receipt lược `charges`. [Validator](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L724) |
| TP6 · P2 | **Đã đóng** | Scratch mang GUID riêng mỗi lần, ca CLI chạy trên bản sao trong scratch và nhánh dọn chỉ xóa scratch của lượt đó. Guard `OutDir` chạy trước tìm fixture. Đã đóng đường tạo/xóa fixture thật của R1. Phụ thuộc mới vào metadata fixture thật ghi tại TP9. [Scratch](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L14) · [Ca CLI](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L339) · [Dọn scratch](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L1938) · [OutDir](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1752) |
| TP7 · P2 | **Đã đóng** | Probe biểu thức receipt cho `not_measured` khi chưa thử đủ hai pha, `true` khi argv cùng session và `false` khi khác. Handoff mô tả đúng hai mode. Field này đo tên session trong argv. [Receipt](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2571) · [Handoff](firefox_headed_twophase_handoff_20261201.md#L39) |

**TP1 — Cách sửa.** Ràng buộc time origin đã xác thực của pha 1 vào driver retry. Kiểm ở đầu driver và ngay trước xác nhận. Thêm đối chứng đổi document sau doccheck trong khi màn tài chính vẫn hợp lệ, với số confirm/POST bằng 0.

**TP2 — Cách sửa.** Giữ nguyên prepare handoff qua lần đọc của gate. Tính SHA trên cùng buffer đã đối chiếu template và chỉ giao cho Playwright đúng bản đã xác minh. Thêm đối chứng đổi file sau đối chiếu template, trước lần ghim SHA, và đổi prepare log trong lần đọc của gate. Cả hai phải dừng trước retry.

**TP4 — Cách sửa.** Cô lập đường dẫn gate theo lượt chạy, hoặc sửa giao thức ghi của gate để file tạo mới và thao tác thay leaf không ghi xuyên alias. Kiểm ca alias xuất hiện sau preflight cho cả hai action, với nội dung file đối chứng giữ nguyên.

## Phát hiện mới

### TP8 · P1 · Mẫu foreground có thể hết hiệu lực trước lúc chạy retry

Ở mode `precondition`, wrapper lấy mẫu cửa sổ trước doccheck, vốn có timeout riêng tối đa 15 giây. Sau doccheck, wrapper dùng lại mẫu cũ để khởi chạy retry. Stage khởi chạy process trước khi lấy mẫu `during_probe` đầu tiên. Probe chạy đoạn chuyển pha nguyên bản với observer và stage giả lập. Khi foreground mất trong doccheck, stage retry vẫn được gọi với trạng thái hiện tại `foreground=false` và mẫu truyền vào `foreground=true`. Việc phát hiện mất foreground ở mẫu sau chỉ có thể đổi verdict sau khi driver đã được phép chạy. [Mẫu trước doccheck](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2289) · [Truyền mẫu cũ](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L2342) · [Thứ tự launch và lấy mẫu](../../../scripts/bh07_browser/firefox_headed_guarded_twophase.ps1#L1186)

**Cách sửa.** Làm mới PID và mẫu precondition sau doccheck, sát trước khi khởi chạy retry. Thêm control mất foreground hoặc bị che trong doccheck. Mode `precondition` phải trả `PHASE2_PRECONDITION_FAILED` và không gọi retry.

### TP9 · P2 · Control cô lập phụ thuộc vào fixture thật đứng yên

Suite liệt kê fixture thật ở đầu và cuối rồi bắt buộc hai danh sách tên, kích thước và mtime bằng nhau. Probe phát lại đúng biểu thức so sánh. Khi giả lập một lượt seed bên ngoài tạo một leaf hợp lệ giữa hai mốc, assertion chuyển từ true thành false dù workspace kiểm thử không ghi fixture thật. Handoff dòng 64 cũng mô tả suite hoàn toàn không đọc thư mục này. [Snapshot ban đầu](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L18) · [Assertion](../../../scripts/bh07_browser/firefox_headed_twophase_controls.ps1#L1573) · [Handoff](firefox_headed_twophase_handoff_20261201.md#L64)

**Cách sửa.** Đo bất biến trên fixture đối chứng trong scratch riêng, hoặc kiểm các đường dẫn ghi/xóa trực tiếp. Suite không nên phụ thuộc vào việc phiên khác có đang seed fixture thật.

## Kiểm chứng và NOT RUN

- Reviewer dùng Windows PowerShell 5.1 và Node. Tám script PowerShell có 0 lỗi AST và `node --check` cho template exit 0. Probe R1 cho mỗi handoff đúng một dòng JSON với đúng bộ khóa, bỏ canary ngoài hợp đồng và từ chối time origin khác ở validator cuối pha. Không in payload thô.
- Probe retry R1 phát lại nguyên nhánh JS. Đối chứng cùng document cho 1 POST giả lập và `ok:true`. Document mới với cùng request cho 1 POST trước khi validator PowerShell từ chối mốc mới. Document mới với request mới cho 1 POST trước lỗi lệch request. Probe mở rộng chạy doccheck JS thật trên page giả lập. Đổi document trước doccheck cho 0 POST. Đổi ngay sau doccheck cho 1 POST với cả hai biến thể request. Đây là đo thứ tự gọi trên mock.
- Log điều phối viên `.build/agy-logs/*-controls-tp2.log` ghi twophase **15/15**, guarded **23/23**, native **16/16**, 0 fail và exit 0 theo điều phối viên. Reviewer tự đếm dòng PASS và đối chiếu **18/18 mục SHA-256** với 10 file phân biệt trong working tree.
- **NOT RUN bởi reviewer** gồm chạy độc lập ba suite đầy đủ và mutant PowerShell 7. Cả ba lệnh `pwsh -NoProfile -File` bị từ chối khởi chạy với `Access is denied`.
- **NOT RUN trong lượt review** gồm Firefox headed hai pha ở cả hai mode, Playwright CLI/daemon thật, quan sát foreground/occlusion và xác minh đóng Firefox thật, `python -I lifecycle_fixture.py` thật, Docker/DB, exact-request/actor 0→1, chạy đồng thời trên fixture thật, Flutter analyze/test và runner DB tổng.

**Kết luận R2 · Chưa đạt.** Còn 4 P1 (TP1, TP2, TP4, TP8) và 1 P2 (TP9). Còn vòng sửa 2/2 theo giới hạn được giao. Runtime hai pha giữ **NOT RUN**. Toàn V2/V2b/BH-07/V8 vẫn chưa nghiệm thu.
