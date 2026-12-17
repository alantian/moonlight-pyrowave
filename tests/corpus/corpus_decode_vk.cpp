// v1 corpus decoder for the Vulkan C API (pyrowave.h), the path every client uses.
//
//   corpus_decode_vk --probe
//       exit 0 if a Vulkan device usable by PyroWave exists, 77 if not
//   corpus_decode_vk W H 420|444 8|16 whole|records|partial compute|fragment out.yuv prefix...
//       decode each <prefix>.pw (one frame each, decoder cleared in between) through
//       pyrowave_decoder_decode_cpu_buffer_synchronous and append the planes to out.yuv
//       With PW_KEEP_WARM_BYTES=<n> set (and the harness built with -DPW_HAVE_KEEP_WARM, i.e. against
//       a tree with patch 0022), pyrowave_device_keep_warm(n) runs 20 times before each frame's
//       packets and 3 times between push and decode, each call must succeed, and the decoded
//       output must not change; its argument checks are tested once first.
//   corpus_decode_vk --reject W H 420|444 file
//       push a malformed payload; exit 0 only if push_packet rejects it (a hang is killed
//       by alarm() after 20 s)
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>
#include <unistd.h>
#include <vector>
#include <vulkan/vulkan.h> // pyrowave.h before API 1.0 (the host tree) does not include it
#include "pyrowave.h"
#include "feed.hpp"

using namespace pwcorpus;

static int usage()
{
	fprintf(stderr, "usage: corpus_decode_vk --probe | --reject W H 420|444 file |\n"
	                "       W H 420|444 8|16 whole|records|partial compute|fragment out.yuv prefix...\n");
	return 2;
}

static bool create_decoder(const Geometry &g, bool fragment, pyrowave_device &device, pyrowave_decoder &dec)
{
	if (pyrowave_create_default_device(&device) != PYROWAVE_SUCCESS)
	{
		fprintf(stderr, "no PyroWave-capable Vulkan device\n");
		return false;
	}
	pyrowave_decoder_create_info info = {};
	info.device = device;
	info.width = g.width;
	info.height = g.height;
	info.chroma = g.chroma444 ? PYROWAVE_CHROMA_SUBSAMPLING_444 : PYROWAVE_CHROMA_SUBSAMPLING_420;
	info.fragment_path = fragment;
	if (pyrowave_decoder_create(&info, &dec) != PYROWAVE_SUCCESS)
	{
		fprintf(stderr, "decoder create failed\n");
		pyrowave_device_destroy(device);
		return false;
	}
	return true;
}

#ifdef PW_HAVE_KEEP_WARM
// Keep-warm jobs between codec calls (patch 0022). 20 calls in a row also take the path that
// moves to the next frame context after 8 jobs in one. Returns false on any failure.
static bool keep_warm(pyrowave_device device, size_t bytes, int calls)
{
	for (int i = 0; i < calls; i++)
	{
		pyrowave_result r = pyrowave_device_keep_warm(device, bytes);
		if (r != PYROWAVE_SUCCESS)
		{
			fprintf(stderr, "pyrowave_device_keep_warm(%zu) failed (%d)\n", bytes, int(r));
			return false;
		}
	}
	return true;
}

static bool keep_warm_rejects_bad_arguments(pyrowave_device device)
{
	bool ok = pyrowave_device_keep_warm(nullptr, 4096) == PYROWAVE_ERROR_INVALID_ARGUMENT &&
	          pyrowave_device_keep_warm(device, 0) == PYROWAVE_ERROR_INVALID_ARGUMENT;
	// Not with a command buffer set on the device. The handle is never used.
	pyrowave_device_set_command_buffer(device, reinterpret_cast<VkCommandBuffer>(uintptr_t(1)));
	ok = ok && pyrowave_device_keep_warm(device, 4096) == PYROWAVE_ERROR_INVALID_ARGUMENT;
	pyrowave_device_set_command_buffer(device, VK_NULL_HANDLE);
	if (!ok)
		fprintf(stderr, "pyrowave_device_keep_warm accepted a bad argument\n");
	return ok;
}
#endif

int main(int argc, char **argv)
{
	if (argc == 2 && std::string(argv[1]) == "--probe")
	{
		pyrowave_device device;
		if (pyrowave_create_default_device(&device) != PYROWAVE_SUCCESS)
			return 77;
		pyrowave_device_destroy(device);
		return 0;
	}

	if (argc == 6 && std::string(argv[1]) == "--reject")
	{
		char *geo[4] = { argv[2], argv[3], argv[4], (char *)"8" };
		Geometry g;
		if (!parse_geometry(geo, g))
			return usage();
		auto data = read_all(argv[5]);
		if (data.empty())
			return usage();
		pyrowave_device device;
		pyrowave_decoder dec;
		if (!create_decoder(g, false, device, dec))
			return 1;
		alarm(20);
		pyrowave_result r = pyrowave_decoder_push_packet(dec, data.data(), data.size());
		alarm(0);
		pyrowave_decoder_destroy(dec);
		pyrowave_device_destroy(device);
		if (r == PYROWAVE_SUCCESS)
		{
			fprintf(stderr, "malformed payload was accepted\n");
			return 1;
		}
		printf("rejected (%d)\n", int(r));
		return 0;
	}

	if (argc < 9)
		return usage();
	Geometry g;
	if (!parse_geometry(argv + 1, g))
		return usage();
	std::string mode = argv[5];
	bool fragment = std::string(argv[6]) == "fragment";
	FILE *out = fopen(argv[7], "wb");
	if (!out)
		return usage();

	pyrowave_device device;
	pyrowave_decoder dec;
	if (!create_decoder(g, fragment, device, dec))
		return 1;

	std::vector<uint8_t> planes[3];
	pyrowave_cpu_buffer buf = {};
	for (int i = 0; i < 3; i++)
	{
		planes[i].resize(g.plane_bytes(i));
		buf.data[i] = planes[i].data();
		buf.row_stride_in_bytes[i] = size_t(i ? g.chroma_width() : g.width) * size_t(g.bytes_per_sample);
		buf.plane_size_in_bytes[i] = planes[i].size();
	}
	buf.width = g.width;
	buf.height = g.height;
	if (g.bytes_per_sample == 1)
		buf.format = g.chroma444 ? PYROWAVE_CPU_BUFFER_FORMAT_YUV444P : PYROWAVE_CPU_BUFFER_FORMAT_YUV420P;
	else
		buf.format = g.chroma444 ? PYROWAVE_CPU_BUFFER_FORMAT_YUV444P16 : PYROWAVE_CPU_BUFFER_FORMAT_YUV420P16;

	size_t keep_warm_bytes = 0;
	if (const char *env = getenv("PW_KEEP_WARM_BYTES"))
	{
#ifdef PW_HAVE_KEEP_WARM
		keep_warm_bytes = size_t(strtoull(env, nullptr, 10));
		if (keep_warm_bytes == 0 || !keep_warm_rejects_bad_arguments(device))
		{
			pyrowave_decoder_destroy(dec);
			pyrowave_device_destroy(device);
			fclose(out);
			return 1;
		}
#else
		(void)env;
		(void)keep_warm_bytes;
		fprintf(stderr, "PW_KEEP_WARM_BYTES needs a harness built with -DPW_HAVE_KEEP_WARM\n");
		pyrowave_decoder_destroy(dec);
		pyrowave_device_destroy(device);
		fclose(out);
		return 2;
#endif
	}

	int ret = 0;
	for (int a = 8; a < argc && ret == 0; a++)
	{
		std::vector<std::vector<uint8_t>> pushes;
		int dropped = 0;
		if (!build_pushes(argv[a], mode, pushes, dropped))
		{
			fprintf(stderr, "bad corpus frame %s\n", argv[a]);
			ret = 1;
			break;
		}
#ifdef PW_HAVE_KEEP_WARM
		if (keep_warm_bytes && !keep_warm(device, keep_warm_bytes, 20))
		{
			ret = 1;
			break;
		}
#endif
		pyrowave_decoder_clear(dec);
		for (auto &p : pushes)
		{
			pyrowave_result r = pyrowave_decoder_push_packet(dec, p.data(), p.size());
			if (r != PYROWAVE_SUCCESS)
			{
				fprintf(stderr, "push rejected (%d) %s\n", int(r), argv[a]);
				ret = 1;
				break;
			}
		}
		if (ret)
			break;
		bool ready = mode == "partial"
		             ? pyrowave_decoder_decode_is_ready_with_sideband(dec, true, 0, 0.0f, nullptr, 0)
		             : pyrowave_decoder_decode_is_ready(dec, false);
		if (!ready)
		{
			fprintf(stderr, "frame not ready %s\n", argv[a]);
			ret = 1;
			break;
		}
#ifdef PW_HAVE_KEEP_WARM
		if (keep_warm_bytes && !keep_warm(device, keep_warm_bytes, 3))
		{
			ret = 1;
			break;
		}
#endif
		if (pyrowave_decoder_decode_cpu_buffer_synchronous(dec, &buf) != PYROWAVE_SUCCESS)
		{
			fprintf(stderr, "decode failed %s\n", argv[a]);
			ret = 1;
			break;
		}
		for (int i = 0; i < 3; i++)
			fwrite(planes[i].data(), 1, planes[i].size(), out);
	}
	fclose(out);
	pyrowave_decoder_destroy(dec);
	pyrowave_device_destroy(device);
	return ret;
}
