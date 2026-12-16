# Changelog

## Unreleased — PyroWave GPU boost for desktop (backlog `pyrowave-device-keep-warm`)

- Codec patch `0022-device-keep-warm` (from MoreOrLessSoftware/moonlight-qt 55647507 + 488a4245,
  re-implemented from its declaration): C API `pyrowave_device_keep_warm(device, bytes)` submits one
  fill of a device-local buffer on the codecs' queue and flushes it, so a client can keep a GPU that
  powers down after a few ms idle from starting each decode slowly (MLX measured a Radeon 760M at
  4K: decode 3.0 -> 2.6 ms at 75-99 fps, 4.15 -> 3.8 ms at 60-74 fps, ~1 W, with a 4 MiB fill after
  5 ms without a submission). Not with a command buffer set; not concurrent with other device calls.
  After 8 jobs without a codec call in between it moves to the next Granite frame context, so a
  stream that stopped sending frames cannot grow one context without bound. Opt-in per client
  (moonlight-qt "PyroWave GPU boost"); no codec state, bitstream or output change.
- `tests/corpus/run.sh` check 6: every stream and mode decoded on the compute path with 20 keep-warm
  jobs before each frame and 3 between push and decode is bit-exact to the plain decode; the call
  rejects a null device, 0 bytes and a device with a command buffer set.

## Unreleased — clients adopt the wire-budget default (backlog `pyrowave-auto-bitrate-clients`)

- `docs/USER-GUIDE.md`: the PyroWave bitrate is the total wire budget; the default is the author's
  image recommendation as a wire rate (`defaultWireKbps()`: 1080p60 285, 1440p60 360, 4K60
  365 Mbps), never below 200 Mbps. Qt applies it as its automatic bitrate (fine-tuned at stream
  start for the host's FEC fields and the route's packet size); Android and iOS/tvOS raise the
  bitrate to at least it when PyroWave is chosen. No core change: the clients call the existing
  `defaultWireKbps()` / `pyroWaveRecommendedImageKbps()`; Qt no longer uses the
  `pyroWaveRecommendedKbps()` alias.

## Unreleased — skip empty 4:4:4 detail bands (backlog `pyrowave-skip-empty-detail-bands`)

- Codec patch `0021-decoder-skip-empty-detail-bands` (Nonary/moonlight-qt 0d3d22ea + 5ffc1f4a,
  Chase Payne): on the Vulkan compute path with 4:4:4, a component whose three finest detail
  bands have no records on two consecutive frames skips its level-0 dequant dispatches, and the
  final iDWT supplies the zero detail coefficients (`idwt.comp` specialization constant 2,
  `LowpassOnly`). A change in the set of such components falls back to ordinary reconstruction
  for that frame. 4:2:0, the fragment path and the native Metal decoder are unchanged.
  Decoder-internal: no negotiation, no wire change, decoded output identical.
- The six idwt variants (four SPIR-V programs) were recompiled with the new
  `codec/scripts/regenerate-pyrowave-idwt.py` (glslangValidator + spirv-opt -O + spirv-val); every
  other program keeps its bytes. Control: run on the unpatched `idwt.comp` the helper reproduces
  slangmosh's programs word for word except the SPIR-V generator id.
- `tests/corpus/run.sh`: new check 5 replays each 4:4:4 stream's frozen frames as
  `f00 f00 f02 f02 f01 f02 f02 f00`, which takes the fast path (component masks 6 and 7) and
  falls back on every change; the sequence must be bit-exact to the same frames decoded one by
  one (fresh decoders never take the fast path) and to the 186f0393 reference decoder.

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

## Unreleased — Vibeshine canary host pin (backlog `pyrowave-vibeshine-canary-pin`)

- Vibeshine canary moved its vendored codec 186f0393 -> a32b05e0 / Granite 53090429 (the shared
  pin) and added two encoder-only rate-allocation patches; master still vendors 186f0393. Both
  keep advertising bitstream id 186f0393, now a compatibility id for frozen v1. No codec pin
  move, no patch change, no wire change: `codec/src` is untouched.
- `tests/corpus/v1-a32b05e0-vibeshine` (+ `.expected.txt`): second frozen set, 48 frames from the
  canary encoder (a32b05e + `tests/corpus/tools/host-vibeshine-canary`, the host's two shader
  source changes re-applied by reading and recompiled with `tools/recompile-program.py`), same
  inputs and budgets as `v1-186f0393`. Encoded on Mesa lavapipe (subgroup 16), see the expected
  file's header. `tests/corpus/run.sh` gates both sets with the same checks (compute bit-exact
  to the live 186f0393 decoder, fragment / Metal within tolerance) and reports per set.
- `tests/corpus/tools/gen-corpus.sh <tree> <scratch> [<set>]` generates either set (sha256sum or
  shasum; `git apply` no longer skips the host patch inside an enclosing repository).
- `tests/corpus/tools/host-vibeshine-canary/encoder-sources.txt`: git blob ids of the 11 encoder
  source files the set was encoded from (all identical to canary 63f1fcbd2's vendored files); the
  workspace's `tools/pyrowave-pin-check.sh` reports when the host encoder moves away from them.
- `codec/VENDOR.txt`: host pin per Vibeshine branch (master 186f0393, canary a32b05e0); the stale
  "until the v1-family allowlist lands" sentence is gone (common-c accepts both ids).
- Reviewed Nonary/moonlight-qt `pyrowave/patches/v1/01-native-integration` and
  `02-shader-sources` (533deea3): every decoder-side hunk is already in `codec/patches`
  (0002, 0003, 0005, 0006, 0007, 0010, 0011, 0020); nothing to take. Vibeshine canary's own 01
  patch adds host-side DMA-BUF import handling in Granite (capture import, not used by clients).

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
