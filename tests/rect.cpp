#include <stdio.h>
#include <math.h>
#include <initializer_list>
#include <string.h>
#include "pathtracer.cpp"

// A rect lamp (FCPT's walk) is sampled by solid angle, as Cycles samples it: from a far, a near and a grazing point
// its estimate of the solid angle it covers (radiance 1) equals the analytic one within single precision (1e-3), with less
// variance than the area sampling near it; its density integrates to 1 over the lamp, and lightPdf equals each
// sample's density
using V = Vector<float, 3>;
static const V C(0, 0, 1), A(0.5f, 0, 0), B(0, 0.25f, 0), DOWN(0, 0, -1), ONE(1, 1, 1), ZERO(0, 0, 0);
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) { return Vector<uint32_t, 4>(2, 0, 0, 1); }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
LightBounds HookScene_lightBounds_0(uint32_t) { return LightBounds{V(-0.5f, -0.25f, 1), V(0.5f, 0.25f, 1), DOWN, 1, -1}; }
Vector<uint32_t, 4> HookScene_lightTrail_0(uint32_t) { return Vector<uint32_t, 4>(0, 0, 0, 0); }
bool HookScene_slotLeaf_0(uint32_t, uint32_t, Vector<uint32_t, 4>) { return true; }
Light HookScene_light_0(uint32_t) { return Light{C, 1, ONE, 1, 0}; }
uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
bool HookScene_lightShadowless_0(Hit) { return false; }  // Casting shadows, MIS-weighed
bool HookScene_lightTreeOff_0() { return false; }  // The light tree's picks, Cycles' distribution none
uint32_t HookScene_distributionCount_0() { return 0; }
float HookScene_distributionCdf_0(uint32_t) { return 1; }
uint32_t HookScene_distributionSlot_0(uint32_t) { return 0; }
float HookScene_distributionShare_0(uint32_t) { return 0; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) {
    return Matrix<float, 3, 3>(C.x, C.y, C.z, C.x + A.x, C.y + A.y, C.z + A.z, C.x + B.x, C.y + B.y, C.z + B.z);
}
Surface HookScene_surfaceAt_0(Hit, V, uint32_t state) {
    return Surface{DOWN, DOWN, 0, {ONE, ONE, 1, 0, 0, 1, ZERO, ONE, 1}, false, state, 1, false, {ZERO, ZERO},
        0xFFFFFFFFu};
}
Surface HookScene_lightSurfaceAt_0(Hit hit, V point, uint32_t state, V, uint32_t, float) {
    return HookScene_surfaceAt_0(hit, point, state);
}
bool HookScene_shadowFirst_0() { return true; }
bool HookScene_worldReadsPath_0() { return false; }
bool HookScene_lampsUsed_0() { return true; }
V HookScene_shadowTransmittanceIn_0(Ray, float, V, uint32_t, uint32_t, uint32_t, uint32_t, bool, float, float, Hit, Hit) {
    return ONE;
}
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(4, 2); }
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() { return Vector<uint32_t, 2>(5, 2); }
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2> cell) { return Vector<float, 4>(0, 0.25f, 0, 0); }

static double dotd(V a, V b) { return double(a.x) * b.x + double(a.y) * b.y + double(a.z) * b.z; }
static double len(V v) { return sqrt(dotd(v, v)); }
static V sub(V a, V b) { return V(a.x - b.x, a.y - b.y, a.z - b.z); }
static double triangle(V a, V b, V c) {  // Van Oosterom and Strackee 1983
    const double t = a.x * (b.y * c.z - b.z * c.y) - a.y * (b.x * c.z - b.z * c.x) + a.z * (b.x * c.y - b.y * c.x);
    return 2 * atan2(fabs(t), len(a) * len(b) * len(c) + dotd(a, b) * len(c) + dotd(a, c) * len(b) + dotd(b, c) * len(a));
}
int main() {
    int failed = 0;
    const V corners[4] = {V(-0.5f, -0.25f, 1), V(0.5f, -0.25f, 1), V(0.5f, 0.25f, 1), V(-0.5f, 0.25f, 1)};
    const struct { const char* name; V p; } points[] = {{"far", V(0, 0, -4)}, {"near", V(0.1f, 0.05f, 0.95f)},
        {"grazing", V(1.5f, 0.1f, 0.97f)}};
    const int N = 1 << 18;
    for (const auto& [name, p] : points) {
        const V q[4] = {sub(corners[0], p), sub(corners[1], p), sub(corners[2], p), sub(corners[3], p)};
        const double omega = triangle(q[0], q[1], q[2]) + triangle(q[0], q[2], q[3]);
        double sum = 0, sum2 = 0, area_sum = 0, area_sum2 = 0;
        int unlike = 0;
        for (int i = 0; i < N; i++) {
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 2>(9, 9), DOWN, 3, 0, false,
                0, 0, {}, false};
            const TreeSample s = sampleLightTree_0(p, DOWN, DOWN, 0, true, hash(i), &context);
            const double y = s.radiance.x;
            sum += y, sum2 += y * y;
            if (s.density > 0) {  // The point met on the lamp's plane: lightPdf there is the sample's density
                const float t = (1 - p.z) / s.dir.z;
                const V at(p.x + t * s.dir.x, p.y + t * s.dir.y, 1);
                const float pdf = lightPdf_0(p, V(0, 0, 0), p, 0, at);
                unlike += !(fabsf(pdf - s.density) <= 1e-3f * s.density);
            }
            // Area sampling's estimate, as before: a uniform point, its solid angle's Jacobian cos / d^2 over the area
            const Random u = pcg(hash(7 * i + 1)), v = pcg(hash(7 * i + 2));
            const V at(-0.5f + u.value, -0.25f + 0.5f * v.value, 1), d = sub(at, p);
            const double area_y = d.z > 0 ? d.z / len(d) / dotd(d, d) * 0.5 : 0;
            area_sum += area_y, area_sum2 += area_y * area_y;
        }
        const double mean = sum / N, se = sqrt(fmax(sum2 / N - mean * mean, 0) / N);
        const double area_mean = area_sum / N, area_var = area_sum2 / N - area_mean * area_mean, var = sum2 / N - mean * mean;
        const bool ok = fabs(mean - omega) <= fmax(4 * se, 1e-3 * omega) && unlike == 0
            && (strcmp(name, "near") || var < 0.1 * area_var);
        failed += !ok;
        printf("rect lamp, %-7s: %.6f +- %.6f of %.6f sr (area sampling %.6f, variance %.3g against its %.3g), lightPdf"
            " unlike the density %d%s\n", name, mean, se, omega, area_mean, var, area_var, unlike, ok ? "" : "  FAILED");
    }
    // Its density integrates to 1 over the lamp from the near point: a 512 x 512 grid of the lamp, pdf cos / d^2 dA
    const V p(0.1f, 0.05f, 0.95f);
    double integral = 0;
    for (int i = 0; i < 512; i++) for (int j = 0; j < 512; j++) {
        const V at(-0.5f + (i + 0.5f) / 512, -0.25f + 0.5f * (j + 0.5f) / 512, 1), d = sub(at, p);
        integral += lightPdf_0(p, V(0, 0, 0), p, 0, at) * d.z / len(d) / dotd(d, d) * (1.0 / 512) * (0.5 / 512);
    }
    const bool whole = fabs(integral - 1) < 2e-3;
    failed += !whole;
    printf("rect lamp density over the lamp from the near point: %.5f (1)%s\n", integral, whole ? "" : "  FAILED");
    return failed;
}
