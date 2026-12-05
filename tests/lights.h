// One emitter, the light tree's only leaf, radiance 1 both ways (rect.cpp, triangle.cpp): NODE (2, 0, 0, 1) a rect lamp
// about T[0], half axes T[1] - T[0] and T[2] - T[0], (1, 0, 0, 0) the triangle T. Each row's estimate of its solid angle is
// the analytic one, without area sampling's variance where by solid angle; lightPdf is each sample's density
#include <stdio.h>
#include "pathtracer.cpp"
using V = Vector<float, 3>;
static V T[3], ONE(1, 1, 1), ZERO(0, 0, 0), DOWN(0, 0, -1);
static Vector<uint32_t, 4> NODE;
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) { return NODE; }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
LightBounds HookScene_lightBounds_0(uint32_t) { return LightBounds{V(-2, -2, -1), V(2, 2, 3), DOWN, 1, -1}; }
Vector<uint32_t, 4> HookScene_lightTrail_0(uint32_t) { return Vector<uint32_t, 4>(0, 0, 0, 0); }
bool HookScene_slotLeaf_0(uint32_t, uint32_t, Vector<uint32_t, 4>) { return true; }
Light HookScene_light_0(uint32_t) { return Light{T[0], 1, ONE, 1, 0}; }
uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) { return Matrix<float, 3, 3>(T[0].x, T[0].y, T[0].z,
    T[1].x, T[1].y, T[1].z, T[2].x, T[2].y, T[2].z); }
Surface HookScene_surfaceAt_0(Hit, V, uint32_t state) { return Surface{DOWN, DOWN, 0, {ONE, ONE, 1, 0, 0, 1, ZERO, ONE, 1},
    false, state, 1, false, {ZERO, ZERO}, 0xFFFFFFFFu}; }
Surface HookScene_lightSurfaceAt_0(Hit hit, V p, uint32_t state, V, uint32_t, float) {
    return HookScene_surfaceAt_0(hit, p, state); }
bool HookScene_shadowFirst_0() { return true; }
bool HookScene_worldReadsPath_0() { return false; }
bool HookScene_lampsUsed_0() { return true; }
bool HookScene_twoSided_0() { return true; }
V HookScene_shadowTransmittanceIn_0(Ray, float, V, uint32_t, uint32_t, uint32_t, uint32_t, bool, float, float, Hit, Hit) {
    return ONE; }
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(4, 2); }
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() { return Vector<uint32_t, 2>(5, 2); }
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2>) { return Vector<float, 4>(0, 0.25f, 0, 0); }

static double dotd(V a, V b) { return double(a.x) * b.x + double(a.y) * b.y + double(a.z) * b.z; }
static double len(V v) { return sqrt(dotd(v, v)); }
static V lin(V a, V b, float s) { return V(a.x + b.x * s, a.y + b.y * s, a.z + b.z * s); }  // a + b s
static V cross(V a, V b) { return V(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x); }
static double omega(V p, V a, V b, V c) {  // Of the triangle abc from p (Van Oosterom and Strackee 1983)
    a = lin(a, p, -1), b = lin(b, p, -1), c = lin(c, p, -1);
    return 2 * atan2(fabs(dotd(a, cross(b, c))), len(a) * len(b) * len(c) + dotd(a, b) * len(c) + dotd(a, c) * len(b)
        + dotd(b, c) * len(a));
}
struct Row { const char* name; V p, normal; float offset; bool sided, by_angle; };
// Rows of the emitter: at(s, t) maps [0, 1)^2 onto it uniformly by area, of area area; om(start) the analytic solid angle
template <class At, class Om> int rows(const char* what, const Row* r, int count, At at, double area, Om om) {
    const V n = cross(lin(T[1], T[0], -1), lin(T[2], T[0], -1)), u = lin(ZERO, n, 1 / float(len(n)));
    int failed = 0, N = 1 << 18;
    for (const Row* row = r; row < r + count; row++) {
        const V p = row->p, normal = row->normal;
        const double expected = om(lin(p, normal, row->offset));
        double sum = 0, sum2 = 0, area_sum = 0, area_sum2 = 0;
        int unlike = 0;
        for (int i = 0; i < N; i++) {
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 2>(9, 9), DOWN, 3, 0, false,
                0, 0, {}, false};
            const TreeSample s = sampleLightTree_0(p, normal, normal, row->offset, row->sided, hash(i), &context);
            sum += s.radiance.x, sum2 += double(s.radiance.x) * s.radiance.x;
            if (s.density > 0) {  // lightPdf at the point met, from the start lifted to its side
                const V hit = lin(p, s.dir, dotd(n, lin(T[0], p, -1)) / dotd(n, s.dir));
                const V start = lin(p, normal, dotd(normal, lin(hit, p, -1)) > 0 ? row->offset : -row->offset);
                const V point = lin(start, s.dir, dotd(n, lin(T[0], start, -1)) / dotd(n, s.dir));
                const float pdf = lightPdf_0(p, row->sided ? ZERO : normal, start, 0, point);
                unlike += !(fabsf(pdf - s.density) <= 2e-3f * s.density);
            }
            const V d = lin(at(pcg(hash(7 * i + 1)).value, pcg(hash(7 * i + 2)).value), p, -1);  // By area: cos / d^2 x area
            const double y = fabs(dotd(d, u)) / len(d) / dotd(d, d) * area;
            area_sum += y, area_sum2 += y * y;
        }
        const double mean = sum / N, var = fmax(sum2 / N - mean * mean, 0), se = sqrt(var / N), area_var = area_sum2 / N
            - area_sum * area_sum / N / N;
        const bool ok = fabs(mean - expected) <= fmax(4 * se, 1e-3 * expected) && unlike == 0
            && (row->by_angle ? var < 0.1 * area_var : var > 0.5 * area_var);
        failed += !ok;
        printf("%s, %-24s: %.6f +- %.6f of %.6f sr (by %s, variance %.3g, by area %.3g), lightPdf unlike the density %d%s\n", what,
            row->name, mean, se, expected, row->by_angle ? "solid angle" : "area", var, area_var, unlike, ok ? "" : "  FAILED");
    }
    // The density integrates to 1 over the emitter from the second row's point: a 512 x 512 grid of it by area
    double integral = 0;
    for (int i = 0; i < 512; i++) for (int j = 0; j < 512; j++) {
        const V point = at((i + 0.5f) / 512, (j + 0.5f) / 512), d = lin(point, r[1].p, -1);
        integral += lightPdf_0(r[1].p, r[1].normal, r[1].p, 0, point) * fabs(dotd(d, u)) / len(d) / dotd(d, d) * area / 512 / 512;
    }
    printf("%s density over it from the %s point: %.5f (1)%s\n", what, r[1].name, integral, fabs(integral - 1) < 5e-3 ? ""
        : "  FAILED");
    return failed + !(fabs(integral - 1) < 5e-3);
}
