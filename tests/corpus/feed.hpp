// v1 corpus: turn one stored frame payload into the push_packet() calls a client would make.
// Shared by the Vulkan and Metal corpus decoders (plain C++, no codec API types).
//
// A stored frame (<prefix>.pw) is what the host encoder emits for one frame in record mode:
// the 8-byte BitstreamSequenceHeader followed by block records. Feeding modes:
//   whole    the payload in one push
//   records  split exactly like Vibeshine write_record_frame (sequence header, then block records),
//            order REVERSED (the decoder must be order-independent), regrouped into <= 1392-byte
//            pushes, sequence header in the first push only
//   partial  like records, but every 5th fine-level record is dropped; the caller decodes with
//            decode_is_ready_with_sideband(allow_partial_frame = true), as moonlight-qt does
#pragma once
#include <algorithm>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>

namespace pwcorpus {

inline std::vector<uint8_t> read_all(const std::string &path)
{
	std::vector<uint8_t> v;
	FILE *f = fopen(path.c_str(), "rb");
	if (!f)
		return v;
	fseek(f, 0, SEEK_END);
	long n = ftell(f);
	fseek(f, 0, SEEK_SET);
	if (n > 0)
	{
		v.resize(size_t(n));
		if (fread(v.data(), 1, v.size(), f) != v.size())
			v.clear();
	}
	fclose(f);
	return v;
}

inline uint32_t rd32(const uint8_t *p)
{
	uint32_t v;
	memcpy(&v, p, 4);
	return v; // the corpus and the bitstream are little-endian; so are all supported hosts
}

inline bool build_pushes(const std::string &prefix, const std::string &mode,
                         std::vector<std::vector<uint8_t>> &pushes, int &dropped)
{
	dropped = 0;
	pushes.clear();
	auto d = read_all(prefix + ".pw");
	if (d.size() < 8)
		return false;
	if (mode == "whole")
	{
		pushes.push_back(d);
		return true;
	}
	if (mode != "records" && mode != "partial")
		return false;

	struct Rec { size_t off, size; uint32_t block; };
	std::vector<Rec> recs;
	uint32_t max_block = 0;
	for (size_t pos = 8; pos < d.size();)
	{
		if (d.size() - pos < 8)
			return false;
		uint32_t w0 = rd32(d.data() + pos);
		uint32_t words = (w0 >> 16) & 0xfff;
		if ((w0 >> 31) != 0 || words < 2 || size_t(words) * 4 > d.size() - pos)
			return false;
		Rec r = { pos, size_t(words) * 4, rd32(d.data() + pos + 4) >> 8 };
		max_block = std::max(max_block, r.block);
		recs.push_back(r);
		pos += r.size;
	}
	std::reverse(recs.begin(), recs.end());
	std::vector<uint8_t> cur(d.begin(), d.begin() + 8);
	int idx = 0;
	for (auto &r : recs)
	{
		idx++;
		if (mode == "partial" && r.block > max_block / 8 && (idx % 5) == 0)
		{
			dropped++;
			continue;
		}
		if (!cur.empty() && cur.size() + r.size > 1392)
		{
			pushes.push_back(cur);
			cur.clear();
		}
		cur.insert(cur.end(), d.begin() + long(r.off), d.begin() + long(r.off + r.size));
	}
	if (!cur.empty())
		pushes.push_back(cur);
	return true;
}

struct Geometry
{
	int width = 0, height = 0;
	bool chroma444 = false;
	int bytes_per_sample = 1;
	int chroma_width() const { return chroma444 ? width : width / 2; }
	int chroma_height() const { return chroma444 ? height : height / 2; }
	size_t plane_bytes(int plane) const
	{
		return size_t(plane ? chroma_width() : width) * size_t(plane ? chroma_height() : height) *
		       size_t(bytes_per_sample);
	}
};

// argv: W H 420|444 8|16
inline bool parse_geometry(char **argv, Geometry &g)
{
	g.width = atoi(argv[0]);
	g.height = atoi(argv[1]);
	g.chroma444 = atoi(argv[2]) == 444;
	g.bytes_per_sample = atoi(argv[3]) > 8 ? 2 : 1;
	return g.width > 0 && g.height > 0 && (g.chroma444 || (g.width % 2 == 0 && g.height % 2 == 0));
}

} // namespace pwcorpus
