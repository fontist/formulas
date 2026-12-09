#!/usr/bin/env python3
# frozen_string_literal: true

# Validates Formulas/**.yml against schema/formula-v5.schema.json
# (JSON Schema draft 2020-12). The Ruby validate_schema.rb enforces the
# structural contract; this one enforces the machine-readable schema the
# language faces consume, and must accept the whole corpus.
#
# Usage:
#   python3 .github/scripts/validate_json_schema.py \
#     --directory Formulas --schema schema/formula-v5.schema.json \
#     [--json-output FILE]

import argparse
import collections
import glob
import json
import sys

try:
    import jsonschema
    import yaml
except ImportError as e:  # pragma: no cover
    print(f"missing dependency: {e}\n"
          "pip install jsonschema pyyaml", file=sys.stderr)
    sys.exit(2)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--directory", required=True)
    parser.add_argument("--schema", required=True)
    parser.add_argument("--json-output")
    args = parser.parse_args()

    with open(args.schema) as fh:
        schema = json.load(fh)
    validator = jsonschema.Draft202012Validator(schema)

    errors = collections.Counter()
    samples = {}
    checked = 0
    for path in sorted(glob.glob(f"{args.directory}/**/*.yml", recursive=True)):
        with open(path) as fh:
            data = yaml.safe_load(fh)
        if data is None:
            continue
        checked += 1
        for error in validator.iter_errors(data):
            key = (tuple(error.absolute_path)[:3], error.validator)
            errors[key] += 1
            samples.setdefault(key, (path, error.message[:160]))

    results = {
        "checked": checked,
        "errors": sum(errors.values()),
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
    print(f"schema errors: {results['errors']}")
    for detail in results["details"][:10]:
        print(f"  {detail['count']:5d}x {detail['path']} "
              f"({detail['validator']}): {detail['example']} — "
              f"{detail['message']}")
    return 1 if results["errors"] else 0


if __name__ == "__main__":
    sys.exit(main())
