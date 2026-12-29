// Closures as Cycles keeps them: one closure is sampleBSDF bit for bit; closuresBSDF is the weighted sum of each
// closure's BSDF; sampleClosures' throughputs average to the weighted closures' albedo within three standard errors,
// for gold, silver and blue and for a rough white dielectric and white metal, mixed by weights not summing to one; and
// Lambert's directions follow closuresBSDF's density. Mixes of lobes sampleBSDF picks by its drawn half vector aren't
// histogrammed: their density is MIS's approximation, the throughput not dividing by it
#include <stdio.h>
#include <math.h>
#include <initializer_list>
#include "pathtracer.cpp"

using V = Vector<float, 3>; using F2 = Vector<float, 2>; using U2 = Vector<uint32_t, 2>;
using U4 = Vector<uint32_t, 4>; using F4 = Vector<float, 4>;
static const V ZERO(0, 0, 0), ONE(1, 1, 1);
static const Hit NO_HIT = {F2(0, 0), 0xFFFFFFFFu, 0, 0, 0};
static Material MIX[4]; static float WEIGHTS[4];
static Material mixed(uint32_t offset, uint32_t k) { return MIX[offset + k]; }
static float weight(uint32_t offset, uint32_t k) { return WEIGHTS[offset + k]; }
struct Sphere { V center; float radius; Material mat; uint32_t offset, count; };
static Sphere SPHERES[4]; static uint32_t SPHERE_COUNT = 0, MAX_BOUNCES = 2;
static bool USE_CDF = true, LOBE_WORLD = false; static int SKY_SHADOWS = 0;
static float dotv(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
// The closures' lobes summed, and their one density
static V closuresBSDF(V in_dir, V out_dir, V n, uint32_t offset, uint32_t count, float wavelength, bool refracted,
    uint32_t state, float* density) {
    FixedArray<V, 6> terms;
    FixedArray<float, 6> pdfs;
    bool rough;
    mixLobes_0(in_dir, out_dir, n, offset, count, wavelength, refracted, state, &terms, &pdfs, density, &rough);
    V f = ZERO;
    for (int i = 0; i < 6; i++) f = f + terms[i];
    return f;
}
// One closure picked by its share of the weights, its sampleBSDF's direction and throughput, the one-sample estimate
// of the weighted closures, exact for the way it samples: closure k picked with w_k / W, then its lobe and direction
// as sampleBSDF picks them. The pdf closuresBSDF's density for MIS where a mix's direction isn't a delta lobe's; a
// single closure exactly sampleBSDF's sample, its throughput times W
// => throughput = W * f_k / PDF_k, sampleBSDF's f_k / PDF_k
static SampleBSDF sampleClosures(V in_dir, V n, uint32_t offset, uint32_t count, float wavelength,
    uint32_t random_init) {
    const auto [material, facets, total, eta] = closuresPick_0(in_dir, n, offset, count, wavelength, random_init);
    if (!(total > 0)) return SampleBSDF{};
    SampleBSDF sample = sampleBSDF(in_dir, n, material, eta.x, eta.y, facets, random_init, F2(0, 0));
    sample.throughput = sample.throughput * V(total, total, total);
    if (count > 1 && sample.pdf > 0) {
        float density;
        closuresBSDF(in_dir, sample.unit_direction, n, offset, count, wavelength, sample.refracted, random_init,
            &density);
        sample.pdf = density;
    }
    return sample;
}
static V scaled(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }
// Instead of the spheres, a mix's plane z = 0 and an emitting triangle in z = -1 behind it
static bool BEHIND = false;
static const V CORNERS[3] = {V(-3, -3, -1), V(5, -3, -1), V(-3, 5, -1)};
static Hit behind(Ray ray, float max_len, Hit left) {
    Hit hit = {F2(0, 0), 0xFFFFFFFFu, 0, 0, max_len};
    for (uint32_t i = 0; i < 2; i++) {
        const float t = (-float(i) - ray.origin.z) / ray.unit_direction.z;
        const V p = ray.origin + scaled(ray.unit_direction, t);
        if (left.instance_index == i || !(t > 1e-5f && t < hit.distance)) continue;
        if (i == 1 && !(p.x >= -3 && p.y >= -3 && p.x + p.y <= 2)) continue;
        hit.instance_index = i, hit.distance = t;
    }
    return hit;
}
Hit HookScene_traverseInstanceBVH_0(Ray ray, bool, float max_len, bool surface, Hit left, bool, uint32_t = 30, float = 0) {
    if (BEHIND) return behind(ray, max_len, left);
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
Surface HookScene_surfaceAtPath_0(Hit hit, V o, uint32_t st, float, uint32_t, uint32_t, V, F2) {
    const Sphere& s = SPHERES[hit.instance_index];
    const V n = BEHIND ? V(0, 0, 1) : scaled(o - s.center, 1.0f / s.radius);
    Surface sf = {n, n, 1e-4f, s.mat, false, st, 1.0f, false, {ZERO, ZERO}, 0xFFFFFFFFu};
    sf.closure_offset = s.offset, sf.closure_count = s.count;
    return sf;
}
Surface sceneSurfaceAt(Hit h, V o, uint32_t s) {
    return HookScene_surfaceAtPath_0(h, o, s, 0, 1, 0, ZERO, F2(0, 0));
}
Surface HookScene_lightSurfaceAt_0(Hit h, V p, uint32_t s, V, uint32_t, float) {
    return sceneSurfaceAt(h, p, s);
}
uint32_t HookScene_lightSlot_0(Hit hit) { return BEHIND && hit.instance_index == 0 ? 0xFFFFFFFFu : 0; }
U4 HookScene_lightNode_0(uint32_t) { return U4(1, BEHIND, 0, 0); }
LightBounds HookScene_lightBounds_0(uint32_t) {
    if (BEHIND) return LightBounds{V(-3, -3, -1), V(5, 5, -1), V(0, 0, 1), 1, -1};
    return LightBounds{ZERO, ZERO, V(0, 0, 1), 0, 1};
}
bool HookScene_slotLeaf_0(uint32_t, uint32_t, U4) { return BEHIND; }  Light HookScene_light_0(uint32_t) { return {}; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) {
    Matrix<float, 3, 3> t(0.0f);
    for (int i = 0; i < 3; i++) if (BEHIND) t.rows[i] = CORNERS[i];
    return t;
}
V HookScene_hitPosition_0(Hit hit) {
    const Sphere& s = SPHERES[hit.instance_index];
    return s.center + scaled(V(sinf(hit.uv.x) * cosf(hit.uv.y), sinf(hit.uv.x) * sinf(hit.uv.y), cosf(hit.uv.x)),
        s.radius);
}
V HookScene_shadowTransmittanceIn_0(Ray ray, float l, V, Vector<uint32_t, 2>, uint32_t, uint32_t, uint32_t, bool sf, float, float,
    Hit left, Hit) {
    if (!(l < 4294967296.0f)) SKY_SHADOWS++;
    if (HookScene_traverseInstanceBVH_0(ray, false, l, sf, left, false).instance_index != 0xFFFFFFFFu) return ZERO;
    return ONE;
}
uint32_t HookScene_maxBounces_0() { return MAX_BOUNCES; } bool fcptWorldReadsPath() { return LOBE_WORLD; }
bool fcptFlagsEscapes() { return true; }                  V HookScene_ambient_0() { return ONE; }
// The Ray Depths the world is asked at, as bits: by sky samples, by escapes; a renderer's, 2 past the vertex left, as
// Blender's escapes read it: a camera miss 1, an escape from the first hit 2
static uint32_t DEPTHS[2];
V HookScene_env_map_sample_0(V, uint32_t depth, uint32_t lobe) {  // Reading Light Path: by lobe, falling by depth
    if (!LOBE_WORLD) return BEHIND ? ZERO : ONE;
    DEPTHS[lobe >> 3 & 1u] |= 1u << ((depth + 2u) & 31u);
    return scaled(ONE, ((lobe & ~8u) != 0u ? 0.5f : 1.0f) / float(depth + 2u));
}
U2 HookScene_environmentMapSize_0() { return U2(4, 2); }  void HookScene_scattered_0(V, V) {}
U2 HookScene_environmentCdfSize_0() { if (USE_CDF) return U2(5, 2); return U2(1, 1); }
F4 HookScene_environmentCdf_0(U2 c) {
    if (c.x == 4) return F4((c.y + 1) / 2.0f, 0.5f, 0, 0);
    return F4((c.x + 1) / 4.0f, 0.25f, 0, 0);
}
Medium HookScene_cameraMedium_0(V, float, Vector<uint32_t, 2>* f) { *f = Vector<uint32_t, 2>(0xFFFFFFFFu); return Medium{ZERO, ZERO}; }
static Material material(Vector<float, 3> albedo, float roughness, float metallic, float transmission) {
    return Material{albedo, ZERO, roughness, metallic, transmission, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
static Material diffuse(V albedo, V translucency = ZERO) {  // Lambert: IOR 1, specular level 0
    return Material{albedo, ZERO, 1, 0, 0, 1, ZERO, ONE, 0, translucency, ZERO, 0.5f, 0, 0, ZERO};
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
        const SampleBSDF m = sampleClosures(in_dir, n, 0, count, 0, unsigned(s) * 2654435769u);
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
            closuresBSDF(in_dir, l, n, 0, count, 0, c < 0, unsigned(z * P + p), &density);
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
        const SampleBSDF a = sampleClosures(in_dir, n, 0, 1, 0, s);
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
        const SampleBSDF m = sampleClosures(in_dir, n, 0, count, 0, unsigned(s) * 2654435769u);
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
static Selection walked(const Domain& dom, int i) {  // Camera sample i's path, seeded by i
    Reservoir path = {};
    path.seed = hash(3 * i + 2);
    Selection sel = {};
    sel.random_state = hash(3 * i + 3);
    walk_hook(dom, path, false, 1, &sel);
    return sel;
}
static void furnaceWalk(int n, V cam, V aim, float angle, double& mean, double& se) {
    double sum = 0, sum2 = 0;
    for (int i = 0; i < n; i++) {
        const double y = walked(cameraDomain(cam, aim, angle, i), i).color.x;
        sum += y, sum2 += y * y;
    }
    mean = sum / n, se = sqrt(fmax(sum2 / n - mean * mean, 0) / n);
}
// Glass (IOR 1.45) of weight 0.2 mixed with Transparent (IOR 1) of weight 0.8, lit at 45 degrees: each closure by its
// own IOR, not one shared: the glass reflects its share times its Fresnel at 1.45 and bends the rest by Snell at 1.45,
// the transparent share passes straight, each share within three standard errors
static bool glassTransparent() {
    MIX[0] = Material{ONE, ZERO, 0, 0, 1, 1.45f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    MIX[1] = Material{ONE, ZERO, 0, 0, 1, 1, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    WEIGHTS[0] = 0.2f, WEIGHTS[1] = 0.8f;
    const V n(0, 0, 1), in_dir = negate_0(dir(float(M_PI / 4), 0));
    const double c = sqrt(0.5), t = sqrt(1 - 0.5 / (1.45 * 1.45)), rs = (c - 1.45 * t) / (c + 1.45 * t),
        rp = (1.45 * c - t) / (1.45 * c + t), fresnel = (rs * rs + rp * rp) / 2;
    const double due[3] = {0.2 * fresnel, 0.2 * (1 - fresnel), 0.8};  // Reflected, bent, straight
    const int N = 400000;
    double seen[3] = {}, other = 0;
    for (int s = 0; s < N; s++) {
        const SampleBSDF m = sampleClosures(in_dir, n, 0, 2, 0, unsigned(s) * 2654435769u);
        const V d = m.unit_direction;
        const bool straight = fabsf(d.x - in_dir.x) + fabsf(d.y - in_dir.y) + fabsf(d.z - in_dir.z) < 1e-5f;
        const bool bent = d.z < 0 && fabs(sqrt(d.x * d.x + d.y * d.y) - sqrt(0.5) / 1.45) < 1e-5;
        const int k = d.z > 0 ? 0 : bent ? 1 : straight ? 2 : -1;
        if (k < 0) other += m.throughput.x; else seen[k] += m.throughput.x;
    }
    bool ok = other == 0;
    for (int k = 0; k < 3; k++) ok = fabs(seen[k] / N - due[k]) < 3 * sqrt(due[k] * (1 - due[k]) / N) && ok;
    printf("glass and transparent: reflected %.4f (due %.4f), bent %.4f (due %.4f), straight %.4f (due %.4f), "
        "other %.4f%s\n", seen[0] / N, due[0], seen[1] / N, due[1], seen[2] / N, due[2], other / N,
        ok ? "" : "  FAILED");
    return ok;
}

static bool skyTests() {
    bool ok = true;
    const Material lam = diffuse(ONE);
    MIX[0] = lam, MIX[1] = material(ONE, 0.3f, 1, 0), WEIGHTS[0] = 0.6f, WEIGHTS[1] = 0.4f;
    SPHERES[0] = {ZERO, 1, material(V(0.1f, 0.1f, 0.1f), 0.5f, 0, 0), 0, 2};
    SPHERE_COUNT = 1, MAX_BOUNCES = 2;
    const char* tag[2] = {"", "  FAILED"};
    for (int lp = 0; lp < 2; lp++) {
        LOBE_WORLD = lp == 1;
        USE_CDF = true, SKY_SHADOWS = 0, DEPTHS[0] = DEPTHS[1] = 0;
        double m_sky = 0, se_sky = 0, m_ref = 0, se_ref = 0;
        furnaceWalk(1 << 15, V(0, 0, 3), ZERO, 0.3f, m_sky, se_sky);
        const int shadows = SKY_SHADOWS;
        const uint32_t sky_depths = DEPTHS[0], escape_depths = DEPTHS[1];
        USE_CDF = false;
        furnaceWalk(1 << 15, V(0, 0, 3), ZERO, 0.3f, m_ref, se_ref);
        const double se = sqrt(se_sky * se_sky + se_ref * se_ref);
        const bool pass = shadows > 0 && fabs(m_sky - m_ref) < fmax(4 * se, 1e-4) && sky_depths == escape_depths;
        printf("mixed sky (worldReadsPath=%d): %.5f vs %.5f +- %.5f, shadows %d, world depths 0x%x sky, 0x%x escapes"
            "%s\n", lp, m_sky, m_ref, se, shadows, sky_depths, escape_depths, tag[!pass]);
        ok = ok && pass;
    }
    // Two spheres seen wide: a camera miss asks the world at depth 1, a sky sample from vertex 0 and 1 at 2 and 3, as
    // their escapes do, the last vertex's sky sample past them, its escape untraced; Blender's own sky samples ask one
    // shallower
    SPHERES[1] = {V(0, 0, 2.5f), 1, SPHERES[0].mat, 0, 2};
    SPHERE_COUNT = 2, LOBE_WORLD = true, USE_CDF = true, DEPTHS[0] = DEPTHS[1] = 0;
    for (int i = 0; i < 4096; i++) walked(cameraDomain(V(2.5f, 0, 0), ZERO, 0.6f, i), i);
    const bool depths = (DEPTHS[0] & 14u) == 12u && DEPTHS[1] == (2u | 12u);
    printf("world depths per vertex: 0x%x sky, 0x%x escapes%s\n", DEPTHS[0], DEPTHS[1], tag[!depths]);
    ok = ok && depths, SPHERE_COUNT = 1;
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
            SPHERES[0] = {ZERO, 1, glossy, 0, c == 0 ? 2u : 0u};
            y[c] = walked(dom, i).color.x;
        }
        sum += y[0] - y[1], sum2 += (y[0] - y[1]) * (y[0] - y[1]);
    }
    const double d = sum / n, d_se = sqrt(fmax(sum2 / n - d * d, 0) / n);
    const bool alone = fabs(d) <= 4 * d_se;
    printf("mixed sky lobes: one-closure mix minus the closure alone %.5f +- %.5f%s\n", d, d_se, tag[!alone]);
    ok = ok && alone;
    WEIGHTS[0] = 0, WEIGHTS[1] = 0, SPHERE_COUNT = 1;
    SPHERES[0] = {ZERO, 1, lam, 0, 2};
    bool zero_ok = true;
    for (int lp = 0; lp < 2; lp++) {
        LOBE_WORLD = lp == 1;
        const Selection sel = walked(cameraDomain(V(0, 0, 3), ZERO, 0.2f, 7), 7);
        zero_ok = zero_ok && isfinite(sel.color.x) && isfinite(sel.color.y) && isfinite(sel.color.z)
            && sel.color.x == 0 && sel.color.y == 0 && sel.color.z == 0;
    }
    printf("mixed sky zero weights: finite zero %d%s\n", zero_ok, tag[!zero_ok]);
    return ok && zero_ok;
}
// The kept paths of 4096 camera samples, each replayed onto itself (f within 1e-5 of the kept times the jacobian, that
// within 5e-4 of 1) and shifted to a camera moved aside; counted by kind, failing on no path of a kind need asks for
enum : uint32_t { RC_SURFACE = 1, RC_ENV = 2, END_SKY = 4, DELTA = 8, CROSS = 16 };
static const char* KINDS[5] = {"RC_SURFACE", "RC_ENV", "END_SKY", "delta", "cross"};
static bool replayed(const char* name, V cam, float angle, uint32_t need) {
    int count[5] = {};
    double f_err = 0, jac_err = 0;
    for (int i = 0; i < 4096; i++) {
        const Domain dom = cameraDomain(cam, ZERO, angle, i);
        const Reservoir kept = finalize(walked(dom, i), 1);
        if (!(kept.w > 0)) continue;
        const uint32_t end = kept.path & 31u, k = (kept.path >> 5) & 31u, rc = (kept.path >> 10) & 3u;
        const uint32_t type = (kept.path >> 12) & 7u;
        Selection dummy = {};
        const Shift sh = walk_hook(dom, kept, true, 0, &dummy);
        const Shift cs = walk_hook(cameraDomain(cam + V(0, 0.05f, 0.02f), ZERO, angle, i), kept, true, 0, &dummy);
        const bool kinds[5] = {rc == 1u, rc == 3u, rc == 1u && k == 1u && end == 1u && type == 4u,
            rc == 0u && type == 3u, cs.jac > 0 && isfinite(cs.f.x) && isfinite(cs.jac)};
        for (int b = 0; b < 5; b++) count[b] += kinds[b];
        f_err = fmax(f_err, fabs(sh.f.x / sh.jac - kept.f.x) + fabs(sh.f.y / sh.jac - kept.f.y)
            + fabs(sh.f.z / sh.jac - kept.f.z));
        jac_err = fmax(jac_err, fabs(sh.jac - 1.0f));
    }
    bool ok = f_err < 1e-5 && jac_err < 5e-4;
    printf("%s (worldReadsPath=%d):", name, LOBE_WORLD);
    for (int b = 0; b < 5; b++) if (need >> b & 1) printf(" %s %d,", KINDS[b], count[b]), ok = ok && count[b] > 0;
    printf(" f err %.1e, jac err %.1e%s\n", f_err, jac_err, ok ? "" : "  FAILED");
    return ok;
}
static bool restirTests() {
    bool ok = true;
    const Material lam = diffuse(ONE);
    // Two mixed spheres: RC_SURFACE and RC_ENV reconnections, END_SKY's among them, identity replay, and cross-domain
    // shift, by either world
    MIX[0] = diffuse(V(0.8f, 0.3f, 0.2f));
    MIX[1] = material(V(0.2f, 0.5f, 0.9f), 0.3f, 1, 0), WEIGHTS[0] = 0.6f, WEIGHTS[1] = 0.4f;
    SPHERES[0] = {ZERO, 1, material(V(0.5f, 0.5f, 0.5f), 0.5f, 0, 0), 0, 2};
    SPHERES[1] = {V(0, 0, 2.5f), 1, material(V(0.5f, 0.5f, 0.5f), 0.5f, 0, 0), 0, 2};
    SPHERE_COUNT = 2, MAX_BOUNCES = 3, USE_CDF = true;
    for (int lp = 0; lp < 2; lp++) {
        LOBE_WORLD = lp == 1;
        ok = replayed("mixed ReSTIR", V(2.5f, 0, 0), 0.35f, RC_SURFACE | RC_ENV | END_SKY | CROSS) && ok;
    }
    // Mirror (roughness=0) + diffuse (roughness=1) with averaged material roughness=0.5
    MIX[0] = material(ONE, 0.0f, 1, 0), MIX[1] = lam, WEIGHTS[0] = 0.5f, WEIGHTS[1] = 0.5f;
    SPHERES[0] = {ZERO, 1, material(ONE, 0.5f, 0.5f, 0), 0, 2};
    SPHERE_COUNT = 1, MAX_BOUNCES = 2, USE_CDF = true, LOBE_WORLD = false;
    ok = replayed("mixed mirror+diffuse", V(0, 0, 3), 0.3f, DELTA | RC_ENV) && ok;
    // Translucent + diffuse with opaque averaged surface.material: per-closure isTranslucent replay
    MIX[0] = lam;
    MIX[1] = diffuse(ZERO, ONE);
    WEIGHTS[0] = 0.5f, WEIGHTS[1] = 0.5f;
    SPHERES[0] = {ZERO, 1, lam, 0, 2};
    SPHERE_COUNT = 1, MAX_BOUNCES = 2, USE_CDF = true;
    return replayed("mixed translucent+diffuse", V(0, 0, 3), 0.3f, RC_ENV) && ok;
}

// Lit from behind through the translucent closure of a mix whose averaged material, unlike it, is opaque: the light
// sampled and the light met weigh by one density, E = 0.5 / pi * integral of cos cos' / d^2 over the triangle
static bool litBehind() {
    MIX[0] = diffuse(ONE), MIX[1] = diffuse(ZERO, ONE), WEIGHTS[0] = WEIGHTS[1] = 0.5f;
    Material glow = diffuse(ZERO);
    glow.emissive = ONE;
    SPHERES[0] = {ZERO, 1, diffuse(ONE), 0, 2}, SPHERES[1] = {ZERO, 1, glow, 0, 0};
    BEHIND = true, USE_CDF = false, MAX_BOUNCES = 3;
    double exact = 0, sum = 0, square = 0;
    for (int i = 0; i < 1000; i++) for (int j = 0; j < 1000; j++) {
        const double x = -3 + 8 * (i + 0.5) / 1000, y = -3 + 8 * (j + 0.5) / 1000, d2 = x * x + y * y + 1;
        if (x + y < 2) exact += 0.5 / M_PI * 64e-6 / (d2 * d2);
    }
    const int N = 100000;
    for (int i = 0; i < N; i++) {
        Domain dom = {}; dom.x0 = V(0, 0, 2), dom.x1 = ZERO, dom.hit.distance = 2;
        Reservoir path = {}; path.seed = hash(i * 7919u + 13u);
        Selection sel = {}; sel.sums = true;
        walk_hook(dom, path, false, 1, &sel);
        const double c = sel.color.x + sel.glow.x; sum += c, square += c * c;
    }
    BEHIND = false;
    const double mean = sum / N, error = sqrt((square / N - mean * mean) / N);
    const bool ok = fabs(mean - exact) < 4 * error && error < 0.01 * exact;
    printf("mix of an opaque average lit from behind: %.4f +- %.4f, exact %.4f%s\n", mean, error, exact,
        ok ? "" : "  FAILED");
    return ok;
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
    // Glass that parts light under a coat or a sheen, half matte: at a wavelength as glass of the index it has there
    double parted = 0;
    for (const bool coated : {true, false}) for (unsigned s = 0; s < 4096; s++) {
        Material glass = material(Vector<float, 3>(0.9f, 0.7f, 0.5f), 0.2f, 0, 0.5f);
        glass.ior = 1.5f, glass.dispersion = 0.5f;
        if (coated) glass.coat = 0.5f, glass.coat_roughness = 0.3f, glass.coat_ior = 1.5f, glass.coat_tint = ONE;
        else glass.sheen = V(0.4f, 0.4f, 0.4f);
        const V in_dir = negate_0(dir(1.4f * (s % 64) / 64, 0.1f * s)), out = dir(1.5f * (s / 64) / 64, 2.3f * s);
        const float wavelength = 0.4f + 0.3f * (s % 7) / 6;
        float density, own;
        MIX[0] = glass;
        const V f = closuresBSDF(in_dir, out, n, 0, 1, wavelength, false, s, &density);
        glass.ior = dispersedIor(1.5f, 0.5f, wavelength), glass.dispersion = 0, MIX[0] = glass;
        const V g = closuresBSDF(in_dir, out, n, 0, 1, 0, false, s, &own);
        parted = fmax(parted, fabs(f.y - g.y) / fmax(g.y, 1e-3f) + fabs(density - own) / fmax(own, 1e-3f));
    }
    printf("closures: glass under a layer at a wavelength off its index's by %.2e%s\n", parted,
        parted < 1e-4 ? "" : "  FAILED");
    ok = parted < 1e-4 && ok;
    MIX[0] = material(Vector<float, 3>(1, 0.78f, 0.34f), 0.3f, 1, 0), WEIGHTS[0] = 0.5f;
    double worst = 0;
    for (unsigned s = 0; s < 4096; s++) {
        const Vector<float, 3> in_dir = negate_0(dir(1.4f * (s % 64) / 64, 0.1f * s));
        const Vector<float, 3> out = dir(1.5f * (s / 64) / 64, 2.3f * s);
        float density;
        const Vector<float, 3> f = closuresBSDF(in_dir, out, n, 0, 3, 0, false, s, &density);
        Vector<float, 3> sum = ZERO;
        for (unsigned k = 0; k < 3; k++) {
            FixedArray<Vector<float, 3>, 6> t;
            FixedArray<float, 6> p;
            // Each closure by the microfacets sampleBSDF draws for it
            BSDF(in_dir, out, n, MIX[k], 1, 1.5f, false, drawFacets(in_dir, n, MIX[k], s), s, &t, &p);
            for (unsigned i = 0; i < 6; i++) sum = sum + t[i] * Vector<float, 3>(WEIGHTS[k] * p[i]);
        }
        worst = fmax(worst, fabs(f.x - sum.x) + fabs(f.y - sum.y) + fabs(f.z - sum.z));
    }
    printf("closures: three's BSDF off the weighted sum by %.1e%s\n", worst, worst < 1e-5 ? "" : "  FAILED");
    ok = worst < 1e-5 && ok;
    ok = albedo("gold, silver, blue", 3) && ok;
    MIX[0] = material(ONE, 0.6f, 0, 0), MIX[1] = material(ONE, 0.2f, 1, 0), WEIGHTS[0] = 0.6f, WEIGHTS[1] = 0.3f;
    ok = albedo("rough dielectric and metal", 2) && ok;
    // Half diffuse, half rough metal (white r=0.7, r=1 and brass r=0.7): mixed albedo, energy and reciprocity
    for (int k = 0; k < 3; k++) {
        const V col = k == 2 ? V(0.9f, 0.6f, 0.3f) : ONE;
        const float r = k == 1 ? 1.0f : 0.7f;
        MIX[0] = Material{ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 0, ZERO, ZERO, 0.5f, 0, 0, ZERO};
        MIX[1] = material(col, r, 1, 0), WEIGHTS[0] = WEIGHTS[1] = 0.5f;
        const char* label = k == 2 ? "half diffuse, half brass r 0.7" : r == 1 ? "half diffuse, half metal r 1"
            : "half diffuse, half metal r 0.7";
        ok = albedo(label, 2) && ok;
        double worst_rec = 0, low = 9, high = 0, over_err = 0;
        for (int i = 0; i < 64; i++) {
            const float c1 = 0.05f + 0.9f * (i % 8) / 7, c2 = 0.05f + 0.9f * (i / 8) / 7;
            const V v(sqrtf(1 - c1 * c1), 0, c1), l(sqrtf(1 - c2 * c2) * 0.6f, sqrtf(1 - c2 * c2) * 0.8f, c2);
            float d1, d2;
            const V f1 = closuresBSDF(V(-v.x, -v.y, -v.z), l, n, 0, 2, 0, false, hash(i), &d1);
            const V f2 = closuresBSDF(V(-l.x, -l.y, -l.z), v, n, 0, 2, 0, false, hash(i), &d2);
            worst_rec = fmax(worst_rec, fabs(f1.x / c2 - f2.x / c1) + fabs(f1.y / c2 - f2.y / c1)
                + fabs(f1.z / c2 - f2.z / c1));
        }
        if (k < 2) for (const float mu : {1.0f, 0.5f, 0.05f, 0.005f}) {
            const V d(sqrtf(1 - mu * mu), 0, mu);
            const double a = r * r;
            double seen = 0, seen2 = 0;
            for (int l = 0; l < 16; l++) {
                double pass = 0;
                for (int kind = 0; kind < 2; kind++) for (int i = 0; i < 1024; i++) {
                    const float u = (i + 0.5f) / 1024, phi = 6.2831853f * fmod((l * 1024 + i) * 0.6180339887498949 + 0.1 * l, 1);
                    V x(sqrtf(1 - u * u * u * u) * cosf(phi), sqrtf(1 - u * u * u * u) * sinf(phi), u * u);
                    if (kind) {
                        const float t = sqrtf(u / fmaxf(1 - u, 1e-12f));
                        V h = normalize_0(V(a * t * cosf(phi), a * t * sinf(phi), 1));
                        if (dotv(d, h) < 0) h = -h;
                        x = normalize_0(h * V(2 * dotv(d, h)) - d);
                    }
                    if (x.z <= 0) continue;
                    const V sum = d + x, h = normalize_0(sum);
                    const double hx = h.x / a, hy = h.y / a, hk = hx * hx + hy * hy + double(h.z) * h.z;
                    const double D = 2 * fabs(h.z) / (6.283185307179586 * a * a * hk * hk);
                    const double q = (1 / (12.566370614359172 * sqrt(fabs(x.z))) + (dotv(sum, d) > 0 ? D / (4 * dotv(d, h)) : 0)) * 1024;
                    float density;
                    pass += closuresBSDF(V(-d.x, -d.y, -d.z), x, n, 0, 2, 0, false, hash(l * 2048 + kind * 1024 + i), &density).x / q;
                }
                seen += pass / 16, seen2 += pass * pass / 16;
            }
            const double se = sqrt(fmax(seen2 - seen * seen, 0) / 16);
            over_err = fmax(over_err, seen - (1 + 1.0 / (1 << 22)) - 5 * se);
            low = fmin(low, seen + 5 * se), high = fmax(high, seen);
        }
        const bool mix_ok = worst_rec < 1e-4 && (k == 2 || (low >= 1 - 0.5 * 0.0043 && over_err <= 0));
        if (k == 2) printf("%s: reciprocity %.2e%s\n", label, worst_rec, mix_ok ? "" : "  FAILED");
        else printf("%s: reciprocity %.2e, white high %.5f%s\n", label, worst_rec, high, mix_ok ? "" : "  FAILED");
        ok = mix_ok && ok;
    }
    // Rough glass mixed with itself takes as much of a light sample no sampled ray competes with as rough glass alone
    MIX[0] = MIX[1] = Material{ONE, ZERO, 0.8f, 0, 1, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO}, WEIGHTS[0] = 0.6f, WEIGHTS[1] = 0.4f;
    double off = 0, onward = 0, whole = 0;
    for (unsigned s = 0; s < 4096; s++) {
        const Vector<float, 3> in_dir = scaled(dir(1.4f * (s % 64) / 64, 0.1f * s), s & 1 ? 1 : -1);
        Surface face = {n, n, 1e-4f, MIX[0], in_dir.z > 0, hash(s), 1.0f, false, {ZERO, ZERO}, 0xFFFFFFFFu};
        face.closure_offset = 0, face.closure_count = 2;
        TreeSample lamp = {dir(3.1f * (s / 64) / 64, 2.3f * s), ONE};
        const F2 eta = in_dir.z > 0 ? F2(1.5f, 1) : F2(1, 1.5f);
        Facets facets = drawFacets(in_dir, n, MIX[0], face.random_state);
        const float mix = lightSeen(in_dir, &lamp, &face, 0, eta, true, &facets, 6).x;
        face.closure_count = 1;
        const float one = lightSeen(in_dir, &lamp, &face, 0, eta, true, &facets, 6).x;
        off = fmax(off, fabs(mix - one) / fmax(one, 1)), whole += one;
        float density;
        onward += one - closuresBSDF(in_dir, lamp.dir, n, 0, 2, 0, (in_dir.z > 0) == (lamp.dir.z > 0), face.random_state, &density).x;
    }
    const bool alike = off < 1e-5 && onward > 0.1 * whole;
    printf("rough glass mixed with itself under a lamp without size: off rough glass by %.1e, %.3f of it further bounces%s\n", off,
        onward / whole, alike ? "" : "  FAILED");
    ok = alike && ok;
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
        const Vector<float, 3> f = closuresBSDF(down, out, n, 0, 2, 0, side == 1, 1u, &density);
        const float due = side == k ? 0.5f * fabsf(out.z) / float(M_PI) : 0.0f;
        finite = finite && isfinite(f.x) && isfinite(f.y) && isfinite(f.z) && isfinite(density);
        mix_err = fmax(mix_err, fabs(f.x - due) + fabs(f.y - due) + fabs(f.z - due) + fabs(density - due));
    }
    const bool mix_ok = finite && mix_err < 1e-5;
    printf("diffuse and translucent: finite %d, off weighted sum by %.1e%s\n", finite, mix_err,
        mix_ok ? "" : "  FAILED");
    // A Principled of base b, roughness 0.5 and Specular IOR Level s half mixed with Transparent, from its front and
    // from behind: it returns the same within four standard errors, sampled and by closuresBSDF
    bool sides_ok = true;
    for (const float b : {0.0f, 0.8f}) for (const float level : {0.0f, 1.0f}) for (const float mu : {0.9f, 0.3f}) {
        MIX[0] = Material{V(b, b, b), ZERO, 0.5f, 0, 0, 1.5f, ZERO, ONE, level, ZERO, ZERO, 0.5f, 0, 0, ZERO};
        MIX[1] = Material{ONE, ZERO, 0, 0, 1, 1, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
        const float across = sqrtf(1 - mu * mu);
        double sum[2] = {}, sum2 = 0, f_sum[2] = {}, f2 = 0;
        const int N = 1 << 16;
        for (int side = 0; side < 2; side++) for (int s = 0; s < N; s++) {
            const float z = side ? -1.0f : 1.0f;
            const V in_dir(across, 0, -mu * z), out = dir(1.5f * (s % 256) / 256, 0.7f * s);
            const SampleBSDF r = sampleClosures(in_dir, n, 0, 2, 0, hash(s));
            float density;
            const double a = r.lobe == 1u ? 0 : r.throughput.x,
                f = closuresBSDF(in_dir, V(out.x, out.y, out.z * z), n, 0, 2, 0, false, hash(s), &density).x;
            sum[side] += a / N, sum2 += a * a / N, f_sum[side] += f / N, f2 += f * f / N;
        }
        const bool same = fabs(sum[0] - sum[1]) <= 4 * sqrt(sum2 / N) && fabs(f_sum[0] - f_sum[1]) <= 4 * sqrt(f2 / N)
            && (sum[0] + sum[1] > 0) == (b + level > 0);
        sides_ok = sides_ok && same;
        printf("half Transparent, half Principled of base %g, specular %g, at cosine %g: %.4f in front, %.4f behind%s\n",
            b, level, mu, sum[0], sum[1], same ? "" : "  FAILED");
    }
    // Every row run, whichever fails
    return !(ok & mix_ok & sides_ok & glassTransparent() & skyTests() & restirTests() & litBehind());
}
