#!/bin/bash
# stoa-load, stoa-footprint, stoa-inspect, stoa_ask redaction and the Kitty
# kitten (tests/stoa_felix_test.py).
cd "$(dirname "$0")/.." || exit 1
exec python3 tests/stoa_felix_test.py
