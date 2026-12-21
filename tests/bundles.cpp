// A light-ray bundle's grid point, bundlePoint(origin, cell, jitter, width), against its specification on the CPU
// build/bundles-cpu
// The point of grid cell `cell` (0..63, column cell % 8, row cell / 8) with `jitter` in [0,1)^2 inside the cell, in a
// square of side `width` at `origin` (in [0,2)^2), folded into [0,1]^2 by mirroring with period 2 per coordinate.
// 1. Exact: every cell's point for jitters at the cell's corners, centre and random, origins random and straddling
//    each of the four edges and the four corners of [0,1]^2, equals the specification's within 1e-5 and lies in
//    [0,1]^2.
// 2. Uniform: with origin uniform on [0,2)^2 and jitter on [0,1)^2, each cell's point is uniform on [0,1]^2. Per width
//    and cell, 65536 points into 16 x 16 bins; per width, all cells' points into 1024 bins per coordinate. Each
//    histogram's chi-square fails above its quantile at p = 1e-6 (Wilson-Hilferty), so that the 264 histograms of
//    a correct bundlePoint fail together with a probability under 3e-4.
#include <stdio.h>
#include <math.h>
#include <stdint.h>
#include <vector>
#include <algorithm>
#include "pathtracer.cpp"

using V2 = Vector<float, 2>;
static const float WIDTHS[] = {0.02f, 0.125f, 0.5f, 1.0f};
static const uint32_t CELL_SAMPLES = 65536, BINS = 16, FINE_BINS = 1024;
static const double Z_FAIL = 4.7534243, TOLERANCE = 1e-5;  // The standard normal's quantile at 1 - 1e-6

static uint64_t state = 0x9E3779B97F4A7C15ull;
static float uniform() {  // splitmix64, 24 bits: [0, 1)
    uint64_t z = (state += 0x9E3779B97F4A7C15ull);
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ull;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBull;
    return float((z ^ (z >> 31)) >> 40) * 0x1p-24f;
}
// The specification's fold, in double: period 2, [1, 2) mirrored back onto (0, 1]
static double fold(double x) {
    x = fmod(x, 2.0);
    return x > 1.0 ? 2.0 - x : x;
}
// Chi-square's quantile at 1 - 1e-6 for k degrees of freedom, Wilson-Hilferty
static double chiLimit(double k) {
    const double h = 2.0 / (9.0 * k);
    return k * pow(1.0 - h + Z_FAIL * sqrt(h), 3.0);
}

static int failed = 0;
static long exact_checks = 0, exact_misses = 0, outside = 0;
static void exact(V2 origin, uint32_t cell, V2 jitter, float width) {
    const V2 got = bundlePoint_0(origin, cell, jitter, width);
    const double x = fold(double(origin.x) + width * ((cell % 8u) + double(jitter.x)) / 8.0);
    const double y = fold(double(origin.y) + width * ((cell / 8u) + double(jitter.y)) / 8.0);
    exact_checks++;
    if (!(got.x >= 0.0f && got.x <= 1.0f && got.y >= 0.0f && got.y <= 1.0f)) {
        if (outside++ < 10) printf("  outside [0,1]^2: origin %g %g cell %u jitter %g %g width %g -> %g %g\n",
            origin.x, origin.y, cell, jitter.x, jitter.y, width, got.x, got.y);
    }
    if (!(fabs(got.x - x) <= TOLERANCE && fabs(got.y - y) <= TOLERANCE)) {
        if (exact_misses++ < 10) printf("  off: origin %g %g cell %u jitter %g %g width %g -> %g %g, wanted %g %g\n",
            origin.x, origin.y, cell, jitter.x, jitter.y, width, got.x, got.y, x, y);
    }
}

int main() {
    // 1. Exact, edges and corners: the square straddles x = 0 (origin by 2), x = 1, y = 0, y = 1 and their corners
    const float JITTERS[] = {0.0f, 0.5f, 0.99999994f};
    for (const float width : WIDTHS) {
        const float lo = 2.0f - 0.5f * width, hi = 1.0f - 0.5f * width, mid = 0.5f - 0.5f * width;
        const V2 origins[] = {V2(lo, mid), V2(hi, mid), V2(mid, lo), V2(mid, hi),
            V2(lo, lo), V2(hi, lo), V2(lo, hi), V2(hi, hi), V2(0.0f, 0.0f), V2(1.0f, 1.0f)};
        for (const V2 origin : origins)
            for (uint32_t cell = 0; cell < 64; cell++)
                for (const float jx : JITTERS)
                    for (const float jy : JITTERS) exact(origin, cell, V2(jx, jy), width);
        for (int i = 0; i < 100000; i++)
            exact(V2(2.0f * uniform(), 2.0f * uniform()), uint32_t(uniform() * 64), V2(uniform(), uniform()), width);
    }
    printf("exact: %ld points, %ld off the specification, %ld outside [0,1]^2%s\n", exact_checks, exact_misses,
        outside, exact_misses || outside ? "  FAILED" : "");
    failed += exact_misses > 0 || outside > 0;

    // 2. Uniform per cell and, finer, per coordinate over all cells
    const double cell_limit = chiLimit(BINS * BINS - 1), fine_limit = chiLimit(FINE_BINS - 1);
    for (const float width : WIDTHS) {
        std::vector<double> fine_x(FINE_BINS, 0), fine_y(FINE_BINS, 0);
        double worst = 0;
        uint32_t worst_cell = 0;
        int cells_failed = 0;
        for (uint32_t cell = 0; cell < 64; cell++) {
            std::vector<double> bins(BINS * BINS, 0);
            for (uint32_t i = 0; i < CELL_SAMPLES; i++) {
                const V2 p = bundlePoint_0(V2(2.0f * uniform(), 2.0f * uniform()), cell, V2(uniform(), uniform()),
                    width);
                const uint32_t bx = std::min(uint32_t(p.x * BINS), BINS - 1), by = std::min(uint32_t(p.y * BINS),
                    BINS - 1);
                bins[by * BINS + bx]++;
                fine_x[std::min(uint32_t(p.x * FINE_BINS), FINE_BINS - 1)]++;
                fine_y[std::min(uint32_t(p.y * FINE_BINS), FINE_BINS - 1)]++;
            }
            const double expected = double(CELL_SAMPLES) / (BINS * BINS);
            double chi = 0;
            for (const double n : bins) chi += (n - expected) * (n - expected) / expected;
            if (chi > worst) worst = chi, worst_cell = cell;
            cells_failed += chi > cell_limit;
        }
        const double fine_expected = 64.0 * CELL_SAMPLES / FINE_BINS;
        double chi_x = 0, chi_y = 0;
        for (uint32_t b = 0; b < FINE_BINS; b++)
            chi_x += (fine_x[b] - fine_expected) * (fine_x[b] - fine_expected) / fine_expected,
                chi_y += (fine_y[b] - fine_expected) * (fine_y[b] - fine_expected) / fine_expected;
        const bool bad = cells_failed > 0 || chi_x > fine_limit || chi_y > fine_limit;
        printf("uniform, width %g: %d of 64 cells over chi-square %.1f (255 bins of freedom; worst cell %u, %.1f); "
            "x %.1f, y %.1f of limit %.1f (1023)%s\n", width, cells_failed, cell_limit, worst_cell, worst, chi_x,
            chi_y, fine_limit, bad ? "  FAILED" : "");
        failed += bad;
    }
    printf("%s\n", failed ? "FAILED" : "ok");
    return failed;
}
