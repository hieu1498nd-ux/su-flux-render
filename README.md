# SU Gemini Render (SketchUp 2022 Pro)

Clean-room SketchUp 2022 Pro AI render studio powered by Google Gemini API (BYOK).

## Tính năng (v1.1.0)
- Chụp trực tiếp viewport SketchUp 2022 + kéo khung crop theo tỉ lệ (`Gốc`, `16:9`, `4:3`, `3:2`, `1:1`, `3:4`, `9:16`).
- Bộ cấu hình prompt kiến trúc Nội thất & Ngoại thất (phong cách, ánh sáng, ống kính, hoàn thiện trần/sàn/tường/rèm/decor, nhà phố VN/biệt thự, tăng cường PBR, khóa hình học).
- **Bối cảnh / Ảnh tham chiếu mẫu (Style Reference)**:
  - Chọn nhanh từ **Thư viện mẫu** offline đi kèm (có thể chép thêm file `.jpg`/`.png`/`.webp` vào `su_gemini_render/ui/presets/` để mở rộng).
  - Hoặc **Tải ảnh lên** từ máy (PNG/JPG/WebP tối đa 5 MB) để AI học ánh sáng, tông màu và bối cảnh mẫu mà vẫn giữ nguyên hình khối SketchUp.
- So sánh **Before / After** bằng thanh kéo trực tiếp, lưu lịch sử theo từng file `.skp`, nạp lại thông số cũ và xuất ảnh gốc.
- Hỗ trợ **API Base URL tùy chỉnh** và nút **Kiểm tra API** ngay trong Cài đặt.

## Lưu ý về lỗi 429 (`limit: 0` Free Tier)
Các model tạo ảnh chuyên dụng của Google Gemini (`gemini-3-pro-image-preview`, `gemini-3.1-flash-image-preview`, `gemini-2.5-flash-image`) có hạn mức Free Tier bằng `0` trên Google AI Studio. Để render ảnh trực tiếp qua Google API:
1. Vào https://aistudio.google.com/apikey và bật **Billing (Pay-as-you-go)** cho Google Cloud project gắn với API Key.
2. Hoặc nhập **API Base URL tùy chỉnh** trong Cài đặt nếu bạn dùng proxy tương thích định dạng Gemini API.

## Cài đặt vào SketchUp 2022 Pro
1. Mở SketchUp 2022 Pro.
2. Vào **Extensions → Extension Manager → Install Extension…**
3. Chọn file `su_gemini_render-1.1.0.rbz`.
4. Mở từ **Extensions → SU Gemini Render → SU Gemini Render Studio** hoặc bấm biểu tượng trên thanh công cụ.

## Đóng gói lại RBZ sau khi sửa code
```powershell
powershell -ExecutionPolicy Bypass -File .\package_rbz.ps1
```
