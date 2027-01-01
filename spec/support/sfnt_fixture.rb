# frozen_string_literal: true

# Builds minimal synthetic sfnt fonts (TTF/TTC) with just the tables the v6
# metadata extractor reads, so specs can exercise every metadata field without
# shipping binary font fixtures.
module SfntFixture
  module_function

  # options:
  #   codepoints: [Integer] (default [0x41, 0x42, 0x43, 0x61, 0x62])
  #   cmap_format: 12 or 4 (default 12)
  #   fs_type: Integer (default 0)
  #   gsub_features:, gpos_features: [String]
  #   colr_version: nil | 0 | 1, cpal:, svg:, cbdt:, sbix: booleans
  #   axes: [{tag:, name_id:, min:, default:, max:}]
  #   instances: [{name_id:, ps_name_id:, coords: [Numeric]}]
  #   names: {Integer => String}
  #   postscript_name: String (name ID 6)
  def build_font(**options)
    names = { 6 => options.fetch(:postscript_name, "Fixture-Regular") }
    names.merge!(options[:names] || {})
    tables = {}
    tables["cmap"] = build_cmap(options.fetch(:codepoints, [0x41, 0x42, 0x43, 0x61, 0x62]),
                                options.fetch(:cmap_format, 12))
    tables["OS/2"] = build_os2(options.fetch(:fs_type, 0))
    tables["name"] = build_name(names)
    tables["GSUB"] = build_layout(options[:gsub_features] || []) if options[:gsub_features]
    tables["GPOS"] = build_layout(options[:gpos_features] || []) if options[:gpos_features]
    if options[:colr_version]
      tables["COLR"] = [options[:colr_version], 0, 0, 0, 0, 0, 0].pack("n*")
    end
    tables["CPAL"] = "\x00\x00\x01\x00".b if options[:cpal]
    tables["SVG "] = "\x00\x00\x00\x00".b if options[:svg]
    tables["CBDT"] = "\x00\x02\x00\x00".b if options[:cbdt]
    tables["sbix"] = "\x00\x01\x00\x00".b if options[:sbix]
    if options[:axes]
      tables["fvar"] = build_fvar(options[:axes], options.fetch(:instances, []))
    end
    build_sfnt(tables)
  end

  def build_ttc(fonts)
    header_size = 12 + 4 * fonts.size
    offsets = []
    body = +""
    base = header_size
    fonts.each do |font|
      offsets << base
      patched = patch_table_offsets(font, base)
      body << patched
      base += patched.bytesize
    end
    "ttcf".b + [0x00010000, fonts.size].pack("NN") + offsets.pack("N*") + body
  end

  def build_sfnt(tables)
    tags = tables.keys.sort
    num_tables = tags.size
    header = [0x00010000, num_tables, 0, 0, 0].pack("Nnnnn")
    offset = header.bytesize + 16 * num_tables
    records = +""
    data = +""
    tags.each do |tag|
      bytes = tables[tag].b
      padded = bytes + ("\x00".b * ((4 - bytes.bytesize % 4) % 4))
      records << [tag.ljust(4)[0, 4]].pack("a4") + [0, offset, bytes.bytesize].pack("NNN")
      data << padded
      offset += padded.bytesize
    end
    header + records + data
  end

  def patch_table_offsets(font, base)
    bytes = font.dup
    num_tables = bytes.byteslice(4, 2).unpack1("n")
    num_tables.times do |i|
      pos = 12 + i * 16 + 8
      old = bytes.byteslice(pos, 4).unpack1("N")
      bytes[pos, 4] = [old + base].pack("N")
    end
    bytes
  end

  def build_name(names)
    records = []
    strings = +""
    names.keys.sort.each do |name_id|
      utf16 = names[name_id].encode(Encoding::UTF_16BE).b
      records << [3, 1, 0x0409, name_id, utf16.bytesize, strings.bytesize].pack("n6")
      strings << utf16
    end
    header = [0, records.size, 6 + 12 * records.size].pack("n3")
    header + records.join + strings
  end

  def build_os2(fs_type)
    bytes = "\x00".b * 78
    bytes[8, 2] = [fs_type].pack("n")
    bytes
  end

  def build_cmap(codepoints, format)
    subtable = format == 12 ? cmap_12(codepoints) : cmap_4(codepoints)
    header = [0, 1].pack("nn")
    record = [3, format == 12 ? 10 : 1, 12].pack("nnN")
    header + record + subtable
  end

  def cmap_12(codepoints)
    groups = contiguous(in_sort(codepoints))
    body = groups.map { |first, last| [first, last, 1].pack("N3") }.join
    [12, 0, 16 + body.bytesize, 0, groups.size].pack("nnNNN") + body
  end

  def cmap_4(codepoints)
    groups = contiguous(in_sort(codepoints))
    segs = groups + [[0xFFFF, 0xFFFF]]
    seg_count = segs.size
    end_codes = segs.map { |_, last| last }.pack("n*")
    start_codes = segs.map { |first, _| first }.pack("n*")
    # delta 1 keeps every mapped codepoint on a non-.notdef glyph
    deltas = segs.map { 1 }.pack("n*")
    range_offsets = segs.map { 0 }.pack("n*")
    body = end_codes + [0].pack("n") + start_codes + deltas + range_offsets
    length = 14 + body.bytesize
    [4, length, 0, seg_count * 2, 0, 0, 0].pack("nnnnnnn") + body
  end

  def contiguous(sorted)
    ranges = []
    sorted.each do |cp|
      if ranges.any? && cp == ranges.last[1] + 1
        ranges.last[1] = cp
      else
        ranges << [cp, cp]
      end
    end
    ranges
  end

  def in_sort(codepoints)
    codepoints.map(&:to_i).uniq.sort
  end

  def build_layout(features)
    body = features.map { |tag| tag.ljust(4)[0, 4].b + [0].pack("n") }.join
    [0x0001, 0x0000, 0, 10, 0].pack("nnnnn") + [features.size].pack("n") + body
  end

  def build_fvar(axes, instances)
    axis_count = axes.size
    instance_size = 4 + 4 * axis_count + 2
    header = [0x0001, 0x0000, 16, 2, axis_count, 20, instances.size, instance_size].pack("n8")
    axis_bytes = axes.map do |axis|
      tag = axis[:tag].ljust(4)[0, 4]
      [tag].pack("a4") +
        [fixed(axis[:min]), fixed(axis[:default]), fixed(axis[:max])].pack("l>3") +
        [0, axis[:name_id] || 0].pack("n2")
    end.join
    instance_bytes = instances.map do |instance|
      coords = instance[:coords] || axes.map { |a| a[:default] }
      [instance[:name_id] || 0, 0].pack("n2") +
        coords.map { |c| fixed(c) }.pack("l>*") +
        [instance[:ps_name_id] || 0].pack("n")
    end.join
    header + axis_bytes + instance_bytes
  end

  def fixed(value)
    (value.to_f * 65_536).round
  end
end
