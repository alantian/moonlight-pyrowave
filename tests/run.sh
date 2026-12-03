#!/usr/bin/env bash
# Build the shared core with the host compiler and run its tests. Exit nonzero on any failure.
# bash 3.2 / BSD safe; needs only a C and a C++17 compiler (no CMake, no network).
#
#   OUT=<dir>        build directory (default: <repo>/out/tests)
#   CC / CXX         compilers (default cc / c++)
#   PW_SANITIZE=0    build without -fsanitize=address,undefined (default: on if the toolchain links it)
#   PW_VERIFY_CODEC=1  also rebuild codec/src from the pinned tarballs and diff it (network/cache)
#   PW_CORPUS=0|1    v1 codec corpus (tests/corpus/run.sh): 0 = skip, 1 = required (a missing
#                    Vulkan device fails), unset = run when cmake + a Vulkan device are available
#
# Checks, in order:
#   1. core/ has no Qt / SDL / JNI / Apple / FFmpeg / Vulkan includes (platform independence)
#   2. every core header compiles on its own
#   3. codec/src matches codec/src.sha256 (no hand edits to the generated tree; offline)
#   4. unit tests: tests/test_framing.cpp (framing + LZ4 vectors), tests/test_policy.cpp
#   5. v1 compatibility corpus: the pinned codec decodes the host encoders' frozen payloads
#      (Vibeshine master 186f0393, canary a32b05e0) bit-exactly (Vulkan compute) / within
#      tolerance (fragment, Metal); see
#      tests/corpus/run.sh. Skipped with a message when no Vulkan runtime is present.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${OUT:-$repo/out/tests}"
CC="${CC:-cc}"
CXX="${CXX:-c++}"
mkdir -p "$OUT"
fail=0
step() { printf '== %s\n' "$*"; }

step "core platform independence"
if grep -nE '^[[:space:]]*#[[:space:]]*(include|import)[[:space:]]*[<"](Q[A-Za-z]|SDL|jni\.h|android/|Foundation/|Metal/|CoreFoundation/|libav|vulkan/|volk|pyrowave\.h)' \
        "$repo"/core/*.h "$repo"/core/*.cpp; then
    echo "core/ must stay free of platform / UI / codec-API dependencies"; fail=1
else
    echo "ok"
fi

step "core headers are self-contained"
for h in "$repo"/core/*.h; do
    printf '#include "%s"\n' "$h" >"$OUT/selfcontained.cpp"
    if ! "$CXX" -std=c++17 -fsyntax-only -Wall -I"$repo/core" "$OUT/selfcontained.cpp"; then
        echo "not self-contained: ${h#$repo/}"; fail=1
    fi
done
[ "$fail" = 0 ] && echo "ok"

step "codec/src tree hash"
want="$(cat "$repo/codec/src.sha256")"
got="$("$repo/codec/fetch.sh" --tree-hash)"
if [ "$want" = "$got" ]; then
    echo "ok ($got)"
else
    echo "codec/src was edited by hand: tree hash $got, codec/src.sha256 says $want"
    echo "(change codec/patches and run codec/fetch.sh --regenerate instead)"; fail=1
fi
if [ "${PW_VERIFY_CODEC:-0}" = 1 ]; then
    step "codec/src regenerated from pinned tarballs"
    "$repo/codec/fetch.sh" --verify || fail=1
fi

step "build unit tests"
san=""
if [ "${PW_SANITIZE:-1}" != 0 ]; then
    printf 'int main(){return 0;}\n' >"$OUT/san.cpp"
    if "$CXX" -fsanitize=address,undefined "$OUT/san.cpp" -o "$OUT/san" >/dev/null 2>&1; then
        san="-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer"
    fi
fi
# shellcheck disable=SC2086
"$CC" -O1 -g $san -c "$repo/third_party/lz4/lz4.c" -o "$OUT/lz4.o"
objs="$OUT/lz4.o"
for src in "$repo"/core/*.cpp "$repo"/tests/test_*.cpp; do
    obj="$OUT/$(basename "${src%.cpp}").o"
    # shellcheck disable=SC2086
    "$CXX" -std=c++17 -O1 -g -Wall -Wextra $san -I"$repo/core" -I"$repo/tests" -c "$src" -o "$obj"
    objs="$objs $obj"
done
# shellcheck disable=SC2086
"$CXX" $san $objs -o "$OUT/pyrowave-core-tests"
echo "built $OUT/pyrowave-core-tests${san:+ (ASan+UBSan)}"

step "run unit tests"
"$OUT/pyrowave-core-tests" || fail=1

step "v1 codec corpus"
if [ "${PW_CORPUS:-}" = 0 ]; then
    echo "skipped (PW_CORPUS=0)"
else
    rc=0
    OUT="$OUT/corpus" "$repo/tests/corpus/run.sh" || rc=$?
    case $rc in
        0) ;;
        77) echo "(the corpus gate is required for codec pin bumps: run it where Vulkan is available)" ;;
        *) fail=1 ;;
    esac
fi

if [ "$fail" != 0 ]; then echo "FAILED"; exit 1; fi
echo "all checks passed"
