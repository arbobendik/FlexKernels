// Closures as Cycles keeps them: one closure is sampleBSDF bit for bit; closuresBSDF is the weighted sum of each
// closure's BSDF; sampleClosures' throughputs average to the weighted closures' albedo within three standard errors,
// for gold, silver and blue and for a rough white dielectric and white metal, mixed by weights not summing to one; and
// Lambert's directions follow closuresBSDF's density. Mixes of lobes sampleBSDF picks by its drawn half vector aren't
// histogrammed: their density is MIS's approximation, the throughput not dividing by it
#include <stdio.h>
#include <math.h>
#include "pathtracer.cpp"

using V = Vector<float, 3>; using F2 = Vector<float, 2>; using U2 = Vector<uint32_t, 2>;
using U4 = Vector<uint32_t, 4>; using F4 = Vector<float, 4>;
static const V ZERO(0, 0, 0), ONE(1, 1, 1);
static const Hit NO_HIT = {F2(0, 0), 0xFFFFFFFFu, 0, 0, 0};
static Material MIX[4]; static float WEIGHTS[4];
static Material mixed(uint32_t offset, uint32_t k) { return MIX[offset + k]; }
static float weight(uint32_t offset, uint32_t k) { return WEIGHTS[offset + k]; }
struct Sphere { V center; float radius; Material mat; uint32_t offset, count; float tilt; };
static Sphere SPHERES[4]; static uint32_t SPHERE_COUNT = 0, MAX_BOUNCES = 2;
static bool USE_CDF = true, LOBE_WORLD = false; static int SKY_SHADOWS = 0;
static float dotv(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static V scaled(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }
Hit HookScene_traverseInstanceBVH_0(Ray ray, bool, float max_len, bool surface, Hit left, bool) {
    Hit hit = {F2(0, 0), 0xFFFFFFFFu, 0, 0, max_len};
    float near = 0.0f;
    if (surface) near = 1e-4f;
    for (uint32_t i = 0; i < SPHERE_COUNT; i++) {
        const double ox = double(ray.origin.x) - SPHERES[i].center.x, oy = double(ray.origin.y) - SPHERES[i].center.y,
            oz = double(ray.origin.z) - SPHERES[i].center.z, r = SPHERES[i].radius;
        const double b = ox * ray.unit_direction.x + oy * ray.unit_direction.y + oz * ray.unit_direction.z;
        const double disc = b * b - (ox * ox + oy * oy + oz * oz - r * r);
        if (disc < 0) continue;
        const double s = sqrt(disc);
        const float roots[2] = {float(-b - s), float(-b + s)};
        for (int k = 0; k < 2; k++) {
            const float t = roots[k];
            if (!(t > near) || (left.instance_index == i && !(t > 1e-4f * SPHERES[i].radius))) continue;
            if (t < hit.distance) {
                const V on = ray.origin + scaled(ray.unit_direction, t) - SPHERES[i].center;
                hit.instance_index = i, hit.distance = t;
                hit.uv = F2(acosf(fmaxf(-1, fminf(1, on.z / SPHERES[i].radius))), atan2f(on.y, on.x));
            }
            break;
        }
    }
    return hit;
}
Surface HookScene_surfaceAtPath_0(Hit hit, V o, uint32_t st, float, uint32_t, uint32_t, uint32_t, V, F2) {
    const Sphere& s = SPHERES[hit.instance_index];
    const V n = scaled(o - s.center, 1.0f / s.radius);
    V smooth = n;
    if (s.tilt != 0.0f) {
        const V x = V(1, 0, 0) - scaled(n, n.x);
        smooth = scaled(n, cosf(s.tilt)) + scaled(x, sinf(s.tilt) / sqrtf(dotv(x, x)));
    }
    Surface sf = {smooth, n, 1e-4f, s.mat, false, st, 1.0f, false, {ZERO, ZERO}, 0xFFFFFFFFu};
    sf.closure_offset = s.offset, sf.closure_count = s.count;
    return sf;
}
Surface HookScene_surfaceAt_0(Hit h, V o, uint32_t s) {
    return HookScene_surfaceAtPath_0(h, o, s, 0, 0, 1, 0, ZERO, F2(0, 0));
}
Surface HookScene_lightSurfaceAt_0(Hit h, V p, uint32_t s, V, uint32_t, float) {
    return HookScene_surfaceAt_0(h, p, s);
}
SampleBSDF HookScene_connectHair_0(V, V, V, V, V) { return {}; }
SampleBSDF HookScene_sampleHair_0(V, V, V, V, uint32_t) { return {}; }
uint32_t HookScene_layers_0(Hit) { return 1; }            uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
uint32_t HookScene_lightSlot_0(Hit) { return 0; }         uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
uint32_t HookScene_lightBounces_0(Hit) { return 0xFFFFFFFFu; }
U4 HookScene_lightNode_0(uint32_t) { return U4(1, 0, 0, 0); }
U4 HookScene_lightTrail_0(uint32_t) { return U4(0, 0, 0, 0); }
LightBounds HookScene_lightBounds_0(uint32_t) { return LightBounds{ZERO, ZERO, V(0, 0, 1), 0, 1}; }
bool HookScene_slotLeaf_0(uint32_t, uint32_t, U4) { return false; }  Light HookScene_light_0(uint32_t) { return {}; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) { return Matrix<float, 3, 3>(0.0f); }
V HookScene_calculatePointLightContrib_0(uint32_t, V, uint32_t, uint32_t, float) { return ZERO; }
V HookScene_hitPosition_0(Hit hit) {
    const Sphere& s = SPHERES[hit.instance_index];
    return s.center + scaled(V(sinf(hit.uv.x) * cosf(hit.uv.y), sinf(hit.uv.x) * sinf(hit.uv.y), cosf(hit.uv.x)),
        s.radius);
}
V HookScene_shadowTransmittanceIn_0(Ray ray, float l, V, uint32_t, uint32_t, uint32_t, uint32_t, bool sf, float, float,
    Hit left, Hit) {
    if (!(l < 4294967296.0f)) SKY_SHADOWS++;
    if (HookScene_traverseInstanceBVH_0(ray, false, l, sf, left, false).instance_index != 0xFFFFFFFFu) return ZERO;
    return ONE;
}
uint32_t HookScene_maxBounces_0() { return MAX_BOUNCES; } bool HookScene_worldReadsPath_0() { return LOBE_WORLD; }
bool HookScene_flagsEscapes_0() { return true; }          V HookScene_ambient_0() { return ONE; }
V HookScene_env_map_sample_0(V, uint32_t, uint32_t lobe) {
    if (LOBE_WORLD && (lobe & ~8u) != 0u) return scaled(ONE, 0.5f);
    return ONE;
}
U2 HookScene_environmentMapSize_0() { return U2(4, 2); }  void HookScene_scattered_0(V, V) {}
U2 HookScene_environmentCdfSize_0() { if (USE_CDF) return U2(5, 2); return U2(1, 1); }
F4 HookScene_environmentCdf_0(U2 c) {
    if (c.x == 4) return F4((c.y + 1) / 2.0f, 0.5f, 0, 0);
    return F4((c.x + 1) / 4.0f, 0.25f, 0, 0);
}
Medium HookScene_cameraMedium_0(V, float, uint32_t* f) { *f = 0xFFFFFFFFu; return Medium{ZERO, ZERO}; }
bool HookScene_varyingUsed_0() { return false; }          bool HookScene_hairUsed_0() { return false; }
bool HookScene_lampsUsed_0() { return false; }            bool HookScene_dispersionUsed_0() { return false; }
bool HookScene_shadowFirst_0() { return true; }           float HookScene_majorant_0(uint32_t) { return 0.0f; }
Medium HookScene_outsideMedium_0(Hit) { return Medium{ZERO, ZERO}; }
float HookScene_trackMedium_0(uint32_t, V, V, float d, uint32_t*, V*, V*, V*, V*, float*, uint32_t, uint32_t, bool) {
    return 2 * d;
}
static Material material(Vector<float, 3> albedo, float roughness, float metallic, float transmission) {
    return Material{albedo, ZERO, roughness, metallic, transmission, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
static Vector<float, 3> dir(float a, float b) {
    return Vector<float, 3>(sinf(a) * cosf(b), sinf(a) * sinf(b), cosf(a));
}

// The directions sampleClosures draws against closuresBSDF's density: 512 bins of equal solid angle, 32 in z by 16
// in phi, each's expected count N times its density's mean over 16 points times 4 pi / 512, every bin expecting over
// 400 within five standard deviations of its count
static bool histogram(const char* name, unsigned count) {
    const Vector<float, 3> n(0, 0, 1), in_dir = negate_0(dir(acosf(0.5f), 0));
    const int N = 4000000, Z = 32, P = 16;
    static double seen[Z * P];
    for (int b = 0; b < Z * P; b++) seen[b] = 0;
    for (int s = 0; s < N; s++) {
        const SampleBSDF m = sampleClosures(in_dir, n, 0, count, 0, 1, 1.5f, unsigned(s) * 2654435769u);
        const Vector<float, 3> l = m.unit_direction;
        const int z = fmin(Z - 1, (l.z + 1) / 2 * Z), p = fmin(P - 1, (atan2f(l.y, l.x) + M_PI) / (2 * M_PI) * P);
        seen[z * P + p]++;
    }
    double worst = 0;
    for (int z = 0; z < Z; z++) for (int p = 0; p < P; p++) {
        double mean = 0;
        for (int i = 0; i < 256; i++) {
            const float c = -1 + 2 * (z + (i % 16 + 0.5f) / 16) / Z, a = -M_PI + 2 * M_PI * (p + (i / 16 + 0.5f) / 16) / P;
            const Vector<float, 3> l(sqrtf(1 - c * c) * cosf(a), sqrtf(1 - c * c) * sinf(a), c);
            float density;
            closuresBSDF(in_dir, l, n, 0, count, 0, 0, 0, 1, 1.5f, c < 0, unsigned(z * P + p), &density);
            mean += density / 256;
        }
        const double expected = N * mean * 4 * M_PI / (Z * P);
        if (expected > 400) worst = fmax(worst, fabs(seen[z * P + p] - expected) / sqrt(expected));
    }
    printf("%s: sampled directions off closuresBSDF's density by at most %.1f standard deviations per bin%s\n", name,
        worst, worst < 5 ? "" : "  FAILED");
    return worst < 5;
}

// One closure of weight 1: sampleBSDF's sample, every field bit for bit, over 4096 in-directions
static int single() {
    int differ = 0;
    const Vector<float, 3> n(0, 0, 1);
    for (unsigned s = 0; s < 4096; s++) {
        const Vector<float, 3> in_dir = negate_0(dir(1.4f * (s % 64) / 64, 0.1f * s));
        const SampleBSDF a = sampleClosures(in_dir, n, 0, 1, 0, 1, 1.5f, s);
        const SampleBSDF b = sampleBSDF(in_dir, n, MIX[0], 1, 1.5f, drawFacets(in_dir, n, MIX[0], s), s,
            Vector<float, 2>(0, 0));
        differ += a.throughput.x != b.throughput.x || a.throughput.y != b.throughput.y
            || a.throughput.z != b.throughput.z || a.unit_direction.x != b.unit_direction.x
            || a.unit_direction.y != b.unit_direction.y || a.unit_direction.z != b.unit_direction.z || a.pdf != b.pdf
            || a.lobe != b.lobe || a.refracted != b.refracted || a.random_state != b.random_state;
    }
    return differ;
}

// Albedo at a cosine of 0.5: the mix's sampled throughputs against each closure sampled alone, weighted, every
// channel within three standard errors
static bool albedo(const char* name, unsigned count) {
    const Vector<float, 3> n(0, 0, 1), in_dir = negate_0(dir(acosf(0.5f), 0));
    const int N = 400000;
    double mix[3] = {}, mix2[3] = {}, ref[3] = {}, ref2[3] = {};
    for (int s = 0; s < N; s++) {
        const SampleBSDF m = sampleClosures(in_dir, n, 0, count, 0, 1, 1.5f, unsigned(s) * 2654435769u);
        Vector<float, 3> r = ZERO;
        for (unsigned k = 0; k < count; k++) {
            const unsigned state = unsigned(s) * 2246822519u + k;
            const SampleBSDF o = sampleBSDF(in_dir, n, MIX[k], 1, 1.5f, drawFacets(in_dir, n, MIX[k], state), state,
                Vector<float, 2>(0, 0));
            r = r + o.throughput * Vector<float, 3>(WEIGHTS[k]);
        }
        const double c[3] = {m.throughput.x, m.throughput.y, m.throughput.z}, rr[3] = {r.x, r.y, r.z};
        for (int j = 0; j < 3; j++) mix[j] += c[j], mix2[j] += c[j] * c[j], ref[j] += rr[j], ref2[j] += rr[j] * rr[j];
    }
    bool ok = true;
    double worst = 0;
    printf("%s albedo:", name);
    for (int j = 0; j < 3; j++) {
        const double a = mix[j] / N, b = ref[j] / N;
        const double e = sqrt((mix2[j] / N - a * a) / N + (ref2[j] / N - b * b) / N);
        printf(" %.4f vs %.4f +- %.4f,", a, b, e);
        worst = fmax(worst, fabs(a - b) / e);
        ok = ok && fabs(a - b) < 3 * e;
    }
    printf(" mix off the weighted closures by at most %.1f standard errors%s\n", worst, ok ? "" : "  FAILED");
    return ok;
}

static Domain cameraDomain(V cam, V aim, float angle, int i) {
    const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
    const float z = 1 - u.value * (1 - cosf(angle)), r = sqrtf(fmaxf(0, 1 - z * z)), phi = 6.2831853f * v.value;
    const V w = scaled(aim - cam, 1 / sqrtf(dotv(aim - cam, aim - cam)));
    V t(0, 1, 0);
    if (fabsf(w.x) < 0.9f) t = V(1, 0, 0);
    const V a = scaled(t - scaled(w, dotv(t, w)), 1 / sqrtf(1 - dotv(t, w) * dotv(t, w)));
    const V b(w.y * a.z - w.z * a.y, w.z * a.x - w.x * a.z, w.x * a.y - w.y * a.x);
    const V d = scaled(a, r * cosf(phi)) + scaled(b, r * sinf(phi)) + scaled(w, z);
    const Hit hit = HookScene_traverseInstanceBVH_0(Ray{cam, d}, true, 1e30f, true, NO_HIT, true);
    return Domain{cam, cam + scaled(d, hit.distance), hit};
}
static void furnaceWalk(int n, V cam, V aim, float angle, double& mean, double& se) {
    double sum = 0, sum2 = 0;
    for (int i = 0; i < n; i++) {
        const Domain dom = cameraDomain(cam, aim, angle, i);
        Reservoir path = {};
        path.seed = hash(3 * i + 2);
        Selection sel = {};
        sel.random_state = hash(3 * i + 3);
        walk_hook(dom, path, false, 1, &sel);
        const double y = sel.color.x;
        sum += y, sum2 += y * y;
    }
    mean = sum / n, se = sqrt(fmax(sum2 / n - mean * mean, 0) / n);
}
static bool skyTests() {
    bool ok = true;
    const Material lam = Material{ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    MIX[0] = lam, MIX[1] = material(ONE, 0.3f, 1, 0), WEIGHTS[0] = 0.6f, WEIGHTS[1] = 0.4f;
    SPHERES[0] = {ZERO, 1, material(V(0.1f, 0.1f, 0.1f), 0.5f, 0, 0), 0, 2, 0};
    SPHERE_COUNT = 1, MAX_BOUNCES = 2;
    const char* tag[2] = {"", "  FAILED"};
    for (int lp = 0; lp < 2; lp++) {
        LOBE_WORLD = lp == 1;
        USE_CDF = true, SKY_SHADOWS = 0;
        double m_sky = 0, se_sky = 0, m_ref = 0, se_ref = 0;
        furnaceWalk(1 << 15, V(0, 0, 3), ZERO, 0.3f, m_sky, se_sky);
        const int shadows = SKY_SHADOWS;
        USE_CDF = false;
        furnaceWalk(1 << 15, V(0, 0, 3), ZERO, 0.3f, m_ref, se_ref);
        const double se = sqrt(se_sky * se_sky + se_ref * se_ref);
        const bool pass = shadows > 0 && fabs(m_sky - m_ref) < fmax(4 * se, 1e-4);
        printf("mixed sky (worldReadsPath=%d): %.5f vs %.5f +- %.5f, shadows %d%s\n", lp, m_sky, m_ref, se, shadows,
            tag[!pass]);
        ok = ok && pass;
    }
    // A mix of one closure, a dielectric whose diffuse and glossy shares follow its drawn microfacet, lit by the
    // CDF-sampled sky as that closure alone is, paired seed by seed within four standard errors: the light sample
    // weighs the closure's lobes as sampling it does
    const Material glossy = material(V(0.8f, 0.6f, 0.4f), 0.1f, 0, 0);
    MIX[0] = glossy, MIX[1] = lam, WEIGHTS[0] = 1, WEIGHTS[1] = 0;
    LOBE_WORLD = false, USE_CDF = true;
    double sum = 0, sum2 = 0;
    const int n = 1 << 16;
    for (int i = 0; i < n; i++) {
        const Domain dom = cameraDomain(V(0, 0, 3), ZERO, 0.3f, i);
        double y[2];
        for (int c = 0; c < 2; c++) {
            SPHERES[0] = {ZERO, 1, glossy, 0, c == 0 ? 2u : 0u, 0};
            Reservoir path = {};
            path.seed = hash(3 * i + 2);
            Selection sel = {};
            sel.random_state = hash(3 * i + 3);
            walk_hook(dom, path, false, 1, &sel);
            y[c] = sel.color.x;
        }
        sum += y[0] - y[1], sum2 += (y[0] - y[1]) * (y[0] - y[1]);
    }
    const double d = sum / n, d_se = sqrt(fmax(sum2 / n - d * d, 0) / n);
    const bool alone = fabs(d) <= 4 * d_se;
    printf("mixed sky lobes: one-closure mix minus the closure alone %.5f +- %.5f%s\n", d, d_se, tag[!alone]);
    ok = ok && alone;
    MIX[0] = Material{V(0.8f, 0.2f, 0.1f), ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    MIX[1] = material(V(0.1f, 0.3f, 0.9f), 0.3f, 1, 0), WEIGHTS[0] = 0.6f, WEIGHTS[1] = 0.4f;
    SPHERES[0] = {ZERO, 1, lam, 0, 0, 0};
    SPHERES[1] = {V(0, 0, 2.5f), 1, material(V(0, 0.9f, 0), 0.5f, 0, 0), 0, 2, 0};
    SPHERE_COUNT = 2, MAX_BOUNCES = 2, USE_CDF = true;
    for (int lp = 0; lp < 2; lp++) {
        LOBE_WORLD = lp == 1;
        int seen = 0;
        double worst = 0;
        for (int i = 0; i < 4096; i++) {
            const Domain dom = cameraDomain(V(2.5f, 0, 0), ZERO, 0.35f, i);
            Reservoir path = {};
            path.seed = hash(3 * i + 2);
            Selection sel = {};
            sel.random_state = hash(3 * i + 3);
            walk_hook(dom, path, false, 1, &sel);
            const Reservoir kept = finalize(sel, 1);
            const uint32_t end = kept.path & 31u, k = (kept.path >> 5) & 31u, rc = (kept.path >> 10) & 3u;
            const uint32_t type = (kept.path >> 12) & 7u;
            if (!(kept.w > 0) || rc != 1u || k != 1u || end != 1u || type != 4u) continue;
            seen++;
            Selection dummy = {};
            const Shift sh = walk_hook(dom, kept, true, 0, &dummy);
            worst = fmax(worst, fabs(sh.f.x - kept.f.x) + fabs(sh.f.y - kept.f.y) + fabs(sh.f.z - kept.f.z)
                + fabs(sh.jac - 1.0f));
        }
        const bool pass = seen > 0 && worst < 1e-4;
        printf("mixed END_SKY replay (worldReadsPath=%d): %d paths, max err %.1e%s\n", lp, seen, worst, tag[!pass]);
        ok = ok && pass;
    }
    WEIGHTS[0] = 0, WEIGHTS[1] = 0, SPHERE_COUNT = 1;
    SPHERES[0] = {ZERO, 1, lam, 0, 2, 0};
    bool zero_ok = true;
    for (int lp = 0; lp < 2; lp++) {
        LOBE_WORLD = lp == 1;
        const Domain dom = cameraDomain(V(0, 0, 3), ZERO, 0.2f, 7);
        Reservoir path = {};
        path.seed = 42;
        Selection sel = {};
        sel.random_state = 99;
        walk_hook(dom, path, false, 1, &sel);
        zero_ok = zero_ok && isfinite(sel.color.x) && isfinite(sel.color.y) && isfinite(sel.color.z)
            && sel.color.x == 0 && sel.color.y == 0 && sel.color.z == 0;
    }
    printf("mixed sky zero weights: finite zero %d%s\n", zero_ok, tag[!zero_ok]);
    return ok && zero_ok;
}
static bool restirTests() {
    bool ok = true;
    const char* tag[2] = {"", "  FAILED"};
    const Material lam = Material{ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    // Two mixed spheres: RC_SURFACE and RC_ENV reconnections, identity replay, and cross-domain shift
    MIX[0] = Material{V(0.8f, 0.3f, 0.2f), ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    MIX[1] = material(V(0.2f, 0.5f, 0.9f), 0.3f, 1, 0), WEIGHTS[0] = 0.6f, WEIGHTS[1] = 0.4f;
    SPHERES[0] = {ZERO, 1, material(V(0.5f, 0.5f, 0.5f), 0.5f, 0, 0), 0, 2, 0};
    SPHERES[1] = {V(0, 0, 2.5f), 1, material(V(0.5f, 0.5f, 0.5f), 0.5f, 0, 0), 0, 2, 0};
    SPHERE_COUNT = 2, MAX_BOUNCES = 3, USE_CDF = true, LOBE_WORLD = false;
    int rc_surf = 0, rc_env = 0, cross_ok = 0;
    double f_err = 0, jac_err = 0;
    for (int i = 0; i < 4096; i++) {
        const Domain dom = cameraDomain(V(2.5f, 0, 0), ZERO, 0.35f, i);
        Reservoir path = {};
        path.seed = hash(3 * i + 2);
        Selection sel = {};
        sel.random_state = hash(3 * i + 3);
        walk_hook(dom, path, false, 1, &sel);
        const Reservoir kept = finalize(sel, 1);
        const uint32_t rc = (kept.path >> 10) & 3u;
        if (!(kept.w > 0) || (rc != 1u && rc != 3u)) continue;
        if (rc == 1u) rc_surf++;
        if (rc == 3u) rc_env++;
        Selection dummy = {};
        const Shift sh = walk_hook(dom, kept, true, 0, &dummy);
        f_err = fmax(f_err, fabs(sh.f.x / sh.jac - kept.f.x) + fabs(sh.f.y / sh.jac - kept.f.y)
            + fabs(sh.f.z / sh.jac - kept.f.z));
        jac_err = fmax(jac_err, fabs(sh.jac - 1.0f));
        const Domain dom2 = cameraDomain(V(2.5f, 0.05f, 0.02f), ZERO, 0.35f, i);
        const Shift cs = walk_hook(dom2, kept, true, 0, &dummy);
        if (cs.jac > 0 && isfinite(cs.f.x) && isfinite(cs.jac)) cross_ok++;
    }
    const bool rc_pass = rc_surf > 0 && rc_env > 0 && cross_ok > 0 && f_err < 1e-5 && jac_err < 5e-4;
    printf("mixed ReSTIR: RC_SURFACE %d, RC_ENV %d, cross %d, f err %.1e, jac err %.1e%s\n", rc_surf, rc_env,
        cross_ok, f_err, jac_err, tag[!rc_pass]);
    ok = ok && rc_pass;
    // Mirror (roughness=0) + diffuse (roughness=1) with averaged material roughness=0.5
    MIX[0] = material(ONE, 0.0f, 1, 0), MIX[1] = lam, WEIGHTS[0] = 0.5f, WEIGHTS[1] = 0.5f;
    SPHERES[0] = {ZERO, 1, material(ONE, 0.5f, 0.5f, 0), 0, 2, 0};
    SPHERE_COUNT = 1, MAX_BOUNCES = 2, USE_CDF = true;
    int delta_env = 0, rough_env = 0;
    double mirror_err = 0;
    for (int i = 0; i < 4096; i++) {
        const Domain dom = cameraDomain(V(0, 0, 3), ZERO, 0.3f, i);
        Reservoir path = {};
        path.seed = hash(3 * i + 2);
        Selection sel = {};
        sel.random_state = hash(3 * i + 3);
        walk_hook(dom, path, false, 1, &sel);
        const Reservoir kept = finalize(sel, 1);
        const uint32_t rc = (kept.path >> 10) & 3u, type = (kept.path >> 12) & 7u;
        if (!(kept.w > 0) || type != 3u) continue;
        if (rc == 0u) delta_env++;
        if (rc == 3u) rough_env++;
        Selection dummy = {};
        const Shift sh = walk_hook(dom, kept, true, 0, &dummy);
        mirror_err = fmax(mirror_err, fabs(sh.f.x - kept.f.x) + fabs(sh.jac - 1.0f));
    }
    const bool mir_pass = delta_env > 0 && rough_env > 0 && mirror_err < 1e-4;
    printf("mixed mirror+diffuse: delta %d, rough %d, replay err %.1e%s\n", delta_env, rough_env, mirror_err,
        tag[!mir_pass]);
    ok = ok && mir_pass;
    // Translucent + diffuse with opaque averaged surface.material: per-closure isTranslucent replay
    MIX[0] = lam;
    MIX[1] = Material{ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ONE, ZERO, 0.5f, 0, 0, ZERO};
    WEIGHTS[0] = 0.5f, WEIGHTS[1] = 0.5f;
    SPHERES[0] = {ZERO, 1, lam, 0, 2, 0};
    SPHERE_COUNT = 1, MAX_BOUNCES = 2, USE_CDF = true;
    int tr_rc = 0;
    double tr_err = 0;
    for (int i = 0; i < 4096; i++) {
        const Domain dom = cameraDomain(V(0, 0, 3), ZERO, 0.3f, i);
        Reservoir path = {};
        path.seed = hash(3 * i + 2);
        Selection sel = {};
        sel.random_state = hash(3 * i + 3);
        walk_hook(dom, path, false, 1, &sel);
        const Reservoir kept = finalize(sel, 1);
        const uint32_t rc = (kept.path >> 10) & 3u;
        if (!(kept.w > 0) || rc != 3u) continue;
        tr_rc++;
        Selection dummy = {};
        const Shift sh = walk_hook(dom, kept, true, 0, &dummy);
        tr_err = fmax(tr_err, fabs(sh.f.x - kept.f.x) + fabs(sh.jac - 1.0f));
    }
    const bool tr_pass = tr_rc > 0 && tr_err < 1e-4;
    printf("mixed translucent+diffuse: RC_ENV %d, replay err %.1e%s\n", tr_rc, tr_err, tag[!tr_pass]);
    return ok && tr_pass;
}

int main() {
    fkClosureMaterial = mixed, fkClosureWeight = weight;
    const Vector<float, 3> n(0, 0, 1);
    MIX[0] = material(Vector<float, 3>(1, 0.78f, 0.34f), 0.3f, 1, 0);
    MIX[1] = material(Vector<float, 3>(0.97f, 0.96f, 0.91f), 0.2f, 1, 0);
    MIX[2] = material(Vector<float, 3>(0.1f, 0.2f, 0.8f), 0.5f, 0, 0);
    WEIGHTS[1] = 0.3f, WEIGHTS[2] = 0.1f;
    // One closure, gold and the rough white dielectric, each of weight 1
    WEIGHTS[0] = 1;
    int differ = single();
    MIX[0] = material(ONE, 0.6f, 0, 0);
    differ += single();
    printf("closures: one closure differs from sampleBSDF in %d of 8192%s\n", differ, differ == 0 ? "" : "  FAILED");
    bool ok = differ == 0;
    // Control: Lambert alone (IOR 1, specular level 0, no reflection), whose density sampleBSDF draws exactly
    MIX[0] = Material{ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    ok = histogram("Lambert alone", 1) && ok;
    MIX[0] = material(Vector<float, 3>(1, 0.78f, 0.34f), 0.3f, 1, 0), WEIGHTS[0] = 0.5f;
    double worst = 0;
    for (unsigned s = 0; s < 4096; s++) {
        const Vector<float, 3> in_dir = negate_0(dir(1.4f * (s % 64) / 64, 0.1f * s));
        const Vector<float, 3> out = dir(1.5f * (s / 64) / 64, 2.3f * s);
        float density;
        const Vector<float, 3> f = closuresBSDF(in_dir, out, n, 0, 3, 0, 0, 0, 1, 1.5f, false, s, &density);
        Vector<float, 3> sum = ZERO;
        for (unsigned k = 0; k < 3; k++) {
            FixedArray<Vector<float, 3>, 6> t;
            FixedArray<float, 6> p;
            // Each closure by the microfacets sampleBSDF draws for it
            BSDF(in_dir, out, n, MIX[k], 1, 1.5f, false, drawFacets(in_dir, n, MIX[k], s), &t, &p);
            for (unsigned i = 0; i < 6; i++) sum = sum + t[i] * Vector<float, 3>(WEIGHTS[k] * p[i]);
        }
        worst = fmax(worst, fabs(f.x - sum.x) + fabs(f.y - sum.y) + fabs(f.z - sum.z));
    }
    printf("closures: three's BSDF off the weighted sum by %.1e%s\n", worst, worst < 1e-5 ? "" : "  FAILED");
    ok = worst < 1e-5 && ok;
    ok = albedo("gold, silver, blue", 3) && ok;
    MIX[0] = material(ONE, 0.6f, 0, 0), MIX[1] = material(ONE, 0.2f, 1, 0), WEIGHTS[0] = 0.6f, WEIGHTS[1] = 0.3f;
    ok = albedo("rough dielectric and metal", 2) && ok;
    // Diffuse + Translucent lit from the front and from behind, including grazing directions across the shading normal
    MIX[0] = Material{ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    MIX[1] = Material{ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ONE, ZERO, 0.5f, 0, 0, ZERO};
    WEIGHTS[0] = 0.5f, WEIGHTS[1] = 0.5f;
    bool finite = true;
    double mix_err = 0;
    const Vector<float, 3> down(0, 0, -1);
    for (int side = 0; side < 2; side++) for (int k = 0; k < 2; k++) {
        const Vector<float, 3> out = dir(k ? 2.5f : 0.5f, 0.3f);
        float density;
        const Vector<float, 3> f = closuresBSDF(down, out, n, 0, 2, 0, 0, 0, 1, 1, side == 1, 1u, &density);
        const float due = side == k ? 0.5f * fabsf(out.z) / float(M_PI) : 0.0f;
        finite = finite && isfinite(f.x) && isfinite(f.y) && isfinite(f.z) && isfinite(density);
        mix_err = fmax(mix_err, fabs(f.x - due) + fabs(f.y - due) + fabs(f.z - due) + fabs(density - due));
    }
    const bool mix_ok = finite && mix_err < 1e-5;
    printf("diffuse and translucent: finite %d, off weighted sum by %.1e%s\n", finite, mix_err,
        mix_ok ? "" : "  FAILED");
    return !(ok && mix_ok && skyTests() && restirTests());
}
