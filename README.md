# SU Flux Render (SketchUp 2022 Pro · Fal.ai ControlNet + Chat-to-Edit)

Plugin render kiến trúc cho SketchUp 2022 Pro dùng **Fal.ai Flux + ControlNet (Depth / Canny)** để khóa 100% hình khối phối cảnh, kết hợp **Chat để sửa ảnh (`fal-ai/flux/dev/image-to-image`)** ngay trên kết quả vừa render.

## Tính năng chính (v2.0.0)
- **Base Render giữ 100% hình khối (`fal-ai/flux-control-lora-depth`, `fal-ai/flux-control-lora-canny`, hoặc `fal-ai/flux-controlnet`):**
  - Chụp trực tiếp viewport SketchUp 2022, kéo khung crop tỉ lệ (`Gốc`, `16:9`, `4:3`, `3:2`, `1:1`, `3:4`, `9:16`), gửi base64 data URI làm `control_image_url`.
  - Tùy chỉnh thanh **Độ bám phối cảnh (ControlNet Scale)**, số bước (`Steps`), `Guidance Scale`, độ phân giải `768`–`1536 px`.
- **Chat để sửa ảnh (Bảo lưu setting & bố cục):**
  - Sau khi có ảnh Base Render, nhập lệnh sửa trực tiếp (ví dụ: *"đổi tường thành lam gỗ sồi"*, *"thêm ánh nắng chiều ấm"*) cùng thanh **Mức biến đổi (`strength`)**.
  - Hệ thống gọi `fal-ai/flux/dev/image-to-image` với đầu vào là chính bức ảnh vừa render + thông số bối cảnh đã bảo lưu, cho phép sửa nối tiếp nhiều vòng và so sánh Before/After từng bước.
- **Fal.ai Async Queue Polling & Timeout:**
  - Dùng `https://queue.fal.run` với `Sketchup::Http::Request` + `UI.start_timer` (không đơ SketchUp), hiển thị vị trí hàng đợi (`IN_QUEUE` / `IN_PROGRESS`), tự động hủy job trên server khi người dùng bấm Hủy hoặc quá `queue_timeout_sec` (mặc định 180s).
- **Lịch sử theo từng file `.skp` & Bối cảnh mẫu offline:** lưu ảnh cục bộ kèm URL gốc từ Fal.ai, so sánh thanh kéo Before/After, xuất ảnh PNG/JPG qua `UI.savepanel`.

## Cài đặt & sử dụng trên SketchUp 2022 Pro
1. Cài file `su_flux_render-2.0.0.rbz` qua **Extensions → Extension Manager → Install Extension…** rồi khởi động lại SketchUp 2022 Pro.
2. Mở **Extensions → SU Flux Render (Fal.ai) → SU Flux Render Studio**.
3. Bấm **FAL API Key**, nhập key lấy từ https://fal.ai/dashboard/keys → bấm **Kiểm tra FAL_API_KEY** → **Lưu cài đặt**.
4. Chụp viewport → bấm **Render Base (Flux ControlNet)** → dùng thanh **Chat sửa ảnh** ngay bên dưới khung kết quả để chỉnh sửa chi tiết.

## Đóng gói lại RBZ
```powershell
powershell -ExecutionPolicy Bypass -File .\package_rbz.ps1
```
