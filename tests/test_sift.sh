#!/bin/bash
# stoa-sift moves files on its own: its promises, as tests.
cd "$(dirname "$0")/.." || exit 1
exec python3 tests/stoa_sift_test.py
