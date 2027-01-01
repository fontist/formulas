---
title: Formula Structure
description: Understanding the YAML structure of Fontist formulas
---

# Formula Structure

A Fontist formula is a YAML file that describes how to download, extract, and install a font package. Understanding the structure helps you choose the right formula and troubleshoot issues.

## Basic Structure

```yaml
---
name: "Font Name"
description: "Brief description of the font"
homepage: "https://example.com/font"
license_url: "https://example.com/license"

resources:
  font-archive.zip:
    urls:
      - https://example.com/download/font.zip
    sha256: "abc123..."
    file_size: 123456

fonts:
  - name: "Font Family"
    styles:
      - family_name: "Font Family"
        type: "Regular"
        full_name: "Font Family Regular"
        post_script_name: "FontFamily-Regular"
        version: "1.0"
        font: "Font-Regular.ttf"
        copyright: "Copyright holder"
```

## Key Fields

### Metadata Fields

| Field | Required | Description |
|-------|----------|-------------|
| `name` | Yes | Display name of the font package |
| `description` | No | Brief description |
| `homepage` | No | URL to font homepage |
| `license_url` | No | URL to license information |
| `copyright` | No | Copyright notice |
| `license` | No | License identifier |

### Resources Section

The `resources` section defines where to download font files:

```yaml
resources:
  filename.zip:
    urls:           # List of download URLs (mirrors)
      - https://url1/font.zip
      - https://url2/font.zip
    sha256: "..."    # SHA256 checksum for verification
    file_size: 12345 # File size in bytes
```

### Fonts Section

The `fonts` section lists all font families and their styles:

```yaml
fonts:
  - name: "Family Name"
    styles:
      - family_name: "Family Name"
        type: "Regular"           # Style: Regular, Bold, Italic, etc.
        full_name: "Family Name Regular"
        post_script_name: "FamilyName-Regular"
        version: "1.0"
        font: "filename.ttf"      # Install name of the font file
        copyright: "..."
```

Google formulas add format metadata to each style. The `font` field holds
the install name, the `source_font` field holds the basename of the URL the
file is downloaded from, the `source_resource` field names the resource that
holds the file, and the `variable_font` and `variable_axes` fields describe
the variable files. See [Static and Variable Fonts](/guide/static-and-variable-fonts)
for the full treatment.

```yaml
fonts:
  - name: Work Sans Black
    styles:
      - family_name: Work Sans Black
        type: Regular
        font: WorkSans-Black.ttf
        source_font: QGY_z_wNahGAdqQ43RhVcIgYT2Xz5u32K-DQNigDp6_cOyA.ttf
        formats: [ttf, woff2]
        variable_font: false
        source_resource: ttf_static
```

### Formula v6 metadata

Schema version 6 adds optional per-style metadata about the font file:
Unicode coverage and ranges (`unicode`), OpenType features
(`opentype_features`), color-font capability (`color_formats`), variation
axes (`axes`) and named instances (`named_instances`), the raw OS/2
`fs_type`, and decoded embedding restrictions (`embedding`). v4 and v5
formulas remain valid; v6 is opt-in. See
[Formula v6 Metadata](/guide/formula-v6) for the field reference, example
and migration workflow.

```yaml
schema_version: 6
fonts:
  - name: Family
    styles:
      - family_name: Family
        type: Regular
        font: Family-Regular.ttf
        unicode:
          total_codepoints: 191
          ranges: [U+0020-007E, U+00A0-00FF]
        opentype_features: [kern, liga]
        color_formats: [colr_v1, cpal]
        axes:
          - tag: wght
            name: Weight
            min: 100
            default: 400
            max: 900
        named_instances:
          - name: Regular
            coordinates: { wght: 400 }
        fs_type: 0
```

### Font Collections (TTC)

For TrueType Collection files containing multiple fonts:

```yaml
font_collections:
  - filename: "fonts.ttc"
    fonts:
      - name: "Font One"
        styles:
          - family_name: "Font One"
            type: "Regular"
            font: "FontOne-Regular"
      - name: "Font Two"
        styles:
          - family_name: "Font Two"
            type: "Regular"
            font: "FontTwo-Regular"
```

## License Information

### Open License

For fonts with open source licenses:

```yaml
open_license: |
  Full license text here...
  SIL Open Font License 1.1
  ...
```

### Requires License Agreement

For fonts that require accepting a EULA:

```yaml
requires_license_agreement: |
  END-USER LICENSE AGREEMENT
  By using this software...
```

## Platform-Specific Formulas

Some formulas are platform-specific:

```yaml
# macOS system fonts
platforms:
  - macos

# Windows system fonts
platforms:
  - windows
```

## Extract Options

For archives that need special extraction:

```yaml
extract:
  format: cab        # For CAB files (Windows)
  format: zip        # For ZIP files
  format: gzip       # For GZIP files
```

## Categories

Optional structured classification used by the docs site's browse filters and the formula detail page badges. All fields are optional — omit the ones you don't know.

```yaml
categories:
  style: sans-serif          # Primary style classification
  script: [latin, cjk]       # Supported scripts (string or array)
  variable: false            # Whether the font is a variable font
  use_case: body             # Intended primary use case
```

### Controlled Vocabulary

| Field | Type | Allowed Values |
|-------|------|----------------|
| `style` | string | `serif`, `sans-serif`, `monospace`, `display`, `script`, `handwriting`, `decorative` |
| `script` | string or array | `latin`, `cjk`, `arabic`, `cyrillic`, `hebrew`, `devanagari`, `thai`, `other` |
| `variable` | boolean | `true`, `false` (inferred from `resources.format` if omitted) |
| `use_case` | string | `body`, `heading`, `code`, `ui`, `decorative`, `caption` |

Values outside this vocabulary emit a warning (not error) during schema validation, so the vocabulary can evolve as new fonts are added.

## Example: Complete Formula

```yaml
---
name: "Open Sans"
description: "Open Sans is a humanist sans-serif typeface"
homepage: "https://fonts.google.com/specimen/Open+Sans"
license_url: "https://scripts.sil.org/OFL"

resources:
  open_sans.zip:
    urls:
      - https://github.com/googlefonts/OpenSans/archive/refs/tags/v1.0.zip
    sha256: "abc123def456..."
    file_size: 1234567

fonts:
  - name: "Open Sans"
    styles:
      - family_name: "Open Sans"
        type: "Regular"
        full_name: "Open Sans Regular"
        post_script_name: "OpenSans-Regular"
        version: "1.0"
        font: "OpenSans-Regular.ttf"
        copyright: "Google LLC"
  - name: "Open Sans"
    styles:
      - family_name: "Open Sans"
        type: "Bold"
        full_name: "Open Sans Bold"
        post_script_name: "OpenSans-Bold"
        version: "1.0"
        font: "OpenSans-Bold.ttf"
        copyright: "Google LLC"

open_license: |
  Copyright 2020 The Open Sans Project Authors

  This Font Software is licensed under the SIL Open Font License, Version 1.1.
  ...
```

## See Also

- [What is a Formula?](/guide/what-is-formula)
- [Choosing a Formula](/guide/choosing-formula)
- [Create a Formula](/guide/create-formula)
