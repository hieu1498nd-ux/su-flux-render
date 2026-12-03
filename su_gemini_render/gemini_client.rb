# frozen_string_literal: true

require 'json'
require 'base64'

module SUGeminiRender
  class GeminiClient
    API_BASE = Config::DEFAULT_API_BASE
    MAX_INPUT_BYTES = 15 * 1024 * 1024
    MAX_REFERENCE_BYTES = 5 * 1024 * 1024
    VALID_MODEL_RE = /\A[a-zA-Z0-9._-]+\z/.freeze
    VALID_RATIOS = %w[1:1 2:3 3:2 3:4 4:3 4:5 5:4 9:16 16:9 21:9].freeze
    VALID_SIZES = %w[1K 2K 4K].freeze

    def initialize
      @active_request = nil
      @check_request = nil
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
                     aspect_ratio: 'original', resolution: '1K',
                     reference_image_base64: nil, reference_mime_type: nil,
                     base_url: API_BASE, &callback)
      raise 'Đang có tiến trình render chạy. Hãy chờ hoặc hủy trước.' if busy?

      payload = self.class.build_payload(
        prompt: prompt,
        image_base64: image_base64,
        mime_type: mime_type,
        model: model,
        aspect_ratio: aspect_ratio,
        resolution: resolution,
        reference_image_base64: reference_image_base64,
        reference_mime_type: reference_mime_type
      )
      url = self.class.endpoint_url(model, base_url: base_url)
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

    def check_connection_async(api_key:, base_url: API_BASE, &callback)
      key = api_key.to_s.strip
      raise 'Chưa nhập API Key để kiểm tra.' if key.empty?

      url = self.class.normalize_base_url(base_url)
      req = Sketchup::Http::Request.new(url, Sketchup::Http::GET)
      req.headers = { 'x-goog-api-key' => key }
      @check_request = req

      req.start do |_request, response|
        @check_request = nil
        callback.call(self.class.parse_models_response(response.status_code.to_i, response.body.to_s))
      end
    end

    def self.normalize_base_url(base_url)
      raw = base_url.to_s.strip.sub(%r{/+\z}, '')
      raw = API_BASE if raw.empty?
      unless raw.start_with?('https://', 'http://localhost', 'http://127.0.0.1')
        raise 'API Base URL phải bắt đầu bằng https:// (hoặc http://localhost cho proxy nội bộ).'
      end

      raw
    end

    def self.endpoint_url(model, base_url: API_BASE)
      name = model.to_s.strip
      raise 'Tên model Gemini không hợp lệ.' unless name.match?(VALID_MODEL_RE)

      "#{normalize_base_url(base_url)}/#{name}:generateContent"
    end

    def self.extract_base64_bytes(data_or_url, max_bytes: MAX_INPUT_BYTES)
      raw = data_or_url.to_s.strip
      mime = 'image/png'
      if raw.start_with?('data:')
        header, b64 = raw.split(',', 2)
        raise 'Dữ liệu ảnh không hợp lệ.' unless b64 && !b64.empty?

        m = header.match(%r{\Adata:([a-zA-Z0-9/+.-]+);base64\z})
        mime = m[1] if m
        raw = b64
      end
      bytes = Base64.decode64(raw)
      raise 'Ảnh rỗng.' if bytes.empty?
      if bytes.bytesize > max_bytes
        limit_mb = (max_bytes / (1024 * 1024)).round
        raise "Ảnh vượt quá giới hạn #{limit_mb} MB."
      end

      [mime, raw, bytes]
    end

    def self.build_payload(prompt:, image_base64:, mime_type: 'image/png', model: Config::DEFAULT_MODEL,
                           aspect_ratio: 'original', resolution: '1K',
                           reference_image_base64: nil, reference_mime_type: nil)
      text = prompt.to_s.strip
      raise 'Prompt không được rỗng.' if text.empty?

      detected_mime, clean_b64, _bytes = extract_base64_bytes(image_base64)
      final_mime = mime_type.to_s.empty? ? detected_mime : mime_type

      parts = [
        {
          'inlineData' => {
            'mimeType' => final_mime,
            'data' => clean_b64
          }
        }
      ]

      if reference_image_base64 && !reference_image_base64.to_s.strip.empty?
        ref_detected, ref_b64, _ref_bytes = extract_base64_bytes(
          reference_image_base64,
          max_bytes: MAX_REFERENCE_BYTES
        )
        ref_mime = reference_mime_type.to_s.empty? ? ref_detected : reference_mime_type
        parts << {
          'inlineData' => {
            'mimeType' => ref_mime,
            'data' => ref_b64
          }
        }
      end

      parts << { 'text' => text }

      image_cfg = {}
      image_cfg['aspectRatio'] = aspect_ratio if VALID_RATIOS.include?(aspect_ratio.to_s)
      if VALID_SIZES.include?(resolution.to_s) && !model.to_s.start_with?('gemini-2.5-')
        image_cfg['imageSize'] = resolution.to_s
      end

      gen_cfg = { 'responseModalities' => %w[TEXT IMAGE] }
      gen_cfg['imageConfig'] = image_cfg unless image_cfg.empty?

      {
        'contents' => [{ 'parts' => parts }],
        'generationConfig' => gen_cfg
      }
    end

    def self.parse_response(status_code, body)
      if status_code == 0
        return {
          ok: false,
          error: 'Không kết nối được tới Gemini API. Kiểm tra Internet, tường lửa hoặc API Base URL.'
        }
      end

      parsed = begin
        JSON.parse(body)
      rescue JSON::ParserError
        nil
      end

      if status_code < 200 || status_code >= 300
        api_msg = parsed.is_a?(Hash) ? parsed.dig('error', 'message') : nil
        return build_http_error(status_code, api_msg)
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

    def self.parse_models_response(status_code, body)
      if status_code == 0
        return { ok: false, error: 'Không kết nối được tới API Base URL.' }
      end

      parsed = begin
        JSON.parse(body)
      rescue JSON::ParserError
        nil
      end

      if status_code < 200 || status_code >= 300
        api_msg = parsed.is_a?(Hash) ? parsed.dig('error', 'message') : nil
        return build_http_error(status_code, api_msg)
      end

      models = (parsed.is_a?(Hash) && parsed['models'].is_a?(Array)) ? parsed['models'] : []
      image_models = models.map { |m| m['name'].to_s.sub(%r{\Amodels/}, '') }
                           .select { |name| name.include?('image') }
                           .uniq

      {
        ok: true,
        total_models: models.length,
        image_models: image_models
      }
    end

    def self.build_http_error(status_code, api_msg)
      msg = api_msg.to_s
      if status_code == 429 && msg.include?('free_tier') && msg.include?('limit: 0')
        return {
          ok: false,
          status_code: 429,
          quota_free_tier: true,
          error: 'API Key đang thuộc gói Free Tier nên Google đặt hạn mức tạo ảnh = 0 cho model này. Hãy bật Billing (Pay-as-you-go) cho project trong Google AI Studio, hoặc nhập API Base URL proxy tương thích trong Cài đặt.'
        }
      end

      if status_code == 429
        retry_match = msg.match(/Please retry in ([^.\s]+)/i)
        retry_hint = retry_match ? " (thử lại sau #{retry_match[1]})" : ''
        return {
          ok: false,
          status_code: 429,
          error: "Vượt giới hạn tốc độ / quota Gemini API (429)#{retry_hint}. Kiểm tra hạn mức tại https://ai.dev/rate-limit hoặc thử đổi sang Gemini 3.1 Flash Image."
        }
      end

      prefix = case status_code
               when 400 then 'Yêu cầu không hợp lệ (400)'
               when 401, 403 then 'API Key không đúng hoặc chưa có quyền dùng model này'
               when 404 then 'Không tìm thấy model Gemini đã chọn (404)'
               when 500..599 then "Máy chủ Gemini đang gặp lỗi (#{status_code})"
               else "Lỗi HTTP #{status_code}"
               end
      {
        ok: false,
        status_code: status_code,
        error: msg.empty? ? prefix : "#{prefix}: #{msg}"
      }
    end

    def self.detect_dimensions(bytes)
      return [nil, nil] unless bytes.is_a?(String) && bytes.bytesize >= 24

      if bytes.byteslice(0, 8) == "\x89PNG\r\n\x1A\n".b
        return bytes.byteslice(16, 8).unpack('NN')
      end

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
