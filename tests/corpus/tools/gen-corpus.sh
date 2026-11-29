#!/usr/bin/env bash
# Regenerate the frozen v1 corpus (tests/corpus/v1-186f0393 + expected.txt). NOT part of the gate:
# the corpus is frozen, regenerate only to add streams, and keep the encoder at the host's revision.
#
# usage: gen-corpus.sh <host codec tree> <scratch dir>
#   <host codec tree>  codec/src of a moonlight-pyrowave commit that pins the HOST's pyrowave
#                      (Vibeshine: 186f0393), e.g. `git archive a454f5b codec/src | tar -x -C DIR`
# Needs cmake, ffmpeg, a C++17 compiler and a Vulkan device (macOS: Homebrew MoltenVK, see run.sh).
# Encodes tools/gen-inputs.sh frames with tools/pw_enc.cpp (Vibeshine's encoder calls) and writes
# the reference decodes' sha256 (Vulkan compute path of the same host tree) to expected.txt.
set -euo pipefail
tree="$(cd "${1:?usage: gen-corpus.sh <host codec tree> <scratch dir>}" && pwd)"
work="${2:?usage: gen-corpus.sh <host codec tree> <scratch dir>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$work"
work="$(cd "$work" && pwd)"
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
out="$here/v1-186f0393"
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
                echo "$tag $mode $(shasum -a 256 "$work/ref/${tag}_$mode.yuv" | cut -d ' ' -f 1)" >>"$expected"
            done
        done
    done
done
{ sed -n '/^#/p' "$here/expected.txt"; cat "$expected"; } >"$work/expected.new"
mv "$work/expected.new" "$here/expected.txt"
echo "corpus: $(ls "$out" | wc -l | tr -d ' ') frames, $(du -sh "$out" | cut -f 1)"
