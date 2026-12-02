# QA độc lập Firefox headed mặc định — 02/12/2026

**Người chạy:** opencode, model `deepseek-v4.1-flash-free#high`, phiên độc lập (không tham gia viết/sửa harness, kịch bản, evidence hay tài liệu nào của các lượt 01/12). Quyền bị khoá theo yêu cầu: chỉ chạy 3 lệnh `git` đọc, 4 bộ controls offline, 2 script runtime có sẵn, và chỉ ghi được chính file báo cáo này.

**Không sửa** code/harness/evidence. Không xoá/đổi tên file trong `.build/`. Không đọc và không chép nội dung các file riêng tư (expected receiver, `*-ownership.json`, cấu hình Android private); báo cáo không chứa UUID fixture, số tài khoản, nội dung chuyển khoản, key/JWT.

**HEAD khi chạy:** `7bcea0ce19a507b827abed909b7e8fad4a5c9587` (`feat/bh07-completion-local`), 5 commit gần nhất: `7bcea0c`, `668b47c`, `6c82754`, `1be84d1`, `ccd410b`. `git status --short` chỉ có 2 mục untracked không liên quan (`.codex/anti-v4-read-session.local.json`, `claudecodeui/`), trước và sau khi chạy như nhau.

**Thời điểm:** 02/12/2026, khoảng 09:08–09:10 giờ VN (lifecycle `02:08:25Z`–`02:08:34Z`, clipboard `02:09:15Z`–`02:10:0xZ`).

---

## 1. Lệnh đã chạy

| # | Lệnh | Kết quả |
|---|---|---|
| 1 | `git status --short` | 2 untracked không liên quan, lặp lại y hệt sau khi chạy |
| 2 | `git log --oneline -5` | 5 commit như trên |
| 3 | `git rev-parse HEAD` | `7bcea0ce19a507b827abed909b7e8fad4a5c9587` |
| 4 | `pwsh -NoProfile -File scripts/bh07_browser/firefox_native_controls.ps1` | 16/16 PASS, `failed_controls: 0` (script in JSON, không in exit code) |
| 5 | `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_guarded_controls.ps1` | 23/23 PASS, `failed_controls: 0` |
| 6 | `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_twophase_controls.ps1` | 16/16 PASS, `failed_controls: 0` |
| 7 | `pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard_controls.ps1` | 30/30 PASS, `failed_controls: 0`, M1–M15 PASS |
| 8 | `pwsh -NoProfile -File .build/qa-firefox-20261202/qa_lifecycle.ps1` — lượt 1 | seed PASS, `served_mismatch=0`, `twophase_exit=3`, `cleanup_exit=0`, fingerprint trước/sau giống hệt |
| 9 | `pwsh -NoProfile -File .build/qa-firefox-20261202/qa_lifecycle.ps1` — lượt 2 (được phép sau PRECONDITION_FAILED) | dừng ở seed: `AssertionError: Do not reuse an ownership receipt`, `seed failed`, exit 1; harness không được gọi |
| 10 | `pwsh -NoProfile -File .build/qa-firefox-20261202/qa_clipboard.ps1` — lượt 1 | expected receiver tạo được rồi xoá (`expected_file_absent=True`), `served_mismatch=0`, `cohost_copy_exit=3`, `guest_qr_exit=3`, fingerprint trước/sau giống hệt |
| 11 | `pwsh -NoProfile -File .build/qa-firefox-20261202/qa_clipboard.ps1` — lượt 2 (được phép sau PRECONDITION_FAILED) | như lượt 1: `cohost_copy_exit=3`, `guest_qr_exit=3`, fingerprint không đổi |

Tiền đề quan sát được: 4 container `bh07-android-{db,auth,rest,kong}` đều `running` lúc bắt đầu và vẫn `running` khi kết thúc (`.build/qa-firefox-20261202/lifecycle/containers-initial.txt`, stdout `docker ps -a`), build web được phục vụ khớp hash provenance (`served_mismatch=0` cả 3 lượt), fixture `0099` của luồng clipboard tồn tại (script `read_copy_qr_expected.py` tạo được file expected).

---

## 2. Controls offline (nền, không phải runtime)

| Bộ | Kết quả | Hash do controls in ra |
|---|---|---|
| native | 16/16 PASS | `observer 88e7c1721fdc`, `common ba38388b21ea` — khớp lịch sử |
| guarded | 23/23 PASS | `common ba38388b…`, `guarded_run 5717dfad…`, `observer 88e7c172…` — khớp |
| twophase | 16/16 PASS | `twophase 059e75d57a3e`, `common ba38388b…`, `guarded_run 5717dfad…`, `observer 88e7c172…` — khớp bảng bàn giao; `handoff 60765deff58f` không có trong bảng đó |
| os clipboard | 30/30 PASS, M1–M15 | `harness 7872f58c03f9`, `template bf726458f6da`, `smoke 2818d07e9c8b`, `controls 538dbd2d7a90` — **khác** bảng trong handoff (xem QA2) |

Nghĩa: trên HEAD này, các guard/template/clipboard adapter đều vượt bộ controls offline của chính chúng. Đây không phải bằng chứng runtime Firefox.

---

## 3. Lifecycle hai pha `precondition` — NOT RUN

### 3.1. Lượt 1 (invocation `d0116aed9d64`, nhãn fixture `firefox`)

- Receipt `.build/bh07-firefox-headed-guarded-twophase/inv-d0116aed9d64/guarded-receipt.json` (bản sao nguyên văn ở `.build/qa-firefox-20261202/lifecycle/twophase-run.log`): `ok:false`, `verdict:PRECONDITION_FAILED`, `exit_code:3`, `collection_ok:false`, `run_invalid_occluded:false`, `invalid_reasons:[]`.
- Phase 1 `prepare_offline`: `attempted:false`; `precondition.reasons = [NOT_FOREGROUND, WINDOW_OCCLUDED]`. Mẫu `after_open`: foreground **không** thuộc cây Firefox; cửa sổ Firefox hiển thị duy nhất bị **1 cửa sổ khác che tỉ lệ hình học 1.0** (`occluding_coverage_ratio: 1.0`, `any_occluder: true`).
- Phase 2 `retry_online`: `NOT_RUN`, `attempted:false`. `same_session_for_phases: not_measured`, `both_phases_attempted:false`.
- Gate `offline` và `completed`: `attempted:false`, `exit_code:null` — không chạy. Không có file `.build/web-lifecycle-20261113/firefox-offline-db.json` / `firefox-completed-db.json` (glob không tìm thấy); chỉ có `firefox-seed.json`/`firefox-ownership.json` của lượt seed.
- Driver không chạy (`run_code_exit:null`), `open_exit:0`, `close_exit:0`, `cleanup_ok:true`, `cleanup_error:null`.
- Fixture dọn: `firefox-cleanup.json` = `{"created":true,"removed":true,"verified_absent":true,"remaining":{…7 khoá…:0}}`.
- Fingerprint trước/sau (`.build/qa-firefox-20261202/lifecycle/{before,after}-fingerprint.json`): **giống hệt từng byte** — 21 bảng, 92 dòng, `auth.refresh_tokens_id_seq` 9→9, sha256 `cfe23161256a…` cả hai. Không có thay đổi DB nào.

### 3.2. Lượt 2 (được phép chạy lại một lần)

- Dừng trước khi chạm harness: `python -I …/lifecycle_fixture.py seed firefox` trả `AssertionError: Do not reuse an ownership receipt` (`lifecycle_fixture.py:26`), script in `seed failed` và exit 1.
- Không có invocation mới, không có receipt mới, không driver, không gate, không thay đổi DB (fingerprint vẫn `cfe23161256a…`, 21/92, seq 9).
- Nguyên nhân: lượt 1 đã ghi `.build/web-lifecycle-20261113/firefox-ownership.json`; `cleanup` xoá dữ liệu DB nhưng **không** xoá receipt ownership, và fixture cấm seed lại cùng nhãn. Nhãn hợp lệ chỉ còn `firefox-r1..r3` (`lifecycle_fixture.py:23`), nhưng lệnh được duyệt dùng nhãn cố định `firefox` nên lượt chạy lại **không thể** thực hiện trong quyền hiện tại (QA1).

### 3.3. Đối chiếu với mục 6 bàn giao 01/12

| Hạng mục | 01/12 (mục 6) | QA 02/12 | Khớp? |
|---|---|---|---|
| Verdict / exit | PASS / 0 | PRECONDITION_FAILED / 3 | **Khác** (do tiền đề môi trường) |
| Harness | `firefox_headed_guarded_twophase.ps1` byte-identical | cùng hash `059e75d57a3e` | Khớp |
| Cùng session 2 pha | true | `not_measured` (phase 2 không chạy) | Không so được |
| Gate offline | PASS, 0 operation/audit, exact 0/0 | NOT RUN | Không so được |
| Gate completed | PASS, 1/1, exact 1/1 | NOT RUN | Không so được |
| Mẫu observer | 33/33 foreground, không che | 1 mẫu `after_open`: NOT_FOREGROUND + che 1.0 | **Khác**; không có mẫu during-run |
| Cleanup fixture | `verified_absent`, 7 đếm = 0 | `verified_absent`, 7 đếm = 0 | Khớp |
| Fingerprint | 21/75 dòng; chỉ `auth.refresh_tokens_id_seq` null→1 | 21/92 dòng; hoàn toàn không đổi (9→9) | Cùng dạng "không có thay đổi ngoài Auth"; số dòng khác vì DB đang mang fixture `0099` của luồng clipboard |
| Build phục vụ | 39 artifact, served khớp | `served_mismatch=0` (39 artifact theo provenance) | Khớp |

---

## 4. Firefox clipboard mức Windows — NOT RUN

### 4.1. Bốn receipt (2 lượt × 2 mode)

| Lượt | Mode | invocation | Verdict | exit | driver | clipboard |
|---|---|---|---|---|---|---|
| 1 | `cohost_copy` | `5e3157257489` | PRECONDITION_FAILED | 3 | `attempted:false` | `skipped_untouched` |
| 1 | `guest_qr` | `39b2bcd6b7d0` | PRECONDITION_FAILED | 3 | `attempted:false` | `skipped_untouched` |
| 2 | `cohost_copy` | `401388f4af09` | PRECONDITION_FAILED | 3 | `attempted:false` | `skipped_untouched` |
| 2 | `guest_qr` | `318bdae79b06` | PRECONDITION_FAILED | 3 | `attempted:false` | `skipped_untouched` |

Cả bốn: `precondition.reasons = [NOT_FOREGROUND, WINDOW_OCCLUDED]`; `both_steps_attempted:false`; `same_session_for_steps:not_measured`; `clipboard_pre_close_action` và `clipboard_cleanup_action` = `skipped_untouched`; `clipboard_cleared_verified:null`; `cleanup_ok:true`; `private_driver_ephemeral:true`, `private_driver_deleted_verified:true`.

Sink `.playwright-cli/`: audit `audit_ok:true`; `cohost_copy` **không** quét canary (`private_canary_scan_performed:false`), `guest_qr` quét canary và **0 khớp**.

Fingerprint trước/sau (`.build/qa-firefox-20261202/clipboard/{before,after}-fingerprint.json`): giống hệt, 21 bảng / 92 dòng, `auth.refresh_tokens_id_seq` 9→9, sha256 `cfe23161256a…`. Expected receiver tạo bởi `read_copy_qr_expected.py` rồi xoá, `expected_file_absent=True` cả hai lượt.

Không có lần nào chạm driver ⇒ **không** đo được: clipboard đổi khỏi sentinel, owner clipboard thuộc cây Firefox, sequence delta, oracle tiêu đề/đếm/forbidden, VietQR seen/fulfilled/escaped, so khớp chính xác Số tài khoản / Nội dung, xoá clipboard sau phiên.

### 4.2. Đối chiếu với r9 (01/12)

| Hạng mục | r9 (01/12) | QA 02/12 | Khớp? |
|---|---|---|---|
| `cohost_copy` | PASS exit 0 | PRECONDITION_FAILED exit 3 (2 lượt) | **Khác** |
| `guest_qr` | PASS exit 0, 2 bước | PRECONDITION_FAILED exit 3 (2 lượt) | **Khác** |
| Owner clipboard thuộc cây Firefox | có | NOT RUN | Không so được |
| VietQR fulfilled/seen/escaped | 1/1/0 rồi cài lại guard bước 2 | NOT RUN | Không so được |
| Sink canary | guest 0 khớp, cohost không quét | guest 0 khớp, cohost không quét (trên phiên không nạp dữ liệu) | Chỉ khớp hình thức, giá trị bằng chứng thấp |
| Cleanup driver tạm | đã xoá + xác minh | đã xoá + xác minh | Khớp |
| Fingerprint | 21/92, chỉ Auth 7→9 | 21/92, không đổi | Khác (không có login vì không chạy) |
| Harness/template | `91b540c` (hash không có trong bảng handoff) | HEAD `7bcea0c`; hash `7872f58c…`/`bf726458…` | **Khác bản code** (QA2) |

---

## 5. Phát hiện

| ID | Mức | file:dòng | Mô tả |
|---|---|---|---|
| QA1 | P2 | `.build/qa-firefox-20261202/qa_lifecycle.ps1:12` + `docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py:26` + `docs/reviews/bh07/machine_handoff_20261201.md:57` | Runbook QA dùng nhãn fixture cố định `firefox` và không dọn `*-ownership.json`; fixture cấm seed lại cùng nhãn, nên **lượt chạy lại được phép sau PRECONDITION_FAILED không thể thực hiện**. Handoff chỉ ghi "thư mục trống nên firefox-r1..r3 dùng lại được", không cảnh báo mỗi nhãn chỉ dùng một lần và không có bước đổi nhãn cho lượt lặp. Đề xuất: script nhận/ sinh nhãn duy nhất mỗi lượt (truyền `-FixtureLabel`), hoặc ghi rõ trong handoff "mỗi nhãn chỉ một lượt; lượt lặp phải đổi nhãn". |
| QA2 | P2 | `docs/reviews/bh07/firefox_os_clipboard_handoff_20261201.md:30-36` | Bảng "SHA-256 (từ output controls 30/30 PASS)" đã lỗi thời: controls trên HEAD in `harness 7872f58c…`, `template bf726458…`, `smoke 2818d07e…`, `controls 538dbd2d…`, khác b069e1b1/7d2a2c4f/26f19548/770a385e trong bảng; tên control OC10/OC14 và mutant M8 cũng đã đổi. Bảng này vốn thuộc vòng sửa 2, không phải bản r9 (`91b540c`) và càng không phải HEAD. Đề xuất: ghi rõ mốc của từng hash hoặc cập nhật bảng kèm commit. |
| QA3 | P2 | `.build/qa-firefox-20261202/qa_launch.ps1:14` + `docs/reviews/bh07/machine_handoff_20261201.md:27` | Cả 3 phiên headed của QA đều bị guard từ chối `NOT_FOREGROUND` + `WINDOW_OCCLUDED`, nên không có bằng chứng runtime độc lập. Nguyên nhân cụ thể NOT RUN (không đo tên tiến trình/cửa sổ che). Giả thuyết chưa kiểm chứng: phiên QA chạy `-WindowStyle Hidden` nên không có cửa sổ cha foreground để Windows cho Firefox lên foreground, khác điều kiện đã chạy được ngày 01/12 (terminal điều phối đang active). Đề xuất: chạy QA headed từ terminal hiển thị, hoặc ghi tiền đề "cửa sổ cha foreground" vào runbook QA. |

Không có P0/P1. Cả 3 phát hiện là quy trình/tài liệu; không phát hiện lỗi fail-open của guard hay harness (guard từ chối đúng, DB/clipboard không bị chạm).

---

## 6. NOT RUN và giới hạn

**NOT RUN (không có bằng chứng):**
- Lifecycle: gate offline, gate completed, phase 2 `retry_online`, `same_session_for_phases`, mẫu during-run, đối chiếu operation/audit 0→1, 2 charge/0 payment, actor của audit.
- Clipboard: toàn bộ driver của cả 2 mode ở cả 2 lượt; oracle tiêu đề/đếm/forbidden; VietQR seen/fulfilled/escaped; owner clipboard; sequence delta; so khớp Số tài khoản/Nội dung; xoá clipboard sau phiên.
- Lượt chạy lại lifecycle sau khi bị PRECONDITION_FAILED (bị chặn bởi nhãn, QA1).
- Nguyên nhân/cửa sổ cụ thể gây che (QA3).
- Android/mobile, Safari/native, staging/production, các cổng V2/V2b/V3/V5/V7: ngoài phạm vi. Emulator chỉ được thu nhỏ cửa sổ (`emulator_windows_minimized=3` rồi `2`), không chạy matrix Android và không liên quan kết luận này.

**Giới hạn:**
- Một máy, một màn hình, một phiên; mỗi luồng chỉ chạy đúng một lượt + một lượt lặp được phép.
- Tiền đề clipboard do chủ dự án duyệt (máy riêng, không thao tác, không tiến trình clipboard song song) **không quan sát được** trong lượt này; tại thời điểm chạy, desktop lại có cửa sổ khác che Firefox — tức điều kiện "không bị che" không đạt, không suy ra được gì về sản phẩm.
- Kết quả chỉ nói về HEAD `7bcea0c`; chạy một lần không loại trừ yếu tố riêng của máy.
- Báo cáo này không đánh giá tính đúng của harness ngoài những gì controls offline và receipt đã thể hiện.

---

## 7. Kết luận QA độc lập

- **Lifecycle hai pha `precondition`: Chưa đạt (NOT RUN).** Không có bằng chứng runtime độc lập cho luồng này: lượt 1 bị guard từ chối vì cửa sổ Firefox không foreground và bị che 100% (driver không chạy, DB sạch, fixture dọn, fingerprint không đổi), lượt lặp bị chặn ở seed (QA1). Guard hành xử fail-closed đúng; nhưng QA **không** xác nhận được kết quả PASS ngày 01/12.
- **Firefox clipboard mức Windows (`cohost_copy`, `guest_qr`): Chưa đạt (NOT RUN).** Bốn receipt trên hai lượt đều PRECONDITION_FAILED trước driver; clipboard `skipped_untouched`, owner/clipboard/VietQR/oracle/xoá clipboard chưa đo, DB và fingerprint không đổi.

Không ghi nghiệm thu V2/V2b/BH-07/V8; không merge/deploy/pilot/BH-08. Hai luồng cần một lượt QA độc lập khác trên desktop không bị che (và với runbook sửa QA1) trước khi có kết luận Đạt/Chưa đạt về runtime.
