// v6 per-style font metadata helpers for the catalog generator.
//
// The YAML formula schema (schema/formula-v6.schema.json) is the source of
// truth; these helpers only project the metadata fields into the generated
// public catalog (`public/formula-metadata.json`) and the formula detail
// pages. Field names stay verbatim (snake_case) so consumers read the same
// keys the schema and the fontist/fontisan tooling use.

export const V6_STYLE_FIELDS = [
  'unicode',
  'opentype_features',
  'color_formats',
  'axes',
  'named_instances',
  'fs_type',
  'embedding',
];

export function hasV6Metadata(style) {
  if (!style || typeof style !== 'object') return false;
  if (style.unicode && typeof style.unicode === 'object') return true;
  if (typeof style.fs_type === 'number') return true;
  return V6_STYLE_FIELDS.some((key) => Array.isArray(style[key]) && style[key].length > 0);
}

export function pickV6Metadata(style) {
  const out = {};
  if (!style || typeof style !== 'object') return out;
  if (style.unicode && typeof style.unicode === 'object') {
    out.unicode = style.unicode;
  }
  for (const key of ['opentype_features', 'color_formats', 'axes', 'named_instances', 'embedding']) {
    if (Array.isArray(style[key]) && style[key].length > 0) {
      out[key] = style[key];
    }
  }
  if (typeof style.fs_type === 'number') out.fs_type = style.fs_type;
  return out;
}

// Public catalog metadata index: only formulas carrying v6 metadata appear.
// `slug` matches formulas-data.json / the browse page paths.
export function buildCatalogMetadata(entries) {
  const formulas = {};
  for (const entry of entries) {
    const styles = (entry.styles || [])
      .filter((style) => hasV6Metadata(style))
      .map((style) => ({
        family_name: style.family_name,
        type: style.type,
        font: style.font,
        ...(style.formats && style.formats.length ? { formats: style.formats } : {}),
        ...(style.variable_font ? { variable_font: true } : {}),
        ...(style.variable_axes && style.variable_axes.length
          ? { variable_axes: style.variable_axes }
          : {}),
        ...(typeof style.weight === 'number' ? { weight: style.weight } : {}),
        ...pickV6Metadata(style),
      }));
    if (styles.length > 0) {
      formulas[entry.slug] = {
        name: entry.name,
        formula_name: entry.formulaName,
        styles,
      };
    }
  }
  return { metadata_schema: 'formula-v6', formulas };
}

export function renderMetadataSection(styles) {
  const rows = (styles || []).filter((style) => hasV6Metadata(style));
  if (rows.length === 0) return '';
  const lines = [
    '## Font Metadata',
    '',
    '| Family | Style | Unicode | Features | Color | Axes | Embedding |',
    '|--------|-------|---------|----------|-------|------|-----------|',
  ];
  for (const style of rows) {
    const unicode = style.unicode
      ? `${style.unicode.total_codepoints} codepoints (${(style.unicode.ranges || []).length} ranges)`
      : '-';
    const features = (style.opentype_features || []).join(', ') || '-';
    const color = (style.color_formats || []).join(', ') || '-';
    const axes = (style.axes || []).map((a) => `${a.tag} ${a.min}–${a.max}`).join(', ') || '-';
    const embedding = [
      typeof style.fs_type === 'number' ? `fsType ${style.fs_type}` : null,
      (style.embedding || []).join(', ') || null,
    ].filter(Boolean).join('; ') || 'installable';
    lines.push(
      `| ${style.family_name || ''} | ${style.type || ''} | ${unicode} | ` +
      `${features} | ${color} | ${axes} | ${embedding} |`,
    );
  }
  lines.push('');
  return lines.join('\n');
}
