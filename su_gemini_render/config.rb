# frozen_string_literal: true

require 'json'
require 'fileutils'

module SUGeminiRender
  module Config
    APP_DIR_NAME = 'SUGeminiRender'.freeze
    DEFAULT_CONTROLNET_MODE = 'depth'.freeze
    DEFAULT_CONTROLNET_ENDPOINT = 'fal-ai/flux-control-lora-depth'.freeze
    DEFAULT_EDIT_ENDPOINT = 'fal-ai/flux/dev/image-to-image'.freeze
    DEFAULT_RESOLUTION = '1024'.freeze

    CONTROLNET_MODES = [
      {
        id: 'depth',
        endpoint: 'fal-ai/flux-control-lora-depth',
        label: 'Flux ControlNet Depth (Khuyên dùng · Giữ phối cảnh 3D & chiều sâu)'
      },
      {
        id: 'canny',
        endpoint: 'fal-ai/flux-control-lora-canny',
        label: 'Flux ControlNet Canny (Khóa nét cứng kiến trúc 100%)'
      },
      {
        id: 'flux_controlnet',
        endpoint: 'fal-ai/flux-controlnet',
        label: 'Flux ControlNet (fal-ai/flux-controlnet)'
      }
    ].freeze

    AVAILABLE_RESOLUTIONS = [
      { id: '768', label: '768 px (Nhanh · Thử nghiệm)' },
      { id: '1024', label: '1024 px (Chuẩn · Khuyên dùng)' },
      { id: '1280', label: '1280 px (Chi tiết cao)' },
      { id: '1536', label: '1536 px (Tối đa)' }
    ].freeze

    ASPECT_RATIOS = %w[original 16:9 4:3 3:2 1:1 3:4 9:16].freeze

    module_function

    def data_root
      base = ENV['LOCALAPPDATA'] || ENV['APPDATA'] || File.expand_path('~')
      dir = File.join(base, APP_DIR_NAME)
      FileUtils.mkdir_p(dir) unless Dir.exist?(dir)
      dir
    end

    def config_path
      File.join(data_root, 'config.json')
    end

    def history_root
      dir = File.join(data_root, 'history')
      FileUtils.mkdir_p(dir) unless Dir.exist?(dir)
      dir
    end

    def temp_root
      dir = File.join(data_root, 'tmp')
      FileUtils.mkdir_p(dir) unless Dir.exist?(dir)
      dir
    end

    def load
      defaults = {
        'fal_api_key' => '',
        'controlnet_mode' => DEFAULT_CONTROLNET_MODE,
        'custom_controlnet_endpoint' => '',
        'edit_endpoint' => DEFAULT_EDIT_ENDPOINT,
        'control_scale' => 0.85,
        'edit_strength' => 0.55,
        'num_inference_steps' => 28,
        'guidance_scale' => 3.5,
        'resolution' => DEFAULT_RESOLUTION,
        'queue_timeout_sec' => 180,
        'capture_max_edge' => 1400
      }
      return defaults unless File.exist?(config_path)

      parsed = JSON.parse(File.read(config_path, encoding: 'UTF-8'))
      parsed.is_a?(Hash) ? defaults.merge(parsed) : defaults
    rescue StandardError
      defaults
    end

    def save(updates)
      current = load
      allowed_keys = %w[
        fal_api_key controlnet_mode custom_controlnet_endpoint edit_endpoint
        control_scale edit_strength num_inference_steps guidance_scale
        resolution queue_timeout_sec capture_max_edge
      ]
      updates.each do |k, v|
        key = k.to_s
        next unless allowed_keys.include?(key)

        current[key] = v.is_a?(String) ? v.strip : v
      end
      tmp = "#{config_path}.tmp"
      File.write(tmp, JSON.pretty_generate(current), encoding: 'UTF-8')
      FileUtils.mv(tmp, config_path)
      current
    end

    def endpoint_for_mode(mode, cfg = load)
      custom = cfg['custom_controlnet_endpoint'].to_s.strip
      return custom unless custom.empty?

      entry = CONTROLNET_MODES.find { |m| m[:id] == mode.to_s }
      entry ? entry[:endpoint] : DEFAULT_CONTROLNET_ENDPOINT
    end

    def effective_edit_endpoint(cfg = load)
      ep = cfg['edit_endpoint'].to_s.strip
      ep.empty? ? DEFAULT_EDIT_ENDPOINT : ep
    end

    def mask_secret(val)
      s = val.to_s
      return '' if s.empty?
      return '••••' if s.length <= 8

      "#{s[0, 4]}••••#{s[-4, 4]}"
    end

    def public_state
      cfg = load
      key = cfg['fal_api_key'].to_s
      mode = cfg['controlnet_mode'].to_s
      mode = DEFAULT_CONTROLNET_MODE unless CONTROLNET_MODES.any? { |m| m[:id] == mode }
      {
        has_fal_key: !key.empty?,
        fal_key_masked: mask_secret(key),
        controlnet_mode: mode,
        custom_controlnet_endpoint: cfg['custom_controlnet_endpoint'].to_s,
        effective_controlnet_endpoint: endpoint_for_mode(mode, cfg),
        edit_endpoint: effective_edit_endpoint(cfg),
        control_scale: cfg['control_scale'].to_f,
        edit_strength: cfg['edit_strength'].to_f,
        num_inference_steps: cfg['num_inference_steps'].to_i,
        guidance_scale: cfg['guidance_scale'].to_f,
        resolution: cfg['resolution'].to_s,
        queue_timeout_sec: cfg['queue_timeout_sec'].to_i,
        capture_max_edge: cfg['capture_max_edge'].to_i,
        controlnet_modes: CONTROLNET_MODES,
        available_resolutions: AVAILABLE_RESOLUTIONS,
        aspect_ratios: ASPECT_RATIOS
      }
    end
  end
end
