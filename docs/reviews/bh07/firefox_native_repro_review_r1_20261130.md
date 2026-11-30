# Review độc lập vòng 1 — Firefox native-window repro

**Chưa đạt AGY Phase 1.** Runner có thể quy mẫu cho Firefox ngoài phiên đang đo, đóng nhầm phiên trùng tên và trả thành công ở cấp tổng hợp khi probe FAIL. Observer có thể biến lỗi đọc Win32 thành số đo hợp lệ. Nguyên nhân stall Firefox ngày 17/11 vẫn UNKNOWN.

Phạm vi gồm ba script và tài liệu bàn giao AGY chưa commit trên `feat/bh07-completion-local`, HEAD `a0c933391c13e36d047a3c9a3d7b170d96190f04`. Tệp kế hoạch chưa track được dùng làm yêu cầu đầu vào. [AGY Phase 1](../../superpowers/plans/2026-11-30-bh07-firefox-native-window-repro.md#agy-phase-1-tooling-only-no-browser-run) · [Runtime 17/11](firefox_headed_input_runtime_20261117.md)

## Kiểm chứng độc lập

- `git status --short --branch`, `git rev-parse HEAD` và `git diff --exit-code a0c933391c13e36d047a3c9a3d7b170d96190f04` xác nhận đúng nhánh, đúng HEAD và không có delta tracked. Probe gốc và software config lịch sử khớp base.
- `pwsh -NoProfile -File scripts/bh07_browser/firefox_native_controls.ps1` trả exit 1 ở bước khởi chạy. Windows báo `Program 'pwsh.exe' failed to run: Access is denied`. `Get-Command pwsh -All` chỉ tìm thấy bản WindowsApps. Suite chưa chạy nên không có số PASS/FAIL độc lập.
- Trong Windows PowerShell 5.1, trích nguyên văn các hàm từ AST bằng `[System.Management.Automation.Language.Parser]::ParseFile(...)` và gọi với dữ liệu giả trong bộ nhớ. `Test-MsPlaywrightFirefoxPath` nhận đường dẫn Windows chuẩn. `Select-PlaywrightFirefoxPids` nhận cả PID 100 tạo trước `open` 1 giây và PID 200 tạo sau 1 giây, hai root độc lập. `Test-ProbeSafetyAndOutcome` trả `{"safety_ok":true,"probe_status":"PASS"}` khi cờ là chuỗi `"true"` và bộ đếm là chuỗi `"0"`. `Test-LoopbackBaseUrl` nhận URL có fragment rồi kế hoạch chuẩn hóa lại origin cố định.
- Thử mutant trong bộ nhớ bằng cách bỏ dòng gọi `Invoke-NpxPlaywright -ExePath $npxExe -ArgList $closeCmdArgs` khỏi chuỗi source và chạy lại regex của control #10. Kết quả vẫn `True`. Các tình huống còn lại dưới đây được truy vết từ source.

## Phát hiện

### NR1 · P1 — PID không gắn với phiên vừa mở

`scripts/bh07_browser/firefox_native_repro.ps1:70,98–165,697–722,752,784`. Danh sách CIM chỉ có Firefox, nên cây cha dừng ở tiến trình trung gian khác executable. Bộ lọc chấp nhận mọi root mới có một segment bất kỳ tên `ms-playwright`, kể cả tiến trình tạo trong 2 giây trước `open`. Hai lượt Playwright song song có thể bị gộp và ghi cả PID/HWND của lượt ngoài vào receipt. Nếu root đúng xuất hiện muộn hơn, vòng poll dừng ngay ở PID ngoài đầu tiên. Các mẫu sau đó tái dùng PID số mà không kiểm lại thời điểm tạo, nên cũng có thể bỏ sót con sinh muộn hoặc nhầm khi PID được tái sử dụng. `root_pids` còn vượt trần 64 độc lập với `pids`.

**Cách sửa.** Xác thực root thuộc launcher hoặc profile riêng của đúng phiên, đường dẫn thực dưới cache Playwright đã xác định và mốc tạo từ khi mở. Từ chối root mơ hồ, kiểm PID cùng thời điểm tạo khi lấy mẫu và áp dụng trần nhất quán. Bổ sung control hai root cùng cache, mốc −1 giây và root ngoài xuất hiện trước.

### NR2 · P1 — Cleanup có thể đóng phiên của lượt khác

`scripts/bh07_browser/firefox_native_repro.ps1:574–593,695–707,791–798`. Tên phiên chỉ dựa trên số thứ tự và case. Hai runner dùng hai OutDir khác nhau vẫn dùng cùng tên, và một phiên sót lại cũng trùng tên. `finally` luôn gọi `close`, kể cả khi lấy snapshot trước `open` ném lỗi hoặc `open` thất bại. Khi tên trùng, thao tác này có thể đóng phiên cũ hoặc của lượt khác dù source không gọi lệnh kill trực tiếp.

**Cách sửa.** Dùng tên duy nhất theo invocation và case, quản lý trạng thái sở hữu từ lúc bắt đầu mở, kể cả mở dở. Cleanup chỉ tác động đến tên riêng đã cấp. Kiểm bằng launcher giả với phiên tồn tại, lỗi trước open, lỗi mở dở và hai lượt đồng thời.

### NR3 · P1 — Timeout chưa bảo đảm hoàn tất cleanup

`scripts/bh07_browser/firefox_native_repro.ps1:317–333,701,722–725,738–765,784,791–799`. `open` và `close` chạy đồng bộ ngoài deadline. Observer cũng chạy đồng bộ ngay trong vòng chờ. Nếu observer hoặc native command kẹt, vòng điều phối không thể kiểm lại deadline. `Stop()` và `Dispose()` chạy đồng bộ, nuốt lỗi và không xác minh native child đã thoát. Nếu `close` ném lỗi, case còn mất receipt vì luồng nhảy thẳng ra catch ngoài.

**Cách sửa.** Đặt hạn cho từng bước có thể chặn, giữ handle của tác vụ do runner tạo và chờ xác nhận thoát với giới hạn rõ ràng. Ghi cleanup thất bại vào receipt. Dùng child giả bị treo để kiểm thời gian trả về, số mẫu và trạng thái cleanup.

### NR4 · P1 — Đầu vào thay thế được probe, observer và cấu hình baseline

`scripts/bh07_browser/firefox_native_repro.ps1:8–10,187–210,514–545,587–592,336–355`. `-ProbePath` chỉ cần chứa các marker, nên probe sửa hành vi vẫn vào lịch chạy. `-ObserverPath` chấp nhận script khác và chạy script đó trực tiếp. Software config chỉ kiểm ba giá trị, nên bản thêm `launchOptions.args`, `proxy` hoặc Firefox prefs khác vẫn qua, làm mất tính so sánh với baseline 17/11. Hash phần mềm được tính trước nhưng CLI đọc lại tệp gốc khi mở, nên receipt có thể mô tả bytes khác bytes được sử dụng.

**Cách sửa.** Cố định probe, observer và hai cấu hình trong đường chạy thật. Dùng bytes cấu hình đã xác thực để tạo bản chạy riêng, kiểm nhận diện nội dung trước khi dùng. Giữ dữ liệu tiêm cho tests offline qua hàm thuần.

### NR5 · P1 — OutDir chỉ được chặn theo chuỗi và được chèn thẳng vào JavaScript

`scripts/bh07_browser/firefox_native_repro.ps1:201–210,469–492,662–672,700–703,904–905`. Guard chỉ kiểm reparse point ở chính thư mục đích. Nếu `.build/junction` trỏ ra ngoài và đặt OutDir là `.build/junction/subdir`, prefix vẫn hợp lệ và `subdir` có thể chưa tồn tại hoặc là thư mục thường. Tệp output có sẵn cũng có thể là link. Ngoài ra, đường dẫn Windows hợp lệ như `.build/QA's run` làm vỡ literal JavaScript của screenshot, dù dry run báo hợp lệ. Đường `open`/ `close` dùng cwd của người gọi, trong khi runspace `run-code` đổi sang repo root. Khi gọi script từ thư mục khác, đường dẫn config tương đối và namespace CLI có thể lệch giữa hai bước.

**Cách sửa.** Kiểm toàn bộ đoạn đường dẫn thực từ repo root, tạo thư mục riêng chưa tồn tại và tránh ghi qua link. Encode đường dẫn screenshot thành literal JSON. Dùng cùng repo cwd cho cả ba lệnh CLI và kiểm từ cwd khác trong control launcher giả.

### NR6 · P1 — Trạng thái tổng hợp có thể báo thành công khi kết quả sai hoặc thiếu

`scripts/bh07_browser/firefox_native_repro.ps1:248–277,375–399,775–782,811–821,887–907`. Probe FAIL sạch giữ được `case_ok:false`, nhưng `summary.ok` và exit chỉ nhìn infra, nên cả lượt toàn FAIL vẫn có `ok:true` và exit 0. JSON parse được nhưng status lạ cũng có thể vào nhánh đó. So sánh PowerShell ép kiểu làm chuỗi `"true"`/ `"0"` qua safety gate. Số `probe_pass_count` còn đếm PASS trước khi kiểm infra. Một probe chạy xong trước lần chờ đầu tiên có thể có 0 mẫu `during_probe` mà infra vẫn xanh.

**Cách sửa.** Tách trạng thái thu thập khỏi verdict với tên rõ ràng và quy ước exit kiểm được. Đếm PASS dựa trên `case_ok`, kiểm kiểu bool và integer thật, đánh dấu status không hợp lệ và thiếu mẫu giữa probe. Thêm kiểm end-to-end qua launcher giả cho FAIL sạch, JSON lỗi, status lạ, chuỗi giả bool/số và cleanup lỗi.

### NR7 · P1 — Lỗi đọc Win32 biến thành dữ liệu occlusion hợp lệ

`scripts/bh07_browser/firefox_native_window_observer.ps1:723–813,826–838`. Nếu `DwmGetWindowAttribute` trả HRESULT lỗi, `dwmCloaked` thành false và cửa sổ ngoài target có thể được đếm như đã xác minh uncloaked. Nếu không đọc được PID thì cửa sổ có thể lọt vào nhánh non-target. Nếu không đọc được rect thì cửa sổ có thể biến mất khỏi phép đo. Ngoại lệ callback chỉ tăng bộ đếm rồi tiếp tục, và caller bỏ qua bộ đếm. Trần enumeration dựa trên `zIdx` chỉ tăng khi callback không lỗi. Khi cắt trần, sample vẫn `ok:true` và runner không xem `enum_capped` là thiếu dữ liệu.

**Cách sửa.** Dùng số callback đã gọi làm trần. Đánh dấu sample lỗi hoặc thiếu dữ liệu khi không xác định được PID/cloak/rect hoặc khi enumeration không đầy đủ, và đưa trạng thái đó vào rollup. Giữ enum lỗi cố định và không xuất thông tin nhận diện cửa sổ ngoài target.

### NR8 · P2 — Cách đo z-order, hình học và lock chưa đủ để suy luận che khuất

`scripts/bh07_browser/firefox_native_window_observer.ps1:250–288,315,340–341,700–719,723–751,807`. Phép cộng giao hình chữ nhật dựa hoàn toàn vào thứ tự callback `EnumWindows`. Source không lấy quan hệ z-order trực tiếp hoặc kiểm thứ tự, trong khi self-test cấp sẵn danh sách đúng thứ tự. `GetWindowRect` cho bounding box, nên cửa sổ trong suốt hoặc phần viền vô hình vẫn có thể tạo diện tích giao. Một target visible nhưng cloaked vẫn được tính diện tích che và tăng `visible_hwnd_count`. `OpenInputDesktop` phản ánh quyền mở input desktop, nguyên nhân không mở được có thể là desktop/session hoặc ACL. Một lần mở thành công cũng chưa xác nhận snapshot lấy từ input desktop hiện hoạt.

**Cách sửa.** Dùng thứ tự z-order lấy trực tiếp với trần và phát hiện snapshot thay đổi. Tách WS_VISIBLE khỏi trạng thái target đang hiển thị và coi diện tích là giao bounding box. Duy trì lock ở mức nghi ngờ, biểu diễn tình huống không biết và kiểm rõ trên desktop tương tác ở Phase 2.

### NR9 · P2 — Một số controls xanh ngay khi hành vi cần kiểm đã hỏng

`scripts/bh07_browser/firefox_native_controls.ps1:451–463,501–525,540–568,572–640,643–655`. Self-test hình học và dry run có kiểm hành vi với dữ liệu giả. Tuy vậy, control #10 dùng regex quét xuyên mọi khối từ một `finally` đến chữ `close` bất kỳ. Mutant bỏ lệnh đóng thật vẫn qua. Smoke với PID sentinel không phát hiện stub luôn trả 0 HWND, monitor 0 và desktop boolean. Guard negatives chỉ yêu cầu `GUARD_*`, nên lỗi guard khác dễ che việc bỏ điều kiện đang thử. Kiểm diff driver gọi helper trực tiếp, nên đường live ghi driver khác vẫn có thể qua. Fixture PID thiếu ứng viên root song song, còn fixture kết quả không kiểm exit tổng hợp.

**Cách sửa.** Khớp đúng enum từng negative case. Dùng launcher/observer giả để kiểm lệnh đóng thực sự được gọi, file đúng được ghi, timeout và verdict cuối. Giữ quét token như kiểm bổ sung. Phân biệt smoke ABI với kiểm chứng hành vi cửa sổ thật.

### NR10 · P2 — Handoff khẳng định mạnh hơn phạm vi bằng chứng

`docs/reviews/bh07/firefox_native_repro_handoff_20261130.md:11–13,23–33,59–65,67–70`. Trạng thái Chờ review và NOT RUN cho browser/Docker/DB phù hợp phạm vi. Các mô tả nhận dạng cây sau `open`, config cố định và fail-closed mọi lỗi Win32 bị phản ví dụ NR1, NR4 và NR7. Observer đọc PID ngoài target tạm thời qua `GetWindowThreadProcessId` để phân loại, nên diễn đạt chính xác là không **ghi/xuất** PID này. Mục control #10 mô tả đã kiểm `close` trong `finally`, trong khi mutant NR9 vẫn qua. Self-test lock chỉ truyền boolean giả. Kết quả 10/10 là lượt tác giả, còn lượt độc lập bị chặn lúc khởi chạy.

**Cách sửa.** Thu hẹp mô tả theo điều thực sự đo được, phân biệt test giả, smoke và runtime. Sau khi sửa, gắn kết quả tác giả với đúng bytes đã chạy và cập nhật bằng chứng từng guard/cleanup.

## NOT RUN

- Suite controls độc lập và observer `-SelfTestJson` trực tiếp trong PowerShell 7 do `pwsh.exe` bị từ chối khởi chạy. Win32 smoke độc lập cũng chưa chạy.
- Firefox headed, click/RAF, sampling Win32 trên desktop tương tác, timeout và cleanup phiên thật, web server, Docker, DB và Phase 2.

**Kết luận vòng 1 — Chưa đạt AGY Phase 1.** Có 7 P1 và 3 P2. Toàn V2/V2b/BH-07/V8 vẫn chưa nghiệm thu.
