# Bàn giao sang máy khác — 01/12/2026

Chủ dự án yêu cầu soạn tài liệu để tiếp tục trên máy khác. Ủy quyền commit/push nhánh `feat/bh07-completion-local` để đồng bộ (10/11) vẫn áp dụng; không phải phê duyệt merge main, deploy, pilot hay BH-08. **Toàn V2/V2b/BH-07/V8 chưa nghiệm thu.**

## 1. Trạng thái mang theo (30/11–01/12)

Điều phối: Claude Code; người triển khai: AGY CLI; người review: Codex CLI. Chi tiết từng mốc ở đầu `AGENTS.md`.

| Mốc | Kết quả | Tài liệu |
|---|---|---|
| Observer cửa sổ native + runner tái hiện | Đạt offline (Codex R4) | [runtime không che](firefox_native_repro_runtime_20261130.md) |
| Thí nghiệm che cửa sổ | Che ⇒ stall Firefox headed (8/8 FAIL), bỏ che hoặc tắt occlusion tracking ⇒ PASS | [occlusion](firefox_occlusion_runtime_20261130.md) |
| Harness guard 1 pha `56f7f8a` | Đạt offline sau Codex sửa GH13/GH14 | [review R4](firefox_headed_guarded_review_r4_20261201.md) |
| Lifecycle pha 1, Firefox headed mặc định | PASS (lần 3; 2 lần đầu bị guard từ chối vì không foreground) | [pha 1](firefox_lifecycle_p1_runtime_20261201.md) |
| Harness 2 pha cùng session `2266d52` | Codex sửa trực tiếp TP1/TP2/TP8/TP10 sau 2 vòng AGY | [review R3](firefox_headed_twophase_review_r3_20261201.md) |
| Lifecycle 2 pha đầy đủ, Firefox headed mặc định | **PASS** một lượt: gate offline 0 và completed đúng 1 operation/audit cho request; cùng document | [2 pha](firefox_lifecycle_2p_runtime_20261201.md) |

**Review báo cáo 2 pha:** Codex xhigh Đạt sau L21–L24 (kiểm lại 3 lần, xem cuối [review 2 pha](firefox_lifecycle_2p_runtime_review_20261201.md)). Không còn việc dở trong vòng điều phối hiện tại.

**Còn NOT RUN / mở:** Firefox clipboard; mode `pref_off` chạy thật; QA trình duyệt độc lập (mọi runtime trên do điều phối viên chạy); Safari/native/mobile; staging/production; các quyết định V2b/V3/V5/V7 trong [ma trận](bh07_completion_status_20261110.md). Giới hạn đã khai: harness TP1 (document đổi đúng lúc click ⇒ POST có thể tới fixture trước khi oracle báo FAIL).

## 2. Quy định điều phối hiện hành

- AGY: `agy --model gemini-4-hydrogen-xhigh --effort xhigh --mode accept-edits --print-timeout 0 --settings <file> "--print=<prompt>"`. Prompt phải gắn vào `--print=`. Chế độ không tương tác tự chặn mọi lệnh shell/đọc file ngoài allowlist: cấp đúng lệnh qua `--settings` (`{"permissions":{"allow":["command(<lệnh>)","read_file(<file>)"]}}`), tiếp tục bằng `-c`. Không dùng `--dangerously-skip-permissions`.
- **AGY sửa tối đa 2 vòng** mỗi gói (từ 01/12). Sau đó Codex sửa trực tiếp phần còn lại theo ủy quyền, ghi rõ không độc lập; rủi ro chấp nhận phải hỏi chủ dự án.
- Codex review: `codex exec -m gpt-6.2-sol -c 'model_reasoning_effort="xhigh"' --sandbox workspace-write -` (prompt qua stdin). Mặc định chạy effort thấp/none nên luôn truyền cờ. Sandbox Codex không khởi chạy được `pwsh`: điều phối viên chạy controls và đưa đường dẫn log cho Codex.
- Firefox headed chỉ chạy khi chủ dự án **không thao tác trên máy Windows** (chỉ nhắn qua remote); nếu không, guard trả `PRECONDITION_FAILED/NOT_FOREGROUND` và không chạy driver.

## 3. Thiết lập máy mới

```powershell
git fetch origin
git switch feat/bh07-completion-local
git pull --ff-only origin feat/bh07-completion-local
npx skills experimental_install   # tạo lại junction .claude/skills từ skills-lock.json
```

Công cụ máy cũ (đối chiếu phiên bản): Flutter 3.47.9, Docker 29.9.3, Python 3.15.0, Node v26.13.0, PowerShell 7.6.6, `@playwright/cli` 0.1.22 cài global (`npm i -g @playwright/cli@0.1.22`) với trình duyệt Playwright Firefox `firefox-1553`, codex-cli 0.169.0 (đăng nhập ChatGPT), agy 1.5.10 (kiểm `agy models` có `gemini-4-hydrogen-xhigh`). Bộ controls offline chạy được ngay sau khi có PowerShell 7:

```powershell
pwsh -NoProfile -File scripts/bh07_browser/firefox_native_controls.ps1          # 16/16
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_guarded_controls.ps1  # 23/23
pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_twophase_controls.ps1 # 16/16
```

Ghi nhận máy cũ: pwsh từng crash ngẫu nhiên một lần (`0xC0000005`) khi chạy guarded controls; chạy lại thì PASS.

## 4. Không đi theo Git — phải tạo lại

`.build/` bị Git bỏ qua: stack Supabase local `bh07-android-*`, cấu hình riêng `.build/android-local-private/` (JWT secret, mật khẩu DB), anon key, bản build web, fixture receipt, log thô. **Không chép secret qua kênh khác.** Tạo mới trên máy mới bằng các script đã lưu trong [machine_handoff_20261201_tools](machine_handoff_20261201_tools/) (đường dẫn đã chuyển sang tương đối, chạy từ gốc repo, không chứa secret):

1. `python -I docs/reviews/bh07/machine_handoff_20261201_tools/setup_android_local_stack.py` — dựng 4 container `bh07-android-{db,auth,rest,kong}` trên network nội bộ, sinh secret mới vào `.build/android-local-private/`, áp toàn bộ `supabase/migrations`, seed `scripts/bh07_http/seed.sql` và UI seed, ghi `.build/android-local-runtime/flutter-local.json`. Chỉ chạy khi chưa có container/network cùng tên. Anon key do script này sinh chỉ sống 2 giờ.
2. `python -I docs/reviews/bh07/machine_handoff_20261201_tools/renew_local_anon.py` — gia hạn anon key 24 giờ cho stack **local** (chủ dự án đã duyệt 30/11), cập nhật Kong + `flutter-local.json`, sao lưu bản cũ, chỉ in sha12. Khởi động lại Kong sau khi chạy (Kong đọc cấu hình lúc start).
3. `flutter build web --profile --dart-define-from-file=.build/android-local-runtime/flutter-local.json`, rồi phục vụ `python -I -m http.server 8088 --bind 127.0.0.1 --directory build/web`. Sau build, khôi phục các file plugin registrant nếu chỉ đổi xuống dòng (`git checkout -- linux/flutter macos/Flutter/GeneratedPluginRegistrant.swift windows/flutter`).
4. Fingerprint DB trước/sau: `python -I docs/reviews/bh07/machine_handoff_20261201_tools/db_fingerprint.py <out.json>`.

Baseline DB máy mới sẽ do seed tạo lại; ghi baseline mới (số bảng/dòng, Auth sequence) thay vì so với 21/94/Auth 100 của máy cũ. Mẫu chạy lifecycle 2 pha trọn gói (seed fixture → serve → harness → cleanup → tắt stack): [run_2p_r3.ps1](firefox_lifecycle_2p_20261201_evidence/run_2p_r3.ps1) (dùng nhãn fixture chưa có receipt; trên máy mới `.build/web-lifecycle-20261113/` trống nên `firefox-r1..r3` đều dùng lại được).

## 5. Bước tiếp đề xuất

1. Lặp lại lifecycle 2 pha trên máy mới (một máy khác giúp loại trừ yếu tố riêng của máy cũ), lý tưởng do người không tham gia sửa harness chạy để có QA độc lập.
2. Firefox clipboard và `pref_off` nếu chủ dự án cần; sau đó đối chiếu ma trận BH-07 để chọn cổng tiếp theo.

Không tiếp tục process/job ID của máy cũ. Giữ nguyên byte các evidence lịch sử.

## 6. Ghi nhận khi dựng lại trên máy mới (01/12, Claude Code điều phối)

- Sửa `setup_android_local_stack.py`: (1) khi đổi sang đường dẫn tương đối, comment `# run from repo root` bị chèn giữa dòng 3 làm mất khai báo `out`/`private` (`NameError`); (2) script chưa ghi `flutter-local.json` như mục 4 mô tả — đã thêm (`APP_ENV=test`, `SUPABASE_URL`, `SUPABASE_ANON_KEY`). Bản sửa (2) mới kiểm cú pháp; trên máy này file được tạo một lần bằng script tạm từ anon key trong `kong.json`, chưa chạy lại toàn bộ script đã sửa.
- Cổng 54321 có thể bị stack Supabase CLI `supabase_*_badminton-hub` chiếm (trên máy này 11 container đang chạy khi Docker khởi động, `supabase_kong` restart `unless-stopped`, map 54321; điều phối đã `docker stop`, không xoá). Dừng stack đó trước khi dựng `bh07-android-*`. Trạng thái stack CLI và restart policy thu lại sau lượt r1: [env_check.log](machine_newsetup_20261201_evidence/env_check.log); trạng thái "đang chạy, giữ 54321" lúc dựng là ghi nhận của điều phối.
- Baseline máy mới sau seed: 21 bảng public / 75 dòng, `auth_refresh_seq` null, sha256 `aabc8a9f169c` (= fingerprint trước r1). Auth/REST qua Kong với anon key gia hạn (sha12 `fb035c7f0f94`) trả 200 và phiên bản công cụ: thu lại sau r1 trong [env_check.log](machine_newsetup_20261201_evidence/env_check.log) (Flutter 3.47.6, Docker 29.10.1, Python 3.12.7, Node v24.21.0, PowerShell 7.7.0, `@playwright/cli` 0.1.22 + `firefox-1553`, codex-cli 0.167.2, agy 1.5.20 có `gemini-4-hydrogen-xhigh`; đầu phiên agy báo 1.4.12, nên phiên bản agy lúc r1 không chắc chắn). `flutter build web --profile` exit 0 là ghi nhận của điều phối, không lưu log; artifact build được đối chiếu qua provenance/served hash của r1.
- Analyze 0 issue, 250 Flutter PASS + 1 skip — chạy lại và lưu log sau r1 cùng source: [analyze](machine_newsetup_20261201_evidence/flutter_analyze.log), [test](machine_newsetup_20261201_evidence/flutter_test_tail.log). Ba bộ controls offline do chủ dự án chạy trực tiếp trên máy này (lean-ctx chặn agent chạy `pwsh <script>` lúc đó): native 16/16, guarded 23/23, twophase 16/16, `failed_controls` 0. Guarded có file output gốc kèm exit 0 ([log](machine_newsetup_20261201_evidence/controls_guarded_owner_run.log)); native và twophase do điều phối chép nguyên văn stdout từ phiên, không có exit code in ra ([bản chép](machine_newsetup_20261201_evidence/controls_native_twophase_owner_run.txt)). `file_sha256` trong output khớp hash lịch sử (common `ba38388b21ea`, observer `88e7c1721fdc`). Đây là controls offline, không phải runtime lifecycle.
- `lifecycle_fixture.py` (evidence 13/11, hash ghim trong manifest) gán cứng `docker.exe` của máy cũ. Theo quyết định chủ dự án, không sửa file: chủ dự án tạo bằng quyền admin bản sao `docker.exe` tại đúng đường dẫn đó; sha256 bản sao trùng `docker.exe` trong PATH (29.10.1, [env_check.log](machine_newsetup_20261201_evidence/env_check.log)). Repo và harness đã review giữ nguyên byte.
- **Lifecycle 2 pha trên máy mới: PASS một lượt (01/12, 11:17 giờ VN)**, Firefox headed mặc định, mode `precondition`, harness `firefox_headed_guarded_twophase.ps1` không đổi byte, nhãn fixture `firefox-r1`, invocation `28334fd3545d`. Source `7a03068` (app 0 dòng khác `3cf37d0`), build profile 39 artifact, served hash lệch 0. Phase 1 `prepare_offline` PASS → gate offline PASS (`in_progress`, `complete_operations`/`completed_audits` 0, exact_request 0/0) → phase 2 `retry_online` cùng session PASS → gate completed PASS (`completed`, `complete_operations` 1 và `completed_audits` 1, exact_request operations/audits 1/1, 2 charge 100.000, payments 0). Phạm vi đếm theo SQL của `lifecycle_fixture.py`: `complete_operations` đếm request nối qua audit của buổi; exact operation lọc theo request, `complete_session` và Owner; exact audit lọc theo buổi, request và `SESSION_COMPLETED`. Kiểm trực tiếp actor của audit: NOT RUN. 33/33 mẫu observer (tại các thời điểm lấy mẫu) foreground/không che/không thu nhỏ/không cloaked. Fixture dọn: `verified_absent`, 7/7 số đếm cleanup của fixture bằng 0 theo bộ lọc của script. Fingerprint trước/sau (hash hàng các bảng public, dump schema, thuộc tính role, sequence public/auth): 21 bảng/75 dòng, các phần đo được khớp; khác duy nhất `auth.refresh_tokens_id_seq` null→1, phù hợp với một lần đăng nhập Owner — quy delta cho một sự kiện Auth cụ thể NOT RUN. Script chạy [run_2p_nm_r1.ps1](machine_newsetup_20261201_evidence/run_2p_nm_r1.ps1) là bản chuyển thể của `run_2p_r3.ps1`: fingerprint bằng `db_fingerprint.py`, provenance sinh cho build máy mới, **yêu cầu stack `bh07-android-*` đã chạy và sẵn sàng trước khi lấy baseline** (bỏ phần start/readiness/stop của bản cũ; r1 bắt đầu với 4 container `running`), để stack chạy sau khi xong; trạng thái cuối chỉ có dòng `docker ps` trong stdout của lượt chạy. Receipt/log thô giữ ở `.build/` (có UUID fixture, không commit). **Do điều phối viên chạy, không phải QA độc lập.** Codex xhigh review vòng 1: [review](firefox_lifecycle_2p_newmachine_review_20261201.md) Chưa đạt, 5 P2 NM1–NM5 về cách ghi/bằng chứng (receipt PASS được xác nhận); mục này đã sửa theo đó; vòng 2 đóng NM1–NM5, mở NM6 P2 (bốn log bị `*.log` loại khỏi Git) → điều phối force-add tại `06185c5` (nội dung không đổi); vòng 3 xác minh NM6 — **Đạt trong phạm vi ghi nhận mục 6, 0 P0/P1/P2 mở**. Full V2/BH-07/V8 chưa nghiệm thu.

## 7. Lifecycle 2 pha mode `pref_off` trên máy mới (01/12, chủ dự án yêu cầu "Chạy thật mode pref_off")

- **PASS một lượt (11:43–11:43:58 giờ VN)**, harness `firefox_headed_guarded_twophase.ps1` không đổi byte, `-Mode pref_off`, nhãn fixture `firefox-r2`, invocation `ffa0295074dc`, cùng build/stack/anon với mục 6. Script [run_2p_nm_poff_r2.ps1](machine_newsetup_20261201_evidence/run_2p_nm_poff_r2.ps1) chỉ khác bản r1 ở nhãn, mode và thư mục ra.
- Receipt: `verdict` PASS, exit 0, `same_session_for_phases` true, `run_invalid_occluded` false, `invalid_reasons` rỗng, `cleanup_ok` true. Config gửi Playwright: `headless:false` + `firefoxUserPrefs` `widget.windows.window_occlusion_tracking.enabled=false`; `declared_deviation.is_deviation=true` (nguồn duyệt: chủ dự án phiên 30/11 sau [occlusion](firefox_occlusion_runtime_20261130.md); không phải chấp nhận rủi ro bằng file).
- Gate offline PASS (`in_progress`, complete_operations/completed_audits 0, exact_request 0/0) → gate completed PASS (`completed`, 1/1, exact_request 1/1, 2 charge 100.000, payments 0); phạm vi đếm SQL như mục 6. 33/33 mẫu observer foreground/không che/không thu nhỏ/không cloaked tại thời điểm lấy mẫu. Fixture dọn, 7/7 số đếm cleanup 0. Fingerprint trước/sau: chỉ khác `auth.refresh_tokens_id_seq` 1→2, phù hợp với một lần đăng nhập Owner (quy cho sự kiện cụ thể NOT RUN).
- **Giới hạn:** pref chỉ được chứng minh ở config đã gửi; việc Firefox thực sự áp dụng pref (đọc lại trong trình duyệt) NOT RUN. Desktop không bị che trong lượt này nên lượt này **không** kiểm khả năng chịu che khuất của `pref_off`; kết quả `pref_off` không xác lập hành vi trình duyệt mặc định. Receipt/log thô giữ ở `.build/` (có UUID fixture). Điều phối viên chạy, không phải QA độc lập; Codex xhigh review chung với mục 8. Full V2/BH-07/V8 chưa nghiệm thu.

## 8. Lifecycle 2 pha `pref_off` có cửa sổ che (01/12, chủ dự án chọn phương án 2)

- **PASS một lượt; tại cả 33 thời điểm lấy mẫu, cửa sổ Firefox bị che toàn phần (độ che hình học 1.0)**, harness không đổi byte, `-Mode pref_off`, nhãn `firefox-r3`, invocation `c3e55e72502e`, cùng build/stack/anon với mục 6–7. Cửa sổ che: chạy nguyên [occluder.ps1](firefox_occlusion_20261130_evidence/occluder.ps1) của thí nghiệm 30/11 (TopMost không viền phủ màn hình chính; timer WinForms 900 s chỉ tự đóng khi vòng lặp UI còn phản hồi, không phải giới hạn tuyệt đối; sha256 `6b74de765904`). Wrapper yêu cầu mở occluder rồi đợi 3 s trước khi gọi harness (`started_utc` đóng dấu sau lần đợi, khoảng 0,9 s trước mốc bắt đầu của receipt); `occluder_r3.json` ghi cùng tiến trình occluder còn sống ở hai đầu lượt harness và `stopped_exited=true` ở bước kiểm cuối; trong `finally`, wrapper chỉ gọi `Stop-Process -Id <PID occluder>` nếu tiến trình còn sống ([occluder_r3.json](machine_newsetup_20261201_evidence/occluder_r3.json), [script](machine_newsetup_20261201_evidence/run_2p_nm_poff_occl_r3.ps1)).
- Receipt: PASS, exit 0, cùng session, `run_invalid_occluded` false, `invalid_reasons` rỗng, `cleanup_ok` true, config có `firefoxUserPrefs` tắt occlusion tracking, `declared_deviation.is_deviation` true. **33/33 mẫu observer: cửa sổ Firefox đang hiển thị bị đúng 1 cửa sổ khác che, tỉ lệ che 1.0**, `any_occluder` true; foreground vẫn trong cây Firefox. Observer không ghi PID của cửa sổ che; việc đó là cửa sổ occluder là suy luận từ thời gian sống của process occluder bao trùm lượt harness.
- Gate offline PASS (0/0, exact 0/0) → gate completed PASS (1/1, exact 1/1, 2 charge 100.000, payments 0), phạm vi đếm như mục 6. Fixture dọn, 7/7 số đếm 0. Fingerprint chỉ khác `auth.refresh_tokens_id_seq` 2→3.
- **Ý nghĩa và giới hạn:** r3 là một lượt lifecycle hai pha cấu hình `pref_off` PASS; observer ghi độ che hình học 1.0 tại 33 thời điểm lấy mẫu (không chứng minh che liên tục giữa các mẫu). Thí nghiệm 30/11 là probe input khác kịch bản: 6/6 FAIL với tracking mặc định (hai cấu hình render, có mẫu che trong probe) và 2/2 FAIL với pref đặt `true` tường minh (mỗi ca chỉ một mẫu che `after_open`); không phải cùng điều kiện, nên r3 chỉ phù hợp với giả thuyết tracking góp phần, không phải đối chứng trực tiếp. Một lượt, một máy/màn hình; không chạy đối chứng `precondition`/mặc định bị che trong lượt này (với mẫu `after_open` đầy đủ ghi nhận bị che như trong r3, mode `precondition` chặn driver và ghi `PRECONDITION_FAILED`; nếu che chỉ xuất hiện sau precheck, guard có thể ghi `RUN_INVALID_OCCLUDED`). Việc Firefox thực sự áp dụng pref NOT RUN (chỉ chứng minh ở config). Kết quả không xác lập hành vi Firefox mặc định. Điều phối viên chạy, không phải QA độc lập; Codex xhigh review mục 7–8 tại [firefox_lifecycle_poff_newmachine_review_20261201.md](firefox_lifecycle_poff_newmachine_review_20261201.md). Full V2/BH-07/V8 chưa nghiệm thu.

## 9. Máy Android ảo (01/12, chủ dự án yêu cầu "Tạo máy android ảo để test môi trường android")

- Cài mức user, không admin: Microsoft OpenJDK 17.0.21 (zip, `%LOCALAPPDATA%\Programs\jdk17`); Android cmdline-tools `16111833` (SHA-1 khớp repository Google) vào `%LOCALAPPDATA%\Android\Sdk`; biến user `JAVA_HOME`, `ANDROID_HOME`, `PATH`. Gói SDK: `platform-tools`, `emulator`, `platforms/android-36`, `build-tools/37.0.0` (Gradle tự thêm 36.0.0), `system-images/android-36/google_apis/x86_64`, `ndk/28.2.13676358`. Lưu ý: `sdkmanager` bản 2026 chuyển sang `android sdk` và tách tên gói theo `;` — phải dùng dạng `/` (vd `ndk/28.2.13676358`); Gradle tự cài NDK thất bại vì lý do đó, phải cài tay. Winget cài JDK MSI bị treo (chờ UAC), đã dừng.
- Emulator: WHPX (10.0.26100) usable qua Hyper-V; AVD `bh07_api36` (Pixel 7, x86_64); `emulator-5554` Android 16 boot xong. `flutter config --android-sdk` đã trỏ SDK.
- App: `flutter build apk --debug --dart-define-from-file=.build/android-local-runtime/flutter-local.json` PASS (145 s), cài lên emulator, `adb reverse tcp:54321 tcp:54321` để app dùng `127.0.0.1:54321` (APP_ENV=test chỉ chấp nhận host loopback), mở app lên màn hình Khách ([ảnh](machine_newsetup_20261201_evidence/android_emulator_guest_launch.png), [script](machine_newsetup_20261201_evidence/android_app_build_install.ps1)). Chưa đăng nhập, chưa chạy matrix Android §4.3; V2 Android vẫn chưa nghiệm thu; emulator thay thiết bị thật cần owner chấp thuận theo §4.3.
