#!/usr/bin/env bash
set -uo pipefail
bash mark-tests.sh || exit 1
bash carry-final.sh
