# frozen_string_literal: true

# Backfills v6 per-style metadata from local font files.
#
#   ruby process/backfill_metadata.rb --font-dir DIR [--dry-run] [--report FILE] \
#     FILE_OR_DIR...
#
# For each formula style without v6 metadata, finds the style's font file (or
# the matching TTC face by post_script_name) under DIR, extracts Unicode
# coverage, OpenType features, color capability, variation axes/named
# instances and OS/2 fsType/embedding with FontMetadataExtractor, and inserts
# the metadata fields into the style. The formula's schema_version becomes 6.
#
# Formatting and comments are preserved: the YAML block is inserted at the end
# of the style mapping, nothing else is rewritten. Styles that already carry
# v6 metadata are left untouched. Idempotent.

require "yaml"
require "date"
require "optparse"

module FormulaMetadata
  unless const_defined?(:FontMetadataExtractor, false)
    autoload :FontMetadataExtractor, File.expand_path("font_metadata_extractor", __dir__)
  end
  # Applies metadata to one formula file and returns its text.
  class MetadataBackfill
    V6_STYLE_FIELDS = %w[
      unicode opentype_features color_formats axes named_instances fs_type embedding
    ].freeze
    IDENTITY_KEYS = %w[postscript_name font_index].freeze

    attr_reader :changes, :unresolved, :skipped

    def initialize(path, font_dir:)
      @path = path
      @font_dir = font_dir
      @lines = File.read(path).lines
      @changes = { styles: 0 }
      @unresolved = []
      @skipped = []
      @inserts = []
      @schema_changed = false
      @single_cache = {}
      @all_cache = {}
    end

    def run
      content = YAML.safe_load_file(@path, permitted_classes: [Date])
      return self unless content.is_a?(Hash)

      nodes = style_nodes(Psych.parse_file(@path)&.root)
      styles = flatten_styles(content)
      if nodes.size != styles.size
        @unresolved << "#{@path}: could not map #{styles.size} styles to #{nodes.size} YAML nodes"
        return self
      end

      styles.each_with_index do |entry, idx|
        if (entry[:style].keys & V6_STYLE_FIELDS).any?
          @skipped << "#{@path}: #{entry[:label]} already has v6 metadata"
          next
        end

        metadata = metadata_for(entry)
        if metadata.nil? || metadata.empty?
          @unresolved << "#{@path}: #{entry[:label]} no font metadata source found"
          next
        end

        fields = select_v6_fields(metadata)
        if fields.empty?
          @unresolved << "#{@path}: #{entry[:label]} font carries no v6 metadata"
          next
        end

        @inserts << [nodes[idx], fields, entry[:label]]
      rescue FontMetadataExtractor::Error => e
        @unresolved << "#{@path}: #{entry[:label]}: #{e.message}"
      end

      unless @inserts.empty?
        apply_inserts
        update_schema_version
      end
      self
    end

    def changed?
      !@inserts.empty? || @schema_changed
    end

    def text
      @lines.join
    end

    private

    def flatten_styles(content)
      entries = []
      Array(content["fonts"]).each_with_index do |font, fidx|
        next unless font.is_a?(Hash)

        Array(font["styles"]).each_with_index do |style, sidx|
          next unless style.is_a?(Hash)

          entries << {
            style: style,
            kind: :font,
            font: font,
            label: "font #{fidx} style #{sidx} (#{style["family_name"] || font["name"]})",
          }
        end
      end
      Array(content["font_collections"]).each_with_index do |collection, cidx|
        next unless collection.is_a?(Hash)

        Array(collection["fonts"]).each_with_index do |font, fidx|
          next unless font.is_a?(Hash)

          Array(font["styles"]).each_with_index do |style, sidx|
            next unless style.is_a?(Hash)

            entries << {
              style: style,
              kind: :collection,
              collection: collection,
              font: font,
              label: "collection #{cidx} font #{fidx} style #{sidx} " \
                     "(#{style["family_name"] || font["name"]})",
            }
          end
        end
      end
      entries
    end

    # Style mapping nodes in the same order as flatten_styles.
    def style_nodes(root)
      return [] unless root.is_a?(Psych::Nodes::Mapping)

      top = pairs(root)
      nodes = []
      Array(top["fonts"]&.children).each do |font|
        next unless font.is_a?(Psych::Nodes::Mapping)

        styles = pairs(font)["styles"]
        next unless styles.is_a?(Psych::Nodes::Sequence)

        styles.children.each { |style| nodes << style if style.is_a?(Psych::Nodes::Mapping) }
      end
      Array(top["font_collections"]&.children).each do |collection|
        next unless collection.is_a?(Psych::Nodes::Mapping)

        Array(pairs(collection)["fonts"]&.children).each do |font|
          next unless font.is_a?(Psych::Nodes::Mapping)

          styles = pairs(font)["styles"]
          next unless styles.is_a?(Psych::Nodes::Sequence)

          styles.children.each { |style| nodes << style if style.is_a?(Psych::Nodes::Mapping) }
        end
      end
      nodes
    end

    def pairs(map)
      return {} unless map.is_a?(Psych::Nodes::Mapping)

      map.children.each_slice(2).to_h { |key, value| [key.value, value] }
    end

    def metadata_for(entry)
      style = entry[:style]
      if entry[:kind] == :collection
        collection = entry[:collection]
        path = locate_font([collection["filename"], collection["source_filename"]])
        return nil unless path

        faces = extract_all(path)
        ps_name = style["post_script_name"]
        face = faces.find { |f| f["postscript_name"] == ps_name }
        return nil unless face

        face.reject { |key, _| IDENTITY_KEYS.include?(key) }
      else
        path = locate_font([style["font"], style["source_font"]])
        return nil unless path

        if File.extname(path).downcase.match?(/\.(ttc|otc)\z/)
          faces = extract_all(path)
          face = faces.find { |f| f["postscript_name"] == style["post_script_name"] }
          return nil unless face

          face.reject { |key, _| IDENTITY_KEYS.include?(key) }
        else
          extract_single(path)
        end
      end
    end

    def locate_font(names)
      @font_files ||= Dir.glob(File.join(@font_dir, "**", "*"))
                         .select { |p| File.file?(p) }
                         .group_by { |p| File.basename(p) }
                         .transform_values(&:first)
      Array(names).compact.each do |name|
        path = @font_files[File.basename(name.to_s)]
        return path if path
      end
      nil
    end

    def extract_single(path)
      @single_cache[path] ||= FontMetadataExtractor.extract(path)
    end

    def extract_all(path)
      @all_cache[path] ||= FontMetadataExtractor.extract_all(path)
    end

    def select_v6_fields(metadata)
      fields = {}
      fields["unicode"] = metadata["unicode"] if metadata["unicode"].is_a?(Hash)
      %w[opentype_features color_formats axes named_instances].each do |key|
        value = metadata[key]
        fields[key] = value if value.is_a?(Array) && !value.empty?
      end
      fields["fs_type"] = metadata["fs_type"] if metadata["fs_type"].is_a?(Integer)
      embedding = metadata["embedding"]
      fields["embedding"] = embedding if embedding.is_a?(Array) && !embedding.empty?
      fields
    end

    def apply_inserts
      entries = @inserts.map { |node, fields, _label| [insert_line(node), node.start_column, fields] }
      entries.sort_by { |line, _, _| -line }.each do |line, column, fields|
        pad = " " * column
        yaml = Psych.dump(fields, line_width: -1)
        yaml = yaml.sub(/\A---\s*\n/, "").sub(/\.\.\.\s*\n\z/, "")
        block = yaml.lines.map { |l| l.strip.empty? ? "\n" : "#{pad}#{l}" }
        @lines.insert(line + 1, *block)
        @changes[:styles] += 1
      end
    end

    # Index of the last content line of a mapping node.
    def insert_line(node)
      col = node.start_column
      last = node.start_line
      ((node.start_line + 1)...@lines.size).each do |i|
        line = @lines[i]
        next if line.strip.empty?
        break if line[/\A */].size < col

        last = i
      end
      last
    end

    def update_schema_version
      idx = @lines.index { |line| line.match?(/\Aschema_version:\s*\d+/) }
      if idx
        updated = @lines[idx].sub(/\Aschema_version:\s*\d+/, "schema_version: 6")
        @schema_changed = updated != @lines[idx]
        @lines[idx] = updated
      else
        insert_at = @lines.first&.strip == "---" ? 1 : 0
        @lines.insert(insert_at, "schema_version: 6\n")
        @schema_changed = true
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { dry_run: false, report: nil, font_dir: nil }
  OptionParser.new do |opts|
    opts.banner = "Usage: ruby process/backfill_metadata.rb --font-dir DIR " \
                  "[--dry-run] [--report FILE] FILE_OR_DIR..."
    opts.on("--font-dir DIR", "Directory containing extracted font files") { |d| options[:font_dir] = d }
    opts.on("--dry-run", "Report without writing") { options[:dry_run] = true }
    opts.on("--report FILE", "Write a report") { |f| options[:report] = f }
  end.parse!

  raise OptionParser::MissingArgument, "--font-dir" unless options[:font_dir]

  files = ARGV.flat_map do |arg|
    File.directory?(arg) ? Dir[File.join(arg, "**", "*.yml")] : [arg]
  end.sort
  totals = { files: 0, styles: 0 }
  unresolved = []
  skipped = []
  changed_files = []

  files.each do |file|
    job = FormulaMetadata::MetadataBackfill.new(file, font_dir: options[:font_dir])
    job.run
    unresolved.concat(job.unresolved)
    skipped.concat(job.skipped)
    next unless job.changed?

    File.write(file, job.text) unless options[:dry_run]
    changed_files << file
    totals[:files] += 1
    totals[:styles] += job.changes[:styles]
  end

  puts "changed files: #{totals[:files]}"
  puts "styles given v6 metadata: #{totals[:styles]}"
  puts "already has metadata / skipped: #{skipped.size}"
  puts "unresolved: #{unresolved.size}"
  if options[:report]
    lines = [
      "changed files: #{totals[:files]}",
      "styles given v6 metadata: #{totals[:styles]}",
      "skipped: #{skipped.size}", *skipped,
      "unresolved: #{unresolved.size}", *unresolved,
    ]
    File.write(options[:report], "#{lines.join("\n")}\n")
    File.write("#{options[:report]}.changed", "#{changed_files.join("\n")}\n")
  end
end
