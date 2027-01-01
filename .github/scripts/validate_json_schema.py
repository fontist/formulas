#!/usr/bin/env python3
# frozen_string_literal: true

# Validates Formulas/**.yml against the formula JSON Schemas (draft 2020-12):
#   schema/formula-v4.schema.json  (legacy v4, no schema_version)
#   schema/formula-v5.schema.json
#   schema/formula-v6.schema.json  (v6 metadata)
#
# The Ruby validate_schema.rb enforces the structural contract; this one
# enforces the machine-readable schema the language faces consume, and must
# accept the whole corpus.
#
# Usage:
#   python3 .github/scripts/validate_json_schema.py \
#     --directory Formulas --schema-dir schema [--json-output FILE]
#
#   python3 .github/scripts/validate_json_schema.py \
#     --directory Formulas --schema schema/formula-v5.schema.json
#
# With --schema-dir the schema is chosen per formula from schema_version
# (absent or 4 -> v4, 5 -> v5, 6 -> v6), so mixed v4/v5/v6 trees validate.
# --schema keeps the old single-schema behaviour.

import argparse
import collections
import glob
import json
import os
import sys

try:
    import jsonschema
    import yaml
except ImportError as e:  # pragma: no cover
    print(f"missing dependency: {e}\n"
          "pip install jsonschema pyyaml", file=sys.stderr)
    sys.exit(2)

# libyaml (CSafeLoader) is orders of magnitude faster on the 4k-file corpus
# and is a safe loader; fall back to the pure-Python SafeLoader when absent.
YAML_LOADER = getattr(yaml, "CSafeLoader", yaml.SafeLoader)


def load_validator(path):
    with open(path) as fh:
        schema = json.load(fh)
    return jsonschema.Draft202012Validator(schema)


def schema_for_version(schema_dir, version):
    path = os.path.join(schema_dir, f"formula-v{version}.schema.json")
    return path if os.path.isfile(path) else None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--directory", required=True)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--schema", help="Single JSON Schema used for every formula")
    group.add_argument("--schema-dir",
                       help="Directory of formula-v{N}.schema.json, selected by schema_version")
    parser.add_argument("--json-output")
    args = parser.parse_args()

    validators = {}
    if args.schema:
        validators[None] = load_validator(args.schema)

    errors = collections.Counter()
    samples = {}
    checked = 0
    versions_checked = collections.Counter()

    for path in sorted(glob.glob(f"{args.directory}/**/*.yml", recursive=True)):
        with open(path) as fh:
            data = yaml.load(fh, Loader=YAML_LOADER)
        if data is None:
            continue
        checked += 1

        if args.schema:
            version_key = None
            version = None
        else:
            raw_version = data.get("schema_version", 4) if isinstance(data, dict) else 4
            version = raw_version if isinstance(raw_version, int) else None
            if version is None:
                key = (("schema_version",), "type")
                errors[key] += 1
                samples.setdefault(key, (path, f"schema_version must be an integer, got {raw_version!r}"))
                continue
            schema_path = schema_for_version(args.schema_dir, version)
            if not schema_path:
                key = (("schema_version",), "schema")
                errors[key] += 1
                samples.setdefault(key, (path, f"no schema for schema_version {version}"))
                continue
            version_key = version
            if version_key not in validators:
                validators[version_key] = load_validator(schema_path)
            versions_checked[version] += 1

        validator = validators[version_key]
        for error in validator.iter_errors(data):
            key = (tuple(error.absolute_path)[:3], error.validator)
            errors[key] += 1
            samples.setdefault(key, (path, error.message[:160]))

    results = {
        "checked": checked,
        "errors": sum(errors.values()),
        "schemas": {str(k): v for k, v in sorted(versions_checked.items())},
        "details": [
            {"count": count,
             "path": list(key[0]),
             "validator": key[1],
             "example": samples[key][0],
             "message": samples[key][1]}
            for key, count in errors.most_common()
        ],
    }
    if args.json_output:
        with open(args.json_output, "w") as fh:
            json.dump(results, fh, indent=2)

    print(f"formulas checked: {checked}")
    if versions_checked:
        print("by schema version: " +
              ", ".join(f"v{k}: {v}" for k, v in sorted(versions_checked.items())))
    print(f"schema errors: {results['errors']}")
    for detail in results["details"][:10]:
        print(f"  {detail['count']:5d}x {detail['path']} "
              f"({detail['validator']}): {detail['example']} — "
              f"{detail['message']}")
    return 1 if results["errors"] else 0


if __name__ == "__main__":
    sys.exit(main())
