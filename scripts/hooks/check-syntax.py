#!/usr/bin/env python3
"""Fails on JSON, TOML or YAML files that do not parse. Used by hk.pkl."""

import json
import sys
import tomllib

try:
    import yaml
except ImportError:
    sys.exit("check-syntax.py needs PyYAML to check YAML files: install python-yaml (or pip install pyyaml)")

failed = False
for path in sys.argv[1:]:
    try:
        with open(path, "rb") as file:
            if path.endswith(".json"):
                json.load(file)
            elif path.endswith(".toml"):
                tomllib.load(file)
            else:
                yaml.safe_load(file)
    except (ValueError, yaml.YAMLError) as error:
        failed = True
        print(f"{path}: {error}", file=sys.stderr)
sys.exit(1 if failed else 0)
