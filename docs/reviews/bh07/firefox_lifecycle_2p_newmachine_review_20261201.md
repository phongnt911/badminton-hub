# Review độc lập ghi nhận Firefox lifecycle hai pha trên máy mới — 01/12/2026

**Vòng 3 tại `06185c5` — Đạt trong phạm vi ghi nhận ở mục 6.** NM6 đã đóng sau khi đối chiếu bốn log với file cục bộ đã rà ở vòng 2 và kiểm các liên kết từ tree. Còn mở 0 P0, 0 P1, 0 P2. Receipt xác nhận **PASS, exit 0** cho một lượt Firefox headed mặc định ở chế độ `precondition`.

## Phạm vi và SHA

Review mục 6 trên nhánh `feat/bh07-completion-local`, HEAD `9a72475`, cùng delta dựng stack `bd9571e` và ghi nhận controls `7a03068`. Provenance ghi source build `7a03068`. Mốc so app là `3cf37d0`, mốc so byte harness là `2266d52`. Lượt `firefox-r1`, invocation `28334fd3545d`, do Claude Code điều phối lúc 11:17 giờ Việt Nam ngày 01/12/2026. Codex đối chiếu độc lập tài liệu, mã và artifact cục bộ từ lượt đó. [Mục 6](machine_handoff_20261201.md#L66) · [Báo cáo máy cũ](firefox_lifecycle_2p_runtime_20261201.md) · [Review máy cũ](firefox_lifecycle_2p_runtime_review_20261201.md)

## Lệnh đã chạy và kết quả

| Lệnh hoặc phép kiểm tự chạy | Kết quả |
|---|---|
| `git status --short --branch`, `git log --oneline -5`, `git rev-parse HEAD 9a72475 bd9571e 7a03068 3cf37d0 2266d52`, `git show --stat --oneline 9a72475 bd9571e 7a03068` | Đúng nhánh và HEAD. `9a72475` và `7a03068` chỉ sửa bàn giao. `bd9571e` sửa bàn giao và script setup. |
| `git diff 3cf37d0 7a03068 -- lib pubspec.yaml pubspec.lock web \| wc -l`, đối chiếu thêm bằng `git diff --numstat` với cùng phạm vi | 0 dòng, danh sách thay đổi rỗng. |
| `git diff --stat 2266d52 7a03068 -- scripts/bh07_browser docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py`, `git show <SHA>:<path>`, `git hash-object --no-filters <path>` và `python -I -c` với `hashlib.sha256` | Diff rỗng. File hiện tại của harness, fixture, observer, common và driver khớp byte blob ở `2266d52`, `7a03068` và `9a72475`. SHA-256 harness `059e75d57a3e…`, fixture `f3e319e72ca1…`, observer `88e7c1721fdc…`, common `ba38388b21ea…`. |
| `python -I -c` đọc JSON/log, so SHA-256 trên byte và so dữ liệu | Log harness bằng receipt theo JSON. Hai hash gate log, hai hash stdout gate tái dựng, hai hash driver log và hai hash driver đều khớp receipt. Sáu file gate cô lập khớp byte bản dùng chung. Build trên đĩa, provenance và hash HTTP khớp 39/39. Diff fingerprint đệ quy có đúng một giá trị đổi. |
| `git show bd9571e -- <setup-script>`, `git diff --check bd9571e^ bd9571e -- <setup-script>`, `python -I -c` dùng `ast.parse` và `compile(..., 'exec')` trong bộ nhớ | Diff check và compile exit 0. AST xác nhận bản cha thiếu hai phép gán `out`/`private`, bản sửa có cả hai và thêm đúng một chỗ ghi `flutter-local.json`. |
| `git check-ignore -v`, `git ls-files -- <các đường dẫn bằng chứng thô>` và quét mục 6 bằng `python -I -c` | Ba nhánh bằng chứng thô thuộc quy tắc `.build/` và có 0 file được Git theo dõi. Mục 6 có 0 kết quả cho mẫu UUID/JWT/thông tin xác thực và 0 lần xuất hiện các giá trị fixture hoặc khóa đã dùng để đối chiếu. |

## Bảng kiểm rủi ro

| # | Đối chiếu | Kết quả |
|---|---|---|
| 1 | Receipt, phiên và observer | **Khớp.** `PASS`, exit 0, `both_phases_attempted=true`, `same_session_for_phases=true`. Open, hai lần run-code và close có cùng đối số phiên. Cả hai pha và hai gate đều attempted, pha PASS, gate `gate_ok=true` và exit 0. `invalid_reasons=[]`, `cleanup_ok=true`, close exit 0. Cấu hình Firefox có `headless=false`, mode `precondition`. Có 24 + 5 mẫu trong hai lần chạy driver, 2 mẫu precondition và 2 mẫu sau driver. Cả 33 mẫu đủ dữ liệu, foreground, không phát hiện occluder, iconic hay cloaked. Kết quả áp dụng tại các thời điểm lấy mẫu. |
| 2 | Gate offline và completed | **Số liệu khớp, cần nêu phạm vi đếm (NM2).** `in_progress` v2 → `completed` v3. Hai số đếm completion và hai số đếm exact-request đều từ 0 lên 1. Mỗi gate có 2 charge × 100.000 đồng, payment 0. Hai gate gọi `python -I` với fixture gốc. Chuỗi đối chiếu gồm payload ba khóa của prepare, hash trong receipt, request ID trong ownership và payload nhúng trong retry driver. Log retry xác nhận cùng `document_time_origin`, `full_payload_same=true`, `request_id_same=true`, RPC 200. Log retry ghi cờ so sánh, còn payload HTTP pha 2 được xác nhận qua oracle của driver. [SQL và oracle của fixture](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L63) |
| 3 | Cleanup và fingerprint | **Số liệu khớp, quy nguyên nhân vượt bằng chứng (NM1, NM2).** `created`, `removed`, `verified_absent` đều true, 7/7 số đếm fixture bằng 0. Hash mã buổi trong cleanup khớp ownership và receipt. Baseline sau seed bằng fingerprint trước chạy, hash JSON chuẩn hóa bắt đầu bằng `aabc8a9f169c`. Hai mốc đều 21 bảng public/75 hàng, cùng hash từng bảng, hash schema và 6 bản ghi thuộc tính role. Chênh lệch duy nhất là `auth.refresh_tokens_id_seq.last_value` từ `null` lên `1`. [Mã thu fingerprint](../../../scripts/bh07_appheap/disposable_instructions_fixture.py#L173) · [Truy vấn cleanup](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L93) |
| 4 | Provenance và anon | **Khớp trong hồ sơ.** Provenance ghi mode `profile` và đầy đủ SHA của `7a03068`. Diff app theo phạm vi được giao có 0 dòng. 39/39 SHA-256 của file `build/web` khớp provenance và bảng hash phục vụ. 39 GET đầu khớp danh mục artifact và đều HTTP 200. SHA-256 rút gọn của anon trong cấu hình Flutter và Kong khớp `fb035c7f0f94`. Bundle trên đĩa chứa đúng giá trị đã đối chiếu. Các kiểm tra này xác thực artifact và cấu hình lưu tại máy. |
| 5 | Byte harness, fixture, observer và controls | **Khớp ở Git và file hiện có, thiếu xác nhận từ đầu ra controls máy mới (NM3).** Hash đầy đủ của harness khớp bàn giao đã review, fixture khớp manifest, observer/common khớp hash lịch sử và tiền tố ghi tại mục 6. Receipt r1 chứa hash của config, driver, handoff log và gate log đã đối chiếu, còn hash cho chính harness, observer và fixture không xuất hiện. [Hash harness](firefox_headed_twophase_handoff_20261201.md#L12) · [Manifest fixture](web_lifecycle_copy_20261113_evidence/manifest.json#L21) · [Hash controls lịch sử](firefox_headed_guarded_handoff_20261130.md#L150) |
| 6 | Chuyển thể wrapper và Docker | **Khai phần lớn, thiếu điều kiện stack có sẵn (NM5).** Đổi thư mục/nhãn, dùng fingerprint trong bàn giao và provenance tạo riêng cho máy mới. File fingerprint trên máy mới trùng byte bản `fp.py` tham chiếu máy cũ. Wrapper bỏ khởi động, chờ sẵn sàng và dừng stack. Cả 4 container ban đầu đã `running`. Tệp Docker tại đường dẫn cố định tồn tại, SHA-256 bằng tệp Docker từ PATH và có chuỗi phiên bản `29.10.1`. Gate r1 chạy qua fixture giữ nguyên byte. Các khác biệt này giới hạn cách dựng lại môi trường. Kết quả hai gate và cleanup fixture có bằng chứng riêng. [Wrapper máy cũ](firefox_lifecycle_2p_20261201_evidence/run_2p_r3.ps1) · [Đường dẫn fixture](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L7) |
| 7 | Delta setup `bd9571e` | **Sửa đúng và tối thiểu.** Tách comment để khôi phục khai báo thư mục và ghi ba trường cấu hình bằng các biến `url`/`anon` có sẵn. Cấu hình và bản sao lưu cục bộ có ba trường tương ứng. Cách ghi “mới kiểm cú pháp” phù hợp với bằng chứng đang có. Nguồn tạo lần đầu bằng script tạm là ghi nhận của điều phối viên, chưa có transcript để đối chiếu. [Script setup](machine_handoff_20261201_tools/setup_android_local_stack.py#L3) · [Lệnh ghi cấu hình](machine_handoff_20261201_tools/setup_android_local_stack.py#L81) |
| 8 | Phạm vi QA và công bố | **Khớp.** Mục 6 nói rõ ai chạy, lần chạy này chưa phải QA trình duyệt độc lập và toàn V2/BH-07/V8 chưa nghiệm thu. Quét mục 6 và kiểm Git xác nhận các giá trị thô được kiểm nằm ngoài phần công bố. Giới hạn TP1 vẫn được khai ở mục 1 của bàn giao. [Mục 6](machine_handoff_20261201.md#L73) · [Giới hạn](machine_handoff_20261201.md#L20) |

## Phát hiện

| ID | Mức | File:dòng | Mô tả | Cách sửa |
|---|---|---|---|---|
| NM1 | P2 | [machine_handoff_20261201.md:73](machine_handoff_20261201.md#L73) | “Do login” gán nguyên nhân từ phép so trước/sau. “Mọi giá trị khác” dễ được hiểu rộng hơn fingerprint, vốn chỉ băm hàng public, dump schema, tập thuộc tính role và sequence public/auth. | Nêu các phần đã đo. Ghi delta phù hợp với một lần đăng nhập Owner và việc quy delta cho một sự kiện Auth cụ thể còn NOT RUN. |
| NM2 | P2 | [machine_handoff_20261201.md:73](machine_handoff_20261201.md#L73) | “Đúng 1 operation/1 audit” thiếu phạm vi SQL. `complete_operations` đếm request nối qua audit của buổi. Exact operation lọc request, `complete_session` và Owner, còn exact audit lọc buổi, request và `SESSION_COMPLETED`. “Mọi bảng 0” chỉ có bằng chứng cho bảy số đếm cleanup của fixture theo các bộ lọc của script. | Ghi bộ lọc và giữ số đếm 0→1. Nêu kiểm trực tiếp actor của audit là NOT RUN và ghi “7/7 số đếm cleanup của fixture bằng 0”. |
| NM3 | P2 | [machine_handoff_20261201.md:71](machine_handoff_20261201.md#L71) | Không tìm thấy stdout/exit của ba controls trên máy mới trong hồ sơ giao review. Các hash lịch sử cùng byte Git hiện có hỗ trợ đối chiếu source, còn assertion rằng ba đầu ra mới có cùng hash và đủ 16/23/16 thiếu artifact trực tiếp. | Dẫn đến bản tóm tắt stdout và exit của từng lượt máy mới có `file_sha256`. Nếu chỉ còn ghi nhận của chủ dự án, nêu nguồn và đánh dấu phần đối chiếu đầu ra là chưa xác minh. |
| NM4 | P2 | [machine_handoff_20261201.md:70](machine_handoff_20261201.md#L70) · [dòng 69](machine_handoff_20261201.md#L69) · [dòng 71](machine_handoff_20261201.md#L71) | Hai cấu hình cùng dùng cổng 54321 nên xung đột có thể xảy ra. Hồ sơ thiếu đầu ra kiểm trạng thái stack CLI hoặc restart policy lúc dựng, probe Auth/REST riêng và exit build, bảng phiên bản lúc chạy, cùng kết quả analyze và 250 PASS + 1 skip. Artifact profile và RPC 200 xác nhận phần chạy ứng dụng đã quan sát. | Dẫn log đã che dữ liệu nhạy cảm cho từng kiểm tra, hoặc ghi các chi tiết chưa kèm log là ghi nhận của điều phối. Giữ nguyên các kết quả đã được xác nhận từ artifact. |
| NM5 | P2 | [machine_handoff_20261201.md:73](machine_handoff_20261201.md#L73) | Mục 6 đã ghi để stack chạy sau lượt thử. Wrapper máy mới cũng bỏ phần khởi động/chờ readiness của wrapper cũ và bắt đầu với bốn container đang chạy. Điều kiện này còn thiếu trong mô tả chạy lại. | Nêu wrapper yêu cầu stack local đã chạy và sẵn sàng trước khi lấy baseline. Ghi rõ trạng thái cuối độc lập chỉ khi có log sau lượt chạy. |

## NOT RUN

- Reviewer chưa chạy Firefox/Playwright, harness/controls PowerShell, Docker, SQL, fixture, Flutter build/analyze/test hay runner DB. Các phép kiểm tự chạy đều đọc file, Git hoặc biên dịch cú pháp Python trong bộ nhớ.
- Chưa chạy lại toàn bộ script setup sau `bd9571e`. Chưa xác minh từ đầu ra trực tiếp các controls, phiên bản công cụ lúc chạy và các kiểm tra dựng máy nêu ở NM3–NM4. Thao tác admin tạo bản sao Docker và trạng thái process/container sau lượt chạy cũng chưa được xác minh độc lập.
- Lượt r1 chưa đo actor trực tiếp của audit, dữ liệu hàng Auth hoặc sự kiện gắn với delta sequence, replay sau khi RPC đã ghi thành công, hay mất mạng cấp hệ điều hành. Driver mô phỏng offline bằng Playwright. `pref_off`, clipboard Firefox, Safari/native/mobile và staging/production nằm ngoài lượt này. [Driver offline](../../../scripts/bh07_browser/web_lifecycle_scenario.js#L571) · [Giới hạn tham chiếu](firefox_lifecycle_2p_runtime_20261201.md#L31)

**Chưa đạt cho mục 6 tại `9a72475` — 0 P0, 0 P1, 5 P2.** Receipt giữ PASS cho một lượt local hai pha cùng phiên. QA trình duyệt độc lập và nghiệm thu toàn V2/BH-07/V8 vẫn chưa hoàn tất.

## Vòng 2 (1c3bfb8)

Codex đối chiếu độc lập mục 6 và bằng chứng lưu trên máy mới, với base vòng 1 `9a72475`. Lượt r1 do điều phối viên chạy. [Mục 6](machine_handoff_20261201.md#L66)

### Lệnh đã chạy

| Lệnh hoặc phép kiểm tự chạy | Kết quả |
|---|---|
| `git status --short --branch`, `git rev-parse HEAD 1c3bfb8 9a72475`, `git diff 9a72475 1c3bfb8`, `git diff --check 9a72475 1c3bfb8`, `git diff --name-status 7a03068 1c3bfb8` | HEAD đúng nhánh và SHA. Diff check exit 0. Từ source build tới commit review chỉ có thay đổi trong tài liệu và thư mục evidence của mục này. |
| `git ls-tree -r 1c3bfb8 -- <thư mục evidence>`, `git check-ignore -v <bốn file .log>`, `rg --files --hidden --no-ignore` trong cây evidence và `.build/` | Hai file evidence trong tree. Bốn log có cục bộ và đều khớp quy tắc `*.log` của `.gitignore`. Không tìm thấy bản thứ hai của các log controls, môi trường, analyze hoặc test trong `.build/`. |
| `git hash-object --no-filters <hai bản wrapper>` và `python -I -c` so `Path.read_bytes()` và SHA-256 | Wrapper ở tree, bản evidence cục bộ và bản `.build/lifecycle-2p-newmachine/run_2p_nm_r1.ps1` cùng blob Git và cùng byte. SHA-256 `d7dda3b12624165309ccd5078e357e2d3c3c604509af164f04fb779c541a3319`. |
| `python -I -c` so JSON, SHA-256 và fingerprint đệ quy từ receipt `.build/bh07-firefox-headed-guarded-twophase/inv-28334fd3545d/` và artifact ở `.build/lifecycle-2p-newmachine/` và `.build/web-lifecycle-20261113/firefox-r1-*` | Receipt trùng JSON stdout của harness. Hai gate khớp JSON cô lập, số đếm và hash log. Hai driver và các log handoff khớp hash receipt. 33/33 mẫu đủ dữ liệu, foreground, không ghi nhận che/thu nhỏ/cloaked tại thời điểm lấy mẫu. 39/39 hash provenance, bảng hash HTTP và build trên đĩa khớp. |
| `python -I -c` đối chiếu danh sách ca controls với khai báo `Invoke-Control` và các hash báo cáo với file trên đĩa và `git show 7a03068:<path>`. So SHA-256 hai bản `docker.exe` trên đĩa. | 16/23/16 dòng PASS tương ứng, `failed_controls=0` và 18/18 mục hash khớp. Chỉ guarded có dòng exit 0. Hai tệp Docker khớp đủ SHA-256, log môi trường ghi tiền tố 12 ký tự. |
| `python -I -c` quét sáu file evidence cục bộ và đối chiếu các giá trị cục bộ bằng phép so trong bộ nhớ | 0 kết quả cho mẫu UUID/JWT, khóa API, private key, Bearer và thông tin xác thực trong URL hoặc phép gán. Không gặp sáu UUID trong seed/ownership r1, hai JWT hay hai giá trị cấu hình nhạy cảm đã dùng để đối chiếu. Chỉ in số đếm. |

### Kiểm lại NM1–NM5

| ID | Trạng thái | Đối chiếu |
|---|---|---|
| NM1 | **Đóng** | Mục 6 giới hạn kết luận theo các phần fingerprint đã đo. Hai mốc có 21 bảng public/75 hàng, cùng hash hàng và schema, cùng thuộc tính role. Chênh lệch duy nhất là `auth.refresh_tokens_id_seq.last_value` từ `null` lên `1`. “Phù hợp với” và NOT RUN cho quy nguyên nhân cụ thể đúng mức bằng chứng. [Bàn giao](machine_handoff_20261201.md#L73) |
| NM2 | **Đóng** | Hai gate đổi từ `in_progress` v2 sang `completed` v3. Các số đếm completion và exact-request đều 0→1 theo bộ lọc SQL. Cụ thể, `complete_operations` lọc `complete_session` và request ID có trong audit của buổi, còn `completed_audits` lọc buổi và `SESSION_COMPLETED`. Hai phép đếm exact áp dụng thêm phạm vi request tương ứng, với Owner ở phép đếm operation. Actor của audit giữ NOT RUN. Hai charge 100.000 đồng, payment 0 và 7/7 số đếm cleanup bằng 0. [Bàn giao](machine_handoff_20261201.md#L73) · [SQL](web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py#L63) |
| NM3 | **Đóng** | Guarded có log cục bộ 23/23 và dòng exit 0. Native và twophase mỗi bộ 16/16, là bản chép được ghi nguồn là phiên Claude Code, với exit code không in ra. Tên và thứ tự ca, tổng và hash khớp mã trên máy và blob `7a03068`. Bản chép được kiểm về tính nhất quán, còn transcript gốc chưa được đối chiếu. Việc đưa log guarded vào commit thuộc NM6. [Bàn giao](machine_handoff_20261201.md#L71) · [Bản chép](machine_newsetup_20261201_evidence/controls_native_twophase_owner_run.txt) |
| NM4 | **Đóng** | Receipt ghi r1 từ 11:17:06 đến 11:17:48 giờ VN. `env_check.log` ghi thu lại lúc 11:28:54, có Kong CLI đã dừng, map 54321 và policy `unless-stopped`, bốn container Android chạy, hai probe HTTP 200 và bảng phiên bản sau r1. Tình trạng lúc dựng và exit build được ghi nguồn điều phối. Phiên bản agy lúc r1 được để bất định. Log analyze/test có exit 0, lần lượt 0 issue và 250 PASS + 1 skip, phù hợp với ghi nhận chạy lại sau r1. Hai log Flutter không tự ghi SHA. Provenance r1 và Git xác nhận phần source app/build giữ nguyên qua delta tài liệu. Việc đưa các log cục bộ vào commit thuộc NM6. [Bàn giao](machine_handoff_20261201.md#L69) |
| NM5 | **Đóng** | Bản wrapper đúng byte, bỏ start/readiness/stop và ghi điều kiện stack sẵn sàng trước baseline. `containers-initial.txt` xác nhận bốn container `running` ở đầu. Lệnh `docker ps` ở cuối wrapper phù hợp mô tả về stdout. Hồ sơ `.build/` được giao không có bản lưu stdout ngoài của wrapper để đối chiếu dòng đó. Log môi trường xác nhận bốn container đang chạy lúc thu sau r1. [Bàn giao](machine_handoff_20261201.md#L73) · [Wrapper](machine_newsetup_20261201_evidence/run_2p_nm_r1.ps1#L24) |

### Phát hiện mới

| ID | Mức | File:dòng | Mô tả | Cách sửa |
|---|---|---|---|---|
| NM6 | P2 | [machine_handoff_20261201.md:69](machine_handoff_20261201.md#L69) · [dòng 70](machine_handoff_20261201.md#L70) · [dòng 71](machine_handoff_20261201.md#L71) · [dòng 72](machine_handoff_20261201.md#L72) | `env_check.log`, `flutter_analyze.log`, `flutter_test_tail.log` và `controls_guarded_owner_run.log` chỉ có tại máy review. Quy tắc `*.log` loại cả bốn khỏi tree `1c3bfb8`. Checkout mới không mở được các liên kết và không thể kiểm lại nguồn của số liệu tương ứng. | Lưu bốn bản đã rà soát trong Git dưới tên được theo dõi hoặc với ngoại lệ hẹp, cập nhật các liên kết tương ứng và kiểm cả bốn đích từ tree của commit. |

### NOT RUN

- Reviewer chỉ kiểm tài liệu, Git và artifact đã lưu. Chưa chạy lại Firefox/Playwright, harness, controls, Docker/HTTP/SQL, fixture, setup hoặc Flutter build/analyze/test trong vòng này.
- Chưa đối chiếu transcript gốc hay exit code native/twophase, exit build, phiên bản công cụ tại thời điểm r1, thao tác admin hoặc trạng thái container ngay khi wrapper kết thúc. Log môi trường là ảnh chụp trạng thái sau r1.
- Actor của audit và việc quy delta sequence cho sự kiện Auth cụ thể giữ NOT RUN. Các giới hạn runtime và nghiệm thu của vòng 1 tiếp tục áp dụng. Receipt vẫn PASS cho một lượt lifecycle local hai pha cùng phiên. QA trình duyệt độc lập và nghiệm thu toàn V2/BH-07/V8 vẫn chưa hoàn tất.

**Chưa đạt cho phạm vi ghi nhận mục 6 tại `1c3bfb8` — còn mở 0 P0, 0 P1, 1 P2.**

## Vòng 3 — xác minh NM6 (06185c5)

| Lệnh hoặc phép kiểm tự chạy | Kết quả |
|---|---|
| `git rev-parse HEAD 06185c5 06185c5^ 1c3bfb8` và `git ls-tree -r 06185c5 -- docs/reviews/bh07/machine_newsetup_20261201_evidence/` | HEAD là `06185c5`, commit cha là `1c3bfb8`. Tree có đủ 6 blob gồm bốn log dưới đây, `controls_native_twophase_owner_run.txt` và `run_2p_nm_r1.ps1`. |
| `git show 06185c5:docs/reviews/bh07/machine_handoff_20261201.md` và `git cat-file -t 06185c5:<đích>` cho mỗi liên kết evidence ở mục 6 | 8/8 lượt dẫn phân giải tới 6 blob trong tree. `env_check.log` được dẫn 3 lần, mỗi file còn lại được dẫn 1 lần. |
| `python -I -c` lấy stdout dạng byte từ `git show 06185c5:<path>`, so trực tiếp với `Path.read_bytes()` và tính SHA-256 | 4/4 blob trùng từng byte với file cục bộ cùng đường dẫn đã rà ở vòng 2, kể cả ký tự xuống dòng và khoảng trắng cuối dòng. Hash đo ở vòng 3 tại bảng dưới. |
| `python -I -c` quét bốn blob và đối chiếu giá trị cục bộ trong bộ nhớ | 0 kết quả mỗi loại cho UUID, JWT, Bearer, private key, mẫu khóa API và thông tin xác thực trong URL hoặc phép gán. 0 lần xuất hiện của 6 UUID từ seed/ownership r1, 2 JWT local, secret ký JWT và mật khẩu DB đã dùng để đối chiếu. Phép quét chỉ in số đếm, kích thước và hash. |
| `git diff 1c3bfb8 06185c5 --stat` và `git diff --name-status 1c3bfb8 06185c5` | Đúng 5 file, gồm 4 log thêm mới và 1 file review được cập nhật. |
| `git diff --check 1c3bfb8 06185c5` và `git -c core.whitespace=cr-at-eol diff --check 1c3bfb8 06185c5` | Cả hai trả exit 2. Lệnh đầu báo 24 dòng CRLF trong log guarded và 2 dòng có dấu cách cuối dòng trong log môi trường và analyze. Lệnh sau chỉ báo 2 dòng có dấu cách. Các byte này đều có trong log cục bộ đã đối chiếu. |

| Log | Byte | SHA-256 của blob và file cục bộ |
|---|---:|---|
| `controls_guarded_owner_run.log` | 1959 | `95f50eb4581d7af401580b38814c6c797758ad863b56ab9ef668e42f1dfac9a9` |
| `env_check.log` | 1689 | `421c53dd8a91c98d68d374e061c8945b221adc94ee9d2fae1d123fce530f7281` |
| `flutter_analyze.log` | 104 | `96c169df8d8e9bd5cd07847226c1b967f439fe08774af2d6f93985ffba84f627` |
| `flutter_test_tail.log` | 316 | `abd3b7494ef8e2365f08ee4ec32abd47bd04ff7718c623429cd9a8bc12234f98` |

**NM6 (P2) — Đóng.** Tree `06185c5` chứa đủ bốn log từng thiếu. Kết quả vòng 2 cho NM1–NM5 được giữ nguyên.

### NOT RUN

- Vòng 3 chỉ kiểm Git và artifact đã lưu. Chưa chạy lại Firefox/Playwright, harness, controls, Docker/HTTP/SQL, fixture, setup hoặc Flutter build/analyze/test.
- Các mục NOT RUN ở vòng 2 tiếp tục áp dụng, gồm transcript gốc và exit code native/twophase, actor của audit và quy delta sequence cho một sự kiện Auth cụ thể. QA trình duyệt độc lập và nghiệm thu toàn V2/BH-07/V8 vẫn chưa hoàn tất.

**Đạt cho phạm vi ghi nhận mục 6 tại `06185c5` — còn mở 0 P0, 0 P1, 0 P2.**
