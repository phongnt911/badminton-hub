# QA độc lập Firefox headed mặc định — 02/12/2026 (lượt 3)

**Người chạy:** opencode CLI, model `deepseek-v4.1-flash-free#high`, phiên độc lập. Tôi không tham gia viết/sửa harness, kịch bản, evidence hay tài liệu của các lượt 01/12 và các lượt QA trước; trong lượt này tôi không sửa code/harness/evidence, chỉ chạy các lệnh được liệt kê và ghi chính file báo cáo này.

**HEAD khi chạy:** `456508bc1ed37914843bb6a6188a745611cb9b0d` (nhánh `feat/bh07-completion-local`).

**Không đọc/không chép nội dung file riêng tư:** `.build/web-lifecycle-20261113/copy-qr-private-expected.json`, mọi `*-ownership.json`, `.build/android-local-private/**`, `.build/android-local-runtime/flutter-local.json`; không đọc `.build/web-lifecycle-20261113/archive-20261202/`. Báo cáo không chứa UUID, số tài khoản, nội dung chuyển khoản, key/JWT; các giá trị so khớp chỉ nêu cờ và độ dài.

**Tóm tắt lượt 1–2 (báo cáo lượt 1 lưu trong Git tại `456508b`):** cả hai luồng NOT RUN. Lượt 1: `PRECONDITION_FAILED` (foreground là Chrome, cửa sổ Firefox bị che 100%), lượt chạy lại lifecycle bị chặn ở seed vì nhãn `firefox` đã có ownership receipt. Lượt 2: lặp lại đúng hai nguyên nhân đó (QA4, QA5). Sau lượt 2, điều phối viên chuyển output các nhãn Firefox cũ sang archive, chạy opencode trực tiếp từ phiên điều phối (không `-WindowStyle Hidden`), thêm runbook dự phòng nhãn `firefox-r1`, và cho phép `git diff 91b540c HEAD --stat -- scripts/bh07_browser`.

**Khác biệt working tree ngoài phạm vi lượt này:** `git status --short` trước khi chạy có 6 mục (4 file `scripts/bh07_android/*` đã sửa từ trước + 2 untracked). Sau khi chạy xuất hiện thêm `M docs/reviews/bh07/android_lifecycle_handoff_20261202.md` — **không do lượt QA này ghi** (tôi chỉ ghi file báo cáo); ghi lại để minh bạch, không đánh giá.

---

## 1. Lệnh đã chạy

| # | Lệnh | Kết quả |
|---|---|---|
| 1 | `git status --short` | 4 file Android đã sửa từ trước + 2 untracked (xem ghi chú trên) |
| 2 | `git log --oneline -5` | `456508b`, `7bcea0c`, `668b47c`, `6c82754`, `1be84d1` |
| 3 | `git rev-parse HEAD` | `456508bc1ed37914843bb6a6188a745611cb9b0d` |
| 4 | `git diff 91b540c HEAD --stat -- scripts/bh07_browser` | 1 file: `firefox_headed_os_clipboard_controls.ps1` (+24/−4); harness/template/smoke không đổi byte so với r9 |
| 5 | `pwsh -NoProfile -File scripts/bh07_browser/firefox_native_controls.ps1` | 16/16 PASS, `failed_controls: 0` |
| 6 | `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_guarded_controls.ps1` | 23/23 PASS, `failed_controls: 0` |
| 7 | `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_twophase_controls.ps1` | 16/16 PASS, `failed_controls: 0` |
| 8 | `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` | 30/30 PASS, `failed_controls: 0`, M1–M15 PASS |
| 9 | `pwsh -NoProfile -File .build/qa-firefox-20261202/qa_lifecycle.ps1` | `served_mismatch=0`, **`twophase_exit=0`**, `cleanup_exit=0`; 4 container `running` đầu và cuối |
| 10 | `pwsh -NoProfile -File .build/qa-firefox-20261202/qa_clipboard.ps1` | `served_mismatch=0`, **`cohost_copy_exit=0`**, **`guest_qr_exit=0`**, `expected_file_absent=True` |
| 11 | `git status --short` (sau khi chạy) | như mục 1, thêm 1 file docs Android của tiến trình khác (không do lượt này) |

Lượt lifecycle đầu **PASS** nên không dùng `qa_lifecycle_retry.ps1` (`firefox-r1`). Mỗi script runtime chạy đúng một lần.

**Tiền đề quan sát được:** 4 container `bh07-android-{db,auth,rest,kong}` `running` lúc bắt đầu (`.build/qa-firefox-20261202/lifecycle/containers-initial.txt`) và lúc kết thúc (dòng `docker ps -a` cuối stdout); build web phục vụ khớp hash provenance (`served_mismatch=0` cả hai lượt); emulator chỉ bị thu nhỏ cửa sổ (`emulator_windows_minimized=2`), không chạy matrix Android.

---

## 2. Controls offline (nền, không phải runtime Firefox)

| Bộ | Kết quả | Hash do controls in ra |
|---|---|---|
| native | 16/16 PASS | `observer 88e7c1721fdc`, `common ba38388b21ea` |
| guarded | 23/23 PASS | `common ba38388b…`, `guarded_run 5717dfad…`, `observer 88e7c172…` |
| twophase | 16/16 PASS | `twophase 059e75d57a3e`, `common ba38388b…`, `guarded_run 5717dfad…` |
| os clipboard | 30/30 PASS, M1–M15 | `harness 7872f58c03f9`, `template bf726458f6da`, `smoke 2818d07e9c8b`, `controls 538dbd2d7a90` |

Bốn hash gói clipboard khớp bảng "SHA-256 hiện hành" của `firefox_os_clipboard_handoff_20261201.md` (mục 2) — QA2 giữ trạng thái đóng. Đây là controls offline, không phải bằng chứng runtime.

---

## 3. Lifecycle hai pha `precondition` — PASS

Receipt: `.build/bh07-firefox-headed-guarded-twophase/inv-e3d544cd1569/guarded-receipt.json`, invocation `e3d544cd1569`, nhãn fixture `firefox`, label `qa-2p-firefox`, mode `precondition`, 09:57:59–09:58:40 giờ máy.

### 3.1. Verdict và gate

| Hạng mục | Giá trị |
|---|---|
| `verdict` / `exit_code` | **PASS / 0** |
| `collection_ok` / `run_invalid_occluded` / `invalid_reasons` | `true` / `false` / `[]` |
| `declared_deviation` | `null` (không pref, đúng cấu hình mặc định) |
| `both_phases_attempted` / `same_session_for_phases` | `true` / `true` |
| `handoff.document_time_origin_same` | `true` |
| `handoff.phase2_template_verified` | `true` |
| `cleanup_ok` / `close_exit` | `true` / `0` |
| Gate `offline` | exit 0, `db_gate PASS`, `lifecycle in_progress`, `complete_operations 0`, `completed_audits 0`, `exact_request_operations 0`, `exact_request_audits 0`, `charge_count 2`, `charge_total 200000`, `payments 0` |
| Gate `completed` | exit 0, `db_gate PASS`, `lifecycle completed`, `complete_operations 1`, `completed_audits 1`, `exact_request_operations 1`, `exact_request_audits 1`, `charge_count 2`, `payments 0` |

File gate tương ứng: `.build/web-lifecycle-20261113/firefox-offline-db.json` và `firefox-completed-db.json` — nội dung khớp bảng trên (`charges` 2 × 100000).

### 3.2. Mẫu observer

| Pha | Số mẫu during-run | foreground sai | có cửa sổ che | cloaked | iconic |
|---|---|---|---|---|---|
| `prepare_offline` | 22 | `false` | `false` | `false` | `false` |
| `retry_online` | 5 | `false` | `false` | `false` | `false` |

`observer_error_count: 0`, `incomplete_sample_count: 0`, `during_probe_capped: false`, mẫu `after_open` của cả hai pha `foreground_in_target_tree: true`, `any_occluder: false`, `occluding_coverage_ratio: 0.0`. Tổng 27 mẫu (01/12: 33) — ít hơn, xem mục 3.4.

### 3.3. Cleanup và fingerprint

- `firefox-cleanup.json`: `created/removed/verified_absent = true`, 7/7 số đếm `remaining` = 0 (sessions, players, expenses, revisions, charges, audits, operations).
- Fingerprint `.build/qa-firefox-20261202/lifecycle/{before,after}-fingerprint.json`: 21 bảng public / 92 dòng cả hai; `auth_refresh_seq` 9 → 10. `Compare-Object` hai file chỉ ra **đúng hai dòng khác nhau** là `"last_value": 9` → `"last_value": 10`; toàn bộ hash bảng, role, schema, các sequence khác giống nhau.

### 3.4. Đối chiếu mục 6 bàn giao 01/12

| Hạng mục | 01/12 (mục 6) | QA 02/12 lượt 3 | Khớp? |
|---|---|---|---|
| Verdict / exit | PASS / 0 | PASS / 0 | Khớp |
| Harness | `firefox_headed_guarded_twophase.ps1` `059e75d57a3e` | cùng hash (controls in lại) | Khớp |
| Cùng session 2 pha | true | true | Khớp |
| Gate offline | 0/0, exact 0/0 | 0/0, exact 0/0 | Khớp |
| Gate completed | 1/1, exact 1/1, 2 charge 100.000, payments 0 | 1/1, exact 1/1, 2 charge, payments 0 | Khớp |
| Mẫu observer | 33/33 foreground, không che | 27/27 (22 + 5) foreground, không che | Khớp về tính chất; **ít mẫu hơn** |
| Cleanup fixture | `verified_absent`, 7 đếm = 0 | `verified_absent`, 7 đếm = 0 | Khớp |
| Fingerprint | 21/75 dòng; chỉ `auth.refresh_tokens_id_seq` null→1 | 21/92 dòng; chỉ sequence Auth 9→10 | Cùng dạng "chỉ khác một lần đăng nhập Owner"; số dòng khác vì DB đang mang fixture `0099` |
| Build phục vụ | 39 artifact, served khớp | `served_mismatch=0` | Khớp |
| Nhãn fixture | `firefox-r1` | `firefox` (nhãn vừa được giải phóng) | Khác, không ảnh hưởng kết quả |

---

## 4. Firefox clipboard mức Windows — PASS

Hai receipt mới nhất: `inv-4f115f65a855` (`cohost_copy`) và `inv-4e754f3adf81` (`guest_qr`), Firefox headed mặc định, mode guard `precondition`, 10:00:16–10:01:09 giờ máy.

### 4.1. `cohost_copy` (invocation `4f115f65a855`)

| Hạng mục | Giá trị |
|---|---|
| `verdict` / `exit_code` | **PASS / 0** |
| `precondition.passed` / `run_invalid_occluded` | `true` / `false`, `invalid_reasons: []` |
| Mẫu during-run | 7/7 foreground, không che, không cloaked |
| Clipboard đổi khỏi sentinel | `clipboard_changed_from_sentinel: true` (sentinel đã armed, `poll_timed_out: false`) |
| Owner clipboard | `owner_in_firefox_tree: true`, `attribution_status: verified_firefox_tree` |
| `sequence_delta` | 9 (≥1; ≠1 chỉ ghi nhận, đúng quy ước) |
| Oracle | `oracle_ok: true`, `title_matched: true`, `counts_matched: true` (2/0/2), `private_finance_absent: true`, `forbidden_match_count: 0` |
| Xoá clipboard | `clipboard_pre_close_action` và `clipboard_cleanup_action` = `cleared_and_verified`, `clipboard_cleared_verified: true` |
| Sink `.playwright-cli` | `audit_ok: true`, 43 file cũ → 2 file mới, `private_canary_scan_performed: false` (xem QA7), không xoá file |
| Cleanup driver tạm | `private_driver_ephemeral: true`, `private_driver_deleted_verified: true`, `cleanup_ok: true` |

### 4.2. `guest_qr` (invocation `4e754f3adf81`)

| Hạng mục | Bước 1 `guest_copy_account` | Bước 2 `guest_copy_reference` |
|---|---|---|
| `verdict` / `run_code_exit` | PASS / 0 | PASS / 0 |
| Mẫu during-run | 7/7 foreground, không che | 14/14 foreground, không che |
| Clipboard đổi khỏi sentinel | `true` | `true` |
| Owner | `owner_in_firefox_tree: true`, `verified_firefox_tree` | `owner_in_firefox_tree: true`, `verified_firefox_tree` |
| `sequence_delta` | 9 | 9 |
| Oracle | `oracle_ok: true`, `exact_equal: true` (ordinal, không cắt/không chuẩn hóa CRLF), `expected_hmac_12` = `clipboard_hmac_12` | như bước 1 |
| VietQR | seen 1 / fulfilled 1 / escaped 0 / pending 0 / fulfill-failed 0 | seen 0 / fulfilled 0 / escaped 0 / pending 0; `guard_reinstalled_in_step2: true` |

Cấp receipt: `same_session_for_steps: true`, `both_steps_attempted: true`, `document_time_origin_same: true`, `clipboard_cleared_verified: true`, `cleanup_ok: true`, `private_driver_deleted_verified: true`; sink `private_canary_scan_performed: true`, `canary_match_count: 0`, không xoá file nào.

Fingerprint `.build/qa-firefox-20261202/clipboard/{before,after}-fingerprint.json`: 21 bảng / 92 dòng cả hai; `auth_refresh_seq` 10 → 12; `Compare-Object` chỉ ra đúng hai dòng `"last_value"` khác nhau. Expected receiver do `read_copy_qr_expected.py` tạo rồi xoá, `expected_file_absent=True`; nội dung file không được đọc/chép vào báo cáo.

### 4.3. Đối chiếu r9 (01/12)

| Hạng mục | r9 | QA 02/12 lượt 3 | Khớp? |
|---|---|---|---|
| `cohost_copy` | PASS exit 0 | PASS exit 0 | Khớp |
| `guest_qr` 2 bước | PASS exit 0 | PASS exit 0 | Khớp |
| Owner clipboard thuộc cây Firefox | có | có (3 lần đo) | Khớp |
| `sequence_delta` | 9 | 9 / 9 / 9 | Khớp |
| Oracle cohost | tiêu đề/đếm/forbidden OK | OK, forbidden 0 | Khớp |
| Guest so khớp | exact, 2 bước | exact, 2 bước | Khớp |
| VietQR | 1/1/0 rồi cài lại guard, bước 2 seen 0 | 1/1/0 rồi `guard_reinstalled_in_step2`, bước 2 seen 0 | Khớp |
| Mẫu observer | 8/8 cohost; 7 + 15 guest | 7/7 cohost; 7 + 14 guest | Khớp về tính chất; ít hơn 1 mẫu ở bước 2 |
| Sink canary | guest 0 khớp, cohost không quét | guest 0 khớp, cohost không quét | Khớp (cùng giới hạn, QA7) |
| Clipboard xoá | có, xác minh | có, xác minh | Khớp |
| Fingerprint | 21/92, Auth 7→9 | 21/92, Auth 10→12 | Cùng dạng; giá trị tuyệt đối khác vì lượt lifecycle trước đó thêm một lần đăng nhập |
| Bản code | harness ở `91b540c` | `git diff 91b540c HEAD` cho thấy harness/template/smoke không đổi byte | Khớp (QA6 đóng) |

---

## 5. Phát hiện

| ID | Mức | file:dòng | Mô tả | Trạng thái |
|---|---|---|---|---|
| QA1 / QA4 | P2 | `.build/qa-firefox-20261202/qa_lifecycle.ps1:12` + `docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py:26` | Nhãn fixture cố định `firefox` + fixture cấm seed lại cùng nhãn (`Do not reuse an ownership receipt`): một nhãn chỉ dùng được một lần, nên "lượt lặp sau PRECONDITION_FAILED" luôn dừng ở seed nếu chưa chuyển output sang archive. Lượt này không tái hiện vì lượt đầu PASS; runbook dự phòng `qa_lifecycle_retry.ps1` dùng `firefox-r1` đã bù được một cấp, nhưng vẫn không có cấp thứ hai và vẫn phải archive tay giữa các phiên. | **Mở (giảm nhẹ)** |
| QA2 | P2 | `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md:38-45` | Bảng "SHA-256 hiện hành" từng lệch với controls. Kiểm lại hôm nay: 4 hash in ra (`7872f58c…`, `bf726458…`, `2818d07e…`, `538dbd2d…`) khớp bảng. | **Đóng** |
| QA5 | P2 | `.build/qa-firefox-20261202/qa_launch.ps1:14` | Launcher QA dùng `Start-Process pwsh … -WindowStyle Hidden`, làm mất cửa sổ cha foreground; runbook runtime cũng không kiểm tiền đề "cửa sổ cha foreground" trước khi gọi harness. Lượt này PASS vì điều phối viên chạy opencode trực tiếp từ terminal, tức điều kiện đạt được **nhờ thao tác người chạy**, không do script bảo đảm. File `qa_launch.ps1` vẫn còn nguyên `-WindowStyle Hidden`. | **Đóng cho lượt này; file runbook còn nguyên rủi ro** |
| QA6 | P2 | `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md:38-45` | Handoff không ghim hash harness/template tại đúng commit r9 (`91b540c`) nên không chứng minh được bản đã PASS 01/12 là cùng byte với bản QA hôm nay. `git diff 91b540c HEAD --stat -- scripts/bh07_browser` chỉ đổi `firefox_headed_os_clipboard_controls.ps1` (+24/−4); harness `firefox_headed_os_clipboard.ps1`, template `web_copy_os_clipboard_scenario.js` và smoke không đổi byte. | **Đóng** |
| QA7 | P2 | `scripts/bh07_browser/firefox_headed_os_clipboard.ps1:2193-2196` | Canary scan sink chỉ chạy trên file **mới hoặc đổi trong lượt hiện tại**; `cohost_copy` không nạp canary nên `private_canary_scan_performed: false`, và 2 file do lượt cohost tạo ra trở thành "pre-existing" với lượt guest (`pre_existing_count` 43 → 45) nên **không bao giờ được quét**. Bàn giao đã khai "cohost không quét canary" nhưng chưa nêu hệ quả "file của lượt trước bị bỏ qua"; nếu chỉ chạy `cohost_copy` đơn lẻ thì sink không có gate canary nào. | **Mở (đã khai một phần)** |
| QA8 | P2 | `.build/qa-firefox-20261202/qa_clipboard.ps1:4` | Runbook clipboard **không** seed/cleanup fixture `0099`, chỉ dựa vào chú thích "Requires: session 0099 prepared". Nếu DB không còn fixture thì `read_copy_qr_expected.py` không tạo được expected đúng và `guest_qr` sẽ fail ở oracle — runbook không tự phát hiện tiền đề thiếu trước khi mở Firefox. | **Mở (đã khai trong comment)** |

**QA3 (lượt 1) không được đánh giá lại trong lượt này:** nội dung báo cáo lượt 1 nằm ở `456508b`; file trong working tree đã được ghi đè theo yêu cầu nên tôi không trích lại QA3. Trạng thái: NOT RE-CHECKED.

Không có P0/P1. Không phát hiện fail-open của guard/harness trong lượt này: guard cho driver chạy khi foreground/không che đạt, gate DB chặn đúng 0/0 → 1/1, clipboard `skipped_untouched` không còn xuất hiện, sink không có canary ở lượt guest, fixture và driver tạm đều được dọn và xác minh.

---

## 6. NOT RUN và giới hạn

**NOT RUN (không có bằng chứng):**
- Kiểm trực tiếp actor của audit `SESSION_COMPLETED` (chỉ đếm theo bộ lọc của `lifecycle_fixture.py`).
- Quy delta fingerprint cho một sự kiện Auth cụ thể (chỉ biết sequence Auth tăng đúng 1 ở lifecycle, 2 ở clipboard).
- Khoảng giữa hai bước Guest: chưa chứng minh route chặn VietQR còn hiệu lực (`vietqr_inter_step_coverage` = unverified).
- Hoạt động mạng sau `playwright-cli close` (không quan sát được từ driver JS).
- Canary scan cho 2 file `.playwright-cli/` do lượt `cohost_copy` tạo (QA7).
- Chạy lại lifecycle bằng `qa_lifecycle_retry.ps1`/nhãn `firefox-r1` (không cần vì lượt đầu PASS).
- Android/mobile, Safari/native, staging/production, `pref_off`, thí nghiệm che khuất, tải/đồng thời, các cổng V2/V2b/V3/V5/V7: ngoài phạm vi lượt này. Emulator chỉ được thu nhỏ cửa sổ, không liên quan kết luận.

**Giới hạn:**
- Một lượt cho mỗi luồng (lifecycle 1 lượt, clipboard 1 lượt × 2 mode), một máy, một màn hình, một phiên.
- Tiền đề clipboard do chủ dự án duyệt (máy thử riêng, không thao tác, không tiến trình clipboard/`playwright-cli` song song) **không kiểm chứng được** bằng bằng chứng thu được; chỉ quan sát được là guard foreground/không che đạt và owner clipboard thuộc cây Firefox ở cả 3 lần đo.
- Số mẫu observer ít hơn 01/12 (lifecycle 27 so với 33; guest bước 2: 14 so với 15) — cùng tính chất foreground/không che tại các thời điểm lấy mẫu, nhưng độ phủ thời gian thấp hơn.
- Fixture `0099` của luồng clipboard được chuẩn bị từ 01/12 bằng script dùng một lần chưa qua review độc lập; DB mang 92 dòng thay vì baseline 75.
- Kết quả chỉ nói về HEAD `456508b`; chạy một lần không loại trừ yếu tố riêng của máy.
- Không đánh giá tính đúng của harness ngoài những gì controls offline và receipt thể hiện.

---

## 7. Kết luận QA độc lập

- **Lifecycle hai pha `precondition`: Đạt (một lượt, QA độc lập).** Receipt PASS exit 0, cùng session hai pha, gate offline 0/0 và gate completed đúng 1/1 với 2 charge/0 payment, 27/27 mẫu foreground/không che, fixture dọn `verified_absent` với 7 đếm 0, fingerprint chỉ khác sequence Auth 9→10. Khớp ghi nhận mục 6 ngày 01/12, trừ số mẫu observer ít hơn và nhãn fixture khác.
- **Firefox clipboard mức Windows (`cohost_copy`, `guest_qr`): Đạt (một lượt, QA độc lập).** Cả hai mode PASS exit 0; clipboard đổi khỏi sentinel với owner thuộc cây Firefox ở cả 3 lần đo (`sequence_delta` 9), oracle khớp (cohost tiêu đề/đếm/forbidden; guest exact ở cả 2 bước), VietQR 1/1/0 rồi cài lại guard và seen 0, sink guest 0 canary, clipboard xoá và xác minh, fingerprint chỉ khác sequence Auth 10→12. Khớp r9, trừ giới hạn canary của lượt cohost (QA7).

Hai luồng nay có bằng chứng runtime độc lập trên máy này, nhưng **không phải nghiệm thu**: V2/V2b/BH-07/V8 vẫn chưa nghiệm thu, không merge/deploy/pilot/BH-08. Các giới hạn ở mục 6 (một lượt, một máy, tiền đề clipboard không kiểm chứng được, fixture dùng một lần chưa review) vẫn giữ nguyên.

**Tóm tắt:** Lượt QA độc lập thứ ba PASS cả hai luồng (lifecycle 2 pha `precondition` exit 0 với gate 0/0 → 1/1; clipboard `cohost_copy` và `guest_qr` exit 0 với owner Firefox, oracle khớp, VietQR 1/1/0, sink sạch, clipboard đã xoá), fingerprint chỉ khác sequence Auth; QA2/QA6 đóng, QA1/QA4/QA5/QA7/QA8 còn P2, không có P0/P1.
