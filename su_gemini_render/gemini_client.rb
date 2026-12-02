# frozen_string_literal: true

require 'json'
require 'base64'

module SUGeminiRender
  class GeminiClient
    API_BASE = 'https://generativelanguage.googleapis.com/v1beta/models'.freeze
    MAX_INPUT_BYTES = 15 * 1024 * 1024
    VALID_MODEL_RE = /\A[a-zA-Z0-9._-]+\z/.freeze
    VALID_RATIOS = %w[1:1 2:3 3:2 3:4 4:3 4:5 5:4 9:16 16:9 21:9].freeze
    VALID_SIZES = %w[1K 2K 4K].freeze

    def initialize
      @active_request = nil
      @cancelled = false
    end

    def busy?
      !@active_request.nil?
    end

    def cancel
      @cancelled = true
      if @active_request
        begin
          @active_request.cancel
        rescue StandardError
          nil
        end
        @active_request = nil
      end
    end

    def render_async(api_key:, model:, prompt:, image_base64:, mime_type: 'image/png',
                     aspect_ratio: 'original', resolution: '1K', &callback)
      raise 'Đang có tiến trình render chạy. Hãy chờ hoặc hủy trước.' if busy?

      payload = self.class.build_payload(
        prompt: prompt,
        image_base64: image_base64,
        mime_type: mime_type,
        model: model,
        aspect_ratio: aspect_ratio,
        resolution: resolution
      )
      url = self.class.endpoint_url(model)
      key = api_key.to_s.strip
      raise 'Chưa cấu hình Google Gemini API Key. Hãy nhập key trong Cài đặt.' if key.empty?

      @cancelled = false
      started_at = Time.now
      req = Sketchup::Http::Request.new(url, Sketchup::Http::POST)
      req.headers = {
        'Content-Type' => 'application/json',
        'x-goog-api-key' => key
      }
      req.body = JSON.generate(payload)
      @active_request = req

      req.start do |_request, response|
        @active_request = nil
        if @cancelled
          callback.call(ok: false, cancelled: true, error: 'Đã hủy tiến trình render.')
          next
        end

        duration = (Time.now - started_at).round(1)
        result = self.class.parse_response(response.status_code.to_i, response.body.to_s)
        result[:duration_sec] = duration
        callback.call(result)
      end
    end

    def self.endpoint_url(model)
      name = model.to_s.strip
      raise 'Tên model Gemini không hợp lệ.' unless name.match?(VALID_MODEL_RE)

      "#{API_BASE}/#{name}:generateContent"
    end

    def self.extract_base64_bytes(data_or_url)
      raw = data_or_url.to_s.strip
      mime = 'image/png'
      if raw.start_with?('data:')
        header, b64 = raw.split(',', 2)
        raise 'Dữ liệu ảnh nguồn không hợp lệ.' unless b64 && !b64.empty?

        m = header.match(%r{\Adata:([a-zA-Z0-9/+.-]+);base64\z})
        mime = m[1] if m
        raw = b64
      end
      bytes = Base64.decode64(raw)
      raise 'Ảnh nguồn rỗng.' if bytes.empty?
      raise 'Ảnh nguồn vượt quá giới hạn 15 MB.' if bytes.bytesize > MAX_INPUT_BYTES

      [mime, raw, bytes]
    end

    def self.build_payload(prompt:, image_base64:, mime_type: 'image/png', model: Config::DEFAULT_MODEL,
                           aspect_ratio: 'original', resolution: '1K')
      text = prompt.to_s.strip
      raise 'Prompt không được rỗng.' if text.empty?

      detected_mime, clean_b64, _bytes = extract_base64_bytes(image_base64)
      final_mime = mime_type.to_s.empty? ? detected_mime : mime_type

      image_cfg = {}
      image_cfg['aspectRatio'] = aspect_ratio if VALID_RATIOS.include?(aspect_ratio.to_s)
      if VALID_SIZES.include?(resolution.to_s) && !model.to_s.start_with?('gemini-2.5-')
        image_cfg['imageSize'] = resolution.to_s
      end

      gen_cfg = { 'responseModalities' => %w[TEXT IMAGE] }
      gen_cfg['imageConfig'] = image_cfg unless image_cfg.empty?

      {
        'contents' => [
          {
            'parts' => [
              {
                'inlineData' => {
                  'mimeType' => final_mime,
                  'data' => clean_b64
                }
              },
              { 'text' => text }
            ]
          }
        ],
        'generationConfig' => gen_cfg
      }
    end

    def self.parse_response(status_code, body)
      if status_code == 0
        return {
          ok: false,
          error: 'Không kết nối được tới Google Gemini API. Kiểm tra Internet hoặc tường lửa.'
        }
      end

      parsed = begin
        JSON.parse(body)
      rescue JSON::ParserError
        nil
      end

      if status_code < 200 || status_code >= 300
        api_msg = parsed.is_a?(Hash) ? parsed.dig('error', 'message') : nil
        return {
          ok: false,
          status_code: status_code,
          error: friendly_http_error(status_code, api_msg)
        }
      end

      unless parsed.is_a?(Hash)
        return { ok: false, error: 'Phản hồi từ Gemini API không đúng định dạng JSON.' }
      end

      candidates = parsed['candidates']
      if !candidates.is_a?(Array) || candidates.empty?
        block_reason = parsed.dig('promptFeedback', 'blockReason')
        msg = block_reason ? "Yêu cầu bị bộ lọc an toàn chặn (#{block_reason})." : 'Gemini không trả về kết quả ảnh nào.'
        return { ok: false, error: msg }
      end

      first = candidates.first
      parts = first.dig('content', 'parts') || []
      image_part = nil
      notes = []

      parts.each do |part|
        next unless part.is_a?(Hash)

        inline = part['inlineData'] || part['inline_data']
        if inline.is_a?(Hash) && inline['data'].is_a?(String) && !inline['data'].empty?
          image_part ||= inline
        elsif part['text'].is_a?(String) && !part['text'].strip.empty?
          notes << part['text'].strip
        end
      end

      unless image_part
        finish = first['finishReason']
        detail = notes.empty? ? '' : " (#{notes.first[0, 180]})"
        return {
          ok: false,
          error: "Gemini không xuất ảnh (finishReason: #{finish || 'unknown'})#{detail}. Thử đổi model hoặc điều chỉnh prompt."
        }
      end

      out_mime = image_part['mimeType'] || image_part['mime_type'] || 'image/png'
      out_b64 = image_part['data']
      out_bytes = Base64.decode64(out_b64)
      w, h = detect_dimensions(out_bytes)

      {
        ok: true,
        mime_type: out_mime,
        image_bytes: out_bytes,
        width: w,
        height: h,
        note: notes.join("\n")
      }
    end

    def self.friendly_http_error(status_code, api_msg)
      prefix = case status_code
               when 400 then 'Yêu cầu không hợp lệ (400)'
               when 401, 403 then 'API Key không đúng hoặc chưa có quyền dùng model này'
               when 404 then 'Không tìm thấy model Gemini đã chọn (404)'
               when 429 then 'Vượt giới hạn tốc độ / quota Gemini API (429)'
               when 500..599 then "Máy chủ Gemini đang gặp lỗi (#{status_code})"
               else "Lỗi HTTP #{status_code}"
               end
      api_msg && !api_msg.empty? ? "#{prefix}: #{api_msg}" : prefix
    end

    def self.detect_dimensions(bytes)
      return [nil, nil] unless bytes.is_a?(String) && bytes.bytesize >= 24

      # PNG IHDR
      if bytes.byteslice(0, 8) == "\x89PNG\r\n\x1A\n".b
        return bytes.byteslice(16, 8).unpack('NN')
      end

      # JPEG SOF0/SOF2
      if bytes.getbyte(0) == 0xFF && bytes.getbyte(1) == 0xD8
        i = 2
        while i + 9 < bytes.bytesize
          break unless bytes.getbyte(i) == 0xFF

          marker = bytes.getbyte(i + 1)
          len = bytes.byteslice(i + 2, 2).unpack1('n')
          return [nil, nil] if len < 2

          if [0xC0, 0xC1, 0xC2].include?(marker) && i + 9 <= bytes.bytesize
            h, w = bytes.byteslice(i + 5, 4).unpack('nn')
            return [w, h]
          end
          i += 2 + len
        end
      end

      [nil, nil]
    end
  end
end
