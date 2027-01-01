# frozen_string_literal: true

require "rspec"
require "tmpdir"
require_relative "../../process/formula_metadata"
require_relative "../support/sfnt_fixture"

RSpec.describe FormulaMetadata::FontMetadataExtractor do
  def with_font(bytes, name: "Fixture-Regular.ttf")
    Dir.mktmpdir do |dir|
      path = File.join(dir, name)
      File.binwrite(path, bytes)
      yield path
    end
  end

  let(:rich_font) do
    SfntFixture.build_font(
      codepoints: [0x41, 0x42, 0x43, 0x61, 0x62],
      fs_type: 8,
      gsub_features: %w[liga kern],
      gpos_features: %w[kern mark],
      colr_version: 1,
      cpal: true,
      svg: true,
      axes: [
        { tag: "wght", name_id: 1, min: 100, default: 400, max: 900 },
        { tag: "opsz", name_id: 2, min: 8, default: 14, max: 144 },
      ],
      instances: [
        { name_id: 3, ps_name_id: 4, coords: [400, 14] },
        { name_id: 5, ps_name_id: 7, coords: [700, 14] },
      ],
      names: {
        1 => "Weight", 2 => "Optical Size", 3 => "Regular",
        4 => "Fixture-Regular", 5 => "Bold", 7 => "Fixture-Bold"
      },
    )
  end

  it "extracts unicode, features, color, axes, named instances and fsType" do
    with_font(rich_font) do |path|
      metadata = described_class.extract(path)
      expect(metadata).to eq(
        "unicode" => {
          "total_codepoints" => 5,
          "ranges" => ["U+0041-0043", "U+0061-0062"],
        },
        "opentype_features" => %w[kern liga mark],
        "color_formats" => %w[colr_v1 cpal svg],
        "axes" => [
          { "tag" => "wght", "min" => 100, "default" => 400, "max" => 900,
            "name" => "Weight" },
          { "tag" => "opsz", "min" => 8, "default" => 14, "max" => 144,
            "name" => "Optical Size" },
        ],
        "named_instances" => [
          { "name" => "Regular", "coordinates" => { "wght" => 400, "opsz" => 14 },
            "postscript_name" => "Fixture-Regular" },
          { "name" => "Bold", "coordinates" => { "wght" => 700, "opsz" => 14 },
            "postscript_name" => "Fixture-Bold" },
        ],
        "fs_type" => 8,
        "embedding" => ["editable"],
      )
    end
  end

  it "reads cmap format 4 and coalesces contiguous codepoints" do
    font = SfntFixture.build_font(cmap_format: 4, codepoints: [0x41, 0x42, 0x61])
    with_font(font) do |path|
      unicode = described_class.extract(path)["unicode"]
      expect(unicode).to eq(
        "total_codepoints" => 3,
        "ranges" => ["U+0041-0042", "U+0061"],
      )
    end
  end

  it "reports every color capability tag" do
    font = SfntFixture.build_font(
      codepoints: [0x41], colr_version: 0, cpal: true, svg: true, cbdt: true, sbix: true
    )
    with_font(font) do |path|
      expect(described_class.extract(path)["color_formats"])
        .to eq(%w[colr_v0 cpal svg cbdt sbix])
    end
  end

  it "decodes fsType bits into embedding labels and omits empty embedding" do
    restricted = SfntFixture.build_font(codepoints: [0x41], fs_type: 0x0102)
    with_font(restricted) do |path|
      metadata = described_class.extract(path)
      expect(metadata["fs_type"]).to eq(0x0102)
      expect(metadata["embedding"]).to eq(%w[restricted-license no-subsetting])
    end

    installable = SfntFixture.build_font(codepoints: [0x41], fs_type: 0)
    with_font(installable) do |path|
      metadata = described_class.extract(path)
      expect(metadata["fs_type"]).to eq(0)
      expect(metadata).not_to have_key("embedding")
    end
  end

  it "extracts every face of a TTC collection with its PostScript name" do
    first = SfntFixture.build_font(
      postscript_name: "First-Regular", codepoints: [0x41],
      fs_type: 0, gsub_features: ["liga"]
    )
    second = SfntFixture.build_font(
      postscript_name: "Second-Bold", codepoints: [0x42, 0x43],
      fs_type: 8, gpos_features: ["kern"]
    )
    ttc = SfntFixture.build_ttc([first, second])
    with_font(ttc, name: "Fixture.ttc") do |path|
      faces = described_class.extract_all(path)
      expect(faces.map { |f| f["postscript_name"] }).to eq(%w[First-Regular Second-Bold])
      expect(faces[0]["font_index"]).to eq(0)
      expect(faces[0]["opentype_features"]).to eq(["liga"])
      expect(faces[1]["font_index"]).to eq(1)
      expect(faces[1]["unicode"]["ranges"]).to eq(["U+0042-0043"])
      expect(faces[1]["embedding"]).to eq(["editable"])
    end
  end

  it "raises a clear error on unsupported or malformed files" do
    with_font("not a font") do |path|
      expect { described_class.extract(path) }
        .to raise_error(described_class::Error, /not a TTF\/OTF\/TTC font file/)
    end

    with_font("wOF2" + ("\x00" * 40), name: "font.woff2") do |path|
      expect { described_class.extract(path) }
        .to raise_error(described_class::Error, /WOFF\/WOFF2 is not supported/)
    end
  end
end
