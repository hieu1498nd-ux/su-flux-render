# frozen_string_literal: true

require 'json'

module SUGeminiRender
  class Bridge
    def initialize(dialog)
      @dialog = dialog
      @fal = FalClient.new
      register_callbacks
    end

    def cleanup
      @fal.cancel
    end

    private

    def register_callbacks
      @dialog.add_action_callback('app_ready') { |_ctx| handle_app_ready }
      @dialog.add_action_callback('capture_viewport') { |_ctx| handle_capture }
      @dialog.add_action_callback('save_settings') { |_ctx, raw| handle_save_settings(raw) }
      @dialog.add_action_callback('test_connection') { |_ctx, raw| handle_test_connection(raw) }
      @dialog.add_action_callback('start_render') { |_ctx, raw| handle_start_render(raw) }
      @dialog.add_action_callback('chat_edit') { |_ctx, raw| handle_chat_edit(raw) }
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
      warn "[SUFluxRender] dispatch error: #{e.message}"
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
      if data['fal_api_key'].to_s.strip.empty? && data['keep_existing_key']
        data.delete('fal_api_key')
      end

      custom_ep = data['custom_controlnet_endpoint'].to_s.strip
      FalClient.queue_url(custom_ep) unless custom_ep.empty?

      edit_ep = data['edit_endpoint'].to_s.strip
      FalClient.queue_url(edit_ep) unless edit_ep.empty?

      Config.save(data)
      dispatch('settings_saved', { ok: true, config: Config.public_state })
    rescue StandardError => e
      dispatch('settings_saved', { ok: false, error: e.message })
    end

    def handle_test_connection(raw)
      data = JSON.parse(raw.to_s)
      cfg = Config.load
      key = data['fal_api_key'].to_s.strip
      key = cfg['fal_api_key'].to_s.strip if key.empty?

      @fal.check_connection_async(api_key: key) do |res|
        dispatch('connection_checked', res)
      end
    rescue StandardError => e
      dispatch('connection_checked', { ok: false, error: e.message })
    end

    # Step 1: Base Render using Fal.ai Flux + ControlNet (Depth/Canny)
    def handle_start_render(raw)
      payload = JSON.parse(raw.to_s)
      cfg = Config.load
      api_key = cfg['fal_api_key'].to_s.strip
      if api_key.empty?
        dispatch('render_finished', {
          ok: false,
          need_api_key: true,
          error: 'Chưa cấu hình FAL_API_KEY. Mở Cài đặt API để nhập key Fal.ai trước khi render.'
        })
        return
      end

      image_data_url = payload['image_data_url'].to_s
      _mime, _b64, source_bytes = FalClient.extract_base64_bytes(image_data_url)

      settings = payload['settings'].is_a?(Hash) ? payload['settings'].dup : {}
      aspect_ratio = payload['aspect_ratio'].to_s.strip
      aspect_ratio = 'original' if aspect_ratio.empty?

      mode = payload['controlnet_mode'].to_s.strip
      mode = cfg['controlnet_mode'] || Config::DEFAULT_CONTROLNET_MODE if mode.empty?
      endpoint = Config.endpoint_for_mode(mode, cfg)
      control_scale = payload['control_scale'] ? payload['control_scale'].to_f : cfg['control_scale'].to_f
      control_scale = 0.85 if control_scale <= 0

      resolution = payload['resolution'].to_s.strip
      resolution = cfg['resolution'] || Config::DEFAULT_RESOLUTION if resolution.empty?
      out_w, out_h = FalClient.resolve_dimensions(
        aspect_ratio,
        resolution,
        source_width: payload['source_width'],
        source_height: payload['source_height']
      )

      # Apply preset architectural lighting/mood guidance into prompt if chosen
      ref_payload = payload['style_reference']
      if ref_payload.is_a?(Hash) && ref_payload['mode'].to_s == 'preset'
        preset = PresetCatalog.find(ref_payload['preset_id'])
        if preset
          settings['style_reference_preset_id'] = preset[:id]
          settings['style_reference_hint'] = preset[:hint]
          settings['custom_prompt'] = [settings['custom_prompt'].to_s.strip, preset[:hint]].reject(&:empty?).join('. ')
        end
      end

      compiled_prompt = PromptBuilder.build(settings)
      model_path = current_model_info[:path]
      steps = cfg['num_inference_steps'].to_i
      steps = 28 if steps < 10
      guidance = cfg['guidance_scale'].to_f
      guidance = 3.5 if guidance <= 0
      timeout_sec = cfg['queue_timeout_sec'].to_i
      timeout_sec = FalClient::DEFAULT_TIMEOUT_SEC if timeout_sec < 30

      dispatch('render_started', {
        kind: 'base',
        endpoint: endpoint,
        resolution: "#{out_w}×#{out_h}",
        aspect_ratio: aspect_ratio,
        prompt: compiled_prompt
      })

      @fal.render_controlnet_async(
        api_key: api_key,
        endpoint: endpoint,
        prompt: compiled_prompt,
        control_image_data_url: image_data_url,
        control_mode: mode.include?('canny') ? 'canny' : 'depth',
        control_scale: control_scale,
        width: out_w,
        height: out_h,
        steps: steps,
        guidance_scale: guidance,
        timeout_sec: timeout_sec,
        on_progress: proc { |prog| dispatch('render_progress', prog) }
      ) do |res|
        handle_render_result(
          res: res,
          kind: 'base',
          parent_id: nil,
          edit_instruction: '',
          model_path: model_path,
          source_bytes: source_bytes,
          model_name: endpoint.sub(%r{\Afal-ai/}, ''),
          resolution: "#{out_w}×#{out_h}",
          aspect_ratio: aspect_ratio,
          compiled_prompt: compiled_prompt,
          settings: settings.merge('controlnet_mode' => mode, 'control_scale' => control_scale)
        )
      end
    rescue StandardError => e
      dispatch('render_finished', { ok: false, error: e.message })
    end

    # Step 2: Chat-to-Edit using fal-ai/flux/dev/image-to-image on the previously rendered image
    def handle_chat_edit(raw)
      payload = JSON.parse(raw.to_s)
      cfg = Config.load
      api_key = cfg['fal_api_key'].to_s.strip
      if api_key.empty?
        dispatch('render_finished', {
          ok: false,
          need_api_key: true,
          error: 'Chưa cấu hình FAL_API_KEY. Mở Cài đặt API để nhập key Fal.ai trước khi sửa ảnh.'
        })
        return
      end

      model_path = current_model_info[:path]
      source_entry_id = payload['entry_id'].to_s.strip
      instruction = payload['instruction'].to_s.strip
      strength = payload['strength'] ? payload['strength'].to_f : cfg['edit_strength'].to_f
      strength = 0.55 if strength <= 0

      base_entry, input_image_url = HistoryStore.image_input_for_edit(model_path, source_entry_id)
      preserved_settings = base_entry['settings'].is_a?(Hash) ? base_entry['settings'].dup : {}
      edit_prompt = PromptBuilder.build_chat_edit(
        edit_instruction: instruction,
        base_settings: preserved_settings
      )

      # Keep previous rendered image as the "Before" source for crisp Before/After comparison of the edit
      prev_bytes = if base_entry['result_path'] && File.exist?(base_entry['result_path'])
                     File.binread(base_entry['result_path'])
                   end

      endpoint = Config.effective_edit_endpoint(cfg)
      steps = [cfg['num_inference_steps'].to_i, 30].max
      guidance = cfg['guidance_scale'].to_f
      guidance = 3.5 if guidance <= 0
      timeout_sec = cfg['queue_timeout_sec'].to_i
      timeout_sec = FalClient::DEFAULT_TIMEOUT_SEC if timeout_sec < 30

      dispatch('render_started', {
        kind: 'edit',
        endpoint: endpoint,
        instruction: instruction,
        resolution: base_entry['resolution'],
        prompt: edit_prompt
      })

      @fal.edit_image_async(
        api_key: api_key,
        endpoint: endpoint,
        prompt: edit_prompt,
        image_url: input_image_url,
        strength: strength,
        steps: steps,
        guidance_scale: guidance,
        timeout_sec: timeout_sec,
        on_progress: proc { |prog| dispatch('render_progress', prog) }
      ) do |res|
        handle_render_result(
          res: res,
          kind: 'edit',
          parent_id: base_entry['id'],
          edit_instruction: instruction,
          model_path: model_path,
          source_bytes: prev_bytes,
          model_name: endpoint.sub(%r{\Afal-ai/}, ''),
          resolution: base_entry['resolution'].to_s,
          aspect_ratio: base_entry['aspect_ratio'].to_s,
          compiled_prompt: edit_prompt,
          settings: preserved_settings.merge('edit_strength' => strength)
        )
      end
    rescue StandardError => e
      dispatch('render_finished', { ok: false, error: e.message })
    end

    def handle_render_result(res:, kind:, parent_id:, edit_instruction:, model_path:,
                             source_bytes:, model_name:, resolution:, aspect_ratio:,
                             compiled_prompt:, settings:)
      if res[:ok]
        entry = HistoryStore.save_render(
          model_path: model_path,
          source_bytes: source_bytes,
          result_bytes: res[:image_bytes],
          result_mime: res[:mime_type] || 'image/png',
          model_name: model_name,
          resolution: resolution,
          aspect_ratio: aspect_ratio,
          duration_sec: res[:duration_sec],
          prompt: compiled_prompt,
          settings: settings,
          width: res[:width],
          height: res[:height],
          remote_url: res[:remote_url],
          kind: kind,
          parent_id: parent_id,
          edit_instruction: edit_instruction
        )
        dispatch('render_finished', {
          ok: true,
          kind: kind,
          entry: entry,
          history: HistoryStore.list(model_path)
        })
      else
        dispatch('render_finished', {
          ok: false,
          kind: kind,
          cancelled: res[:cancelled] == true,
          timeout: res[:timeout] == true,
          need_api_key: res[:auth_error] == true,
          error: res[:error] || 'Render thất bại.'
        })
      end
    end

    def handle_cancel_render
      @fal.cancel
      dispatch('render_finished', { ok: false, cancelled: true, error: 'Đã hủy tiến trình render trên Fal.ai.' })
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
      default_name = "flux_render_#{entry['id']}.#{ext}"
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
