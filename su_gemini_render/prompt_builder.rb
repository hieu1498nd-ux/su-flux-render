# frozen_string_literal: true

module SUGeminiRender
  module PromptBuilder
    MAX_PROMPT_LENGTH = 2000

    SPACES = {
      'auto' => 'the architectural space shown in the image',
      'living_room' => 'a living room interior',
      'kitchen' => 'a kitchen interior',
      'bedroom' => 'a bedroom interior',
      'dining_room' => 'a dining room interior',
      'bathroom' => 'a bathroom interior',
      'office' => 'a home office / workspace interior',
      'exterior' => 'a building exterior'
    }.freeze

    INTERVENTIONS = {
      'strict' => 'Strict faithfulness: preserve exact camera angle, perspective, geometry, proportions, openings, and furniture placement. Only upgrade surfaces into realistic physical materials, lighting, and reflections.',
      'balanced' => 'Balanced enhancement: preserve the camera angle, architectural structure, and major layout while refining material textures, realistic lighting, soft shadows, and subtle complementary details.',
      'creative' => 'Creative visualization: keep the core spatial layout and camera perspective while richly completing realistic finishes, lighting atmosphere, and natural architectural styling.'
    }.freeze

    INTERIOR_STYLES = {
      'auto' => nil,
      'modern' => 'modern interior design',
      'minimalist' => 'minimalist interior design with clean lines',
      'luxury' => 'luxury contemporary interior design with refined materials',
      'neoclassical' => 'neoclassical interior design with subtle molding and balanced proportions',
      'scandinavian' => 'Scandinavian interior design with light wood and soft textures',
      'industrial' => 'industrial interior design with raw concrete, metal, and warm wood accents',
      'japandi' => 'Japandi interior design blending Japanese calm and Scandinavian warmth',
      'contemporary' => 'contemporary interior design'
    }.freeze

    PHOTO_STYLES = {
      'auto' => 'natural architectural photography',
      'natural' => 'natural realistic photography',
      'architectural' => 'editorial architectural photography with crisp verticals',
      'luxury' => 'high-end architectural magazine photography',
      'cinematic' => 'cinematic architectural photography with balanced tonal depth',
      'bright_airy' => 'bright and airy daylight architectural photography',
      'warm_cozy' => 'warm and cozy architectural photography'
    }.freeze

    LIGHTINGS = {
      'auto' => nil,
      'natural_daylight' => 'natural daylight entering through openings with realistic global illumination',
      'soft_daylight' => 'soft diffused daylight and gentle shadows',
      'warm_evening' => 'warm evening indoor lighting with cozy 3000K interior fixtures',
      'night_interior' => 'nighttime interior lighting with illuminated practical fixtures and dark exterior sky',
      'studio' => 'clean balanced studio-like architectural lighting',
      'overcast' => 'soft overcast daylight with even shadows'
    }.freeze

    LENSES = {
      'auto' => nil,
      '24mm' => '24mm wide-angle architectural lens look with straight vertical lines',
      '35mm' => '35mm natural perspective architectural lens look',
      '50mm' => '50mm detail-focused architectural lens look'
    }.freeze

    ADDITIONS = {
      'ceiling' => {
        'flat' => 'clean finished flat plaster ceiling',
        'recessed' => 'recessed gypsum ceiling',
        'hidden_led' => 'recessed ceiling with warm indirect cove LED lighting'
      },
      'floor' => {
        'light_wood' => 'natural light oak wood flooring',
        'dark_wood' => 'rich dark walnut wood flooring',
        'large_tile' => 'large-format matte porcelain floor tiles',
        'natural_stone' => 'honed natural stone flooring'
      },
      'walls' => {
        'warm_neutral' => 'warm neutral matte painted walls',
        'cool_neutral' => 'cool neutral architectural plaster walls',
        'wood_accent' => 'textured neutral walls with timber slat accents',
        'stone_accent' => 'neutral walls with subtle natural stone feature accents'
      },
      'curtains' => {
        'sheer' => 'soft translucent sheer curtains at windows',
        'double_layer' => 'double-layer sheer and blackout fabric curtains',
        'roller_blind' => 'minimalist fabric roller blinds'
      },
      'decor' => {
        'subtle' => 'subtle realistic architectural decor',
        'plants' => 'natural indoor greenery and potted plants',
        'artwork' => 'curated framed artwork and refined tabletop accessories'
      }
    }.freeze

    EXTERIOR_VIEWS = {
      'current' => 'Keep the exact camera angle and perspective from the SketchUp viewport.',
      'front' => 'Maintain a clean architectural front elevation perspective aligned with the building facade.'
    }.freeze

    EXTERIOR_CONTEXTS = {
      'keep_existing' => 'Keep the existing surrounding context from the model.',
      'vietnamese_townhouse' => 'Set in a realistic Vietnamese urban residential street with neighboring townhouses, clean sidewalk, and subtle street context.',
      'suburban_villa' => 'Set in a quiet upscale villa neighborhood with paved driveway, perimeter walls, and landscaped greenery.',
      'residential' => 'Set in a clean modern residential neighborhood with paved road and trees.'
    }.freeze

    EXTERIOR_LIGHTINGS = {
      'warm_late_afternoon' => 'warm late afternoon golden sunlight casting soft angled architectural shadows',
      'natural_daylight' => 'clear natural midday sunlight with crisp blue sky and subtle clouds',
      'overcast' => 'soft overcast sky with even diffused daylight',
      'twilight' => 'blue-hour twilight sky with warm glowing interior and facade accent lights',
      'night' => 'nighttime sky with illuminated interior rooms and architectural exterior lighting'
    }.freeze

    EXTERIOR_LEVELS = {
      'none' => nil,
      'subtle' => 'subtle',
      'rich' => 'lush and rich',
      'lively' => 'natural lively'
    }.freeze

    module_function

    def build(raw_options = {})
      opts = stringify_keys(raw_options)
      space = opts['space'] || 'auto'
      intervention = opts['intervention'] || 'strict'
      custom_prompt = opts['custom_prompt'].to_s.strip
      if custom_prompt.length > MAX_PROMPT_LENGTH
        raise ArgumentError, "Yêu cầu bổ sung vượt quá #{MAX_PROMPT_LENGTH} ký tự."
      end

      lines = []
      zero_based = opts['image_numbering'].to_s == 'zero_based'
      src_img_label = zero_based ? 'image 0' : 'Image 1'
      ref_img_label = zero_based ? 'image 1' : 'Image 2'

      if opts['has_style_reference']
        lines << "Transform #{src_img_label} (the SketchUp 3D model viewport) into a photorealistic architectural photograph of #{SPACES.fetch(space, SPACES['auto'])}."
        lines << "Use #{ref_img_label} as the style and context reference ONLY: match its lighting mood, color palette, atmosphere, material realism, and surrounding context tone. Strictly keep the camera angle, perspective, geometry, proportions, and layout from #{src_img_label}; do not copy #{ref_img_label} room layout or architecture."
        ref_hint = opts['style_reference_hint'].to_s.strip
        lines << "Reference context guidance: #{ref_hint}" unless ref_hint.empty?
      elsif zero_based
        lines << "Transform #{src_img_label} (the SketchUp 3D model screenshot) into a photorealistic architectural photograph of #{SPACES.fetch(space, SPACES['auto'])}."
      else
        lines << "Transform this SketchUp 3D model screenshot into a photorealistic architectural render of #{SPACES.fetch(space, SPACES['auto'])}."
      end
      lines << INTERVENTIONS.fetch(intervention, INTERVENTIONS['strict'])

      if space == 'exterior'
        build_exterior_lines(opts, lines)
      else
        build_interior_lines(opts, lines)
      end

      if opts['enhance_pbr']
        lines << 'Enhance all visible materials with physically based realism: accurate wood grain, stone veining, fabric weave, subtle specular reflections, micro-roughness, and realistic glass reflections.'
      end

      preserve = Array(opts['preserve']).map(&:to_s)
      unless preserve.empty?
        lines << "Strictly preserve: #{preserve.join(', ')}."
      end

      restrict = Array(opts['restrict']).map(&:to_s)
      unless restrict.empty?
        lines << "Restrictions: #{restrict.join('; ')}."
      end

      unless custom_prompt.empty?
        lines << "Additional user instructions: #{custom_prompt}"
      end

      lines << 'Output a single clean photorealistic photograph with no SketchUp wireframe edges, no watermarks, no text overlays, and no UI artifacts.'
      lines.join("\n")
    end

    # Combines base architectural context with a focused Chat-to-Edit instruction so
    # fal-ai/flux/dev/image-to-image updates only what the user asked while preserving layout.
    def build_chat_edit(edit_instruction:, base_settings: {})
      instruction = edit_instruction.to_s.strip
      raise ArgumentError, 'Hãy nhập yêu cầu chỉnh sửa ảnh.' if instruction.empty?
      raise ArgumentError, "Yêu cầu chỉnh sửa vượt quá #{MAX_PROMPT_LENGTH} ký tự." if instruction.length > MAX_PROMPT_LENGTH

      opts = stringify_keys(base_settings)
      space = SPACES.fetch(opts['space'].to_s, SPACES['auto'])
      style = INTERIOR_STYLES[opts['interior_style'].to_s]
      light = LIGHTINGS[opts['lighting'].to_s]

      context_parts = [space]
      context_parts << style if style
      context_parts << light if light

      lines = [
        "Edit this photorealistic architectural photograph of #{context_parts.join(', ')}.",
        "Requested edit: #{instruction}.",
        'Strictly preserve the exact camera angle, perspective, room layout, architectural geometry, windows, doors, and all untouched furniture and lighting.',
        'Maintain natural photorealistic PBR materials, coherent shadows, and clean photography with no watermarks or artifacts.'
      ]
      lines.join("\n")
    end

    def build_interior_lines(opts, lines)
      style = INTERIOR_STYLES[opts['interior_style'].to_s]
      photo = PHOTO_STYLES[opts['photo_style'].to_s] || PHOTO_STYLES['auto']
      light = LIGHTINGS[opts['lighting'].to_s]
      lens = LENSES[opts['lens'].to_s]

      descriptors = []
      descriptors << style if style
      descriptors << photo if photo
      descriptors << light if light
      descriptors << lens if lens
      lines << "Visual style & lighting: #{descriptors.join('; ')}." unless descriptors.empty?

      additions = opts['additions'].is_a?(Hash) ? opts['additions'] : {}
      chosen = []
      ADDITIONS.each do |group, mapping|
        val = additions[group].to_s
        chosen << mapping[val] if mapping.key?(val)
      end
      lines << "Complete architectural finishes where needed with: #{chosen.join(', ')}." unless chosen.empty?
    end

    def build_exterior_lines(opts, lines)
      ext = opts['exterior'].is_a?(Hash) ? stringify_keys(opts['exterior']) : {}
      lines << 'Always preserve the building massing, floor count, facade proportions, window and door openings, balconies, roof geometry, and architectural details without redesigning the building.'
      lines << EXTERIOR_VIEWS.fetch(ext['view_type'].to_s, EXTERIOR_VIEWS['current'])
      lines << EXTERIOR_CONTEXTS.fetch(ext['context'].to_s, EXTERIOR_CONTEXTS['vietnamese_townhouse'])

      ext_light = EXTERIOR_LIGHTINGS[ext['lighting'].to_s] || EXTERIOR_LIGHTINGS['warm_late_afternoon']
      lines << "Time & lighting: #{ext_light}."

      land = EXTERIOR_LEVELS[ext['landscaping'].to_s]
      lines << "Landscaping: add #{land} realistic greenery, trees, and planter vegetation." if land

      activity = EXTERIOR_LEVELS[ext['activity'].to_s]
      lines << "Street activity: include #{activity} natural street life (e.g. parked vehicles or distant pedestrians) without blocking the facade." if activity
    end

    def stringify_keys(hash)
      return {} unless hash.is_a?(Hash)

      hash.each_with_object({}) { |(k, v), acc| acc[k.to_s] = v }
    end
  end
end
