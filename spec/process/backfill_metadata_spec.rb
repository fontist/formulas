# frozen_string_literal: true

require "rspec"
require "tmpdir"
require "yaml"
require_relative "../../process/formula_metadata"
require_relative "../support/sfnt_fixture"

RSpec.describe FormulaMetadata::MetadataBackfill do
  def write_font(dir, name, bytes)
    path = File.join(dir, name)
    File.binwrite(path, bytes)
    path
  end

  let(:regular_font) do
    SfntFixture.build_font(
      postscript_name: "Fixture-Regular",
      codepoints: [0x41, 0x42, 0x43],
      fs_type: 4,
      gsub_features: ["liga"],
      axes: [{ tag: "wght", name_id: 1, min: 100, default: 400, max: 900 }],
      instances: [{ name_id: 3, ps_name_id: 4, coords: [400] }],
      names: { 1 => "Weight", 3 => "Regular", 4 => "Fixture-Regular" },
    )
  end

  let(:formula_yaml) do
    <<~YAML
      ---
      schema_version: 5
      name: Fixture
      resources:
        Fixture.zip:
          urls:
          - https://example.com/Fixture.zip
          sha256: #{'a' * 64}
      fonts:
      - name: Fixture
        styles:
        - family_name: Fixture
          type: Regular
          font: Fixture-Regular.ttf
          # comment must survive
          post_script_name: Fixture-Regular
    YAML
  end

  it "inserts v6 metadata, bumps schema_version and preserves comments" do
    Dir.mktmpdir do |dir|
      write_font(dir, "Fixture-Regular.ttf", regular_font)
      path = File.join(dir, "fixture.yml")
      File.write(path, formula_yaml)

      job = described_class.new(path, font_dir: dir)
      job.run
      expect(job.changed?).to be true
      expect(job.changes[:styles]).to eq(1)
      expect(job.unresolved).to be_empty

      text = job.text
      expect(text).to include("# comment must survive")
      expect(text).to match(/^schema_version: 6$/)
      parsed = YAML.safe_load(text)
      style = parsed["fonts"][0]["styles"][0]
      expect(style["unicode"]).to eq(
        "total_codepoints" => 3,
        "ranges" => ["U+0041-0043"],
      )
      expect(style["opentype_features"]).to eq(["liga"])
      expect(style["axes"]).to eq([
        { "tag" => "wght", "min" => 100, "default" => 400, "max" => 900,
          "name" => "Weight" },
      ])
      expect(style["named_instances"]).to eq([
        { "name" => "Regular", "coordinates" => { "wght" => 400 },
          "postscript_name" => "Fixture-Regular" },
      ])
      expect(style["fs_type"]).to eq(4)
      expect(style["embedding"]).to eq(["preview-print"])
    end
  end

  it "is idempotent once the style has metadata" do
    Dir.mktmpdir do |dir|
      write_font(dir, "Fixture-Regular.ttf", regular_font)
      path = File.join(dir, "fixture.yml")
      File.write(path, formula_yaml)

      first = described_class.new(path, font_dir: dir)
      first.run
      File.write(path, first.text)

      second = described_class.new(path, font_dir: dir)
      second.run
      expect(second.changed?).to be false
      expect(second.skipped).to include(a_string_matching(/already has v6 metadata/))
      expect(File.read(path)).to eq(first.text)
    end
  end

  it "matches TTC collection styles by post_script_name" do
    first = SfntFixture.build_font(
      postscript_name: "Collection-Regular", codepoints: [0x41], fs_type: 0
    )
    second = SfntFixture.build_font(
      postscript_name: "Collection-Bold", codepoints: [0x42, 0x43],
      fs_type: 8, gsub_features: ["kern"]
    )
    Dir.mktmpdir do |dir|
      write_font(dir, "Fixture.ttc", SfntFixture.build_ttc([first, second]))
      path = File.join(dir, "fixture.yml")
      File.write(path, <<~YAML)
        ---
        schema_version: 5
        name: Fixture
        resources:
          Fixture.zip:
            urls:
            - https://example.com/Fixture.zip
            sha256: #{'a' * 64}
        font_collections:
        - filename: Fixture.ttc
          fonts:
          - name: Collection
            styles:
            - family_name: Collection
              type: Bold
              post_script_name: Collection-Bold
      YAML

      job = described_class.new(path, font_dir: dir)
      job.run
      parsed = YAML.safe_load(job.text)
      style = parsed["font_collections"][0]["fonts"][0]["styles"][0]
      expect(style["unicode"]).to eq(
        "total_codepoints" => 2,
        "ranges" => ["U+0042-0043"],
      )
      expect(style["opentype_features"]).to eq(["kern"])
      expect(style["fs_type"]).to eq(8)
      expect(style["embedding"]).to eq(["editable"])
      expect(parsed["schema_version"]).to eq(6)
    end
  end

  it "reports styles whose font file is unavailable without changing the formula" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "fixture.yml")
      File.write(path, formula_yaml)
      job = described_class.new(path, font_dir: dir)
      job.run
      expect(job.changed?).to be false
      expect(job.unresolved).to include(a_string_matching(/no font metadata source found/))
      expect(job.text).to eq(formula_yaml)
    end
  end
end
