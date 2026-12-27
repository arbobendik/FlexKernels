#include <stdio.h>
#include <stdint.h>
#include <math.h>
#include <vector>
#include <algorithm>
#include <array>
#include <set>

// The tensor the generation's passes write and the draws read: S x S x NOISE_LAYERS texels, two ranks each as
// channel 0 | channel 1 << 16
#define FK_BLUE_NOISE
static const uint32_t S = 64, T = 32;
static std::vector<uint32_t> tensor(S * S * T);
static uint32_t fkBlueNoise(uint32_t x, uint32_t y, uint32_t t) { return tensor[(t * S + y) * S + x]; }
static uint32_t fkBlueNoiseSize() { return S; }
#include <noise.cpp>

// Rank of channel c at texel (x, y) of layer t
static uint32_t rank(uint32_t x, uint32_t y, uint32_t t, int c) { return fkBlueNoise(x, y, t) >> (16 * c) & 0xFFFF; }

// Variance of channel c blurred by a Gaussian of sigma 2 within each layer (space) or along each pixel (time):
// low-frequency power, which blue noise lacks
static double blurred(bool space, int c) {
    double w[13], sum = 0;
    for (int d = -6; d <= 6; d++) sum += w[d + 6] = exp(-d * d / 8.0);
    double v = 0, v2 = 0;
    for (uint32_t t = 0; t < T; t++) for (uint32_t y = 0; y < S; y++) for (uint32_t x = 0; x < S; x++) {
        double b = 0;
        if (space) {
            for (int dy = -6; dy <= 6; dy++) for (int dx = -6; dx <= 6; dx++)
                b += w[dx + 6] * w[dy + 6] * rank((x + dx + S) % S, (y + dy + S) % S, t, c);
            b /= sum * sum;
        } else {
            for (int dt = -6; dt <= 6; dt++) b += w[dt + 6] * rank(x, y, (t + dt + T) % T, c);
            b /= sum;
        }
        v += b / 65536, v2 += b / 65536 * b / 65536;
    }
    const double n = double(S) * S * T;
    return v2 / n - v / n * (v / n);
}

// Each layer's ranks of channel c, sorted
static std::vector<uint32_t> layers(int c) {
    std::vector<uint32_t> sorted(tensor.size());
    for (size_t i = 0; i < tensor.size(); i++) sorted[i] = tensor[i] >> (16 * c) & 0xFFFF;
    for (uint32_t t = 0; t < T; t++) std::sort(sorted.begin() + t * S * S, sorted.begin() + (t + 1) * S * S);
    return sorted;
}

// Bounds above the 0.078 and 0.172 that 24 sweeps reach on the worse channel, far below white's 1
static const double SPACE_BOUND = 0.15, TIME_BOUND = 0.3;

// Numbers of a path's first two vertices on sample k, over an S x S image's paths
static std::set<std::array<float, 4>> paths(uint32_t k) {
    std::set<std::array<float, 4>> drawn;
    for (uint32_t y = 0; y < S; y++) for (uint32_t x = 0; x < S; x++) {
        const uint32_t origin = noiseOrigin(Vector<uint32_t, 2>(x, y), k);
        std::array<float, 4> path;
        for (uint32_t i = 0; i < 4; i++) path[i] = draw(noiseAddress(origin, i / 2), i % 2 ? 4 : 3).value;
        drawn.insert(path);
    }
    return drawn;
}

int main() {
    RWStructuredBuffer<uint32_t> passes = {tensor.data(), tensor.size()};
    for (uint32_t t = 0; t < T; t++) for (uint32_t y = 0; y < S; y++) for (uint32_t x = 0; x < S; x++)
        tensor[(t * S + y) * S + x] = noiseWhite(x, y, t, S);
    const std::vector<uint32_t> start[2] = {layers(0), layers(1)};
    bool distinct = true;
    for (int c = 0; c < 2; c++) for (uint32_t i = 0; i < S * S * T; i++)
        distinct &= start[c][i] == i % (S * S) * (65536 / (S * S)) + 32768 / (S * S);
    // Each layer's numbers of mean 0.5, to half a rank
    double mean = 0;
    for (uint32_t i = 0; i < S * S; i++) mean += (start[0][i] + 0.5) / 65536 / (S * S);
    distinct &= fabs(mean - 0.5) < 1e-5;
    // No texel reads as unbound, 0xFFFFFFFF
    for (uint32_t i = 0; i < S * S * T; i++) distinct &= tensor[i] != 0xFFFFFFFFu;
    const double white[4] = {blurred(true, 0), blurred(true, 1), blurred(false, 0), blurred(false, 1)};
    const int SWEEPS = 24;
    for (int sweep = 0; sweep < SWEEPS; sweep++) for (uint32_t colour = 0; colour < 8; colour++)
        for (uint32_t block = 0; block < (S / 16) * (S / 16) * (T / 16); block++)
            noiseSweepBlock_0(passes, sweep, colour, block, S);
    // The worse channel's low-frequency power against white's
    const double space = std::max(blurred(true, 0) / white[0], blurred(true, 1) / white[1]);
    const double time = std::max(blurred(false, 0) / white[2], blurred(false, 1) / white[3]);
    const bool uniform = layers(0) == start[0] && layers(1) == start[1];
    const bool ok = distinct && uniform && space < SPACE_BOUND && time < TIME_BOUND;
    printf("blue noise %ux%ux%u, %d sweeps: start a permutation of every layer's channels %s, the swaps keep each "
        "layer's ranks %s; low-frequency power against white, the worse channel, in space %.3f (< %.2f), in time %.3f "
        "(< %.2f)%s\n", S, S, T, SWEEPS,
        distinct ? "yes" : "NO", uniform ? "yes" : "NO", space, SPACE_BOUND, time, TIME_BOUND,
        ok ? "" : "  FAILED");
    // Paths of sample 1024 + k that sample k traced already, as light paths do whichever pixel they start from
    uint32_t repeated = 0;
    const std::set<std::array<float, 4>> earlier = paths(33);
    for (const std::array<float, 4>& path : paths(1024 + 33)) repeated += earlier.count(path);
    printf("paths of an image repeated 1024 samples later: %u of %u%s\n", repeated, S * S, repeated ? "  FAILED" : "");
    // Exact raw tensor lookup matching noiseTexel's address & layer mapping (without rank permutation)
    auto rawTexel = [&](uint32_t addr, uint32_t v) {
        const uint32_t f = addr >> 22, e = f / T;
        const uint32_t moved = stream(addr & ~((S - 1u) * 2049u | (T - 1u) << 22), v);
        const Vector<uint32_t, 2> ov = noiseOffset(v, S), oe = noiseOffset(4096u + e, S);
        const uint32_t ax = ((addr & 2047u) + ov.x + oe.x + moved) & (S - 1u);
        const uint32_t ay = (((addr >> 11) & 2047u) + ov.y + oe.y + (moved >> 16)) & (S - 1u);
        const uint32_t layer = (f + (e * 2654435769u >> 27)) % T;
        return tensor[(layer * S + ay) * S + ax];
    };
    // Verify draw == drawPair, exact raw tensor on e == 0 and excluded vars (incl. DoF 15), and stages on 6 masked vars
    const uint32_t DIR_MASK = 0x284Bu;
    bool consistent = true;
    for (uint32_t v = 0; v < 17; v++) {
        const bool is_dir = ((DIR_MASK >> v) & 1u) != 0;
        bool mid_diff = false, hi_wrap = false;
        for (uint32_t k : {0u, 15u, 31u, 32u, 99u, 255u, 256u, 387u, 513u, 769u, 1023u}) {
            const uint32_t addr = noiseAddress(noiseOrigin(Vector<uint32_t, 2>(k % S, (k * 7 + v) % S), k), 1);
            const Vector<float, 2> p = drawPair(addr, v);
            consistent &= draw(addr, v).value == p.x && draw(addr, v | 0x80000000u).value == p.y;
            const uint32_t raw = rawTexel(addr, v), raw0 = raw & 0xFFFFu, raw1 = raw >> 16;
            const uint32_t r0 = uint32_t(p.x * 65536.0f), r1 = uint32_t(p.y * 65536.0f), e = (addr >> 22) / T;
            if (e == 0 || !is_dir) {
                consistent &= r0 == raw0 && r1 == raw1;
            } else if (e < 8) {
                consistent &= (r0 >> 11) == (raw0 >> 11) && (r1 >> 11) == (raw1 >> 11);
                mid_diff |= (r0 != raw0 || r1 != raw1);
            } else {
                consistent &= (r0 >> 12) == (raw0 >> 12);
                hi_wrap |= (r1 >> 12) != (raw1 >> 12);
            }
        }
        if (is_dir) consistent &= mid_diff && hi_wrap;
    }
    // Blue-noise retention at 64..1024 spp on dir var 3 (u.x, u.y, x+y<1, phi<.5)
    auto sppBlur = [&](uint32_t spp, double out[4]) {
        double img[4][S * S] = {}, w[13], ws = 0;
        for (int d = -6; d <= 6; d++) ws += w[d + 6] = exp(-d * d / 8.0);
        for (uint32_t y = 0; y < S; y++) for (uint32_t x = 0; x < S; x++) {
            double a[4] = {};
            for (uint32_t k = 0; k < spp; k++) {
                const Vector<float, 2> u = drawPair(noiseAddress(noiseOrigin(Vector<uint32_t, 2>(x, y), k), 0), 3u);
                a[0] += u.x; a[1] += u.y; a[2] += (u.x + u.y < 1.0f ? 1.0 : 0.0); a[3] += (u.y < 0.5f ? 1.0 : 0.0);
            }
            for (int m = 0; m < 4; m++) img[m][y * S + x] = a[m] / spp;
        }
        double w2 = 0; for (int d = -6; d <= 6; d++) w2 += (w[d + 6] / ws) * (w[d + 6] / ws);
        const double s = w2 * w2 / spp;
        const double wv[4] = {s / 12.0, s / 12.0, 0.25 * s, 0.25 * s};
        for (int m = 0; m < 4; m++) {
            double mean = 0, var = 0;
            for (uint32_t i = 0; i < S * S; i++) mean += img[m][i];
            mean /= S * S;
            for (uint32_t y = 0; y < S; y++) for (uint32_t x = 0; x < S; x++) {
                double b = 0;
                for (int dy = -6; dy <= 6; dy++) for (int dx = -6; dx <= 6; dx++)
                    b += w[dx + 6] * w[dy + 6] * img[m][((y + dy + S) % S) * S + (x + dx + S) % S];
                const double d = b / (ws * ws) - mean;
                var += d * d;
            }
            out[m] = (var / (S * S)) / wv[m];
        }
    };
    double b64[4], b256[4], b512[4], b1k[4];
    sppBlur(64u, b64); sppBlur(256u, b256); sppBlur(512u, b512); sppBlur(1024u, b1k);
    // Tight bounds past 256 spp reject premature e>=1 ch1 wrap (~0.305+ at 512 only; at 1024 the refused form gives
    // 0.257, 0.361, 0.272 and only u.y crosses its limit)
    const bool bn_ok = b64[1] < 0.15 && b64[2] < 0.30 && b64[3] < 0.25
        && b256[1] < 0.15 && b256[2] < 0.30 && b256[3] < 0.25
        && b512[0] < 0.12 && b512[1] < 0.28 && b512[2] < 0.27 && b512[3] < 0.27
        && b1k[0] < 0.12 && b1k[1] < 0.35 && b1k[2] < 0.30 && b1k[3] < 0.29;
    printf("blue noise dir (u.x,u.y,x+y<1,phi<.5): 64 %.3f %.3f %.3f %.3f | 256 %.3f %.3f %.3f %.3f | "
        "512 %.3f %.3f %.3f %.3f | 1k %.3f %.3f %.3f %.3f%s\n",
        b64[0], b64[1], b64[2], b64[3], b256[0], b256[1], b256[2], b256[3],
        b512[0], b512[1], b512[2], b512[3], b1k[0], b1k[1], b1k[2], b1k[3], bn_ok ? "" : "  FAILED");
    // High-spp convergence on narrow directional targets (dir, skyCDF, phase1, bdptEmitStart, bdptCone)
    auto fold = [](double x) { const double f = x - 2.0 * floor(0.5 * x); return f > 1.0 ? 2.0 - f : f; };
    auto targetSE = [&](int kind, double deg, uint32_t spp, double& out_mean) {
        const double n_ior = kind == 3 ? 1.0 : 1.333, cos_r = cos(deg * M_PI / 180.0);
        const double sin_el = sin(30.0 * M_PI / 180.0), cos_el = cos(30.0 * M_PI / 180.0);
        const double cos_o = cos(70.0 * M_PI / 180.0);
        const int SW = 2048, SH = 1024, W = 16, NA = 16;
        std::vector<double> marginal;
        double exact = kind == 4 ? (1.0 - cos_r) / (1.0 - cos_o) : 0.5 * (1.0 - cos_r);
        if (kind == 0 || kind == 3) {
            exact = 0.0;
            const double dcos = (1.0 - cos_r) / 80, dphi = 2.0 * M_PI / 80;
            for (int ir = 0; ir < 80; ir++) {
                const double c = cos_r + (ir + 0.5) * dcos, s = sqrt(std::max(0.0, 1.0 - c * c));
                for (int ip = 0; ip < 80; ip++) {
                    const double oz = c * sin_el + s * cos((ip + 0.5) * dphi) * cos_el;
                    if (oz > 0.0) exact += (oz / (M_PI * n_ior * n_ior)) * dcos * dphi;
                }
            }
        } else if (kind == 1) {
            marginal.resize(SH); double tot = 0.0;
            for (int r = 0; r < SH; r++) { tot += sin((r + 0.5) * M_PI / SH); marginal[r] = tot; }
            for (int r = 0; r < SH; r++) marginal[r] /= tot;
        }
        double sx[NA], sy[NA], sums[NA] = {};
        for (int ia = 0; ia < NA; ia++) {
            const double az = 2.0 * M_PI * ia / NA;
            sx[ia] = cos_el * cos(az); sy[ia] = cos_el * sin(az);
        }
        for (uint32_t k = 0; k < spp; k++) for (int py = 0; py < W; py++) for (int px = 0; px < W; px++) {
            const uint32_t addr = noiseAddress(noiseOrigin(Vector<uint32_t, 2>(px, py), k), 0);
            if (kind == 0) {
                const Vector<float, 2> u = drawPair(addr, 3u);
                const double sw = sqrt(std::max(0.0, 1.0 - double(u.x))), s2 = (n_ior * n_ior) * (1.0 - double(u.x));
                if (s2 >= 1.0) continue;
                const double ca = sqrt(1.0 - s2), phi = 2.0 * M_PI * double(u.y);
                const double ax = n_ior * sw * cos(phi), ay = n_ior * sw * sin(phi), azc = ca * sin_el;
                for (int ia = 0; ia < NA; ia++) if (ax * sx[ia] + ay * sy[ia] + azc >= cos_r) sums[ia] += 1.0;
            } else if (kind == 1) {
                const Vector<float, 2> rc = drawPair(addr, 6u), ruv = drawPair(addr, 7u);
                const auto it = std::lower_bound(marginal.begin(), marginal.end(), double(rc.x));
                const int row = std::min(int(it - marginal.begin()), SH - 1);
                const int col = std::min(int(double(rc.y) * SW), SW - 1);
                const double phi = (col + double(ruv.x)) / SW * (2.0 * M_PI);
                const double th = (row + double(ruv.y)) / SH * M_PI;
                const double dx = sin(th) * cos(phi), dy = sin(th) * sin(phi), dz = cos(th);
                for (int ia = 0; ia < NA; ia++) if (dx * sx[ia] + dy * sy[ia] + dz * sin_el >= cos_r) sums[ia] += 1.0;
            } else if (kind == 2) {
                const Vector<float, 2> u = drawPair(addr, 11u);
                const double z = 1.0 - 2.0 * double(u.x), r = sqrt(std::max(0.0, 1.0 - z * z));
                const double phi = 2.0 * M_PI * double(u.y), dx = r * cos(phi), dy = r * sin(phi);
                for (int ia = 0; ia < NA; ia++) if (dx * sx[ia] + dy * sy[ia] + z * sin_el >= cos_r) sums[ia] += 1.0;
            } else {
                const uint32_t sh = noiseAddress(noiseOrigin(Vector<uint32_t, 2>(px & ~7, py & ~7), k), 128u);
                const uint32_t la = noiseAddress(noiseOrigin(Vector<uint32_t, 2>(px, py), k), 128u);
                const uint32_t cell = uint32_t((px & 7) | ((py & 7) << 3));
                const Vector<float, 2> org = drawPair(sh, 13u), jit = drawPair(la, 3u);
                const double w = kind == 3 ? 0.02 : std::min(0.0875 / (2.0 * acos(cos_o)), 1.0);
                const double qx = fold(2.0 * double(org.x) + w * ((cell % 8u) + double(jit.x)) / 8.0);
                const double qy = fold(2.0 * double(org.y) + w * ((cell / 8u) + double(jit.y)) / 8.0);
                double dz, sr, phi;
                if (kind == 3) {
                    dz = sqrt(std::max(0.0, 1.0 - qx)); sr = sqrt(std::max(0.0, qx)); phi = 2.0 * M_PI * qy;
                } else {
                    const double ax = 2.0 * qx - 1.0, ay = 2.0 * qy - 1.0;
                    const bool wide = fabs(ax) > fabs(ay);
                    const double r = wide ? ax : ay;
                    const double p = wide ? 0.25 * M_PI * ay / ax : 0.5 * M_PI - 0.25 * M_PI * ax / ay;
                    const double dx0 = r == 0.0 ? 0.0 : r * cos(p), dy0 = r == 0.0 ? 0.0 : r * sin(p);
                    const double tx = dx0 * dx0 + dy0 * dy0;
                    double ty = atan2(dy0, dx0) * 0.5 / M_PI; ty -= floor(ty);
                    const double rise = tx * (1.0 - cos_o);
                    dz = 1.0 - rise; sr = sqrt(std::max(0.0, rise * (2.0 - rise)));
                    phi = 2.0 * M_PI * (ty + double(draw(sh, 16u).value));
                }
                const double dx = sr * cos(phi), dy = sr * sin(phi);
                for (int ia = 0; ia < NA; ia++) if (dx * sx[ia] + dy * sy[ia] + dz * sin_el >= cos_r) sums[ia] += 1.0;
            }
        }
        double mean = 0.0, var = 0.0;
        for (int ia = 0; ia < NA; ia++) { sums[ia] = (sums[ia] / (double(spp) * W * W)) / exact; mean += sums[ia]; }
        mean /= NA;
        for (int ia = 0; ia < NA; ia++) var += (sums[ia] - mean) * (sums[ia] - mean);
        out_mean = mean;
        return sqrt(var / (NA * (NA - 1)));
    };
    bool converged = true;
    const struct { const char* name; int kind; double deg; } targets[6] = {
        {"dir 0.5deg el=30", 0, 0.5}, {"dir 10deg el=30", 0, 10.0},
        {"skyCDF 0.5deg el=30", 1, 0.5}, {"phase1 sphere 0.5deg el=30", 2, 0.5},
        {"bdpt emit 0.5deg el=30", 3, 0.5}, {"bdpt cone 0.5deg el=30", 4, 0.5}};
    for (int i = 0; i < 6; i++) {
        double m_lo = 0, m_hi = 0;
        const double se_lo = targetSE(targets[i].kind, targets[i].deg, 2048, m_lo);
        const double se_hi = targetSE(targets[i].kind, targets[i].deg, 32768, m_hi);
        const double drop = se_lo / se_hi;
        const bool pass = fabs(m_hi - 1.0) < std::max(3.5 * se_hi, 0.03) && drop > 2.0;
        converged &= pass;
        printf("convergence %s: 2k %.4f+-%.4f -> 32k %.4f+-%.4f (drop %.2fx)%s\n",
            targets[i].name, m_lo, se_lo, m_hi, se_hi, drop, pass ? "" : "  FAILED");
    }
    printf("pair consistency & stages across epochs: %s\n", consistent ? "yes" : "NO  FAILED");
    return !ok || repeated || !consistent || !bn_ok || !converged;
}
