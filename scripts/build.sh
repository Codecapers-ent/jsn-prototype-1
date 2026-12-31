#!/usr/bin/env bash
#
# The compile target's own command: builds jsn with `zig build` and any further options, and
# records the compile target's what-changed baseline when the plain debug build, with no
# options, passed, as what-changed's guide has each target's command do (docs/what-changed.md).
#
set -euo pipefail

# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"

repository_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$repository_root"
zig build "$@"
baseline_partial=""
if [ "$#" -gt 0 ]; then
  baseline_partial="it built with the options $*, not the plain debug build"
fi
record_baseline compile "" "$baseline_partial"
