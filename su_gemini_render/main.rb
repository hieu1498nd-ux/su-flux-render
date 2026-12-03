# frozen_string_literal: true

require 'sketchup.rb'
require_relative 'config'
require_relative 'preset_catalog'
require_relative 'prompt_builder'
require_relative 'capture_service'
require_relative 'gemini_client'
require_relative 'cloudflare_client'
require_relative 'history_store'
require_relative 'bridge'

module SUGeminiRender
  PLUGIN_DIR = __dir__.freeze unless const_defined?(:PLUGIN_DIR)
  UI_HTML_PATH = File.join(PLUGIN_DIR, 'ui', 'studio.html').freeze unless const_defined?(:UI_HTML_PATH)

  @dialog = nil
  @bridge = nil

  module_function

  def open_studio
    if @dialog && @dialog.visible?
      @dialog.bring_to_front
      return
    end

    @dialog = UI::HtmlDialog.new(
      dialog_title: "#{EXTENSION_NAME} v#{EXTENSION_VERSION}",
      preferences_key: 'com.custom.su_gemini_render.studio',
      scrollable: false,
      resizable: true,
      width: 1220,
      height: 800,
      min_width: 920,
      min_height: 640,
      style: UI::HtmlDialog::STYLE_DIALOG
    )
    @bridge = Bridge.new(@dialog)
    @dialog.set_on_closed do
      @bridge&.cleanup
      @bridge = nil
      @dialog = nil
    end
    @dialog.set_file(UI_HTML_PATH)
    @dialog.center
    @dialog.show
  end

  unless file_loaded?(__FILE__)
    cmd = UI::Command.new('SU Gemini Render Studio') { SUGeminiRender.open_studio }
    cmd.tooltip = 'Mở SU Gemini Render Studio'
    cmd.status_bar_text = 'Render viewport SketchUp bằng Google Gemini API'

    icon_small = File.join(PLUGIN_DIR, 'ui', 'icons', 'toolbar_16.svg')
    icon_large = File.join(PLUGIN_DIR, 'ui', 'icons', 'toolbar_24.svg')
    cmd.small_icon = icon_small if File.exist?(icon_small)
    cmd.large_icon = icon_large if File.exist?(icon_large)

    menu = UI.menu('Extensions').add_submenu(EXTENSION_NAME)
    menu.add_item(cmd)

    toolbar = UI::Toolbar.new(EXTENSION_NAME)
    toolbar.add_item(cmd)
    toolbar.restore

    file_loaded(__FILE__)
  end
end
