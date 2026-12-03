# frozen_string_literal: true

require 'json'

module SUGeminiRender
  class Bridge
    def initialize(dialog)
      @dialog = dialog
      @gemini = GeminiClient.new
      @cloudflare = CloudflareClient.new
      register_callbacks
    end

    def cleanup
      @gemini.cancel
      @cloudflare.cancel
    end

    private

    def register_callbacks
      @dialog.add_action_callback('app_ready') { |_ctx| handle_app_ready }
      @dialog.add_action_callback('capture_viewport') { |_ctx| handle_capture }
      @dialog.add_action_callback('save_settings') { |_ctx, raw| handle_save_settings(raw) }
      @dialog.add_action_callback('test_connection') { |_ctx, raw| handle_test_connection(raw) }
      @dialog.add_action_callback('start_render') { |_ctx, raw| handle_start_render(raw) }
      @dialog.add_action_callback('cancel_render') { |_ctx| handle_cancel_render }
      @dialog.add_action_callback('load_history') { |_ctx| handle_load_history }
      @dialog.add_action_callback('delete_history') { |_ctx, id| handle_delete_history(id) }
      @dialog.add_action_callback('save_image') { |_ctx, id| handle_save_image(id) }
      @dialog.add_action_callback('open_external') { |_ctx, url| handle_open_external(url) }
    end

    def dispatch(event, payload)
      return unless @dialog && @dialog.visible?

      js = "window.SUGR && window.SUGR.dispatch(#{JSON.generate(event)}, #{JSON.generate(payload)});"
      @dialog.execute_script(js)
    rescue StandardError => e
      warn "[SUGeminiRender] dispatch error: #{e.message}"
    end

    def current_model_info
      model = Sketchup.active_model
      path = model ? model.path.to_s : ''
      title = model && !model.title.to_s.empty? ? model.title : 'Untitled'
      {
        title: title,
        path: path,
        saved: !path.empty?,
        sketchup_version: Sketchup.version
      }
    end

    def handle_app_ready
      info = current_model_info
      dispatch('init', {
        version: EXTENSION_VERSION,
        config: Config.public_state,
        model: info,
        presets: PresetCatalog.public_list,
        history: HistoryStore.list(info[:path])
      })
      handle_capture
    end

    def handle_capture
      cfg = Config.load
      snap = CaptureService.capture_viewport(max_edge: cfg['capture_max_edge'] || 1400)
      dispatch('viewport_captured', { ok: true, capture: snap })
    rescue StandardError => e
      dispatch('viewport_captured', { ok: false, error: e.message })
    end

    def handle_save_settings(raw)
      data = JSON.parse(raw.to_s)
      if data['api_key'].to_s.strip.empty? && data['keep_existing_key']
        data.delete('api_key')
      end
      if data['cf_api_token'].to_s.strip.empty? && data['keep_existing_cf_token']
        data.delete('cf_api_token')
      end

      base_url = data['api_base_url'].to_s.strip
      GeminiClient.normalize_base_url(base_url) unless base_url.empty?

      cf_acct = data['cf_account_id'].to_s.strip
      CloudflareClient.validate_account_id!(cf_acct) unless cf_acct.empty?

      Config.save(data)
      dispatch('settings_saved', { ok: true, config: Config.public_state })
    rescue StandardError => e
      dispatch('settings_saved', { ok: false, error: e.message })
    end

    def handle_test_connection(raw)
      data = JSON.parse(raw.to_s)
      cfg = Config.load
      provider = data['provider'].to_s.strip
      provider = Config.effective_provider(cfg) if provider.empty?

      if provider == 'cloudflare'
        acct = data['cf_account_id'].to_s.strip
        acct = cfg['cf_account_id'].to_s.strip if acct.empty?
        token = data['cf_api_token'].to_s.strip
        token = cfg['cf_api_token'].to_s.strip if token.empty?
        @cloudflare.check_connection_async(account_id: acct, api_token: token) do |res|
          dispatch('connection_checked', res.merge(provider: 'cloudflare'))
        end
      else
        key = data['api_key'].to_s.strip
        key = cfg['api_key'].to_s.strip if key.empty?
        base_url = data['api_base_url'].to_s.strip
        base_url = Config.effective_api_base(cfg) if base_url.empty?
        @gemini.check_connection_async(api_key: key, base_url: base_url) do |res|
          dispatch('connection_checked', res.merge(provider: 'gemini'))
        end
      end
    rescue StandardError => e
      dispatch('connection_checked', { ok: false, error: e.message })
    end

    def handle_start_render(raw)
      payload = JSON.parse(raw.to_s)
      cfg = Config.load
      provider = payload['provider'].to_s.strip
      provider = Config.effective_provider(cfg) unless %w[cloudflare gemini].include?(provider)

      settings = payload['settings'].is_a?(Hash) ? payload['settings'].dup : {}
      aspect_ratio = payload['aspect_ratio'].to_s.strip
      aspect_ratio = 'original' if aspect_ratio.empty?

      image_data_url = payload['image_data_url'].to_s
      mime, clean_b64, source_bytes = GeminiClient.extract_base64_bytes(image_data_url)

      ref_b64 = nil
      ref_mime = nil
      ref_bytes = nil
      ref_payload = payload['style_reference']
      if ref_payload.is_a?(Hash)
        ref_mode = ref_payload['mode'].to_s
        if ref_mode == 'preset' && !ref_payload['preset_id'].to_s.empty?
          loaded = PresetCatalog.load_image_data(ref_payload['preset_id'])
          ref_b64 = loaded[:base64]
          ref_mime = loaded[:mime_type]
          ref_bytes = Base64.decode64(ref_b64).b
          settings['has_style_reference'] = true
          settings['style_reference_hint'] = loaded[:preset][:hint]
          settings['style_reference_preset_id'] = loaded[:preset][:id]
        elsif ref_mode == 'upload' && !ref_payload['data_url'].to_s.empty?
          r_mime, r_b64, r_bytes = GeminiClient.extract_base64_bytes(
            ref_payload['data_url'],
            max_bytes: GeminiClient::MAX_REFERENCE_BYTES
          )
          ref_b64 = r_b64
          ref_mime = r_mime
          ref_bytes = r_bytes
          settings['has_style_reference'] = true
          settings['style_reference_name'] = ref_payload['name'].to_s[0, 80]
        end
      end

      model_path = current_model_info[:path]

      if provider == 'cloudflare'
        start_cloudflare_render(
          cfg: cfg,
          payload: payload,
          settings: settings,
          aspect_ratio: aspect_ratio,
          source_bytes: source_bytes,
          ref_bytes: ref_bytes,
          ref_mime: ref_mime,
          model_path: model_path
        )
      else
        start_gemini_render(
          cfg: cfg,
          payload: payload,
          settings: settings,
          aspect_ratio: aspect_ratio,
          mime: mime,
          clean_b64: clean_b64,
          source_bytes: source_bytes,
          ref_b64: ref_b64,
          ref_mime: ref_mime,
          model_path: model_path
        )
      end
    rescue StandardError => e
      dispatch('render_finished', { ok: false, error: e.message })
    end

    def start_cloudflare_render(cfg:, payload:, settings:, aspect_ratio:, source_bytes:,
                                ref_bytes:, ref_mime:, model_path:)
      acct = cfg['cf_account_id'].to_s.strip
      token = cfg['cf_api_token'].to_s.strip
      if acct.empty? || token.empty?
        dispatch('render_finished', {
          ok: false,
          need_api_key: true,
          error: 'Chưa cấu hình Cloudflare Account ID / API Token. Mở Cài đặt API để nhập (miễn phí, không cần thẻ).'
        })
        return
      end

      model_name = payload['model'].to_s.strip
      model_name = Config.effective_cf_model(cfg) if model_name.empty?
      resolution = payload['resolution'].to_s.strip
      resolution = cfg['cf_resolution'] || Config::DEFAULT_CF_RESOLUTION if resolution.empty?

      # Use the <=512px scaled input if provided by JS canvas; fallback to source_bytes
      cf_input_url = payload['cf_input_data_url'].to_s
      if !cf_input_url.empty?
        cf_mime, _b64, cf_bytes = GeminiClient.extract_base64_bytes(cf_input_url, max_bytes: CloudflareClient::MAX_INPUT_BYTES)
      else
        cf_mime = 'image/png'
        cf_bytes = source_bytes
      end

      cf_ref_url = payload['cf_ref_data_url'].to_s
      if !cf_ref_url.empty?
        cf_ref_mime, _rb64, cf_ref_bytes = GeminiClient.extract_base64_bytes(cf_ref_url, max_bytes: CloudflareClient::MAX_INPUT_BYTES)
      else
        cf_ref_mime = ref_mime
        cf_ref_bytes = ref_bytes
      end

      src_w = payload['source_width'].to_i
      src_h = payload['source_height'].to_i
      out_w, out_h = CloudflareClient.resolve_dimensions(aspect_ratio, resolution, source_width: src_w, source_height: src_h)

      settings['image_numbering'] = 'zero_based'
      compiled_prompt = PromptBuilder.build(settings)

      dispatch('render_started', {
        provider: 'cloudflare',
        model: model_name,
        resolution: "#{out_w}x#{out_h}",
        aspect_ratio: aspect_ratio,
        prompt: compiled_prompt
      })

      @cloudflare.render_async(
        account_id: acct,
        api_token: token,
        model: model_name,
        prompt: compiled_prompt,
        image_bytes: cf_bytes,
        image_mime: cf_mime,
        reference_bytes: cf_ref_bytes,
        reference_mime: cf_ref_mime,
        width: out_w,
        height: out_h
      ) do |res|
        handle_render_callback(
          res: res,
          model_path: model_path,
          source_bytes: source_bytes,
          model_name: model_name.sub(%r{\A@cf/black-forest-labs/}, ''),
          resolution: "#{out_w}×#{out_h}",
          aspect_ratio: aspect_ratio,
          compiled_prompt: compiled_prompt,
          settings: settings
        )
      end
    end

    def start_gemini_render(cfg:, payload:, settings:, aspect_ratio:, mime:, clean_b64:,
                            source_bytes:, ref_b64:, ref_mime:, model_path:)
      api_key = cfg['api_key'].to_s.strip
      if api_key.empty?
        dispatch('render_finished', {
          ok: false,
          need_api_key: true,
          error: 'Chưa có Google Gemini API Key. Mở Cài đặt để nhập key hoặc chuyển sang Cloudflare Workers AI miễn phí.'
        })
        return
      end

      model_name = payload['model'].to_s.strip
      model_name = Config.effective_model(cfg) if model_name.empty?
      resolution = payload['resolution'].to_s.strip
      resolution = cfg['resolution'] || Config::DEFAULT_RESOLUTION if resolution.empty?
      base_url = Config.effective_api_base(cfg)

      compiled_prompt = PromptBuilder.build(settings)

      dispatch('render_started', {
        provider: 'gemini',
        model: model_name,
        resolution: resolution,
        aspect_ratio: aspect_ratio,
        prompt: compiled_prompt
      })

      @gemini.render_async(
        api_key: api_key,
        model: model_name,
        prompt: compiled_prompt,
        image_base64: clean_b64,
        mime_type: mime,
        aspect_ratio: aspect_ratio,
        resolution: resolution,
        reference_image_base64: ref_b64,
        reference_mime_type: ref_mime,
        base_url: base_url
      ) do |res|
        handle_render_callback(
          res: res,
          model_path: model_path,
          source_bytes: source_bytes,
          model_name: model_name,
          resolution: resolution,
          aspect_ratio: aspect_ratio,
          compiled_prompt: compiled_prompt,
          settings: settings
        )
      end
    end

    def handle_render_callback(res:, model_path:, source_bytes:, model_name:, resolution:,
                               aspect_ratio:, compiled_prompt:, settings:)
      if res[:ok]
        entry = HistoryStore.save_render(
          model_path: model_path,
          source_bytes: source_bytes,
          result_bytes: res[:image_bytes],
          result_mime: res[:mime_type],
          model_name: model_name,
          resolution: resolution,
          aspect_ratio: aspect_ratio,
          duration_sec: res[:duration_sec],
          prompt: compiled_prompt,
          settings: settings,
          width: res[:width],
          height: res[:height],
          note: res[:note]
        )
        dispatch('render_finished', {
          ok: true,
          entry: entry,
          history: HistoryStore.list(model_path)
        })
      else
        dispatch('render_finished', {
          ok: false,
          cancelled: res[:cancelled] == true,
          quota_free_tier: res[:quota_free_tier] == true,
          error: res[:error] || 'Render thất bại.'
        })
      end
    end

    def handle_cancel_render
      @gemini.cancel
      @cloudflare.cancel
      dispatch('render_finished', { ok: false, cancelled: true, error: 'Đã hủy tiến trình render.' })
    end

    def handle_load_history
      info = current_model_info
      dispatch('history_loaded', {
        model: info,
        history: HistoryStore.list(info[:path])
      })
    end

    def handle_delete_history(entry_id)
      model_path = current_model_info[:path]
      deleted = HistoryStore.delete(model_path, entry_id.to_s)
      dispatch('history_deleted', {
        ok: deleted,
        id: entry_id.to_s,
        history: HistoryStore.list(model_path)
      })
    rescue StandardError => e
      dispatch('history_deleted', { ok: false, error: e.message })
    end

    def handle_save_image(entry_id)
      model_path = current_model_info[:path]
      entry = HistoryStore.find(model_path, entry_id.to_s)
      unless entry
        dispatch('image_saved', { ok: false, error: 'Không tìm thấy ảnh trong lịch sử.' })
        return
      end

      ext = HistoryStore.ext_for_mime(entry['mime_type'])
      default_dir = model_path.empty? ? File.expand_path('~/Desktop') : File.dirname(model_path)
      default_name = "render_#{entry['id']}.#{ext}"
      dest = UI.savepanel('Lưu ảnh render', default_dir, default_name)
      if dest.nil? || dest.to_s.strip.empty?
        dispatch('image_saved', { ok: false, cancelled: true })
        return
      end

      dest = "#{dest}.#{ext}" if File.extname(dest).empty?
      HistoryStore.export_image(model_path, entry_id.to_s, dest)
      dispatch('image_saved', { ok: true, path: dest })
    rescue StandardError => e
      dispatch('image_saved', { ok: false, error: e.message })
    end

    def handle_open_external(url)
      target = url.to_s.strip
      return unless target.start_with?('https://')

      UI.openURL(target)
    end
  end
end
