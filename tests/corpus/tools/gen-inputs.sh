#!/usr/bin/env bash
# Generate the raw planar input frames the v1 corpus was encoded from (synthetic sources only,
# no third-party images). Needs ffmpeg. Output: <outdir>/<W>x<H>_<fmt>.yuv, 3 frames each:
# testsrc2, mandelbrot, full-range luma noise. 16-bit formats carry 10-bit samples (HDR10-like).
# usage: gen-inputs.sh <outdir>
set -euo pipefail
out="${1:?usage: gen-inputs.sh <outdir>}"
mkdir -p "$out"
for res in 640x360 426x258; do
    W=${res%x*} H=${res#*x}
    for fmt in yuv420p yuv444p yuv420p16le yuv444p16le; do
        f="$out/${res}_${fmt}.yuv"
        : >"$f"
        pre=""
        case $fmt in *16le) pre="format=${fmt%16le}10le," ;; esac
        for src in "testsrc2=size=${res}:rate=1" "mandelbrot=size=${res}:rate=1" \
                   "nullsrc=size=${res}:rate=1,geq=random(1)*255:128+20*random(2):128+20*random(3)"; do
            ffmpeg -v error -nostdin -f lavfi -i "$src" -frames:v 1 \
                -vf "scale=${W}:${H}:flags=lanczos,${pre}format=${fmt}" -f rawvideo - >>"$f"
        done
    done
done
