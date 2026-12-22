// Forms for the light a rough dielectric's facets stop, against a walk with heights (Heitz et al. 2016), double precision
// n = eta below / eta above, alpha = roughness^2, side 0 above (air), 1 below (glass)
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <string.h>
#include <random>
#include <thread>
#include <vector>
#include <atomic>
using namespace std;
const double PI = 3.14159265358979;
const int N = 48, MU = 8, PHI = 12, BINS = 2 * MU * PHI;
struct V { double x, y, z; };
static V operator*(double s, V a) { return {s * a.x, s * a.y, s * a.z}; }
static V operator+(V a, V b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
static double dot(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static V unit(V a) { return (1 / sqrt(dot(a, a))) * a; }
struct Rng { mt19937_64 g; double operator()() { return (g() >> 11) * 0x1p-53; } };
static double lambda(V w, double a) {  // Smith, negative below
    const double t2 = a * a * (w.x * w.x + w.y * w.y) / max(w.z * w.z, 1e-300);
    return (-1 + (w.z > 0 ? 1 : -1) * sqrt(1 + t2)) / 2;
}
static double G1(double mu, double a) { return mu > 0 ? 2 * mu / (mu + sqrt(a * a + (1 - a * a) * mu * mu)) : 0; }
static V vndf(V w, double a, Rng& u) {  // Heitz 2018, for w above or below the horizon
    const V h = unit({a * w.x, a * w.y, w.z});
    const double l = h.x * h.x + h.y * h.y;
    const V t1 = l > 0 ? V{-h.y / sqrt(l), h.x / sqrt(l), 0} : V{1, 0, 0};
    const V t2 = {h.y * t1.z - h.z * t1.y, h.z * t1.x - h.x * t1.z, h.x * t1.y - h.y * t1.x};
    const double r = sqrt(u()), p = 2 * PI * u(), s = 0.5 * (1 + h.z), x = r * cos(p);
    const double y = (1 - s) * sqrt(max(0.0, 1 - x * x)) + s * r * sin(p);
    const V n = x * t1 + y * t2 + sqrt(max(0.0, 1 - x * x - y * y)) * h;
    return unit({a * n.x, a * n.y, max(1e-12, n.z)});
}
// A meeting with a facet of the VNDF of -d, d in the frame whose z points to the side it travels on; crossed: refracted.
// ratio = eta of that side / eta of the other
static V meet(V d, double a, double ratio, Rng& u, bool& crossed) {
    const V v = -1 * d, h = vndf(v, a, u);
    const double c = dot(v, h), s2 = ratio * ratio * (1 - c * c);
    double F = 1;
    const double t = sqrt(max(0.0, 1 - s2));
    if (s2 < 1) { const double p = (ratio * c - t) / (ratio * c + t), q = (c - ratio * t) / (c + ratio * t); F = (p * p + q * q) / 2; }
    crossed = u() >= F;
    return unit(crossed ? ratio * d + (ratio * c - t) * h : d + 2 * c * h);
}
static V flip(V d) { return {d.x, d.y, -d.z}; }
// From side with cosine mu; out: direction in the frame of the side it leaves on, whose number is returned
// heights: the truth; else way A's loop, each masking drawn anew; first: weight G1_l of the first bounce alone
static int walk(double mu, int side, double a, double n, bool heights, Rng& u, V& out, double* first, int& bounces) {
    V d = {sqrt(1 - mu * mu), 0, -mu};
    double C = 1;
    for (bounces = 0; bounces < 1000; bounces++) {
        if (heights) {
            const double L = lambda(d, a), x = 1 - u();
            if (d.z > 0) { if (x < pow(C, L)) { out = d; return side; } C = min(1.0, C / pow(x, 1 / L)); }
            else C *= pow(x, -1 / L);
        }
        bool crossed;
        d = meet(d, a, side ? n : 1 / n, u, crossed);
        if (crossed) side = 1 - side, d = flip(d), C = 1 - C;
        if (heights) continue;
        const double g = G1(d.z, a);
        if (first) { *first = g; out = d; return side; }
        if (u() < g) { out = d; return side; }
    }
    out = d; return -1;
}
static int bin(int side, V d) {
    return (side * MU + min(MU - 1, int(d.z * MU))) * PHI + min(PHI - 1, int(fabs(atan2(d.y, d.x)) / PI * PHI));
}
struct Row { double E, tv[6], share[6]; };  // main, K, S, A, T again; share crossed; T last
static double at(const vector<double>& g, int side, double mu) {
    const double x = min(max(mu * N - 0.5, 0.0), N - 1.0); const int i = min(int(x), N - 2);
    return g[side * N + i] + (g[side * N + i + 1] - g[side * N + i]) * (x - i);
}
int main(int argc, char** argv) {
    const double rough[] = {0.3, 0.6, 0.8, 1}, iors[] = {1.05, 1.33, 1.5, 2.4}, cosines[] = {0.97, 0.7, 0.45, 0.25, 0.1};
    const int count = argc > 1 ? atoi(argv[1]) : 400000;
    static Row rows[16][10]; static vector<double> gs[16]; static double worst[16][2];
    atomic<int> next{0}; vector<thread> pool;
    for (int t = 0; t < 3; t++) pool.emplace_back([&] { for (int c; (c = next++) < 16;) {
        const double a = rough[c / 4] * rough[c / 4], n = iors[c % 4]; Rng u{mt19937_64(c + 1)};
        vector<double> M(4 * N * N), E(2 * N), g(2 * N, 1.0), D(2 * N);
        const int per = count / 4;
        for (int i = 0; i < 2 * N; i++) for (int k = 0; k < per; k++) {
            V d; double w; int b; const int side = walk((i % N + (k + 0.5) / per) / N, i / N, a, n, false, u, d, &w, b);
            if (w > 0) M[i * 2 * N + side * N + min(N - 1, int(d.z * N))] += w / per, E[i] += w / per;
        }
        // Reciprocity: eta_i^2 mu_i M_ij = eta_j^2 mu_j M_ji; the noise of both sides averaged
        for (int i = 0; i < 2 * N; i++) for (int j = 0; j < i; j++) {
            const double wi = (i / N ? n * n : 1) * (i % N + 0.5), wj = (j / N ? n * n : 1) * (j % N + 0.5);
            const double s = (wi * M[i * 2 * N + j] + wj * M[j * 2 * N + i]) / 2; M[i * 2 * N + j] = s / wi, M[j * 2 * N + i] = s / wj;
        }
        for (int it = 0; it < 500; it++) { double off = 0; vector<double> q(2 * N);
            for (int i = 0; i < 2 * N; i++) { double s = 0; for (int j = 0; j < 2 * N; j++) s += M[i * 2 * N + j] * g[j];
                q[i] = sqrt(g[i] / s); off = max(off, fabs(g[i] * s - 1)); }
            g = q; worst[c][0] = off; }
        gs[c] = g;
        double mean = 0;
        for (int i = 0; i < 2 * N; i++) D[i] = 1 - E[i], mean += (i / N ? n * n : 1) * (i % N + 0.5) * D[i];
        for (int k = 0; k < 10; k++) {
            const double mu = cosines[k % 5]; const int side = k / 5; Row& r = rows[c][k]; r = {};
            vector<double> p[6]; for (auto& q : p) q.assign(BINS, 0);
            for (int i = 0; i < count; i++) {
                V d; double w; int b, s = walk(mu, side, a, n, false, u, d, &w, b);
                if (w > 0) { p[0][bin(s, d)] += w / count; p[2][bin(s, d)] += w * at(g, side, mu) * at(g, s, d.z) / count; r.E += w / count; }
                s = walk(mu, side, a, n, false, u, d, nullptr, b); if (s >= 0) p[3][bin(s, d)] += 1.0 / count;
                for (int h = 4; h < 6; h++) { s = walk(mu, side, a, n, true, u, d, nullptr, b); if (s >= 0) p[h][bin(s, d)] += 1.0 / count; }
            }
            p[1] = p[0];
            for (int i = 0; i < 2 * N; i++) for (int q = 0; q < PHI; q++)
                p[1][(i / N * MU + i % N * MU / N) * PHI + q] += (1 - r.E) * (i / N ? n * n : 1) * (i % N + 0.5) * D[i] / mean / PHI;
            for (int f = 0; f < 6; f++) for (int b = 0; b < BINS; b++) {
                r.tv[f] += fabs(p[f][b] - p[5][b]) / 2; if (b / (MU * PHI) != side) r.share[f] += p[f][b];
            }
        }
    } });
    for (auto& t : pool) t.join();
    printf("distance: half the summed difference from the walk with heights over %d directions, energy lost included; T again: its noise\n", BINS);
    double sum[4] = {}, top[4] = {};
    for (int c = 0; c < 16; c++) for (int k = 0; k < 10; k++) { const Row& r = rows[c][k];
        printf("r %.1f ior %.2f %s mu %.2f: E %.4f | distance main %.3f K %.3f S %.3f A %.3f noise %.3f | crossed main %.3f K %.3f S %.3f A %.3f truth %.3f\n",
            rough[c / 4], iors[c % 4], k / 5 ? "inside " : "outside", cosines[k % 5], r.E, r.tv[0], r.tv[1], r.tv[2], r.tv[3], r.tv[4],
            r.share[0], r.share[1], r.share[2], r.share[3], r.share[5]);
        for (int f = 0; f < 4; f++) sum[f] += r.tv[f] / 160, top[f] = max(top[f], r.tv[f]); }
    printf("mean: main %.4f K %.4f S %.4f A %.4f; worst: main %.4f K %.4f S %.4f A %.4f\n", sum[0], sum[1], sum[2], sum[3], top[0], top[1], top[2], top[3]);
    for (int c = 0; c < 16; c++) { printf("g r %.1f ior %.2f off %.1g:", rough[c / 4], iors[c % 4], worst[c][0]);
        for (int i = 0; i < 2 * N; i += 6) printf(" %.4f", gs[c][i]); printf("\n"); }
}
