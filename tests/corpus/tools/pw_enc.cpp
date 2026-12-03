// v1 corpus generator (not part of the gate): encode raw planar YUV frames with the PyroWave C++
// Encoder API exactly like Vibeshine's src/platform/linux/pyrowave_core.cpp
// (Encoder::init / encode with target_size = budget / packetize), R8 or R16_UNORM planes.
// Built against the HOST's codec tree (Vibeshine master: pyrowave 186f0393 + patches; canary:
// a32b05e + tools/host-vibeshine-canary) by gen-corpus.sh.
// Writes <prefix>.fNN.pw  : one packet (boundary UINT32_MAX = Vibeshine record-mode payload)
//        <prefix>.fNN.pkts: u32 count, {u32 size, bytes}* (boundary 1024 = length-prefixed mode;
//                           not used by the corpus)
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>
#include <string>
#include "device.hpp"
#include "context.hpp"
#include "pyrowave_encoder.hpp"

using namespace Vulkan;

static bool write_file(const std::string &p, const void *d, size_t n)
{
	FILE *f = fopen(p.c_str(), "wb");
	if (!f) return false;
	bool ok = fwrite(d, 1, n, f) == n;
	fclose(f);
	return ok;
}

int main(int argc, char **argv)
{
	if (argc < 9)
	{
		fprintf(stderr, "usage: pw_enc W H 420|444 8|16 budget nframes in.yuv out_prefix\n");
		return 2;
	}
	int W = atoi(argv[1]), H = atoi(argv[2]);
	bool is444 = atoi(argv[3]) == 444;
	int depth = atoi(argv[4]);
	size_t budget = strtoull(argv[5], nullptr, 0) & ~size_t(3);
	int nframes = atoi(argv[6]);
	const char *in_path = argv[7];
	std::string prefix = argv[8];
	int bpc = depth > 8 ? 2 : 1;
	int cw = is444 ? W : W / 2, ch = is444 ? H : H / 2;
	size_t frame_bytes = size_t(bpc) * (size_t(W) * H + 2 * size_t(cw) * ch);

	FILE *in = fopen(in_path, "rb");
	if (!in) { fprintf(stderr, "open input failed\n"); return 1; }
	std::vector<uint8_t> frame(frame_bytes);

	if (!Context::init_loader(nullptr)) return 1;
	Context ctx;
	if (!ctx.init_instance_and_device(nullptr, 0, nullptr, 0, CONTEXT_CREATION_ENABLE_PUSH_DESCRIPTOR_BIT)) return 1;
	Device dev;
	dev.set_context(ctx);

	auto chroma = is444 ? PyroWave::ChromaSubsampling::Chroma444 : PyroWave::ChromaSubsampling::Chroma420;
	PyroWave::Encoder enc;
	if (!enc.init(&dev, W, H, chroma)) { fprintf(stderr, "encoder init failed\n"); return 1; }

	VkFormat fmt = bpc == 2 ? VK_FORMAT_R16_UNORM : VK_FORMAT_R8_UNORM;
	ImageHandle planes[3];
	for (int i = 0; i < 3; i++)
	{
		auto info = ImageCreateInfo::immutable_2d_image(i ? cw : W, i ? ch : H, fmt);
		info.usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
		info.initial_layout = VK_IMAGE_LAYOUT_UNDEFINED;
		planes[i] = dev.create_image(info);
	}
	PyroWave::ViewBuffers views = {};
	for (int i = 0; i < 3; i++) views.planes[i] = &planes[i]->get_view();

	BufferCreateInfo bi = {};
	bi.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
	bi.size = enc.get_meta_required_size();
	bi.domain = BufferDomain::Device;
	auto meta_gpu = dev.create_buffer(bi);
	bi.domain = BufferDomain::CachedHost;
	auto meta_cpu = dev.create_buffer(bi);
	bi.size = budget + enc.get_meta_required_size();
	bi.domain = BufferDomain::Device;
	auto bits_gpu = dev.create_buffer(bi);
	bi.domain = BufferDomain::CachedHost;
	auto bits_cpu = dev.create_buffer(bi);

	for (int fi = 0; fi < nframes; fi++)
	{
		if (fread(frame.data(), 1, frame_bytes, in) != frame_bytes) { fprintf(stderr, "short input\n"); return 1; }
		auto cmd = dev.request_command_buffer();
		size_t off = 0;
		for (int i = 0; i < 3; i++)
		{
			cmd->image_barrier(*planes[i], VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
			                   0, 0, VK_PIPELINE_STAGE_2_COPY_BIT, VK_ACCESS_2_TRANSFER_WRITE_BIT);
			size_t n = size_t(bpc) * planes[i]->get_width() * planes[i]->get_height();
			memcpy(cmd->update_image(*planes[i]), frame.data() + off, n);
			off += n;
			cmd->image_barrier(*planes[i], VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
			                   VK_PIPELINE_STAGE_2_COPY_BIT, VK_ACCESS_2_TRANSFER_WRITE_BIT,
			                   VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT, VK_ACCESS_2_SHADER_SAMPLED_READ_BIT);
		}
		PyroWave::Encoder::BitstreamBuffers buffers = {};
		buffers.meta.buffer = meta_gpu.get();
		buffers.meta.size = meta_gpu->get_create_info().size;
		buffers.bitstream.buffer = bits_gpu.get();
		buffers.bitstream.size = bits_gpu->get_create_info().size;
		buffers.target_size = budget;
		if (!enc.encode(*cmd, views, buffers)) { fprintf(stderr, "encode failed\n"); return 1; }
		cmd->copy_buffer(*meta_cpu, *meta_gpu);
		cmd->copy_buffer(*bits_cpu, *bits_gpu);
		cmd->barrier(VK_PIPELINE_STAGE_2_COPY_BIT, VK_ACCESS_TRANSFER_WRITE_BIT, VK_PIPELINE_STAGE_HOST_BIT, VK_ACCESS_HOST_READ_BIT);
		Fence fence;
		dev.submit(cmd, &fence);
		fence->wait();
		dev.next_frame_context();

		auto *meta = dev.map_host_buffer(*meta_cpu, MEMORY_ACCESS_READ_BIT);
		auto *bits = dev.map_host_buffer(*bits_cpu, MEMORY_ACCESS_READ_BIT);
		std::vector<uint8_t> out(bits_cpu->get_create_info().size + 8);

		// Record mode: one packet.
		std::vector<PyroWave::Encoder::Packet> one(enc.compute_num_packets(meta, UINT32_MAX));
		size_t c1 = enc.packetize(one.data(), UINT32_MAX, out.data(), out.size(), meta, bits);
		if (c1 != 1) { fprintf(stderr, "record packetize returned %zu\n", c1); return 1; }
		char name[64];
		snprintf(name, sizeof(name), ".f%02d", fi);
		write_file(prefix + name + ".pw", out.data() + one[0].offset, one[0].size);
		size_t total1 = one[0].size;

		// Length-prefixed mode: 1024-byte boundary packets.
		std::vector<PyroWave::Encoder::Packet> many(enc.compute_num_packets(meta, 1024));
		size_t cn = enc.packetize(many.data(), 1024, out.data(), out.size(), meta, bits);
		std::vector<uint8_t> pk;
		uint32_t cnt = uint32_t(cn);
		pk.insert(pk.end(), (uint8_t *)&cnt, (uint8_t *)&cnt + 4);
		for (size_t i = 0; i < cn; i++)
		{
			uint32_t s = uint32_t(many[i].size);
			pk.insert(pk.end(), (uint8_t *)&s, (uint8_t *)&s + 4);
			pk.insert(pk.end(), out.data() + many[i].offset, out.data() + many[i].offset + many[i].size);
		}
		write_file(prefix + name + ".pkts", pk.data(), pk.size());
		dev.unmap_host_buffer(*meta_cpu, MEMORY_ACCESS_READ_BIT);
		dev.unmap_host_buffer(*bits_cpu, MEMORY_ACCESS_READ_BIT);
		printf("frame %d: %zu bytes (budget %zu), %zu packets @1024\n", fi, total1, budget, cn);
	}
	fclose(in);
	return 0;
}
