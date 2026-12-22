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

const char* NAMES[] = {"main", "K", "S", "R1", "R1.5", "R2.5", "B2", "A2K", "A3K", "A", "noise", "T"};
const int F = 12, T = 11;
struct Row { double E, tv[F], share[F]; };
static double at(const vector<double>& g, int side, double mu) {
    const double x = min(max(mu * N - 0.5, 0.0), N - 1.0); const int i = min(int(x), N - 2);
    return g[side * N + i] + (g[side * N + i + 1] - g[side * N + i]) * (x - i);
}
// way A's walk cut after `most` bounces: leaves with its masking before, returns -1 with d the ray still stopped
static int cut(double mu, int side, double a, double n, int most, Rng& u, V& d) {
    d = {sqrt(1 - mu * mu), 0, -mu};
    for (int b = 0; b < most; b++) { bool c; d = meet(d, a, side ? n : 1 / n, u, c); if (c) side = 1 - side, d = flip(d);
        if (u() < G1(d.z, a)) return side; }
    return -1 - side;
}
static vector<double> kernel(double a, double n, int per, Rng& u) {  // energy from (side, mu) to (side, mu), made reciprocal
    vector<double> M(4 * N * N);
    for (int i = 0; i < 2 * N; i++) for (int k = 0; k < per; k++) {
        V d; double w; int b; const int side = walk((i % N + (k + 0.5) / per) / N, i / N, a, n, false, u, d, &w, b);
        if (w > 0) M[i * 2 * N + side * N + min(N - 1, int(d.z * N))] += w / per;
    }
    for (int i = 0; i < 2 * N; i++) for (int j = 0; j < i; j++) {
        const double wi = (i / N ? n * n : 1) * (i % N + 0.5), wj = (j / N ? n * n : 1) * (j % N + 0.5);
        const double s = (wi * M[i * 2 * N + j] + wj * M[j * 2 * N + i]) / 2; M[i * 2 * N + j] = s / wi, M[j * 2 * N + i] = s / wj;
    }
    return M;
}
// g with g_i sum_j M_ij g_j = due_i
static vector<double> scaling(const vector<double>& M, const vector<double>& due, double& off) {
    vector<double> g(2 * N, 1.0);
    for (int it = 0; it < 600; it++) { off = 0; vector<double> q(2 * N);
        for (int i = 0; i < 2 * N; i++) { double s = 0; for (int j = 0; j < 2 * N; j++) s += M[i * 2 * N + j] * g[j];
            q[i] = sqrt(g[i] * max(due[i], 1e-9) / s); off = max(off, fabs(g[i] * s - due[i])); }
        g = q; }
    return g;
}
int main(int argc, char** argv) {
    const double rough[] = {0.3, 0.6, 0.8, 1}, iors[] = {1.05, 1.33, 1.5, 2.4}, cosines[] = {0.97, 0.7, 0.45, 0.25, 0.1};
    const double WIDER[] = {1, 1.5, 2.5};
    const int count = argc > 1 ? atoi(argv[1]) : 200000;
    static Row rows[16][10]; static double worst[16];
    atomic<int> next{0}; vector<thread> pool;
    for (int t = 0; t < 3; t++) pool.emplace_back([&] { for (int c; (c = next++) < 16;) {
        const double a = rough[c / 4] * rough[c / 4], n = iors[c % 4]; Rng u{mt19937_64(c + 1)};
        const vector<double> M = kernel(a, n, count / 4, u); vector<double> D(2 * N);
        double mean = 0, off;
        for (int i = 0; i < 2 * N; i++) { D[i] = 1; for (int j = 0; j < 2 * N; j++) D[i] -= M[i * 2 * N + j]; D[i] = max(D[i], 0.0);
            mean += (i / N ? n * n : 1) * (i % N + 0.5) * D[i]; }
        const vector<double> g = scaling(M, vector<double>(2 * N, 1.0), off); worst[c] = off;
        vector<double> h[3];
        for (int k = 0; k < 3; k++) h[k] = scaling(k ? kernel(a * WIDER[k], n, count / 4, u) : M, D, off), worst[c] = max(worst[c], off);
        for (int k = 0; k < 10; k++) {
            const double mu = cosines[k % 5]; const int side = k / 5; Row& r = rows[c][k]; r = {};
            vector<double> p[F]; for (auto& q : p) q.assign(BINS, 0);
            double rest[2] = {};
            for (int i = 0; i < count; i++) {
                V d; double w; int b, s = walk(mu, side, a, n, false, u, d, &w, b);
                if (w > 0) { p[0][bin(s, d)] += w / count; p[2][bin(s, d)] += w * at(g, side, mu) * at(g, s, d.z) / count; r.E += w / count; }
                for (int q = 0; q < 3; q++) { s = walk(mu, side, a * WIDER[q], n, false, u, d, &w, b);
                    if (w > 0) p[3 + q][bin(s, d)] += w * at(h[q], side, mu) * at(h[q], s, d.z) / count; }
                s = cut(mu, side, a, n, 1, u, d);
                if (s < 0) { bool x; s = -1 - s; d = meet(d, a, s ? n : 1 / n, u, x); if (x) s = 1 - s, d = flip(d); d.z = fabs(d.z); }
                p[6][bin(s, d)] += 1.0 / count;
                for (int q = 0; q < 2; q++) { s = cut(mu, side, a, n, 2 + q, u, d); if (s < 0) rest[q] += 1.0 / count; else p[7 + q][bin(s, d)] += 1.0 / count; }
                s = walk(mu, side, a, n, false, u, d, nullptr, b); if (s >= 0) p[9][bin(s, d)] += 1.0 / count;
                for (int q = 10; q < 12; q++) { s = walk(mu, side, a, n, true, u, d, nullptr, b); if (s >= 0) p[q][bin(s, d)] += 1.0 / count; }
            }
            p[1] = p[0];
            for (int b = 0; b < BINS; b++) for (int q = 0; q < 3; q++) p[3 + q][b] += p[0][b];
            for (int i = 0; i < 2 * N; i++) for (int q = 0; q < PHI; q++) { const int b = (i / N * MU + i % N * MU / N) * PHI + q;
                const double e = (i / N ? n * n : 1) * (i % N + 0.5) * D[i] / mean / PHI; p[1][b] += (1 - r.E) * e; p[7][b] += rest[0] * e; p[8][b] += rest[1] * e; }
            for (int f = 0; f < F; f++) for (int b = 0; b < BINS; b++) {
                r.tv[f] += fabs(p[f][b] - p[T][b]) / 2; if (b / (MU * PHI) != side) r.share[f] += p[f][b];
            }
        }
    } });
    for (auto& t : pool) t.join();
    printf("distance: half the summed difference from the walk with heights over %d directions, energy lost included\n%-32s", BINS, "");
    for (int f = 0; f < T; f++) printf("%6s", NAMES[f]); printf("\n");
    const int full = argc > 2;
    for (int c = 0; c < 16; c++) for (int s = 0; s < 2; s++) { double sum[F] = {};
        for (int k = 0; k < 5; k++) { if (full) { printf("  r %.1f ior %.2f %s mu %.2f  ", rough[c / 4], iors[c % 4], s ? "in " : "out", cosines[k]);
                for (int f = 0; f < T; f++) printf("%6.3f", rows[c][s * 5 + k].tv[f]); printf("\n"); }
            for (int f = 0; f < T; f++) sum[f] += rows[c][s * 5 + k].tv[f] / 5; }
        printf("r %.1f ior %.2f %s mean of 5   ", rough[c / 4], iors[c % 4], s ? "in " : "out"); for (int f = 0; f < T; f++) printf("%6.3f", sum[f]); printf("  off %.1g\n", worst[c]); }
    double sum[2][F] = {};
    for (int c = 0; c < 16; c++) for (int k = 0; k < 10; k++) for (int f = 0; f < T; f++) sum[0][f] += rows[c][k].tv[f] / 160, sum[1][f] += (c % 4 > 0) * rows[c][k].tv[f] / 120;
    for (int m = 0; m < 2; m++) { printf("%-32s", m ? "mean, ior 1.33 to 2.4" : "mean"); for (int f = 0; f < T; f++) printf("%6.3f", sum[m][f]); printf("\n"); }
}
