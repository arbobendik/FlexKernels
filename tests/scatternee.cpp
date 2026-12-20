#include <stdio.h>
#include <math.h>
#include <initializer_list>
#include "pathtracer.cpp"

using V = Vector<float, 3>;
static const V A(-0.5f, -0.4f, 1), B(0.7f, -0.3f, 1), C(0.1f, 0.6f, 1), DOWN(0, 0, -1);
static uint32_t hook_filling;
// The light: the triangle ABC, or with rect a rectangle lamp (leaf 2, shape 1) about R[0], half axes R[1] - R[0], R[2] - R[0]
static bool rect = false;
static V R[3];
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) { return Vector<uint32_t, 4>(rect ? 2 : 1, 0, 0, rect ? 1 : 0); }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
LightBounds HookScene_lightBounds_0(uint32_t) {
    if (rect) return LightBounds{V(R[0].x - 2, R[0].y - 2, R[0].z), V(R[0].x + 2, R[0].y + 2, R[0].z), DOWN, 1, 1};
    return LightBounds{V(-0.5f, -0.4f, 1), V(0.7f, 0.6f, 1), DOWN, 1, 1};
}
uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
Light HookScene_light_0(uint32_t) { return {}; }  // A sphere's or a soft disk's alone, which no case has
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) {
    if (rect) return Matrix<float, 3, 3>(R[0].x, R[0].y, R[0].z, R[1].x, R[1].y, R[1].z, R[2].x, R[2].y, R[2].z);
    return Matrix<float, 3, 3>(A.x, A.y, A.z, B.x, B.y, B.z, C.x, C.y, C.z);
}
Surface sceneSurfaceAt(Hit, V, uint32_t state) {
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
    return sceneSurfaceAt(hit, point, state);
}
static bool shadow_first = true, blocked = false;
bool fcptShadowFirst() { return shadow_first; }
bool fcptWorldReadsPath() { return false; }
bool fcptLampsUsed() { return true; }
bool fcptCameraMediaUsed() { return true; }
V HookScene_shadowTransmittanceIn_0(Ray, float, V, Vector<uint32_t, 2> filling, uint32_t, uint32_t, uint32_t, bool, float, float,
    Hit, Hit) {
    hook_filling = filling.x;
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
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 4>(9, 0xFFFFFFFFu, 9, 0xFFFFFFFFu), dir, 3, 0, false,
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
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 4>(9, 0xFFFFFFFFu, 9, 0xFFFFFFFFu), DOWN, 3, 0,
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
    // A rectangle lamp facing the origin: its solid angle, two triangles' (Van Oosterom and Strackee), near (sampled in solid
    // angle), far (below RECTANGLE_SOLID_LEAST: by its area) and sheared (axes skewed: by its area)
    const auto tri = [&](V a, V b, V c) {
        const double t = a.x * (b.y * c.z - b.z * c.y) - a.y * (b.x * c.z - b.z * c.x) + a.z * (b.x * c.y - b.y * c.x);
        return 2 * atan2(fabs(t), len(a) * len(b) * len(c) + dotd(a, b) * len(c) + dotd(a, c) * len(b) + dotd(b, c) * len(a));
    };
    struct Lamp { const char* name; V center, x, y; };
    for (const Lamp& lamp : {Lamp{"near", V(0.3f, 0, 0.05f), V(1.5f, 0, 0), V(0, 0.2f, 0)},
        Lamp{"far", V(1, 0, 40), V(0.3f, 0, 0), V(0, 0.2f, 0)},
        Lamp{"sheared", V(0.1f, 0.2f, 0.3f), V(0.8f, 0, 0), V(0.3f, 0.5f, 0)}}) {
        const auto at = [&](float u, float v) {
            return V(lamp.center.x + u * lamp.x.x + v * lamp.y.x, lamp.center.y + u * lamp.x.y + v * lamp.y.y,
                lamp.center.z + u * lamp.x.z + v * lamp.y.z);
        };
        rect = true;
        R[0] = at(0, 0), R[1] = at(1, 0), R[2] = at(0, 1);
        const V c0 = at(-1, -1), c1 = at(1, -1), c2 = at(1, 1), c3 = at(-1, 1);
        const double omega = tri(c0, c1, c2) + tri(c0, c2, c3);
        double sum = 0, sum2 = 0;
        for (int i = 0; i < N; i++) {
            ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 4>(9, 0xFFFFFFFFu, 9, 0xFFFFFFFFu), DOWN, 3, 0,
                false, 0, 0, {}, false};
            const TreeSample s = sampleLightTree_0(V(0, 0, 0), DOWN, DOWN, 0, true, hash(i), &context);
            sum += s.radiance.x, sum2 += double(s.radiance.x) * s.radiance.x;
        }
        // In solid angle every sample is the solid angle itself, its spread float's alone
        const double mean = sum / N, se = sqrt(fmax(sum2 / N - mean * mean, 0) / N);
        const bool ok = fabs(mean - omega) < 4 * se + 1e-4 * omega && emission_misfits == 0;
        failed += !ok;
        printf("rectangle lamp %s: %.6f +- %.6f of %.6f sr%s\n", lamp.name, mean, se, omega, ok ? "" : "  FAILED");
    }
    rect = false;
    int unlike = 0;
    for (int i = 0; i < 4096; i++) {
        ShadowContext context = {V(0.1f, 0.1f, 0.1f), V(0.1f, 0.1f, 0.1f), Vector<uint32_t, 4>(9, 0xFFFFFFFFu, 9, 0xFFFFFFFFu), DOWN, 3, 0, false,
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
    return failed;
}
