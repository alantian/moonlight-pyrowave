// Policy vectors: bitrate model, wire bandwidth model, link (UDP probe) policy, calibration
// policy, packet-loss warning. Golden numbers pin today's behaviour (codec regression table,
// eval-results/, unchanged 186f0393 -> a32b05e); a change must be deliberate and shows up here.
#include "pyrowavebandwidth.h"
#include "pyrowavebitrate.h"
#include "pyrowavecalibrationpolicy.h"
#include "pyrowaveholdlastframe.h"
#include "pyrowavelinkpolicy.h"
#include "pyrowavepacketlosswarning.h"
#include "testing.h"

namespace bw = pyrowave::bandwidth;

TEST(bitrate_recommended_golden)
{
    // Width, height, fps, 4:4:4, HDR -> recommended image kbps (35 dB, rounded up to 5 Mbps).
    struct V { int w, h, fps; bool c444, hdr; int kbps; };
    const V vectors[] = {
        {1280, 720, 60, false, false, 140000},
        {1920, 1080, 60, false, false, 225000},
        {1920, 1080, 120, false, false, 445000},
        {1920, 1080, 60, true, false, 270000},
        {1920, 1080, 60, false, true, 265000},
        {2560, 1440, 144, false, false, 695000},
        {3840, 2160, 60, false, false, 295000},
        {3840, 2160, 60, true, true, 380000},
        {640, 360, 60, false, false, 140000},
        {7680, 4320, 30, false, false, 150000},
    };
    for (const auto& v : vectors) {
        const int kbps = pyroWaveRecommendedImageKbps(v.w, v.h, v.fps, v.c444, v.hdr);
        // The former name stays as an alias until the clients move.
        CHECK_EQ(pyroWaveRecommendedKbps(v.w, v.h, v.fps, v.c444, v.hdr), kbps);
        if (kbps != v.kbps) {
            std::fprintf(stderr, "  golden %dx%d@%d 444=%d hdr=%d: %d\n", v.w, v.h, v.fps, v.c444, v.hdr, kbps);
        }
        CHECK_EQ(kbps, v.kbps);
        CHECK_EQ(kbps % 5000, 0);
    }
}

TEST(bitrate_model_properties)
{
    const int base = pyroWaveRecommendedImageKbps(1920, 1080, 60, false, false);
    CHECK(base > 0);
    CHECK(pyroWaveRecommendedImageKbps(1920, 1080, 120, false, false) > base);
    CHECK(pyroWaveRecommendedImageKbps(1920, 1080, 60, true, false) > base);
    CHECK(pyroWaveRecommendedImageKbps(3840, 2160, 60, false, false) > base);
    CHECK(pyroWaveKbpsForQuality(1920, 1080, 60, false, true, 35) ==
          pyroWaveKbpsForQuality(1920, 1080, 60, false, false, 35) * 1.2);
    // Out-of-range resolutions clamp to the regression's 720p..4K ends.
    CHECK(pyroWaveRegressionMbits(640, 360, 60, false, 35) == pyroWaveRegressionMbits(1280, 720, 60, false, 35));
    CHECK(pyroWaveRegressionMbits(7680, 4320, 60, false, 35) == pyroWaveRegressionMbits(3840, 2160, 60, false, 35));
    // Quality <-> bitrate are inverse inside the regression's range, monotonic outside.
    for (double db = PYROWAVE_REGRESSION_MIN_PSNR_HVS_M_H; db <= PYROWAVE_REGRESSION_MAX_PSNR_HVS_M_H; db += 0.25) {
        const double kbps = pyroWaveKbpsForQuality(2560, 1440, 120, false, false, db);
        CHECK_NEAR(pyroWaveQualityDb(2560, 1440, 120, false, false, kbps), db, 1e-6);
    }
    const double floorKbps = pyroWaveKbpsForQuality(1920, 1080, 60, false, false, PYROWAVE_REGRESSION_MIN_PSNR_HVS_M_H);
    CHECK(pyroWaveQualityDb(1920, 1080, 60, false, false, floorKbps / 2) < PYROWAVE_REGRESSION_MIN_PSNR_HVS_M_H);
    CHECK(pyroWaveQualityDb(1920, 1080, 60, false, false, 0) >= 0);
    CHECK(pyroWaveQualityDb(1920, 1080, 60, false, false, 1e9) == PYROWAVE_REGRESSION_MAX_PSNR_HVS_M_H);
}

TEST(bandwidth_model)
{
    const bw::transport_t t;  // 1392-byte packets, 20% critical FEC, 2 parity minimum
    CHECK_EQ(bw::max_critical_parity(t), size_t(43));
    bw::transport_t noFec = t;
    noFec.critical_fec_percentage = 0;
    CHECK_EQ(bw::max_critical_parity(noFec), size_t(0));
    // image -> wire -> image never loses image bytes; wire carries the overheads.
    for (size_t image : {size_t(1000), size_t(100000), size_t(1041664), size_t(4000000)}) {
        const size_t wire = bw::wire_bytes(image, t);
        CHECK(wire > image);
        CHECK(bw::image_bytes(wire, t) >= image);
        CHECK_EQ(bw::image_bytes(wire, t) % 4, size_t(0));
    }
    CHECK_EQ(bw::wire_bytes(0, t), size_t(0));
    CHECK_EQ(bw::image_bytes(1000, t), size_t(0));
    // total <-> image kbps include audio/control and stay consistent.
    const double total = bw::total_kbps(500000, 60, t);
    CHECK(total > 500000 + bw::audio_control_kbps);
    CHECK(bw::image_kbps(total, 60, t) >= 500000 - 1);
    CHECK(bw::image_kbps(bw::audio_control_kbps, 60, t) == 0);
    CHECK(bw::total_kbps(0, 60, t) == 0);
    CHECK(bw::total_kbps(1000, 0, t) == 0);
    // Pacing: the slower known endpoint; 1 ms whole-packet quantization never exceeds the link.
    CHECK_EQ(bw::pacing_link_bps(1000, 2500), uint64_t(1000));
    CHECK_EQ(bw::pacing_link_bps(0, 2500), uint64_t(2500));
    const double paced = bw::paced_link_mbps(1000.0, t);
    CHECK_NEAR(paced, 988.848, 1e-9);  // 81 packets of 1526 wire bytes per ms
    CHECK(bw::wire_ms(1e6, 0, 1000) == INFINITY);
}

// Host tests/unit/test_pyrowave_policy.cpp (vibeshine 32a76865b),
// RecommendationReservesOnlyParityThatTheSenderCanUse: the budget reserves exactly the
// largest critical parity the sender can use for a frame of that many data packets.
TEST(bandwidth_reserves_only_feasible_parity)
{
    const int packetSize = 1392;
    const size_t shard = 1376;
    // The host's parity_shards().
    const auto parityShards = [](size_t data, int rate, size_t minimum) {
        return rate <= 0 ? size_t(0) : (std::max)((data * size_t(rate) + 99) / 100, minimum);
    };
    for (int rate : {0, 1, 20, 100, 101, 255}) {
        for (size_t minimum : {size_t(2), size_t(10), size_t(254), size_t(255)}) {
            const bw::transport_t transport {packetSize, rate, minimum};
            size_t worstParity = 0;
            bool ok = true;
            for (size_t data = 1; data <= 300 && ok; ++data) {
                const size_t parity = parityShards(data, rate, minimum);
                if (data + parity <= 255) worstParity = (std::max)(worstParity, parity);
                const size_t image = data * shard - bw::frame_header;
                const size_t wire = (data + worstParity) * (packetSize + bw::wire_overhead);
                ok = bw::wire_bytes(image, transport) == wire &&
                     bw::image_bytes(wire, transport) == image &&
                     bw::image_bytes(wire - 1, transport) < image;
                if (!ok) std::fprintf(stderr, "  fec=%d min=%zu data=%zu\n", rate, minimum, data);
            }
            CHECK(ok);
        }
    }
    const bw::transport_t t;
    // The critical prefix and its parity share one 255-shard block.
    CHECK_EQ(bw::protected_data_capacity(255, t), size_t(212));
    CHECK_EQ(bw::protected_data_capacity(1000, t), size_t(212));
    CHECK_EQ(bw::protected_data_capacity(2, t), size_t(0));
    CHECK_EQ(bw::protected_data_capacity(12, t), size_t(10));
    CHECK_EQ(bw::max_critical_parity(t, 10), size_t(2));
    CHECK_EQ(bw::max_critical_parity(t, 109), size_t(22));
    CHECK_EQ(bw::max_critical_parity(t, 0), size_t(0));
    // Host StableFrameBudgetLeavesCadenceSavingsForFec: 400 Mbps for 4 ms fits 131 packets,
    // 109 data plus 22 critical parity (was 143096 bytes with the full 43-parity reserve).
    CHECK_EQ(bw::image_bytes(400000000 / 8 * 4 / 1000, t), 109 * shard - bw::frame_header);
    // The image size is aligned to codec words before it is packed.
    CHECK_EQ(bw::wire_bytes(shard - bw::frame_header - 3, t), bw::wire_bytes(shard - bw::frame_header, t));
    CHECK(bw::wire_bytes(shard - bw::frame_header + 1, t) > bw::wire_bytes(shard - bw::frame_header, t));
}

// Nonary tests/pyrowave/tst_pyrowavelinkpolicy.cpp (8a33aefd): budget inversion for all
// supported packet sizes, FEC settings (the host accepts up to 255%) and frame rates.
TEST(bandwidth_budget_inversion)
{
    for (int packet : {256, 1024, 1392}) for (int fec : {0, 20, 50, 100, 101, 255})
        for (int fps : {30, 60, 120, 240}) for (int image : {5000, 100000, 765000, 2000000}) {
            const bw::transport_t t {packet, fec, 2, 0};
            const double wire = bw::total_kbps(image, fps, t);
            CHECK(wire > image);
            CHECK(bw::image_kbps(wire + 0.001, fps, t) >= image - 1);
        }
    const bw::transport_t t;
    CHECK(bw::total_kbps(765000, 120, t) > 850000);
    CHECK(bw::image_kbps(765000, 120, t) < 700000);
}

namespace {
PyroWaveLink::Result goodResult(int kbps)
{
    PyroWaveLink::Result r;
    r.requestedKbps = kbps;
    r.expected = r.sent = r.received = 10000;
    r.senderMs = PyroWaveLink::durationMs;
    r.lossPercent = 0;
    r.worstWindowLossPercent = 0;
    r.delayP99Ms = 1;
    r.delayGrowthMs = 0;
    return r;
}
} // namespace

TEST(link_policy_grades)
{
    auto r = goodResult(100000);
    CHECK(r.stable());
    CHECK(std::string(r.failureReason()) == "stable");
    r.lossPercent = PyroWaveLink::lossLimitPercent;
    CHECK(!r.capacityQualified());
    r = goodResult(100000);
    r.worstWindowLossPercent = 5.0;
    CHECK(!r.capacityQualified());
    r = goodResult(100000);
    r.delayP99Ms = 4.5;  // jitter: capacity is fine, smoothness is not
    CHECK(r.capacityQualified());
    CHECK(!r.stable());
    r = goodResult(100000);
    r.sent = 9700;  // host sent < 98%
    CHECK(!r.hostSentEnough());
    CHECK(!r.capacityQualified());
    r = goodResult(100000);
    r.senderMs = PyroWaveLink::durationMs * 1.05;
    CHECK(!r.capacityQualified());
    CHECK(std::string(PyroWaveLink::Result{}.failureReason()) == "no probe completed");
}

TEST(link_policy_summarize)
{
    PyroWaveLink::Result r;
    r.expected = 2000;
    std::vector<int64_t> arrivals(2000);
    // One packet per ms (2000 packets over 2000 ms), constant 300 us transit.
    for (uint32_t i = 0; i < 2000; i++) arrivals[i] = int64_t(i) * 1000 + 300;
    PyroWaveLink::summarize(r, arrivals);
    CHECK_EQ(r.received, 2000u);
    CHECK_NEAR(r.lossPercent, 0, 1e-9);
    CHECK_NEAR(r.delayP99Ms, 0, 1e-9);
    CHECK_NEAR(r.delayGrowthMs, 0, 1e-9);

    // Lose every 25th packet (4%) and the whole 10th window (100 packets).
    for (uint32_t i = 0; i < 2000; i += 25) arrivals[i] = -1;
    for (uint32_t i = 900; i < 1000; i++) arrivals[i] = -1;
    PyroWaveLink::summarize(r, arrivals, 60);
    CHECK(r.lossPercent > 4.0 && r.lossPercent < 10.0);
    CHECK_NEAR(r.worstWindowLossPercent, 100.0, 1e-9);
    CHECK_EQ(r.frames, 120u);
    CHECK(r.damagedFrames > 0);
    CHECK(r.worstFrameLossPercent > 0);
}

TEST(link_policy_search_converges)
{
    // Fake link: qualifies up to 730 Mbps.
    const int limit = 730000;
    int probes = 0;
    auto probe = [&](int kbps) {
        probes++;
        auto r = goodResult(kbps);
        if (kbps > limit) r.lossPercent = 10;
        return r;
    };
    const auto best = PyroWaveLink::search(200000, 2000000, probe, [] { return false; });
    CHECK(best.stable());
    CHECK(best.requestedKbps <= limit);
    CHECK(best.requestedKbps >= limit * 0.9);
    CHECK_EQ(best.requestedKbps % PyroWaveLink::minimumKbps, 0);
    CHECK(probes < 60);
    // Cancelled searches return an empty result.
    const auto none = PyroWaveLink::search(200000, 2000000, probe, [] { return true; });
    CHECK_EQ(none.expected, 0u);
    // Below the minimum cap there is nothing to probe.
    CHECK_EQ(PyroWaveLink::search(1000, 1000, probe, [] { return false; }).expected, 0u);
}

TEST(calibration_policy)
{
    using namespace PyroWaveCalibration;
    CHECK_EQ(roundDown(12499), 10000);
    CHECK_EQ(roundUp(10001), 15000);
    CHECK_EQ(imageTarget(Minimum, 100000, 500000), 50000);
    CHECK_EQ(imageTarget(Recommended, 100000, 80000), 80000);
    CHECK_EQ(imageTarget(Maximum, 100000, 500000), 500000);
    CHECK_EQ(wireTarget(Maximum, 900000, 2500000, 200000), 900000);
    // Moderate: 60% of the link, at least the recommended wire rate, at most the budget.
    CHECK_EQ(wireTarget(Moderate, 2000000, 2500000, 200000), 1500000);
    CHECK_EQ(wireTarget(Moderate, 1135000, 2500000, 200000), 1135000);
    CHECK_EQ(wireTarget(Moderate, 1000000, 0, 200000), 600000);
    CHECK_EQ(wireTarget(Moderate, 1000000, 0, 700000), 700000);
    CHECK(imageQuality(Recommended, 100000, 100000) == MeetsTarget);
    CHECK(imageQuality(Recommended, 60000, 100000) == ReducedQuality);
    CHECK(imageQuality(Recommended, 40000, 100000) == BelowMinimum);
    CHECK(imageQuality(Minimum, 50000, 100000) == MeetsTarget);
    const bw::transport_t t;
    const int capacity = imageCapacity(1000000, 60, t);
    CHECK(capacity > 0 && capacity % stepKbps == 0);
    CHECK(roundUp(bw::total_kbps(capacity, 60, t)) <= 1000000);
    CHECK(qualityProbeCeiling(capacity, 60, t) >= bw::total_kbps(capacity, 60, t) / 0.95);
}

TEST(calibration_packet_layout)
{
    namespace C = PyroWaveCalibration;
    const bw::transport_t t;
    // SDP rounds the packet size down to 16 bytes; encryption takes a 32-byte header; the
    // capture timestamp adds 8 bytes to the frame envelope.
    const auto plain = C::packetLayout(t, false);
    CHECK_EQ(plain.packetsize, 1392);
    CHECK_EQ(plain.envelope_bytes, size_t(8));
    CHECK_EQ(plain.critical_fec_percentage, t.critical_fec_percentage);
    CHECK_EQ(plain.min_parity_shards, t.min_parity_shards);
    const auto encrypted = C::packetLayout(t, true);
    CHECK_EQ(encrypted.packetsize, 1360);
    CHECK_EQ(encrypted.envelope_bytes, size_t(8));
    bw::transport_t odd = t;
    odd.packetsize = 1400;
    odd.envelope_bytes = 4;
    CHECK_EQ(C::packetLayout(odd, false).packetsize, 1392);
    CHECK_EQ(C::packetLayout(odd, true).packetsize, 1360);
    CHECK_EQ(C::packetLayout(odd, true).envelope_bytes, size_t(12));
    // The wire rate covers whichever layout costs more, on the 5 Mbps step.
    for (int image : {5000, 225000, 765000}) for (int fps : {30, 60, 120}) {
        const int wire = C::wireKbps(image, fps, t);
        CHECK_EQ(wire % C::stepKbps, 0);
        CHECK(wire >= bw::total_kbps(image, fps, plain));
        CHECK(wire >= bw::total_kbps(image, fps, encrypted));
        CHECK(wire - C::stepKbps < (std::max)(bw::total_kbps(image, fps, plain),
                                              bw::total_kbps(image, fps, encrypted)));
    }
}

TEST(calibration_default_wire_golden)
{
    namespace C = PyroWaveCalibration;
    // Vibeshine canary docs/pyrowave-protocol.md "Rate control": image target -> Moonlight
    // default (total wire budget), 1392-byte packets, 20% critical FEC, two parity shards.
    struct V { int w, h, fps; bool c444, hdr; int imageKbps, wireKbps; };
    const V vectors[] = {
        {1920, 1080, 60, false, false, 225000, 285000},
        {2560, 1440, 60, false, false, 290000, 360000},
        {3840, 2160, 60, false, false, 295000, 365000},
        {3840, 2160, 116, true, true, 730000, 880000},
        {3840, 2160, 120, true, true, 755000, 910000},
    };
    for (const auto& v : vectors) {
        const int image = pyroWaveRecommendedImageKbps(v.w, v.h, v.fps, v.c444, v.hdr);
        const int wire = C::defaultWireKbps(v.w, v.h, v.fps, v.c444, v.hdr);
        if (image != v.imageKbps || wire != v.wireKbps) {
            std::fprintf(stderr, "  golden %dx%d@%d 444=%d hdr=%d: image %d wire %d\n",
                         v.w, v.h, v.fps, v.c444, v.hdr, image, wire);
        }
        CHECK_EQ(image, v.imageKbps);
        CHECK_EQ(wire, v.wireKbps);
    }
}

// Nonary tests/pyrowave/tst_pyrowavelinkpolicy.cpp (8a33aefd).
TEST(calibration_default_wire)
{
    namespace C = PyroWaveCalibration;
    using PyroWaveLink::maximumKbps;
    for (int fec : {0, 20, 101, 255}) {
        const bw::transport_t transport {1392, fec, 2};
        for (int fps : {60, 116, 120, 480}) {
            const int image = pyroWaveRecommendedImageKbps(1920, 1080, fps, false, false);
            const int wire = C::defaultWireKbps(1920, 1080, fps, false, false, transport);
            CHECK(wire == (std::min)(maximumKbps, C::wireKbps(image, fps, transport)));
            // The default is the smallest wire rate that carries the image target, unless
            // the 3 Gbps ceiling cuts it short.
            if (C::wireKbps(image, fps, transport) > maximumKbps)
                CHECK(C::imageCapacity(wire, fps, transport) < image);
            else
                CHECK(C::imageCapacity(wire, fps, transport) >= image);
            CHECK(C::imageCapacity(wire - 5000, fps, transport) < image);
        }
    }
    CHECK(C::defaultWireKbps(3840, 2160, 9999, true, true) == maximumKbps);

    const bw::transport_t t;
    // The measured wire rate is not image quality: reserve FEC and headers,
    // then apply Moderate's allowance before grading against the guide.
    CHECK(C::imageQuality(C::Recommended, C::imageCapacity(500000, 120, t), 765000) == C::ReducedQuality);
    CHECK(C::imageQuality(C::Minimum, C::imageCapacity(500000, 120, t), 765000) == C::MeetsTarget);
    CHECK(C::imageQuality(C::Recommended, C::imageCapacity(765000, 120, t), 765000) != C::MeetsTarget);
    CHECK(C::imageQuality(C::Moderate, C::imageCapacity(C::wireTarget(C::Moderate, 950000), 120, t), 765000) ==
          C::ReducedQuality);
    for (int fps : {30, 60, 120, 240}) for (int guide : {5000, 100000, 765000, 2000000}) {
        const int ceiling = C::qualityProbeCeiling(guide, fps, t);
        const int confirmed = C::roundDown(ceiling * 0.95);
        CHECK(C::roundUp(bw::total_kbps(guide, fps, t)) <= confirmed);
        CHECK(C::wireKbps(guide, fps, t) <= confirmed);
    }
    // Moderate's 60% allowance includes FEC and headers rather than adding
    // overhead after spending 60% on the image.
    for (int packet : {256, 1024, 1392}) for (int fec : {0, 20, 50, 100, 101, 255})
        for (int fps : {30, 60, 120, 240}) for (int wire : {5000, 500000, 950000, 3000000}) {
            const bw::transport_t transport {packet, fec, 2, 0};
            const int budget = C::wireTarget(C::Moderate, wire);
            const int image = C::imageCapacity(budget, fps, transport);
            if (image >= 5000) {
                CHECK(C::roundUp(bw::total_kbps(image, fps, transport)) <= budget);
                CHECK(C::wireKbps(image, fps, transport) <= budget);
                CHECK(image * 125.0 / fps <= (fec ? 3000 : 4000) * (packet - 16) - 8);
            }
        }
}

TEST(calibration_device_search)
{
    struct Cost { bool ok = true; bool overloaded = false; double meanMs = 0; int kbps = 0; };
    // Device keeps up below 400 Mbps; decode time grows with bitrate.
    auto measure = [](int kbps) { Cost c; c.kbps = kbps; c.meanMs = kbps / 50000.0; return c; };
    auto keepsUp = [](const Cost& c) { return c.kbps <= 400000; };
    const auto r = PyroWaveCalibration::searchDevice(1000000, 300000, 100000, measure, measure, keepsUp,
                                                     [] { return false; });
    CHECK(r.deviceLimited);
    CHECK(r.imageKbps <= 400000 && r.imageKbps >= 380000);
    const auto fits = PyroWaveCalibration::searchDevice(200000, 300000, 100000, measure, measure, keepsUp,
                                                        [] { return false; });
    CHECK(!fits.deviceLimited);
    CHECK_EQ(fits.imageKbps, 200000);
}

TEST(packet_loss_warning)
{
    PyroWavePacketLossWarning w;
    uint64_t now = 1000000;
    CHECK(!w.observe(now, true, 100, 0));
    // 3 s at 40% unrecovered loss -> visible
    bool visible = false;
    for (int i = 0; i < 40; i++) { now += 100000; visible = w.observe(now, true, 100, 40); }
    CHECK(visible);
    // 3 s at 1% -> hidden again
    for (int i = 0; i < 70; i++) { now += 100000; visible = w.observe(now, true, 100, 1); }
    CHECK(!visible);
    // 20% for two consecutive windows -> visible; one window alone is not enough.
    PyroWavePacketLossWarning w2;
    now = 1000000;
    w2.observe(now, true, 100, 0);
    for (int i = 0; i < 31; i++) { now += 100000; visible = w2.observe(now, true, 100, 20); }
    CHECK(!visible);
    for (int i = 0; i < 31; i++) { now += 100000; visible = w2.observe(now, true, 100, 20); }
    CHECK(visible);
    // Inactive (not PyroWave) or a long gap resets.
    CHECK(!w2.observe(now + 1, false, 100, 100));
    CHECK(std::string(PyroWavePacketLossWarning::Message).find("packet loss") != std::string::npos);
}

TEST(hold_last_frame)
{
    // Off by default: damaged frames always decode
    PyroWaveHoldLastFrame off;
    CHECK(!PyroWaveHoldLastFrame::DefaultEnabled);
    CHECK(!off.enabled());
    off.frameDecoded(1000000, true);
    CHECK(!off.shouldHold(1010000, true));

    PyroWaveHoldLastFrame h(true);
    // Nothing to hold before the first complete frame
    CHECK(!h.shouldHold(1000000, true));
    h.frameDecoded(1000000, false);
    CHECK(!h.shouldHold(1010000, true));
    h.frameDecoded(1016000, true);
    // Complete frames are never held
    CHECK(!h.shouldHold(1033000, false));
    // Damaged frames are held for up to 100 ms after the last complete one ...
    CHECK(h.shouldHold(1033000, true));
    CHECK(h.shouldHold(1115999, true));
    // ... then partial decoding resumes, and a partial frame does not restart the hold
    CHECK(!h.shouldHold(1116000, true));
    h.frameDecoded(1116000, false);
    CHECK(!h.shouldHold(1133000, true));
    CHECK_EQ(h.heldFrames(), 2u);
    // The next complete frame starts a new hold window
    h.frameDecoded(1150000, true);
    CHECK(h.shouldHold(1166000, true));
    h.reset();
    CHECK(!h.shouldHold(1167000, true));
    CHECK(std::string(PyroWaveHoldLastFrame::SettingKey) == "pyroWaveHoldLastFrame");
}
