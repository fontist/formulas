#!/usr/bin/env ruby
# frozen_string_literal: true

# Schema validation for fontist formulas (v4, v5 and v6 schemas)
# Validates YAML syntax and schema structure for all formulas

require "yaml"
require "optparse"
require "date"
require "time"
require "json"
require "fileutils"

class ValidateSchema
  SCHEMA_V5_REQUIRED_FIELDS = %w[resources].freeze
  FONT_REQUIRED_FIELDS = %w[name styles].freeze
  STYLE_REQUIRED_FIELDS = %w[family_name type font].freeze

  # Top-level 'name' is optional in v5 - it can be derived from fonts[0].name
  # But we should warn if it's missing for clarity
  SCHEMA_V5_OPTIONAL_BUT_RECOMMENDED = %w[name description].freeze

  CATEGORY_STYLES = %w[serif sans-serif monospace display script handwriting decorative].freeze
  CATEGORY_SCRIPTS = %w[latin cjk arabic cyrillic hebrew devanagari thai other].freeze
  CATEGORY_USE_CASES = %w[body heading code ui decorative caption].freeze

  # Version 6 per-style font metadata (schema/formula-v6.schema.json).
  V6_UNICODE_RANGE_PATTERN = /\AU\+([0-9A-F]{4,6})(?:-([0-9A-F]{4,6}))?\z/.freeze
  V6_COLOR_FORMATS = %w[colr_v0 colr_v1 cpal svg cbdt sbix].freeze
  V6_EMBEDDING_LABELS = %w[
    restricted-license preview-print editable no-subsetting bitmap-only
  ].freeze
  V6_EMBEDDING_BITS = {
    0x0002 => "restricted-license",
    0x0004 => "preview-print",
    0x0008 => "editable",
    0x0100 => "no-subsetting",
    0x0200 => "bitmap-only",
  }.freeze
  V6_AXIS_TAG_PATTERN = /\A[A-Za-z0-9]{4}\z/.freeze
  V6_FEATURE_TAG_PATTERN = /\A[A-Za-z0-9]{4}\z/.freeze
  V6_UNICODE_KEYS = %w[total_codepoints ranges blocks scripts].freeze
  V6_AXIS_KEYS = %w[tag name min default max].freeze
  V6_NAMED_INSTANCE_KEYS = %w[name postscript_name coordinates].freeze

  attr_reader :errors, :warnings

  def initialize(args)
    OptionParser.new do |opts|
      opts.banner = "Usage: ruby validate_schema.rb [options]"

      opts.on("--directory DIR", "Directory to scan for formulas") do |dir|
        @directory = dir
      end

      opts.on("--fail-fast", "Stop on first error") do
        @fail_fast = true
      end

      opts.on("--json-output FILE", "Write structured results as JSON") do |file|
        @json_output = file
      end

      opts.on("--only PATHS", "Comma-separated list of formula paths (skip glob)") do |paths|
        @only = paths.split(",").map(&:strip)
      end
    end.parse!(args)

    @directory ||= "Formulas"
    @fail_fast ||= false
    @errors = []
    @warnings = []
    @total = 0
    @passed = 0
    @started_at = Time.now.utc
  end

  def call
    run
    exit 1 if @errors.any?
  end

  # Runs validation without exiting; used by the CLI and by specs.
  def run
    puts "Validating formula schemas in: #{@directory}"
    puts "=" * 60

    formula_files.each do |file|
      @total += 1
      validate_file(file)

      break if @fail_fast && @errors.any?
    end

    print_results
    write_json_results if @json_output
    self
  end

  private

  def formula_files
    return @only.select { |f| File.exist?(f) }.sort if @only

    Dir.glob(File.join(@directory, "**/*.yml")).sort
  end

  def validate_file(file)
    content = load_yaml(file)
    return unless content

    schema_version = content["schema_version"] || 4

    # Validate based on schema version
    case schema_version
    when 6
      validate_v6_schema(file, content)
    when 5
      validate_v5_schema(file, content)
    when 4
      validate_v4_schema(file, content)
    else
      add_error(file, "Unsupported schema_version: #{schema_version.inspect}")
    end

    validate_fonts_or_collections(file, content)

    validate_categories(file, content)

    # Common validations
    validate_fonts(file, content)
    validate_naming(file, content)

    @passed += 1 if @errors.none? { |e| e[:file] == file }
  rescue StandardError => e
    add_error(file, "Unexpected error: #{e.message}")
  end

  def load_yaml(file)
    YAML.safe_load_file(file, permitted_classes: [Date])
  rescue Psych::SyntaxError => e
    add_error(file, "YAML syntax error: #{e.message}")
    nil
  end

  def validate_v5_schema(file, content)
    SCHEMA_V5_REQUIRED_FIELDS.each do |field|
      unless content[field]
        add_error(file, "Missing required field: #{field}")
      end
    end

    # Warn about missing optional-but-recommended fields
    SCHEMA_V5_OPTIONAL_BUT_RECOMMENDED.each do |field|
      unless content[field]
        add_warning(file, "Missing recommended field: #{field}")
      end
    end

    # Validate resources structure (v5 style)
    resources = content["resources"]
    return unless resources

    resources.each do |name, resource|
      validate_v5_resource(file, name, resource)
    end
  end

  def validate_v6_schema(file, content)
    validate_v5_schema(file, content)

    each_style(content) do |style, label|
      validate_v6_style_metadata(file, style, label)
    end
  end

  # Yields every style of the formula (fonts and font_collections) with a
  # human-readable label for diagnostics.
  def each_style(content)
    Array(content["fonts"]).each_with_index do |font, fidx|
      next unless font.is_a?(Hash)

      Array(font["styles"]).each_with_index do |style, sidx|
        next unless style.is_a?(Hash)

        yield style, "font #{fidx} style #{sidx} (#{style["family_name"] || font["name"]})"
      end
    end
    Array(content["font_collections"]).each_with_index do |collection, cidx|
      next unless collection.is_a?(Hash)

      Array(collection["fonts"]).each_with_index do |font, fidx|
        next unless font.is_a?(Hash)

        Array(font["styles"]).each_with_index do |style, sidx|
          next unless style.is_a?(Hash)

          yield style, "collection #{cidx} font #{fidx} style #{sidx} " \
                       "(#{style["family_name"] || font["name"]})"
        end
      end
    end
  end

  def validate_v6_style_metadata(file, style, label)
    validate_v6_unicode(file, style["unicode"], label) if style.key?("unicode")
    validate_v6_features(file, style["opentype_features"], label) if style.key?("opentype_features")
    validate_v6_color_formats(file, style["color_formats"], label) if style.key?("color_formats")
    axes = validate_v6_axes(file, style["axes"], label) if style.key?("axes")
    validate_v6_axes_consistency(file, style, axes, label) if style.key?("axes")
    validate_v6_named_instances(file, style["named_instances"], label, axes) if style.key?("named_instances")
    validate_v6_embedding(file, style, label)
  end

  def validate_v6_unicode(file, unicode, label)
    unless unicode.is_a?(Hash)
      add_error(file, "#{label}: unicode must be a mapping, got #{unicode.class}")
      return
    end

    unknown = unicode.keys - V6_UNICODE_KEYS
    add_error(file, "#{label}: unicode has unknown fields: #{unknown.join(', ')}") unless unknown.empty?

    unless unicode.key?("total_codepoints")
      add_error(file, "#{label}: unicode missing required field: total_codepoints")
    end
    unless unicode.key?("ranges")
      add_error(file, "#{label}: unicode missing required field: ranges")
    end

    total = unicode["total_codepoints"]
    unless total.is_a?(Integer) && total >= 0
      add_error(file, "#{label}: unicode.total_codepoints must be a non-negative integer, got #{total.inspect}")
    end

    ranges = unicode["ranges"]
    if ranges
      unless ranges.is_a?(Array) && !ranges.empty?
        add_error(file, "#{label}: unicode.ranges must be a non-empty array")
        ranges = nil
      end
    end
    return unless ranges

    parsed = validate_unicode_ranges(file, ranges, label)
    if parsed && total.is_a?(Integer) && total >= 0
      covered = parsed.sum { |first, last| last - first + 1 }
      if covered != total
        add_error(file, "#{label}: unicode.total_codepoints #{total} does not match " \
                        "ranges coverage #{covered}")
      end
    end

    %w[blocks scripts].each do |key|
      next unless unicode.key?(key)

      value = unicode[key]
      unless value.is_a?(Array) && value.all? { |v| v.is_a?(String) && !v.empty? }
        add_error(file, "#{label}: unicode.#{key} must be an array of non-empty strings")
      end
    end
  end

  def validate_unicode_ranges(file, ranges, label)
    parsed = []
    ok = true
    ranges.each_with_index do |range, idx|
      match = V6_UNICODE_RANGE_PATTERN.match(range.to_s)
      unless match && range.is_a?(String)
        add_error(file, "#{label}: unicode.ranges[#{idx}] invalid unicode range #{range.inspect} " \
                        "(expected U+XXXX or U+XXXX-YYYY, uppercase hex)")
        ok = false
        next
      end
      first = match[1].to_i(16)
      last = (match[2] || match[1]).to_i(16)
      if first > last
        add_error(file, "#{label}: unicode.ranges[#{idx}] has first > last: #{range}")
        ok = false
      elsif last > 0x10FFFF
        add_error(file, "#{label}: unicode.ranges[#{idx}] exceeds U+10FFFF: #{range}")
        ok = false
      end
      if parsed.any? && first <= parsed.last[1]
        add_warning(file, "#{label}: unicode.ranges[#{idx}] is out of order or overlaps " \
                          "the previous range")
      end
      parsed << [first, last]
    end
    ok ? parsed : nil
  end

  def validate_v6_features(file, features, label)
    unless features.is_a?(Array)
      add_error(file, "#{label}: opentype_features must be an array")
      return
    end

    unless features.all? { |f| f.is_a?(String) && V6_FEATURE_TAG_PATTERN.match?(f) }
      add_error(file, "#{label}: opentype_features must contain 4-character OpenType tags")
    end
    add_error(file, "#{label}: opentype_features contains duplicate tags") if features.uniq.size != features.size
  end

  def validate_v6_color_formats(file, formats, label)
    unless formats.is_a?(Array)
      add_error(file, "#{label}: color_formats must be an array")
      return
    end

    unknown = formats.reject { |f| V6_COLOR_FORMATS.include?(f) }
    unless unknown.empty?
      add_error(file, "#{label}: color_formats has unknown values: #{unknown.join(', ')} " \
                      "(allowed: #{V6_COLOR_FORMATS.join(', ')})")
    end
    add_error(file, "#{label}: color_formats contains duplicates") if formats.uniq.size != formats.size
  end

  def validate_v6_axes(file, axes, label)
    unless axes.is_a?(Array)
      add_error(file, "#{label}: axes must be an array")
      return nil
    end

    axis_tags = []
    axes.each_with_index do |axis, idx|
      unless axis.is_a?(Hash)
        add_error(file, "#{label}: axes[#{idx}] must be a mapping")
        next
      end
      unknown = axis.keys - V6_AXIS_KEYS
      add_error(file, "#{label}: axes[#{idx}] has unknown fields: #{unknown.join(', ')}") unless unknown.empty?
      %w[tag min default max].each do |key|
        add_error(file, "#{label}: axes[#{idx}] missing required field: #{key}") unless axis.key?(key)
      end
      tag = axis["tag"]
      unless tag.is_a?(String) && V6_AXIS_TAG_PATTERN.match?(tag)
        add_error(file, "#{label}: axes[#{idx}].tag must be a 4-character OpenType axis tag, got #{tag.inspect}")
      end
      if axis.key?("name") && !axis["name"].is_a?(String)
        add_error(file, "#{label}: axes[#{idx}].name must be a string")
      end
      values = %w[min default max].map { |k| axis[k] }
      if !values.all? { |v| v.is_a?(Numeric) }
        add_error(file, "#{label}: axes[#{idx}] min/default/max must be numbers")
      elsif axis["min"] > axis["default"] || axis["default"] > axis["max"]
        add_error(file, "#{label}: axes[#{idx}] must satisfy min <= default <= max " \
                        "(#{axis["min"]} / #{axis["default"]} / #{axis["max"]})")
      end
      if tag.is_a?(String)
        add_error(file, "#{label}: duplicate axis tag #{tag}") if axis_tags.include?(tag)
        axis_tags << tag
      end
    end

    axis_tags
  end

  def validate_v6_axes_consistency(file, style, axis_tags, label)
    variable_axes = style["variable_axes"]
    if variable_axes.is_a?(Array) && axis_tags &&
       variable_axes.map(&:to_s).sort != axis_tags.sort
      add_warning(file, "#{label}: variable_axes #{variable_axes.inspect} does not match " \
                        "axes tags #{axis_tags.inspect}")
    end

    return unless style["variable_font"] == false && axis_tags && !axis_tags.empty?

    add_warning(file, "#{label}: variable_font is false but axes are declared #{axis_tags.inspect}")
  end

  def validate_v6_named_instances(file, instances, label, axis_tags)
    unless instances.is_a?(Array)
      add_error(file, "#{label}: named_instances must be an array")
      return
    end

    instances.each_with_index do |instance, idx|
      unless instance.is_a?(Hash)
        add_error(file, "#{label}: named_instances[#{idx}] must be a mapping")
        next
      end
      unknown = instance.keys - V6_NAMED_INSTANCE_KEYS
      add_error(file, "#{label}: named_instances[#{idx}] has unknown fields: #{unknown.join(', ')}") unless unknown.empty?
      unless instance["name"].is_a?(String) && !instance["name"].empty?
        add_error(file, "#{label}: named_instances[#{idx}] missing required field: name")
      end
      if instance.key?("postscript_name") && !instance["postscript_name"].is_a?(String)
        add_error(file, "#{label}: named_instances[#{idx}].postscript_name must be a string")
      end
      coords = instance["coordinates"]
      unless coords.is_a?(Hash) && !coords.empty?
        add_error(file, "#{label}: named_instances[#{idx}] missing required field: coordinates")
        next
      end
      coords.each do |tag, value|
        unless tag.is_a?(String) && V6_AXIS_TAG_PATTERN.match?(tag)
          add_error(file, "#{label}: named_instances[#{idx}] invalid coordinate axis #{tag.inspect}")
        end
        unless value.is_a?(Numeric)
          add_error(file, "#{label}: named_instances[#{idx}] coordinate #{tag} must be a number, got #{value.inspect}")
        end
        next unless axis_tags && !axis_tags.include?(tag)

        add_error(file, "#{label}: named_instances[#{idx}] coordinate axis #{tag.inspect} " \
                        "is not declared in axes (#{axis_tags.join(', ')})")
      end
    end
  end

  def validate_v6_embedding(file, style, label)
    if style.key?("fs_type")
      fs_type = style["fs_type"]
      unless fs_type.is_a?(Integer) && fs_type.between?(0, 0xFFFF)
        add_error(file, "#{label}: fs_type must be an integer in 0..65535, got #{fs_type.inspect}")
        fs_type = nil
      end
    else
      fs_type = nil
    end

    return unless style.key?("embedding")

    embedding = style["embedding"]
    unless embedding.is_a?(Array)
      add_error(file, "#{label}: embedding must be an array")
      return
    end

    unknown = embedding.reject { |e| V6_EMBEDDING_LABELS.include?(e) }
    unless unknown.empty?
      add_error(file, "#{label}: embedding has unknown labels: #{unknown.join(', ')} " \
                      "(allowed: #{V6_EMBEDDING_LABELS.join(', ')})")
    end
    add_error(file, "#{label}: embedding contains duplicates") if embedding.uniq.size != embedding.size

    return unless fs_type && embedding.all? { |e| e.is_a?(String) }

    expected = V6_EMBEDDING_BITS.select { |mask, _| (fs_type & mask) != 0 }.values
    if expected.sort != embedding.sort
      add_warning(file, "#{label}: embedding #{embedding.inspect} does not match " \
                        "fs_type #{fs_type} (expected #{expected.inspect})")
    end
  end

  def validate_categories(file, content)
    categories = content["categories"]
    return unless categories

    unless categories.is_a?(Hash)
      add_error(file, "categories must be a mapping (hash), got #{categories.class}")
      return
    end

    validate_category_enum(file, categories, "style", CATEGORY_STYLES, array: false)
    validate_category_enum(file, categories, "script", CATEGORY_SCRIPTS, array: true)
    validate_category_enum(file, categories, "use_case", CATEGORY_USE_CASES, array: false)

    return unless categories.key?("variable") &&
                  ![true, false].include?(categories["variable"])

    add_error(file, "categories.variable must be boolean, " \
                    "got #{categories["variable"].inspect}")
  end

  def validate_category_enum(file, categories, key, allowed, array:)
    return unless categories.key?(key)

    value = categories[key]
    values = array ? normalize_array(value, key) : [value]
    return if values.nil?

    values.each do |v|
      next if allowed.include?(v)

      add_warning(file, "categories.#{key} unknown value '#{v}' " \
                        "— allowed: #{allowed.join(', ')}")
    end
  end

  def normalize_array(value, key)
    return [value] unless value.is_a?(Array)

    value
  rescue StandardError
    add_error(file, "categories.#{key} must be string or array")
    nil
  end

  def validate_v5_resource(file, name, resource)
    # Google-sourced resources
    if resource["source"] == "google"
      unless resource["family"]
        add_error(file, "Google resource '#{name}' missing 'family' field")
      end

      unless resource["files"].is_a?(Array)
        add_error(file, "Google resource '#{name}' must have 'files' array")
      end

      unless resource["format"]
        add_warning(file, "Google resource '#{name}' missing 'format' field")
      end
    elsif resource["source"] == "windows_fod"
      # Windows Features-on-Demand resources install via a capability name,
      # not a download URL (all Formulas/windows/*_supplemental_fonts.yml).
      unless resource["capability_name"]
        add_error(file, "Windows FoD resource '#{name}' missing 'capability_name' field")
      end
    else
      # URL-based resources (legacy v4 style still supported)
      unless resource["urls"] || resource["url"]
        add_error(file, "Resource '#{name}' must have 'urls' or 'url' field")
      end

      if resource["urls"] && !resource["sha256"]
        add_warning(file, "Resource '#{name}' missing SHA256 checksum")
      end
    end
  end

  def validate_v4_schema(file, content)
    # Legacy v4 formulas predate the required top-level name; resources is
    # the only structural requirement (name is derived from fonts[0].name).
    unless content["resources"]
      add_error(file, "Missing required field: resources")
    end

    validate_fonts_or_collections(file, content)
  end

  def validate_fonts_or_collections(file, content)
    unless content["fonts"] || content["font_collections"]
      add_error(file, "Missing required field: fonts or font_collections")
    end
  end

  def validate_fonts(file, content)
    fonts = content["fonts"]
    return unless fonts

    fonts.each_with_index do |font, idx|
      FONT_REQUIRED_FIELDS.each do |field|
        unless font[field]
          add_error(file, "Font #{idx} missing required field: #{field}")
        end
      end

      styles = font["styles"]
      next unless styles

      styles.each_with_index do |style, sidx|
        STYLE_REQUIRED_FIELDS.each do |field|
          unless style[field]
            add_error(file, "Font #{idx} style #{sidx} missing: #{field}")
          end
        end
      end
    end
  end

  def validate_naming(file, content)
    name = content["name"]
    return unless name

    expected_filename = name.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/^_|_$/, "") + ".yml"
    actual_filename = File.basename(file)

    # Extract just the formula name from path
    formula_dir = File.dirname(file)
    formula_path = file.sub(/^Formulas\//, "")

    # For formulas in subdirectories, the filename should match the name
    if actual_filename != expected_filename
      add_warning(file, "Filename '#{actual_filename}' doesn't match " \
                        "expected '#{expected_filename}' from name: #{name}")
    end
  end

  def add_error(file, message)
    @errors << { file: file, message: message }
    puts "  ERROR: #{file}"
    puts "         #{message}"
  end

  def add_warning(file, message)
    @warnings << { file: file, message: message }
    puts "  WARN:  #{file}"
    puts "         #{message}"
  end

  def print_results
    puts
    puts "=" * 60
    puts "VALIDATION RESULTS"
    puts "=" * 60
    puts "Total formulas:  #{@total}"
    puts "Passed:          #{@passed}"
    puts "Errors:          #{@errors.size}"
    puts "Warnings:        #{@warnings.size}"

    if @errors.any?
      puts
      puts "FAILED FORMULAS:"
      @errors.group_by { |e| e[:file] }.each do |file, errs|
        puts "  #{file}"
        errs.each { |e| puts "    - #{e[:message]}" }
      end
    end

    if @warnings.any?
      puts
      puts "WARNINGS (first 20):"
      @warnings.first(20).each do |w|
        puts "  #{w[:file]}: #{w[:message]}"
      end
      puts "  ... and #{@warnings.size - 20} more" if @warnings.size > 20
    end

    puts
    if @errors.empty?
      puts "All formulas passed schema validation."
    else
      puts "Schema validation FAILED."
    end
  end

  def write_json_results
    failures = @errors.map do |e|
      {
        "formula" => derive_formula_name(e[:file]),
        "formula_path" => relativise(e[:file]),
        "message" => e[:message],
        "severity" => "error",
      }
    end

    warnings = @warnings.map do |w|
      {
        "formula" => derive_formula_name(w[:file]),
        "formula_path" => relativise(w[:file]),
        "message" => w[:message],
        "severity" => "warning",
      }
    end

    data = {
      "check" => "schema",
      "platform" => "all",
      "scope" => derive_scope,
      "started_at" => @started_at.iso8601,
      "completed_at" => Time.now.utc.iso8601,
      "summary" => {
        "total" => @total,
        "passed" => @passed,
        "failed" => @errors.size,
        "warnings" => @warnings.size,
        "skipped" => 0,
      },
      "failures" => failures,
      "warnings" => warnings,
    }

    FileUtils.mkdir_p(File.dirname(@json_output))
    File.write(@json_output, JSON.pretty_generate(data))
    puts "JSON results written to: #{@json_output}"
  end

  def derive_formula_name(file)
    File.basename(file, ".yml")
  end

  def relativise(file)
    file.sub(%r{^\./}, "")
  end

  def derive_scope
    case @directory
    when %r{google}i then "google"
    when %r{sil}i then "sil"
    when %r{macos}i then "macos"
    else "full"
    end
  end
end

ValidateSchema.new(ARGV.dup).call if $PROGRAM_NAME == __FILE__
