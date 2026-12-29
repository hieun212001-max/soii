# Giao thức Soi, phiên bản 1

**Tìm máy.** Máy tính quảng bá `_soi._tcp` qua Bonjour. TXT: `v` phiên bản, `id` mã máy, `net` tên mạng. Cổng TCP mặc định 47800.

**Gói tin.** 4 byte độ dài big-endian, rồi nội dung. Khi bắt tay, nội dung là JSON, tối đa 4 KB. Sau đó là dữ liệu mã hóa, tối đa 8 MB.

**Bắt tay.**

1. iPhone gửi `hello` gồm vai (`app` hoặc `stream`), mã máy, tên, khóa công khai X25519, số ngẫu nhiên, và có khóa ghép nối cũ hay không. Máy tính trả `hello` tương tự.
2. `transcript = SHA256(hello iPhone + hello máy tính)`, tính trên đúng các byte đã gửi.
3. Nếu chưa ghép nối: 6 vòng, mỗi vòng một chữ số của mã.
   - Hai bên gửi `commit = HMAC(nonce, transcript | vai | vòng | chữ số)`. Vai là `P` (iPhone) hoặc `W` (máy tính).
   - iPhone gửi `reveal` là nonce của mình. Máy tính kiểm tra xong mới gửi nonce của nó.
   - Sai một vòng thì dừng, mã bị hủy. Kẻ đứng giữa chỉ có 1 phần triệu cơ hội mỗi lần. Sai 5 lần thì khóa 60 giây.
   - Xong 6 vòng: `khóa ghép nối = HKDF(ECDH, transcript, "soi pairing")`, lưu ở hai máy.
4. Khóa phiên lấy từ `ECDH + khóa ghép nối`. Hai bên đổi `proof = HMAC(khóa xác nhận, "phone" | "pc")`.

**Mã hóa.** AES-256-GCM, mỗi chiều một khóa. Nonce là 4 byte 0 và bộ đếm 8 byte. Khóa mới ở mỗi kết nối.

**Nội dung sau khi giải mã.** Byte đầu là loại:

| Loại | Nội dung |
|---|---|
| 1 | JSON điều khiển: `settings`, `keyframe`, `stop`, `unpaired`, `ping`, `pong`, `bye` |
| 2 | Thông số H.264: rộng u16, cao u16, avcC |
| 3 | Khung hình: khung khóa u8, hướng u8 (theo EXIF), thời gian u64 micro giây, dữ liệu AVCC |
| 4 | Tiếng: tần số u32, số kênh u8, thời gian u64, PCM 16-bit little-endian |

Máy tính gửi `ping` mỗi 2 giây. Quá 7 giây không nhận được gì thì coi như mất kết nối. iPhone thử nối lại trong 60 giây.
