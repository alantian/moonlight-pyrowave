# Changelog

## Unreleased — wire-budget bitrate (backlog `pyrowave-wire-budget-bitrate`)

- Bitrate model follows Vibeshine canary 32a76865b / Nonary/moonlight-qt 8a33aefd: the Moonlight
  bitrate is the **total wire budget**, and the automatic default is the image target converted
  to a wire rate.
  - `core/pyrowavebandwidth.h`: `protected_data_capacity()`; `max_critical_parity(t, data)` sized
    to the frame's own data (still 43 for a full block at 20%); `image_bytes()` reserves only the
    parity a small frame can use; `wire_bytes()` aligns the image to 4 bytes. Critical FEC up to
    255% is handled.
  - `core/pyrowavebitrate.h`: `pyroWaveRecommendedImageKbps()` (image target, rounded up from the
    unrounded model value). `pyroWaveRecommendedKbps()` remains as an alias until the clients
    move (backlog `pyrowave-auto-bitrate-clients`).
  - `core/pyrowavecalibrationpolicy.h`: `packetLayout()` (16-byte packet rounding, 32-byte
    encryption header, 8-byte capture timestamp), `wireKbps()` (the costlier of the plain and
    encrypted layouts), `defaultWireKbps()` (capped at `PyroWaveLink::maximumKbps`);
    `qualityProbeCeiling()` and `imageCapacity()` budget for both layouts.
  - Defaults with 1392-byte packets, 20% critical FEC, 2 parity shards: 1080p60 285, 1440p60 360,
    4K60 365, 4K116 4:4:4 HDR 880, 4K120 4:4:4 HDR 910 Mbps (the host's documented table, pinned
    in `tests/test_policy.cpp`).
- Client-side arithmetic only; nothing is sent to the host. Inputs are the optional paired-host
  serverinfo fields `PyroWaveCriticalFecPercentage` / `PyroWaveMinParityShards`; without them the
  `transport_t` defaults apply.
- For a client that only bumps this submodule: calibration's `imageCapacity()` /
  `qualityProbeCeiling()` become slightly more conservative (encrypted layout + timestamp); the
  default bitrate does not change until the client calls `defaultWireKbps()`.

## Unreleased — P3a (backlog `pyrowave-shared-features`)

- `core/pyrowaveholdlastframe.h`: the "Hold Last Good PyroWave Frame" decision (from
  aixile/moonlight-ios: drop frames with missing packets for up to 100 ms after the last complete
  frame, then decode partial frames again), with the shared setting key `pyroWaveHoldLastFrame`,
  label and default (off). Used by Qt, Android and iOS; presenting stays per client.
- `core/pyrowavepacketlosswarning.h` is now used by all three clients (iOS, Android added).

## Unreleased — P2 Android (backlog `and-pyrowave-shared`)

- `build/Android.mk`: ndk-build modules `pyrowave-shared` (same sources, defines and ABIs as
  moonlight-android's former `jni/pyrowave/Android.mk`) and `pyrowave-core` (static: framing,
  LZ4 expander, LZ4; exports `core/`).
- `pyrowave-core` and the qmake / Xcode LZ4 compiles define `LZ4LIB_VISIBILITY=` so LZ4's API
  follows `-fvisibility=hidden` (unused compressors are no longer exported or kept).

## Unreleased — P1b (backlog `pyrowave-codec-v1-bump`)

- Codec: pyrowave 186f0393 -> **a32b05e** (upstream master, bitstream v1), Granite b6cffd5c ->
  53090429 (volk / Vulkan-Headers unchanged). One revision for everything: the separate Metal
  pin is gone. Clients still advertise / accept host id 186f0393 (no protocol change).
- Patches forward-ported: 0002, 0003, 0007, 0011, 0012 unchanged; 0005 (range_scale set on the
  selected view set), 0020 (merged with the new CPU decode API); 0006 / 0010 SPIR-V regenerated
  with `codec/scripts`. Dropped as superseded upstream: 0001 (encoder buffers pooled per frame
  context), 0004 (CPU P10/P16 formats; P16 enum values changed 3/4 -> 5/6). Delos 0101 moved
  from `patches/android/` into the common set (no-op on conforming drivers).
- C API 1.0: `pyrowave_encoder_encode_{cpu,gpu,gpu_scaled}_synchronous` -> `..._encode_*`.
- New gate `tests/corpus/` (run by `tests/run.sh`, skipped without a Vulkan device): 48 frozen
  frames from the host's 186f0393 encoder (640x360 / 426x258, 4:2:0 / 4:4:4, 8 / 10-in-16 bit,
  two budgets) decoded whole / reordered records / with lost records: Vulkan compute bit-exact
  to the 186f0393 decoder, fragment path and native Metal within tolerance, crafted zero-length
  duplicate block rejected on Vulkan and Metal.

## Unreleased — P2 iOS (backlog `ios-pyrowave-shared`)

- `build/xcode-run-script.sh` (was a placeholder): builds per Apple SDK, from the committed
  `codec/src` with no downloads, `libpyrowave.a` (Vulkan codec, volk namespaced, plus core
  framing + LZ4 expander + LZ4) and, with `--metal`, a prepared Metal tree plus a pre-linked,
  hidden-visibility `libpyrowave-metal.a` with an export-prefix leak check. Callers add their own
  Metal files/patches (moonlight-ios: Apple5 decoder + `pwmtl_*` bridge). Same compile flags as
  moonlight-ios's former `BuildScripts/build-pyrowave-codec.sh`. No change for qmake/Qt.

## Unreleased — P1 (backlog `pyrowave-shared-repo`)

- Repository created. No behaviour change for any client.
- Codec: pyrowave 186f0393, Granite b6cffd5c; patch set 0001–0011 copied byte for byte from
  moonlight-qt, plus 0020 capturing the C API edits moonlight-qt had made directly in its
  vendored tree, plus 0012 (Metal), plus Android's Delos Granite patch kept separately (`patches/android/`).
  `codec/fetch.sh` rebuilds `codec/src` from checksummed tarballs; the result is byte-identical
  to moonlight-qt's former `pyrowave/pyrowave` (and, with `--android`, to moonlight-android's
  vendored tree minus `eval-results/`).
- Native Metal port (`codec/src/metal`) from pyrowave a32b05e + 0012 (short-block reject), the
  symbol-renaming header and `build/pyrowave-metal.pri`, as on moonlight-qt vibe 0924e559.
- Core moved from moonlight-qt vibe 06ad674d (unchanged at 0924e559): framing (with the host resolution cap and the
  gated LZ4 group path), LZ4 v1.10.0, bitrate / bandwidth / link / calibration policy, packet
  loss warning.
- qmake glue (`build/*.pri`); Android / Xcode placeholders.
- Tests (`tests/run.sh`): framing and LZ4 vectors (well-formed, out-of-order, padding,
  length-prefixed, partial frames with and without record-start flags, host resolution cap,
  malformed / zero-length blocks, 20k-input fuzz under ASan/UBSan, LZ4 gate + corruption),
  policy vectors (golden recommended bitrates, bandwidth model, link grading/search,
  calibration, loss warning), core header self-containment, platform independence, codec tree hash.
