# frozen_string_literal: true

require 'json'
require 'base64'

module SUGeminiRender
  class FalClient
    QUEUE_BASE = 'https://queue.fal.run'.freeze
    AUTH_CHECK_URL = 'https://api.fal.ai/v1/models?limit=1'.freeze
    DEFAULT_DEPTH_PRO_ENDPOINT = 'fal-ai/flux-pro/v1/depth'.freeze
    DEFAULT_DEPTH_LORA_ENDPOINT = 'fal-ai/flux-lora-depth'.freeze
    DEFAULT_CANNY_GENERAL_ENDPOINT = 'fal-ai/flux-general'.freeze
    DEFAULT_CONTROLNET_UNION_PATH = 'Shakker-Labs/FLUX.1-dev-ControlNet-Union-Pro'.freeze
    DEFAULT_EDIT_ENDPOINT = 'fal-ai/flux/dev/image-to-image'.freeze

    MAX_INPUT_BYTES = 15 * 1024 * 1024
    POLL_INTERVAL_SEC = 1.5
    DEFAULT_TIMEOUT_SEC = 180
    VALID_ENDPOINT_RE = %r{\A[a-zA-Z0-9._-]+/[a-zA-Z0-9._/-]+\z}.freeze

    def initialize
      @active_request = nil
      @poll_timer = nil
      @cancel_url = nil
      @active_api_key = nil
      @cancelled = false
      @busy = false
    end

    def busy?
      @busy
    end

    def cancel
      @cancelled = true
      stop_timer

      if @active_request
        begin
          @active_request.cancel
        rescue StandardError
          nil
        end
        @active_request = nil
      end

      # Best-effort server-side queue cancellation so user is not billed for queued jobs
      if @cancel_url && @active_api_key
        begin
          cancel_req = Sketchup::Http::Request.new(@cancel_url, Sketchup::Http::PUT)
          cancel_req.headers = { 'Authorization' => "Key #{@active_api_key}" }
          cancel_req.start { |_req, _res| nil }
        rescue StandardError
          nil
        end
      end

      @cancel_url = nil
      @active_api_key = nil
      @busy = false
    end

    # Step 1 (Base Render): SketchUp viewport -> Fal.ai Flux + ControlNet (Depth or Canny)
    def render_controlnet_async(api_key:, endpoint:, prompt:, control_image_data_url:,
                                control_mode: 'depth', control_scale: 0.85,
                                width: 1024, height: 768, steps: 28, guidance_scale: 3.5,
                                timeout_sec: DEFAULT_TIMEOUT_SEC,
                                on_progress: nil, &callback)
      payload = self.class.build_controlnet_payload(
        endpoint: endpoint,
        prompt: prompt,
        control_image_data_url: control_image_data_url,
        control_mode: control_mode,
        control_scale: control_scale,
        width: width,
        height: height,
        steps: steps,
        guidance_scale: guidance_scale
      )

      submit_and_poll(
        api_key: api_key,
        endpoint: endpoint,
        payload: payload,
        timeout_sec: timeout_sec,
        on_progress: on_progress,
        &callback
      )
    end

    # Step 2 (Chat-to-Edit): Previous rendered image URL/data URI + edit prompt -> fal-ai/flux/dev/image-to-image
    def edit_image_async(api_key:, endpoint: DEFAULT_EDIT_ENDPOINT, prompt:, image_url:,
                         strength: 0.55, steps: 30, guidance_scale: 3.5,
                         timeout_sec: DEFAULT_TIMEOUT_SEC,
                         on_progress: nil, &callback)
      payload = self.class.build_edit_payload(
        prompt: prompt,
        image_url: image_url,
        strength: strength,
        steps: steps,
        guidance_scale: guidance_scale
      )

      submit_and_poll(
        api_key: api_key,
        endpoint: endpoint,
        payload: payload,
        timeout_sec: timeout_sec,
        on_progress: on_progress,
        &callback
      )
    end

    # Lightweight auth check via Fal Platform API without spending render credits
    def check_connection_async(api_key:, &callback)
      key = api_key.to_s.strip
      raise 'Chưa nhập FAL_API_KEY để kiểm tra.' if key.empty?

      req = Sketchup::Http::Request.new(AUTH_CHECK_URL, Sketchup::Http::GET)
      req.headers = { 'Authorization' => "Key #{key}" }
      @check_request = req

      req.start do |_request, response|
        @check_request = nil
        code = response.status_code.to_i
        if code == 0
          callback.call(ok: false, error: 'Không kết nối được tới Fal.ai. Kiểm tra Internet hoặc tường lửa.')
        elsif code == 401 || code == 403
          callback.call(ok: false, error: 'FAL_API_KEY không hợp lệ hoặc sai định dạng (HTTP 401/403). Kiểm tra lại key trên fal.ai/dashboard/keys.')
        elsif code >= 200 && code < 300
          callback.call(ok: true, message: 'Kết nối Fal.ai thành công! FAL_API_KEY hợp lệ và sẵn sàng render Flux ControlNet.')
        else
          parsed = self.class.parse_json_safe(response.body.to_s)
          callback.call(self.class.build_http_error(code, parsed, response.body.to_s))
        end
      end
    end

    # ---- Pure, unit-testable payload & response helpers ----

    def self.queue_url(endpoint)
      ep = endpoint.to_s.strip.sub(%r{\A/+}, '').sub(%r{/+\z}, '')
      raise 'Endpoint Fal.ai không hợp lệ.' unless ep.match?(VALID_ENDPOINT_RE)

      "#{QUEUE_BASE}/#{ep}"
    end

    def self.normalize_data_url(image_data_or_url)
      raw = image_data_or_url.to_s.strip
      raise 'Ảnh đầu vào không được rỗng.' if raw.empty?
      return raw if raw.start_with?('https://', 'http://')

      if raw.start_with?('data:')
        _mime, _b64, _bytes = extract_base64_bytes(raw)
        return raw
      end

      bytes = Base64.decode64(raw)
      raise 'Dữ liệu ảnh base64 không hợp lệ.' if bytes.empty?
      raise 'Ảnh vượt quá giới hạn 15 MB.' if bytes.bytesize > MAX_INPUT_BYTES

      "data:image/png;base64,#{raw}"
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
      raise "Ảnh vượt quá giới hạn #{(max_bytes / (1024 * 1024)).round} MB." if bytes.bytesize > max_bytes

      [mime, raw, bytes]
    end

    def self.resolve_dimensions(aspect_ratio, resolution, source_width: nil, source_height: nil)
      max_edge = case resolution.to_s
                 when '768' then 768
                 when '1280', '1.5K' then 1280
                 when '1536', '2K' then 1536
                 else 1024
                 end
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

      # Flux image sizes must be multiples of 16
      w = [[(w / 16.0).round * 16, 256].max, 1536].min
      h = [[(h / 16.0).round * 16, 256].max, 1536].min
      [w, h]
    end

    def self.build_controlnet_payload(endpoint:, prompt:, control_image_data_url:,
                                      control_mode: 'depth', control_scale: 0.85,
                                      width: 1024, height: 768, steps: 28, guidance_scale: 3.5)
      text = prompt.to_s.strip
      raise 'Prompt không được rỗng.' if text.empty?

      control_url = normalize_data_url(control_image_data_url)
      scale = [[control_scale.to_f, 0.1].max, 1.5].min.round(2)
      step_count = [[steps.to_i, 10].max, 50].min
      cfg_scale = [[guidance_scale.to_f, 1.0].max, 20.0].min.round(2)
      ep = endpoint.to_s.strip

      base = {
        'prompt' => text,
        'image_size' => { 'width' => width.to_i, 'height' => height.to_i },
        'num_inference_steps' => step_count,
        'guidance_scale' => cfg_scale,
        'num_images' => 1,
        'output_format' => 'png'
      }

      if ep == DEFAULT_DEPTH_PRO_ENDPOINT || ep.start_with?('fal-ai/flux-pro/')
        # Verified OpenAPI FluxProV1DepthInput: prompt + control_image_url + safety_tolerance
        base.merge(
          'control_image_url' => control_url,
          'safety_tolerance' => '2'
        )
      elsif ep == DEFAULT_DEPTH_LORA_ENDPOINT
        # Verified OpenAPI FluxLoraDepthInput: prompt + image_url + enable_safety_checker
        base.merge(
          'image_url' => control_url,
          'enable_safety_checker' => true
        )
      elsif ep == DEFAULT_CANNY_GENERAL_ENDPOINT
        # Verified OpenAPI FluxGeneralInput: controlnet_unions with Canny/Depth mode
        mode = %w[canny depth].include?(control_mode.to_s) ? control_mode.to_s : 'canny'
        base.merge(
          'enable_safety_checker' => true,
          'controlnet_unions' => [
            {
              'path' => DEFAULT_CONTROLNET_UNION_PATH,
              'controls' => [
                {
                  'control_image_url' => control_url,
                  'control_mode' => mode,
                  'conditioning_scale' => scale,
                  'start_percentage' => 0.0,
                  'end_percentage' => 1.0
                }
              ]
            }
          ]
        )
      else
        # Generic custom ControlNet endpoint fallback
        base.merge(
          'control_image_url' => control_url,
          'controlnet_conditioning_scale' => scale,
          'control_mode' => %w[depth canny].include?(control_mode.to_s) ? control_mode.to_s : 'depth',
          'enable_safety_checker' => true
        )
      end
    end

    def self.build_edit_payload(prompt:, image_url:, strength: 0.55, steps: 30, guidance_scale: 3.5)
      text = prompt.to_s.strip
      raise 'Lệnh sửa ảnh không được rỗng.' if text.empty?

      src = normalize_data_url(image_url)
      str = [[strength.to_f, 0.05].max, 0.95].min.round(2)
      step_count = [[steps.to_i, 10].max, 50].min
      cfg_scale = [[guidance_scale.to_f, 1.0].max, 20.0].min.round(2)

      {
        'prompt' => text,
        'image_url' => src,
        'strength' => str,
        'num_inference_steps' => step_count,
        'guidance_scale' => cfg_scale,
        'num_images' => 1,
        'output_format' => 'png',
        'enable_safety_checker' => true
      }
    end

    def self.parse_queue_submission(status_code, body)
      return { ok: false, error: 'Không kết nối được tới Fal.ai Queue API. Kiểm tra Internet hoặc tường lửa.' } if status_code == 0

      parsed = parse_json_safe(body)
      if status_code < 200 || status_code >= 300
        return build_http_error(status_code, parsed, body)
      end

      unless parsed.is_a?(Hash) && parsed['request_id'] && parsed['status_url'] && parsed['response_url']
        return { ok: false, error: 'Phản hồi hàng đợi từ Fal.ai thiếu request_id hoặc status_url.' }
      end

      {
        ok: true,
        request_id: parsed['request_id'].to_s,
        status: parsed['status'].to_s,
        status_url: parsed['status_url'].to_s,
        response_url: parsed['response_url'].to_s,
        cancel_url: parsed['cancel_url'].to_s,
        queue_position: parsed['queue_position']
      }
    end

    def self.parse_status_response(status_code, body)
      return { ok: false, transient: true, error: 'Mất kết nối tạm thời khi kiểm tra hàng đợi Fal.ai.' } if status_code == 0

      parsed = parse_json_safe(body)
      if status_code >= 500
        return { ok: false, transient: true, error: "Máy chủ Fal.ai tạm bận (#{status_code})." }
      end
      if status_code < 200 || status_code >= 300
        return build_http_error(status_code, parsed, body)
      end

      unless parsed.is_a?(Hash) && parsed['status']
        return { ok: false, error: 'Trạng thái hàng đợi Fal.ai không hợp lệ.' }
      end

      logs = Array(parsed['logs']).map { |l| l.is_a?(Hash) ? l['message'].to_s : l.to_s }.reject(&:empty?)
      {
        ok: true,
        status: parsed['status'].to_s,
        queue_position: parsed['queue_position'],
        last_log: logs.last.to_s,
        error_detail: parsed['error']
      }
    end

    def self.parse_result_response(status_code, body)
      return { ok: false, error: 'Không tải được kết quả từ Fal.ai.' } if status_code == 0

      parsed = parse_json_safe(body)
      if status_code < 200 || status_code >= 300
        return build_http_error(status_code, parsed, body)
      end

      images = parsed.is_a?(Hash) ? parsed['images'] : nil
      first = images.is_a?(Array) ? images.first : nil
      if first.nil? && parsed.is_a?(Hash) && parsed['image'].is_a?(Hash)
        first = parsed['image']
      end

      unless first.is_a?(Hash) && first['url'].is_a?(String) && !first['url'].empty?
        return { ok: false, error: 'Fal.ai hoàn tất nhưng không trả về URL ảnh.' }
      end

      {
        ok: true,
        image_url: first['url'],
        width: first['width'],
        height: first['height'],
        mime_type: first['content_type'] || 'image/png',
        seed: parsed['seed']
      }
    end

    def self.build_http_error(status_code, parsed, raw_body = '')
      detail = extract_error_detail(parsed, raw_body)
      prefix = case status_code
               when 401 then 'FAL_API_KEY không hợp lệ hoặc chưa kích hoạt (401)'
               when 402, 403 then 'Tài khoản Fal.ai hết credit hoặc không có quyền dùng endpoint này (402/403)'
               when 404 then 'Không tìm thấy endpoint Fal.ai đã chọn (404). Kiểm tra lại tên endpoint trong Cài đặt.'
               when 422 then 'Tham số gửi lên Fal.ai không hợp lệ (422)'
               when 429 then 'Vượt giới hạn tốc độ gọi API Fal.ai (429). Chờ vài giây rồi thử lại.'
               when 500..599 then "Máy chủ Fal.ai đang quá tải (#{status_code})"
               else "Lỗi Fal.ai HTTP #{status_code}"
               end
      {
        ok: false,
        status_code: status_code,
        auth_error: (status_code == 401 || status_code == 402 || status_code == 403),
        error: detail.empty? ? prefix : "#{prefix}: #{detail}"
      }
    end

    def self.extract_error_detail(parsed, raw_body = '')
      if parsed.is_a?(Hash)
        d = parsed['detail']
        if d.is_a?(Array) && !d.empty?
          return d.map { |item| item.is_a?(Hash) ? "#{Array(item['loc']).join('.')}: #{item['msg']}" : item.to_s }.join('; ')
        end
        return d.to_s unless d.nil? || d.to_s.empty?
        return parsed['message'].to_s unless parsed['message'].to_s.empty?
        return parsed['error'].to_s unless parsed['error'].to_s.empty?
      end
      raw_body.to_s.strip[0, 220]
    end

    def self.parse_json_safe(body)
      JSON.parse(body.to_s)
    rescue JSON::ParserError
      nil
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

    private

    def stop_timer
      return unless @poll_timer

      begin
        UI.stop_timer(@poll_timer)
      rescue StandardError
        nil
      end
      @poll_timer = nil
    end

    def submit_and_poll(api_key:, endpoint:, payload:, timeout_sec:, on_progress:, &callback)
      raise 'Đang có tiến trình render chạy. Hãy chờ hoặc hủy trước.' if busy?

      key = api_key.to_s.strip
      raise 'Chưa cấu hình FAL_API_KEY. Hãy nhập key trong Cài đặt.' if key.empty?

      url = self.class.queue_url(endpoint)
      @cancelled = false
      @busy = true
      @active_api_key = key
      @cancel_url = nil

      started_at = Time.now
      deadline = started_at + [timeout_sec.to_i, 30].max

      on_progress&.call(status: 'SUBMITTING', elapsed: 0.0, message: 'Đang gửi yêu cầu lên hàng đợi Fal.ai…')

      req = Sketchup::Http::Request.new(url, Sketchup::Http::POST)
      req.headers = {
        'Authorization' => "Key #{key}",
        'Content-Type' => 'application/json'
      }
      req.body = JSON.generate(payload)
      @active_request = req

      req.start do |_request, response|
        @active_request = nil
        next finish_cancelled(callback) if @cancelled

        sub = self.class.parse_queue_submission(response.status_code.to_i, response.body.to_s)
        unless sub[:ok]
          @busy = false
          @active_api_key = nil
          callback.call(sub)
          next
        end

        @cancel_url = sub[:cancel_url] unless sub[:cancel_url].to_s.empty?
        on_progress&.call(
          status: sub[:status],
          queue_position: sub[:queue_position],
          elapsed: (Time.now - started_at).round(1),
          message: sub[:queue_position] ? "Đang xếp hàng trên Fal.ai (vị trí #{sub[:queue_position]})…" : 'Đã vào hàng đợi Fal.ai…'
        )

        poll_queue(
          api_key: key,
          status_url: sub[:status_url],
          response_url: sub[:response_url],
          started_at: started_at,
          deadline: deadline,
          transient_errors: 0,
          on_progress: on_progress,
          callback: callback
        )
      end
    end

    def poll_queue(api_key:, status_url:, response_url:, started_at:, deadline:,
                   transient_errors:, on_progress:, callback:)
      return finish_cancelled(callback) if @cancelled

      if Time.now >= deadline
        cancel
        callback.call(
          ok: false,
          timeout: true,
          error: "Quá thời gian chờ hàng đợi Fal.ai (#{(deadline - started_at).round}s). Đã tự động hủy job để tránh treo; hãy thử lại."
        )
        return
      end

      stop_timer
      @poll_timer = UI.start_timer(POLL_INTERVAL_SEC, false) do
        @poll_timer = nil
        next finish_cancelled(callback) if @cancelled

        poll_url = status_url.include?('?') ? "#{status_url}&logs=1" : "#{status_url}?logs=1"
        req = Sketchup::Http::Request.new(poll_url, Sketchup::Http::GET)
        req.headers = { 'Authorization' => "Key #{api_key}" }
        @active_request = req

        req.start do |_request, response|
          @active_request = nil
          next finish_cancelled(callback) if @cancelled

          st = self.class.parse_status_response(response.status_code.to_i, response.body.to_s)
          if !st[:ok]
            if st[:transient] && transient_errors < 4
              poll_queue(
                api_key: api_key,
                status_url: status_url,
                response_url: response_url,
                started_at: started_at,
                deadline: deadline,
                transient_errors: transient_errors + 1,
                on_progress: on_progress,
                callback: callback
              )
            else
              @busy = false
              @cancel_url = nil
              @active_api_key = nil
              callback.call(st)
            end
            next
          end

          elapsed = (Time.now - started_at).round(1)
          case st[:status]
          when 'COMPLETED'
            on_progress&.call(status: 'FETCHING', elapsed: elapsed, message: 'Đang tải ảnh kết quả từ Fal.ai…')
            fetch_result(api_key: api_key, response_url: response_url, started_at: started_at, callback: callback)
          when 'FAILED', 'CANCELLED'
            @busy = false
            @cancel_url = nil
            @active_api_key = nil
            detail = st[:error_detail] ? ": #{st[:error_detail]}" : ''
            callback.call(ok: false, error: "Fal.ai kết thúc với trạng thái #{st[:status]}#{detail}")
          else
            msg = if st[:status] == 'IN_PROGRESS'
                    st[:last_log].empty? ? 'GPU Fal.ai đang vẽ ảnh…' : st[:last_log][0, 90]
                  elsif st[:queue_position]
                    "Đang chờ hàng đợi Fal.ai (vị trí #{st[:queue_position]})…"
                  else
                    'Đang xếp hàng trên Fal.ai…'
                  end
            on_progress&.call(status: st[:status], queue_position: st[:queue_position], elapsed: elapsed, message: msg)
            poll_queue(
              api_key: api_key,
              status_url: status_url,
              response_url: response_url,
              started_at: started_at,
              deadline: deadline,
              transient_errors: 0,
              on_progress: on_progress,
              callback: callback
            )
          end
        end
      end
    end

    def fetch_result(api_key:, response_url:, started_at:, callback:)
      req = Sketchup::Http::Request.new(response_url, Sketchup::Http::GET)
      req.headers = { 'Authorization' => "Key #{api_key}" }
      @active_request = req

      req.start do |_request, response|
        @active_request = nil
        next finish_cancelled(callback) if @cancelled

        res = self.class.parse_result_response(response.status_code.to_i, response.body.to_s)
        unless res[:ok]
          @busy = false
          @cancel_url = nil
          @active_api_key = nil
          callback.call(res)
          next
        end

        download_image(res: res, started_at: started_at, callback: callback)
      end
    end

    def download_image(res:, started_at:, callback:)
      req = Sketchup::Http::Request.new(res[:image_url], Sketchup::Http::GET)
      @active_request = req

      req.start do |_request, response|
        @active_request = nil
        @busy = false
        @cancel_url = nil
        @active_api_key = nil
        next finish_cancelled(callback) if @cancelled

        duration = (Time.now - started_at).round(1)
        code = response.status_code.to_i
        bytes = response.body.to_s.b

        if code >= 200 && code < 300 && !bytes.empty?
          w, h = self.class.detect_dimensions(bytes)
          callback.call(
            ok: true,
            remote_url: res[:image_url],
            image_bytes: bytes,
            mime_type: res[:mime_type],
            width: w || res[:width],
            height: h || res[:height],
            seed: res[:seed],
            duration_sec: duration
          )
        else
          # Even if local download fails, still return the remote URL so UI can display it
          callback.call(
            ok: true,
            remote_url: res[:image_url],
            image_bytes: nil,
            mime_type: res[:mime_type],
            width: res[:width],
            height: res[:height],
            seed: res[:seed],
            duration_sec: duration
          )
        end
      end
    end

    def finish_cancelled(callback)
      @busy = false
      @cancel_url = nil
      @active_api_key = nil
      callback.call(ok: false, cancelled: true, error: 'Đã hủy tiến trình render.')
    end
  end
end
