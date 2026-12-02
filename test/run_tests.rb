# frozen_string_literal: true

require 'base64'
require 'tmpdir'
require 'fileutils'
require 'json'

PLUGIN_ROOT = File.expand_path('../su_gemini_render', __dir__)
require File.join(PLUGIN_ROOT, 'config')
require File.join(PLUGIN_ROOT, 'prompt_builder')
require File.join(PLUGIN_ROOT, 'capture_service')
require File.join(PLUGIN_ROOT, 'gemini_client')
require File.join(PLUGIN_ROOT, 'history_store')

module SUGeminiRenderTests
  # Minimal valid 1x1 PNG
  SAMPLE_PNG = Base64.decode64(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
  ).freeze

  def self.assert(cond, msg)
    raise "FAIL: #{msg}" unless cond
  end

  def self.run_all
    results = []

    # 1. PromptBuilder interior + exterior + validation
    p_int = SUGeminiRender::PromptBuilder.build(
      space: 'living_room',
      intervention: 'strict',
      interior_style: 'japandi',
      lighting: 'warm_evening',
      enhance_pbr: true,
      additions: { 'floor' => 'light_wood' },
      custom_prompt: 'Keep the sofa beige'
    )
    assert(p_int.include?('living room'), 'interior space missing')
    assert(p_int.include?('Japandi'), 'interior style missing')
    assert(p_int.include?('light oak wood'), 'addition missing')
    assert(p_int.include?('Keep the sofa beige'), 'custom prompt missing')

    p_ext = SUGeminiRender::PromptBuilder.build(
      space: 'exterior',
      exterior: { context: 'vietnamese_townhouse', lighting: 'twilight', landscaping: 'rich' }
    )
    assert(p_ext.include?('Vietnamese urban residential street'), 'exterior context missing')
    assert(p_ext.include?('blue-hour twilight'), 'exterior lighting missing')
    assert(p_ext.include?('building massing'), 'exterior preserve rule missing')

    too_long = false
    begin
      SUGeminiRender::PromptBuilder.build(custom_prompt: 'a' * 2001)
    rescue ArgumentError
      too_long = true
    end
    assert(too_long, 'should reject prompts > 2000 chars')
    results << 'prompt_builder: ok'

    # 2. CaptureService dimension scaling
    w, h = SUGeminiRender::CaptureService.scaled_dimensions(2800, 1400, 1400)
    assert(w == 1400 && h == 700, "unexpected scaled dims: #{w}x#{h}")
    w2, h2 = SUGeminiRender::CaptureService.scaled_dimensions(800, 600, 1400)
    assert(w2 == 800 && h2 == 600, 'should not upscale smaller viewport')
    results << 'capture_service_scale: ok'

    # 3. GeminiClient payload & response parser
    data_url = "data:image/png;base64,#{Base64.strict_encode64(SAMPLE_PNG)}"
    payload = SUGeminiRender::GeminiClient.build_payload(
      prompt: 'Render this room',
      image_base64: data_url,
      model: 'gemini-3.1-flash-image-preview',
      aspect_ratio: '16:9',
      resolution: '2K'
    )
    assert(payload.dig('generationConfig', 'imageConfig', 'aspectRatio') == '16:9', 'aspectRatio missing')
    assert(payload.dig('generationConfig', 'imageConfig', 'imageSize') == '2K', 'imageSize missing')

    bad_model = false
    begin
      SUGeminiRender::GeminiClient.endpoint_url('bad/model?x=1')
    rescue RuntimeError
      bad_model = true
    end
    assert(bad_model, 'should reject invalid model name')

    fake_ok_body = JSON.generate({
      'candidates' => [{
        'finishReason' => 'STOP',
        'content' => {
          'parts' => [
            { 'text' => 'Rendered.' },
            { 'inlineData' => { 'mimeType' => 'image/png', 'data' => Base64.strict_encode64(SAMPLE_PNG) } }
          ]
        }
      }]
    })
    parsed_ok = SUGeminiRender::GeminiClient.parse_response(200, fake_ok_body)
    assert(parsed_ok[:ok] == true, 'expected ok parse')
    assert(parsed_ok[:width] == 1 && parsed_ok[:height] == 1, "expected 1x1 PNG, got #{parsed_ok[:width]}x#{parsed_ok[:height]}")

    parsed_err = SUGeminiRender::GeminiClient.parse_response(403, JSON.generate({ 'error' => { 'message' => 'API key not valid' } }))
    assert(parsed_err[:ok] == false && parsed_err[:error].include?('API key not valid'), 'expected 403 error message')
    results << 'gemini_client: ok'

    # 4. HistoryStore CRUD + path traversal guard
    Dir.mktmpdir('sugr_test_') do |tmp|
      entry = SUGeminiRender::HistoryStore.save_render(
        model_path: 'C:/Projects/House.skp',
        source_bytes: SAMPLE_PNG,
        result_bytes: SAMPLE_PNG,
        result_mime: 'image/png',
        model_name: 'gemini-3.1-flash-image-preview',
        resolution: '1K',
        aspect_ratio: '16:9',
        duration_sec: 4.2,
        prompt: 'test prompt',
        settings: { 'space' => 'living_room' },
        width: 1,
        height: 1,
        root: tmp
      )
      listed = SUGeminiRender::HistoryStore.list('C:/Projects/House.skp', root: tmp)
      assert(listed.length == 1 && listed.first['id'] == entry['id'], 'history save/list failed')

      exported = File.join(tmp, 'out.png')
      SUGeminiRender::HistoryStore.export_image('C:/Projects/House.skp', entry['id'], exported, root: tmp)
      assert(File.binread(exported) == SAMPLE_PNG, 'exported bytes mismatch')

      traversal_blocked = false
      begin
        SUGeminiRender::HistoryStore.delete('C:/Projects/House.skp', '../evil', root: tmp)
      rescue ArgumentError
        traversal_blocked = true
      end
      assert(traversal_blocked, 'path traversal in entry_id not blocked')

      deleted = SUGeminiRender::HistoryStore.delete('C:/Projects/House.skp', entry['id'], root: tmp)
      assert(deleted && SUGeminiRender::HistoryStore.list('C:/Projects/House.skp', root: tmp).empty?, 'history delete failed')
    end
    results << 'history_store: ok'

    # 5. Live SketchUp API availability check (when running inside SketchUp 2022)
    if defined?(Sketchup)
      assert(defined?(Sketchup::Http::Request), 'Sketchup::Http::Request missing')
      assert(defined?(UI::HtmlDialog), 'UI::HtmlDialog missing')
      snap = SUGeminiRender::CaptureService.capture_viewport(max_edge: 512)
      assert(snap[:data_url].start_with?('data:image/png;base64,'), 'live viewport capture failed')
      assert(snap[:width] >= 16 && snap[:height] >= 16, 'invalid live capture dims')
      results << "sketchup_2022_live_capture: ok (#{snap[:width]}x#{snap[:height]})"
    end

    results
  end
end

if __FILE__ == $PROGRAM_NAME
  puts SUGeminiRenderTests.run_all.join("\n")
end
