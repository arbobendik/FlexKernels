#include <cstdio>
#include "pathtracer.cpp"
using V = Vector<float, 3>;
static const V ONE(1, 1, 1), ZERO(0, 0, 0), DOWN(0, 0, -1);
static V tri[3];
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) { return Vector<uint32_t, 4>(1, 0, 0, 0); }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; } uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
LightBounds HookScene_lightBounds_0(uint32_t) { return LightBounds{V(-30, -30, -30), V(30, 30, 30), DOWN, 1, -1}; }
Vector<uint32_t, 4> HookScene_lightTrail_0(uint32_t) { return Vector<uint32_t, 4>(0, 0, 0, 0); }
bool HookScene_slotLeaf_0(uint32_t, uint32_t, Vector<uint32_t, 4>) { return true; }
Light HookScene_light_0(uint32_t) { return Light{ZERO, 0, ONE, 1, 0}; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) {
    return Matrix<float, 3, 3>(tri[0].x, tri[0].y, tri[0].z, tri[1].x, tri[1].y, tri[1].z,
        tri[2].x, tri[2].y, tri[2].z);
}
Surface HookScene_surfaceAt_0(Hit, V, uint32_t s) {
    return Surface{DOWN, DOWN, 0, {ONE, ONE, 1, 0, 0, 1, ZERO, ONE, 1}, false, s, 1, false, {ZERO, ZERO}, 0xFFFFFFFFu};
}
Surface HookScene_lightSurfaceAt_0(Hit h, V p, uint32_t s, V, uint32_t, float) {
    return HookScene_surfaceAt_0(h, p, s);
}
bool HookScene_shadowFirst_0() { return true; } bool HookScene_worldReadsPath_0() { return false; }
bool HookScene_lampsUsed_0() { return true; } bool HookScene_twoSided_0() { return true; }
V HookScene_shadowTransmittanceIn_0(Ray, float, V, uint32_t, uint32_t, uint32_t, uint32_t, bool, float, float, Hit,
    Hit) { return ONE; }
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(4, 2); }
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() { return Vector<uint32_t, 2>(5, 2); }
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2>) { return Vector<float, 4>(0, 0.25f, 0, 0); }
static double dotd(V a, V b) { return double(a.x) * b.x + double(a.y) * b.y + double(a.z) * b.z; }
static V sub(V a, V b) { return V(a.x - b.x, a.y - b.y, a.z - b.z); }
static V add(V a, V b) { return V(a.x + b.x, a.y + b.y, a.z + b.z); }
static double len(V v) { return sqrt(dotd(v, v)); } static V mul(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }
static V cross(V a, V b) { return V(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x); }
static double omega(V a, V b, V c) {  // Van Oosterom and Strackee 1983
    return 2 * atan2(fabs(dotd(a, cross(b, c))),
        len(a) * len(b) * len(c) + dotd(a, b) * len(c) + dotd(a, c) * len(b) + dotd(b, c) * len(a));
}
static V turn(V v, float scale) {
    const V r(v.x, cosf(0.5f) * v.y - sinf(0.5f) * v.z, sinf(0.5f) * v.y + cosf(0.5f) * v.z);
    return mul(V(cosf(0.3f) * r.x - sinf(0.3f) * r.y, sinf(0.3f) * r.x + cosf(0.3f) * r.y, r.z + 1), scale);
}
static void place(float scale) {
    tri[0] = turn(V(-0.4f, -0.2f, 0), scale), tri[1] = turn(V(0.8f, -0.2f, 0), scale);
    tri[2] = turn(V(-0.4f, 0.5f, 0), scale);
}
static int check(const char* name, float scale, V p, V surf_n, float offset, bool sided, int expect) {
    place(scale);
    const V n = cross(sub(tri[1], tri[0]), sub(tri[2], tri[0])), start0 = add(p, mul(surf_n, offset));
    const double om = omega(sub(tri[0], start0), sub(tri[1], start0), sub(tri[2], start0));
    const int N = 1 << 18;
    double sum = 0, sum2 = 0, area_sum = 0, area_sum2 = 0; int unlike = 0;
    for (int i = 0; i < N; i++) {
        ShadowContext ctx = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 2>(9, 9), DOWN, 3, 0, false, 0,
            0, {}, false};
        const TreeSample s = sampleLightTree_0(p, surf_n, surf_n, offset, sided, hash(i), &ctx);
        sum += s.radiance.x, sum2 += double(s.radiance.x) * s.radiance.x;
        if (s.density > 0 && (!sided || s.radiance.x > 0)) {  // lightPdf from the same start as the sample's
            V st = start0, pdf_n = surf_n;
            if (sided) { pdf_n = ZERO; st = add(p, mul(surf_n, copysignf(offset, float(dotd(surf_n, s.dir))))); }
            const V at = add(st, mul(s.dir, float(dotd(n, sub(tri[0], st)) / dotd(n, s.dir))));
            unlike += !(fabsf(lightPdf_0(p, pdf_n, st, 0, at) - s.density) <= 2e-3f * s.density);
        }
        const Random u = pcg(hash(7 * i + 1)), v = pcg(hash(7 * i + 2));  // Area sampling's variance as reference
        const float su = sqrtf(u.value);
        const V at = add(add(mul(tri[0], 1 - su), mul(tri[1], su * (1 - v.value))), mul(tri[2], su * v.value));
        const V d = sub(at, start0);
        const double ay = fabs(dotd(d, n)) / len(d) / dotd(d, d) * 0.5;
        area_sum += ay, area_sum2 += ay * ay;
    }
    const double mean = sum / N, var = fmax(sum2 / N - mean * mean, 0), se = sqrt(var / N);
    const double area_mean = area_sum / N, area_var = fmax(area_sum2 / N - area_mean * area_mean, 0);
    const bool ok = fabs(mean - om) <= fmax(4 * se, 1e-3 * om) && unlike == 0
        && ((expect > 0 && var < 0.1 * area_var) || (expect < 0 && var > 0.5 * area_var));
    printf("triangle, %-15s: %.6g +- %.3g of %.6g sr (var %.3g vs %.3g), unlike %d%s\n", name, mean, se, om, var,
        area_var, unlike, "  FAILED" + 8 * ok);
    return !ok;
}
int main() {
    place(1);
    const V b0 = tri[0], b1 = tri[1], b2 = tri[2], e1 = sub(b1, b0), e2 = sub(b2, b0), e3 = sub(b2, b1);
    const V n = cross(e1, e2), c = mul(add(add(b0, b1), b2), 1.0f / 3), down = mul(n, -1.0f / float(len(n)));
    const V up = mul(down, -1), cut_n = mul(e1, 1.0f / float(len(e1))); int failed = 0;
    const float edge = float(sqrt(fmax(dotd(e1, e1), fmax(dotd(e2, e2), dotd(e3, e3)))));
    failed += check("far", 1, add(c, mul(down, 6)), up, 0, false, -1);
    failed += check("near", 1, add(c, mul(down, 0.05f)), up, 0, false, 1);
    failed += check("grazing", 1, add(add(c, mul(e1, 1.5f)), mul(down, 0.02f)), up, 0, false, 1);
    failed += check("sided clear", 1, add(c, mul(down, 0.1f)), up, 0.01f, true, 1);
    failed += check("sided cutting", 1, add(c, mul(down, 0.1f)), cut_n, 1e-4f, true, -1);
    failed += check("inside 1x", 1, add(c, mul(down, edge * 0.98f)), up, 0, false, 1);
    failed += check("outside 1x", 1, add(c, mul(down, edge * 1.02f)), up, 0, false, -1);
    failed += check("inside 10x", 10, mul(add(c, mul(down, edge * 0.98f)), 10), up, 0, false, 1);
    failed += check("outside 10x", 10, mul(add(c, mul(down, edge * 1.02f)), 10), up, 0, false, -1);
    failed += check("tiny < 1e-5 sr", 1, add(add(c, mul(cut_n, 4.0f)), mul(down, 0.001f)), up, 0, false, -1);
    place(1);  // The density integrates to 1 over a 512 x 512 grid of barycentric cells from the near point
    const V p = add(c, mul(down, 0.05f)); double integral = 0; const int G = 512;
    for (int i = 0; i < G; i++) for (int j = 0; j < G - i; j++) for (int k = 0; k < 2; k++) {
        if (k && i + j + 1 >= G) continue;
        const float a = (i + (1.0f + float(k)) / 3) / G, b = (j + (1.0f + float(k)) / 3) / G;
        const V at = add(add(mul(b0, 1 - a - b), mul(b1, a)), mul(b2, b)), d = sub(at, p);
        integral += lightPdf_0(p, up, p, 0, at) * fabs(dotd(d, n)) / len(d) / dotd(d, d) / 2 / (double(G) * G);
    }
    const bool whole = fabs(integral - 1) < 5e-3;
    printf("triangle density integral: %.5f (1)%s\n", integral, "  FAILED" + 8 * whole);
    return failed + !whole;
}
