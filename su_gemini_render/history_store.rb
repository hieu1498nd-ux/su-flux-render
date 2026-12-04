# frozen_string_literal: true

require 'json'
require 'digest'
require 'fileutils'
require 'securerandom'
require 'time'
require 'uri'
require 'base64'

module SUGeminiRender
  module HistoryStore
    VALID_ID_RE = /\A[a-zA-Z0-9_-]+\z/.freeze
    MAX_ENTRIES = 60

    module_function

    def bucket_id_for_model(model_path)
      path = model_path.to_s.strip
      return 'unsaved' if path.empty?

      normalized = path.tr('\\', '/').downcase
      Digest::SHA256.hexdigest(normalized)[0, 16]
    end

    def bucket_dir(model_path, root: Config.history_root)
      dir = File.join(root, bucket_id_for_model(model_path))
      FileUtils.mkdir_p(dir) unless Dir.exist?(dir)
      dir
    end

    def index_path(model_path, root: Config.history_root)
      File.join(bucket_dir(model_path, root: root), 'index.json')
    end

    def list(model_path, root: Config.history_root)
      entries = read_index(model_path, root: root)
      dir = bucket_dir(model_path, root: root)
      entries.select do |e|
        local_ok = !e['result_file'].to_s.empty? && File.exist?(File.join(dir, e['result_file'].to_s))
        remote_ok = !e['remote_url'].to_s.empty?
        local_ok || remote_ok
      end.map { |e| hydrate_entry(e, dir) }
    end

    def save_render(model_path:, source_bytes:, result_bytes:, result_mime:,
                    model_name:, resolution:, aspect_ratio:, duration_sec:,
                    prompt:, settings:, width:, height:, remote_url: nil,
                    kind: 'base', parent_id: nil, edit_instruction: '',
                    note: '', root: Config.history_root)
      dir = bucket_dir(model_path, root: root)
      id = "#{Time.now.strftime('%Y%m%d_%H%M%S')}_#{SecureRandom.hex(3)}"
      ext = ext_for_mime(result_mime)

      source_file = ''
      if source_bytes && !source_bytes.empty?
        source_file = "#{id}_source.png"
        File.binwrite(File.join(dir, source_file), source_bytes)
      end

      result_file = ''
      if result_bytes && !result_bytes.empty?
        result_file = "#{id}_result.#{ext}"
        File.binwrite(File.join(dir, result_file), result_bytes)
      end

      entry = {
        'id' => id,
        'created_at' => Time.now.iso8601,
        'kind' => kind.to_s,
        'parent_id' => parent_id,
        'edit_instruction' => edit_instruction.to_s,
        'model' => model_name.to_s,
        'resolution' => resolution.to_s,
        'aspect_ratio' => aspect_ratio.to_s,
        'duration_sec' => duration_sec,
        'width' => width,
        'height' => height,
        'mime_type' => result_mime.to_s,
        'prompt' => prompt.to_s,
        'note' => note.to_s,
        'remote_url' => remote_url.to_s,
        'settings' => settings.is_a?(Hash) ? settings : {},
        'source_file' => source_file,
        'result_file' => result_file
      }

      entries = read_index(model_path, root: root)
      entries.unshift(entry)

      if entries.length > MAX_ENTRIES
        overflow = entries.slice!(MAX_ENTRIES..-1)
        overflow.each { |old| delete_files(dir, old) }
      end

      write_index(model_path, entries, root: root)
      hydrate_entry(entry, dir)
    end

    def find(model_path, entry_id, root: Config.history_root)
      validate_id!(entry_id)
      dir = bucket_dir(model_path, root: root)
      entry = read_index(model_path, root: root).find { |e| e['id'] == entry_id }
      entry ? hydrate_entry(entry, dir) : nil
    end

    # Returns best input for Fal.ai Chat-to-Edit: prefer remote HTTPS URL (instant), else local base64 data URI
    def image_input_for_edit(model_path, entry_id, root: Config.history_root)
      entry = find(model_path, entry_id, root: root)
      raise 'Không tìm thấy ảnh render để chỉnh sửa.' unless entry

      remote = entry['remote_url'].to_s.strip
      return [entry, remote] if remote.start_with?('https://')

      local = entry['result_path'].to_s
      raise 'Không có ảnh gốc cục bộ hoặc URL ảnh để chỉnh sửa.' unless File.exist?(local)

      mime = entry['mime_type'].to_s.empty? ? 'image/png' : entry['mime_type']
      b64 = Base64.strict_encode64(File.binread(local))
      [entry, "data:#{mime};base64,#{b64}"]
    end

    def delete(model_path, entry_id, root: Config.history_root)
      validate_id!(entry_id)
      dir = bucket_dir(model_path, root: root)
      entries = read_index(model_path, root: root)
      target = entries.find { |e| e['id'] == entry_id }
      return false unless target

      delete_files(dir, target)
      entries.reject! { |e| e['id'] == entry_id }
      write_index(model_path, entries, root: root)
      true
    end

    def export_image(model_path, entry_id, destination_path, root: Config.history_root)
      entry = find(model_path, entry_id, root: root)
      raise 'Không tìm thấy ảnh trong lịch sử.' unless entry

      src = entry['result_path']
      raise 'File ảnh cục bộ không tồn tại trên đĩa.' unless src && File.exist?(src)

      FileUtils.cp(src, destination_path)
      destination_path
    end

    def file_url(path)
      parts = path.to_s.tr('\\', '/').split('/')
      encoded = parts.map.with_index do |seg, idx|
        next seg if idx == 0 && seg.match?(/\A[A-Za-z]:\z/)

        URI.encode_www_form_component(seg).gsub('+', '%20')
      end.join('/')
      encoded = "/#{encoded}" unless encoded.start_with?('/')
      "file://#{encoded}"
    end

    def ext_for_mime(mime)
      case mime.to_s.downcase
      when 'image/jpeg', 'image/jpg' then 'jpg'
      when 'image/webp' then 'webp'
      else 'png'
      end
    end

    def validate_id!(entry_id)
      raise ArgumentError, 'ID lịch sử không hợp lệ.' unless entry_id.to_s.match?(VALID_ID_RE)
    end

    def hydrate_entry(entry, dir)
      src_file = entry['source_file'].to_s
      res_file = entry['result_file'].to_s
      src_path = src_file.empty? ? nil : File.join(dir, src_file)
      res_path = res_file.empty? ? nil : File.join(dir, res_file)
      local_res_url = (res_path && File.exist?(res_path)) ? file_url(res_path) : nil
      remote = entry['remote_url'].to_s

      entry.merge(
        'source_path' => src_path,
        'result_path' => res_path,
        'source_url' => (src_path && File.exist?(src_path)) ? file_url(src_path) : nil,
        'result_url' => local_res_url || (remote.empty? ? nil : remote)
      )
    end

    def delete_files(dir, entry)
      %w[source_file result_file].each do |field|
        name = entry[field].to_s
        next if name.empty?

        path = File.join(dir, File.basename(name))
        File.delete(path) if File.exist?(path)
      end
    rescue StandardError
      nil
    end

    def read_index(model_path, root: Config.history_root)
      path = index_path(model_path, root: root)
      return [] unless File.exist?(path)

      data = JSON.parse(File.read(path, encoding: 'UTF-8'))
      data.is_a?(Array) ? data : []
    rescue StandardError
      []
    end

    def write_index(model_path, entries, root: Config.history_root)
      path = index_path(model_path, root: root)
      tmp = "#{path}.tmp"
      File.write(tmp, JSON.pretty_generate(entries), encoding: 'UTF-8')
      FileUtils.mv(tmp, path)
    end
  end
end
