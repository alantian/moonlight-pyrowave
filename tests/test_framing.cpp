// Framing vectors for core/pyrowaveframing.* and the gated LZ4 path (core/pyrowavecompression.*).
// Frames are built here from the bitstream layout (pyrowave bitstream/bitstream.md) and the
// Vibeshine framing (record framing with padding, length-prefixed framing, LZ4 detail groups).
#include "pyrowavecompression.h"
#include "pyrowaveframing.h"
#include "testing.h"

#include <cstring>

using namespace PyroWaveFraming;

namespace {

void put32(std::vector<uint8_t>& out, uint32_t v)
{
    for (int i = 0; i < 4; i++) out.push_back(uint8_t(v >> (8 * i)));
}

void set32(std::vector<uint8_t>& out, size_t at, uint32_t v)
{
    for (int i = 0; i < 4; i++) out[at + i] = uint8_t(v >> (8 * i));
}

// BitstreamSequenceHeader: width_minus_1:14, height_minus_1:14, sequence:3, extended:1 |
// total_blocks:24, code:2, chroma_resolution:1
void sequenceHeader(std::vector<uint8_t>& out, int w, int h, uint32_t blocks, bool chroma444 = false,
                    uint32_t sequence = 0, uint32_t code = 0)
{
    put32(out, 0x80000000u | (sequence << 28) | (uint32_t(h - 1) << 14) | uint32_t(w - 1));
    put32(out, blocks | (code << 24) | (uint32_t(chroma444) << 26));
}

// BitstreamHeader: ballot:16, payload_words:12, sequence:3, extended:1 | quant_code:8, block_index:24.
// payloadWords counts the 2 header words. fill is the payload byte pattern.
void blockRecord(std::vector<uint8_t>& out, uint32_t blockIndex, uint32_t payloadWords,
                 uint32_t sequence = 0, uint8_t fill = 0x00)
{
    put32(out, (sequence << 28) | ((payloadWords & 0xFFF) << 16) | 0x00FFu);
    put32(out, (blockIndex << 8) | 0x12u);
    for (uint32_t i = 2; i < payloadWords; i++) {
        put32(out, fill ? 0x01010101u * fill : 0);
    }
}

void padding(std::vector<uint8_t>& out, uint32_t words)
{
    put32(out, 0xFFFFFFFFu);
    put32(out, words);
    for (uint32_t i = 0; i < words; i++) put32(out, 0);
}

// Segments as moonlight-common-c delivers them: the first RTP packet also carries the
// 8-byte frame header, so it holds payload - 8 frame bytes.
std::vector<Segment> segmentsOf(size_t size, size_t payload)
{
    std::vector<Segment> segments;
    size_t offset = 0;
    while (offset < size) {
        const size_t room = offset == 0 ? payload - 8 : payload;
        const size_t n = std::min(room, size - offset);
        segments.push_back({offset, n, false, true});
        offset += n;
    }
    return segments;
}

const StreamGeometry k1080p {1920, 1080, false};
const StreamGeometry k256 {256, 256, false};

size_t spanBytes(const Frame& f)
{
    size_t n = 0;
    for (const auto& s : f.spans) n += s.size;
    return n;
}

} // namespace

TEST(geometry_block_counts)
{
    // 256x256 4:2:0: coarsest level 8x8 per band -> 1 block, 4 bands x 3 components.
    CHECK_EQ(coarseBlockCount(k256), 12u);
    // 1920x1080 (aligned 1920x1088): coarsest band 60x34 -> 2x2 blocks.
    CHECK_EQ(coarseBlockCount(k1080p), 48u);
    CHECK_EQ(maxBlockCount(k256), 114u);
    CHECK_EQ(maxBlockCount(k1080p), 3261u);
    CHECK(maxBlockCount({1920, 1080, true}) > maxBlockCount(k1080p));
    // Below 128 the image is padded to the minimum size.
    CHECK_EQ(maxBlockCount({64, 64, false}), maxBlockCount({128, 128, false}));
}

TEST(record_frame_well_formed)
{
    std::vector<uint8_t> f;
    sequenceHeader(f, 256, 256, 20);
    for (uint32_t i = 0; i < 20; i++) blockRecord(f, i, 4 + i % 3);
    Frame frame;
    std::string error;
    CHECK(parse(f.data(), f.size(), k256, frame, error));
    CHECK(frame.framing == Framing::Records);
    CHECK_EQ(frame.blockRecords, 20u);
    CHECK_EQ(frame.announcedBlocks, 20u);
    CHECK(frame.sequenceHeaderSeen);
    CHECK(!frame.partial);
    CHECK(frame.coarseLevelIntact);
    CHECK(!frame.geometryMismatch);
    // Spans cover everything (the sequence header is passed on too).
    CHECK_EQ(spanBytes(frame), f.size());
}

TEST(record_frame_out_of_order_records)
{
    // The decoder accepts blocks in any order; the parser must too (P0 "records" mode sent them
    // reversed). Fine blocks first, then the coarse ones.
    std::vector<uint8_t> f;
    sequenceHeader(f, 256, 256, 30);
    for (uint32_t i = 30; i-- > 0;) blockRecord(f, (i * 7) % 30, 3);
    Frame frame;
    std::string error;
    CHECK(parse(f.data(), f.size(), k256, frame, error));
    CHECK_EQ(frame.blockRecords, 30u);
    CHECK(!frame.partial);
}

TEST(record_frame_padding)
{
    std::vector<uint8_t> f;
    sequenceHeader(f, 256, 256, 3);
    blockRecord(f, 0, 3);
    padding(f, 5);
    blockRecord(f, 1, 2);
    padding(f, 0);
    blockRecord(f, 2, 4);
    Frame frame;
    std::string error;
    CHECK(parse(f.data(), f.size(), k256, frame, error));
    CHECK_EQ(frame.paddingBytes, 8u + 20u + 8u);
    CHECK_EQ(spanBytes(frame) + frame.paddingBytes, f.size());
    CHECK_EQ(frame.spans.size(), 3u);
}

TEST(length_prefixed_frame)
{
    std::vector<uint8_t> p1, p2;
    sequenceHeader(p1, 256, 256, 3);
    blockRecord(p1, 0, 3);
    blockRecord(p2, 1, 2);
    blockRecord(p2, 2, 5);
    std::vector<uint8_t> f;
    put32(f, 2);
    put32(f, uint32_t(p1.size()));
    f.insert(f.end(), p1.begin(), p1.end());
    put32(f, uint32_t(p2.size()));
    f.insert(f.end(), p2.begin(), p2.end());
    Frame frame;
    std::string error;
    CHECK(parse(f.data(), f.size(), k256, frame, error));
    CHECK(frame.framing == Framing::LengthPrefixed);
    CHECK_EQ(frame.blockRecords, 3u);
    CHECK_EQ(frame.spans.size(), 2u);
    CHECK_EQ(frame.spans[0].offset, 8u);
    CHECK_EQ(spanBytes(frame), p1.size() + p2.size());

    // Any loss makes a length-prefixed frame undecodable.
    auto segments = segmentsOf(f.size(), 32);
    segments.back().lost = true;
    CHECK(!parse(f.data(), f.size(), segments, k256, frame, error));

    // Malformed counts / lengths.
    std::vector<uint8_t> bad = f;
    set32(bad, 0, 0);
    CHECK(!parse(bad.data(), bad.size(), k256, frame, error));
    bad = f;
    set32(bad, 0, 0x7FFFFFFF);
    CHECK(!parse(bad.data(), bad.size(), k256, frame, error));
    bad = f;
    set32(bad, 4, 0);
    CHECK(!parse(bad.data(), bad.size(), k256, frame, error));
    bad = f;
    set32(bad, 4, 0x7FFFFFFC);
    CHECK(!parse(bad.data(), bad.size(), k256, frame, error));
    bad = f;
    put32(bad, 0);  // trailing bytes after the last packet
    CHECK(!parse(bad.data(), bad.size(), k256, frame, error));
    bad = p1;  // padding inside a length-prefixed packet
    padding(bad, 0);
    std::vector<uint8_t> lp;
    put32(lp, 1);
    put32(lp, uint32_t(bad.size()));
    lp.insert(lp.end(), bad.begin(), bad.end());
    CHECK(!parse(lp.data(), lp.size(), k256, frame, error));
}

// 1080p record frame with the host's layout: header, coarse level (48 blocks), then finer
// records packed so none crosses a packet boundary (padding fills the rest of each packet).
std::vector<uint8_t> packedFrame(size_t payload, uint32_t fineBlocks, uint32_t recordWords)
{
    std::vector<uint8_t> f;
    const uint32_t total = 48 + fineBlocks;
    sequenceHeader(f, 1920, 1080, total);
    auto room = [&]() {
        const size_t used = (f.size() + 8) % payload;
        return payload - used;
    };
    for (uint32_t i = 0; i < total; i++) {
        // Coarse records are small (48 x 32 bytes = the first two packets).
        const uint32_t words = i < 48 ? 8 : recordWords;
        const size_t bytes = size_t(words) * 4;
        if (bytes + 8 > room() && room() != payload) {
            const size_t r = room();
            padding(f, uint32_t((r - 8) / 4));
        }
        blockRecord(f, i, words);
    }
    return f;
}

TEST(partial_frame_missing_records)
{
    const size_t payload = 1024;
    const auto f = packedFrame(payload, 400, 40);
    auto segments = segmentsOf(f.size(), payload);
    CHECK(segments.size() > 10);
    Frame frame;
    std::string error;
    CHECK(parse(f.data(), f.size(), segments, 2, k1080p, frame, error));
    CHECK(!frame.partial);
    CHECK_EQ(frame.blockRecords, 448u);

    // Lose a packet in the fine levels: the frame is partial, the coarse level intact,
    // and parsing resumes at the next flagged packet.
    segments[8].lost = true;
    CHECK(parse(f.data(), f.size(), segments, 2, k1080p, frame, error));
    CHECK(frame.partial);
    CHECK(frame.coarseLevelIntact);
    CHECK(frame.blockRecords < 448u);
    CHECK(frame.blockRecords > 400u);
    for (const auto& s : frame.spans) {
        CHECK(s.offset + s.size <= segments[8].offset || s.offset >= segments[8].offset + segments[8].size);
    }

    // Without record-start flags, recovery also works once the oversized records are behind.
    auto unflagged = segments;
    for (auto& s : unflagged) s.recordStart = false;
    CHECK(parse(f.data(), f.size(), unflagged, 2, k1080p, frame, error));
    CHECK(frame.partial);
    CHECK(frame.blockRecords > 400u);

    // Lose a critical (coarse) packet: still parses, but the coarse level is not intact.
    auto coarseLost = segmentsOf(f.size(), payload);
    coarseLost[1].lost = true;
    CHECK(parse(f.data(), f.size(), coarseLost, 2, k1080p, frame, error));
    CHECK(frame.partial);
    CHECK(!frame.coarseLevelIntact);

    // Hosts that do not announce critical packets: loss before the first fine block also
    // marks the coarse level as damaged.
    CHECK(parse(f.data(), f.size(), coarseLost, 0, k1080p, frame, error));
    CHECK(!frame.coarseLevelIntact);

    // Losing the first packet (sequence header) rejects the frame.
    auto firstLost = segmentsOf(f.size(), payload);
    firstLost[0].lost = true;
    CHECK(!parse(f.data(), f.size(), firstLost, 2, k1080p, frame, error));

    // A complete frame that lost no packet but misses records is invalid, not partial.
    std::vector<uint8_t> shortFrame;
    sequenceHeader(shortFrame, 256, 256, 5);
    blockRecord(shortFrame, 0, 3);
    CHECK(!parse(shortFrame.data(), shortFrame.size(), k256, frame, error));

    // Segments that do not tile the frame are rejected.
    auto gap = segmentsOf(f.size(), payload);
    gap[3].offset += 4;
    CHECK(!parse(f.data(), f.size(), gap, 2, k1080p, frame, error));
}

TEST(host_resolution_cap_sequence_header_smaller_than_negotiated)
{
    // Negotiated 1920x1080, host capped to 1280x720 (Sunshine max_stream_resolution).
    std::vector<uint8_t> f;
    sequenceHeader(f, 1280, 720, 2);
    blockRecord(f, 0, 3);
    blockRecord(f, 1, 3);
    Frame frame;
    std::string error;
    CHECK(!parse(f.data(), f.size(), k1080p, frame, error));
    CHECK(frame.geometryMismatch);
    CHECK_EQ(frame.announcedGeometry.width, 1280);
    CHECK_EQ(frame.announcedGeometry.height, 720);
    CHECK(!frame.announcedGeometry.chroma444);
    // The client then re-creates its decoder for the announced geometry, which parses.
    // (Copy it first: parse() resets the Frame it is given.)
    const StreamGeometry capped = frame.announcedGeometry;
    CHECK(parse(f.data(), f.size(), capped, frame, error));
    CHECK(!frame.geometryMismatch);

    // Chroma mode mismatch is reported the same way.
    std::vector<uint8_t> g;
    sequenceHeader(g, 1920, 1080, 1, true);
    blockRecord(g, 0, 3);
    CHECK(!parse(g.data(), g.size(), k1080p, frame, error));
    CHECK(frame.geometryMismatch);
    CHECK(frame.announcedGeometry.chroma444);

    // Same in length-prefixed framing.
    std::vector<uint8_t> p;
    sequenceHeader(p, 1280, 720, 1);
    blockRecord(p, 0, 3);
    std::vector<uint8_t> lp;
    put32(lp, 1);
    put32(lp, uint32_t(p.size()));
    lp.insert(lp.end(), p.begin(), p.end());
    CHECK(!parse(lp.data(), lp.size(), k1080p, frame, error));
    CHECK(frame.geometryMismatch);
    CHECK_EQ(frame.announcedGeometry.width, 1280);
}

TEST(malformed_records_rejected)
{
    Frame frame;
    std::string error;
    auto rejects = [&](const std::vector<uint8_t>& f) {
        return !parse(f.data(), f.size(), k256, frame, error) && !error.empty();
    };
    std::vector<uint8_t> f;

    // Zero-length block (payload_words = 0): the duplicate-block hang input of P0.
    f.clear(); sequenceHeader(f, 256, 256, 2); blockRecord(f, 0, 3);
    put32(f, 0x000000FFu); put32(f, 0u << 8);
    CHECK(rejects(f));
    // payload_words = 1 (shorter than its header)
    f.clear(); sequenceHeader(f, 256, 256, 1);
    put32(f, (1u << 16)); put32(f, 0);
    CHECK(rejects(f));
    // record runs past the end
    f.clear(); sequenceHeader(f, 256, 256, 1); blockRecord(f, 0, 3);
    set32(f, 8, (40u << 16));
    CHECK(rejects(f));
    // block index out of range
    f.clear(); sequenceHeader(f, 256, 256, 1); blockRecord(f, 114, 3);
    CHECK(rejects(f));
    // announces more blocks than the geometry holds
    f.clear(); sequenceHeader(f, 256, 256, 115); blockRecord(f, 0, 3);
    CHECK(rejects(f));
    // second sequence header
    f.clear(); sequenceHeader(f, 256, 256, 1); sequenceHeader(f, 256, 256, 1); blockRecord(f, 0, 3);
    CHECK(rejects(f));
    // unsupported sequence code (Solarflare keep-previous)
    f.clear(); sequenceHeader(f, 256, 256, 1, false, 0, 1); blockRecord(f, 0, 3);
    CHECK(rejects(f));
    // block from another frame's sequence
    f.clear(); sequenceHeader(f, 256, 256, 1, false, 2); blockRecord(f, 0, 3, 3);
    CHECK(rejects(f));
    // padding past the end (huge word count must not overflow)
    f.clear(); sequenceHeader(f, 256, 256, 0); put32(f, 0xFFFFFFFFu); put32(f, 0xFFFFFFFFu);
    CHECK(rejects(f));
    // trailing bytes shorter than a record header
    f.clear(); sequenceHeader(f, 256, 256, 1); blockRecord(f, 0, 3); put32(f, 0);
    CHECK(rejects(f));
    // no sequence header at all (padding only)
    f.clear(); padding(f, 2);
    CHECK(rejects(f));
    // empty, too short, unaligned, null
    CHECK(!parse(nullptr, 0, k256, frame, error));
    f.assign(4, 0x80);
    CHECK(rejects(f));
    f.clear(); sequenceHeader(f, 256, 256, 1); blockRecord(f, 0, 3); f.push_back(0);
    CHECK(rejects(f));
}

TEST(random_input_never_crashes_or_hangs)
{
    // Deterministic xorshift fuzz over both framings, with and without packet maps and LZ4.
    uint64_t state = 0x9E3779B97F4A7C15ull;
    auto next = [&]() { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state; };
    Frame frame;
    std::string error;
    std::vector<uint8_t> base;
    sequenceHeader(base, 256, 256, 40);
    for (uint32_t i = 0; i < 40; i++) blockRecord(base, i, 2 + i % 5, 0, uint8_t(i));
    int accepted = 0;
    for (int iter = 0; iter < 20000; iter++) {
        std::vector<uint8_t> f = base;
        const int mode = iter % 4;
        if (mode == 0) {
            for (auto& b : f) b = uint8_t(next());
        } else {
            const int flips = 1 + int(next() % 6);
            for (int k = 0; k < flips; k++) f[next() % f.size()] = uint8_t(next());
        }
        if (iter % 7 == 0) f.resize((next() % (f.size() / 4)) * 4);
        std::vector<Segment> segments;
        if (iter % 3 == 0 && !f.empty()) {
            segments = segmentsOf(f.size(), 16 + 4 * (next() % 16));
            for (auto& s : segments) {
                s.lost = next() % 5 == 0;
                s.recordStart = next() % 2 == 0;
            }
        }
        const bool ok = parse(f.data(), f.size(), segments, size_t(next() % 3), k256, frame, error,
                              iter % 2 == 0);
        if (ok) {
            accepted++;
            for (const auto& s : frame.spans) {
                if (s.expanded) CHECK(s.offset + s.size <= frame.expanded.size());
                else CHECK(s.offset + s.size <= f.size());
            }
        }
    }
    CHECK(accepted > 0);
}

namespace {

// A 1080p frame whose detail records compress well: header + 48 coarse + 600 fine records.
std::vector<uint8_t> compressibleFrame(size_t& criticalBytes)
{
    std::vector<uint8_t> f;
    sequenceHeader(f, 1920, 1080, 48 + 600);
    for (uint32_t i = 0; i < 48; i++) blockRecord(f, i, 8, 0, 0x5A);
    criticalBytes = f.size();
    for (uint32_t i = 48; i < 648; i++) blockRecord(f, i, 24, 0, 0);
    return f;
}

} // namespace

TEST(lz4_groups_gated_and_validated)
{
    size_t critical = 0;
    const auto native = compressibleFrame(critical);
    const size_t shard = 1392 - 16;
    PyroWaveCompression::Encoder encoder;
    PyroWaveCompression::EncodedFrame encoded;
    std::string error;
    CHECK(encoder.encode(native.data(), native.size(), critical, shard, encoded, error));
    CHECK(encoded.compressedGroups > 0);
    CHECK(encoded.bytes.size() < native.size());
    CHECK_EQ(encoded.criticalBytes, critical);
    CHECK(std::memcmp(encoded.bytes.data(), native.data(), critical) == 0);

    Frame frame;
    // Gate: a group is an error unless compression was negotiated.
    CHECK(!parse(encoded.bytes.data(), encoded.bytes.size(), {}, 0, k1080p, frame, error, false));
    CHECK(error.find("negotiation") != std::string::npos);

    // Negotiated: the expander restores exactly the native detail records.
    CHECK(parse(encoded.bytes.data(), encoded.bytes.size(), {}, 0, k1080p, frame, error, true));
    CHECK_EQ(frame.blockRecords, 648u);
    CHECK(!frame.partial);
    std::vector<uint8_t> rebuilt;
    bool sawExpanded = false;
    for (const auto& s : frame.spans) {
        const uint8_t* src = s.expanded ? frame.expanded.data() : encoded.bytes.data();
        sawExpanded |= s.expanded;
        rebuilt.insert(rebuilt.end(), src + s.offset, src + s.offset + s.size);
    }
    CHECK(sawExpanded);
    CHECK(rebuilt == native);

    // Packet map with record-start flags from the encoder; lose the shard holding a group
    // header: frame is partial, coarse intact, never an error.
    std::vector<Segment> segments = segmentsOf(encoded.bytes.size(), shard);
    CHECK_EQ(segments.size(), encoded.recordStartShards.size());
    size_t groupShard = 0;
    for (size_t i = 0; i < segments.size(); i++) {
        segments[i].recordStart = encoded.recordStartShards[i] != 0;
        uint32_t w;
        std::memcpy(&w, encoded.bytes.data() + segments[i].offset, 4);
        if (!groupShard && i > 0 && w == PyroWaveCompression::kMagic) groupShard = i;
    }
    CHECK(groupShard > 0);
    segments[groupShard].lost = true;
    CHECK(parse(encoded.bytes.data(), encoded.bytes.size(), segments, 1, k1080p, frame, error, true));
    CHECK(frame.partial);
    CHECK(frame.coarseLevelIntact);

    // Corrupted payload: CRC32C / LZ4 validation rejects the frame.
    auto corrupt = encoded.bytes;
    const size_t groupAt = segments[groupShard].offset;
    corrupt[groupAt + PyroWaveCompression::kHeaderBytes + 3] ^= 0x55;
    CHECK(!parse(corrupt.data(), corrupt.size(), {}, 0, k1080p, frame, error, true));
    // Nonzero group padding / oversize lengths are rejected by expandGroup itself.
    std::vector<uint8_t> records;
    std::vector<uint8_t> group(encoded.bytes.begin() + groupAt, encoded.bytes.begin() + groupAt + 16);
    CHECK(!PyroWaveCompression::expandGroup(group.data(), group.size(), records, error));
    set32(group, 8, 0x7FFFFFFC);
    CHECK(!PyroWaveCompression::expandGroup(group.data(), group.size(), records, error));
    CHECK(records.empty());

    // A group before the sequence header is rejected even when negotiated.
    std::vector<uint8_t> early;
    put32(early, PyroWaveCompression::kMagic);
    put32(early, 4);
    put32(early, 8);
    put32(early, 0);
    put32(early, 0);
    CHECK(!parse(early.data(), early.size(), {}, 0, k1080p, frame, error, true));
}

TEST(lz4_encoder_falls_back_to_native_for_incompressible_frames)
{
    std::vector<uint8_t> f;
    sequenceHeader(f, 1920, 1080, 48 + 100);
    for (uint32_t i = 0; i < 48; i++) blockRecord(f, i, 8);
    const size_t critical = f.size();
    uint64_t state = 12345;
    for (uint32_t i = 48; i < 148; i++) {
        put32(f, (24u << 16) | 0xFFu);
        put32(f, (i << 8) | 0x12u);
        for (int k = 0; k < 22; k++) {
            state = state * 6364136223846793005ull + 1442695040888963407ull;
            put32(f, uint32_t(state >> 32));
        }
    }
    PyroWaveCompression::Encoder encoder;
    PyroWaveCompression::EncodedFrame encoded;
    std::string error;
    CHECK(encoder.encode(f.data(), f.size(), critical, 1376, encoded, error));
    CHECK_EQ(encoded.compressedGroups, 0u);
    CHECK(encoded.bytes == f);
}

TEST(crc32c_known_answer)
{
    // RFC 3720 B.4 test vector: 32 bytes of zeros -> 0x8A9136AA; "123456789" -> 0xE3069283.
    std::vector<uint8_t> zeros(32, 0);
    CHECK_EQ(PyroWaveCompression::checksumCrc32c(zeros.data(), zeros.size()), 0x8A9136AAu);
    CHECK_EQ(PyroWaveCompression::checksumCrc32c(zeros.data(), zeros.size(), true), 0x8A9136AAu);
    const char* digits = "123456789";
    CHECK_EQ(PyroWaveCompression::checksumCrc32c(reinterpret_cast<const uint8_t*>(digits), 9), 0xE3069283u);
    CHECK_EQ(PyroWaveCompression::checksumCrc32c(reinterpret_cast<const uint8_t*>(digits), 9, true), 0xE3069283u);
}
