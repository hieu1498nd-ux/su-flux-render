# SU Gemini Render (SketchUp 2022 Pro)

Clean-room SketchUp 2022 Pro AI render studio hỗ trợ **Cloudflare Workers AI (Miễn phí · FLUX.2)** và **Google Gemini API (BYOK)**.

## Tính năng (v1.2.0)
- **Miễn phí 0 VNĐ với Cloudflare Workers AI (`FLUX.2`):**
  - 10.000 Neurons miễn phí mỗi ngày (reset 00:00 UTC), đăng ký tài khoản **không cần thẻ tín dụng**.
  - Hỗ trợ `flux-2-klein-4b` (nhanh, tiết kiệm Neurons nhất), `flux-2-klein-9b` và `flux-2-dev` (chi tiết cao), tự động thu gọn ảnh đầu vào ≤ 512px theo yêu cầu của Cloudflare.
  - Hỗ trợ gửi cùng lúc **ảnh Viewport SketchUp (`input_image_0`)** và **ảnh bối cảnh tham chiếu (`input_image_1`)**.
- **Hỗ trợ song song Google Gemini API (BYOK):** chuyển đổi ngay trên thanh chọn Nhà cung cấp AI, hỗ trợ `1K` / `2K` / `4K` và API Base URL tùy chỉnh.
- **Chụp Viewport & Crop tỉ lệ:** chụp trực tiếp SketchUp 2022, kéo khung crop (`Gốc`, `16:9`, `4:3`, `3:2`, `1:1`, `3:4`, `9:16`).
- **Thư viện ảnh bối cảnh mẫu & Tải ảnh tham chiếu:** 3 ảnh mẫu kiến trúc sẵn offline (`su_gemini_render/ui/presets/`, có thể chép thêm ảnh vào thư mục này) + tải ảnh từ máy (PNG/JPG/WebP ≤ 5 MB).
- **So sánh Before / After & Lịch sử theo từng file `.skp`:** thanh kéo so sánh, nạp lại thông số cũ và lưu ảnh gốc ra máy.

## Cách lấy Cloudflare Account ID & API Token miễn phí (2 phút, không cần thẻ)
1. Đăng ký tài khoản miễn phí tại https://dash.cloudflare.com/.
2. Vào **Workers & Pages** → copy **Account ID** (chuỗi 32 ký tự bên phải màn hình).
3. Vào https://dash.cloudflare.com/profile/api-tokens → **Create Token** → chọn mẫu **Workers AI** (hoặc Custom Token cấp quyền `Account → Workers AI → Read/Edit`) → **Create Token** và copy token.
4. Mở **SU Gemini Render Studio → Cài đặt API** → chọn tab **Cloudflare (Miễn phí)**, dán `Account ID` + `API Token`, bấm **Kiểm tra API** rồi **Lưu cài đặt**.

## Cài đặt vào SketchUp 2022 Pro
1. Mở SketchUp 2022 Pro.
2. Vào **Extensions → Extension Manager → Install Extension…**
3. Chọn file `su_gemini_render-1.2.0.rbz`, sau đó khởi động lại SketchUp 2022 Pro.
4. Mở từ **Extensions → SU Gemini Render → SU Gemini Render Studio** hoặc bấm biểu tượng trên thanh công cụ.

## Đóng gói lại RBZ sau khi sửa code
```powershell
powershell -ExecutionPolicy Bypass -File .\package_rbz.ps1
```
