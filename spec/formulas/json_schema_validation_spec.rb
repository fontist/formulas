# frozen_string_literal: true

require "rspec"
require "tmpdir"
require "fileutils"

RSpec.describe "JSON schema validation (v4/v5/v6)" do
  root = File.expand_path("../..", __dir__)
  script = File.join(root, ".github/scripts/validate_json_schema.py")
  fixtures = File.join(root, "spec/fixtures/formulas")
  schema_dir = File.join(root, "schema")

  def python_schema_available?
    system("python3", "-c", "import jsonschema, yaml",
           out: File::NULL, err: File::NULL)
  end

  before do
    skip "python3 with jsonschema/pyyaml is unavailable" unless python_schema_available?
  end

  it "accepts the v4, v5 and v6 fixtures through schema_version dispatch" do
    ok = system("python3", script, "--directory", fixtures,
                "--schema-dir", schema_dir,
                out: File::NULL, err: File::NULL)
    expect(ok).to be true
  end

  it "rejects a v6 formula that violates the v6 schema" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "bad.yml"), <<~YAML)
        ---
        schema_version: 6
        name: Bad
        resources:
          bad.zip:
            urls:
            - https://example.com/bad.zip
            sha256: #{"a" * 64}
        fonts:
        - name: Bad
          styles:
          - family_name: Bad
            type: Regular
            font: Bad.ttf
            color_formats:
            - colr_v2
      YAML
      ok = system("python3", script, "--directory", dir,
                  "--schema-dir", schema_dir,
                  out: File::NULL, err: File::NULL)
      expect(ok).to be false
    end
  end

  it "keeps the single-schema invocation backward compatible" do
    ok = system("python3", script, "--directory", fixtures,
                "--schema", File.join(schema_dir, "formula-v5.schema.json"),
                out: File::NULL, err: File::NULL)
    # v4/v6 fixtures are not v5; the v5 fixture alone is checked in a temp dir.
    expect(ok).to be false

    Dir.mktmpdir do |dir|
      FileUtils.cp(File.join(fixtures, "v5_legacy.yml"), dir)
      ok = system("python3", script, "--directory", dir,
                  "--schema", File.join(schema_dir, "formula-v5.schema.json"),
                  out: File::NULL, err: File::NULL)
      expect(ok).to be true
    end
  end
end
