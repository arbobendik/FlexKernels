#include <stdio.h>
#include <math.h>
#include <string.h>
#include <initializer_list>
#include "pathtracer.cpp"

// An emissive triangle (FCPT's walk) is drawn by solid angle where Cycles draws it so (longest edge^2 above its
// plane's distance^2 in its normal's units), else by area: a rotated, scaled triangle seen from far, near, grazing, a
// sided point lifted off its surface and from either side of the switch: each estimate of its solid angle (radiance 1)
// equals the analytic one, near it without the area sampling's variance; the density integrates to 1 over it and
// lightPdf equals each sample's density
using V = Vector<float, 3>;
static const V ONE(1, 1, 1), ZERO(0, 0, 0), DOWN(0, 0, -1);
// The triangle: legs 1.2 and 0.7, turned 0.5 about x and 0.3 about z, at z = 1, its normal facing down
static V T0, T1, T2;
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) { return Vector<uint32_t, 4>(1, 0, 0, 0); }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
LightBounds HookScene_lightBounds_0(uint32_t) { return LightBounds{V(-2, -2, -1), V(2, 2, 3), DOWN, 1, -1}; }
Vector<uint32_t, 4> HookScene_lightTrail_0(uint32_t) { return Vector<uint32_t, 4>(0, 0, 0, 0); }
bool HookScene_slotLeaf_0(uint32_t, uint32_t, Vector<uint32_t, 4>) { return true; }
Light HookScene_light_0(uint32_t) { return Light{ZERO, 0, ONE, 1, 0}; }
uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) {
    return Matrix<float, 3, 3>(T0.x, T0.y, T0.z, T1.x, T1.y, T1.z, T2.x, T2.y, T2.z);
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
bool HookScene_twoSided_0() { return true; }
V HookScene_shadowTransmittanceIn_0(Ray, float, V, uint32_t, uint32_t, uint32_t, uint32_t, bool, float, float, Hit, Hit) {
    return ONE;
}
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(4, 2); }
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() { return Vector<uint32_t, 2>(5, 2); }
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2>) { return Vector<float, 4>(0, 0.25f, 0, 0); }

static double dotd(V a, V b) { return double(a.x) * b.x + double(a.y) * b.y + double(a.z) * b.z; }
static double len(V v) { return sqrt(dotd(v, v)); }
static V sub(V a, V b) { return V(a.x - b.x, a.y - b.y, a.z - b.z); }
static V add(V a, V b) { return V(a.x + b.x, a.y + b.y, a.z + b.z); }
static V mul(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }
static V cross(V a, V b) { return V(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x); }
static double omega(V a, V b, V c) {  // Van Oosterom and Strackee 1983
    const double t = dotd(a, cross(b, c));
    return 2 * atan2(fabs(t), len(a) * len(b) * len(c) + dotd(a, b) * len(c) + dotd(a, c) * len(b) + dotd(b, c) * len(a));
}
int main() {
    // Rotated and scaled: legs 1.2 along x and 0.7 along y, turned 0.5 about x then 0.3 about z
    const auto turn = [](V v) {
        const float cx = cosf(0.5f), sx = sinf(0.5f), cz = cosf(0.3f), sz = sinf(0.3f);
        const V r(v.x, cx * v.y - sx * v.z, sx * v.y + cx * v.z);
        return V(cz * r.x - sz * r.y, sz * r.x + cz * r.y, r.z + 1);
    };
    T0 = turn(V(-0.4f, -0.2f, 0)), T1 = turn(V(0.8f, -0.2f, 0)), T2 = turn(V(-0.4f, 0.5f, 0));
    const V n = cross(sub(T1, T0), sub(T2, T0)), c = mul(add(add(T0, T1), T2), 1.0f / 3);
    // Points along the normal from the centroid at distance s: Cycles' switch at |dot(n, t0 - p)| / |n|^2 = s / |n| =
    // the longest edge
    const double longest = fmax(dotd(sub(T1, T0), sub(T1, T0)), fmax(dotd(sub(T2, T0), sub(T2, T0)),
        dotd(sub(T2, T1), sub(T2, T1))));
    const double edge = sqrt(longest) * len(n);  // The switch's s
    const V down = mul(n, -1 / float(len(n)));  // The triangle faces away from +n's side; points on -n's side
    const struct { const char* name; V p; float offset; bool sided; } points[] = {
        {"far", add(c, mul(down, 6)), 0, false}, {"near", add(c, mul(down, 0.05f)), 0, false},
        {"grazing", add(add(c, mul(sub(T1, T0), 1.5f)), mul(down, 0.02f)), 0, false},
        {"sided, offset", add(c, mul(down, 0.1f)), 0.01f, true},
        {"inside the switch", add(c, mul(down, float(edge * 0.98))), 0, false},
        {"outside the switch", add(c, mul(down, float(edge * 1.02))), 0, false}};
    const int N = 1 << 18;
    int failed = 0;
    for (const auto& [name, p, offset, sided] : points) {
        const V up = mul(down, -1), start = add(p, mul(up, offset));  // Facing the triangle; the start as the walk lifts it
        const double om = omega(sub(T0, start), sub(T1, start), sub(T2, start));
        double sum = 0, sum2 = 0, area_sum = 0, area_sum2 = 0;
        int unlike = 0;
        for (int i = 0; i < N; i++) {
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 2>(9, 9), DOWN, 3, 0, false,
                0, 0, {}, false};
            const TreeSample s = sampleLightTree_0(p, up, up, offset, sided, hash(i),
                &context);
            const double y = s.radiance.x;
            sum += y, sum2 += y * y;
            if (s.density > 0) {  // The point met on the plane: lightPdf there, from the same start, is the density
                const double t = dotd(n, sub(T0, start)) / dotd(n, s.dir);
                const V at = add(start, mul(s.dir, float(t)));
                const float pdf = lightPdf_0(p, sided ? ZERO : up, start, 0, at);
                unlike += !(fabsf(pdf - s.density) <= 2e-3f * s.density);
            }
            const Random u = pcg(hash(7 * i + 1)), v = pcg(hash(7 * i + 2));
            const float su = sqrtf(u.value);
            const V at = add(add(mul(T0, 1 - su), mul(T1, su * (1 - v.value))), mul(T2, su * v.value)), d = sub(at, start);
            const double area_y = fabs(dotd(d, n)) / len(d) / dotd(d, d) * 0.5;  // |n| / 2 its area over cos / d^2
            area_sum += area_y, area_sum2 += area_y * area_y;
        }
        const double mean = sum / N, se = sqrt(fmax(sum2 / N - mean * mean, 0) / N), var = sum2 / N - mean * mean;
        const double area_mean = area_sum / N, area_var = area_sum2 / N - area_mean * area_mean;
        const bool ok = fabs(mean - om) <= fmax(4 * se, 1e-3 * om) && unlike == 0
            && (strcmp(name, "near") && strcmp(name, "inside the switch") || var < 0.1 * area_var)
            && (strcmp(name, "outside the switch") || var > 0.5 * area_var);
        failed += !ok;
        printf("triangle, %-18s: %.6f +- %.6f of %.6f sr (area sampling %.6f, variance %.3g against its %.3g), lightPdf"
            " unlike the density %d%s\n", name, mean, se, om, area_mean, var, area_var, unlike, ok ? "" : "  FAILED");
    }
    // The density integrates to 1 over the triangle from the near point: a 512 x 512 grid of barycentric cells
    const V p = add(c, mul(down, 0.05f));
    double integral = 0;
    const int G = 512;
    for (int i = 0; i < G; i++) for (int j = 0; j < G - i; j++) for (int k = 0; k < 2; k++) {
        if (k && i + j + 1 >= G) continue;  // The cell's upper triangle, inside alone
        const float a = (i + (k ? 2.0f : 1.0f) / 3) / G, b = (j + (k ? 2.0f : 1.0f) / 3) / G;
        const V at = add(add(mul(T0, 1 - a - b), mul(T1, a)), mul(T2, b)), d = sub(at, p);
        integral += lightPdf_0(p, mul(down, -1), p, 0, at) * fabs(dotd(d, n)) / len(d) / dotd(d, d) / 2 / (double(G) * G);
    }
    const bool whole = fabs(integral - 1) < 5e-3;
    failed += !whole;
    printf("triangle density over the triangle from the near point: %.5f (1)%s\n", integral, whole ? "" : "  FAILED");
    return failed;
}
