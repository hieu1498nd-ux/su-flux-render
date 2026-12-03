# frozen_string_literal: true

require 'json'
require 'base64'
require 'securerandom'

module SUGeminiRender
  class CloudflareClient
    API_ROOT = 'https://api.cloudflare.com/client/v4/accounts'.freeze
    VALID_ACCOUNT_RE = /\A[a-fA-F0-9]{16,64}\z/.freeze
    VALID_MODEL_RE = %r{\A@cf/[a-zA-Z0-9._/-]+\z}.freeze
    MAX_INPUT_BYTES = 5 * 1024 * 1024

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

    def render_async(account_id:, api_token:, model:, prompt:,
                     image_bytes:, image_mime: 'image/jpeg',
                     reference_bytes: nil, reference_mime: nil,
                     width: 1024, height: 768, steps: nil, &callback)
      raise 'Đang có tiến trình render chạy. Hãy chờ hoặc hủy trước.' if busy?

      acct = self.class.validate_account_id!(account_id)
      token = api_token.to_s.strip
      raise 'Chưa nhập Cloudflare API Token. Mở Cài đặt API để nhập.' if token.empty?

      url = self.class.endpoint_url(acct, model)
      content_type, body = self.class.build_multipart_body(
        prompt: prompt,
        image_bytes: image_bytes,
        image_mime: image_mime,
        reference_bytes: reference_bytes,
        reference_mime: reference_mime,
        width: width,
        height: height,
        model: model,
        steps: steps
      )

      @cancelled = false
      started_at = Time.now
      req = Sketchup::Http::Request.new(url, Sketchup::Http::POST)
      req.headers = {
        'Authorization' => "Bearer #{token}",
        'Content-Type' => content_type
      }
      req.body = body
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

    def check_connection_async(account_id:, api_token:, &callback)
      acct = self.class.validate_account_id!(account_id)
      token = api_token.to_s.strip
      raise 'Chưa nhập Cloudflare API Token để kiểm tra.' if token.empty?

      url = "#{API_ROOT}/#{acct}/ai/models/search?search=flux-2"
      req = Sketchup::Http::Request.new(url, Sketchup::Http::GET)
      req.headers = { 'Authorization' => "Bearer #{token}" }
      @check_request = req

      req.start do |_request, response|
        @check_request = nil
        callback.call(self.class.parse_models_response(response.status_code.to_i, response.body.to_s))
      end
    end

    def self.validate_account_id!(account_id)
      acct = account_id.to_s.strip
      raise 'Cloudflare Account ID không hợp lệ (cần chuỗi hex 32 ký tự trong Dashboard Cloudflare).' unless acct.match?(VALID_ACCOUNT_RE)

      acct
    end

    def self.endpoint_url(account_id, model)
      acct = validate_account_id!(account_id)
      m = model.to_s.strip
      raise 'Tên model Cloudflare Workers AI không hợp lệ.' unless m.match?(VALID_MODEL_RE)

      "#{API_ROOT}/#{acct}/ai/run/#{m}"
    end

    def self.resolve_dimensions(aspect_ratio, resolution, source_width: nil, source_height: nil)
      max_edge = resolution.to_s == '768' ? 768 : 1024
      ratio = case aspect_ratio.to_s
              when '1:1' then 1.0
              when '16:9' then 16.0 / 9.0
              when '4:3' then 4.0 / 3.0
              when '3:2' then 3.0 / 2.0
              when '3:4' then 3.0 / 4.0
              when '9:16' then 9.0 / 16.0
              else
                if source_width.to_i > 0 && source_height.to_i > 0
                  source_width.to_f / source_height.to_f
                else
                  4.0 / 3.0
                end
              end

      if ratio >= 1.0
        w = max_edge
        h = (max_edge / ratio).round
      else
        h = max_edge
        w = (max_edge * ratio).round
      end

      # FLUX.2 dimensions must be multiples of 16 and between 256..1024
      w = [[(w / 16.0).round * 16, 256].max, 1024].min
      h = [[(h / 16.0).round * 16, 256].max, 1024].min
      [w, h]
    end

    def self.build_multipart_body(prompt:, image_bytes:, image_mime: 'image/jpeg',
                                  reference_bytes: nil, reference_mime: nil,
                                  width: 1024, height: 768, model: Config::DEFAULT_CF_MODEL,
                                  steps: nil)
      text = prompt.to_s.strip
      raise 'Prompt không được rỗng.' if text.empty?
      raise 'Ảnh viewport gửi lên Cloudflare bị rỗng.' if image_bytes.nil? || image_bytes.bytesize == 0
      raise 'Ảnh viewport vượt quá 5 MB.' if image_bytes.bytesize > MAX_INPUT_BYTES

      boundary = "----SUGRBoundary#{SecureRandom.hex(12)}"
      chunks = []

      append_field(chunks, boundary, 'prompt', text)
      append_field(chunks, boundary, 'width', width.to_i.to_s)
      append_field(chunks, boundary, 'height', height.to_i.to_s)

      # Klein models use fixed 4 steps; flux-2-dev accepts steps (default 20 saves Neurons while keeping crisp detail)
      if model.to_s.include?('flux-2-dev')
        step_val = steps ? steps.to_i : 20
        append_field(chunks, boundary, 'steps', step_val.to_s)
      end

      ext0 = ext_for_mime(image_mime)
      append_file(chunks, boundary, 'input_image_0', "viewport.#{ext0}", image_mime, image_bytes)

      if reference_bytes && reference_bytes.bytesize > 0
        raise 'Ảnh tham chiếu vượt quá 5 MB.' if reference_bytes.bytesize > MAX_INPUT_BYTES

        rmime = reference_mime.to_s.empty? ? 'image/jpeg' : reference_mime
        ext1 = ext_for_mime(rmime)
        append_file(chunks, boundary, 'input_image_1', "reference.#{ext1}", rmime, reference_bytes)
      end

      chunks << "--#{boundary}--\r\n".b
      ["multipart/form-data; boundary=#{boundary}", chunks.join]
    end

    def self.append_field(chunks, boundary, name, value)
      chunks << "--#{boundary}\r\n".b
      chunks << "Content-Disposition: form-data; name=\"#{name}\"\r\n\r\n".b
      chunks << value.to_s.b
      chunks << "\r\n".b
    end

    def self.append_file(chunks, boundary, name, filename, mime_type, bytes)
      chunks << "--#{boundary}\r\n".b
      chunks << "Content-Disposition: form-data; name=\"#{name}\"; filename=\"#{filename}\"\r\n".b
      chunks << "Content-Type: #{mime_type}\r\n\r\n".b
      chunks << bytes.b
      chunks << "\r\n".b
    end

    def self.parse_response(status_code, body)
      if status_code == 0
        return {
          ok: false,
          error: 'Không kết nối được tới Cloudflare Workers AI. Kiểm tra kết nối Internet hoặc tường lửa.'
        }
      end

      raw = body.to_s.b

      # Case 1: Raw binary image returned directly by Cloudflare REST endpoint
      if status_code >= 200 && status_code < 300
        detected_mime = detect_mime(raw)
        if detected_mime
          w, h = GeminiClient.detect_dimensions(raw)
          return {
            ok: true,
            mime_type: detected_mime,
            image_bytes: raw,
            width: w,
            height: h,
            note: ''
          }
        end
      end

      # Case 2: JSON envelope { "result": { "image": "<base64>" }, "success": true } or error JSON
      parsed = begin
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        nil
      end

      if status_code < 200 || status_code >= 300 || (parsed.is_a?(Hash) && parsed['success'] == false)
        err_msg = extract_cf_error(parsed)
        return build_http_error(status_code, err_msg)
      end

      unless parsed.is_a?(Hash)
        return { ok: false, error: 'Phản hồi từ Cloudflare Workers AI không đúng định dạng ảnh hoặc JSON.' }
      end

      b64 = parsed.dig('result', 'image') || parsed['image']
      if b64.is_a?(String) && !b64.empty?
        img_bytes = Base64.decode64(b64).b
        mime = detect_mime(img_bytes) || 'image/jpeg'
        w, h = GeminiClient.detect_dimensions(img_bytes)
        return {
          ok: true,
          mime_type: mime,
          image_bytes: img_bytes,
          width: w,
          height: h,
          note: ''
        }
      end

      { ok: false, error: 'Cloudflare Workers AI không trả về dữ liệu ảnh.' }
    end

    def self.parse_models_response(status_code, body)
      if status_code == 0
        return { ok: false, error: 'Không kết nối được tới Cloudflare API.' }
      end

      parsed = begin
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        nil
      end

      if status_code < 200 || status_code >= 300 || (parsed.is_a?(Hash) && parsed['success'] == false)
        return build_http_error(status_code, extract_cf_error(parsed))
      end

      list = (parsed.is_a?(Hash) && parsed['result'].is_a?(Array)) ? parsed['result'] : []
      names = list.map { |m| m['name'].to_s }.reject(&:empty?).uniq
      {
        ok: true,
        total_models: names.length,
        image_models: names
      }
    end

    def self.extract_cf_error(parsed)
      return '' unless parsed.is_a?(Hash)

      errors = parsed['errors']
      if errors.is_a?(Array) && !errors.empty?
        first = errors.first
        return first['message'].to_s if first.is_a?(Hash) && first['message']
      end
      parsed['message'].to_s
    end

    def self.build_http_error(status_code, msg)
      if status_code == 429 || msg.downcase.include?('neuron') || msg.downcase.include?('daily')
        return {
          ok: false,
          status_code: status_code,
          error: "Đã hết hạn mức 10.000 Neurons miễn phí hôm nay của Cloudflare Workers AI (reset lúc 07:00 sáng giờ VN / 00:00 UTC). #{msg}".strip
        }
      end

      prefix = case status_code
               when 400 then 'Yêu cầu Cloudflare không hợp lệ (400)'
               when 401, 403 then 'Cloudflare Account ID hoặc API Token không đúng / thiếu quyền Workers AI'
               when 404 then 'Không tìm thấy Account ID hoặc model Cloudflare Workers AI (404)'
               when 500..599 then "Máy chủ Cloudflare Workers AI đang bận (#{status_code})"
               else "Lỗi Cloudflare HTTP #{status_code}"
               end
      {
        ok: false,
        status_code: status_code,
        error: msg.empty? ? prefix : "#{prefix}: #{msg}"
      }
    end

    def self.detect_mime(bytes)
      return nil unless bytes.is_a?(String) && bytes.bytesize >= 12
      return 'image/png' if bytes.byteslice(0, 8) == "\x89PNG\r\n\x1A\n".b
      return 'image/jpeg' if bytes.getbyte(0) == 0xFF && bytes.getbyte(1) == 0xD8 && bytes.getbyte(2) == 0xFF
      return 'image/webp' if bytes.byteslice(0, 4) == 'RIFF'.b && bytes.byteslice(8, 4) == 'WEBP'.b

      nil
    end

    def self.ext_for_mime(mime)
      case mime.to_s.downcase
      when 'image/png' then 'png'
      when 'image/webp' then 'webp'
      else 'jpg'
      end
    end
  end
end
