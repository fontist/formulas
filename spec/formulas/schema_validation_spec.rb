# frozen_string_literal: true

require "rspec"
require "tmpdir"
require "fileutils"
require "stringio"
require_relative "../../.github/scripts/validate_schema"

RSpec.describe "formula schema validation (v4/v5/v6)" do
  fixtures_dir = File.expand_path("../fixtures/formulas", __dir__)

  def validate_dir(directory)
    old_stdout = $stdout
    $stdout = StringIO.new
    validator = ValidateSchema.new(["--directory", directory])
    validator.run
    validator
  ensure
    $stdout = old_stdout
  end

  def with_formula(yaml)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "test_formula.yml"), yaml)
      yield dir
    end
  end

  let(:minimal_v6) do
    <<~YAML
      ---
      schema_version: 6
      name: Test Formula
      resources:
        test.zip:
          urls:
          - https://example.com/test.zip
          sha256: #{'a' * 64}
      fonts:
      - name: Test Formula
        styles:
        - family_name: Test Formula
          type: Regular
          font: Test.ttf
    YAML
  end

  def v6_with_style_fields(extra_yaml)
    indented = extra_yaml.lines.map { |line| line.strip.empty? ? line : "    #{line}" }.join
    minimal_v6.sub("    font: Test.ttf\n", "    font: Test.ttf\n#{indented}")
  end

  it "accepts the v4, v5 and v6 fixtures" do
    validator = validate_dir(fixtures_dir)
    expect(validator.errors).to be_empty
    expect(validator.warnings).to be_empty
  end

  it "accepts a v6 formula without optional metadata" do
    with_formula(minimal_v6) do |dir|
      expect(validate_dir(dir).errors).to be_empty
    end
  end

  it "requires unicode.total_codepoints to match the ranges coverage" do
    yaml = v6_with_style_fields(<<~YAML)
              unicode:
                total_codepoints: 10
                ranges:
                - U+0041-0043
    YAML
    with_formula(yaml) do |dir|
      errors = validate_dir(dir).errors.map { |e| e[:message] }
      expect(errors).to include(a_string_matching(/does not match ranges coverage 3/))
    end
  end

  it "rejects malformed and inverted unicode ranges" do
    yaml = v6_with_style_fields(<<~YAML)
              unicode:
                total_codepoints: 2
                ranges:
                - u+0041-0043
    YAML
    with_formula(yaml) do |dir|
      errors = validate_dir(dir).errors.map { |e| e[:message] }
      expect(errors).to include(a_string_matching(/invalid unicode range/))
    end

    inverted = v6_with_style_fields(<<~YAML)
              unicode:
                total_codepoints: 1
                ranges:
                - U+0043-0041
    YAML
    with_formula(inverted) do |dir|
      errors = validate_dir(dir).errors.map { |e| e[:message] }
      expect(errors).to include(a_string_matching(/first > last/))
    end
  end

  it "rejects unknown color formats and duplicate feature tags" do
    yaml = v6_with_style_fields(<<~YAML)
              opentype_features:
              - liga
              - liga
              color_formats:
              - colr_v2
    YAML
    with_formula(yaml) do |dir|
      errors = validate_dir(dir).errors.map { |e| e[:message] }
      expect(errors).to include(a_string_matching(/unknown values: colr_v2/))
      expect(errors).to include(a_string_matching(/duplicate tags/))
    end
  end

  it "rejects invalid axis bounds and mismatched variable_axes" do
    yaml = v6_with_style_fields(<<~YAML)
              variable_axes:
              - wght
              axes:
              - tag: wght
                min: 900
                default: 400
                max: 100
    YAML
    with_formula(yaml) do |dir|
      validator = validate_dir(dir)
      errors = validator.errors.map { |e| e[:message] }
      expect(errors).to include(a_string_matching(/min <= default <= max/))
    end

    mismatch = v6_with_style_fields(<<~YAML)
              variable_axes:
              - wght
              axes:
              - tag: opsz
                min: 8
                default: 14
                max: 144
    YAML
    with_formula(mismatch) do |dir|
      validator = validate_dir(dir)
      expect(validator.errors).to be_empty
      expect(validator.warnings.map { |w| w[:message] })
        .to include(a_string_matching(/does not match axes tags/))
    end
  end

  it "rejects named instance coordinates on an undeclared axis" do
    yaml = v6_with_style_fields(<<~YAML)
              axes:
              - tag: wght
                min: 100
                default: 400
                max: 900
              named_instances:
              - name: Bold
                coordinates:
                  wdth: 100
    YAML
    with_formula(yaml) do |dir|
      errors = validate_dir(dir).errors.map { |e| e[:message] }
      expect(errors).to include(a_string_matching(/not declared in axes/))
    end
  end

  it "validates fs_type and embedding labels" do
    yaml = v6_with_style_fields(<<~YAML)
              fs_type: 70000
              embedding:
              - installable
    YAML
    with_formula(yaml) do |dir|
      errors = validate_dir(dir).errors.map { |e| e[:message] }
      expect(errors).to include(a_string_matching(/fs_type must be an integer in 0..65535/))
      expect(errors).to include(a_string_matching(/unknown labels: installable/))
    end

    consistent = v6_with_style_fields(<<~YAML)
              fs_type: 8
              embedding:
              - preview-print
    YAML
    with_formula(consistent) do |dir|
      validator = validate_dir(dir)
      expect(validator.errors).to be_empty
      expect(validator.warnings.map { |w| w[:message] })
        .to include(a_string_matching(/does not match fs_type 8/))
    end
  end

  it "still validates v4 and v5 formulas without requiring v6 metadata" do
    expect(File.exist?(File.join(fixtures_dir, "v4_legacy.yml"))).to be true
    expect(File.exist?(File.join(fixtures_dir, "v5_legacy.yml"))).to be true
    validator = validate_dir(fixtures_dir)
    expect(validator.errors).to be_empty
  end
end
