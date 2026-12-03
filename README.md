# moonlight-pyrowave

Shared [PyroWave](https://github.com/Themaister/pyrowave) client stack for the
[alantian](https://github.com/alantian) Moonlight forks: moonlight-qt, moonlight-android
and moonlight-ios. Each client consumes it as a git submodule, like
moonlight-common-c. Maintained from `alantian/moonlight-workspace`; design and evidence in
that repo's `docs/pyrowave-unified.md`.

Using PyroWave (settings, calibration, troubleshooting): **[docs/USER-GUIDE.md](docs/USER-GUIDE.md)**.

Plain C++17. `core/` has no Qt, SDL, JNI, Apple or FFmpeg dependency (checked by `tests/run.sh`).

## Layout

| Path | What |
|---|---|
| `codec/VENDOR.txt` | upstream pins (pyrowave, Granite, volk, Vulkan-Headers) with tarball sha256, patch table |
| `codec/patches/*.patch` | our patch set, applied in name order (common to all clients) |
| `codec/fetch.sh` | pinned, checksummed fetch + prune + patch; `--verify` / `--regenerate` / `--out DIR [--android]` |
| `codec/src/` | **generated** patched codec tree, committed so builds work offline; never edit by hand |
| `codec/src.sha256` | tree hash of `codec/src` (checked offline by `tests/run.sh`) |
| `codec/metal/pyrowave_metal_symbols.h` | renames the native Metal port's symbols (`pyrowave_mtl_*`) so it links next to the Vulkan library |
| `codec/volk_platform.c` | volk wrapper TU (platform surface defines for that one file) |
| `codec/scripts/` | SPIR-V bank regenerators used to produce patches 0006 / 0010 / 0021 |
| `core/pyrowaveframing.*` | frame parser: record + length-prefixed framing, partial frames, host resolution cap |
| `core/pyrowavecompression.*` | independent LZ4 detail groups (expander + encoder), gated on negotiation |
| `core/pyrowavebitrate.h`, `pyrowavebandwidth.h` | bitrate model (author's regression) and wire budget model |
| `core/pyrowavelinkpolicy.h`, `pyrowavecalibrationpolicy.h` | UDP probe grading/search, calibration targets |
| `core/pyrowavepacketlosswarning.h` | severe packet-loss warning state machine |
| `core/pyrowaveholdlastframe.h` | "Hold Last Good PyroWave Frame" policy (setting key/default, 100 ms limit) |
| `third_party/lz4/` | LZ4 v1.10.0 (BSD-2-Clause), unmodified |
| `build/pyrowave.pri` | qmake: codec sources (static-lib subproject) |
| `build/pyrowave-metal.pri` | qmake: native Metal decoder (`codec/src/metal`, ARC, symbol renaming) |
| `build/pyrowave-core.pri` | qmake: core include path + policy headers |
| `build/pyrowave-framing.pri` | qmake: framing + LZ4 sources |
| `build/Android.mk` | ndk-build: `pyrowave-shared` (codec .so, 64-bit ABIs) and `pyrowave-core` (framing + LZ4, static) |
| `build/xcode-run-script.sh` | Xcode: builds `libpyrowave.a` (Vulkan codec + core framing/LZ4) and optionally a symbol-isolated `libpyrowave-metal.a` per Apple SDK, offline from `codec/src` |
| `tests/run.sh` | host-compiler build of core + unit tests (framing, LZ4, policy vectors), then the v1 corpus |
| `tests/corpus/` | v1 codec compatibility corpus: host-encoder payloads (Vibeshine master 186f0393, canary a32b05e0 + its rate-allocation patches), expected decode hashes, Vulkan/Metal decode harness (`run.sh`; skipped without a Vulkan device), generator in `tools/` |
| `docs/USER-GUIDE.md` | **user guide**: PyroWave settings per client, link calibration, overlay, troubleshooting (linked from each client README) |
| `docs/compression.md` | LZ4 transport summary |

## How clients consume it

- **moonlight-qt** (submodule `moonlight-pyrowave/`): `pyrowave/pyrowave.pro` includes
  `build/pyrowave.pri`, `pyrowave/metal/pyrowave-metal.pro` (macOS) includes
  `build/pyrowave-metal.pri`; `app/app.pro` includes `build/pyrowave-core.pri` always and
  `build/pyrowave-framing.pri` when PyroWave is enabled; the app includes `codec/src` for
  `pyrowave.h` / `metal/pyrowave_metal.h` and `codec/metal` for the symbols header. The LZ4 license shown by `moonlight --lz4-license` comes from `third_party/lz4`.
- **moonlight-ios** (submodule `ThirdParty/moonlight-pyrowave/`): the *Prepare PyroWave* build
  phase (`BuildScripts/prepare-pyrowave.sh`) runs `build/xcode-run-script.sh --out Build/PyroWave
  --metal ...` and passes its iOS-only Metal pieces (JKGiova Apple5 decoder patch + files, the
  `pwmtl_*` bridge, `--metal-exports pwmtl_`); it keeps the MoltenVK pin itself. The app's header
  search paths are `codec/src` (`pyrowave.h`), the Vulkan headers under `codec/src/Granite`,
  `core/` and the prepared Metal tree `Build/PyroWave/metal`.
- **moonlight-android** (submodule `app/src/main/jni/moonlight-pyrowave`): `app/src/main/jni/Android.mk`
  includes `build/Android.mk`; the Vulkan renderer dlopen()s `libpyrowave-shared.so`, includes
  `pyrowave.h` via `PYROWAVE_CODEC_INCLUDES` and links `pyrowave-core` (framing parser; its exported
  `core/` include path also carries the policy headers).

Clients include core headers by bare name (`#include "pyrowaveframing.h"`).

## Update policy

- `codec/src` changes only through `codec/patches` + `codec/fetch.sh --regenerate`.
- The codec pin (today pyrowave a32b05e) moves only **within bitstream v1** (frozen upstream
  2026-10-03), and only when the v1 compatibility corpus (`tests/corpus/run.sh`: payloads from the
  host's encoders, Vibeshine master's 186f0393 and canary's a32b05e0 with its rate-allocation
  patches) decodes on Vulkan compute bit-exactly like the 186f0393 decoder built
  live on the same GPU (the recorded hashes are informational), and
  within tolerance on the fragment path and the native Metal decoder. The host (Vibeshine) does
  not have to move with us. A header/library pair must always come from one revision (the CPU
  P16 format enums changed value between 186f0393 + our old 0004 and upstream's C API 1.0).
- Behaviour-changing features stay negotiated and default off (e.g. LZ4 groups are only accepted
  when the client negotiated them; stock hosts never see a difference).
- Every change runs `tests/run.sh` (the workspace gate `tools/check-pyrowave.sh`), and each client
  build that pins the new commit.

## Licensing

The repository as a whole is distributed under the **GNU GPL v3** (`LICENSE`), like Moonlight:
the client core comes from Moonlight forks (GPLv3). Third-party components keep their own
licenses and notices: the PyroWave codec under `codec/src` is MIT (`codec/src/LICENSE`), Granite
and volk are MIT, Vulkan-Headers Apache-2.0/MIT, LZ4 BSD-2-Clause (`third_party/lz4/LICENSE`).
See `CREDITS.md` for the origin of each part.
