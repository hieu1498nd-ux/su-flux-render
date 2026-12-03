# frozen_string_literal: true

require 'sketchup.rb'
require 'extensions.rb'

module SUGeminiRender
  EXTENSION_ID = 'su_gemini_render'.freeze unless const_defined?(:EXTENSION_ID)
  EXTENSION_NAME = 'SU Gemini Render'.freeze unless const_defined?(:EXTENSION_NAME)
  EXTENSION_VERSION = '1.2.0'.freeze unless const_defined?(:EXTENSION_VERSION)

  unless file_loaded?(__FILE__)
    ext = SketchupExtension.new(EXTENSION_NAME, 'su_gemini_render/main')
    ext.description = 'Render SketchUp 2022 viewports to photorealistic images with Google Gemini API (BYOK).'
    ext.version = EXTENSION_VERSION
    ext.creator = 'Custom Studio'
    ext.copyright = '2026'
    Sketchup.register_extension(ext, true)
    file_loaded(__FILE__)
  end
end
