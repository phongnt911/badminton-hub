# Lộ trình, backlog và nghiệm thu

Trạng thái từng ticket: [STATUS.md](STATUS.md). Nhật ký triển khai/review BH-01..07A đến 30/11/2026: [archive/09_LOG_2026-10.md](archive/09_LOG_2026-10.md). File này chỉ giữ lộ trình, phạm vi và tiêu chí nghiệm thu.

## 1. Lộ trình theo 5 mảng sản phẩm

Thứ tự do chủ dự án duyệt ngày 30/11/2026. Mảng sau chỉ bắt đầu khi mảng trước đã qua pilot hoặc được chủ dự án giao rõ.

| Mảng | Mục tiêu | Ticket |
|---|---|---|
| 1. Quản lý CLB | Thành viên, buổi, đăng ký cố định/vãng lai, thu theo buổi/tháng, thu chi CLB | BH-01..07 (đã có/đang làm), BH-10, BH-11 |
| 2. Thành tích trận | Xếp cặp đơn/đôi, tỷ số, thống kê, kèo giao lưu hiện vật | BH-08, BH-09, BH-12 |
| 3. Danh sách CLB / tuyển vãng lai | CLB và nhóm tuyển vãng lai theo sân ở Nha Trang | BH-13 |
| 4. Shop và ưu đãi | Danh bạ shop cầu lông, ưu đãi | BH-14 |
| 5. Affiliate | Liên kết affiliate để tạo thu nhập | BH-15 |

Phụ thuộc: BH-01 → … → BH-07 → **pilot 1–2 host** → BH-10/BH-11 theo phản hồi → BH-08 → BH-09/BH-12 → BH-13 → BH-14 → BH-15. Không gọi RPC chưa tồn tại từ UI.

## 2. Ticket

| Ticket | Phạm vi | Đầu ra / nghiệm thu |
|---|---|---|
| BH-01 | Auth và cấu hình | Email login/signup/reset/logout, callback đúng môi trường; route return; public read vẫn mở |
| BH-02 | Schema nền, migrations và quyền | Từ điển 03 → migration versioned, RLS/projection/helpers/idempotency/audit; A không đọc/sửa B; anon không ghi; không chạy SQL legacy |
| BH-03 | CLB/thành viên/ngân hàng | Tạo club+owner atomic, member không account, role/contact private, receiver; member không tự nâng quyền |
| BH-04 | Buổi/lịch/chia sẻ | Create/edit/duplicate/publish; qua nửa đêm, version conflict; link đúng ID trước/sau login; phân trang/empty/error |
| BH-05 | Đăng ký/duyệt/hủy/điểm danh | Slot cuối 2 người tối đa 1 confirmed; retry không trùng; guest host-added; contact không lộ; deadline/capacity |
| BH-06 | Phí/thu tiền/quỹ | Expenses/revision/charges/payment/ledger atomic; QR, xác nhận thủ công; phân dư chính xác; thu nhiều lần không dư; quyền finance |
| BH-07 | Buổi hoàn chỉnh và pilot | A: complete/lịch sử/tổng kết/công nợ sau complete (DB). B: client. C: UI + copy tổng kết. D: staging, mobile/web, mất mạng/mở lại app, QR quét bằng app ngân hàng thật, rehearsal migration/backup. [Đầu bài](25_BH07_IMPLEMENTATION_HANDOFF.md) |
| BH-10 | Host ghi chuyển khoản | Finance ghi trực tiếp khoản `bank_transfer` đã thấy trong sao kê (không cần người chơi bấm "đã chuyển"), cùng gate current/không vượt outstanding/ledger; hiển thị mã QR `BH-…` để đối chiếu. **Chờ chủ dự án chọn thời điểm** |
| BH-11 | Thành viên cố định và phí tháng | Đăng ký cố định cho buổi định kỳ; kỳ phí tháng, miễn giảm, quan hệ phí tháng với buổi lẻ, rời CLB giữa kỳ. **Cần phỏng vấn host trước khi đặc tả** |
| BH-08 | Xếp cặp và trận | Từ người present: xếp cặp đơn/đôi (gợi ý → host xác nhận/override), nhiều sân không trùng người; tỷ số versioned; số trận tăng sau khi kết thúc; lưu server |
| BH-09 | Kèo giao lưu | Gắn trận và participant ID; **chỉ hiện vật** (nước/cầu…), số lượng tự nguyện, kết quả versioned/hoàn tác; không tiền, không trộn quỹ/phí. Xem ADR-10 |
| BH-12 | Thống kê và bảng thành tích CLB | Projection từ kết quả trận đã xác nhận: số trận, thắng/thua, cặp đôi; theo CLB và khoảng thời gian; không dùng tên tự do làm khóa |
| BH-13 | Danh sách CLB / tuyển vãng lai | Trang CLB công khai (chỉ trường cho phép), lọc theo sân/khu vực Nha Trang, link sang buổi tuyển vãng lai; không lộ thành viên/contact |
| BH-14 | Shop và ưu đãi | Danh bạ shop (địa chỉ, liên hệ, map link), ưu đãi có thời hạn; quyền quản trị riêng như danh bạ sân |
| BH-15 | Affiliate | Link affiliate có mã theo dõi, ghi rõ là quảng cáo/liên kết; tách khỏi luồng thu tiền CLB; không gửi dữ liệu cá nhân cho bên thứ ba |

Thông báo đẩy (từng đề xuất là "BH-10" trong [14](14_PRODUCT_LEARNINGS_VMITO_VUT.md)) chưa xếp lịch và không còn dùng số BH-10.

## 3. Checklist mỗi ticket

1. Đọc yêu cầu/contract, xem code và schema thật, nêu phạm vi/file cần sửa.
2. Viết code/migration hoàn chỉnh và test kiểm chứng hành vi có rủi ro (viết test tái hiện trước khi sửa lỗi).
3. Chạy `flutter analyze`, `flutter test`; nếu đổi DB, chạy runner DB của ticket và hồi quy các ticket trước.
4. Thử loading/error/empty/submitting và dữ liệu của user khác.
5. Ghi bàn giao trong `docs/reviews/<ticket>/` (lệnh, kết quả, NOT RUN), cập nhật **một dòng** trong [STATUS.md](STATUS.md). Không tự ghi Đạt.
6. Commit/push theo nhánh được giao; deploy production là việc riêng.

## 4. Ca nghiệm thu xuyên suốt (mảng 1)

- Host A tạo CLB, thêm 5 thành viên từ Zalo và tạo buổi tuần sau, 2 sân/12 người. Host chỉ chiếm slot khi tự đăng ký.
- Người chơi B mở link không login, thấy thông tin đúng; login rồi gửi yêu cầu; host duyệt. B không thấy phone của C và không sửa buổi/quỹ.
- Host thêm khách từ Zalo; một người hủy trước hạn; hai người tranh slot cuối; DB vẫn đúng capacity.
- Host start, điểm danh present/no_show, ghi sân 300.000đ + cầu 150.000đ. Chia cho 7 người chịu phí ra tổng đúng 450.000đ; người miễn phí được ghi 0.
- Người chơi quét QR và chuyển khoản; host đối chiếu sao kê rồi ghi nhận; thu phần còn lại bằng tiền mặt; outstanding về 0; retry không tạo income kép.
- Host kết thúc dù còn một người nợ; lịch sử và tổng kết vẫn hiển thị outstanding. Đổi tab/khởi động lại không mất dữ liệu.
- Chủ CLB đọc quỹ: chi phí/thanh toán xuất hiện đúng một lần. Cohost thiếu finance không chỉnh tiền. Người ngoài không đọc ledger qua API.

## 5. Cổng trước pilot

Không còn policy public write trên bảng nghiệp vụ; các ca đồng thời/quyền/tiền đạt; callback/link đúng; tài khoản nhận tiền được host kiểm tra bằng cách tự quét QR; QR quét đúng trên ít nhất 2 app ngân hàng phổ biến; backup/restore staging đã thử; dữ liệu legacy chưa xác minh được cách ly; không có secret trong repo; lỗi đọc/ghi có retry rõ. **Không cần tích hợp ngân hàng.**
