# SU Gemini Render (SketchUp 2022 Pro)

Clean-room SketchUp 2022 Pro AI render studio powered by Google Gemini API (BYOK).

## Cài đặt vào SketchUp 2022 Pro
1. Mở SketchUp 2022 Pro.
2. Vào **Extensions → Extension Manager → Install Extension…**
3. Chọn file `su_gemini_render-1.0.0.rbz`.
4. Mở từ **Extensions → SU Gemini Render → SU Gemini Render Studio** hoặc bấm biểu tượng trên thanh công cụ.

## Cấu hình & Sử dụng
1. Bấm **Cài đặt API**, dán Google Gemini API Key (lấy tại https://aistudio.google.com/apikey) và bấm **Lưu cài đặt**.
   - Key lưu cục bộ tại `%LOCALAPPDATA%\SUGeminiRender\config.json`, không lưu vào file `.skp`.
2. Chọn góc máy trong SketchUp, bấm **Chụp lại Viewport**.
3. Chọn tỉ lệ ảnh (kéo khung crop nếu chọn tỉ lệ khác `Gốc`), cấu hình không gian Nội thất/Ngoại thất, phong cách, ánh sáng, độ phân giải (`1K` / `2K` / `4K`), rồi bấm **Tạo ảnh Render**.
4. Xem kết quả, kéo thanh **So sánh Before/After**, nạp lại thông số cũ hoặc bấm **Lưu ảnh** để xuất ra máy.

## Đóng gói lại RBZ sau khi sửa code
```powershell
powershell -ExecutionPolicy Bypass -File .\package_rbz.ps1
```

## Chạy tự kiểm tra trong Ruby Console của SketchUp 2022
```ruby
load 'C:/Users/ASUS/.gemini/antigravity/scratch/su_gemini_render/test/run_tests.rb'
puts SUGeminiRenderTests.run_all
```
