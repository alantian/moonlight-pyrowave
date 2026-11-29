# Changelog

## Unreleased — P2 Android (backlog `and-pyrowave-shared`)

- `build/Android.mk`: ndk-build modules `pyrowave-shared` (same sources, defines and ABIs as
  moonlight-android's former `jni/pyrowave/Android.mk`) and `pyrowave-core` (static: framing,
  LZ4 expander, LZ4; exports `core/`).
- `codec/src-android`: the Android-only Delos patch (`patches/android/0101`) as a generated,
  verified overlay (`fetch.sh --verify` / `--regenerate`) instead of a build-time patch step.
  `codec/src` is unchanged.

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
