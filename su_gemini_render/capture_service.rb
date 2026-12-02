# frozen_string_literal: true

require 'base64'
require 'fileutils'
require 'securerandom'

module SUGeminiRender
  module CaptureService
    MIN_EDGE = 256
    DEFAULT_MAX_EDGE = 1400

    module_function

    def capture_viewport(max_edge: DEFAULT_MAX_EDGE)
      model = Sketchup.active_model
      raise 'Không tìm thấy file SketchUp đang mở.' unless model

      view = model.active_view
      raise 'SketchUp viewport chưa sẵn sàng.' unless view

      vp_w = view.vpwidth.to_i
      vp_h = view.vpheight.to_i
      raise 'Kích thước viewport không hợp lệ.' if vp_w < 16 || vp_h < 16

      target_w, target_h = scaled_dimensions(vp_w, vp_h, max_edge.to_i)
      filename = File.join(Config.temp_root, "viewport_#{SecureRandom.hex(6)}.png")

      ok = view.write_image(
        filename: filename,
        width: target_w,
        height: target_h,
        antialias: true,
        transparent: false
      )
      raise 'Không chụp được viewport từ SketchUp.' unless ok && File.exist?(filename)

      bytes = File.binread(filename)
      File.delete(filename) if File.exist?(filename)

      {
        width: target_w,
        height: target_h,
        viewport_width: vp_w,
        viewport_height: vp_h,
        model_title: model.title.to_s.empty? ? 'Untitled' : model.title,
        model_path: model.path.to_s,
        data_url: "data:image/png;base64,#{Base64.strict_encode64(bytes)}"
      }
    end

    def scaled_dimensions(width, height, max_edge)
      limit = [max_edge, MIN_EDGE].max
      longest = [width, height].max
      return [width, height] if longest <= limit

      ratio = limit.to_f / longest.to_f
      [
        [(width * ratio).round, MIN_EDGE].max,
        [(height * ratio).round, MIN_EDGE].max
      ]
    end
  end
end
