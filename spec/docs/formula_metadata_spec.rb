# frozen_string_literal: true

require "rspec"

RSpec.describe "docs/formula-metadata.js" do
  root = File.expand_path("../..", __dir__)
  test_file = File.join(root, "docs/test/formula-metadata.test.js")

  before do
    skip "node is unavailable" unless system("node", "--version", out: File::NULL, err: File::NULL)
  end

  it "passes the node:test suite for the catalog metadata helpers" do
    ok = system("node", "--test", test_file, chdir: root, out: File::NULL, err: File::NULL)
    expect(ok).to be true
  end
end
