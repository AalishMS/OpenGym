#!/usr/bin/env bash
# Runs the Coach eval with the options given. See run.dart.
set -euo pipefail
cd "$(dirname "$0")/../.."
COACH_EVAL_ARGS="$*" exec flutter test --no-pub -r expanded tool/coach_eval/run_test.dart
