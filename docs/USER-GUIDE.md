# PyroWave user guide

This guide covers PyroWave in the alantian Moonlight clients:
[moonlight-qt](https://github.com/alantian/moonlight-qt) (PC: Windows, macOS, Linux),
[moonlight-android](https://github.com/alantian/moonlight-android) and
[moonlight-ios](https://github.com/alantian/moonlight-ios) (iPhone, iPad, Apple TV). All three
use the same codec, framing and link policy from this repository, so they behave the same. Labels
in **bold** are the exact setting names each app shows.

- [What PyroWave is](#what-pyrowave-is)
- [Host requirements](#host-requirements)
- [Client requirements](#client-requirements)
- [Turning it on](#turning-it-on)
- [Settings](#settings)
- [Link calibration](#link-calibration)
- [Overlay and warnings](#overlay-and-warnings)
- [Troubleshooting](#troubleshooting)
- [Hosts without PyroWave (stock Sunshine, GFE)](#hosts-without-pyrowave-stock-sunshine-gfe)

## What PyroWave is

[PyroWave](https://github.com/Themaister/pyrowave) is a GPU wavelet codec by Themaister. Every
frame is coded on its own (intra-only). Encoding and decoding take well under a millisecond, and
there are no keyframes. A lost packet blurs some detail in that one frame. It never corrupts the
frames after it, and the client never has to wait for a keyframe.

The cost is bandwidth. A clean picture needs a few hundred Mbps on the wire: about 285 Mbps at
1080p60 (360 Mbps at 1440p60, 365 Mbps at 4K60), and more for higher frame rates, 4:4:4 or HDR.

**Use it** on a wired LAN (gigabit Ethernet or faster, both ends wired) when you want the lowest
latency and no keyframe hitches.
**Don't use it** over Wi-Fi, over the internet, or on a link that is already busy. H.264, HEVC
and AV1 give a better picture per Mbps there.

PyroWave is never chosen automatically. You pick it as the codec, and the client uses it only
with a host that offers it.

## Host requirements

- **[Vibeshine](https://github.com/Nonary/vibeshine)** (a Sunshine fork). Stock Sunshine and
  GeForce Experience don't support PyroWave (see the
  [last section](#hosts-without-pyrowave-stock-sunshine-gfe)).
- Vibeshine's `pyrowave` setting is `enabled` (the default). The host advertises PyroWave only
  when its GPU can run the PyroWave Vulkan encoder. This works on Windows and on Linux; NvFBC
  capture on Linux is not supported.
- Optional host setting `pyrowave_critical_fec_percentage` (default 20) protects the coarse part
  of each frame. `fec_percentage` does not apply to PyroWave.
- Link calibration needs a Vibeshine version with the UDP bandwidth test. The host advertises it
  as `PyroWaveUdpProbeVersion` plus the wire-budget, handshake and burst versions. Older
  Vibeshine builds can still stream PyroWave, but can't be calibrated.

A client uses PyroWave only when the host advertises it unambiguously: a PyroWave key in its
paired `/serverinfo`, or a PyroWave codec bit that stock Sunshine doesn't use. The RTSP DESCRIBE
must also carry the PyroWave markers. This matters because stock Sunshine reuses one of
PyroWave's codec bits for MPEG-2.

## Client requirements

| Client | Decoder | Needs | 10-bit HDR | 4:4:4 |
|---|---|---|---|---|
| PC — Windows | Vulkan compute, shown through D3D11 | the x64 build (not arm64) and a Vulkan GPU driver (GPU decoding only; the software-decoding preference is ignored for PyroWave) | yes | yes |
| PC — Linux | Vulkan, shown with libplacebo | an x86_64 build with libplacebo (the AppImage) and a Vulkan GPU driver; GPU readback and upload may limit the frame rate | yes | yes |
| PC — macOS | native Metal on Apple silicon (MoltenVK is not loaded); MoltenVK (Vulkan on Metal) on other Macs or with the environment variable `PYROWAVE_MOLTENVK=1` | macOS with Metal | yes | yes |
| Android | Vulkan renderer (always used for PyroWave, whatever **Video renderer** says) | Android 10+, a 64-bit device, Vulkan 1.1 with subgroup size control, synchronization2 and timeline semaphores | yes | yes, where the GPU can create the 4:4:4 decoder (checked when the setting is on) |
| iPhone / iPad / Apple TV | native Metal (Apple5 GPU family: A12 or later); otherwise Vulkan via MoltenVK with CPU readback | the Metal decoder for HDR and 4:4:4; the MoltenVK fallback is 8-bit 4:2:0 only | yes, with the Metal decoder and an HDR10 display | yes, with the Metal decoder |

Steam Link and Windows arm64 builds have no PyroWave. If the device can't decode PyroWave, the client says so and uses a standard codec (PC: "This
PC's GPU driver can't decode PyroWave. Using a standard video codec instead."; Android: "This
device can't decode PyroWave. It needs Vulkan 1.1 …"). On iPhone, iPad and Apple TV the stream
silently uses the standard codec and bitrate; the log says why.

Use wired Ethernet on the client too. That includes a USB Ethernet adapter on phones, tablets
and laptops.

## Turning it on

| Client | Where | What to choose |
|---|---|---|
| PC | Settings → **Video codec** | **PyroWave (wired LAN, experimental)**. Listed once a paired host advertises PyroWave, and kept while selected. |
| Android | Settings → Advanced Settings → **Change codec settings** | **PyroWave (wired LAN, experimental)** |
| iPhone / iPad | in-app Settings → **Preferred Codec** | **PyroWave** (segment before *Auto*) |
| Apple TV | system Settings → Apps → Moonlight → **Preferred Codec** | **PyroWave** |

Then set the bitrate (next section) and start or reconnect the stream.

## Settings

The PyroWave-only settings on the PC appear when **Video codec** is PyroWave. On Android and Apple TV
they are always listed. On iPhone and iPad they are always listed but greyed out until **Preferred
Codec** is PyroWave.

| Setting | PC (Qt) | Android | iPhone / iPad | Apple TV | Default | What it does |
|---|---|---|---|---|---|---|
| Codec | **Video codec** → PyroWave | **Change codec settings** → PyroWave | **Preferred Codec** → PyroWave | **Preferred Codec** → PyroWave | off (Automatic / Auto) | Turns PyroWave on; see above. |
| Bitrate | **Video bitrate** (the regular slider; 5–3000 Mbps in 5 Mbps steps while PyroWave is selected) | **Video bitrate** (the regular slider; 5–3000 Mbps in 5 Mbps steps while PyroWave is selected) | **Bitrate** (the regular slider; 5–3000 Mbps while PyroWave is selected) | **Bitrate** (the regular list, *Basic Configuration*; entries marked "(PyroWave)", 600–3000 Mbps, apply only with PyroWave) | The PyroWave default: the codec author's image recommendation for the resolution, frame rate, 4:4:4 and HDR plus critical FEC, packet headers, audio and control (1080p60 285, 1440p60 360, 4K60 365 Mbps), never below 200 Mbps. PC: shown as **Use Default (… Mbps)** and, while it is unchanged, fine-tuned at stream start for the host's FEC setting and the route's packet size; Android, iOS/tvOS: your bitrate, raised to at least the PyroWave default when you choose PyroWave (Apple TV: the list entry at or above it) | The **total wire budget** of the stream, including FEC, packet headers, audio and control. The host reserves audio, control, critical FEC and packet headers and gives the encoder the rest. There is one bitrate setting for every codec; no client has a separate PyroWave bitrate. PyroWave needs at least 200 Mbps: below that the picture loses detail, and the clients say so in Settings and when the stream starts ("PyroWave is set to *N* Mbps. It needs at least 200 Mbps; below that the picture loses detail."). Choosing PyroWave raises a lower bitrate to the PyroWave default; a bitrate you set yourself or by calibration is kept; switching back to another codec resets the bitrate to the default for the resolution and frame rate (Apple TV: the next time Moonlight opens or starts a stream). |
| Frame pace | **Packet speed (Mbps)**, 0–9999; **Automatic** = 0 | set by calibration, per host | set by calibration, per host | set by calibration, per host | Automatic (0) | How fast each frame is sent (the burst rate), separate from the bitrate. A lower pace reduces loss bursts that make the picture shimmer. The host caps it at its link speed and raises it if needed to carry the bitrate. On the PC you can type it, and applying a calibration result fills it in. On the other clients only calibration sets it (**Forget Calibration** clears it). |
| Hold last good frame | **Hold Last Good PyroWave Frame** (checkbox below **Packet speed (Mbps)**) | **Hold Last Good PyroWave Frame** (Advanced Settings, under *PyroWave late frames*) | **Hold Last Good PyroWave Frame** (No / Yes) | **Hold Last Good PyroWave Frame** | off | When a frame arrives with packets missing, keeps the last complete frame on screen instead of a damaged one. If loss continues, partial frames are decoded again after about 100 ms, so motion never freezes for longer. On Android, frames cut short by *PyroWave late frames* are not held. |
| Late frames | — | **PyroWave late frames**: *Off (show late frames late)*, *Sharper (cut fewer frames)*, *Balanced (Recommended)*, *Smoother (cut more frames, more blur)* | — | — | Balanced | Android only, and only with **Video frame pacing** = *Sync to host frame timing*. A frame still arriving when it should be shown is cut short and shown with what has arrived (a little blurred) instead of a refresh late. |
| HDR | **Enable HDR** | **Enable HDR (Experimental)** | **HDR (Beta)** | **Request HDR Video** | off | The general HDR setting also asks for 10-bit PyroWave when the decoder and display support it. |
| 4:4:4 | **Enable YUV 4:4:4** | **YUV 4:4:4 (PyroWave)** (Advanced Settings) | **YUV 4:4:4 (PyroWave)** | **YUV 4:4:4 (PyroWave)** | off | Full-resolution chroma; needs more bitrate. If the host has no PyroWave 4:4:4 the stream uses 4:2:0 (PC and Android warn "Your host PC doesn't support YUV 4:4:4 streaming."). On Android, if the device can't decode it, the stream uses 4:2:0 and warns "This device can't decode PyroWave 4:4:4. The stream will use 4:2:0." On iOS/tvOS it needs the Metal decoder: otherwise the stream uses 4:2:0 and warns "PyroWave YUV 4:4:4 isn't available with this device's PyroWave decoder. Using 4:2:0." |
| Windows receive buffers | **Fix it** / **Copy command**, shown below the codec on Windows when the network adapter's receive buffer is too small | — | — | — | — | Raises the adapter's receive buffers to its maximum (asks for administrator permission and briefly restarts the adapter). Small buffers overflow on PyroWave bursts, so frames lose detail and still images shimmer. |

The *Hold Last Good PyroWave Frame* setting uses the same name and default (off) on every
client, and the same stored key, `pyroWaveHoldLastFrame`.

**Wired link hint (automatic).** When the client is on wired Ethernet, it tells the host its
link speed (`pyrowaveLinkMbps`). The host then paces frames to fit that
link even without calibration. The PC also warns at launch when the bitrate is higher than the
host's or the PC's wired link can carry: "PyroWave is set to … Mbps, but the host's … Mbps wired
link carries at most … Mbps including FEC and headers. Lower the bitrate or run calibration."

## Link calibration

Calibration measures what the network between the host and this device delivers without loss.
The host sends real UDP traffic at your bitrate and frame rate. The client then searches for the
fastest frame pace with no packet loss. It takes about a minute and briefly uses the full link.
Nothing runs on its own; you start it.

Calibration needs a paired, online, **idle** host: end any stream on it first. The host must also
support the UDP bandwidth test. A PyroWave host without that test gets an explanation instead of
the test: "PyroWave streaming is available on *host*. To calibrate, use a host version that
supports UDP bandwidth testing." A host that is streaming gets: "The host is busy. Finish the
active stream before calibrating."

### PC (Qt)

Settings → (Video codec = PyroWave) → **Calibrate PyroWave…**. The dialog has two steps:

1. **1 of 2 · Connection & quality**: pick the **Host** and a quality target, then press
   **Test bandwidth**.
   - **Minimum**: half the codec author's recommended image bitrate.
   - **Recommended**: the author's recommended bitrate for each format.
   - **Moderate**: about 60% of the link speed, never below Recommended.
   - **Maximum**: the highest tested bitrate that the connection and this device can sustain,
     with network headroom.

   The dialog shows **Measured budget: … Mbps · Target needs: … Mbps including overhead**.
2. **Test decoder →**: **2 of 2 · Decoder stress test**. This decodes test frames for 4K, 1440p,
   1080p and 720p (Linux also 800p), each in 4:2:0 and 4:4:4, SDR (8-bit) and HDR (10-bit). It
   grades each result: *Any display*, *VRR · Smooth*, *Needs VRR*, *Reduced quality*,
   *Low quality*, *Can't keep up*, *No HDR display*. **About results** explains the grades.

Choose a result to apply it. Applying sets the codec to PyroWave and sets the resolution, 4:4:4,
HDR, **Video bitrate** and **Packet speed (Mbps)** from that result. Automatic bitrate is turned
off, so the calibrated bitrate stays. The PC keeps one pace for all hosts.

### Android, iPhone, iPad, Apple TV

Long-press the host (Android: the PC's context menu) → **Calibrate PyroWave Link**. The entry
appears only for hosts that advertise PyroWave.

1. The intro shows what is tested. It uses your frame rate and, while PyroWave is the chosen
   codec, your bitrate (Android: **Video bitrate**; iOS/tvOS: **Bitrate**). With another codec
   chosen it tests at 200 Mbps, because the bitrate is sized for that codec then. If the host was calibrated before, the
   intro also shows the saved result. Press **Start**, or **Forget Calibration** to drop the
   saved pace.
2. **Calibrating PyroWave Link** shows progress (**Stop** cancels).
3. **PyroWave Link Calibrated** shows the result, for example "*host* → this device: confirmed
   *M* Mbps including FEC (…). Frame pacing: *N* Mbps confirmed on this *L* Mbps path. …". Later
   PyroWave streams to this host ask it to pace frames at that speed, and the next calibration
   intro shows the saved summary ("Calibrated frame pace *N* Mbps …"). If your bitrate (Android:
   **Video bitrate**; iOS/tvOS: **Bitrate**) is above the confirmed budget, the result
   also tells you the highest safe value.

The pace is stored **per host** on these clients. Calibration doesn't change your bitrate there;
lower it yourself if the result says so.

If neither end reports a wired link speed (no `PyroWaveHostLinkMbps` from the host, and this
device isn't on Ethernet), calibration can measure the budget but not the frame pace.

## Overlay and warnings

| What | PC | Android | iPhone / iPad / Apple TV |
|---|---|---|---|
| Codec line | **Show performance stats while streaming** → `Video stream: … (Codec: PyroWave)`. 10-bit and 4:4:4 streams show as `PyroWave 4:4:4`, `PyroWave 10-bit HDR`, `PyroWave 10-bit SDR 4:4:4`, … | **Show performance stats while streaming** → `Decoder: PyroWave · <renderer>`; a 4:4:4 stream shows `Decoder: PyroWave 4:4:4 · <renderer>` | **Statistics Overlay** → `Video stream: … (Codec: PyroWave)` (same variants as PC) |
| Damaged frames | not in the overlay. The log at the end of the session counts rejected, partial, stale and held frames. | — | `PyroWave frames with missing packets: n/m` |
| Severe packet-loss warning | shown when **Show connection quality warnings** is on (default on) | shown unless **Disable warning messages** is on | shown while the Statistics Overlay is off, like the stock connection warnings |

`Frames dropped by your network connection` can stay at 0% while PyroWave shimmers. A frame with
missing packets still decodes (blurred where detail was lost) and counts as received.

**Severe packet-loss warning.** All clients use the same rule and wording. They count the
PyroWave video packets that were lost and not recovered by FEC, over 3-second windows. When 30%
are lost in one window, or 15% in two windows in a row, the client shows:

> Severe packet loss detected
> Reduce bitrate to prevent shimmering

It clears once loss falls to 5% or less. It appears alongside the stock "Slow connection to PC /
Reduce your bitrate" warning, never in place of it.

## Troubleshooting

| Symptom | What to do |
|---|---|
| PyroWave isn't in the PC's codec list | No paired host has advertised PyroWave yet: pair with a Vibeshine host (its `pyrowave` setting enabled) and let it come online. The build must have PyroWave: Windows x64, macOS or the Linux x86_64 AppImage (not Steam Link or Windows arm64). |
| "Your host PC doesn't support PyroWave …" | The host is stock Sunshine / GFE, Vibeshine with `pyrowave = disabled`, or a host GPU that can't run the encoder. The stream uses a standard codec. |
| "… can't decode PyroWave …" | The client GPU or driver lacks the Vulkan features listed [above](#client-requirements) (Android: Android 10+, 64-bit). Update the GPU driver or use another codec. |
| Fine detail or text shimmers; *frames with missing packets* rises; the severe-loss warning shows | Packets are being lost. Lower the bitrate, run [calibration](#link-calibration), or on the PC lower **Packet speed (Mbps)**. Use wired Ethernet at both ends. On Windows, press **Fix it** if the receive-buffer warning shows. Optionally turn on **Hold Last Good PyroWave Frame** to hide short loss bursts. |
| Stutter at high resolution / frame rate | The device can't decode fast enough. On the PC, run the decoder step of calibration: it lowers the bitrate until the device keeps up, or marks the format *Can't keep up*. Lower the resolution, frame rate or bitrate. On Linux, readback/upload can limit the frame rate. On Android, try **PyroWave late frames** = *Smoother*. |
| Launch warning that the bitrate exceeds the wired link (PC) | Lower **Video bitrate** below the link figure shown, or calibrate. |
| "The host is sending PyroWave video at a size this … decode" | The host limits the stream resolution (Sunshine's `max_stream_resolution`). The clients follow such a cap, and this message means they couldn't. Lower the streaming resolution to the host's limit, or raise the limit on the host. |
| Calibrate entry missing, or it explains instead of testing | The host doesn't advertise PyroWave or the UDP test, is offline or unpaired, or is streaming. See [Link calibration](#link-calibration). |
| "Measured … Mbps, but frame pacing cannot be calibrated …" | Neither end knows its wired link speed. Connect at least one end by Ethernet. |
| No 4:4:4 or HDR on iPhone / iPad / Apple TV | The device uses the MoltenVK fallback (GPU older than A12), which is 8-bit 4:2:0. HDR also needs an HDR10 display. |
| Apple TV: streams fail after installing an older build | Builds without PyroWave don't know that **Preferred Codec** value. Pick another codec in Settings. |
| Logs | PC: Moonlight's log records "PyroWave decoding …", the pacing hints and per-session frame counts. Android/iOS: the app log. Attach it when you report a problem; remove host names and addresses first. |

## Hosts without PyroWave (stock Sunshine, GFE)

Nothing changes for hosts that don't advertise PyroWave unambiguously. The clients never offer
PyroWave to them, never send PyroWave-specific negotiation, and never read stock Sunshine's
MPEG-2 codec bit as PyroWave.

- **PC:** if PyroWave is selected, the launch warns "Your host PC doesn't support PyroWave. Using
  a standard video codec instead." The stream uses the stock default bitrate for its resolution
  and frame rate, not the PyroWave-sized one (custom and calibrated values included).
- **Android:** the stream shows "Your host PC doesn't support PyroWave (it needs Vibeshine). The
  stream will use another codec." Like the PC, it uses the stock default bitrate for the
  resolution and frame rate, not the PyroWave-sized **Video bitrate**.
- **iPhone / iPad / Apple TV:** the stream uses the standard codec at the stock default bitrate
  for the resolution and frame rate, not the PyroWave-sized **Bitrate**. The same happens when a
  host advertises PyroWave but doesn't confirm it during the RTSP handshake.
- Calibration is offered only to hosts that advertise PyroWave. Hold-last-frame, the
  packet-loss warning and the link hint act only on PyroWave streams.

---

Availability: **Hold Last Good PyroWave Frame** and the severe packet-loss warning are on every
client (shared policy `core/pyrowaveholdlastframe.h`), starting with the releases after qt
v6.2.0-vibe.4, android v12.2-vibe.2 and ios v9.0.2-vibe.3.

Sources: the settings and texts above come from each client's `vibe` branch (Qt
`app/gui/SettingsView.qml`, `app/settings/streamingpreferences.*`; Android
`res/xml/preferences.xml`, `res/values/strings.xml`, `PyroWaveCalibrationDialog`; iOS
`SettingsViewController.m`, `Moonlight TV/Settings.bundle`, `PyroWaveCalibrationAlert.m`) and
the shared policies in `core/` (`pyrowavepacketlosswarning.h`, `pyrowaveholdlastframe.h`,
`pyrowavebitrate.h`). Wire protocol: Vibeshine `docs/pyrowave-protocol.md`.
