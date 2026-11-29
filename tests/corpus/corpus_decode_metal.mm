// v1 corpus decoder for upstream's native Metal port (codec/src/metal), built exactly like
// moonlight-qt builds it: decoder sources only, symbols renamed by codec/metal/pyrowave_metal_symbols.h
// (force-included on the command line), ARC.
//
//   corpus_decode_metal --probe
//   corpus_decode_metal W H 420|444 8|16 whole|records|partial out.yuv prefix...
//   corpus_decode_metal --reject W H 420|444 file
// Same conventions as corpus_decode_vk.cpp (exit 77 = no device).
#import <Metal/Metal.h>
#include <signal.h>
#include <unistd.h>
#include "pyrowave_metal_symbols.h"
#include "pyrowave_metal.h"
#include "feed.hpp"

using namespace pwcorpus;

static bool create_decoder(id<MTLDevice> mtl, const Geometry &g, pyrowave_device &device, pyrowave_decoder &dec)
{
	pyrowave_device_create_info dci = {};
	dci.mtl_device = (__bridge void *)mtl;
	if (pyrowave_device_create(&dci, &device) != PYROWAVE_SUCCESS)
	{
		fprintf(stderr, "Metal device not supported by PyroWave\n");
		return false;
	}
	pyrowave_decoder_create_info info = {};
	info.device = device;
	info.width = g.width;
	info.height = g.height;
	info.chroma = g.chroma444 ? PYROWAVE_CHROMA_SUBSAMPLING_444 : PYROWAVE_CHROMA_SUBSAMPLING_420;
	if (pyrowave_decoder_create(&info, &dec) != PYROWAVE_SUCCESS)
	{
		fprintf(stderr, "decoder create failed\n");
		pyrowave_device_destroy(device);
		return false;
	}
	return true;
}

static int run(int argc, char **argv)
{
	id<MTLDevice> mtl = MTLCreateSystemDefaultDevice();
	if (argc == 2 && std::string(argv[1]) == "--probe")
	{
		if (!mtl)
			return 77;
		pyrowave_device_create_info dci = {};
		dci.mtl_device = (__bridge void *)mtl;
		pyrowave_device device;
		if (pyrowave_device_create(&dci, &device) != PYROWAVE_SUCCESS)
			return 77;
		pyrowave_device_destroy(device);
		return 0;
	}
	if (!mtl)
		return 1;

	if (argc == 6 && std::string(argv[1]) == "--reject")
	{
		char *geo[4] = { argv[2], argv[3], argv[4], (char *)"8" };
		Geometry g;
		if (!parse_geometry(geo, g))
			return 2;
		auto data = read_all(argv[5]);
		if (data.empty())
			return 2;
		pyrowave_device device;
		pyrowave_decoder dec;
		if (!create_decoder(mtl, g, device, dec))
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

	if (argc < 8)
	{
		fprintf(stderr, "usage: corpus_decode_metal --probe | --reject W H 420|444 file |\n"
		                "       W H 420|444 8|16 whole|records|partial out.yuv prefix...\n");
		return 2;
	}
	Geometry g;
	if (!parse_geometry(argv + 1, g))
		return 2;
	std::string mode = argv[5];
	FILE *out = fopen(argv[6], "wb");
	if (!out)
		return 2;

	pyrowave_device device;
	pyrowave_decoder dec;
	if (!create_decoder(mtl, g, device, dec))
		return 1;

	id<MTLCommandQueue> queue = [mtl newCommandQueue];
	id<MTLTexture> tex[3];
	pyrowave_gpu_buffers bufs = {};
	for (int i = 0; i < 3; i++)
	{
		MTLTextureDescriptor *d = [MTLTextureDescriptor
			texture2DDescriptorWithPixelFormat:(g.bytes_per_sample == 2 ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm)
			                             width:NSUInteger(i ? g.chroma_width() : g.width)
			                            height:NSUInteger(i ? g.chroma_height() : g.height)
			                         mipmapped:NO];
		d.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
		d.storageMode = MTLStorageModeShared;
		tex[i] = [mtl newTextureWithDescriptor:d];
		bufs.planes[i] = (__bridge void *)tex[i];
	}

	int ret = 0;
	for (int a = 7; a < argc && ret == 0; a++)
	{
		std::vector<std::vector<uint8_t>> pushes;
		int dropped = 0;
		if (!build_pushes(argv[a], mode, pushes, dropped))
		{
			fprintf(stderr, "bad corpus frame %s\n", argv[a]);
			ret = 1;
			break;
		}
		pyrowave_decoder_clear(dec);
		for (auto &p : pushes)
			if (pyrowave_decoder_push_packet(dec, p.data(), p.size()) != PYROWAVE_SUCCESS)
			{
				fprintf(stderr, "push rejected %s\n", argv[a]);
				ret = 1;
				break;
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
		id<MTLCommandBuffer> cmd = [queue commandBuffer];
		if (pyrowave_decoder_decode_gpu_buffer(dec, (__bridge void *)cmd, &bufs) != PYROWAVE_SUCCESS)
		{
			fprintf(stderr, "decode failed %s\n", argv[a]);
			ret = 1;
			break;
		}
		[cmd commit];
		[cmd waitUntilCompleted];
		if (cmd.error)
		{
			fprintf(stderr, "command buffer error %s\n", argv[a]);
			ret = 1;
			break;
		}
		for (int i = 0; i < 3; i++)
		{
			int pw = i ? g.chroma_width() : g.width, ph = i ? g.chroma_height() : g.height;
			std::vector<uint8_t> px(g.plane_bytes(i));
			[tex[i] getBytes:px.data()
			     bytesPerRow:NSUInteger(pw) * NSUInteger(g.bytes_per_sample)
			      fromRegion:MTLRegionMake2D(0, 0, NSUInteger(pw), NSUInteger(ph))
			     mipmapLevel:0];
			fwrite(px.data(), 1, px.size(), out);
		}
	}
	fclose(out);
	pyrowave_decoder_destroy(dec);
	pyrowave_device_destroy(device);
	return ret;
}

int main(int argc, char **argv)
{
	@autoreleasepool {
		return run(argc, argv);
	}
}
