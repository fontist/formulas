# frozen_string_literal: true

# Extracts the v6 formula style metadata directly from a font file's OpenType
# tables. Pure Ruby (no gem dependencies) so the formula tooling can run it on
# any extracted TTF/OTF/TTC/OTC without pulling in the fontist/fontisan stack.
#
# The returned hash uses the schema/formula-v6.schema.json style field names:
#   unicode            { total_codepoints, ranges } from cmap
#   opentype_features  GSUB/GPOS feature tags (sorted, unique)
#   color_formats      COLR/CPAL/SVG/CBDT/sbix capability tags
#   axes               fvar variation axes (tag, name, min, default, max)
#   named_instances    fvar named instances (name, postscript_name?,
#                      coordinates { tag => value })
#   fs_type            raw OS/2 fsType bitfield
#   embedding          decoded fsType restriction labels (only when non-empty)
#
# Only keys with data are emitted; a style without a table omits its key.
module FormulaMetadata
  class FontMetadataExtractor
    class Error < StandardError; end

    EMBEDDING_BITS = {
      0x0002 => "restricted-license",
      0x0004 => "preview-print",
      0x0008 => "editable",
      0x0100 => "no-subsetting",
      0x0200 => "bitmap-only",
    }.freeze

    FEATURE_TAG_PATTERN = /\A[A-Za-z0-9]{4}\z/.freeze
    SFNT_SIGNATURES = ["\x00\x01\x00\x00".b, "OTTO".b, "true".b].freeze

    def self.extract(path, font_index: 0)
      new(path, font_index: font_index).extract
    end

    # Returns one metadata hash per face in the file (for TTC/OTC this is one
    # entry per collection member). Each hash additionally carries the face's
    # "postscript_name" for matching collection styles.
    def self.extract_all(path)
      new(path, font_index: 0).extract_all
    end

    def initialize(path, font_index: 0)
      @path = path
      @font_index = font_index
      @data = File.binread(path)
    rescue Errno::ENOENT, Errno::EACCES => e
      raise Error, e.message
    end

    def extract
      FaceReader.new(@data, face_offsets.fetch(@font_index)).metadata
    rescue Error
      raise
    rescue StandardError => e
      raise Error, "#{@path}: #{e.message}"
    end

    def extract_all
      face_offsets.each_with_index.map do |offset, index|
        reader = FaceReader.new(@data, offset)
        reader.metadata.merge("postscript_name" => reader.postscript_name,
                              "font_index" => index)
      end
    end

    private

    def face_offsets
      @face_offsets ||= begin
        data = @data
        if data.byteslice(0, 4) == "ttcf"
          num_fonts = data.byteslice(8, 4)&.unpack1("N")
          raise Error, "#{@path}: truncated TTC header" unless num_fonts && data.bytesize >= 12 + 4 * num_fonts

          data.byteslice(12, 4 * num_fonts).unpack("N*")
        elsif data.byteslice(0, 4) == "wOFF" || data.byteslice(0, 4) == "wOF2"
          raise Error, "#{@path}: WOFF/WOFF2 is not supported; extract the TTF/OTF first"
        elsif SFNT_SIGNATURES.include?(data.byteslice(0, 4))
          [0]
        else
          raise Error, "#{@path}: not a TTF/OTF/TTC font file"
        end
      end
    end

    # Reads the OpenType tables of one face.
    class FaceReader
      attr_reader :postscript_name

      def initialize(data, offset)
        @data = data
        @offset = offset
        @tables = parse_table_directory
        @postscript_name = names[6]
      end

      def metadata
        result = {}
        unicode = unicode_metadata
        result["unicode"] = unicode if unicode
        features = opentype_feature_tags
        result["opentype_features"] = features unless features.empty?
        color = color_formats
        result["color_formats"] = color unless color.empty?
        axes, instances = variation_metadata
        result["axes"] = axes unless axes.empty?
        result["named_instances"] = instances unless instances.empty?
        os2 = os2_metadata
        if os2
          result["fs_type"] = os2["fs_type"]
          result["embedding"] = os2["embedding"] unless os2["embedding"].empty?
        end
        result
      end

      def names
        @names ||= parse_names
      end

      private

      def parse_table_directory
        raise Error, "truncated table directory" if @offset + 12 > @data.bytesize

        num_tables = uint16(@offset + 4)
        tables = {}
        num_tables.times do |i|
          rec = @offset + 12 + i * 16
          raise Error, "truncated table record" if rec + 16 > @data.bytesize

          tag = @data.byteslice(rec, 4).force_encoding(Encoding::UTF_8)
          table_offset = uint32(rec + 8)
          length = uint32(rec + 12)
          next if table_offset + length > @data.bytesize

          tables[tag] = [table_offset, length]
        end
        tables
      end

      def table?(tag)
        @tables.key?(tag)
      end

      def table_bytes(tag)
        entry = @tables[tag]
        return nil unless entry

        @data.byteslice(entry[0], entry[1])
      end

      def uint16(offset)
        raise Error, "read past end of font" if offset + 2 > @data.bytesize

        @data.byteslice(offset, 2).unpack1("n")
      end

      def uint32(offset)
        raise Error, "read past end of font" if offset + 4 > @data.bytesize

        @data.byteslice(offset, 4).unpack1("N")
      end

      # ---- name ----

      def parse_names
        data = table_bytes("name")
        return {} unless data && data.bytesize >= 6

        format = data.byteslice(0, 2).unpack1("n")
        count = data.byteslice(2, 2).unpack1("n")
        string_offset = data.byteslice(4, 2).unpack1("n")
        return {} if format > 1

        best = {}
        count.times do |i|
          rec_pos = 6 + i * 12
          break if rec_pos + 12 > data.bytesize

          platform, encoding, language, name_id, length, offset = data.byteslice(rec_pos, 12).unpack("n6")
          str_pos = string_offset + offset
          next if str_pos + length > data.bytesize

          text = decode_name(data.byteslice(str_pos, length), platform)
          next if text.nil? || text.empty?

          priority = name_priority(platform, encoding, language)
          current = best[name_id]
          best[name_id] = [priority, text] if current.nil? || priority < current[0]
        end
        best.transform_values(&:last)
      end

      def name_priority(platform, encoding, language)
        if platform == 3 && language == 0x0409
          0
        elsif platform == 3 && language.zero?
          1
        elsif platform.zero?
          2
        elsif platform == 1 && language.zero?
          3
        else
          10 + platform
        end
      end

      def decode_name(raw, platform)
        case platform
        when 3, 0
          raw.dup.force_encoding(Encoding::UTF_16BE).encode(Encoding::UTF_8).delete("\u0000")
        when 1
          raw.dup.force_encoding(Encoding.find("macRoman")).encode(Encoding::UTF_8)
        else
          raw.dup.force_encoding(Encoding::ISO_8859_1).encode(Encoding::UTF_8)
        end
      rescue StandardError
        nil
      end

      # ---- unicode (cmap) ----

      def unicode_metadata
        codepoints = cmap_codepoints
        return nil if codepoints.empty?

        ranges = coalesce_ranges(codepoints)
        {
          "total_codepoints" => codepoints.size,
          "ranges" => ranges.map { |first, last| format_unicode_range(first, last) },
        }
      end

      def format_unicode_range(first, last)
        if first == last
          format("U+%04X", first)
        else
          format("U+%04X-%04X", first, last)
        end
      end

      def coalesce_ranges(codepoints)
        ranges = []
        codepoints.sort.each do |cp|
          if ranges.any? && cp == ranges.last[1] + 1
            ranges.last[1] = cp
          elsif ranges.any? && cp <= ranges.last[1]
            next
          else
            ranges << [cp, cp]
          end
        end
        ranges
      end

      def cmap_codepoints
        data = table_bytes("cmap")
        return [] unless data && data.bytesize >= 4

        count = data.byteslice(2, 2).unpack1("n")
        best = nil
        count.times do |i|
          rec = 4 + i * 8
          break if rec + 8 > data.bytesize

          platform, encoding, offset = data.byteslice(rec, 8).unpack("n2N")
          next if offset + 2 > data.bytesize

          format = data.byteslice(offset, 2).unpack1("n")
          score = cmap_score(platform, encoding, format)
          best = [score, offset, format] if score && (best.nil? || score > best[0])
        end
        return [] unless best

        parse_cmap_subtable(data, best[1], best[2])
      end

      def cmap_score(platform, encoding, format)
        format_rank = { 12 => 400, 4 => 300, 6 => 200, 0 => 100 }[format]
        return nil unless format_rank

        unicode = platform.zero? || (platform == 3 && [1, 10].include?(encoding))
        symbolic = platform == 3 && encoding.zero?
        return nil unless unicode || symbolic

        format_rank + (unicode ? 50 : 0) + (platform == 3 && encoding == 10 ? 5 : 0)
      end

      def parse_cmap_subtable(data, offset, format)
        case format
        when 12 then parse_cmap_12(data, offset)
        when 4 then parse_cmap_4(data, offset)
        when 6 then parse_cmap_6(data, offset)
        when 0 then parse_cmap_0(data, offset)
        else []
        end
      end

      def parse_cmap_12(data, offset)
        return [] if offset + 16 > data.bytesize

        num_groups = data.byteslice(offset + 12, 4).unpack1("N")
        codepoints = []
        num_groups.times do |i|
          pos = offset + 16 + i * 12
          break if pos + 12 > data.bytesize

          start_cp, end_cp, start_glyph = data.byteslice(pos, 12).unpack("N3")
          start_cp = [start_cp, 0x10FFFF].min
          end_cp = [end_cp, 0x10FFFF].min
          next if end_cp < start_cp

          # If the group starts at glyph 0 the first codepoint is .notdef.
          cp = start_glyph.zero? ? start_cp + 1 : start_cp
          (cp..end_cp).each { |c| codepoints << c }
        end
        codepoints.uniq
      end

      def parse_cmap_4(data, offset)
        return [] if offset + 14 > data.bytesize

        seg_count_x2 = data.byteslice(offset + 6, 2).unpack1("n")
        seg_count = seg_count_x2 / 2
        return [] if seg_count.zero?

        end_codes = offset + 14
        start_codes = end_codes + 2 * seg_count + 2
        id_deltas = start_codes + 2 * seg_count
        id_range_offsets = id_deltas + 2 * seg_count
        glyph_array = id_range_offsets + 2 * seg_count
        return [] if glyph_array > data.bytesize

        codepoints = []
        seg_count.times do |i|
          end_code = data.byteslice(end_codes + 2 * i, 2).unpack1("n")
          start_code = data.byteslice(start_codes + 2 * i, 2).unpack1("n")
          delta = data.byteslice(id_deltas + 2 * i, 2).unpack1("s>")
          range_offset = data.byteslice(id_range_offsets + 2 * i, 2).unpack1("n")
          next if start_code == 0xFFFF || start_code > end_code

          (start_code..end_code).each do |cp|
            gid = if range_offset.zero?
                    (cp + delta) & 0xFFFF
                  else
                    glyph_pos = id_range_offsets + 2 * i + range_offset + 2 * (cp - start_code)
                    if glyph_pos + 2 <= data.bytesize
                      raw = data.byteslice(glyph_pos, 2).unpack1("n")
                      raw.zero? ? 0 : (raw + delta) & 0xFFFF
                    else
                      0
                    end
                  end
            codepoints << cp unless gid.zero?
          end
        end
        codepoints.uniq
      end

      def parse_cmap_6(data, offset)
        return [] if offset + 10 > data.bytesize

        first_code = data.byteslice(offset + 6, 2).unpack1("n")
        entry_count = data.byteslice(offset + 8, 2).unpack1("n")
        codepoints = []
        entry_count.times do |i|
          pos = offset + 10 + 2 * i
          break if pos + 2 > data.bytesize

          codepoints << (first_code + i) unless data.byteslice(pos, 2).unpack1("n").zero?
        end
        codepoints
      end

      def parse_cmap_0(data, offset)
        return [] if offset + 262 > data.bytesize

        glyphs = data.byteslice(offset + 6, 256).unpack("C*")
        glyphs.each_with_index.filter_map { |gid, cp| cp unless gid.zero? }
      end

      # ---- OpenType layout features ----

      def opentype_feature_tags
        (%w[GSUB GPOS].flat_map { |tag| layout_feature_tags(tag) }).uniq.sort
      end

      def layout_feature_tags(tag)
        data = table_bytes(tag)
        return [] unless data && data.bytesize >= 10

        feature_list_offset = data.byteslice(6, 2).unpack1("n")
        return [] if feature_list_offset.zero? || feature_list_offset + 2 > data.bytesize

        count = data.byteslice(feature_list_offset, 2).unpack1("n")
        tags = []
        count.times do |i|
          pos = feature_list_offset + 2 + i * 6
          break if pos + 6 > data.bytesize

          raw = data.byteslice(pos, 4).force_encoding(Encoding::UTF_8)
          tags << raw if FEATURE_TAG_PATTERN.match?(raw)
        end
        tags
      end

      # ---- color capability ----

      def color_formats
        formats = []
        if table?("COLR")
          version = table_bytes("COLR")&.byteslice(0, 2)&.unpack1("n")
          formats << (version == 1 ? "colr_v1" : "colr_v0")
        end
        formats << "cpal" if table?("CPAL")
        formats << "svg" if table?("SVG ")
        formats << "cbdt" if table?("CBDT") || table?("CBLC")
        formats << "sbix" if table?("sbix")
        formats
      end

      # ---- fvar (axes + named instances) ----

      def variation_metadata
        data = table_bytes("fvar")
        return [[], []] unless data && data.bytesize >= 16

        _major, _minor, axes_offset, _reserved, axis_count, axis_size,
          instance_count, instance_size = data.byteslice(0, 16).unpack("n8")
        return [[], []] if axis_count.zero? || axis_size < 20

        axes = []
        axis_tags = []
        axis_count.times do |i|
          pos = axes_offset + i * axis_size
          break if pos + 20 > data.bytesize

          tag = data.byteslice(pos, 4).force_encoding(Encoding::UTF_8)
          min_raw, default_raw, max_raw = data.byteslice(pos + 4, 12).unpack("l>3")
          _flags, name_id = data.byteslice(pos + 16, 4).unpack("n2")
          axis = {
            "tag" => tag,
            "min" => fixed_to_number(min_raw),
            "default" => fixed_to_number(default_raw),
            "max" => fixed_to_number(max_raw),
          }
          name = names[name_id]
          axis["name"] = name if name && !name.empty?
          axes << axis
          axis_tags << tag
        end
        return [axes, []] if axes.empty?

        instances = []
        instances_offset = axes_offset + axis_count * axis_size
        instance_count.times do |i|
          pos = instances_offset + i * instance_size
          needed = 4 + axis_count * 4
          break if pos + needed > data.bytesize

          name_id, _flags = data.byteslice(pos, 4).unpack("n2")
          coords = data.byteslice(pos + 4, axis_count * 4).unpack("l>*")
          ps_name = nil
          if instance_size >= needed + 2 && pos + needed + 2 <= data.bytesize
            ps_id = data.byteslice(pos + needed, 2).unpack1("n")
            ps_name = names[ps_id] if ps_id.positive? && ps_id != 0xFFFF
          end
          name = names[name_id]
          name = ps_name if name.nil? || name.empty?
          next if name.nil? || name.empty?

          instance = {
            "name" => name,
            "coordinates" => axis_tags.zip(coords.map { |c| fixed_to_number(c) }).to_h,
          }
          instance["postscript_name"] = ps_name if ps_name && !ps_name.empty?
          instances << instance
        end

        [axes, instances]
      end

      def fixed_to_number(raw)
        value = raw / 65536.0
        value == value.to_i ? value.to_i : value.round(6)
      end

      # ---- OS/2 fsType ----

      def os2_metadata
        data = table_bytes("OS/2")
        return nil unless data && data.bytesize >= 10

        fs_type = data.byteslice(8, 2).unpack1("n")
        embedding = EMBEDDING_BITS.select { |mask, _| (fs_type & mask) != 0 }.values
        { "fs_type" => fs_type, "embedding" => embedding }
      end
    end

    private_constant :FaceReader
  end
end
