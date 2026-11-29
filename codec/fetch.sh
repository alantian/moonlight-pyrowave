#!/usr/bin/env bash
# Rebuild the patched PyroWave codec tree (codec/src) from pinned, checksummed upstream
# tarballs. bash 3.2 / BSD safe. Never executes anything from the downloaded sources.
#
# Usage: codec/fetch.sh [--verify | --regenerate | --out DIR | --tree-hash] [--android]
#   --verify       (default) rebuild into a temp dir and diff it against codec/src; exit 1 on drift
#   --regenerate   replace codec/src with the rebuilt tree (after editing VENDOR pins or patches)
#   --out DIR      write the rebuilt tree to DIR (must not exist), leave codec/src alone
#   --tree-hash    print the tree hash of codec/src (offline; compared with codec/src.sha256)
#   --android      also apply the Android-only patches in codec/patches/android (with --out)
#
# The Android-only patches are also applied to a copy of the tree; the files they change are
# committed as an overlay, codec/src-android (same relative paths), which build/Android.mk compiles
# in place of codec/src's. --verify checks it and --regenerate rewrites it with codec/src.
# Env: PYROWAVE_CACHE  tarball cache (default ${XDG_CACHE_HOME:-~/.cache}/moonlight-pyrowave)
#
# The pins and sha256 sums below are the single source of truth; codec/VENDOR.txt documents them.
# The prune lists mirror moonlight-qt's former pyrowave/vendor-pyrowave.ps1 so the result is
# byte-identical to the tree Qt vendored before the move (pyrowave 186f0393 + codec/patches/*.patch).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PYROWAVE_REV=186f0393b77f7755953b5ecde994bb1cec2e4155
PYROWAVE_SHA256=97c30baed03a13f505f645276c737a6e36cfa43fe272d5b1b52bc358dc4cf6c5
# Upstream's native Metal port (codec/src/metal, macOS/iOS decoder) comes from a newer commit:
# the bitstream is frozen as v1 and this revision decodes PYROWAVE_REV streams identically.
PYROWAVE_METAL_REV=a32b05e03d70826b19d4d11ff74fe166ed74371b
PYROWAVE_METAL_SHA256=38245f2e76c6656907d39cd50b13dcb3d73ea8cc174eb28b6b38d7106db3e2f8
GRANITE_REV=b6cffd5ce81f540f0855e6778428483e14763d9b
GRANITE_SHA256=52771877be6f00bff741fef3e8c0835721b2d8f045a53d2e5219187ec3863da1
VOLK_REV=47cddf7ed97b94118a08aacb548a411188e016cc
VOLK_SHA256=ed771f9132ea077af0abc74d29f415a81f181f83c3ac5e0f67b2f2149976fe2d
VULKAN_HEADERS_REV=6802bb4733b63ed5efd3adb308a6c885ef180ea1
VULKAN_HEADERS_SHA256=9044fbb356160e43201dc2094acb44c8a906722a63a35f48fc0f051579db9bb6

mode=verify out="" android=0
if [ "${1:-}" = --tree-hash ]; then mode=tree-hash; shift; fi
while [ $# -gt 0 ]; do
    case "$1" in
        --verify) mode=verify ;;
        --regenerate) mode=regenerate ;;
        --out) mode=out; out="${2:?--out needs a directory}"; shift ;;
        --android) android=1 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done
if [ "$android" = 1 ] && [ "$mode" != out ]; then
    echo "--android only makes sense with --out (codec/src is the common tree)" >&2; exit 2
fi
if [ "$mode" = out ] && [ -e "$out" ]; then echo "$out already exists" >&2; exit 2; fi

sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d ' ' -f 1
    else shasum -a 256 "$1" | cut -d ' ' -f 1; fi
}

# tree_hash DIR: one sha256 over the sorted per-file sha256 list (paths relative to DIR).
# codec/src.sha256 records it so tests/run.sh can detect hand edits offline.
tree_hash() {
    local sum="shasum -a 256"
    if command -v sha256sum >/dev/null 2>&1; then sum=sha256sum; fi
    (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 $sum | $sum | cut -d ' ' -f 1)
}
if [ "$mode" = tree-hash ]; then tree_hash "$here/src"; exit 0; fi

cache="${PYROWAVE_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/moonlight-pyrowave}"
mkdir -p "$cache"
work="$(mktemp -d "${TMPDIR:-/tmp}/pyrowave-fetch.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# fetch <owner/repo> <rev> <sha256> <dest dir>: download (cached), verify, unpack
fetch() {
    local repo="$1" rev="$2" sum="$3" dest="$4"
    local name="${repo##*/}-$rev.tar.gz"
    if [ ! -f "$cache/$name" ] || [ "$(sha256 "$cache/$name")" != "$sum" ]; then
        curl --fail --silent --show-error --location --retry 2 \
            "https://codeload.github.com/$repo/tar.gz/$rev" --output "$cache/$name.part"
        mv "$cache/$name.part" "$cache/$name"
    fi
    local got; got="$(sha256 "$cache/$name")"
    if [ "$got" != "$sum" ]; then
        echo "checksum mismatch for $name: got $got, want $sum" >&2; exit 1
    fi
    mkdir -p "$dest"
    tar -xzf "$cache/$name" --strip-components 1 -C "$dest"
}

up="$work/upstream"
fetch Themaister/pyrowave "$PYROWAVE_REV" "$PYROWAVE_SHA256" "$up/pyrowave"
fetch Themaister/pyrowave "$PYROWAVE_METAL_REV" "$PYROWAVE_METAL_SHA256" "$up/pyrowave-metal"
fetch Themaister/Granite "$GRANITE_REV" "$GRANITE_SHA256" "$up/Granite"
fetch zeux/volk "$VOLK_REV" "$VOLK_SHA256" "$up/Granite/third_party/volk"
fetch KhronosGroup/Vulkan-Headers "$VULKAN_HEADERS_REV" "$VULKAN_HEADERS_SHA256" \
    "$up/Granite/third_party/khronos/vulkan-headers"

# Assemble the pruned tree. PyroWave: the library, its C API, the checked-in SPIR-V, the
# bitstream spec, the upstream C API / interop tests and (from PYROWAVE_METAL_REV) the native
# Metal port; development tools, evaluation data and sample assets are dropped.
stage="$work/stage"
mkdir -p "$stage"
for f in CMakeLists.txt LICENSE README.md checkout_granite.sh slangmosh.sh link.T \
         pyrowave-shared.def pyrowave.h pyrowave_c.cpp pyrowave_common.cpp pyrowave_common.hpp \
         pyrowave_config.hpp pyrowave_decoder.cpp pyrowave_decoder.hpp pyrowave_encoder.cpp \
         pyrowave_encoder.hpp pyrowave_c_test.cpp pyrowave_c_interop_test.cpp \
         pyrowave_device_validation.cpp encode_desktop.cpp com_ptr.hpp yuv4mpeg.cpp yuv4mpeg.hpp; do
    cp -p "$up/pyrowave/$f" "$stage/$f"
done
for d in bitstream shaders pkg-config; do cp -pR "$up/pyrowave/$d" "$stage/$d"; done
# Native Metal port from PYROWAVE_METAL_REV, without its Xcode project.
cp -pR "$up/pyrowave-metal/metal" "$stage/metal"
rm -rf "$stage/metal/pyrowave.xcodeproj"
mkdir -p "$stage/eval-results"
cp -p "$up/pyrowave/eval-results/pyrowave_regression_results.h" "$stage/eval-results/"

# Granite: only what granite-vulkan, -util, -math and the video scaler compile against.
gs="$up/Granite" gd="$stage/Granite"
mkdir -p "$gd/third_party/khronos/vulkan-headers"
find "$gs" -maxdepth 1 -type f -exec cp -p {} "$gd/" \;
for d in application compiler ecs event filesystem math path threading toolchains util vulkan video; do
    cp -pR "$gs/$d" "$gd/$d"
done
find "$gs/third_party" -maxdepth 1 -type f -exec cp -p {} "$gd/third_party/" \;
for d in dirent renderdoc stb volk; do cp -pR "$gs/third_party/$d" "$gd/third_party/$d"; done
hs="$gs/third_party/khronos/vulkan-headers" hd="$gd/third_party/khronos/vulkan-headers"
find "$hs" -maxdepth 1 -type f -exec cp -p {} "$hd/" \;
cp -pR "$hs/include" "$hd/include"
if [ -d "$hs/cmake" ]; then cp -pR "$hs/cmake" "$hd/cmake"; fi
# vulkan.hpp and its C++ module siblings are several MB and unused by the C code paths.
find "$hd/include" -type f \( -name '*.hpp' -o -name '*.cppm' \) -exec rm -f {} +
find "$stage" \( -name .git -o -name .github -o -name .gitmodules \) -prune -exec rm -rf {} +

# The tree is committed (and was first vendored on Windows): plain 0644 files, no empty
# directories (uninitialised submodule placeholders such as Granite/third_party/stb/stb).
find "$stage" -type f -exec chmod 0644 {} +
find "$stage" -depth -type d -empty -exec rmdir {} \;

# Local patches, in name order. Each one documents why it exists. GIT_CEILING_DIRECTORIES keeps
# git apply from resolving paths against an enclosing repository.
apply() { local dir="$1"; shift; GIT_CEILING_DIRECTORIES="$work" git -C "$dir" apply --whitespace=nowarn "$@"; }
for p in "$here"/patches/*.patch; do apply "$stage" -p1 "$p"; done

# Android-only patches, on a copy. Android's patches were written against
# app/src/main/jni/pyrowave/pyrowave/ (6 dirs + a/).
astage="$work/stage-android"
cp -pR "$stage" "$astage"
for p in "$here"/patches/android/*.patch; do
    if [ -e "$p" ]; then apply "$astage" -p7 "$p"; fi
done
# The overlay: every file the Android patches changed or added (they may not delete any).
overlay="$work/src-android"
mkdir -p "$overlay"
diff -rq "$stage" "$astage" >"$work/android.txt" || true
while IFS= read -r line; do
    case "$line" in
        "Files $stage/"*" and $astage/"*" differ") rel="${line#Files $stage/}"; rel="${rel%% and $astage/*}" ;;
        "Only in $astage"*) dir="${line#Only in $astage}"; dir="${dir%%: *}"; dir="${dir#/}"
                            rel="${dir:+$dir/}${line##*: }" ;;
        *) echo "Android patches may only change or add files: $line" >&2; exit 1 ;;
    esac
    mkdir -p "$overlay/$(dirname "$rel")"
    cp -pR "$astage/$rel" "$overlay/$rel"
done <"$work/android.txt"
if [ "$android" = 1 ]; then stage="$astage"; fi

case "$mode" in
    verify)
        find "$here/src" -type f -perm -u+x >"$work/exec.txt"
        if [ -s "$work/exec.txt" ]; then
            echo "codec/src has executable files (expected plain 0644):" >&2; head "$work/exec.txt" >&2; exit 1
        fi
        if [ "$(cat "$here/src.sha256" 2>/dev/null)" != "$(tree_hash "$here/src")" ]; then
            echo "codec/src.sha256 does not match codec/src" >&2; exit 1
        fi
        if diff -r "$stage" "$here/src" >"$work/diff.txt" 2>&1; then
            echo "codec/src matches the pinned sources + patches"
        else
            head -50 "$work/diff.txt" >&2
            echo "codec/src DRIFTED from the pinned sources + patches (run codec/fetch.sh --regenerate)" >&2
            exit 1
        fi
        mkdir -p "$work/empty"
        if diff -r "$overlay" "$( [ -d "$here/src-android" ] && echo "$here/src-android" || echo "$work/empty")" \
                >"$work/diff.txt" 2>&1; then
            echo "codec/src-android matches the Android-only patches"
        else
            head -50 "$work/diff.txt" >&2
            echo "codec/src-android DRIFTED from codec/patches/android (run codec/fetch.sh --regenerate)" >&2
            exit 1
        fi ;;
    regenerate)
        rm -rf "$here/src.old"
        if [ -e "$here/src" ]; then mv "$here/src" "$here/src.old"; fi
        mv "$stage" "$here/src"
        rm -rf "$here/src.old"
        tree_hash "$here/src" >"$here/src.sha256"
        echo "regenerated codec/src ($(cat "$here/src.sha256"))"
        rm -rf "$here/src-android"
        if [ -n "$(ls -A "$overlay")" ]; then
            mv "$overlay" "$here/src-android"
            echo "regenerated codec/src-android ($(cd "$here/src-android" && find . -type f | wc -l | tr -d ' ') files)"
        fi ;;
    out)
        mkdir -p "$(dirname "$out")"
        mv "$stage" "$out"
        echo "wrote $out" ;;
esac
