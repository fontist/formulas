# frozen_string_literal: true

# Autoload hub for the formula v6 metadata tooling. See docs/guide/formula-v6.md.
module FormulaMetadata
  autoload :FontMetadataExtractor, File.expand_path("font_metadata_extractor", __dir__)
  autoload :MetadataBackfill, File.expand_path("backfill_metadata", __dir__)
end
