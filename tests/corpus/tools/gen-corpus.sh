#!/usr/bin/env bash
# Regenerate a frozen v1 corpus set (tests/corpus/<set> + its expected file). NOT part of the gate:
# the sets are frozen, regenerate only to add streams, and keep the encoder at the host's revision.
#
# usage: gen-corpus.sh <host codec tree> <scratch dir> [<set>]
#   <set>  v1-186f0393 (default): Vibeshine master's encoder. <host codec tree> = codec/src of a
#          moonlight-pyrowave commit that pins pyrowave 186f0393, e.g.
#          `git archive a454f5b codec/src | tar -x -C DIR`. Hashes -> expected.txt.
#          v1-a32b05e0-vibeshine: Vibeshine canary's encoder (pyrowave a32b05e + its two
#          rate-allocation patches). <host codec tree> = codec/src of a commit that pins a32b05e;
#          it is copied to the scratch dir, tools/host-vibeshine-canary/*.patch (encoder shader
#          source) is applied and the touched programs are recompiled (tools/recompile-program.py;
#          needs glslangValidator, spirv-opt, spirv-val, python3). Hashes ->
#          v1-a32b05e0-vibeshine.expected.txt.
# Needs cmake, ffmpeg, a C++17 compiler and a Vulkan device (macOS: Homebrew MoltenVK, see run.sh).
# Encodes tools/gen-inputs.sh frames with tools/pw_enc.cpp (Vibeshine's encoder calls) and writes
# the reference decodes' sha256 (Vulkan compute path of the same host tree) to the expected file.
set -euo pipefail
usage="usage: gen-corpus.sh <host codec tree> <scratch dir> [v1-186f0393|v1-a32b05e0-vibeshine]"
tree="$(cd "${1:?$usage}" && pwd)"
work="${2:?$usage}"
set_name="${3:-v1-186f0393}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$work"
work="$(cd "$work" && pwd)"
sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d ' ' -f 1
    else shasum -a 256 "$1" | cut -d ' ' -f 1; fi
}
case "$set_name" in
    v1-186f0393) expected_file="$here/expected.txt" ;;
    v1-a32b05e0-vibeshine)
        expected_file="$here/$set_name.expected.txt"
        rm -rf "$work/host-tree"
        cp -R "$tree" "$work/host-tree"
        tree="$work/host-tree"
        # GIT_CEILING_DIRECTORIES: inside an enclosing repository git apply would otherwise resolve
        # the paths against that repository and silently skip them; the reverse check proves the
        # patch really landed.
        apply() { GIT_CEILING_DIRECTORIES="$work" git -C "$tree" apply -p1 "$@"; }
        for p in "$here"/tools/host-vibeshine-canary/*.patch; do
            apply "$p"
            apply --reverse --check "$p" || { echo "host patch not applied: $p" >&2; exit 1; }
        done
        python3 "$here/tools/recompile-program.py" --shaders "$tree/shaders" analyze_rate_control wavelet_quant
        # Git blob ids of the encoder's sources as encoded from. The workspace's
        # tools/pyrowave-pin-check.sh compares them with Vibeshine canary's vendored files: a
        # difference means the host encoder changed and this set must be regenerated.
        {
            echo "# git blob id, path in the pyrowave tree: encoder sources of the v1-a32b05e0-vibeshine set"
            echo "# (written by tools/gen-corpus.sh; read by the workspace's tools/pyrowave-pin-check.sh)"
            for f in pyrowave_encoder.cpp shaders/constants.h shaders/dwt.comp shaders/dwt_common.h \
                     shaders/dwt_quant_scale.h shaders/dwt_swizzle.h shaders/wavelet_quant.comp \
                     shaders/analyze_rate_control.comp shaders/analyze_rate_control_finalize.comp \
                     shaders/resolve_rate_control.comp shaders/block_packing.comp; do
                echo "$(git hash-object "$tree/$f") $f"
            done
        } >"$here/tools/host-vibeshine-canary/encoder-sources.txt"
        ;;
    *) echo "$usage" >&2; exit 2 ;;
esac
if [ "$(uname -s)" = Darwin ] && [ -z "${VK_ICD_FILENAMES:-}" ]; then
    for prefix in /opt/homebrew /usr/local; do
        if [ -f "$prefix/etc/vulkan/icd.d/MoltenVK_icd.json" ]; then
            export VK_ICD_FILENAMES="$prefix/etc/vulkan/icd.d/MoltenVK_icd.json"
            export DYLD_FALLBACK_LIBRARY_PATH="$prefix/lib:/usr/local/lib:/usr/lib"
            break
        fi
    done
fi

cat >"$work/encoder.cmake" <<EOF
add_executable(pw_enc "$here/tools/pw_enc.cpp")
target_link_libraries(pw_enc PRIVATE pyrowave granite-vulkan)
EOF
cmake -S "$tree" -B "$work/build" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_PROJECT_pyrowave_INCLUDE="$work/encoder.cmake" >"$work/configure.log"
cmake --build "$work/build" --target pw_enc pyrowave-shared -j "$(getconf _NPROCESSORS_ONLN)" >"$work/build.log"
c++ -std=c++17 -O2 -I"$tree" -I"$tree/Granite/third_party/khronos/vulkan-headers/include" -I"$here" \
    "$here/corpus_decode_vk.cpp" -L"$work/build" -lpyrowave-shared -Wl,-rpath,"$work/build" -o "$work/decode_ref"

"$here/tools/gen-inputs.sh" "$work/in"
out="$here/$set_name"
mkdir -p "$out" "$work/ref"
find "$out" -name '*.pw' -exec rm -f {} +
expected="$work/expected.txt"
: >"$expected"
for res in 640x360 426x258; do
    W=${res%x*} H=${res#*x}
    for fmt in yuv420p yuv444p yuv420p16le yuv444p16le; do
        case $fmt in
            yuv420p) C=420 D=8 ;; yuv444p) C=444 D=8 ;;
            yuv420p16le) C=420 D=16 ;; yuv444p16le) C=444 D=16 ;;
        esac
        for b in hi lo; do
            if [ $b = hi ]; then B=$((W * H / 2)); else B=$((W * H / 10)); fi
            tag="${res}_${C}_${D}_${b}"
            "$work/build/pw_enc" $W $H $C $D $B 3 "$work/in/${res}_${fmt}.yuv" "$work/ref/$tag" >"$work/ref/$tag.log" 2>&1
            for f in 00 01 02; do cp "$work/ref/$tag.f$f.pw" "$out/"; done
            for mode in whole records partial; do
                "$work/decode_ref" $W $H $C $D $mode compute "$work/ref/${tag}_$mode.yuv" \
                    "$out/$tag.f00" "$out/$tag.f01" "$out/$tag.f02"
                echo "$tag $mode $(sha256 "$work/ref/${tag}_$mode.yuv")" >>"$expected"
            done
        done
    done
done
{ [ ! -f "$expected_file" ] || sed -n '/^#/p' "$expected_file"; cat "$expected"; } >"$work/expected.new"
mv "$work/expected.new" "$expected_file"
echo "corpus: $(ls "$out" | wc -l | tr -d ' ') frames, $(du -sh "$out" | cut -f 1)"
