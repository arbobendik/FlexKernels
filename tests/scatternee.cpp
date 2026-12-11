#include <stdio.h>
#include <math.h>
#include <initializer_list>
#include "pathtracer.cpp"

using V = Vector<float, 3>;
static const V A(-0.5f, -0.4f, 1), B(0.7f, -0.3f, 1), C(0.1f, 0.6f, 1), DOWN(0, 0, -1);
static uint32_t hook_filling, lamp_leaf = 0, lamp_dark = 0;
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) {
    return Vector<uint32_t, 4>(1 + lamp_leaf, 0, lamp_dark, lamp_leaf);
}
uint32_t HookScene_lightSlot_0(Hit) { return 0; }
Vector<uint32_t, 4> HookScene_lightTrail_0(uint32_t) { return Vector<uint32_t, 4>(0, 0, 0, 0); }
bool HookScene_slotLeaf_0(uint32_t, uint32_t, Vector<uint32_t, 4>) { return true; }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
Light HookScene_light_0(uint32_t) { return Light{V(0, 0, 1), 0, V(1, 1, 1), 0, 0}; }
LightBounds HookScene_lightBounds_0(uint32_t) {
    return LightBounds{V(-0.5f, -0.4f, 1), V(0.7f, 0.6f, 1), DOWN, 1, 1};
}
uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) {
    return Matrix<float, 3, 3>(A.x, A.y, A.z, B.x, B.y, B.z, C.x, C.y, C.z);
}
Surface HookScene_surfaceAt_0(Hit, V, uint32_t state) {
    const V ONE(1, 1, 1), ZERO(0, 0, 0);
    return Surface{DOWN, DOWN, 0, {ONE, ONE, 1, 0, 0, 1, ZERO, ONE, 1}, false, state, 1, false, {ZERO, ZERO},
        0xFFFFFFFFu};
}
static int emission_misfits = 0;
static V from(0, 0, 0);
Surface HookScene_lightSurfaceAt_0(Hit hit, V point, uint32_t state, V dir, uint32_t depth, float length) {
    const V to(point.x - from.x, point.y - from.y, point.z - from.z);
    const float distance = sqrtf(to.x * to.x + to.y * to.y + to.z * to.z);
    emission_misfits += depth != 3 || fabsf(length - distance) > 1e-6f * distance
        || (dir.x * to.x + dir.y * to.y + dir.z * to.z) < (1 - 1e-6f) * distance;
    return HookScene_surfaceAt_0(hit, point, state);
}
static bool shadow_first = true, blocked = false;
bool HookScene_shadowFirst_0() { return shadow_first; }
bool HookScene_worldReadsPath_0() { return false; }
bool HookScene_lampsUsed_0() { return true; }
V HookScene_shadowTransmittanceIn_0(Ray, float, V, uint32_t filling, uint32_t, uint32_t, uint32_t, bool, float, float,
    Hit, Hit) {
    hook_filling = filling;
    return blocked ? V(0, 0, 0) : V(1, 1, 1);
}

Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(4, 2); }
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() { return Vector<uint32_t, 2>(5, 2); }
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2> cell) {
    return Vector<float, 4>(0, cell.x == 4 ? 0.5f : 0.25f, 0, 0);
}

int main() {
    // tan(omega / 2) = |a.(b x c)| / (|a||b||c| + (a.b)|c| + (a.c)|b| + (b.c)|a|) (Van Oosterom and Strackee 1983)
    const auto len = [](V v) { return sqrt(double(v.x) * v.x + double(v.y) * v.y + double(v.z) * v.z); };
    const auto dotd = [](V a, V b) { return double(a.x) * b.x + double(a.y) * b.y + double(a.z) * b.z; };
    const double triple = A.x * (B.y * C.z - B.z * C.y) - A.y * (B.x * C.z - B.z * C.x) + A.z * (B.x * C.y - B.y * C.x);
    const double omega = 2 * atan2(fabs(triple), len(A) * len(B) * len(C) + dotd(A, B) * len(C) + dotd(A, C) * len(B)
        + dotd(B, C) * len(A));
    const int N = 1 << 20;
    int failed = 0;
    for (const V dir : {V(0, 0, 1), V(0, 0, -1), V(1, 0, 0)}) {
        double sum = 0, sum2 = 0;
        for (int i = 0; i < N; i++) {
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 2>(9, 9), dir, 3, 0, false,
                0, 0, {}, false};
            const TreeSample s = sampleLightTree_0(V(0, 0, 0), dir, dir, 0, true, hash(i), &context);
            sum += s.radiance.x, sum2 += double(s.radiance.x) * s.radiance.x;
        }
        const double mean = sum / N, se = sqrt((sum2 / N - mean * mean) / N);
        const bool ok = fabs(mean - omega) < 4 * se && hook_filling == 9 && emission_misfits == 0;
        failed += !ok;
        printf("ray along (%g, %g, %g): %.5f +- %.5f of %.5f sr%s\n", dir.x, dir.y, dir.z, mean, se, omega,
            ok ? "" : "  FAILED");
    }
    {
        from = V(0, 0, 2);
        const V a(A.x, A.y, A.z - 2), b(B.x, B.y, B.z - 2), c(C.x, C.y, C.z - 2);
        const double triple = a.x * (b.y * c.z - b.z * c.y) - a.y * (b.x * c.z - b.z * c.x)
            + a.z * (b.x * c.y - b.y * c.x);
        const double behind = 2 * atan2(fabs(triple), len(a) * len(b) * len(c) + dotd(a, b) * len(c)
            + dotd(a, c) * len(b) + dotd(b, c) * len(a));
        double sum = 0, sum2 = 0;
        for (int i = 0; i < N; i++) {
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 2>(9, 9), DOWN, 3, 0,
                false, 0, 0, {}, false};
            const TreeSample s = sampleLightTree_0(from, DOWN, DOWN, 0, true, hash(i), &context);
            sum += s.radiance.x, sum2 += double(s.radiance.x) * s.radiance.x;
        }
        const double mean = sum / N, se = sqrt((sum2 / N - mean * mean) / N);
        const bool ok = fabs(mean - behind) < 4 * se && emission_misfits == 0;
        failed += !ok;
        printf("from behind the light: %.5f +- %.5f of %.5f sr%s\n", mean, se, behind, ok ? "" : "  FAILED");
        from = V(0, 0, 0);
    }
    int unlike = 0;
    for (int i = 0; i < 4096; i++) {
        ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 2>(9, 9), DOWN, 3, 0, false,
            0, 0, {}, false};
        blocked = i % 3 == 0;
        shadow_first = true;
        const TreeSample after = sampleLightTree_0(V(0, 0, 0), DOWN, DOWN, 0, true, hash(i), &context);
        shadow_first = false;
        const TreeSample before = sampleLightTree_0(V(0, 0, 0), DOWN, DOWN, 0, true, hash(i), &context);
        unlike += after.radiance.x != before.radiance.x || after.dir.x != before.dir.x || after.dir.z != before.dir.z
            || after.density != before.density;
    }
    blocked = false, shadow_first = true;
    failed += unlike != 0;
    printf("emitter shaded after its shadow test or before: %d of 4096 samples differ%s\n", unlike,
        unlike ? "  FAILED" : "");
    double least = 1, split = 1;
    for (int k = 0; k < 16; k++) {
        const V dir(cosf(0.4f * k) * 0.8f, 0.6f, sinf(0.4f * k) * 0.8f);
        least = fmin(least, escapeWeight_0(0.0f, dir));
        split = fmin(split, escapeWeight_0(0.25f / 3.14159265f, dir));
    }
    const bool whole = least == 1 && split < 1;
    failed += !whole;
    printf("escape after scattering: least weight %.5f of 1 (a vertex of density 1/(4 pi) would weigh %.5f)%s\n", least,
        split, whole ? "" : "  FAILED");
    // A lamp casting no shadow (its leaf's z 1) is light sampled whole: over a rough metal its sample is the unweighed
    // one bit for bit, where weighing it against the BSDF's density, as a lamp casting shadows is, leaves 0.128 of it
    {
        const V UP(0, 0, 1), in(0.0995f, 0.0995f, -0.99f);
        const char* const TAG[2] = {"", "  FAILED"};
        Material metal = {V(1, 1, 1), V(0, 0, 0), 0.3f, 1, 0, 1.5f, V(0, 0, 0), V(1, 1, 1), 1};
        int unequal = 0, densities = 0;
        double lit = 0, whole = 0;
        lamp_leaf = 1;
        for (int i = 0; i < N; i++) {
            ShadowContext context = {V(0, 0, 0), V(0, 0, 0), Vector<uint32_t, 2>(9, 9), UP, 3, 0, false, 0, 0, {},
                false};
            lamp_dark = 1;
            TreeSample dark = sampleLightTree_0(V(0, 0, 0), UP, UP, 0, false, hash(i), &context);
            lamp_dark = 0;
            TreeSample shaded = sampleLightTree_0(V(0, 0, 0), UP, UP, 0, false, hash(i), &context);
            Facets facets = drawFacets(in, UP, metal, hash(i));
            const V by_dark = lightBSDF_0(in, &dark, UP, UP, &metal, 1, 1, true, &facets, 0);
            const V reference = lightBSDF_0(in, &shaded, UP, UP, &metal, 1, 1, false, &facets, 0);
            lit += lightBSDF_0(in, &shaded, UP, UP, &metal, 1, 1, true, &facets, 0).x / N, whole += reference.x / N;
            unequal += by_dark.x != reference.x, densities += dark.density != 0 || !(shaded.density > 0);
        }
        lamp_leaf = 0;
        const bool ok = unequal == 0 && densities == 0 && whole > 0 && lit < 0.5 * whole;
        failed += !ok;
        printf("lamp casting no shadow: %d of %d samples off the unweighed one, %d densities wrong, "
            "shaded lamp %.3f of it%s\n", unequal, N, densities, lit / whole, TAG[!ok]);
    }
    // The emission of that lamp met by a BSDF ray after a vertex that light sampled counts nothing, the light sample
    // having taken it whole; after a vertex that sampled no light, a mirror's or smooth glass's, all of it; a lamp
    // casting shadows keeps a share of it either way
    {
        const V UP(0, 0, 1);
        const char* const TAG[2] = {"", "  FAILED"};
        Hit lamp = {Vector<float, 2>(0, 0), 0, 0, 1, 1};
        double weight[3];
        lamp_leaf = 1;
        for (const uint32_t k : {0u, 1u, 2u}) {
            lamp_dark = k < 2;
            NEEVertex vertex = {k == 1, 0.3f, V(0, 0, 0), UP, V(0, 0, 0)};
            weight[k] = emissionWeight_0(&vertex, &lamp, A);
        }
        lamp_leaf = 0;
        const bool ok = weight[0] == 0 && weight[1] == 1 && weight[2] > 0 && weight[2] < 1;
        failed += !ok;
        printf("lamp casting no shadow met by a BSDF ray: weight %g after light sampling, %g after none, "
            "%g as shaded%s\n", weight[0], weight[1], weight[2], TAG[!ok]);
    }
    return failed;
}
