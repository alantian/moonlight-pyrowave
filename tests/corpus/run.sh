#!/usr/bin/env bash
# v1 compatibility corpus gate: the pinned codec (codec/src) must decode what the host's
# encoders send exactly like the 186f0393 decoder does. Every codec pin bump must pass this
# (codec/VENDOR.txt). bash 3.2 / BSD safe; needs cmake, a C++17 compiler and a Vulkan runtime with
# a PyroWave-capable device, i.e. a real GPU (macOS: Homebrew molten-vk + vulkan-loader).
#
# Frozen sets, one per host encoder (both are bitstream v1, advertised as 186f0393):
#   v1-186f0393            Vibeshine master: pyrowave 186f0393 + its patches (expected.txt)
#   v1-a32b05e0-vibeshine  Vibeshine canary: pyrowave a32b05e + its two encoder rate-allocation
#                          patches, tools/host-vibeshine-canary (v1-a32b05e0-vibeshine.expected.txt)
#
# Checks, for every stream of every set and feeding mode (whole, records, partial; see feed.hpp):
#   1. Vulkan compute path: decoded planes are BIT-EXACT to the 186f0393 reference decoder run on
#      the SAME device. The reference is built live from this repo's history (git archive of
#      REF_COMMIT's codec/src = pyrowave 186f0393 + patches, the host's decoder), so the gate is
#      device-independent: FP16 / subgroup-size variants may legitimately give other bits on other
#      GPUs, but both trees must agree on any one GPU. The expected files (sha256 recorded on the
#      device named in their header) are informational: a mismatch only warns. Without the history
#      (shallow clone, tarball) the gate falls back to them and a mismatch fails only with
#      PW_CORPUS=1.
#   2. Vulkan fragment path: within tolerance of 1
#   3. macOS only, native Metal decoder (codec/src/metal as moonlight-qt builds it): within tolerance
#   4. the crafted duplicate zero-length block (malformed-dup-zero-length-block.pw) is rejected by
#      push_packet on Vulkan (patch 0003) and Metal (patch 0012) instead of hanging
#   5. 4:4:4 frame sequences that take the empty-detail-band fast path (patch 0021) on the compute
#      path decode bit-exactly to the same frames decoded one by one, and to the 186f0393 decoder
#   6. pyrowave_device_keep_warm (patch 0022): its argument checks hold, and calling it between
#      frames and between push and decode (compute path, every stream and mode) succeeds and leaves
#      the decoded planes bit-exact
# Tolerances (fragment and Metal are different float paths; reference = compute output of this run),
# per plane, max |diff| at 8 / 16 bits and PSNR:
#   Metal     1 / 514 / >= 60 dB   (measured on v1-186f0393: 1 / 128 / 67.6 dB)
#   fragment  4 / 1028 / >= 55 dB  (measured on v1-186f0393: 3 / 904 / 58.3 dB; the 186f0393
#                                   fragment path, before upstream a0d2e71, is ~30 LSB / 53 dB
#                                   here and would fail)
# A software rasterizer is not a supported device. Mesa lavapipe's default subgroup size is 8,
# where the 186f0393 reference decoder legitimately differs from the pin (upstream a32b05e fixed
# dequant for subgroups < 16). With LP_NATIVE_VECTOR_WIDTH=512 (subgroup 16) the compute checks
# of both sets pass, but the driver crashes in the fragment path (Mesa 26.3.1), so the gate fails.
# A broken decode is ~20 dB. Upstream's fragment path cannot decode streams smaller than ~256 px
# in either dimension (both 186f0393 and a32b05e), so the corpus uses 640x360 and 426x258
# (odd chroma sizes, not multiples of 32).
#
# Env:
#   OUT=<dir>       build + scratch directory (default <repo>/out/corpus)
#   PW_CORPUS=1     a missing toolchain / Vulkan device is a failure instead of a skip
#   PW_CORPUS_METAL=0  skip the Metal decoder on macOS
#   PW_CORPUS_REF=<commit>  commit whose codec/src is the reference decoder (default a454f5b,
#                   the last commit pinning pyrowave 186f0393)
# Exit: 0 pass, 1 failure, 77 skipped (no cmake / compiler / Vulkan device).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
src="$repo/codec/src"
OUT="${OUT:-$repo/out/corpus}"
CXX="${CXX:-c++}"
mkdir -p "$OUT"

skip() {
    echo "SKIPPED v1 corpus: $*"
    if [ "${PW_CORPUS:-}" = 1 ]; then echo "(PW_CORPUS=1: treating as a failure)"; exit 1; fi
    exit 77
}
sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d ' ' -f 1
    else shasum -a 256 "$1" | cut -d ' ' -f 1; fi
}
ncpu() { getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4; }

command -v cmake >/dev/null 2>&1 || skip "cmake not found"
command -v "$CXX" >/dev/null 2>&1 || skip "C++ compiler '$CXX' not found"

os="$(uname -s)"
if [ "$os" = Darwin ] && [ -z "${VK_ICD_FILENAMES:-}${VK_DRIVER_FILES:-}" ]; then
    # Homebrew MoltenVK: point the loader at its ICD and let volk's dlopen find libvulkan.
    for prefix in /opt/homebrew /usr/local; do
        if [ -f "$prefix/etc/vulkan/icd.d/MoltenVK_icd.json" ]; then
            export VK_ICD_FILENAMES="$prefix/etc/vulkan/icd.d/MoltenVK_icd.json"
            export DYLD_FALLBACK_LIBRARY_PATH="$prefix/lib:${DYLD_FALLBACK_LIBRARY_PATH:-/usr/local/lib:/usr/lib}"
            break
        fi
    done
fi

echo "== build codec (Vulkan) from codec/src"
if ! cmake -S "$src" -B "$OUT/codec" -DCMAKE_BUILD_TYPE=Release >"$OUT/codec-configure.log" 2>&1; then
    tail -20 "$OUT/codec-configure.log"; echo "codec configure FAILED"; exit 1
fi
if ! cmake --build "$OUT/codec" --target pyrowave-shared -j "$(ncpu)" >"$OUT/codec-build.log" 2>&1; then
    tail -30 "$OUT/codec-build.log"; echo "codec build FAILED"; exit 1
fi
vkinc="$src/Granite/third_party/khronos/vulkan-headers/include"
"$CXX" -std=c++17 -O2 -Wall -I"$src" -I"$vkinc" -I"$here" -DPW_HAVE_KEEP_WARM "$here/corpus_decode_vk.cpp" \
    -L"$OUT/codec" -lpyrowave-shared -Wl,-rpath,"$OUT/codec" -o "$OUT/corpus_decode_vk" || { echo "harness build FAILED"; exit 1; }
"$CXX" -std=c++17 -O2 -Wall -I"$here" "$here/corpus_cmp.cpp" -o "$OUT/corpus_cmp" || { echo "harness build FAILED"; exit 1; }

# Reference decoder: the host's codec revision, from git history (offline, no network).
REF_COMMIT="${PW_CORPUS_REF:-a454f5b}"
have_ref=0
if git -C "$repo" rev-parse -q --verify "$REF_COMMIT^{commit}" >/dev/null 2>&1; then
    echo "== build reference decoder (codec/src at $REF_COMMIT, pyrowave 186f0393)"
    refsrc="$OUT/ref-src"
    stamp="$(git -C "$repo" rev-parse "$REF_COMMIT^{commit}")"
    if [ "$(cat "$refsrc/.commit" 2>/dev/null)" != "$stamp" ]; then
        rm -rf "$refsrc" && mkdir -p "$refsrc"
        git -C "$repo" archive "$REF_COMMIT" codec/src | tar -x -C "$refsrc" || { echo "reference extract FAILED"; exit 1; }
        echo "$stamp" >"$refsrc/.commit"
    fi
    rs="$refsrc/codec/src"
    if ! cmake -S "$rs" -B "$OUT/ref-codec" -DCMAKE_BUILD_TYPE=Release >"$OUT/ref-configure.log" 2>&1 ||
       ! cmake --build "$OUT/ref-codec" --target pyrowave-shared -j "$(ncpu)" >"$OUT/ref-build.log" 2>&1; then
        tail -30 "$OUT/ref-build.log" 2>/dev/null; echo "reference codec build FAILED"; exit 1
    fi
    "$CXX" -std=c++17 -O2 -Wall -I"$rs" -I"$rs/Granite/third_party/khronos/vulkan-headers/include" -I"$here" \
        "$here/corpus_decode_vk.cpp" -L"$OUT/ref-codec" -lpyrowave-shared -Wl,-rpath,"$OUT/ref-codec" \
        -o "$OUT/corpus_decode_ref" || { echo "reference harness build FAILED"; exit 1; }
    have_ref=1
else
    echo "WARNING: reference commit $REF_COMMIT is not in this repository's history (shallow clone?)."
    echo "         Falling back to the recorded hashes (expected.txt: MoltenVK / Apple M4 Max); other GPUs"
    echo "         may differ legitimately. Run the gate from a full clone for the device-independent check."
fi

"$OUT/corpus_decode_vk" --probe >"$OUT/probe.log" 2>&1
case $? in
    0) ;;
    77) skip "no Vulkan device usable by PyroWave: both corpus sets need a real GPU (set VK_ICD_FILENAMES / install a Vulkan driver)" ;;
    *) tail -5 "$OUT/probe.log"; echo "Vulkan probe FAILED"; exit 1 ;;
esac

pass=0 fail=0 warn=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }

# geometry <tag>: sets W H C D
geometry() {
    local res="${1%%_*}" rest="${1#*_}"
    W="${res%x*}" H="${res#*x}" C="${rest%%_*}"; rest="${rest#*_}"; D="${rest%%_*}"
}
# tolerance <fragment|metal>: "<max diff> <min psnr>" for depth $D
tolerance() {
    case "$1:$D" in
        fragment:16) echo "1028 55" ;; fragment:*) echo "4 55" ;;
        metal:16) echo "514 60" ;; *) echo "1 60" ;;
    esac
}

# expected_file <set>: the set's recorded hashes (and its stream list)
expected_file() {
    case "$1" in
        v1-186f0393) echo "$here/expected.txt" ;;
        *) echo "$here/$1.expected.txt" ;;
    esac
}
sets="v1-186f0393 v1-a32b05e0-vibeshine"
for set_name in $sets; do
    [ -f "$(expected_file "$set_name")" ] && [ -d "$here/$set_name" ] || { echo "corpus set $set_name is missing"; exit 1; }
done

metal=0
if [ "$os" = Darwin ] && [ "${PW_CORPUS_METAL:-1}" != 0 ]; then
    echo "== build native Metal decoder from codec/src/metal"
    m="$src/metal"
    if "$CXX" -std=c++17 -O2 -fobjc-arc -fvisibility=hidden -I"$m" -I"$repo/codec/metal" -I"$here" \
            -include "$repo/codec/metal/pyrowave_metal_symbols.h" \
            "$m/pyrowave_bitstream.cpp" "$m/pyrowave_common.mm" "$m/pyrowave_decoder.mm" \
            "$here/corpus_decode_metal.mm" -framework Metal -framework IOSurface -framework Foundation \
            -o "$OUT/corpus_decode_metal" >"$OUT/metal-build.log" 2>&1; then
        "$OUT/corpus_decode_metal" --probe >/dev/null 2>&1
        case $? in
            0) metal=1 ;;
            77) echo "(no Metal device supported by PyroWave: Metal checks skipped)" ;;
            *) bad "Metal probe" ;;
        esac
    else
        tail -20 "$OUT/metal-build.log"; bad "Metal decoder build"
    fi
fi

for set_name in $sets; do
corpus="$here/$set_name"
expected="$(expected_file "$set_name")"
recorded_on="$(sed -n 's/^# Recorded on: //p' "$expected" | head -1)"
dec="$OUT/dec/$set_name"
mkdir -p "$dec"
tags="$(grep -v '^#' "$expected" | cut -d ' ' -f 1 | uniq)"
[ -n "$tags" ] || { echo "empty corpus set $set_name"; exit 1; }
set_warn=0
echo "== decode $set_name ($(echo "$tags" | wc -l | tr -d ' ') streams x whole/records/partial)"
for tag in $tags; do
    geometry "$tag"
    frames="$corpus/$tag.f00 $corpus/$tag.f01 $corpus/$tag.f02"
    for mode in whole records partial; do
        want="$(grep "^$tag $mode " "$expected" | cut -d ' ' -f 3)"
        ref="$dec/${tag}_${mode}_compute.yuv"
        # shellcheck disable=SC2086
        if ! "$OUT/corpus_decode_vk" $W $H $C $D $mode compute "$ref" $frames >"$ref.log" 2>&1; then
            bad "$tag $mode vulkan-compute: $(tail -1 "$ref.log")"; continue
        fi
        got="$(sha256 "$ref")"
        if [ "$have_ref" = 1 ]; then
            r186="$dec/${tag}_${mode}_ref186f.yuv"
            # shellcheck disable=SC2086
            if ! "$OUT/corpus_decode_ref" $W $H $C $D $mode compute "$r186" $frames >"$r186.log" 2>&1; then
                bad "$tag $mode reference decoder: $(tail -1 "$r186.log")"
            elif cmp -s "$r186" "$ref"; then ok
            else bad "$tag $mode vulkan-compute: not bit-exact to the 186f0393 decoder on this device"; fi
            [ "$got" = "$want" ] || set_warn=$((set_warn + 1))
        elif [ "$got" = "$want" ]; then ok
        elif [ "${PW_CORPUS:-}" = 1 ]; then bad "$tag $mode vulkan-compute: differs from the recorded reference ($got)"
        else set_warn=$((set_warn + 1)); echo "WARN $tag $mode vulkan-compute: differs from the recorded reference"; fi

        kw="$dec/${tag}_${mode}_keepwarm.yuv"
        # shellcheck disable=SC2086
        if ! PW_KEEP_WARM_BYTES=4194304 "$OUT/corpus_decode_vk" $W $H $C $D $mode compute "$kw" $frames >"$kw.log" 2>&1; then
            bad "$tag $mode keep-warm: $(tail -1 "$kw.log")"
        elif cmp -s "$ref" "$kw"; then ok
        else bad "$tag $mode keep-warm: pyrowave_device_keep_warm between frames changed the decoded output"; fi

        f="$dec/${tag}_${mode}_fragment.yuv"
        # shellcheck disable=SC2086
        if ! "$OUT/corpus_decode_vk" $W $H $C $D $mode fragment "$f" $frames >"$f.log" 2>&1; then
            bad "$tag $mode vulkan-fragment: $(tail -1 "$f.log")"
        elif "$OUT/corpus_cmp" $W $H $C $D "$ref" "$f" $(tolerance fragment) >"$f.cmp" 2>&1; then ok
        else bad "$tag $mode vulkan-fragment: $(grep -h TOLERANCE "$f.cmp" | head -1)"; fi

        if [ "$metal" = 1 ]; then
            f="$dec/${tag}_${mode}_metal.yuv"
            # shellcheck disable=SC2086
            if ! "$OUT/corpus_decode_metal" $W $H $C $D $mode "$f" $frames >"$f.log" 2>&1; then
                bad "$tag $mode metal: $(tail -1 "$f.log")"
            elif "$OUT/corpus_cmp" $W $H $C $D "$ref" "$f" $(tolerance metal) >"$f.cmp" 2>&1; then ok
            else bad "$tag $mode metal: $(grep -h TOLERANCE "$f.cmp" | head -1)"; fi
        fi
    done
done
if [ "$set_warn" != 0 ]; then
    warn=$((warn + set_warn))
    echo "note: $set_name: $set_warn compute decodes differ from $(basename "$expected") (recorded on ${recorded_on:-another device});"
    echo "      informational only when the live reference ran (another GPU may round differently)"
fi
done

# Empty-detail-band fast path (patch 0021): a 4:4:4 compute decoder whose finest detail bands of
# the same components are empty on two consecutive frames skips their dequant and lets the final
# iDWT supply zeros. Every stream above is f00 f01 f02 with f01 never empty, so it never fires
# there. Replaying the frozen frames as SEQ does (each payload is a complete intra frame); the
# empty-component masks of these sets are 0 or 6 (Cb+Cr) for f00 / f02 of the _hi streams,
# 6 for f00 and 6 or 7 (all three) for f02 of the _lo streams, and 0 for f01, so SEQ takes the
# fast path for mask 6 (and 7 where f02 is 7) and falls back on every change of the set.
# Checks: the sequence decode is bit-exact to the same frames each decoded by a fresh decoder
# (which can never take the fast path: the same build with and without the optimisation), and
# to the 186f0393 reference decoder when it was built.
SEQ="f00 f00 f02 f02 f01 f02 f02 f00"
for set_name in $sets; do
corpus="$here/$set_name"
dec="$OUT/dec/$set_name/seq"
mkdir -p "$dec"
tags="$(grep -v '^#' "$(expected_file "$set_name")" | cut -d ' ' -f 1 | uniq | grep '_444_')"
echo "== $set_name: 4:4:4 frame sequences ($SEQ) x whole/partial, fast path vs per-frame decodes"
for tag in $tags; do
    geometry "$tag"
    for mode in whole partial; do
        single_ok=1
        for f in f00 f01 f02; do
            # shellcheck disable=SC2086
            if ! "$OUT/corpus_decode_vk" $W $H $C $D $mode compute "$dec/${tag}_${mode}_$f.yuv" "$corpus/$tag.$f" \
                    >"$dec/${tag}_${mode}_$f.log" 2>&1; then
                bad "$tag $mode single frame $f: $(tail -1 "$dec/${tag}_${mode}_$f.log")"; single_ok=0
            fi
        done
        [ "$single_ok" = 1 ] || continue
        want_seq="$dec/${tag}_${mode}_frames.yuv" got_seq="$dec/${tag}_${mode}_seq.yuv" prefixes=""
        : >"$want_seq"
        for f in $SEQ; do
            cat "$dec/${tag}_${mode}_$f.yuv" >>"$want_seq"
            prefixes="$prefixes $corpus/$tag.$f"
        done
        # shellcheck disable=SC2086
        if ! "$OUT/corpus_decode_vk" $W $H $C $D $mode compute "$got_seq" $prefixes >"$got_seq.log" 2>&1; then
            bad "$tag $mode sequence: $(tail -1 "$got_seq.log")"; continue
        fi
        if cmp -s "$want_seq" "$got_seq"; then ok
        else bad "$tag $mode sequence: differs from the same frames decoded one by one (fast path changed output)"; fi
        if [ "$have_ref" = 1 ]; then
            r186="$dec/${tag}_${mode}_seq_ref186f.yuv"
            # shellcheck disable=SC2086
            if ! "$OUT/corpus_decode_ref" $W $H $C $D $mode compute "$r186" $prefixes >"$r186.log" 2>&1; then
                bad "$tag $mode sequence reference decoder: $(tail -1 "$r186.log")"
            elif cmp -s "$r186" "$got_seq"; then ok
            else bad "$tag $mode sequence: not bit-exact to the 186f0393 decoder on this device"; fi
        fi
    done
done
done

echo "== malformed payload (duplicate zero-length block) is rejected"
if "$OUT/corpus_decode_vk" --reject 426 258 420 "$here/malformed-dup-zero-length-block.pw" >"$OUT/reject-vk.log" 2>&1; then ok
else bad "vulkan accepted or hung on the malformed payload: $(tail -1 "$OUT/reject-vk.log")"; fi
if [ "$metal" = 1 ]; then
    if "$OUT/corpus_decode_metal" --reject 426 258 420 "$here/malformed-dup-zero-length-block.pw" >"$OUT/reject-metal.log" 2>&1; then ok
    else bad "metal accepted or hung on the malformed payload: $(tail -1 "$OUT/reject-metal.log")"; fi
fi

paths="vulkan compute (bit-exact) + fragment"
[ "$metal" = 1 ] && paths="$paths + metal"
if [ "$have_ref" = 1 ]; then paths="$paths; compute vs live 186f0393 reference"; else paths="$paths; compute vs expected.txt"; fi
echo "v1 corpus [$sets; $paths]: $pass passed, $fail failed"
[ "$fail" = 0 ] || exit 1
