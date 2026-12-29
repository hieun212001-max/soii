# Soi

Chiếu màn hình iPhone lên máy tính Windows qua WiFi. Hình và tiếng đi thẳng giữa hai máy trong mạng nội bộ, được mã hóa, không qua máy chủ nào.

Soi gồm hai app, phải cài cả hai: `windows/` nhận hình, `ios/` gửi hình.

## Cài lên Windows

Cần Windows 10 hoặc 11, bản 64-bit.

1. Giải nén `Soi-Windows-1.0.0.zip` vào một thư mục cố định, rồi mở `Soi.exe`.
2. Nếu Windows báo "Windows protected your PC", bấm **More info**, rồi **Run anyway**. Cảnh báo này hiện vì file chưa có chữ ký số.
3. Khi tường lửa hỏi, bấm **Cho phép**. Nếu từ chối, iPhone sẽ không thấy máy tính.

Chạy từ mã nguồn: cài Node.js 22, vào thư mục `windows`, chạy `npm install` rồi `npm start`.

## Cài lên iPhone

Cần iOS 16 trở lên. Apple chỉ cho build app iPhone bằng Xcode trên máy Mac, nên có hai cách.

### Có máy Mac

1. Mở `ios/Config.xcconfig`, đổi `SOI_BUNDLE_ID` thành tên riêng của bạn, ví dụ `com.lan.soi`.
2. Mở `ios/Soi.xcodeproj` bằng Xcode. Ở mục **Signing & Capabilities**, chọn Team của bạn cho **cả hai** target `Soi` và `SoiBroadcast`.
3. Cắm iPhone, chọn iPhone ở thanh trên cùng, bấm Run.

### Không có máy Mac

1. Đưa toàn bộ thư mục này lên một repo GitHub của bạn (kể cả thư mục ẩn `.github`). GitHub tự build trên máy Mac của họ.
2. Vào tab **Actions**, mở lần chạy mới nhất, tải `Soi-iPhone`. Trong đó có `Soi.ipa`.
3. Cài `Soi.ipa` lên iPhone bằng AltStore hoặc Sideloadly, dùng Apple ID của bạn.

Với Apple ID miễn phí, app hết hạn sau 7 ngày và phải cài lại. Tài khoản Apple Developer trả phí dùng được một năm.

Nếu app báo thiếu quyền App Group, công cụ cài đã ký lại mà bỏ mất quyền này. Thử công cụ kia, hoặc cài bằng Xcode.

## Dùng

1. Mở Soi trên cả hai máy, ở cùng một mạng.
2. Trên iPhone, chọn máy tính rồi nhập mã 6 số đang hiện. Chỉ phải làm một lần.
3. Bấm **Bắt đầu chiếu**, rồi xác nhận trong bảng của iOS.

Phím tắt trên máy tính: F11 hoặc bấm đúp vào hình để xem toàn màn hình, Esc để thoát. Ảnh chụp nằm trong thư mục `Ảnh\Soi`.

## Giới hạn của iOS

- Phim có bản quyền (Netflix, Apple TV...) sẽ hiện màu đen hoặc không có tiếng.
- Ô mật khẩu không hiện khi chiếu.
- Máy tính chỉ xem được, không điều khiển được iPhone.
- App không đọc được tên WiFi nếu thiếu một quyền riêng của Apple. Vì vậy iPhone hiện tên mạng do máy tính báo sang.

## Thử mà không cần iPhone

Mở Soi trên máy tính, rồi trong thư mục `windows` chạy:

    npm run fake-phone

Nhập mã trên màn hình, một iPhone giả lập sẽ chiếu đoạn hình mẫu. `npm test` chạy bộ kiểm thử giao thức.

Giao thức được mô tả ở `docs/giao-thuc.md`.
