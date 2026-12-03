# frozen_string_literal: true

require 'json'
require 'fileutils'

module SUGeminiRender
  module Config
    APP_DIR_NAME = 'SUGeminiRender'.freeze
    DEFAULT_PROVIDER = 'cloudflare'.freeze
    DEFAULT_MODEL = 'gemini-3.1-flash-image-preview'.freeze
    DEFAULT_CF_MODEL = '@cf/black-forest-labs/flux-2-klein-4b'.freeze
    DEFAULT_RESOLUTION = '1K'.freeze
    DEFAULT_CF_RESOLUTION = '768'.freeze
    DEFAULT_API_BASE = 'https://generativelanguage.googleapis.com/v1beta/models'.freeze

    AVAILABLE_MODELS = [
      { id: 'gemini-3.1-flash-image-preview', label: 'Gemini 3.1 Flash Image (Nhanh)' },
      { id: 'gemini-3-pro-image-preview', label: 'Gemini 3 Pro Image (Chất lượng cao)' },
      { id: 'gemini-2.5-flash-image', label: 'Gemini 2.5 Flash Image (Dự phòng)' }
    ].freeze

    AVAILABLE_CF_MODELS = [
      { id: '@cf/black-forest-labs/flux-2-klein-4b', label: 'FLUX.2 Klein 4B (Miễn phí · Nhanh nhất, tiết kiệm Neurons)' },
      { id: '@cf/black-forest-labs/flux-2-klein-9b', label: 'FLUX.2 Klein 9B (Miễn phí · Cân bằng chất lượng)' },
      { id: '@cf/black-forest-labs/flux-2-dev', label: 'FLUX.2 Dev (Miễn phí · Chi tiết cao, tốn Neurons hơn)' }
    ].freeze

    AVAILABLE_RESOLUTIONS = %w[1K 2K 4K].freeze
    AVAILABLE_CF_RESOLUTIONS = %w[768 1024].freeze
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
        'provider' => DEFAULT_PROVIDER,
        'api_key' => '',
        'api_base_url' => '',
        'model' => DEFAULT_MODEL,
        'custom_model' => '',
        'resolution' => DEFAULT_RESOLUTION,
        'cf_account_id' => '',
        'cf_api_token' => '',
        'cf_model' => DEFAULT_CF_MODEL,
        'cf_resolution' => DEFAULT_CF_RESOLUTION,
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
        provider api_key api_base_url model custom_model resolution
        cf_account_id cf_api_token cf_model cf_resolution capture_max_edge
      ]
      updates.each do |k, v|
        key = k.to_s
        next unless allowed_keys.include?(key)

        current[key] = v.is_a?(String) ? v.strip : v
      end
      current['provider'] = DEFAULT_PROVIDER unless %w[cloudflare gemini].include?(current['provider'])
      tmp = "#{config_path}.tmp"
      File.write(tmp, JSON.pretty_generate(current), encoding: 'UTF-8')
      FileUtils.mv(tmp, config_path)
      current
    end

    def effective_provider(cfg = load)
      p = cfg['provider'].to_s
      %w[cloudflare gemini].include?(p) ? p : DEFAULT_PROVIDER
    end

    def effective_model(cfg = load)
      custom = cfg['custom_model'].to_s.strip
      return custom unless custom.empty?

      m = cfg['model'].to_s.strip
      m.empty? ? DEFAULT_MODEL : m
    end

    def effective_cf_model(cfg = load)
      m = cfg['cf_model'].to_s.strip
      m.empty? ? DEFAULT_CF_MODEL : m
    end

    def effective_api_base(cfg = load)
      custom = cfg['api_base_url'].to_s.strip.sub(%r{/+\z}, '')
      custom.empty? ? DEFAULT_API_BASE : custom
    end

    def mask_secret(val)
      s = val.to_s
      return '' if s.empty?
      return '••••' if s.length <= 8

      "#{s[0, 4]}••••#{s[-4, 4]}"
    end

    def public_state
      cfg = load
      key = cfg['api_key'].to_s
      cf_acct = cfg['cf_account_id'].to_s
      cf_tok = cfg['cf_api_token'].to_s
      provider = effective_provider(cfg)
      {
        provider: provider,
        has_api_key: !key.empty?,
        api_key_masked: mask_secret(key),
        api_base_url: cfg['api_base_url'].to_s,
        model: cfg['model'],
        custom_model: cfg['custom_model'],
        effective_model: effective_model(cfg),
        resolution: cfg['resolution'],
        cf_account_id: cf_acct,
        has_cf_token: !cf_tok.empty?,
        cf_token_masked: mask_secret(cf_tok),
        cf_ready: !cf_acct.empty? && !cf_tok.empty?,
        cf_model: effective_cf_model(cfg),
        cf_resolution: cfg['cf_resolution'] || DEFAULT_CF_RESOLUTION,
        capture_max_edge: cfg['capture_max_edge'],
        available_models: AVAILABLE_MODELS,
        available_cf_models: AVAILABLE_CF_MODELS,
        available_resolutions: AVAILABLE_RESOLUTIONS,
        available_cf_resolutions: AVAILABLE_CF_RESOLUTIONS,
        aspect_ratios: ASPECT_RATIOS
      }
    end
  end
end
