// Compare two decoded raw planar YUV sequences of the same geometry within a tolerance.
//   corpus_cmp W H 420|444 8|16 reference.yuv test.yuv max_diff min_psnr_db
// max_diff is in sample units of the given depth (8: 0..255, 16: 0..65535). Prints per-plane
// max |diff|, differing samples and PSNR; exit 0 if every plane is within both limits.
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include "feed.hpp"

using namespace pwcorpus;

int main(int argc, char **argv)
{
	if (argc != 9)
	{
		fprintf(stderr, "usage: corpus_cmp W H 420|444 8|16 ref.yuv test.yuv max_diff min_psnr_db\n");
		return 2;
	}
	Geometry g;
	if (!parse_geometry(argv + 1, g))
		return 2;
	auto a = read_all(argv[5]), b = read_all(argv[6]);
	long max_allowed = atol(argv[7]);
	double min_psnr = atof(argv[8]);
	size_t frame = g.plane_bytes(0) + g.plane_bytes(1) + g.plane_bytes(2);
	if (a.empty() || a.size() != b.size() || a.size() % frame)
	{
		printf("size mismatch: %zu vs %zu (frame %zu)\n", a.size(), b.size(), frame);
		return 1;
	}
	const int bps = g.bytes_per_sample;
	const double peak = bps == 2 ? 65535.0 : 255.0;
	double se[3] = {};
	long maxd[3] = {};
	size_t diffs[3] = {}, count[3] = {};
	for (size_t f = 0; f < a.size(); f += frame)
	{
		size_t off = f;
		for (int p = 0; p < 3; p++)
		{
			size_t n = g.plane_bytes(p) / size_t(bps);
			for (size_t i = 0; i < n; i++)
			{
				long va, vb;
				if (bps == 2)
				{
					uint16_t x, y;
					memcpy(&x, &a[off + 2 * i], 2);
					memcpy(&y, &b[off + 2 * i], 2);
					va = x;
					vb = y;
				}
				else
				{
					va = a[off + i];
					vb = b[off + i];
				}
				long d = labs(va - vb);
				se[p] += double(d) * double(d);
				if (d)
					diffs[p]++;
				if (d > maxd[p])
					maxd[p] = d;
			}
			count[p] += n;
			off += g.plane_bytes(p);
		}
	}
	const char *names[3] = { "Y", "Cb", "Cr" };
	bool ok = true;
	for (int p = 0; p < 3; p++)
	{
		double mse = se[p] / double(count[p]);
		double psnr = mse == 0 ? INFINITY : 10 * log10(peak * peak / mse);
		bool plane_ok = maxd[p] <= max_allowed && psnr >= min_psnr;
		ok = ok && plane_ok;
		printf("%s:%s maxdiff=%ld differing=%zu/%zu psnr=%.2f dB\n", names[p], plane_ok ? "" : " OUT OF TOLERANCE",
		       maxd[p], diffs[p], count[p], psnr);
	}
	return ok ? 0 : 1;
}
