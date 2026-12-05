#include <stdio.h>
#include <math.h>
#include "pathtracer.cpp"

// An emissive triangle (FCPT's walk) by solid angle where Cycles takes it so (longest edge^2 above its plane's distance^2
// in its normal's units), else by area: a rotated, scaled triangle seen from far, near, grazing, a sided point lifted
// off a surface (its plane clear of the triangle, or cutting it) and either side of the switch. Each estimate of its
// solid angle (radiance 1) equals the analytic one, without area sampling's variance where drawn by solid angle and
// with it elsewhere; lightPdf equals each sample's density; the density integrates to 1 from the near point
using V = Vector<float, 3>;
static const V ONE(1, 1, 1), ZERO(0, 0, 0), DOWN(0, 0, -1);
static V T0, T1, T2;
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) { return Vector<uint32_t, 4>(1, 0, 0, 0); }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
LightBounds HookScene_lightBounds_0(uint32_t) { return LightBounds{V(-2, -2, -1), V(2, 2, 3), DOWN, 1, -1}; }
Vector<uint32_t, 4> HookScene_lightTrail_0(uint32_t) { return Vector<uint32_t, 4>(0, 0, 0, 0); }
bool HookScene_slotLeaf_0(uint32_t, uint32_t, Vector<uint32_t, 4>) { return true; }
Light HookScene_light_0(uint32_t) { return Light{ZERO, 0, ONE, 1, 0}; }
uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
bool HookScene_lightShadowless_0(Hit) { return false; }  // Casting shadows, MIS-weighed
bool HookScene_lightTreeOff_0() { return false; }  // The light tree's picks, Cycles' distribution none
uint32_t HookScene_distributionCount_0() { return 0; }
float HookScene_distributionCdf_0(uint32_t) { return 1; }
uint32_t HookScene_distributionSlot_0(uint32_t) { return 0; }
float HookScene_distributionShare_0(uint32_t) { return 0; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) {
    return Matrix<float, 3, 3>(T0.x, T0.y, T0.z, T1.x, T1.y, T1.z, T2.x, T2.y, T2.z);
}
Surface HookScene_surfaceAt_0(Hit, V, uint32_t state) {
    return Surface{DOWN, DOWN, 0, {ONE, ONE, 1, 0, 0, 1, ZERO, ONE, 1}, false, state, 1, false, {ZERO, ZERO}, 0xFFFFFFFFu};
}
Surface HookScene_lightSurfaceAt_0(Hit hit, V p, uint32_t state, V, uint32_t, float) { return HookScene_surfaceAt_0(hit, p, state); }
bool HookScene_shadowFirst_0() { return true; }
bool HookScene_worldReadsPath_0() { return false; }
bool HookScene_lampsUsed_0() { return true; }
bool HookScene_twoSided_0() { return true; }
V HookScene_shadowTransmittanceIn_0(Ray, float, V, uint32_t, uint32_t, uint32_t, uint32_t, bool, float, float, Hit, Hit) { return ONE; }
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(4, 2); }
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() { return Vector<uint32_t, 2>(5, 2); }
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2>) { return Vector<float, 4>(0, 0.25f, 0, 0); }

static double dotd(V a, V b) { return double(a.x) * b.x + double(a.y) * b.y + double(a.z) * b.z; }
static double len(V v) { return sqrt(dotd(v, v)); }
static V lin(V a, V b, float s) { return V(a.x + b.x * s, a.y + b.y * s, a.z + b.z * s); }  // a + b s
static V cross(V a, V b) { return V(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x); }
static double omega(V p) {  // Van Oosterom and Strackee 1983
    const V a = lin(T0, p, -1), b = lin(T1, p, -1), c = lin(T2, p, -1);
    return 2 * atan2(fabs(dotd(a, cross(b, c))), len(a) * len(b) * len(c) + dotd(a, b) * len(c) + dotd(a, c) * len(b)
        + dotd(b, c) * len(a));
}
int main() {
    const auto turn = [](V v) {  // Legs 1.2 along x and 0.7 along y, turned 0.5 about x then 0.3 about z, raised 1
        const float cx = cosf(0.5f), sx = sinf(0.5f), cz = cosf(0.3f), sz = sinf(0.3f);
        const V r(v.x, cx * v.y - sx * v.z, sx * v.y + cx * v.z);
        return V(cz * r.x - sz * r.y, sz * r.x + cz * r.y, r.z + 1);
    };
    T0 = turn(V(-0.4f, -0.2f, 0)), T1 = turn(V(0.8f, -0.2f, 0)), T2 = turn(V(-0.4f, 0.5f, 0));
    const V n = cross(lin(T1, T0, -1), lin(T2, T0, -1)), c = lin(lin(T0, T1, 1), T2, 1), e1 = lin(T1, T0, -1);
    const V down = lin(ZERO, n, -1 / float(len(n))), up = lin(ZERO, down, -1), cut = lin(ZERO, e1, 1 / float(len(e1)));
    const V centroid(c.x / 3, c.y / 3, c.z / 3);
    // Cycles' switch at a distance s off the centroid: |dot(n, t0 - p)| / |n|^2 = s / |n| = the longest edge
    const float edge = sqrtf(fmaxf(dotd(e1, e1), fmaxf(dotd(lin(T2, T0, -1), lin(T2, T0, -1)),
        dotd(lin(T2, T1, -1), lin(T2, T1, -1))))) * len(n);
    const struct { const char* name; V p, normal; float offset; bool sided, spherical; } rows[] = {
        {"far", lin(centroid, down, 6), up, 0, false, false}, {"near", lin(centroid, down, 0.05f), up, 0, false, true},
        {"grazing", lin(lin(centroid, e1, 1.5f), down, 0.02f), up, 0, false, true},
        {"sided, offset", lin(centroid, down, 0.1f), up, 0.01f, true, true},
        {"sided, its plane cutting", lin(centroid, down, 0.3f), cut, 1e-4f, true, false},
        {"inside the switch", lin(centroid, down, edge * 0.98f), up, 0, false, true},
        {"outside the switch", lin(centroid, down, edge * 1.02f), up, 0, false, false}};
    const int N = 1 << 18;
    int failed = 0;
    for (const auto& [name, p, normal, offset, sided, spherical] : rows) {
        const double om = omega(lin(p, normal, offset));
        double sum = 0, sum2 = 0, area_sum = 0, area_sum2 = 0;
        int unlike = 0;
        for (int i = 0; i < N; i++) {
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 2>(9, 9), DOWN, 3, 0, false,
                0, 0, {}, false};
            const TreeSample s = sampleLightTree_0(p, normal, normal, offset, sided, hash(i), &context);
            sum += s.radiance.x, sum2 += double(s.radiance.x) * s.radiance.x;
            if (s.density > 0) {  // lightPdf at the point met, from the start lifted to its side
                const V at = lin(p, s.dir, dotd(n, lin(T0, p, -1)) / dotd(n, s.dir));
                const V start = lin(p, normal, dotd(normal, lin(at, p, -1)) > 0 ? offset : -offset);
                const V point = lin(start, s.dir, dotd(n, lin(T0, start, -1)) / dotd(n, s.dir));
                const float pdf = lightPdf_0(p, sided ? ZERO : normal, start, 0, point);
                unlike += !(fabsf(pdf - s.density) <= 2e-3f * s.density);
            }
            const Random u = pcg(hash(7 * i + 1)), v = pcg(hash(7 * i + 2));
            const float su = sqrtf(u.value);
            const V d = lin(lin(lin(lin(ZERO, T0, 1 - su), T1, su * (1 - v.value)), T2, su * v.value), p, -1);
            const double area_y = fabs(dotd(d, n)) / len(d) / dotd(d, d) * 0.5;  // Area |n| / 2 times cos / d^2
            area_sum += area_y, area_sum2 += area_y * area_y;
        }
        const double mean = sum / N, var = fmax(sum2 / N - mean * mean, 0), se = sqrt(var / N);
        const double area_var = area_sum2 / N - area_sum * area_sum / N / N;
        const bool ok = fabs(mean - om) <= fmax(4 * se, 1e-3 * om) && unlike == 0
            && (spherical ? var < 0.1 * area_var : var > 0.5 * area_var);
        failed += !ok;
        printf("triangle, %-24s: %.6f +- %.6f of %.6f sr (by %s, variance %.3g, by area %.3g), lightPdf unlike the"
            " density %d%s\n", name, mean, se, om, spherical ? "solid angle" : "area", var, area_var, unlike, ok ? "" : "  FAILED");
    }
    // The density integrates to 1 over the triangle from the near point: barycentric cells of a 512 grid, 2 per cell
    const V p = rows[1].p;
    double integral = 0;
    const int G = 512;
    for (int i = 0; i < G; i++) for (int j = 0; j < G - i; j++) for (int k = 0; k < 2 - (i + j + 1 >= G); k++) {
        const float a = (i + (k + 1.0f) / 3) / G, b = (j + (k + 1.0f) / 3) / G;
        const V at = lin(lin(lin(ZERO, T0, 1 - a - b), T1, a), T2, b), d = lin(at, p, -1);
        integral += lightPdf_0(p, up, p, 0, at) * fabs(dotd(d, n)) / len(d) / dotd(d, d) / 2 / (double(G) * G);
    }
    const bool whole = fabs(integral - 1) < 5e-3;
    failed += !whole;
    printf("triangle density over the triangle from the near point: %.5f (1)%s\n", integral, whole ? "" : "  FAILED");
    return failed;
}
