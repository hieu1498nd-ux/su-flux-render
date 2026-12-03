# frozen_string_literal: true

require 'base64'

module SUGeminiRender
  module PresetCatalog
    PRESETS = [
      {
        id: 'modern_living',
        title: 'Hiện đại sáng thoáng',
        category: 'interior',
        category_label: 'Nội thất',
        filename: 'modern_living.jpg',
        hint: 'Modern daylight interior mood, neutral light grey concrete and warm plaster, light oak flooring, soft morning window light, crisp architectural shadows.'
      },
      {
        id: 'japandi_warm',
        title: 'Japandi gỗ ấm',
        category: 'interior',
        category_label: 'Nội thất',
        filename: 'japandi_warm.jpg',
        hint: 'Calm Japandi interior atmosphere, natural ash wood slats, warm beige limewash plaster, travertine stone, sheer curtains diffusing soft afternoon light.'
      },
      {
        id: 'vn_townhouse_afternoon',
        title: 'Nhà phố VN nắng chiều',
        category: 'exterior',
        category_label: 'Ngoại thất',
        filename: 'vn_townhouse_afternoon.jpg',
        hint: 'Vietnamese urban residential street context, golden late afternoon sunlight with soft angled architectural shadows, timber soffits, clean sidewalk and green balcony planters.'
      }
    ].freeze

    SUPPORTED_EXTS = %w[.jpg .jpeg .png .webp].freeze

    module_function

    def presets_dir
      File.join(__dir__, 'ui', 'presets')
    end

    def all_presets
      items = PRESETS.dup
      known_files = PRESETS.map { |p| p[:filename].downcase }
      if Dir.exist?(presets_dir)
        Dir.children(presets_dir).sort.each do |fname|
          ext = File.extname(fname).downcase
          next unless SUPPORTED_EXTS.include?(ext)
          next if known_files.include?(fname.downcase)

          base = File.basename(fname, ext)
          safe_id = "custom_#{base.gsub(/[^a-zA-Z0-9_-]/, '_')}"
          items << {
            id: safe_id,
            title: base.tr('_-', ' ').strip,
            category: 'custom',
            category_label: 'Tùy chỉnh',
            filename: fname,
            hint: ''
          }
        end
      end
      items
    end

    def find(id)
      all_presets.find { |p| p[:id] == id.to_s }
    end

    def public_list
      all_presets.map do |p|
        path = File.join(presets_dir, p[:filename])
        {
          id: p[:id],
          title: p[:title],
          category: p[:category],
          category_label: p[:category_label],
          src: "presets/#{p[:filename]}",
          available: File.exist?(path)
        }
      end
    end

    def load_image_data(id)
      preset = find(id)
      raise 'Bối cảnh mẫu không tồn tại.' unless preset

      path = File.join(presets_dir, File.basename(preset[:filename]))
      raise "Thiếu file ảnh mẫu: #{preset[:filename]}" unless File.exist?(path)

      ext = File.extname(path).downcase
      mime = case ext
             when '.png' then 'image/png'
             when '.webp' then 'image/webp'
             else 'image/jpeg'
             end
      b64 = Base64.strict_encode64(File.binread(path))
      {
        preset: preset,
        mime_type: mime,
        base64: b64
      }
    end
  end
end
