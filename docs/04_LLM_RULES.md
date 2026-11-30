# Quy tắc kỹ thuật cho AI tham gia dự án

> Trạng thái triển khai: xem [STATUS.md](STATUS.md). File này là đặc tả, không phải báo cáo tiến độ.

## 1. Nguồn yêu cầu

Bắt đầu tại `docs/STATUS.md` và `docs/00_START_HERE.md`, đọc PRD, kiến trúc, database, domain contracts, backlog và screen flows. Các file 01/02/03/08/09/10/11 là đặc tả đích chuẩn. Mọi thứ trong `docs/archive/` là lịch sử; SQL 05/06 trong đó là legacy, không chạy để dựng schema mới. Nếu yêu cầu mới của chủ dự án khác tài liệu, ưu tiên yêu cầu mới và cập nhật các tài liệu liên quan.

Phân biệt rõ đã có code, đã kiểm thử và yêu cầu tương lai. Không ghi hoàn thành 100% từ việc có giao diện. Người phát triển cần giải thích tiếng Việt dễ hiểu, file/command cụ thể và kết quả kiểm tra có bằng chứng.

## 2. Cách triển khai

- Làm từng ticket tại 09_IMPLEMENTATION_PLAN, hoàn thành một luồng có thể kiểm thử trước khi mở rộng.
- Đọc code/schema thực tế; nêu phạm vi và các file sẽ sửa trước khi thực hiện. Không tự áp dụng DB remote vì tài liệu có schema.
- Giữ Flutter + Provider + Supabase. Cấu trúc đích theo 02_ARCHITECTURE; thêm model/repository dần theo ticket, không tạo nhiều scaffold rỗng hoặc đổi framework.
- Không tự thêm dependency mới khi chưa thảo luận với chủ dự án. Có thể dùng thư viện hiện có và SDK chính thức đã được cài.
- Mọi network state có loading/error/empty, mutation có submitting và chống bấm trùng. Không nuốt lỗi rồi báo thành công.
- Quyền nằm tại RLS/RPC; ẩn nút chỉ là trải nghiệm. Client không ghi bộ đếm, số dư, role, confirmed_by hoặc audit actor tùy ý.
- Tiền nguyên VNĐ; thời gian UTC/timestamptz, hiển thị giờ Việt Nam. QR không xác nhận đã thu tiền.
- Không tự gộp tên/SĐT thành người dùng hoặc chủ CLB. Không đưa service-role/secrets vào source/client/log.
- Comment tiếng Việt tại logic tiền, slot và phân quyền; code đầy đủ, không placeholder giả thành tính năng hoạt động.

## 3. Kiểm thử và báo cáo

Chạy kiểm tra phù hợp ticket, ưu tiên quyền chéo CLB, hai đăng ký slot cuối, retry không trùng, chia tiền chính xác và quỹ nhất quán. Test thật luồng được sửa; không thay bằng widget Text giả. Test DB ở local/staging, không dùng tài chính hay thông tin thật trong fixture. Nếu thiếu toolchain/backend, báo rõ phần chưa chạy.

Kết thúc ticket: liệt kê thay đổi, tiêu chí nghiệm thu đạt/chưa đạt, lệnh đã chạy, việc cấu hình ngoài code và cập nhật trạng thái backlog có bằng chứng. Không thay đổi DB production, auth settings, billing hoặc deploy nếu phạm vi chức năng chưa bao gồm hành động đó. Không tự xóa dữ liệu để sửa migration; chuẩn bị kế hoạch chuyển đổi có đối chiếu.

## 4. Đồng bộ

Commit thay đổi liên quan, không gộp sửa ngoài phạm vi. Trước push kiểm tra remote và tránh ghi đè thay đổi người khác. Khi làm trên nhánh khác main, nói rõ nhánh để chủ dự án mở đúng trong IDE. Chỉ merge/deploy khi nằm trong yêu cầu được giao.

## 5. Điều kiện v1.1

Đọc ADR trong 11. Không chữa bộ đếm bằng public UPDATE policy; không chạy truy vấn bằng postgres rồi kết luận role app đúng. So sánh schema live với migrations, không giả định clubs/quỹ đã có. billing_state stale phải được bảo vệ bằng RPC, không chỉ UI. Không tạo lớp domain/use-case/adapter cho CRUD nếu chưa có trách nhiệm thực.

Thiếu local/staging thì tiếp tục chuẩn bị code/test và báo phần chưa chạy, không tự dùng production để test. Khi task là tài liệu, không áp dụng migration. Trạng thái review gồm "đã đặc tả cách sửa" và "đã triển khai/kiểm thử", không gộp làm done.

## 6. Ghi nhận xác nhận của chủ dự án

Khi chủ dự án xác nhận đề xuất, ghi vào bảng quyết định trong `docs/STATUS.md` và sửa đặc tả liên quan (PRD → schema → contract → màn hình/backlog) trong cùng commit. Chỉ đánh dấu đã áp dụng khi thay đổi có trong diff; sự đồng ý không phải bằng chứng test đã chạy hoặc production đã triển khai. Giữ review/bằng chứng cũ theo tested SHA, không sửa báo cáo review đã công bố.
