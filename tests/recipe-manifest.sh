#!/usr/bin/env bash
# Rebuild from tracked inputs without fetching releases or evaluating PKGBUILDs.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
repo=${1:-$root}
binary=${GSA_TEST_GSA_BIN:-gsa}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
python3 "$root/tools/recipe-catalog.py" --repo "$repo" --output "$work/catalog" \
    --bundle-base-url https://example.invalid/check --gsa "$binary"

python3 - "$repo/manifest.json" "$work/catalog/manifest.json" <<'PY'
import json
from pathlib import Path
import sys

actual, expected = (json.loads(Path(path).read_text()) for path in sys.argv[1:])
rows = {row["id"]: row for row in actual["recipes"]}
stale = set(rows)
for candidate in expected["recipes"]:
    name = candidate["id"]
    if name not in rows:
        stale.add(name)
        continue
    # Unchanged bundles can live under earlier release tags.
    bundle = candidate["bundle"]
    url = rows[name]["bundle"]["url"]
    if url.endswith("/" + bundle["sha256"] + ".tar.gz"):
        bundle["url"] = url
    if rows[name] == candidate:
        stale.remove(name)
if stale:
    sys.exit("manifest.json: regenerate stale recipe entries: " + ", ".join(sorted(stale)))
if actual != expected:
    sys.exit("manifest.json: catalog format, shared policy or recipe ordering differs")
PY
"$binary" --check-recipe-catalog "$repo/manifest.json"
