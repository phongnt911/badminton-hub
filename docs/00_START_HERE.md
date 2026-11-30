# Badminton Hub — bản đồ tài liệu

Trạng thái, ticket hiện tại và quyết định của chủ dự án: **[STATUS.md](STATUS.md)**. Quy trình làm việc: [AGENTS.md](../AGENTS.md).

## Mục tiêu

Ứng dụng cho cộng đồng cầu lông Nha Trang, theo 5 mảng ưu tiên: (1) quản lý CLB, (2) thành tích trận trong CLB, (3) danh sách CLB/tuyển vãng lai theo sân, (4) shop và ưu đãi, (5) affiliate. Hoàn thiện mảng 1 và pilot với host thật trước khi mở rộng. Chi tiết tại [PRD](01_PRD_SPEC.md).

## Đặc tả chuẩn (đọc theo thứ tự)

| # | Tài liệu | Nội dung |
|---|---|---|
| 1 | [04 Quy tắc kỹ thuật](04_LLM_RULES.md) | Ràng buộc bắt buộc khi viết code/test |
| 2 | [01 PRD](01_PRD_SPEC.md) | Tầm nhìn, yêu cầu, vòng đời, quy tắc phí |
| 3 | [02 Kiến trúc](02_ARCHITECTURE.md) | Stack, module, cấu trúc thư mục, luồng dữ liệu |
| 4 | [03 Cơ sở dữ liệu](03_DATABASE.md) | Bảng, quyền, ma trận phân quyền |
| 5 | [08 Hợp đồng nghiệp vụ](08_DOMAIN_CONTRACTS.md) | RPC, mã lỗi, idempotency theo ticket |
| 6 | [09 Lộ trình và backlog](09_IMPLEMENTATION_PLAN.md) | Ticket, nghiệm thu, cổng trước pilot |
| 7 | [10 Luồng màn hình](10_SCREEN_FLOWS.md) | Màn hình, trạng thái UI |
| 8 | [11 ADR](11_ARCHITECTURE_DECISIONS.md) | Quyết định kiến trúc và lý do |

Tham khảo: [14 Bài học Vmito/Vụt](14_PRODUCT_LEARNINGS_VMITO_VUT.md), [research/](research/). Đầu bài ticket đang làm: [25 BH-07](25_BH07_IMPLEMENTATION_HANDOFF.md). Vai trò AI: [ai/](ai/). Review và bằng chứng: [reviews/](reviews/). Đề xuất chờ duyệt: [proposals/](proposals/).

**Lưu trữ:** [archive/](archive/README.md) chứa handoff, nhật ký và SQL legacy trước 30/11/2026. Chỉ đọc để tra lịch sử; không thực hiện lại prompt cũ, không chạy SQL trong đó.

## Quyết định mặc định cho MVP (mảng 1)

- Miễn phí trong pilot; Nha Trang là thị trường đầu tiên.
- Host đăng nhập bằng email/mật khẩu; Google/OTP để sau. Người xem không cần đăng nhập; người chơi tự đăng ký cần tài khoản; host thêm được khách chưa có tài khoản.
- CLB có owner/host/treasurer/member. Host độc lập được tạo buổi không thuộc CLB.
- Vãng lai mặc định cần host duyệt; danh sách chờ được mời lại, không tự xác nhận.
- Phí cố định hoặc chia chi phí thực tế. **Thu tiền bằng QR + số tiền; host tự đối chiếu ngân hàng và cập nhật trạng thái; không liên kết ngân hàng.**
- Không tự đóng buổi khi hết giờ; host bấm kết thúc. Kết thúc không có nghĩa đã thu đủ.

## Quy ước khi đổi yêu cầu

Cập nhật theo thứ tự PRD → schema (03) → contract (08) → màn hình (10)/backlog (09) trong cùng thay đổi, ghi quyết định vào STATUS.md. Không suy ra chủ CLB hoặc gộp người từ tên/SĐT. Tài liệu đích không có nghĩa chức năng đã tồn tại: đối chiếu STATUS.md.
