#!/usr/bin/env bash
# Placeholder (P2, backlog ios-pyrowave-shared).
#
# moonlight-ios's "Prepare PyroWave" build phase (BuildScripts/prepare-pyrowave.sh) will call
# this script instead of carrying its own pins and patches. Planned behaviour:
#   - take the codec tree from codec/src (or `codec/fetch.sh --out` for a scratch tree),
#   - build libpyrowave.a per SDK into $DERIVED_FILE_DIR (Vulkan via MoltenVK; native Metal
#     from P4 pyrowave-metal-backend),
#   - compile core/ (framing, LZ4 expander) into the app target or a static lib.
# The MoltenVK pin (version + sha256) stays in moonlight-ios: it is iOS-only.
echo "moonlight-pyrowave: build/xcode-run-script.sh is a placeholder (P2)" >&2
exit 1
