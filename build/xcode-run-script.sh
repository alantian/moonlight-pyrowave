#!/usr/bin/env bash
# Xcode glue: builds the shared PyroWave stack as static libraries for Apple SDKs, from the
# committed codec tree (codec/src) and core/ -- no downloads. Called by moonlight-ios's
# "Prepare PyroWave" build phase (BuildScripts/prepare-pyrowave.sh), which adds its own
# iOS-only pieces (MoltenVK pin, Apple5 decoder patch, Metal bridge) through the options below.
#
# Usage: xcode-run-script.sh --out DIR [Metal options] SDK...
#   SDK: appletvos appletvsimulator iphoneos iphonesimulator
#
# Produces, per SDK (device: arm64; simulator: arm64 + x86_64):
#   DIR/<sdk>/libpyrowave.a        Vulkan codec (pyrowave C API + Granite subset, volk namespaced
#                                  so it cannot collide with MoltenVK's loader entry points) plus
#                                  core/ framing + LZ4 group expander + LZ4. Hidden visibility.
# and with --metal:
#   DIR/metal/                     a prepared copy of codec/src/metal (+ --metal-file, --metal-patch);
#                                  put it on the app's header search path for its own headers
#   DIR/<sdk>/libpyrowave-metal.a  that tree's native Metal decoder (pyrowave_common.mm,
#                                  pyrowave_decoder.mm, pyrowave_encoder.mm, pyrowave_bitstream.cpp
#                                  plus every .mm/.cpp added with --metal-file), compiled with
#                                  hidden visibility and pre-linked (ld -r), which makes every
#                                  hidden symbol local. With --metal-exports PREFIX the build
#                                  fails if the library exports anything not starting with PREFIX
#                                  (the Metal port's C API names equal the Vulkan library's).
#
# Metal options:
#   --metal                     build the Metal decoder
#   --metal-file SRC[:DEST]     copy SRC into the Metal tree (DEST: path relative to it, ending in /
#                               for a directory; default: the tree root)
#   --metal-patch FILE          apply FILE to the Metal tree after the copies (git apply,
#                               paths relative to codec/src/metal, i.e. a/metal/... with
#                               --directory semantics as in `git apply --directory=metal`)
#   --metal-exports PREFIX      symbol prefix (without the leading underscore) allowed to stay global
#
# Env: PYROWAVE_IOS_MIN / PYROWAVE_TVOS_MIN deployment targets (default 15.0).
# Idempotent and cached: an SDK is rebuilt only when an input changed (this script, the
# codec tree hash codec/src.sha256, core/, third_party/lz4, the prepared Metal tree, options).
# bash 3.2 / BSD safe; needs Xcode command line tools (xcrun clang++, libtool, lipo, nm).
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$repo/build/xcode-run-script.sh"
usage() { sed -n '2,/^set -euo/p' "$script" | sed '$d; s/^# \{0,1\}//' >&2; exit "$1"; }

out=""
metal=0
metal_exports=""
metal_files=()
metal_patches=()
sdks=()
while [ $# -gt 0 ]; do
    case "$1" in
        --out) [ $# -ge 2 ] || usage 2; out="$2"; shift 2 ;;
        --metal) metal=1; shift ;;
        --metal-file) [ $# -ge 2 ] || usage 2; metal_files+=("$2"); shift 2 ;;
        --metal-patch) [ $# -ge 2 ] || usage 2; metal_patches+=("$2"); shift 2 ;;
        --metal-exports) [ $# -ge 2 ] || usage 2; metal_exports="$2"; shift 2 ;;
        -h|--help) usage 0 ;;
        -*) echo "unknown option: $1" >&2; usage 2 ;;
        *) sdks+=("$1"); shift ;;
    esac
done
[ -n "$out" ] && [ ${#sdks[@]} -gt 0 ] || usage 2
if [ $metal = 0 ] && { [ ${#metal_files[@]} -gt 0 ] || [ ${#metal_patches[@]} -gt 0 ] || [ -n "$metal_exports" ]; }; then
    echo "--metal-file / --metal-patch / --metal-exports need --metal" >&2; exit 2
fi
mkdir -p "$out"
out="$(cd "$out" && pwd)"

codec="$repo/codec/src"
granite="$codec/Granite"
core="$repo/core"
lz4="$repo/third_party/lz4"
ios_min="${PYROWAVE_IOS_MIN:-15.0}"
tvos_min="${PYROWAVE_TVOS_MIN:-15.0}"
jobs="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

hash_stdin() { shasum -a 256 | cut -d ' ' -f 1; }
# Content hash of files (names relative to $2 so the key does not depend on the checkout path).
hash_files() {
    local base="$1"; shift
    local f
    for f in "$@"; do
        printf '%s\n' "${f#"$base"/}"
        shasum -a 256 < "$f" | cut -d ' ' -f 1
    done | hash_stdin
}

# Vulkan codec (same list as build/pyrowave.pri; volk.c directly, built as C++ with
# VOLK_NAMESPACE) + shared core.
sources=(
    "$codec/pyrowave_c.cpp"
    "$codec/pyrowave_common.cpp"
    "$codec/pyrowave_decoder.cpp"
    "$codec/pyrowave_encoder.cpp"
    "$granite/video/scaler.cpp"
    "$granite/third_party/volk/volk.c"
    "$granite/math/aabb.cpp"
    "$granite/math/frustum.cpp"
    "$granite/math/interpolation.cpp"
    "$granite/math/math.cpp"
    "$granite/math/muglm/muglm.cpp"
    "$granite/math/transforms.cpp"
    "$granite/util/aligned_alloc.cpp"
    "$granite/util/arena_allocator.cpp"
    "$granite/util/cli_parser.cpp"
    "$granite/util/dynamic_library.cpp"
    "$granite/util/environment.cpp"
    "$granite/util/logging.cpp"
    "$granite/util/message_queue.cpp"
    "$granite/util/slab_allocator.cpp"
    "$granite/util/string_helpers.cpp"
    "$granite/util/thread_id.cpp"
    "$granite/util/thread_name.cpp"
    "$granite/util/thread_priority.cpp"
    "$granite/util/timeline_trace_file.cpp"
    "$granite/util/timer.cpp"
    "$granite/vulkan/breadcrumbs.cpp"
    "$granite/vulkan/buffer.cpp"
    "$granite/vulkan/buffer_pool.cpp"
    "$granite/vulkan/command_buffer.cpp"
    "$granite/vulkan/command_pool.cpp"
    "$granite/vulkan/context.cpp"
    "$granite/vulkan/cookie.cpp"
    "$granite/vulkan/descriptor_set.cpp"
    "$granite/vulkan/device.cpp"
    "$granite/vulkan/event_manager.cpp"
    "$granite/vulkan/fence.cpp"
    "$granite/vulkan/fence_manager.cpp"
    "$granite/vulkan/image.cpp"
    "$granite/vulkan/indirect_layout.cpp"
    "$granite/vulkan/memory_allocator.cpp"
    "$granite/vulkan/pipeline_cache.cpp"
    "$granite/vulkan/pipeline_event.cpp"
    "$granite/vulkan/query_pool.cpp"
    "$granite/vulkan/render_pass.cpp"
    "$granite/vulkan/renderdoc_capture.cpp"
    "$granite/vulkan/rtas.cpp"
    "$granite/vulkan/sampler.cpp"
    "$granite/vulkan/semaphore.cpp"
    "$granite/vulkan/semaphore_manager.cpp"
    "$granite/vulkan/shader.cpp"
    "$granite/vulkan/texture/texture_format.cpp"
    "$granite/vulkan/wsi.cpp"
    "$granite/vulkan/wsi_pacer.cpp"
)
core_sources=(
    "$core/pyrowaveframing.cpp"
    "$core/pyrowavecompression.cpp"
    "$lz4/lz4.c"
)

# ---- Metal tree: codec/src/metal + caller files + caller patches -> $out/metal
metal_key=none
if [ $metal = 1 ]; then
    metal_tree="$out/metal"
    upstream_metal=()
    while IFS= read -r f; do upstream_metal+=("$f"); done < <(cd "$codec/metal" && find . -type f | LC_ALL=C sort)
    extra=()
    for spec in ${metal_files[@]+"${metal_files[@]}"}; do
        src="${spec%%:*}"
        [ -f "$src" ] || { echo "--metal-file: no such file: $src" >&2; exit 2; }
        extra+=("$src")
    done
    for p in ${metal_patches[@]+"${metal_patches[@]}"}; do
        [ -f "$p" ] || { echo "--metal-patch: no such file: $p" >&2; exit 2; }
    done
    metal_key="$( {
        (cd "$codec/metal" && for f in "${upstream_metal[@]}"; do printf '%s ' "$f"; shasum -a 256 < "$f"; done)
        for spec in ${metal_files[@]+"${metal_files[@]}"}; do
            src="${spec%%:*}"; printf 'file %s:%s\n' "${src##*/}" "${spec#"$src"}"
        done
        for f in ${extra[@]+"${extra[@]}"} ${metal_patches[@]+"${metal_patches[@]}"}; do shasum -a 256 < "$f"; done
        shasum -a 256 < "$script"
    } | hash_stdin )"
    if [ ! -f "$metal_tree/.prepared" ] || [ "$(cat "$metal_tree/.prepared")" != "$metal_key" ]; then
        scratch="$(mktemp -d "$out/metal.XXXXXX")"
        trap 'rm -rf "$scratch"' EXIT
        mkdir "$scratch/metal"
        (cd "$codec/metal" && tar -cf - .) | (cd "$scratch/metal" && tar -xf -)
        for spec in ${metal_files[@]+"${metal_files[@]}"}; do
            src="${spec%%:*}"
            dest=""
            [ "$src" != "$spec" ] && dest="${spec#*:}"
            case "$dest" in
                ""|*/) mkdir -p "$scratch/metal/$dest"; cp "$src" "$scratch/metal/$dest${src##*/}" ;;
                *) mkdir -p "$(dirname "$scratch/metal/$dest")"; cp "$src" "$scratch/metal/$dest" ;;
            esac
        done
        # The ceiling is $scratch's parent: if git found an enclosing repository (e.g. the app's),
        # `git apply` would silently skip every path outside the current directory.
        for p in ${metal_patches[@]+"${metal_patches[@]}"}; do
            GIT_CEILING_DIRECTORIES="$out" git -C "$scratch" apply --whitespace=nowarn --directory=metal "$p"
        done
        printf '%s\n' "$metal_key" > "$scratch/metal/.prepared"
        rm -rf "$metal_tree"
        mv "$scratch/metal" "$metal_tree"
        rm -rf "$scratch"
        trap - EXIT
    fi
    metal_sources=(
        "$metal_tree/pyrowave_common.mm"
        "$metal_tree/pyrowave_decoder.mm"
        "$metal_tree/pyrowave_encoder.mm"
        "$metal_tree/pyrowave_bitstream.cpp"
    )
    for spec in ${metal_files[@]+"${metal_files[@]}"}; do
        src="${spec%%:*}"
        dest=""
        [ "$src" != "$spec" ] && dest="${spec#*:}"
        case "$dest" in ""|*/) dest="$dest${src##*/}" ;; esac
        case "$dest" in *.mm|*.cpp) metal_sources+=("$metal_tree/$dest") ;; esac
    done
fi

key="$( {
    shasum -a 256 < "$script"
    cat "$repo/codec/src.sha256"
    hash_files "$repo" "$core"/*.h "$core"/*.cpp "$lz4"/lz4.c "$lz4"/lz4.h
    printf 'metal=%s exports=%s ios=%s tvos=%s\n' "$metal_key" "$metal_exports" "$ios_min" "$tvos_min"
} | hash_stdin )"

compile() {
    local source_file="$1"
    local object="$objects/${source_file##*/}.o"
    case "$source_file" in
        "$lz4"/*.c)
            "$clang" -x c -std=gnu11 -target "$target" -isysroot "$sysroot" -O2 -DNDEBUG \
                -fvisibility=hidden -DLZ4LIB_VISIBILITY= -c "$source_file" -o "$object" ;;
        "$core"/*)
            "$clang" -x c++ -std=c++17 -target "$target" -isysroot "$sysroot" -O2 -DNDEBUG \
                -fvisibility=hidden -fvisibility-inlines-hidden -DLZ4LIB_VISIBILITY= -I"$core" \
                -c "$source_file" -o "$object" ;;
        *)
            # Namespace volk's Vulkan pointers to avoid colliding with MoltenVK.
            "$clang" -x c++ -std=c++17 -target "$target" -isysroot "$sysroot" \
                -O2 -DNDEBUG -DVOLK_NAMESPACE -DGRANITE_SHIPPING -DGRANITE_RENDERDOC_CAPTURE \
                -DPYROWAVE_PRECISION=1 -fvisibility=hidden -fvisibility-inlines-hidden \
                ${architecture_flags[@]+"${architecture_flags[@]}"} \
                -I"$codec" -I"$codec/shaders" -I"$granite/video" -I"$granite/vulkan" -I"$granite/util" \
                -I"$granite/math" -I"$granite/application/global" -I"$granite/third_party/volk" \
                -I"$granite/third_party/renderdoc" -I"$granite/third_party/khronos/vulkan-headers/include" \
                -c "$source_file" -o "$object" ;;
    esac
}

compile_metal() {
    local source_file="$1"
    local object="$metal_objects/${source_file##*/}.o"
    local language=objective-c++
    case "$source_file" in *.cpp) language=c++ ;; esac
    "$clang" -x "$language" -std=c++17 -target "$target" -isysroot "$sysroot" \
        -O2 -DNDEBUG -fobjc-arc -fvisibility=hidden -fvisibility-inlines-hidden \
        -I"$metal_tree" -c "$source_file" -o "$object"
}

# Runs "$1" on every remaining argument, $jobs at a time; fails if any job fails.
parallel() {
    local fn="$1"; shift
    local pids=() rc=0 pid
    for item in "$@"; do
        "$fn" "$item" &
        pids+=("$!")
        if [ ${#pids[@]} -ge "$jobs" ]; then
            for pid in "${pids[@]}"; do wait "$pid" || rc=1; done
            pids=()
        fi
    done
    for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid" || rc=1; done
    return $rc
}

for sdk in "${sdks[@]}"; do
    libdir="$out/$sdk"
    if [ -s "$libdir/libpyrowave.a" ] && [ -f "$libdir/.key" ] && [ "$(cat "$libdir/.key")" = "$key" ] &&
       { [ $metal = 0 ] || [ -s "$libdir/libpyrowave-metal.a" ]; }; then
        continue
    fi
    case "$sdk" in
        appletvos|appletvsimulator) os="tvos$tvos_min" ;;
        iphoneos|iphonesimulator) os="ios$ios_min" ;;
        *) echo "Unsupported SDK: $sdk" >&2; exit 2 ;;
    esac
    architectures=(arm64)
    suffix=""
    case "$sdk" in *simulator) suffix="-simulator"; architectures+=(x86_64) ;; esac
    mkdir -p "$libdir"
    rm -f "$libdir/.key"
    scratch="$(mktemp -d "$libdir/codec.XXXXXX")"
    trap 'rm -rf "$scratch"' EXIT
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    clang="$(xcrun --sdk "$sdk" --find clang++)"
    for arch in "${architectures[@]}"; do
        target="$arch-apple-$os$suffix"
        architecture_flags=()
        # Granite's x86 math backend needs SSE4.1 (arm64 uses its NEON backend).
        [ "$arch" = x86_64 ] && architecture_flags+=(-msse4.1)
        objects="$scratch/$arch"
        mkdir "$objects"
        parallel compile "${sources[@]}" "${core_sources[@]}"
        xcrun libtool -static -o "$scratch/$arch.a" "$objects"/*.o

        if [ $metal = 1 ]; then
            metal_objects="$scratch/$arch-metal"
            mkdir "$metal_objects"
            parallel compile_metal "${metal_sources[@]}"
            # ld -r turns hidden (private extern) symbols into local ones.
            "$clang" -target "$target" -isysroot "$sysroot" -r -nostdlib \
                -o "$metal_objects/pyrowave-metal.o" "$metal_objects"/*.o
            xcrun libtool -static -o "$scratch/metal-$arch.lib" "$metal_objects/pyrowave-metal.o"
        fi
    done
    xcrun lipo -create "$scratch"/*.a -output "$scratch/libpyrowave.a"
    if [ $metal = 1 ]; then
        xcrun lipo -create "$scratch"/metal-*.lib -output "$scratch/libpyrowave-metal.a"
        if [ -n "$metal_exports" ]; then
            # Capture first so an nm failure stops the build (set -e) instead of passing the check.
            exported="$(xcrun nm -gU -j "$scratch/libpyrowave-metal.a")"
            leaked="$(printf '%s\n' "$exported" | grep -v -e "^_$metal_exports" -e ':$' -e '^$' | sort -u || true)"
            if [ -n "$leaked" ]; then
                echo "error: libpyrowave-metal.a exports symbols other than $metal_exports*:" >&2
                echo "$leaked" | head -20 >&2
                exit 1
            fi
        fi
        mv "$scratch/libpyrowave-metal.a" "$libdir/libpyrowave-metal.a"
    else
        rm -f "$libdir/libpyrowave-metal.a"
    fi
    mv "$scratch/libpyrowave.a" "$libdir/libpyrowave.a"
    printf '%s\n' "$key" > "$libdir/.key"
    rm -rf "$scratch"
    trap - EXIT
done
