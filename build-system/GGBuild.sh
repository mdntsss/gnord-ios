#!/bin/bash
# Build Ghostgram/GNord with bazel's progress visible.
#
#   build-system/GGBuild.sh [extra Make.py args...]      e.g. --continueOnError
#   GG_CONFIGURATION=debug_arm64 build-system/GGBuild.sh

set -uo pipefail
cd "$(dirname "$0")/.."

CONFIG="build-system/ghostgram-configuration.json"
[ -f "$CONFIG" ] || { echo "ERROR: $CONFIG is missing — copy ghostgram-configuration.example.json and fill in the keys." >&2; exit 1; }

CODESIGN="${GG_CODESIGN:-build-system/ghostgram-codesigning}"
[ -d "$CODESIGN/profiles" ] || CODESIGN="build-system/fake-codesigning"

# По умолчанию оставляем debug_sim_arm64 для совместимости со старым поведением,
# а для iPhone переопределяем через переменную окружения GG_CONFIGURATION (например debug_arm64 / release_arm64).
CONFIGURATION="${GG_CONFIGURATION:-debug_sim_arm64}"

LOG="${GG_BUILD_LOG:-/tmp/gg-build.log}"
echo "config     : $CONFIG"
echo "signing    : $CODESIGN"
echo "build cfg  : $CONFIGURATION"
echo "log        : $LOG"
echo

build-system/GGXcodeConfig.sh || exit 1

apply_patch() {
    local dir="$1" patch="$2"
    local abs_patch
    abs_patch="$(pwd)/$patch"
    if git -C "$dir" apply --check "$abs_patch" 2>/dev/null; then
        git -C "$dir" apply "$abs_patch" && echo "patched    : $dir ($patch)"
    elif ! git -C "$dir" apply --reverse --check "$abs_patch" 2>/dev/null; then
        echo "ERROR: $patch neither applies nor is already applied — $dir changed, update the patch." >&2
        exit 1
    fi
}

apply_patch build-system/bazel-rules/rules_apple build-system/GGPatches/rules_apple-strip-shell-env.patch
apply_patch submodules/TgVoipWebrtc/tgcalls build-system/GGPatches/tgcalls-call-camera-masks.patch

[ "${GG_PATCHES_ONLY:-0}" = "1" ] && exit 0

python3 build-system/Make/Make.py --overrideXcodeVersion \
    --cacheDir ~/telegram-bazel-cache \
    build \
    --configurationPath "$CONFIG" \
    --codesigningInformationPath "$CODESIGN" \
    --buildNumber=1 --configuration="$CONFIGURATION" \
    "$@" 2>&1 | tee "$LOG"

status=${PIPESTATUS[0]}
echo
if [ "$status" = "0" ]; then
    echo "BUILD OK"
else
    echo "BUILD FAILED (exit $status) — errors:"
    grep -E "^ERROR:|error: " "$LOG" | head -20
fi
exit "$status"