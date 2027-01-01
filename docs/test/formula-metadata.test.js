import test from 'node:test';
import assert from 'node:assert/strict';

import {
  hasV6Metadata,
  pickV6Metadata,
  buildCatalogMetadata,
  renderMetadataSection,
} from '../formula-metadata.js';

const style = {
  family_name: 'Example',
  type: 'Regular',
  font: 'Example-Regular.ttf',
  formats: ['ttf'],
  variable_font: true,
  variable_axes: ['wght'],
  weight: 400,
  unicode: {
    total_codepoints: 95,
    ranges: ['U+0020-007E'],
    blocks: ['Basic Latin'],
    scripts: ['Latin'],
  },
  opentype_features: ['kern', 'liga'],
  color_formats: ['colr_v1', 'cpal'],
  axes: [{ tag: 'wght', name: 'Weight', min: 100, default: 400, max: 900 }],
  named_instances: [
    { name: 'Regular', postscript_name: 'Example-Regular', coordinates: { wght: 400 } },
  ],
  fs_type: 8,
  embedding: ['editable'],
};

test('hasV6Metadata detects v6 fields and ignores legacy styles', () => {
  assert.equal(hasV6Metadata(style), true);
  assert.equal(hasV6Metadata({ family_name: 'Legacy', type: 'Regular' }), false);
  assert.equal(hasV6Metadata({ fs_type: 0 }), true);
});

test('pickV6Metadata keeps schema field names and drops empty collections', () => {
  const picked = pickV6Metadata({
    ...style,
    opentype_features: [],
    embedding: [],
    color_formats: [],
    axes: [],
    named_instances: [],
  });
  assert.deepEqual(Object.keys(picked).sort(), ['fs_type', 'unicode']);
  assert.equal(picked.unicode.total_codepoints, 95);
});

test('buildCatalogMetadata indexes only formulas carrying v6 metadata', () => {
  const metadata = buildCatalogMetadata([
    {
      slug: 'example',
      name: 'Example',
      formulaName: 'example',
      styles: [style, { family_name: 'Legacy', type: 'Bold' }],
    },
    {
      slug: 'legacy',
      name: 'Legacy',
      formulaName: 'legacy',
      styles: [{ family_name: 'Legacy', type: 'Regular', formats: ['ttf'] }],
    },
  ]);
  assert.equal(metadata.metadata_schema, 'formula-v6');
  assert.deepEqual(Object.keys(metadata.formulas), ['example']);
  const entry = metadata.formulas.example;
  assert.equal(entry.formula_name, 'example');
  assert.equal(entry.styles.length, 1);
  assert.equal(entry.styles[0].unicode.total_codepoints, 95);
  assert.deepEqual(entry.styles[0].opentype_features, ['kern', 'liga']);
  assert.deepEqual(entry.styles[0].color_formats, ['colr_v1', 'cpal']);
  assert.equal(entry.styles[0].fs_type, 8);
  assert.equal(entry.styles[0].weight, 400);
});

test('renderMetadataSection renders a table and is empty without metadata', () => {
  const rendered = renderMetadataSection([style]);
  assert.match(rendered, /## Font Metadata/);
  assert.match(rendered, /\| Example \| Regular \| 95 codepoints \(1 ranges\)/);
  assert.match(rendered, /colr_v1, cpal/);
  assert.match(rendered, /fsType 8; editable/);
  assert.equal(renderMetadataSection([{ family_name: 'Legacy', type: 'Regular' }]), '');
});
