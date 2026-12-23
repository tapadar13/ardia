#!/bin/bash
set -euo pipefail
if [ -z "${CI:-}" ]; then echo "this moves the Dock: only on a CI Mac"; exit 1; fi
sw_vers; mkdir -p target/f6-asks
clang++ -std=c++20 -fobjc-arc -O1 -w tools/f6-asks/small.mm -framework AppKit -framework QuartzCore -o target/f6-asks/small
target/f6-asks/small dock 2>&1 | tee target/f6-asks/small.txt
