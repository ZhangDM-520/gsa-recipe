#!/usr/bin/env bash
set -euo pipefail

binary=$(command -v "${GSA_TEST_GSA_BIN:-gsa}")
exec python3 "$(dirname "${BASH_SOURCE[0]}")/recipe-catalog.py" "$binary"
