#include <cstdio>
#include <cmath>
#include <algorithm>
#include <vector>
#include "pathtracer.cpp"
using V = Vector<float, 3>; using V2 = Vector<float, 2>; using V4 = Vector<float, 4>;
static const double PI_D = 3.14159265358979323846;
static V4 rec[3]; static const unsigned g_no = 32, g_nt = 128, g_np = 64;
static std::vector<V4> g_rows, g_cols;
// Matches flex-cuda-pt bakeHair longitudinal M_p quadrature with energy-conserving Fresnel azimuthal N_p
static void bake(double rough, double coat_in, double alpha_deg) {
    const auto var = [](double r) { r = std::max(r, 0.001); return std::pow(0.726 * r + 0.812 * r * r + 3.7 * std::pow(r, 20), 2); };
    const double v = var(rough), coat = std::max(1.0 - coat_in, 1e-3), v0 = var(rough * coat), alpha = alpha_deg * PI_D / 180;
    const double w = std::max(std::sqrt(v) / 2, 1e-5), vs[4] = {v0, v / 4, 4 * v, 4 * v}, tilts[4] = {-2, 1, 4, 0}, widths[4] = {w * coat, w / 2, 2 * w, 2 * w};
    const double gx[4] = {-0.8611363116, -0.3399810436, 0.3399810436, 0.8611363116}, gw[4] = {0.3478548451, 0.6521451549, 0.6521451549, 0.3478548451};
    const auto logI0 = [](double x) { x = std::abs(x); return x < 500 ? std::log(std::cyl_bessel_i(0.0, x)) : x - std::log(2 * PI_D * x) / 2 + std::log1p(1 / (8 * x) + 9 / (128 * x * x)); };
    rec[0] = V4(float(w), float(coat), float(alpha), 0); rec[1] = V4(float(g_no), float(g_nt), float(g_np), 16); rec[2] = V4(1, 1, 1, 1);
    g_rows.assign(size_t(g_no) * (g_nt + 1), V4(0, 0, 0, 0)); g_cols.assign(size_t(g_no) * 16 * (g_np + 2), V4(0, 0, 0, 0));
    for (unsigned o = 0; o < g_no; ++o) {
        const double to = PI_D * o / (g_no - 1) - PI_D / 2, f = 0.0465 + 0.9535 * std::pow(1 - std::cos(to), 5);
        double a_row[4] = {};
        for (unsigned i = 0; i <= g_nt; ++i) {
            g_rows[size_t(o) * (g_nt + 1) + i] = V4(float(a_row[0]), float(a_row[1]), float(a_row[2]), float(a_row[3]));
            if (i == g_nt) break;
            for (int p = 0; p < 4; ++p) {
                const double cone = tilts[p] * alpha - to, a = std::asinh(PI_D / widths[p]), tilted = to - tilts[p] * alpha;
                for (int g = 0; g < 4; ++g) {
                    const double u = (i + 0.5 + gx[g] / 2) * 2 / g_nt - 1, ti = cone + widths[p] * std::sinh(u * a);
                    if (std::abs(ti) >= PI_D / 2) continue;
                    const double lm = -std::sin(ti) * std::sin(tilted) / vs[p] + logI0(std::cos(ti) * std::cos(tilted) / vs[p]) - std::log(vs[p]) - 1 / vs[p] - std::log1p(-std::exp(-2 / vs[p]));
                    a_row[p] += gw[g] / 2 * std::exp(lm) * std::cos(ti) * widths[p] * std::cosh(u * a) * a * 2 / g_nt;
                }
            }
        }
        for (unsigned k = 0; k < 16; ++k) {
            const double th = k / 15.0, a1 = (1 - f) * (1 - f) * th, a2 = a1 * th * f, en[4] = {f, a1, a2, a2 > 0 ? a2 * th * f / (1 - th * f) : 0}, mod[4] = {0.4, -0.4, 0.2, 0.0};
            double a_col[4] = {};
            for (unsigned j = 0; j <= g_np + 1; ++j) {
                g_cols[(o * 16 + k) * (g_np + 2) + j] = V4(float(a_col[0]), float(a_col[1]), float(a_col[2]), float(a_col[3]));
                for (int p = 0; p < 4; ++p) a_col[p] += en[p] * (1 + mod[p] * std::cos(((j % g_np) + 0.5) * 2 * PI_D / g_np)) / g_np;
            }
        }
    }
}
V4 HookScene_hairRecord_0(uint32_t i) { return rec[i]; }
V4 HookScene_hairTexel_0(uint32_t img, V2 uv) {
    const bool col = img >= 2; const unsigned W = col ? g_np + 2 : g_nt + 1, H = col ? 16 * g_no : g_no;
    const auto& buf = col ? g_cols : g_rows;
    const float fx = std::clamp(uv.x * W - 0.5f, 0.0f, float(W - 1)), fy = std::clamp(uv.y * H - 0.5f, 0.0f, float(H - 1));
    const unsigned x0 = unsigned(fx), x1 = std::min(x0 + 1, W - 1), y0 = unsigned(fy), y1 = std::min(y0 + 1, H - 1);
    const float tx = fx - x0, ty = fy - y0;
    return (buf[size_t(y0) * W + x0] * V4(1 - tx) + buf[size_t(y0) * W + x1] * V4(tx)) * V4(1 - ty)
         + (buf[size_t(y1) * W + x0] * V4(1 - tx) + buf[size_t(y1) * W + x1] * V4(tx)) * V4(ty);
}
int main() {
    int failed = 0; const V fiber(0, 0, 1), white(1, 1, 1);
    struct Case { const char* name; double rough, coat, alpha, deg; };
    const Case CASES[] = { {"control r=0.3 coat=0 +87deg", 0.3, 0.0, 2.0, 87.0}, {"grazing r=0.05 coat=0.90 +87deg", 0.05, 0.90, 2.0, 87.0},
        {"grazing r=0.05 coat=0.95 +87deg", 0.05, 0.95, 2.0, 87.0}, {"grazing r=0.05 coat=0.90 -87deg", 0.05, 0.90, 2.0, -87.0}, {"offset 10deg r=0.05 coat=0.90 +80deg", 0.05, 0.90, 10.0, 80.0} };
    for (const Case& c : CASES) {
        bake(c.rough, c.coat, c.alpha);
        const double rad = c.deg * PI_D / 180; const V in_dir(-float(std::cos(rad)), 0, -float(std::sin(rad)));
        const int N = 1 << 16; double sum = 0, sum2 = 0, peak = 0;
        for (int i = 0; i < N; ++i) { const double w = sampleBakedHair_hook(fiber, white, white, in_dir, hash(i + 1)).throughput.x; sum += w; sum2 += w * w; if (w > peak) peak = w; }
        const double mean = sum / N, se = std::sqrt(std::max(sum2 / N - mean * mean, 0.0) / N);
        const bool ok = std::isfinite(mean) && std::fabs(mean - 1.0) < 0.01 && peak < 2.0; failed += !ok;
        printf("%-36s mean=%.5f +- %.5f peak=%.2f%s\n", c.name, mean, se, peak, ok ? "" : "  FAILED");
    }
    bake(0.05, 0.90, 2.0); const V col(0.7f, 0.3f, 0.1f), in_dir(-float(std::cos(87.0 * PI_D / 180)), 0, -float(std::sin(87.0 * PI_D / 180)));
    const int N = 1 << 16, NT = 16384, NP = 64; double s_rgb[3] = {}, q_rgb[3] = {}, p_int = 0; int leaks = 0;
    for (int i = 0; i < N; ++i) { const SampleBSDF s = sampleBakedHair_hook(fiber, col, white, in_dir, hash(2 * i + 1)); s_rgb[0] += s.throughput.x / N; s_rgb[1] += s.throughput.y / N; s_rgb[2] += s.throughput.z / N; }
    for (int it = 0; it < NT; ++it) {
        const double th = -PI_D / 2 + (it + 0.5) * PI_D / NT, ct = std::cos(th), st = std::sin(th), w = ct * (PI_D / NT) * (2 * PI_D / NP);
        for (int ip = 0; ip < NP; ++ip) {
            const double ph = (ip + 0.5) * 2 * PI_D / NP;
            const SampleBSDF e = connectBakedHair_hook(fiber, col, white, in_dir, V(float(ct * std::cos(ph)), float(ct * std::sin(ph)), float(st)));
            p_int += e.pdf * w; q_rgb[0] += e.throughput.x * e.pdf * w; q_rgb[1] += e.throughput.y * e.pdf * w; q_rgb[2] += e.throughput.z * e.pdf * w;
            if (e.pdf == 0 && (e.throughput.x > 0 || e.throughput.y > 0 || e.throughput.z > 0)) leaks++;
        }
    }
    const bool cok = leaks == 0 && std::fabs(p_int - 1.0) < 0.005 && std::fabs(s_rgb[0] - q_rgb[0]) < 0.005 && std::fabs(s_rgb[1] - q_rgb[1]) < 0.005 && std::fabs(s_rgb[2] - q_rgb[2]) < 0.005;
    failed += !cok; printf("colored +87deg: sample=(%.4f,%.4f,%.4f) quad=(%.4f,%.4f,%.4f) pdf_int=%.5f leaks=%d%s\n", s_rgb[0], s_rgb[1], s_rgb[2], q_rgb[0], q_rgb[1], q_rgb[2], p_int, leaks, cok ? "" : "  FAILED");
    return failed > 0;
}
