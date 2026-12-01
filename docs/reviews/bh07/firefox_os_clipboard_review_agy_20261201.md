# Review độc lập các bản sửa trực tiếp của Codex — Gói đo Firefox headed OS clipboard Windows

**Vòng 2 (`d19c7b9`) — Đạt cho phạm vi các bản sửa trực tiếp của Codex (`247abaa`, `aa638b5`, `91b540c`, `d19c7b9`) và đính chính AR2 (`2dbefb2`).** Cả AR1 và AR2 đã đóng; **0 phát hiện còn mở (P0: 0, P1: 0, P2: 0)**. Giữ nguyên phạm vi: AGY là tác giả các vòng trước `1f8825f`, smoke Win32 thật và runtime Firefox headed thật **NOT RUN** từ reviewer; full V2/V2b/BH-07/V8 chưa nghiệm thu, không merge/deploy/pilot/BH-08.

## 1. Phạm vi và SHA

- **Nhánh:** `feat/bh07-completion-local` (HEAD checkout tại `7fb6164`; các commit sau `91b540c` không sửa 4 file script trong phạm vi).
- **Mốc nền (AGY vòng sửa 2/2):** `1f8825f`
- **3 commit sửa trực tiếp của Codex (không độc lập) thuộc phạm vi review (`git diff 1f8825f 91b540c`):**
  - `247abaa410f0d808a4f0658d8cf8bec879c075fd` (`247abaa`): sửa OC16–OC19 và giữ mã native `0` cho OC1.
  - `aa638b50a3bf88d6a838dde610e5e754040b109b` (`aa638b5`): bổ sung `driver_error_code` allowlist, guard kiểu chuỗi cho `parsed_fail_object['error_code']`, và chuyển chặn VietQR sang `route.fulfill(404)` cục bộ.
  - `91b540c1bfddf5fb7fe53ba2bffcc06553ea25f2` (`91b540c`): cài lại guard VietQR ở bước 2 Guest trên wrapper context mới, bổ sung cờ `guard_reinstalled_in_step2` và khai báo giới hạn `vietqr_inter_step_coverage`.
- **4 file code/tooling trong phạm vi kiểm tra:**
  - `scripts/bh07_browser/firefox_headed_os_clipboard.ps1` (`sha256: 7872f58c03f9e45664774af8d09b245a3905396c57e1f2e0ec4a67a282611327`)
  - `scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` (`sha256: c0473dd82e300446a362717e03c5d8247a7347507d5d4bc215dca6af5b9d42cc`)
  - `scripts/bh07_browser/web_copy_os_clipboard_scenario.js` (`sha256: bf726458f6da984c1acad94cdde4940882c3cc310608283c371c9f9b3ab35e2c`)
  - `scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1` (`sha256: 2818d07e9c8bf1530dcf06928e76159b9e8cec1f9ace49ee5058a7529ef5eca9`)
- **4 file hạ tầng tái sử dụng (giữ nguyên byte SHA-256 so với mốc `1f8825f`):**
  - `firefox_headed_common.ps1`: `ba38388b21eae72e4e8894ba5c8142fefe66b8553f2c131ad99c704abf91d6a1`
  - `firefox_headed_guarded_run.ps1`: `5717dfad691f53000eab1ece06483295ea307fd90f1f45803d80c8c2b822fdc8`
  - `firefox_headed_guarded_twophase.ps1`: `059e75d57a3e6a7288c53741bd1a8509c329c47a07653738b7022fc8a0e1dc76`
  - `firefox_native_window_observer.ps1`: `88e7c1721fdcf2e1de947daba71c4c05301e068695e7199e6b76e669aabaad2d`
- **Tài liệu và bằng chứng đối chiếu (chỉ đọc):**
  - `AGENTS.md` (đầu file), `docs/ai/REVIEWER.md`
  - `docs/reviews/bh07/firefox_os_clipboard_review_r1_20261201.md` (mọi vòng)
  - `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md`
  - `docs/reviews/bh07/firefox_os_clipboard_runtime_20261201_evidence/run_osclip_r9.ps1`
  - Receipt/log cục bộ r9 tại `.build/bh07-firefox-headed-os-clipboard/inv-9dc025e645c1/` (`cohost_copy`), `.build/bh07-firefox-headed-os-clipboard/inv-3b66144aa6a6/` (`guest_qr`), `.build/bh07-firefox-headed-os-clipboard/inv-a7f2dac764e9/` (r8 `guest_qr`), `.build/osclip-runtime/r9/` (fingerprint DB trước/sau và log chạy), `.build/bh07-osclip-private/` (rỗng).

## 2. Giới hạn độc lập

- **Vai trò lịch sử:** Antigravity (AGY) là người triển khai gói tooling ban đầu và 2 vòng sửa trước đó (`a62ee1e`, `d3abad9`, `1f8825f`).
- **Phạm vi độc lập của báo cáo này:** AGY **độc lập với 3 bản sửa trực tiếp của Codex** (`247abaa`, `aa638b5`, `91b540c`), nhưng **không** là reviewer độc lập đối với toàn bộ phần code do chính AGY viết trước mốc `1f8825f` (phần đó đã qua 3 vòng review độc lập của Codex).
- **Phạm vi bằng chứng runtime:** Runtime r9 do điều phối viên chạy (không phải QA độc lập), chạy trên tiền đề do chủ dự án duyệt (máy thử riêng, không thao tác, không phiên Playwright/clipboard song song) với fixture `0099` chuẩn bị bằng script dùng một lần chưa qua review. Báo cáo này không nghiệm thu toàn V2/V2b/BH-07/V8 và không cho phép merge/deploy/pilot/BH-08.

## 3. Lệnh đã tự chạy và kết quả

| Lệnh | Kết quả |
|---|---|
| `git status --short` | Exit `0`; working tree sạch với code/docs (chỉ có 1 file untracked sẵn `.codex/anti-v4-read-session.local.json`). |
| `git log --oneline -15` | Exit `0`; xác nhận chuỗi commit `1f8825f` → `247abaa` → `90570b1` → `aa638b5` → `91b540c` → `4617ada` → `7fb6164`. |
| `git diff 1f8825f 91b540c --stat` | Exit `0`; 8 file thay đổi (+808 / -359), gồm đúng 4 script trong phạm vi + handoff + review Codex + 2 file evidence r2. |
| `git show --stat 247abaa` / `aa638b5` / `91b540c` | Exit `0`; xác nhận đúng phạm vi từng commit sửa trực tiếp của Codex. |
| `git diff 1f8825f 91b540c` | Exit `0`; đã đọc toàn bộ diff 2.242 dòng. |
| `node --check scripts/bh07_browser/web_copy_os_clipboard_scenario.js` | Exit `0` (không lỗi cú pháp). |
| `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` | Exit `0`; `30/30` controls PASS (`failed_controls: 0`), `M1–M15` PASS; SHA-256 4 file hạ tầng giữ nguyên, SHA-256 4 file gói khớp bản `91b540c`. |
| `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode cohost_copy` | Exit `0`; `ok: true`, `dry_run: true`, `mode: "cohost_copy"`, `same_session_planned: false`, config mặc định không `firefoxUserPrefs`, `scenario_template_sha256: bf726458...`, đủ khối `measurement_contract`. |
| `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -DryRun -Mode guest_qr` | Exit `0`; `ok: true`, `dry_run: true`, `mode: "guest_qr"`, `same_session_planned: true`, `expected_receiver_file_present: false`, cùng `-s=` cho 2 bước, `vietqr_inter_step_coverage` khai báo đúng. |
| `pwsh -NoProfile -File scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1 -DryRun` | Exit `0`; `dry_run: true`, `ok: true`, `synthetic_only: true`, `checks: 0`, `failed: 0`, đủ 6 `planned_checks`. |
| `git status -sb; git rev-parse HEAD; git log --oneline 1f8825f^..HEAD` | **Bị từ chối quyền** (lệnh ghép ngoài allowlist); đã thay bằng các lệnh git đơn lẻ được cấp phép ở trên. |

## 4. Bảng kiểm 1–6

| # | Hạng mục kiểm | Đánh giá |
|---|---|---|
| 1 | Tính đúng/tối thiểu của `247abaa`, `aa638b5`, `91b540c`; fail-open mới; rò dữ liệu riêng tư; hồi quy OC1–OC15 | Ba bản sửa đều tối thiểu, tập trung đúng lỗi thực tế: `247abaa` bỏ fallback ghi đè mã native `0` (OC1), dọn clipboard theo owner trước và sau `close` (OC16), đăng ký file driver ngay sau `CreateNew` và kiểm quyền sở hữu thư mục trước khi xóa (OC18), siết kiểm PID/HWND/sequence/child exit/DestroyOwnerWindow trong smoke (OC19); `aa638b5` thêm `driver_error_code` allowlist, chặn bug array `-ceq` trên `parsed_fail_object['error_code']` bằng `-is [string]`, đổi route VietQR sang local 404; `91b540c` cài lại guard ở bước 2 Guest trên wrapper mới. Không phát hiện đường fail-open mới, không rò dữ liệu riêng tư vào receipt/log/stdout/sink, không phá hành vi OC1–OC15. |
| 2 | `driver_error_code` allowlist | `firefox_headed_os_clipboard.ps1:106-140` chỉ áp dụng khi `$ExitCode -ne 0`, neo toàn chuỗi `\A### Error(?:\r\n\|\n\|\r)(?:Error: )?([A-Z][A-Z0-9_]*)(?:\r\n\|\n\|\r)*\z`, so `-cin` (phân biệt hoa/thường) với đúng 46 mã cố định khớp 1-1 các `throw new Error(...)` trong `web_copy_os_clipboard_scenario.js`. Mọi thông điệp lạ, stack trace, thông điệp ghép canary hoặc JSON array `error_code` đều rơi về `UNLISTED_DRIVER_ERROR`; chuỗi thô không đi vào receipt hay log chuẩn hóa. |
| 3 | VietQR `fulfill(404)`, fallback UI, bộ đếm/validator và giới hạn giữa 2 bước | `web_copy_os_clipboard_scenario.js:179-201` trả HTTP 404 cục bộ (`status: 404`, `access-control-allow-origin: http://127.0.0.1:8088`, `contentType: text/plain`, `body: ''`) chặn request trước khi ra mạng; request bỏ qua route hoặc phát `requestfailed` đều tăng `escapedCount` ⇒ `VIETQR_ROUTE_FAILED`; `fulfill()` lỗi tăng `fulfillFailedCount` ⇒ `VIETQR_ROUTE_FAILED`. UI fallback (`Không tải được ảnh QR...` + thông báo thủ công) vẫn là gate bắt buộc cả bước 1 và bước 2. Bộ đếm JS và `Test-OsClipboardDriverPayload` / `New-SanitizedVietqrReceiptBlock` nhất quán qua allowlist có kiểu. Giới hạn giữa bước 1 và bước 2 được khai rõ ở `measurement_contract.vietqr_inter_step_coverage`, `vietqr_route_kept_active_semantics`, `vietqr_post_close_telemetry`. |
| 4 | Cài lại guard bước 2 & kiểm chứng wrapper mới / mutant | `web_copy_os_clipboard_scenario.js:65-66` gọi `await installGuestContextVietqrGuard()` trước `page.url()` và mọi tương tác trang, bỏ hoàn toàn `Symbol.for('bh07.vietqrGuard')` nên độc lập với trạng thái JS bước 1. `osclip_oc10_vietqr_guard_reinstalled_on_fresh_guest_context_wrapper` dựng `newContext()` mới, cài `assertGuardBeforePage()` trên `url`/`goto`/`on`/`evaluate`, kiểm đếm riêng bước 2 gồm request lúc `goto('about:blank')`, kiểm mutant bỏ `? await installGuestContextVietqrGuard() : null` bị bắt trước khi chạm trang (`refBtnClicked === false`), và kiểm validator đòi `guard_reinstalled_in_step2` kiểu boolean `true` (bác `$null`, `$false`, chuỗi `'true'`, canary). |
| 5 | Kiểm control luôn xanh bất kể code | Không có control nào trong 30 controls và 15 mutants `M1–M15` luôn xanh bất kể code. **Phát hiện AR1 (P2):** `osclip_oc14_vietqr_fulfill_after_await_and_strict_counters` đã bỏ kiểm bộ đếm trước lúc `fulfill()` hoàn tất sau khi bỏ `Symbol.for('bh07.vietqrGuard')`, khiến mutant tăng `routeFulfilledCount++` trước `await route.fulfill(...)` không bị control này bắt và chưa kiểm ca `fulfill()` treo quá vòng chờ (`VIETQR_ROUTE_COUNTERS_INCOMPLETE`). |
| 6 | Đối chiếu bàn giao/claim với code và log runtime r9 | Kết quả chính của r9 khớp receipt trên đĩa (`inv-9dc025e645c1`, `inv-3b66144aa6a6`), `scenario_template_sha256` (`bf726458...`), `config_sha256` (`73e8993e...`), số mẫu `during_probe` (`8` cho Cohost; `7 + 15` cho Guest), `owner_in_firefox_tree: true`, `exact_equal: true`, VietQR bước 1 `1/1/0` và bước 2 `0/0/0` + `guard_reinstalled_in_step2: true`, `clipboard_cleared_verified: true`, `.build/bh07-osclip-private/` rỗng, fingerprint DB trước/sau khớp 21 bảng / 92 dòng (chỉ đổi `auth.refresh_tokens_id_seq` `7→9`), không thấy rò giá trị riêng tư. **Phát hiện AR2 (P2):** bàn giao dòng 239 ghi `cohost_copy` có `sink không canary` dù receipt ghi `private_canary_scan_performed: false`; và script bằng chứng `run_osclip_r9.ps1:2` còn chú thích cũ `runtime r1` / `at 247abaa` thay vì `r9` / `91b540c`. |

## 5. Phát hiện

| ID | P0/P1/P2 | file:dòng | Mô tả | Cách sửa |
|---|---|---|---|---|
| AR1 | P2 | `scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1:2853,2932-2983` | Control `osclip_oc14_vietqr_fulfill_after_await_and_strict_counters` sau khi bỏ `ctx[Symbol.for('bh07.vietqrGuard')]` ở `91b540c` luôn gọi `releaseFulfill()` ngay trong `waitForTimeout(25)` và chỉ kiểm lỗi `'VIETQR_ROUTE_FAILED'` ở nhánh `reject` (đã kích hoạt qua `fulfillFailedCount > 0`). Do đó mutant dời `guard.routeFulfilledCount++` lên trước `await route.fulfill(...)` trong `web_copy_os_clipboard_scenario.js:187-193` vẫn vượt qua control này, và nhánh `fulfill()` treo không settle (`VIETQR_ROUTE_COUNTERS_INCOMPLETE`) không được probe Node thực thi. (Code production hiện vẫn tăng đúng sau `await` và vẫn fail-closed.) | Bổ sung outcome `'stuck'` trong probe Node của `osclip_oc14` (không gọi `releaseFulfill()` trong `waitForTimeout(25)`) để khẳng định driver ném `VIETQR_ROUTE_COUNTERS_INCOMPLETE`; đồng thời kiểm chứng rõ thứ tự `routeFulfilledCount++` sau `await route.fulfill(...)` (hoặc cập nhật tên control cho đúng phạm vi thực tế đã chứng minh). |
| AR2 | P2 | `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md:239`, `docs/reviews/bh07/firefox_os_clipboard_runtime_20261201_evidence/run_osclip_r9.ps1:2` | Hai chi tiết mô tả/truy vết của runtime r9 chưa khớp chính xác bằng chứng: (a) bàn giao dòng 239 ghi `cohost_copy` có `sink không canary`, trong khi receipt thực tế `.build/bh07-firefox-headed-os-clipboard/inv-9dc025e645c1/guarded-receipt.json:79` ghi `"private_canary_scan_performed": false` (do `cohost_copy` không nạp file expected receiver; phép quét canary chỉ chạy ở `guest_qr` tại `inv-3b66144aa6a6/guarded-receipt.json:79-81` với `private_canary_scan_performed: true`, `canary_match_count: 0`); (b) đầu file `run_osclip_r9.ps1:2` được bàn giao liên kết làm script chạy r9 nhưng chú thích còn ghi `runtime r1` và harness `at 247abaa` thay vì `r9` và `91b540c` (dù receipt r9 xác nhận thực tế đã chạy `91b540c`). | Sửa dòng 239 trong bàn giao (và câu tóm tắt tương ứng ở `AGENTS.md` nếu cập nhật) nêu rõ `cohost_copy` chỉ kiểm kê sink (`audit_ok=true`, `private_canary_scan_performed=false`) còn quét canary `0` match thuộc `guest_qr`; đính chính chú thích ở `run_osclip_r9.ps1:2` (hoặc ghi chú rõ trong bàn giao là comment sao chép từ `r2` nếu giữ nguyên byte file evidence lịch sử). |

## 6. NOT RUN

- **Smoke Win32 thật** (`pwsh -NoProfile -File scripts/bh07_browser/firefox_os_clipboard_win32_smoke.ps1` không `-DryRun`): không được phép chạy trong phiên review này; kết quả 6/6 lấy từ ghi nhận điều phối viên tại `247abaa`.
- **Runtime Firefox headed thật** (`-Mode cohost_copy`, `-Mode guest_qr`), đo OS clipboard Windows thật, chặn egress `https://img.vietqr.io/**` ở mức mạng ngoài Playwright (như loopback egress probe), và hành vi thực tế trong khoảng giữa bước 1 và bước 2 Guest (`vietqr_inter_step_coverage` giữ trạng thái chưa xác minh).
- **Docker, Supabase local/staging, SQL, producer `read_copy_qr_expected.py`, và `flutter analyze` / `flutter test`.**
- **Đánh giá độc lập cho phần code trước mốc `1f8825f`** (do AGY viết, đã có review 3 vòng của Codex) và **nghiệm thu V2 / V2b / BH-07 / V8**.

## 7. Kết luận

**Chưa đạt** cho phạm vi các bản sửa trực tiếp của Codex (`247abaa`, `aa638b5`, `91b540c`) — **P0: 0, P1: 0, P2: 2 (AR1, AR2)**.

Logic production của cả 3 bản sửa trực tiếp đều đúng, tối thiểu, fail-closed và không có rò rỉ dữ liệu riêng tư; tuy nhiên còn 2 phát hiện P2 về độ phủ control `osclip_oc14` (AR1) và độ chính xác câu chữ/chú thích truy vết runtime r9 (AR2) cần đóng trước khi chốt Đạt.

---

## Vòng 2 (d19c7b9)

- **Tested SHA:** `d19c7b9583510277ab38a251b1866820598e2cf3` (`d19c7b9`), base `2dbefb2`, nhánh `feat/bh07-completion-local`.
- **Phạm vi vòng 2:** Kiểm chứng bản sửa trực tiếp AR1 của Codex trong `scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` (`d19c7b9`), đính chính câu chữ AR2 của điều phối viên trong `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md` (`2dbefb2` + `d19c7b9`), chạy lại bộ controls và đối chiếu log điều phối viên (`.build/osclip-review/controls_r6.log`, `.build/osclip-review/controls_ar1_mutant.log`).
- **Giới hạn độc lập:** Giữ nguyên giới hạn vòng 1 — AGY độc lập với các bản sửa trực tiếp của Codex (`247abaa`, `aa638b5`, `91b540c`, `d19c7b9`) và bản sửa tài liệu của điều phối viên (`2dbefb2`), không độc lập với phần code AGY trước `1f8825f`.

### Lệnh đã chạy và đối chiếu bằng chứng

| Lệnh / phép kiểm | Kết quả |
|---|---|
| `git status --short` | Exit `0`; không có sửa đổi code/harness/evidence ngoài phạm vi (có `docs/reviews/bh07/v8_packet_20261201_review.md` và `.codex/anti-v4-read-session.local.json` sẵn từ ngoài gói). |
| `git log --oneline -15` | Exit `0`; HEAD tại `d19c7b9`, ngay sau `2dbefb2`. |
| `git show --stat d19c7b9` và `git diff 2dbefb2 d19c7b9 --stat` | Exit `0`; đúng 3 file thay đổi (`firefox_headed_os_clipboard_controls.ps1` +24/-4, `firefox_os_clipboard_handoff_20261201.md` +11, thêm báo cáo vòng 1 `firefox_os_clipboard_review_agy_20261201.md`). Không đụng harness, template, smoke hay 4 file hạ tầng. |
| `git diff 2dbefb2 d19c7b9` | Exit `0`; đã đọc toàn bộ diff của AR1 trong `osclip_oc14` và mục bàn giao tương ứng. |
| `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` | Exit `0`; `30/30` controls PASS (`failed_controls: 0`), `M1–M15` PASS. SHA-256 8/8 file khớp chính xác `.build/osclip-review/controls_r6.log`: 4 file hạ tầng, harness (`7872f58c...`), template (`bf726458...`, xác nhận đã khôi phục sau thử mutant thủ công) và smoke (`2818d07e...`) giữ nguyên byte so với `91b540c`; controls cập nhật sang `538dbd2d7a905f6627719cbb51ca63904f94f49fa256a9e48229df7c48869312`. |
| Đọc `.build/osclip-review/controls_r6.log` và `.build/osclip-review/controls_ar1_mutant.log` | `controls_r6.log` khớp 8/8 SHA-256 và `30/30` PASS (`exit=0`). `controls_ar1_mutant.log` ghi nhận khi sửa thủ công template (`os_clipboard_template` đổi sang `4a643fd5...`), đúng `osclip_oc14_vietqr_fulfill_after_await_and_strict_counters` FAIL (`failed_controls: 1`) tại `AssertionError [ERR_ASSERTION]: OC14 fulfilled count while fulfill is pending (1 !== 0)`. |
| `git show --stat 2dbefb2` | **Bị từ chối quyền** (ngoài allowlist lệnh); nội dung AR2 trong `firefox_os_clipboard_handoff_20261201.md` đã được đọc trực tiếp bằng công cụ đọc file. |

### Trạng thái AR1 và AR2

| ID | Mức vòng 1 | Trạng thái tại `d19c7b9` | Căn cứ xác minh |
|---|---|---|---|
| AR1 | P2 | **Đóng** | `scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1:2881-2889,2946,2959,2982-2993`. Probe Node gắn hook chỉ đọc `observeFulfilledCount(() => guard.routeFulfilledCount)` vào bản driver trong bộ nhớ (không sửa template production), khẳng định `readFulfilledCount() === 0` ngay khi `fulfill()` đang pending trong mọi outcome, bổ sung outcome `'stuck'` đòi `VIETQR_ROUTE_COUNTERS_INCOMPLETE`, và chạy sẵn mutant `earlyIncrement` (dời `guard.routeFulfilledCount++` lên trước `await route.fulfill(...)`) khẳng định bị bắt với `ERR_ASSERTION`, `actual: 1`, `expected: 0`, message `^OC14 fulfilled count while fulfill is pending`. Cả lượt tự chạy controls (`30/30` PASS) lẫn log mutant thủ công (`controls_ar1_mutant.log`) xác nhận cơ chế hoạt động thật. |
| AR2 | P2 | **Đóng** | `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md:238-240,245-247`. Đã đính chính rõ: (a) `cohost_copy` r9 chỉ kiểm kê sink, **không** quét canary (`private_canary_scan_performed=false` do không nạp file expected receiver), còn quét canary `0` match thuộc `guest_qr` (`private_canary_scan_performed=true`); (b) chú thích đầu `run_osclip_r9.ps1` (`runtime r1`, `247abaa`) được khai rõ là kế thừa từ mẫu trước trong khi giữ nguyên byte script lịch sử đã chạy và harness thực tế lúc chạy r9 là `91b540c`. |

### Phát hiện mới

| ID | P0/P1/P2 | file:dòng | Mô tả | Cách sửa |
|---|---|---|---|---|
| *(không có)* | — | — | Không phát hiện lỗi mới (P0/P1/P2) trong delta `2dbefb2..d19c7b9` hay đính chính AR2. | — |

### NOT RUN

- **Smoke Win32 thật** (không `-DryRun`), **runtime Firefox headed thật** (`cohost_copy`, `guest_qr`), kiểm soát egress `https://img.vietqr.io/**` ở mức mạng ngoài Playwright và phạm vi giữa hai bước Guest (`vietqr_inter_step_coverage` giữ trạng thái chưa xác minh).
- **Docker, Supabase local/staging, SQL, producer `read_copy_qr_expected.py`, `flutter analyze` / `flutter test`.**
- **QA độc lập cho runtime r9** và **nghiệm thu toàn V2 / V2b / BH-07 / V8**.

### Kết luận vòng 2

**Đạt** cho phạm vi các bản sửa trực tiếp của Codex (`247abaa`, `aa638b5`, `91b540c`, `d19c7b9`) và bản sửa tài liệu AR2 (`2dbefb2`) — **P0: 0, P1: 0, P2: 0 còn mở**. Toàn bộ V2 / V2b / BH-07 / V8 vẫn chưa nghiệm thu; không merge main / deploy / pilot / BH-08.
