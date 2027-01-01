---
title: Formula v6 Metadata
description: Per-style Unicode coverage, OpenType features, color capability, variation axes and OS/2 embedding metadata
---

# Formula v6 Metadata

Formula schema v6 is a backward-compatible extension of v5. Every v4 and v5
formula remains valid and installable; v6 adds optional, machine-readable
metadata about the font file behind each style. The authoritative field
reference is `schema/formula-v6.schema.json`.

```yaml
schema_version: 6
```

The v4, v5 and v6 schemas live side by side:

| Schema | id | Applies to |
|--------|----|------------|
| v4 (legacy) | `schema/formula-v4.schema.json` | formulas without `schema_version` |
| v5 | `schema/formula-v5.schema.json` | `schema_version: 5` |
| v6 | `schema/formula-v6.schema.json` | `schema_version: 6` |

Validation dispatches on `schema_version`:

```sh
ruby .github/scripts/validate_schema.rb --directory Formulas
python3 .github/scripts/validate_json_schema.py \
  --directory Formulas --schema-dir schema
```

## Per-style metadata fields

All v6 metadata fields are optional and live on each style (under `fonts` and
`font_collections`). Omit a field when the font has no data for it.

| Field | Type | Meaning |
|-------|------|---------|
| `unicode` | object | Unicode coverage from the font's `cmap`: `total_codepoints` (integer), `ranges` (array of CSS `unicode-range` strings, uppercase hex, sorted and coalesced, e.g. `U+0020-007E`), optional `blocks` (Unicode block names) and `scripts` (Unicode scripts). |
| `opentype_features` | array of strings | Sorted, unique 4-character OpenType feature tags from GSUB/GPOS (`kern`, `liga`, `calt`, ...). |
| `color_formats` | array of strings | Color-font capability tags: `colr_v0`, `colr_v1`, `cpal`, `svg`, `cbdt`, `sbix`. |
| `axes` | array of objects | Variable-font axes from `fvar`: `{ tag, name?, min, default, max }`. `min <= default <= max`; tags are unique. |
| `named_instances` | array of objects | Named instances from `fvar`: `{ name, postscript_name?, coordinates }` where `coordinates` maps axis tags to numbers declared in `axes`. |
| `fs_type` | integer | Raw OS/2 `fsType` bitfield (`0..65535`). |
| `embedding` | array of strings | Decoded `fsType` restriction labels: `restricted-license`, `preview-print`, `editable`, `no-subsetting`, `bitmap-only`. Empty or absent means installable embedding. |

`variable_font` and `variable_axes` (the v5 tag list) remain valid. When both
`variable_axes` and `axes` are present, their tags should agree; the validator
warns otherwise. `fs_type` and `embedding` should agree; the validator warns on
a mismatch.

### Example

```yaml
---
schema_version: 6
name: V6 Example
resources:
  v6_example.zip:
    urls: [https://example.com/v6_example.zip]
    sha256: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
fonts:
- name: V6 Example
  styles:
  - family_name: V6 Example
    type: Regular
    full_name: V6 Example Regular
    post_script_name: V6Example-Regular
    version: '1.000'
    font: V6Example-Regular.ttf
    formats: [ttf]
    weight: 400
    variable_font: true
    variable_axes: [wght, opsz]
    unicode:
      total_codepoints: 191
      ranges:
      - U+0020-007E
      - U+00A0-00FF
      blocks: [Basic Latin, Latin-1 Supplement]
      scripts: [Latin]
    opentype_features: [calt, kern, liga]
    color_formats: [colr_v1, cpal]
    axes:
    - tag: wght
      name: Weight
      min: 100
      default: 400
      max: 900
    - tag: opsz
      name: Optical Size
      min: 8
      default: 14
      max: 144
    named_instances:
    - name: Regular
      postscript_name: V6Example-Regular
      coordinates: { wght: 400, opsz: 14 }
    - name: Bold
      postscript_name: V6Example-Bold
      coordinates: { wght: 700, opsz: 14 }
    fs_type: 8
    embedding: [editable]
```

## Migrating a v5 formula to v6

v6 is opt-in. Existing v5 formulas keep validating and installing unchanged,
and consumers that have not been updated yet should continue reading v5
formulas. Migrate a formula when its font files are available and the
metadata is populated:

1. Extract the font's tables to produce the metadata. The repository ships a
   pure-Ruby extractor (`process/font_metadata_extractor.rb`) covering `cmap`,
   `GSUB`/`GPOS`, `COLR`/`CPAL`/`SVG `/`CBDT`/`sbix`, `fvar` and `OS/2`.
2. Backfill the formula from the extracted font files:

   ```sh
   ruby process/backfill_metadata.rb --font-dir /path/to/extracted/fonts \
     Formulas/google/example.yml
   ```

   The importer matches standalone font files by `font` / `source_font` and
   TTC/OTC faces by `post_script_name`, inserts the metadata block at the end
   of each style mapping (preserving comments and formatting), and sets
   `schema_version: 6`. Styles that already carry v6 metadata are skipped; the
   run is idempotent.
3. Validate:

   ```sh
   ruby .github/scripts/validate_schema.rb \
     --only Formulas/google/example.yml
   python3 .github/scripts/validate_json_schema.py \
     --directory Formulas --schema-dir schema
   ```

For bulk or upstream imports, importer emissions (fontist's `import` /
`create-formula`, fontist-rs, fontist-ts, fontist-py) should emit the same
field names and shapes; see the consumer notes below.

## Public catalog API

The docs generator (`docs/generate.js`) projects v6 metadata into the generated
public catalog. It writes `docs/public/formula-metadata.json` alongside
`formulas-data.json`:

```json
{
  "metadata_schema": "formula-v6",
  "formulas": {
    "google/inter": {
      "name": "Inter",
      "formula_name": "inter",
      "styles": [
        {
          "family_name": "Inter",
          "type": "Regular",
          "font": "Inter-Regular.ttf",
          "formats": ["ttf"],
          "variable_font": true,
          "variable_axes": ["wght"],
          "weight": 400,
          "unicode": {
            "total_codepoints": 2882,
            "ranges": ["U+0020-007E"]
          },
          "opentype_features": ["calt", "kern", "liga"],
          "color_formats": ["colr_v1", "cpal"],
          "axes": [
            { "tag": "wght", "name": "Weight", "min": 100, "default": 400, "max": 900 }
          ],
          "named_instances": [
            {
              "name": "Regular",
              "postscript_name": "Inter-Regular",
              "coordinates": { "wght": 400 }
            }
          ],
          "fs_type": 0
        }
      ]
    }
  }
}
```

Rules for consumers:

* Keys inside the metadata objects are exactly the schema names (snake_case);
  do not rename them. `slug` matches the keys in `formulas-data.json`.
* Only formulas that carry at least one v6 metadata field appear in
  `formulas` and only styles with metadata appear in `styles`.
* `unicode.ranges` uses CSS `unicode-range` syntax, ready for `@font-face
  unicode-range` generation; `axes` supplies the variable-font descriptors
  (`min`/`default`/`max`) and `named_instances` supplies coordinates for
  instance selection.
* `color_formats` and `embedding` are capability/restriction predicates;
  `fs_type` is kept alongside the decoded `embedding` labels.

## Consumer follow-up (outside this repository)

The schema and extractor are complete on the formulas side. These consumers
still need updates tracked in their own repositories:

* **fontist/fontist (Ruby)** — `Fontist::Formula` / `FontStyle` need attributes
  and mappings for `unicode`, `opentype_features`, `color_formats`, `axes`,
  `named_instances`, `fs_type` (and `embedding`), `v5?`/schema-version
  handling should treat v6 as v5-compatible for format selection, the
  importer (`FontMetadataExtractor` / formula builders) should emit the new
  fields, and the public manifest/catalog API should surface them.
* **fontist/fontist-rs**, **fontist/fontist-ts**, **fontist/fontist-py** —
  extend `Formula`/`Style` models with the same fields and expose them through
  `find`/manifest/catalog responses.
* **fontist/fontist-archive-private** + **fontist-archive-public** — the
  coverage aggregator currently hard-codes `variable_axes` and
  `opentype_features` to empty arrays; wire ucode's `variation`,
  `opentype_layout`, `color_capabilities` and `licensing` audit data into the
  per-face metadata so catalog data is populated from audits.
* **fontist/ucode** — its `EmbeddingType.decode` uses bit values 1/2/4/8 while
  the OpenType `fsType` (and fontist's `Fontist::Embedding`) uses 2/4/8; align
  before using ucode's decoded embedding for formula metadata.
