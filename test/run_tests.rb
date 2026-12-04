# frozen_string_literal: true

require 'base64'
require 'tmpdir'
require 'fileutils'
require 'json'

PLUGIN_ROOT = File.expand_path('../su_gemini_render', __dir__)
require File.join(PLUGIN_ROOT, 'config')
require File.join(PLUGIN_ROOT, 'preset_catalog')
require File.join(PLUGIN_ROOT, 'prompt_builder')
require File.join(PLUGIN_ROOT, 'capture_service')
require File.join(PLUGIN_ROOT, 'fal_client')
require File.join(PLUGIN_ROOT, 'history_store')

module SUGeminiRenderTests
  SAMPLE_PNG = Base64.decode64(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
  ).freeze

  def self.assert(cond, msg)
    raise "FAIL: #{msg}" unless cond
  end

  def self.run_all
    results = []

    # 1. PromptBuilder base + chat_edit
    p_base = SUGeminiRender::PromptBuilder.build(
      space: 'living_room',
      intervention: 'strict',
      interior_style: 'japandi',
      lighting: 'warm_evening',
      enhance_pbr: true
    )
    assert(p_base.include?('living room') && p_base.include?('Japandi'), 'base prompt missing fields')

    p_edit = SUGeminiRender::PromptBuilder.build_chat_edit(
      edit_instruction: 'đổi tường thành màu gỗ sồi',
      base_settings: { 'space' => 'living_room', 'interior_style' => 'modern' }
    )
    assert(p_edit.include?('đổi tường thành màu gỗ sồi') && p_edit.include?('Strictly preserve'), 'chat edit prompt invalid')
    results << 'prompt_builder: ok'

    # 2. FalClient ControlNet (Depth Pro, Depth LoRA, General Canny Union) + Edit payloads + Queue parsers
    data_url = "data:image/png;base64,#{Base64.strict_encode64(SAMPLE_PNG)}"
    cn_pro = SUGeminiRender::FalClient.build_controlnet_payload(
      endpoint: 'fal-ai/flux-pro/v1/depth',
      prompt: p_base,
      control_image_data_url: data_url,
      width: 1024,
      height: 768
    )
    assert(cn_pro['control_image_url'] == data_url && cn_pro['safety_tolerance'] == '2', 'flux-pro depth payload invalid')

    cn_lora = SUGeminiRender::FalClient.build_controlnet_payload(
      endpoint: 'fal-ai/flux-lora-depth',
      prompt: p_base,
      control_image_data_url: data_url,
      width: 1024,
      height: 768
    )
    assert(cn_lora['image_url'] == data_url && cn_lora['enable_safety_checker'] == true, 'flux-lora-depth payload invalid')

    cn_union = SUGeminiRender::FalClient.build_controlnet_payload(
      endpoint: 'fal-ai/flux-general',
      prompt: p_base,
      control_image_data_url: data_url,
      control_mode: 'canny',
      control_scale: 0.85,
      width: 1024,
      height: 576
    )
    first_ctrl = cn_union.dig('controlnet_unions', 0, 'controls', 0)
    assert(first_ctrl && first_ctrl['control_mode'] == 'canny' && first_ctrl['conditioning_scale'] == 0.85, 'flux-general union payload invalid')

    edit_pl = SUGeminiRender::FalClient.build_edit_payload(
      prompt: p_edit,
      image_url: 'https://fal.media/files/sample/render.png',
      strength: 0.55
    )
    assert(edit_pl['image_url'] == 'https://fal.media/files/sample/render.png' && edit_pl['strength'] == 0.55, 'edit payload invalid')

    sub = SUGeminiRender::FalClient.parse_queue_submission(200, JSON.generate({
      'request_id' => 'req-123',
      'status' => 'IN_QUEUE',
      'queue_position' => 2,
      'status_url' => 'https://queue.fal.run/fal-ai/flux-control-lora-depth/requests/req-123/status',
      'response_url' => 'https://queue.fal.run/fal-ai/flux-control-lora-depth/requests/req-123',
      'cancel_url' => 'https://queue.fal.run/fal-ai/flux-control-lora-depth/requests/req-123/cancel'
    }))
    assert(sub[:ok] && sub[:request_id] == 'req-123' && sub[:queue_position] == 2, 'queue submission parse failed')

    st = SUGeminiRender::FalClient.parse_status_response(200, JSON.generate({
      'status' => 'COMPLETED',
      'logs' => [{ 'message' => 'Done' }]
    }))
    assert(st[:ok] && st[:status] == 'COMPLETED', 'status parse failed')

    res = SUGeminiRender::FalClient.parse_result_response(200, JSON.generate({
      'images' => [{ 'url' => 'https://fal.media/files/out.png', 'width' => 1024, 'height' => 768, 'content_type' => 'image/png' }],
      'seed' => 42
    }))
    assert(res[:ok] && res[:image_url] == 'https://fal.media/files/out.png' && res[:width] == 1024, 'result parse failed')

    err401 = SUGeminiRender::FalClient.parse_queue_submission(401, JSON.generate({ 'detail' => 'Invalid API key' }))
    assert(!err401[:ok] && err401[:auth_error] == true, '401 auth error parse failed')
    results << 'fal_client: ok'

    # 3. HistoryStore remote_url + edit chaining
    Dir.mktmpdir('sufr_test_') do |tmp|
      base = SUGeminiRender::HistoryStore.save_render(
        model_path: 'C:/Projects/Villa.skp',
        source_bytes: SAMPLE_PNG,
        result_bytes: SAMPLE_PNG,
        result_mime: 'image/png',
        model_name: 'flux-control-lora-depth',
        resolution: '1024x768',
        aspect_ratio: '4:3',
        duration_sec: 8.5,
        prompt: p_base,
        settings: { 'space' => 'living_room' },
        width: 1,
        height: 1,
        remote_url: 'https://fal.media/files/base.png',
        kind: 'base',
        root: tmp
      )
      _entry, img_input = SUGeminiRender::HistoryStore.image_input_for_edit('C:/Projects/Villa.skp', base['id'], root: tmp)
      assert(img_input == 'https://fal.media/files/base.png', 'expected remote_url for edit input')
    end
    results << 'history_store: ok'

    if defined?(Sketchup)
      assert(defined?(Sketchup::Http::Request), 'Sketchup::Http::Request missing')
      snap = SUGeminiRender::CaptureService.capture_viewport(max_edge: 512)
      assert(snap[:data_url].start_with?('data:image/png;base64,'), 'live viewport capture failed')
      results << "sketchup_2022_live_capture: ok (#{snap[:width]}x#{snap[:height]})"
    end

    results
  end
end

if __FILE__ == $PROGRAM_NAME
  puts SUGeminiRenderTests.run_all.join("\n")
end
