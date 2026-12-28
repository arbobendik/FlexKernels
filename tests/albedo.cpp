#include <stdio.h>
#include <math.h>
#include <initializer_list>
#include "pathtracer.cpp"
#include "terms.h"

using V = Vector<float, 3>;
const V BLACK(0, 0, 0), WHITE(1, 1, 1), UP(0, 0, 1);
const float LIGHTS[] = {1, 0.5f, 0.2f, 0.05f}, WIDTHS[] = {0.1f, 0.3f, 0.6f, 1};
const double TAU = 6.283185307179586;
const int DRAWS = 1 << 18, LATTICES = 32, POINTS = 1024;
// Standard errors a row may lie off what is due: by chance once in 1.7 million means of draws, 50,000 of lattices
const double LIMIT = 5;
const double SHADOW_REST = 0.01;  // Between a rough coat's fit and its facets drawn
const double ROUNDING = 1e-5;  // Of single precision, in a sum near 1
// A round metal's loss toward a light is a fit, which leaves white short of 1 or over it by no more than these
const double METAL_REST = 0.0065, METAL_OVER = 0.0045;
const double METAL_WHOLE_REST = 0.0025;  // Toward a view it is the drawn facet's own, all but the wide lobe's mean
// How far a white metal under a coat or a sheen, or under a velvet, may lie off 1 of one light, by metalUnder's fits
const double UNDER_REST = 0.051, VELVET_REST = 0.056;
const double SKY_REST = 0.011, BRUSHED_SKY_REST = 0.017;  // And of an even sky, as a mean over views
// What the fits of a layer's return and of its mean leave: everywhere, and wider only at a light of cosine 0.05
const double FIT_REST = 0.01;
const double GLOSS_REST = 0.0012;  // A white plastic toward a view lies below 1 by the fit of its gloss's mean, most at roughness 0.2
const double MEAN_REST = 0.0004;  // By which the four points' mean of what a sheen or a velvet passes may lie above its integral
const double STEEP = 3e-5;  // 2e-7 of a cosine between l and its half vector's reflection, by a velvet's slope of 109 a cosine
const double SHARP_REST = 0.012;  // Two returns of roughness 0.1, each a spike along the face, fall on one light
const double FAINT_REST = 0.036;  // An index of 1.05 returns 0.0006 head on and nearly all along the face
const double ACROSS_REST = 0.019;  // Across a brushed gloss a round one's fit stands for the stretched

static double along(V a, V b) { return double(a.x) * b.x + double(a.y) * b.y + double(a.z) * b.z; }
static V unit(V a) { return a * V(float(1 / sqrt(along(a, a)))); }
static const char* verdict(bool bad) { return bad ? "  FAILED" : ""; }
struct Mean {
    double sum = 0, squares = 0, n = 0;
    void add(double x) { sum += x, squares += x * x, n++; }
    double value() const { return sum / n; }
    double error() const { return sqrt(fmax(squares / n - value() * value(), 0) / (n - 1)); }
};
// What becomes of the light of one direction d, 1 on the face z = 0, by a BSDF f(view, light) that keeps
// radiance / index^2 along a ray:
// drawn = E[throughput] of sampleBSDF met from d
// seen = integral f(d, x) |x.z| dx by BSDF(), what a view along d sees of a sky of 1
// lit = integral f(x, d) |x.z| (index_x / index_d)^2 dx, what all views x see of the light
// drawn = seen as both are one BSDF, lit = seen by reciprocity, and by energy each is at most 1, 1 if nothing absorbs
struct Light { Mean drawn, seen, lit; };
static Light lightFrom(V d, const Material& m, float width_x, float width_y, bool behind, float index, float other) {
    Light light;
    for (int i = 0; i < DRAWS; i++)
        light.drawn.add(sampleBSDF(-d, UP, m, index, other, hash(i), Vector<float, 2>(0, 0)).throughput.x);
    // By lattices of x turned by chance, a kind each: z = u^2 above and behind, d mirrored and bent by half vectors h of
    // density D(h) h.z, GGX's of both widths. Each x is weighed by the density of all kinds together
    const bool bends = m.transmission > 0 && index != other;
    const auto facets = [&](V h) {
        const double x = h.x / width_x, y = h.y / width_y, k = x * x + y * y + double(h.z) * h.z;
        return 2 * fabs(h.z) / (TAU * width_x * width_y * k * k);
    };
    const auto density = [&](V x) {
        double q = x.z > 0 || behind ? 1 / (2 * TAU * sqrt(fabs(x.z))) : 0;
        const V sum = d + x, h = unit(sum);
        if (along(sum, d) > 0) q += facets(h) / (4 * along(d, h));
        const V t = unit((d * V(index) + x * V(other)) * V(index > other ? 1.0f : -1.0f));
        const double in = along(d, t), out = along(x, t), k = index * in + other * out;
        if (bends && in > 0 && out < 0) q += facets(t) * other * other * -out / (k * k);
        return q;
    };
    for (int l = 0; l < LATTICES; l++) {
        const Random u0 = pcg(hash(l)), v0 = pcg(u0.state);
        double seen = 0, lit = 0;
        for (int kind = 0; kind < 4; kind++) for (int i = 0; i < POINTS; i++) {
            if ((kind == 1 && !behind) || (kind == 3 && !bends)) continue;
            const float u = (i + u0.value) / POINTS, phi = TAU * fmod(i * 0.6180339887498949 + v0.value, 1);
            V x(sqrtf(1 - u * u * u * u) * cosf(phi), sqrtf(1 - u * u * u * u) * sinf(phi), kind == 0 ? u * u : -u * u);
            if (kind > 1) {
                const float t = sqrtf(u / (1 - u)), e = index / other;
                V h = unit(V(width_x * t * cosf(phi), width_y * t * sinf(phi), 1));
                if (along(d, h) < 0) h = -h;
                const float in = along(d, h), out = 1 - (1 - in * in) * e * e;
                if (kind == 3 && out < 0) continue;  // Totally reflected
                x = unit(kind == 2 ? h * V(2 * in) - d : h * V(e * in - sqrtf(out)) - d * V(e));
            }
            if (x.z == 0 || (x.z < 0 && !behind)) continue;
            const double q = density(x) * POINTS;
            const float here = x.z > 0 || !bends ? index : other, there = x.z > 0 || !bends ? other : index;
            const unsigned seed = hash(4 * (l * POINTS + i) + kind);
            // Toward l with v seen, and what the facets of glass or brushed metal bounce on there
            const auto toward = [&](V v, V l, float a, float b) {
                const double once = faceBSDF(-v, l, UP, UP, m, a, b, seed).x;
                return !bouncesOn(m, a, b) ? once : once + glassToward(-v, l, UP, m, a, b, x.z < 0, drawFacets(-v, UP, m, seed),
                    seed, 1, false, false).x;
            };
            seen += toward(d, x, index, other) / q;
            lit += toward(x, d, here, there) / d.z * fabs(x.z) * here * here / index / index / q;
        }
        light.seen.add(seen), light.lit.add(lit);
    }
    return light;
}
// One light's row: at most 1, or 1 where the surface absorbs nothing (white), within LIMIT of its own errors
// rest: how far all that a white surface returns may lie off 1, by the fits of what its layers return
static bool lightRow(const char* name, const Material& m, float roughness, float cosine, float azimuth, bool white,
    bool behind = false, bool inside = false, double rest = 0) {
    const float s = sqrtf(1 - cosine * cosine), aspect = sqrtf(1 - 0.9f * m.anisotropy), width = roughness * roughness;
    const Light l = lightFrom(V(s * cosf(azimuth), s * sinf(azimuth), cosine), m, width / aspect, width * aspect, behind,
        inside ? m.ior : 1, inside ? 1 : m.ior);
    bool bad = fabs(l.drawn.value() - l.seen.value()) > LIMIT * hypot(l.drawn.error() + 1.0 / DRAWS, l.seen.error()) + ROUNDING;
    for (const Mean& x : {l.drawn, l.seen, l.lit})
        bad |= !(x.value() - 1 <= LIMIT * x.error() + ROUNDING + (rest == METAL_REST ? METAL_OVER : rest)
            && (!white || 1 - x.value() <= LIMIT * x.error() + ROUNDING + rest));
    printf("%s%s, roughness %g, anisotropy %g, light at cosine %g, azimuth %.2f: drawn %.5f +- %.5f, seen %.5f +- %.5f, "
        "lit %.5f +- %.5f, %s 1%s\n", name, inside ? " from inside" : "", roughness, m.anisotropy, cosine, azimuth,
        l.drawn.value(), l.drawn.error(), l.seen.value(), l.seen.error(), l.lit.value(), l.lit.error(),
        white ? "due" : "at most", bad ? "  FAILED" : "");
    return bad;
}
// White under a sky of 1 sends 1 back into every direction: what meets it by its cosine leaves it by its cosine, by energy
// and reciprocity. 64 bins of one share each, z^2 by the azimuth from the x axis
static bool evenRow(const char* name, const Material& m) {
    double bins[64] = {}, off = 0;
    const int count = 1 << 20;
    for (int i = 0; i < count; i++) {
        const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
        const float s = sqrtf(1 - u.value), phi = TAU * v.value;
        const SampleBSDF out = sampleBSDF(-V(s * cosf(phi), s * sinf(phi), sqrtf(u.value)), UP, m, 1, m.ior, hash(3 * i + 2),
            Vector<float, 2>(0, 0));
        const V l = out.unit_direction;
        bins[int(fmin(8 * l.z * l.z, 7)) * 8 + int(fmin(32 / TAU * atan2(fabs(l.y), fabs(l.x)), 7))] += out.throughput.x * 64 / count;
    }
    for (const double b : bins) off = fmax(off, fabs(b - 1));
    const double error = sqrt(63.0 / count);
    printf("%s, roughness %g, anisotropy %g, sends back into 64 bins of a sky of 1: off 1 by %.4f at most, +- %.4f%s\n", name,
        m.roughness, m.anisotropy, off, error, off > LIMIT * error ? "  FAILED" : "");
    return off > LIMIT * error;
}
// A round white metal returns 1 toward a view at every bounce, or a deep groove, which bounces light on some 30 times, goes
// dark: each draw of a facet weighs 1, but for the wide lobe's by its mean, within 0.0025; none is lost under the face
static bool wholeRow(float roughness, float cosine) {
    const Material white = {WHITE, BLACK, roughness, 1, 0, 1.5f, BLACK, WHITE, 1};
    Mean mean;
    int lost = 0;
    for (int i = 0; i < 1 << 20; i++) {
        const float y = sampleBSDF(-V(sqrtf(1 - cosine * cosine), 0, cosine), UP, white, 1, 1.5f, hash(i), Vector<float, 2>(0, 0))
            .throughput.x;
        mean.add(y), lost += y == 0;
    }
    const bool bad = fabs(mean.value() - 1) > METAL_WHOLE_REST + LIMIT * mean.error() || lost > 0;
    printf("white metal of roughness %g returns toward a view at cosine %g: %.5f +- %.5f of 1, %d draws of nothing%s\n",
        roughness, cosine, mean.value(), mean.error(), lost, bad ? "  FAILED" : "");
    return bad;
}
// White under layers returns to a sky of 1 toward a view at each azimuth, in eight sectors from the x axis to the y axis, the
// mean over views by their cosine: at most rest off 1
static bool skyRow(const char* name, const Material& m, double rest) {
    Mean sectors[8];
    for (int i = 0; i < 1 << 20; i++) {
        const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
        const float s = sqrtf(1 - u.value), phi = TAU / 4 * v.value;
        sectors[int(fmin(8 * v.value, 7))].add(sampleBSDF(-V(s * cosf(phi), s * sinf(phi), sqrtf(u.value)), UP, m, 1, m.ior,
            hash(3 * i + 2), Vector<float, 2>(0, 0)).throughput.x);
    }
    double low = 9, high = 0;
    bool bad = false;
    for (const Mean& x : sectors) {
        low = fmin(low, x.value()), high = fmax(high, x.value());
        bad |= fabs(x.value() - 1) > rest + LIMIT * x.error();
    }
    printf("%s, roughness %g, anisotropy %g, of a sky of 1 toward eight azimuths: %.4f to %.4f, +- %.4f, 1 +- %g due%s\n", name,
        m.roughness, m.anisotropy, low, high, sectors[0].error(), rest, bad ? "  FAILED" : "");
    return bad;
}
// Glass that mirrors and bends without spread, smooth or of index 1: drawn from the light, and lit = the draws that two
// views, mirrored and bent, send back along d
static bool clearRow(const Material& m, float cosine, bool inside) {
    const float index = inside ? m.ior : 1, other = inside ? 1 : m.ior, e = index / other;
    const float s = sqrtf(1 - cosine * cosine), out = 1 - s * s * e * e;
    const V d(s, 0, cosine), views[] = {V(-s, 0, cosine), V(-s * e, 0, -sqrtf(fmaxf(out, 0)))};
    Mean drawn, lit;
    for (int i = 0; i < DRAWS; i++) {
        drawn.add(sampleBSDF(-d, UP, m, index, other, hash(i), Vector<float, 2>(0, 0)).throughput.x);
        double sum = 0;
        for (int k = 0; k < (out > 0 ? 2 : 1); k++) {
            const SampleBSDF b = sampleBSDF(-views[k], UP, m, k ? other : index, k ? index : other, hash(i), Vector<float, 2>(0, 0));
            if (along(b.unit_direction, d) > 1 - ROUNDING) sum += b.throughput.x;
        }
        lit.add(sum);
    }
    const bool bad = !(fabs(drawn.value() - 1) <= LIMIT * drawn.error() + ROUNDING && fabs(lit.value() - 1) <= LIMIT * lit.error() + ROUNDING);
    printf("clear glass of index %g, roughness %g%s, light at cosine %g: drawn %.5f +- %.5f, lit %.5f +- %.5f, due 1%s\n", m.ior,
        m.roughness, inside ? " from inside" : "", cosine, drawn.value(), drawn.error(), lit.value(), lit.error(), bad ? "  FAILED" : "");
    return bad;
}

int main() {
    const float COSINES[] = {1, 0.5f, 0.2f};
    const Vector<float, 3> ZERO(0, 0, 0), ONE(1, 1, 1);
    const Material MATERIALS[] = {{ONE, ZERO, 0.5f, 1, 0, 1.5f, ZERO, ONE, 1}, {ONE, ZERO, 0.2f, 0, 0, 1.5f, ZERO, ONE, 1},
        {ONE, ZERO, 1, 0, 0, 1.5f, ZERO, ONE, 1}, {Vector<float, 3>(0.5f, 0.5f, 0.5f), ZERO, 0.2f, 1, 1, 1.5f, ZERO, ONE, 1}};
    // White absorbs nothing: 1. Grey metal at r 0.2 by a walk from facet to facet of GGX's Smith surface, Schlick's
    // F_s(v.h) at each meeting (Heitz et al. 2016), apart from this code
    const float ALBEDOS[][3] = {{1, 1, 1}, {1, 1, 1}, {1, 1, 1}, {0.4997f, 0.5157f, 0.6493f}};
    int failed = 0;
    for (int m = 0; m < 4; m++) for (int k = 0; k < 3; k++) {
        Mean mean;
        const Vector<float, 3> in_dir(sqrtf(1 - COSINES[k] * COSINES[k]), 0, -COSINES[k]), n(0, 0, 1);
        for (unsigned i = 0; i < 1u << 18; i++)
            mean.add(sampleBSDF(in_dir, n, MATERIALS[m], 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x);
        const double off = mean.value() - ALBEDOS[m][k], noise = LIMIT * mean.error() + ROUNDING + (m % 3 ? 0 : METAL_OVER);
        const bool bad = !(-off <= noise + (m % 3 ? GLOSS_REST : METAL_REST) && off <= noise + (m < 3 ? 0 : METAL_REST));
        printf("albedo of material %d at cosine %g: %.4f +- %.4f, due %.4f%s\n", m, COSINES[k], mean.value(), mean.error(),
            ALBEDOS[m][k], bad ? "  FAILED" : "");
        failed |= bad;
    }
    {
        // Smooth metal's mirror reflectance clamp(F_s(mu) - (1 - specular_tint) * F_s(1 / 7) * 7^7 / 6^6 * mu
        // * (1 - mu)^6, 0, 1), F_s(mu) = albedo + (1 - albedo) * (1 - mu)^5: white 1 at every view, tinted copper, and
        // a dark chromatic metal of no tint, its dip below 0 at mu 0.25 clamped, none of its channels negative or NaN
        const Vector<float, 3> TINTED(0.9f, 0.5f, 0.1f), COPPER(0.95f, 0.64f, 0.54f), DARK(0.05f, 0.02f, 0);
        const Vector<float, 3> METALS[] = {ONE, COPPER, DARK}, TINTS[] = {ONE, TINTED, ZERO}, up(0, 0, 1);
        int off = 0, negative = 0;
        for (const float mu : {1.0f, 0.7f, 0.4f, 0.25f, 1.0f / 7, 0.05f}) for (int kind = 0; kind < 3; kind++) {
            const Material metal = {METALS[kind], ZERO, 0, 1, 0, 1, ZERO, TINTS[kind], 1};
            const Vector<float, 3> t = sampleBSDF(Vector<float, 3>(sqrtf(1 - mu * mu), 0, -mu), up, metal, 1, 1, 7u,
                Vector<float, 2>(0, 0)).throughput;
            const float seen[] = {t.x, t.y, t.z}, a[] = {metal.albedo.x, metal.albedo.y, metal.albedo.z},
                k[] = {metal.specular_tint.x, metal.specular_tint.y, metal.specular_tint.z};
            for (int c = 0; c < 3; c++) {
                const double edge = a[c] + (1 - a[c]) * pow(6.0 / 7, 5);
                const double g = pow(7, 7) / pow(6, 6) * mu * pow(1 - mu, 6);
                const double want = fmin(fmax(a[c] + (1 - a[c]) * pow(1 - mu, 5) - (1 - k[c]) * edge * g, 0), 1);
                off += fabs(seen[c] - want) > 1e-4;
                negative += !(seen[c] >= 0);  // NaN too
            }
        }
        failed |= off > 0 || negative > 0;
        printf("smooth metal, white, tinted and dark, at 6 views: %d channels off F82-tinted Schlick, %d negative%s\n",
            off, negative, off || negative ? "  FAILED" : "");
    }
    const Vector<float, 3> TINT(1, 0.5f, 0.25f), RED(1, 0, 0), normal(0, 0, -1), grazing(0.98f, 0, -0.2f), n(0, 0, 1);
    const Material SPECULAR[] = {{ZERO, ZERO, 0.001f, 0, 0, 1.5f, ZERO, ONE, 2}, {ZERO, ZERO, 0.001f, 0, 0, 1.5f, ZERO, ONE, 0},
        {ZERO, ZERO, 0.001f, 0, 0, 1.5f, ZERO, RED, 1}, {ONE, ZERO, 0.2f, 0, 0, 1.5f, ZERO, TINT, 2},
        {ZERO, ZERO, 0.001f, 0, 0, 10, ZERO, ONE, 2}, {ONE, ZERO, 0.001f, 0, 1, 1.5f, ZERO, ONE, 0}};
    const float REFLECTED[][3] = {{0.08f, 0.08f, 0.08f}, {0, 0, 0}, {0.04f, 0, 0}};
    for (int m = 0; m < 6; m++) {
        double sum[3] = {};
        for (unsigned i = 0; i < 1u << 18; i++) {
            const Vector<float, 3> t = sampleBSDF(m == 5 ? grazing : normal, n, SPECULAR[m], m == 5 ? 1.5f : 1,
                m == 5 ? 1 : SPECULAR[m].ior, hash(i), Vector<float, 2>(0, 0)).throughput;
            sum[0] += t.x / (1 << 18), sum[1] += t.y / (1 << 18), sum[2] += t.z / (1 << 18);
        }
        bool bad = false;
        for (int c = 0; c < 3; c++) bad |= m < 3 ? fabs(sum[c] - REFLECTED[m][c]) > 0.002f
            : sum[c] > 1.002f || (m > 3 && sum[c] < 0.99f);
        printf("specular %d: %.4f %.4f %.4f%s\n", m, sum[0], sum[1], sum[2], verdict(bad));
        failed |= bad;
    }
    // The lobes' albedos seen straight on: a white dielectric's reflection F0 = 0.04, its diffuse the 0.96 left
    const Weights seen = normalWeights(normal, n, MATERIALS[2], 1, 1.5f);
    const bool dim = fabs(seen.F.x - 0.04f) > 1e-4f || fabs(seen.diffuse_weight.x - 0.96f) > 1e-4f;
    printf("normal weights: F %.4f, diffuse %.4f%s\n", seen.F.x, seen.diffuse_weight.x, verdict(dim));
    failed |= dim;
    const Material TRANSLUCENT[] = {{ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ONE},
        {Vector<float, 3>(0.5f, 0.5f, 0.5f), ZERO, 1, 0, 0, 1, ZERO, ONE, 1, Vector<float, 3>(0.5f, 0.5f, 0.5f)}};
    for (int m = 0; m < 2; m++) for (int k = 0; k < 3; k++) {
        double sum = 0, through = 0, worst = 0;
        int astray = 0;
        const Vector<float, 3> in_dir(sqrtf(1 - COSINES[k] * COSINES[k]), 0, -COSINES[k]);
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, TRANSLUCENT[m], 1, 1, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF c = towardLobe(in_dir, s.unit_direction, n, TRANSLUCENT[m], 1, 1, 0u, hash(i));
            const float f = faceBSDF(in_dir, s.unit_direction, n, n, TRANSLUCENT[m], 1, 1, hash(i)).x;
            const float back = s.unit_direction.z < 0;
            sum += s.throughput.x, through += back * s.throughput.x;
            astray += s.refracted != back || (m == 0 && !back);
            worst = fmax(worst, fmax(fabs(c.pdf / s.pdf - 1), fabs(f / (s.throughput.x * s.pdf) - 1)));
        }
        const bool bad = fabs(sum / (1 << 18) - 1) > 0.002f || fabs(through / (1 << 18) - (m ? 0.5f : 1)) > 0.01f || worst > 1e-5
            || astray > 0;
        printf("translucent %d at cosine %g: %.4f, through %.4f, worst density or BSDF mismatch %.2g%s\n", m, COSINES[k],
            sum / (1 << 18), through / (1 << 18), worst, verdict(bad));
        failed |= bad;
    }
    // The same sheet under a smooth coat, and a sheen over it: returns and passes at most all; the coat, met from the air on
    // both sides, passes as much from behind as from in front, 1 - F(mu)
    for (const bool sheened : {false, true}) for (const float mu : COSINES) for (const float side : {1.0f, -1.0f}) {
        Material sheet = {ONE, ZERO, 0.3f, 0, 1, 1.5f, ZERO, ONE, 1};
        sheet.dispersion = -1, sheet.coat = 1, sheet.coat_roughness = 0, sheet.coat_ior = 1.5f, sheet.coat_tint = ONE;
        if (sheened) sheet.sheen = ONE, sheet.sheen_roughness = 0.3f;
        const Vector<float, 3> in_dir(sqrtf(1 - mu * mu), 0, -mu * side);
        double sum = 0, passed = 0, squares = 0;
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, sheet, side > 0 ? 1 : 1.5f, side > 0 ? 1.5f : 1, hash(i), Vector<float, 2>(0, 0));
            sum += s.throughput.x / (1 << 18), squares += double(s.throughput.x) * s.throughput.x / (1 << 18);
            if (s.unit_direction.z * side < 0) passed += s.throughput.x / (1 << 18);
        }
        const double error = 4 * sqrt(fmax(squares - sum * sum, 0) / (1 << 18)) + 1e-3, due = 1 - fresnel(mu, 1, 1.5f);
        const bool bad = !(sum <= 1 + error) || (!sheened && (fabs(sum - 1) > error || fabs(passed - due) > 4e-3));
        printf("coated thin sheet%s, cosine %g, side %g: all %.4f of 1, passed %.4f, by Fresnel %.4f%s\n", sheened ? ", sheen over it" : "",
            mu, side, sum, passed, due, bad ? "  FAILED" : "");
        failed |= bad;
    }
    // A sheet of no thickness (dispersion below 0) of index 1.5, white, from either side: all light goes on behind it, none
    // of it bent on the mean at little roughness, sampled as evaluated, and its density's integral over what lies behind 1
    for (const float r : {0.1f, 0.5f, 1.0f}) for (const float mu : COSINES) for (const float side : {1.0f, -1.0f}) {
        Material sheet = {ONE, ZERO, r, 0, 1, 1.5f, ZERO, ONE, 1};
        sheet.dispersion = -1;
        const Vector<float, 3> in_dir(sqrtf(1 - mu * mu), 0, -mu * side);
        const float index = side > 0 ? 1 : 1.5f, other = side > 0 ? 1.5f : 1;
        double sum = 0, worst = 0, along_ray = 0, spread = 0;
        int back = 0;
        for (unsigned i = 0; i < 1u << 16; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, sheet, index, other, hash(i), Vector<float, 2>(0, 0));
            const float f = faceBSDF(in_dir, s.unit_direction, n, n, sheet, index, other, hash(i)).x;
            sum += s.throughput.x / (1 << 16);
            along_ray += (s.unit_direction.x * in_dir.x + s.unit_direction.y * in_dir.y + s.unit_direction.z * in_dir.z) / (1 << 16);
            back += !s.refracted || s.unit_direction.z * side >= 0;
            worst = fmax(worst, fabs(f / (s.throughput.x * s.pdf) - 1));
        }
        for (unsigned i = 0; r > 0.1f && i < 1u << 20; i++) {
            const Random u = pcg(hash(i)), v = pcg(u.state);
            const float z = u.value, w = sqrtf(1 - z * z), phi = v.value * float(TAU);
            spread += TAU / (1 << 20) * faceBSDF(in_dir, Vector<float, 3>(w * cosf(phi), w * sinf(phi), -z * side), n, n, sheet, index,
                other, hash(i)).x;
        }
        const bool bad = back > 0 || fabs(sum - 1) > 1e-4 || worst > 1e-3 || (r > 0.1f ? fabs(spread - 1) > 0.02 : along_ray < 0.99);
        printf("thin sheet, roughness %g, cosine %g, side %g: sends on %.5f, evaluated %.4f, along its ray %.4f, worst mismatch %.2g%s\n",
            r, mu, side, sum, spread, along_ray, worst, bad ? "  FAILED" : "");
        failed |= bad;
    }
    const Vector<float, 3> tilted(0.95f, 0, 0.3122499f), above(0.3f / 1.044f, 0, -1 / 1.044f);
    constexpr float PI = 3.14159265f;
    const auto dot = [](Vector<float, 3> a, Vector<float, 3> b) { return a.x * b.x + a.y * b.y + a.z * b.z; };
    const auto bin = [](Vector<float, 3> d) { return int(fmin(7, (d.z + 1) * 4)) * 8 + int(fmin(7, (atan2f(d.y, d.x) + PI) / (2 * PI) * 8)); };
    const auto mirror = [](Vector<float, 3> d) { return Vector<float, 3>(d.x, d.y, -d.z); };
    const auto agrees = [&](Vector<float, 3> d) { return (dot(tilted, d) * dot(tilted, above) > 0) == (d.z < 0); };
    double kept[64] = {}, moved[64] = {}, worst_bin = 0;
    for (unsigned i = 0; i < 1u << 22; i++) {
        const SampleBSDF s = sampleBSDF(above, tilted, TRANSLUCENT[1], 1, 1, hash(i), Vector<float, 2>(0, 0));
        if (agrees(s.unit_direction)) kept[bin(s.unit_direction)] += 1.0 / (1 << 22);
        else moved[bin(mirror(s.unit_direction))] += 1.0 / (1 << 22);
    }
    for (int b = 0; b < 64; b++) {
        double expect_kept = 0, expect_moved = 0;
        for (unsigned j = 0; j < 4096; j++) {
            const float z = (b / 8 + (j % 64 + 0.5f) / 64) / 4 - 1, phi = (b % 8 + (j / 64 + 0.5f) / 64) / 8 * 2 * PI - PI;
            const Vector<float, 3> d(sqrtf(1 - z * z) * cosf(phi), sqrtf(1 - z * z) * sinf(phi), z);
            const float pdf = towardLobe(above, d, tilted, TRANSLUCENT[1], 1, 1, 0u, hash(j)).pdf;
            const float mirrored = towardLobe(above, mirror(d), tilted, TRANSLUCENT[1], 1, 1, 0u, hash(j)).pdf;
            expect_kept += agrees(d) * pdf * PI / 16 / 4096, expect_moved += !agrees(mirror(d)) * mirrored * PI / 16 / 4096;
        }
        worst_bin = fmax(worst_bin, fmax(fabs(kept[b] - expect_kept), fabs(moved[b] - expect_moved)) / (0.0005 + sqrt(expect_kept / (1 << 22))));
    }
    const bool leaning = worst_bin > 1;
    printf("translucent tilted: worst bin off its density by %.2f of the tolerance%s\n", worst_bin, verdict(leaning));
    failed |= leaning;
    const float ROUGHNESSES[] = {0.05f, 0.1f, 0.3f, 0.5f, 1}, VIEWS[] = {1, 0.5f, 0.2f, 0.02f};
    for (const float r : ROUGHNESSES) for (const float mu : VIEWS) {
        const Vector<float, 3> in_dir(sqrtf(1 - mu * mu), 0, -mu), v(-in_dir.x, 0, mu);
        const Material SHEEN[] = {{ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, r},
            {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, r}};
        // By quadrature: the sheen lobe alone, E / max(E_table, 1), and over white, at most 1 where E_table >= E
        // worst: a light sample's density over its draw's, and its throughput less its draw's, whose mean is 1: along the face
        // the sheen passes next to nothing, by a slope of up to 109 a cosine, taken of l itself or of the half
        // vector's reflection, 2e-7 apart
        double albedo = 0, white = 0, alone = 0, over = 0, worst = 0, alone2 = 0, over2 = 0;
        for (int i = 0; i < 512; i++) for (int j = 0; j < 1024; j++) {
            const float t = (i + 0.5f) / 512 * PI / 2, phi = (j + 0.5f) / 1024 * 2 * PI;
            const Vector<float, 3> l(sinf(t) * cosf(phi), sinf(t) * sinf(phi), cosf(t));
            albedo += faceBSDF(in_dir, l, n, n, SHEEN[0], 1, 1, 0).x * sinf(t) * (PI / 2 / 512) * (2 * PI / 1024);
            white += faceBSDF(in_dir, l, n, n, SHEEN[1], 1, 1, 0).x * sinf(t) * (PI / 2 / 512) * (2 * PI / 1024);
        }
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, SHEEN[0], 1, 1, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF w = sampleBSDF(in_dir, n, SHEEN[1], 1, 1, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF c = towardLobe(in_dir, w.unit_direction, n, SHEEN[1], 1, 1, w.lobe, hash(i));
            alone += s.throughput.x / (1 << 18), over += w.throughput.x / (1 << 18);
            alone2 += s.throughput.x * s.throughput.x / (1 << 18), over2 += w.throughput.x * w.throughput.x / (1 << 18);
            if (w.pdf > 0)
                worst = fmax(worst, fmax(fabs(c.pdf / w.pdf - 1), fabs(c.throughput.x - w.throughput.x)));
        }
        // 4 standard errors of the sampled means
        const double se = 4 * sqrt(fmax(alone2 - alone * alone, 0) / (1 << 18)) + 0.002,
            over_se = 4 * sqrt(fmax(over2 - over * over, 0) / (1 << 18)) + 0.002;
        const bool bad = fabs(alone - albedo) > se || fabs(over - white) > over_se || white > 1.002 || white < 0.99
            || worst > 1e-5;
        printf("sheen %g at cosine %g: alone %.4f of %.4f, over white %.4f of %.4f, worst mismatch %.2g%s\n", r, mu,
            alone, albedo, over, white, worst, verdict(bad));
        failed |= bad;
    }
    // White velvet: alone its albedo E, over a white diffuse at most what it receives, sampled as connected and
    // evaluated, f(l, v) = f(v, l)
    const float VELVET_ROUGHNESSES[] = {0.01f, 0.03f, 0.05f, 0.1f, 0.3f, 0.6f, 0.8f, 1};
    for (const float r : VELVET_ROUGHNESSES) for (const float mu : VIEWS) {
        const Vector<float, 3> in_dir(sqrtf(1 - mu * mu), 0, -mu), v(-in_dir.x, 0, mu);
        const Material VELVET[] = {{ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, r, 0, 0, ZERO, 1},
            {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, r, 0, 0, ZERO, 1}};
        // By quadrature as for the sheen; f(l, v) = f(v, l) where neither view's table exceeds 1
        double albedo = 0, white = 0, alone = 0, over = 0, worst = 0, asymmetry = 0, alone2 = 0, over2 = 0;
        for (int i = 0; i < 512; i++) for (int j = 0; j < 1024; j++) {
            const float t = (i + 0.5f) / 512 * PI / 2, phi = (j + 0.5f) / 1024 * 2 * PI;
            const Vector<float, 3> l(sinf(t) * cosf(phi), sinf(t) * sinf(phi), cosf(t));
            const float f = faceBSDF(in_dir, l, n, n, VELVET[0], 1, 1, 0).x / cosf(t);
            const float g = faceBSDF(-l, v, n, n, VELVET[0], 1, 1, 0).x / mu;
            albedo += f * cosf(t) * sinf(t) * (PI / 2 / 512) * (2 * PI / 1024);
            white += faceBSDF(in_dir, l, n, n, VELVET[1], 1, 1, 0).x * sinf(t) * (PI / 2 / 512) * (2 * PI / 1024);
            asymmetry = fmax(asymmetry, fabs(f - g) / fmax(f, 1e-3));
        }
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, VELVET[0], 1, 1, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF w = sampleBSDF(in_dir, n, VELVET[1], 1, 1, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF c = towardLobe(in_dir, w.unit_direction, n, VELVET[1], 1, 1, w.lobe, hash(i));
            alone += s.throughput.x / (1 << 18), over += w.throughput.x / (1 << 18);
            alone2 += s.throughput.x * s.throughput.x / (1 << 18), over2 += w.throughput.x * w.throughput.x / (1 << 18);
            if (w.pdf > 0)
                worst = fmax(worst, fmax(fabs(c.pdf / w.pdf - 1), fabs(c.throughput.x - w.throughput.x)));
        }
        // 4 standard errors of the sampled means
        const double se = 4 * sqrt(fmax(alone2 - alone * alone, 0) / (1 << 18)) + 0.002,
            over_se = 4 * sqrt(fmax(over2 - over * over, 0) / (1 << 18)) + 0.002;
        const bool bad = fabs(alone - albedo) > se || fabs(over - white) > over_se || white > 1.0001 || worst > STEEP
            || asymmetry > 1e-3;
        printf("velvet %g at cosine %g: alone %.4f of %.4f, over white %.4f of %.4f, worst mismatch %.2g, asymmetry "
            "%.2g%s\n", r, mu, alone, albedo, over, white, worst, asymmetry, verdict(bad));
        failed |= bad;
    }
    // What a white under a sheen or a velvet gets, 1 - E, by the mean of it over the light: a mean below its integral would send
    // back more than arrives, at every view. All roughnesses
    for (const float velvet : {0.0f, 1.0f}) {
        double least = 1, most = -1, least_at = 0, most_at = 0;
        for (int k = 0; k <= 200; k++) {
            const float r = 0.0001f + 0.9999f * k * k / 40000;
            const Material white = {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, r, 0, 0, ZERO, velvet};
            const Vector<float, 3> n(0, 0, 1);
            double mean = 0;
            for (int i = 0; i < 4000; i++) {
                const double t = (i + 0.5) / 4000, mu = t * t;  // 2 mu dmu = 4 t^3 dt
                const Vector<float, 3> v(sqrtf(float(1 - mu * mu)), 0, float(mu));
                mean += (1 - sheenProfile(v, n, white).albedo) * 4 * t * t * t / 4000;
            }
            const double off = drawFacets(-n, n, white, 0).mean.x / mean - 1;
            if (off < least) least = off, least_at = r;
            if (off > most) most = off, most_at = r;
        }
        const bool bad = !(least > -ROUNDING && most < MEAN_REST);
        printf("white under a %s of any roughness: the mean of what it passes above its integral by %.6f at least (roughness %.3f), "
            "%.6f at most (%.3f)%s\n", velvet > 0 ? "velvet" : "sheen", least, least_at, most, most_at, verdict(bad));
        failed |= bad;
    }
    // Velvet's mean albedo over rings of view cosine and over the hemisphere, 2 * integral E(mu) * mu dmu, by midpoint
    // quadrature, against Blender's closure integrated apart, scaled as the kernels do by what it returns along the face,
    // 1.0013 at roughness 1
    const double RINGS[][4] = {{0.00011, 0.07940, 0.41787, 0.07998}, {0.03423, 0.36729, 0.69332, 0.24830},
        {0.22433, 0.60383, 0.82573, 0.45903}};
    const float RING_SIGMAS[] = {0.3f, 0.6f, 1};
    for (int k = 0; k < 3; k++) {
        double ring[3] = {}, weight[3] = {}, hemisphere = 0, off = 0;
        for (int m = 0; m < 64; m++) {
            const float mu = (m + 0.5f) / 64;
            const Vector<float, 3> v(sqrtf(1 - mu * mu), 0, mu);
            double e = 0;
            for (int i = 0; i < 256; i++) for (int j = 0; j < 512; j++) {
                const float t = (i + 0.5f) / 256 * PI / 2, phi = (j + 0.5f) / 512 * 2 * PI;
                const Vector<float, 3> l(sinf(t) * cosf(phi), sinf(t) * sinf(phi), cosf(t));
                const Material velvet = {ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, RING_SIGMAS[k], 0, 0, ZERO,
                    1};
                e += faceBSDF(-v, l, n, n, velvet, 1, 1, 0).x * sinf(t) * (PI / 2 / 256) * (2 * PI / 512);
            }
            hemisphere += 2 * e * mu / 64;
            const float LOW[] = {0.9f, 0.4f, 0.15f}, HIGH[] = {1, 0.6f, 0.3f};
            for (int q = 0; q < 3; q++) if (mu > LOW[q] && mu <= HIGH[q]) ring[q] += e * mu, weight[q] += mu;
        }
        const Material velvet = {ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, RING_SIGMAS[k], 0, 0, ZERO, 1};
        const double scale = sheenProfile(Vector<float, 3>(0, 0, 1), Vector<float, 3>(0, 0, 1), velvet).most;
        for (int q = 0; q < 3; q++) off = fmax(off, fabs(ring[q] / weight[q] - scale * RINGS[k][q]));
        off = fmax(off, fabs(hemisphere - scale * RINGS[k][3]));
        const bool bad = off > 1e-3;
        printf("velvet %g rings %.5f %.5f %.5f, hemisphere %.5f, off by %.2g%s\n", RING_SIGMAS[k], ring[0] / weight[0],
            ring[1] / weight[1], ring[2] / weight[2], hemisphere, off, verdict(bad));
        failed |= bad;
    }
    // Toon lobes, white: albedo by quadrature against these lobes' albedos integrated apart, sampled as evaluated,
    // f(l, v) = f(v, l); the diffuse lobe's every sample weighs P(theta_v)
    const float TOONS[][4] = {{1, 0.5f, 0, 0}, {1, 0.5f, 0, 30}, {1, 0.5f, 0, 60}, {1, 0.5f, 0.5f, 0},
        {1, 0.5f, 0.5f, 30}, {1, 0.5f, 0.5f, 60}, {1, 0.5f, 0.5f, 80}, {-1, 0.5f, 0, 0}, {-1, 0.5f, 0, 80},
        {-1, 0.5f, 0.5f, 0}, {-1, 0.5f, 0.5f, 80}, {-1, 0.2f, 0.2f, 0}, {-1, 0.2f, 0.2f, 80}};
    const double TOON_ALBEDOS[] = {1, 1, 0, 1, 1, 0.666667, 0.222222, 0.853553, 0.237423, 0.652480, 0.277321, 0.936140,
        0.201805};
    for (int k = 0; k < 13; k++) {
        const float w = TOONS[k][0], view = TOONS[k][3] / 57.29578f;
        const Vector<float, 3> v(sinf(view), 0, cosf(view)), up(0, 0, 1);
        const Material toon = {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO, 0,
            Vector<float, 3>(w, w * TOONS[k][1], w * TOONS[k][2])};
        double albedo = 0, asymmetry = 0, sampled = 0, squares = 0, spread = 0;
        for (int i = 0; i < 256; i++) for (int j = 0; j < 512; j++) {
            const float t = (i + 0.5f) / 256 * PI / 2, phi = (j + 0.5f) / 512 * 2 * PI;
            const Vector<float, 3> l(sinf(t) * cosf(phi), sinf(t) * sinf(phi), cosf(t));
            const float f = faceBSDF(Vector<float, 3>(-v.x, -v.y, -v.z), l, up, up, toon, 1, 1, hash(i * 512 + j)).x
                / cosf(t);
            albedo += f * cosf(t) * sinf(t) * (PI / 2 / 256) * (2 * PI / 512);
            const float back = faceBSDF(Vector<float, 3>(-l.x, -l.y, -l.z), v, up, up, toon, 1, 1,
                hash(i * 512 + j)).x / v.z;
            asymmetry = fmax(asymmetry, fabs(f - back));
        }
        for (unsigned i = 0; i < 1u << 16; i++) {
            const float weight = sampleBSDF(Vector<float, 3>(-v.x, -v.y, -v.z), up, toon, 1, 1, hash(i),
                Vector<float, 2>(0, 0)).throughput.x;
            sampled += weight / (1 << 16), squares += weight * weight / (1 << 16);
            if (w > 0) spread = fmax(spread, fabs(weight - TOON_ALBEDOS[k]));
        }
        const double error = 4 * sqrt(fmax(squares - sampled * sampled, 0) / (1 << 16)) + 1e-3;
        const bool bad = !(fabs(albedo - TOON_ALBEDOS[k]) <= 2e-3 && fabs(sampled - TOON_ALBEDOS[k]) <= error
            && asymmetry <= 1e-4 && spread <= 1e-3);
        printf("toon %s %g %g at %g deg: albedo %.6f of %.6f, sampled %.4f, diffuse weights off by %.2g, asymmetry "
            "%.2g%s\n", w > 0 ? "diffuse" : "glossy", TOONS[k][1], TOONS[k][2], TOONS[k][3], albedo, TOON_ALBEDOS[k],
            sampled, spread, asymmetry, bad ? "  FAILED" : "");
        failed |= bad;
    }
    // Toon materials, white, all toon: sampled albedo P(theta_v) (diffuse) and the glossy lobe's; half toon over a
    // white diffuse base: sampled as connected and evaluated, at most what it receives
    const float TOON_MATERIALS[][4] = {{1, 0.5f, 0.5f, 60}, {1, 0.5f, 0.5f, 80}, {-1, 0.5f, 0.5f, 0},
        {-1, 0.2f, 0.2f, 80}};
    const double TOON_MATERIAL_ALBEDOS[] = {0.666667, 0.222222, 0.652480, 0.201805};
    for (int k = 0; k < 4; k++) {
        const float w = TOON_MATERIALS[k][0], view = TOON_MATERIALS[k][3] / 57.29578f;
        const Vector<float, 3> in_dir(-sinf(view), 0, -cosf(view)), up(0, 0, 1);
        Material alone = {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO, 0,
            Vector<float, 3>(w, w * TOON_MATERIALS[k][1], w * TOON_MATERIALS[k][2])};
        Material half = alone, coloured = alone;
        coloured.albedo = Vector<float, 3>(0.8f, 0.4f, 0.1f);
        half.toon = Vector<float, 3>(alone.toon.x * 0.5f, alone.toon.y * 0.5f, alone.toon.z * 0.5f);
        double sampled = 0, squares = 0, over = 0, worst = 0, tinted[3] = {};
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, up, alone, 1, 1, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF m = sampleBSDF(in_dir, up, half, 1, 1, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF c = towardLobe(in_dir, m.unit_direction, up, half, 1, 1, m.lobe, hash(i));
            sampled += s.throughput.x / (1 << 18), squares += s.throughput.x * s.throughput.x / (1 << 18);
            const Vector<float, 3> t = sampleBSDF(in_dir, up, coloured, 1, 1, hash(i), Vector<float, 2>(0, 0)).throughput;
            tinted[0] += t.x / (1 << 18), tinted[1] += t.y / (1 << 18), tinted[2] += t.z / (1 << 18);
            over += m.throughput.x / (1 << 18);
            // Directions that carry light: the toon's glossy cone also reaches below the horizon, where f is 0
            if ((m.lobe == 0 || m.lobe == 6) && m.throughput.x > 0) {
                const double each = m.throughput.x * m.pdf;
                worst = fmax(worst, fmax(fabs(c.pdf / m.pdf - 1), fabs(c.throughput.x * c.pdf / each - 1)));
            }
        }
        const double error = 4 * sqrt(fmax(squares - sampled * sampled, 0) / (1 << 18)) + 1e-3;
        const double COLOUR[3] = {0.8, 0.4, 0.1};
        bool off = false;
        for (int c = 0; c < 3; c++) off |= fabs(tinted[c] - COLOUR[c] * TOON_MATERIAL_ALBEDOS[k]) > COLOUR[c] * error;
        const bool bad = !(fabs(sampled - TOON_MATERIAL_ALBEDOS[k]) <= error && over <= 1.002 && worst <= 1e-4 && !off);
        printf("toon material %s %g %g at %g deg: sampled %.4f of %.4f, coloured (%.4f %.4f %.4f), half over white %.4f, "
            "worst mismatch %.2g%s\n", w > 0 ? "diffuse" : "glossy", TOON_MATERIALS[k][1], TOON_MATERIALS[k][2],
            TOON_MATERIALS[k][3], sampled, TOON_MATERIAL_ALBEDOS[k], tinted[0], tinted[1], tinted[2], over, worst,
            bad ? "  FAILED" : "");
        failed |= bad;
    }
    const Vector<float, 3> TINTS[] = {Vector<float, 3>(1, 0, 0), Vector<float, 3>(0, 0, 1)};
    const float WEIGHTS[] = {0.4f, 1}, TINTED_ROUGHNESSES[] = {0.1f, 0.5f}, TINTED_VIEWS[] = {1, 0.2f, 0.02f};
    for (const float weight : WEIGHTS) for (const Vector<float, 3> tint : TINTS) for (int metal = 0; metal < 2; metal++)
    for (const float r : TINTED_ROUGHNESSES) for (const float mu : TINTED_VIEWS) {
        const Vector<float, 3> in_dir(sqrtf(1 - mu * mu), 0, -mu);
        const Material colored = {ONE, ZERO, metal ? 0.01f : 1, float(metal), 0, 1, ZERO, ONE, 1, ZERO,
            Vector<float, 3>(tint.x * weight, tint.y * weight, tint.z * weight), r};
        double sum[3] = {}, squares[3] = {};
        for (unsigned i = 0; i < 1u << 18; i++) {
            const Vector<float, 3> t = sampleBSDF(in_dir, n, colored, 1, 1, hash(i), Vector<float, 2>(0, 0)).throughput;
            const double c[3] = {t.x, t.y, t.z};
            for (int k = 0; k < 3; k++) sum[k] += c[k] / (1 << 18), squares[k] += c[k] * c[k] / (1 << 18);
        }
        bool bad = false;
        for (int k = 0; k < 3; k++) {
            const double error = 4 * sqrt(fmax(squares[k] - sum[k] * sum[k], 0) / (1 << 18));
            bad |= sum[k] > 1 + error || sum[k] < 0.99 - error;
        }
        printf("colored sheen %g %g %g over %s, r %g, cosine %g: %.4f %.4f %.4f%s\n", tint.x * weight, tint.y * weight,
            tint.z * weight, metal ? "metal" : "diffuse", r, mu, sum[0], sum[1], sum[2], bad ? " FAILED" : "");
        failed |= bad;
    }
    const float ALPHAS[][2] = {{0.5f, 0.1f}, {0.1f, 0.5f}, {0.3f, 0.3f}, {0.05f, 0.4f}};
    for (const auto &a : ALPHAS) {
        const Vector<float, 2> alphas(a[0], a[1]);
        double d = 0, visible[6] = {};
        for (int i = 0; i < 2048; i++) for (int j = 0; j < 1024; j++) {
            const float t = (i + 0.5f) / 2048 * PI / 2, phi = (j + 0.5f) / 1024 * 2 * PI;
            const Vector<float, 3> h(sinf(t) * cosf(phi), sinf(t) * sinf(phi), cosf(t));
            const double D = anisotropicD(h, alphas) * sinf(t) * (PI / 2 / 2048) * (2 * PI / 1024);
            d += D * h.z;
            for (int k = 0; k < 6; k++) {
                const float s = sqrtf(1 - COSINES[k / 2] * COSINES[k / 2]);
                const Vector<float, 3> v(k % 2 ? 0 : s, k % 2 ? s : 0, COSINES[k / 2]);
                visible[k] += anisotropicG1(v, alphas) * fmax(dot(v, h), 0) * D / v.z;
            }
        }
        bool bad = fabs(d - 1) > 1e-3;
        for (const double x : visible) bad |= fabs(x - 1) > 1e-3;
        printf("anisotropic %g %g: D %.5f, visible normals %.5f %.5f %.5f %.5f %.5f %.5f%s\n", a[0], a[1], d, visible[0],
            visible[1], visible[2], visible[3], visible[4], visible[5], verdict(bad));
        failed |= bad;
    }
    const Vector<float, 3> X(1, 0, 0);
    const float ANISOTROPIES[] = {0.8f, -0.5f, 0.8f}, ROUGHNESS = 0.5f;
    const auto stretched = [&](int m, Vector<float, 3> albedo) {
        return Material{albedo, ZERO, ROUGHNESS, float(m < 2), float(m == 2), 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, ANISOTROPIES[m], 0.1f, X};
    };
    const auto unit = [&](Vector<float, 3> a) { const float l = sqrtf(dot(a, a)); return Vector<float, 3>(a.x / l, a.y / l, a.z / l); };
    for (int m = 0; m < 3; m++) for (int k = 0; k < 6; k++) {
        // White in red, coloured in green and blue
        const Material M = stretched(m, TINT);
        const float sine = sqrtf(1 - COSINES[k / 2] * COSINES[k / 2]);
        const Vector<float, 3> in_dir(k % 2 ? 0 : sine, k % 2 ? sine : 0, -COSINES[k / 2]);
        double seen[3] = {}, drawn[3] = {}, squares[3] = {}, worst = 0;
        for (int i = 0; i < 1024; i++) for (int j = 0; j < 1024; j++) {
            const float t = (i + 0.5f) / 1024 * PI, phi = (j + 0.5f) / 1024 * 2 * PI;
            const Vector<float, 3> l(sinf(t) * cosf(phi), sinf(t) * sinf(phi), cosf(t));
            // From the height of a seed, and what the facets bounce on there
            const unsigned seed = hash(i * 1024 + j);
            const Vector<float, 3> f = faceBSDF(in_dir, l, n, n, M, 1, 1.5f, seed) + glassToward(in_dir, l, n, M, 1, 1.5f, l.z < 0,
                drawFacets(in_dir, n, M, seed), seed, 1, false, false);
            for (int c = 0; c < 3; c++) {
                const double x = f[c] * sinf(t) * (PI / 1024) * (2 * PI / 1024);
                seen[c] += x, squares[c] += x * x;
            }
        }
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, M, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF c = towardLobe(in_dir, s.unit_direction, n, M, 1, 1.5f, s.lobe, hash(i));
            const float toward = faceBSDF(in_dir, s.unit_direction, n, n, M, 1, 1.5f, hash(i)).x;
            for (int c = 0; c < 3; c++) drawn[c] += s.throughput[c] / (1 << 18), squares[c] += pow(s.throughput[c] / (1 << 18), 2);
            if (s.pdf > 0 && s.throughput.x > 0) worst = fmax(worst, fmax(fabs(c.pdf / s.pdf - 1),
                fabs(toward / (s.throughput.x * s.pdf) - 1)));
        }
        // White absorbs nothing: 1 at every view
        bool bad = !(fabs(drawn[0] - 1) <= 4 * sqrt(squares[0]) && worst <= 1e-4);
        for (int c = 0; c < 3; c++) bad |= !(fabs(seen[c] - drawn[c]) <= 4 * sqrt(squares[c]) + 1e-6);
        printf("anisotropic %s %g along %c at cosine %g: seen %.4f %.4f %.4f, drawn %.4f %.4f %.4f, +- %.4f, worst mismatch %.2g%s\n",
            m < 2 ? "metal" : "glass", ANISOTROPIES[m], k % 2 ? 'y' : 'x', COSINES[k / 2], seen[0], seen[1], seen[2], drawn[0],
            drawn[1], drawn[2], sqrt(squares[0]), worst, bad ? " FAILED" : "");
        failed |= bad;
    }
    // White metal balls in a white world of 1 by roughness and anisotropy: the 1 they receive, as they absorb nothing
    for (int k = 0; k < 12; k++) {
        const float r[] = {0.3f, 0.6f, 1}, a[] = {0, 0.5f, 0.8f, 1};
        const Material ball = {ONE, ZERO, r[k / 4], 1, 0, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, a[k % 4], 0, X};
        Mean mean;
        for (unsigned i = 0; i < 1u << 20; i++) {
            const float mu = sqrtf(((i & 1023) + 0.5f) / 1024), phi = 2 * PI * ((i >> 10) + 0.5f) / 1024, s = sqrtf(1 - mu * mu);
            mean.add(sampleBSDF(Vector<float, 3>(s * cosf(phi), s * sinf(phi), -mu), n, ball, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x);
        }
        const double off = mean.value() - 1, noise = LIMIT * mean.error() + ROUNDING + (k % 4 ? 0 : METAL_OVER);
        const bool bad = !(off <= noise && -off <= noise + (k % 4 ? 0 : METAL_REST));
        printf("white metal ball, roughness %g, anisotropy %g: %.4f +- %.4f, due 1%s\n", r[k / 4], a[k % 4], mean.value(), mean.error(),
            bad ? " FAILED" : "");
        failed |= bad;
    }
    const Vector<float, 3> oblique(0.866f * cosf(0.3f), 0.866f * sinf(0.3f), -0.5f);
    Material isotropic = stretched(2, ONE), near = isotropic;
    isotropic.anisotropy = 0, near.anisotropy = 1e-6f;
    double limit = 0;
    for (unsigned i = 0; i < 4096; i++) {
        const SampleBSDF s = sampleBSDF(oblique, n, isotropic, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
        const SampleBSDF c = towardLobe(oblique, s.unit_direction, n, near, 1, 1.5f, s.lobe, hash(i));
        const SampleBSDF e = towardLobe(oblique, s.unit_direction, n, isotropic, 1, 1.5f, s.lobe, hash(i));
        if (e.pdf > 0 && e.throughput.x > 0) limit = fmax(limit, fmax(fabs(c.pdf / e.pdf - 1), fabs(c.throughput.x / e.throughput.x - 1)));
    }
    const bool apart = limit > 1e-4;
    printf("anisotropic glass toward isotropic: worst mismatch %.2g%s\n", limit, verdict(apart));
    failed |= apart;
    near.anisotropy = 0.8f, near.tangent = n;
    const SampleBSDF along = sampleBSDF(oblique, n, near, 1, 1.5f, hash(0), Vector<float, 2>(0, 0));
    const bool broken = !isfinite(along.throughput.x * along.pdf);
    printf("anisotropic glass of a tangent along the normal: %g%s\n", along.throughput.x * along.pdf, verdict(broken));
    failed |= broken;
    for (int m = 1; m < 3; m++) {
        const Material M = stretched(m, ONE);
        double share[64] = {}, worst_bin = 0;
        for (unsigned i = 0; i < 1u << 22; i++) {
            const SampleBSDF s = sampleBSDF(oblique, n, M, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
            if (s.pdf > 0) share[bin(s.unit_direction)] += 1.0 / (1 << 22);  // Not glass's further bounces, of no density
        }
        for (int b = 0; b < 64; b++) {
            double expect = 0;
            for (unsigned j = 0; j < 4096; j++) {
                const float z = (b / 8 + (j % 64 + 0.5f) / 64) / 4 - 1, phi = (b % 8 + (j / 64 + 0.5f) / 64) / 8 * 2 * PI - PI;
                const Vector<float, 3> d(sqrtf(1 - z * z) * cosf(phi), sqrtf(1 - z * z) * sinf(phi), z);
                for (unsigned lobe = 0; lobe < 3; lobe++)
                    expect += towardLobe(oblique, d, n, M, 1, 1.5f, lobe, hash(j)).pdf * PI / 16 / 4096;
            }
            worst_bin = fmax(worst_bin, fabs(share[b] - expect) / (0.0005 + sqrt(expect / (1 << 22))));
        }
        const bool bad = worst_bin > 1;
        printf("anisotropic %s density: worst bin off by %.2f of the tolerance%s\n", m < 2 ? "metal" : "glass", worst_bin, verdict(bad));
        failed |= bad;
    }
    const Vector<float, 3> FIBERS[] = {Vector<float, 3>(0, 1, 0), Vector<float, 3>(0.6f, 0, 0.8f), unit(Vector<float, 3>(-0.3f, 0.5f, 0.2f))};
    const float SIDES[] = {1, -1}, ROWS[] = {64, 192, 128};
    float hair_miss = 0;
    for (const Vector<float, 3>& t : FIBERS) for (int k = 0; k < 3; k++) {
        const Vector<float, 3> in_dir = k < 2 ? Vector<float, 3>(t.x * SIDES[k], t.y * SIDES[k], t.z * SIDES[k]) : oblique;
        const Vector<float, 3> d = hairDirection(in_dir, t, 0, ROWS[k], 170, 0.3f, 0, 256, 512);
        const float miss = fabs(hairRow(in_dir, t, d, 0, 0.3f, 0, 256) - ROWS[k]) + fabs(hairColumn(in_dir, t, d, 512) - 170) + 0 * hairColumn(oblique, t, in_dir, 512);
        hair_miss = miss > hair_miss || miss != miss ? miss : hair_miss;
    }
    const float tilt = fabsf(asinf(hairDirection(Vector<float, 3>(-1, 0, 0), Vector<float, 3>(0, 0, 1), 0, 128, 170, 0.05f, 0.035f, 256, 512).z) + 0.0704f);
    const bool turned = hairRow(oblique, FIBERS[2], FIBERS[1], 5, 0.3f, 0.035f, 256) != hairRow(oblique, FIBERS[2], FIBERS[1], 1, 0.3f, 0.035f, 256);
    const bool astray = !(hair_miss < 0.01f) || !(tilt < 0.001f) || turned;
    printf("hair along the fiber: worst row and column miss %g, tilt off by %.2g, row of lobe 5 %s%s\n", hair_miss, tilt,
        turned ? "another than 1's" : "as 1's", verdict(astray));
    failed |= astray;
    // Coat over a base of specular_level 0 (IOR 1.5, roughness r): white returns 1 in the mean of 2^24 samples,
    // each of which carries what the coat passes in its own direction; over black its
    // albedo E_c is the quadrature of F * G1 over the coat's VNDF, and BSDF() over the hemisphere returns it
    const float COAT_R[3] = {0, 0.3f, 1};
    const double E_C[3][3] = {{0.0400, 0.0892, 0.3388}, {0.0397, 0.0867, 0.2476}, {0.0127, 0.0209, 0.0328}};
    const auto coated = [&](Vector<float, 3> albedo, float r) {
        Material m = {albedo, ZERO, 0.5f, 0, 0, 1.5f, ZERO, ONE, 0};
        m.coat = 1, m.coat_roughness = r, m.coat_ior = 1.5f, m.coat_tint = ONE;
        return m;
    };
    for (int j = 0; j < 3; j++) for (int k = 0; k < 3; k++) {
        const Vector<float, 3> in_dir(-sqrtf(1 - COSINES[k] * COSINES[k]), 0, -COSINES[k]), n(0, 0, 1);
        const Material white = coated(ONE, COAT_R[j]), black = coated(ZERO, COAT_R[j]);
        Mean all;
        for (unsigned i = 0; i < 1u << 24; i++)
            all.add(sampleBSDF(in_dir, n, white, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x);
        const double w = all.value();
        double b = 0, e = 0, e2 = 0;
        for (unsigned i = 0; i < 1u << 18; i++) {
            b += sampleBSDF(in_dir, n, black, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
            const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
            const float s = sqrtf(fmaxf(0, 1 - u.value * u.value));
            const Vector<float, 3> l(s * cosf(6.2831853f * v.value), s * sinf(6.2831853f * v.value), u.value);
            const double f = faceBSDF(in_dir, l, n, n, black, 1, 1.5f, hash(i)).x * 6.2831853;
            e += f / (1 << 18), e2 += f * f / (1 << 18);
        }
        const double se = sqrt(fmax(e2 - e * e, 0) / (1 << 18));
        const bool ok = fabs(w - 1) < 1e-4 + LIMIT * all.error() && fabs(b - E_C[j][k]) < 0.002
            && (j == 0 || fabs(e - E_C[j][k]) < fmax(4 * se, 0.002));
        failed |= !ok;
        printf("coat r %g at cosine %g: white %.6f +- %.6f, E_c %.4f of %.4f, BSDF() %.4f%s\n", COAT_R[j], COSINES[k], w,
            all.error(), b, E_C[j][k], e, ok ? "" : "  FAILED");
    }
    // Coats over a white base, a share of it translucent: 1 at every view, sampled and by BSDF() over both hemispheres
    for (const float share : {0.0f, 0.4f, 1.0f}) for (const float ior : {1.2f, 1.5f, 2.0f}) {
        Material m = coated(Vector<float, 3>(1 - share, 1 - share, 1 - share), 0.5f);
        m.translucent = Vector<float, 3>(share, share, share), m.coat_ior = ior;
        double worst = 0, off = 0;
        for (int k = 0; k < 3; k++) {
            const Vector<float, 3> in_dir(-sqrtf(1 - COSINES[k] * COSINES[k]), 0, -COSINES[k]), n(0, 0, 1);
            double w = 0, e = 0, e2 = 0;
            for (unsigned i = 0; i < 1u << 17; i++) {
                w += sampleBSDF(in_dir, n, m, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 17);
                const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
                const float z = 2 * u.value - 1, s = sqrtf(fmaxf(0, 1 - z * z));
                const Vector<float, 3> l(s * cosf(6.2831853f * v.value), s * sinf(6.2831853f * v.value), z);
                const double f = faceBSDF(in_dir, l, n, n, m, 1, 1.5f, hash(i)).x * 12.566371;
                e += f / (1 << 17), e2 += f * f / (1 << 17);
            }
            worst = fmax(worst, fabs(w - 1)), off = fmax(off, fabs(e - 1) / sqrt(fmax(e2 - e * e, 1e-12) / (1 << 17)));
        }
        const bool ok = worst < 1e-4 && off < 4;
        failed |= !ok;
        printf("coat of IOR %g over white, %g of it translucent: sampled off 1 by %.4f, BSDF() by %.1f errors%s\n", ior,
            share, worst, off, ok ? "" : "  FAILED");
    }
    // Coats over translucent bases with a gloss, a share of them metal: what each part returns in front and behind without
    // the coat, bounced between it and the coat one crossing after the other, against the sampler in front and behind and
    // BSDF() behind. A gloss's mirrored light meets the smooth coat from inside at the angle it would have outside, so it
    // loses Fresnel's share there, and a smooth metal's each time it comes, mirrored by Schlick's share at the angle within the
    // coat; a diffuse's meets it from all sides, R_i of it returned
    // Of a tint a crossing at cosine z within the coat leaves tint^(1 / (2 z)), the whole tint of light in and out
    // together straight on; a metal's light still loses the whole tint at each crossing
    struct Glossy { float albedo, translucent, roughness, metallic, coat, ior, tint; };
    for (const Glossy g : {Glossy{0, 1, 0, 0, 1, 1.5f, 1}, {0, 1, 0.5f, 0, 1, 1.5f, 1},
             {0.6f, 0.4f, 0.5f, 0, 0.5f, 2, 1}, {0.6f, 0.4f, 0, 0.5f, 1, 1.5f, 1},
             {0.2f, 0.7f, 0, 0.4f, 0.7f, 1.5f, 0.6f}, {1, 0, 0.5f, 0, 1, 1.5f, 0.5f}, {0, 0, 0, 0, 1, 1.5f, 1}}) {
        Material m = coated(Vector<float, 3>(g.albedo, g.albedo, g.albedo), 0);
        m.translucent = Vector<float, 3>(g.translucent, g.translucent, g.translucent), m.specular_level = 1;
        m.roughness = g.roughness, m.metallic = g.metallic, m.coat = g.coat, m.coat_ior = g.ior;
        m.coat_tint = Vector<float, 3>(g.tint, g.tint, g.tint);
        Material bare[2] = {m, m};
        bare[0].coat = bare[1].coat = 0, bare[0].metallic = 0, bare[1].metallic = 1;
        double leaves = 0, back = 0, worst = 0, dark = 1;  // Of even light on the coat from inside
        for (int i = 0; i < 4096; i++) {
            const double z = (i + 0.5) / 4096, r = fresnel(z, g.ior, 1), of = (2 * i + 1) / 4096.0 / 4096;
            leaves += of * (1 - r) * pow(g.tint, 0.5 / z), back += of * r * pow(g.tint, 1 / z);
        }
        const auto once = [&](double cosine) { return pow(g.tint, 0.5 / sqrt(1 - (1 - cosine * cosine) / g.ior / g.ior)); };
        for (int k = 0; k < 3; k++) {
            const Vector<float, 3> in_dir(-sqrtf(1 - COSINES[k] * COSINES[k]), 0, -COSINES[k]), n(0, 0, 1);
            double sum[2] = {}, parts[2][2] = {}, mirrored[2] = {}, bared = 0, e = 0;  // mirrored: a gloss's past the coat, and returned
            for (unsigned i = 0; i < 1u << 17; i++) {
                const SampleBSDF s = sampleBSDF(in_dir, n, m, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
                sum[s.unit_direction.z < 0] += s.throughput.x / (1 << 17);
                for (int c = 0; c < 2; c++) {
                    const SampleBSDF b = sampleBSDF(in_dir, n, bare[c], 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
                    const double z = fabsf(b.unit_direction.z), f = fresnel(z, 1, g.ior), x = b.throughput.x / (1 << 17);
                    if (c == 0 && b.lobe == 2u) mirrored[0] += x * (1 - f) * once(z), mirrored[1] += x * f * once(z) * once(z), bared += x;
                    else parts[c][b.unit_direction.z < 0] += x;
                }
                const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
                const float r = sqrtf(fmaxf(0, 1 - u.value * u.value));
                const Vector<float, 3> l(r * cosf(6.2831853f * v.value), r * sinf(6.2831853f * v.value), -u.value);
                e += faceBSDF(in_dir, l, n, n, m, 1, 1.5f, hash(i)).x * 6.2831853 / (1 << 17);
            }
            const double f_c = fresnel(COSINES[k], 1, g.ior);
            const double metal = g.albedo + (1 - g.albedo) * pow(1 - sqrt(1 - (1 - COSINES[k] * COSINES[k]) / g.ior / g.ior), 5);
            double out[2] = {f_c, 0};
            for (int c = 0; c < 2; c++) {
                const double share = c ? g.metallic : 1 - g.metallic, in = share * (1 - f_c) * (c ? g.tint : once(COSINES[k]));
                double up = in * (c ? metal : parts[0][0]), down = in * parts[c][1];
                if (c == 0) {
                    const double again = 1 / (1 - mirrored[1]);
                    out[0] += in * mirrored[0] * again, up *= again, down *= again;
                }
                const double over = c ? (1 - f_c) * g.tint : leaves, under = c ? f_c * g.tint * g.tint : back;
                for (int bounce = 0; bounce < 200; bounce++) {
                    out[0] += up * over, out[1] += down;
                    down = c ? 0 : up * under * g.translucent, up *= under * (c ? metal : g.albedo);
                }
            }
            for (int c = 0; c < 2; c++) out[c] = g.coat * out[c] + (1 - g.coat)
                * ((1 - g.metallic) * (parts[0][c] + (c ? 0 : bared)) + g.metallic * parts[1][c]);
            worst = fmax(worst, fmax(fmax(fabs(sum[0] - out[0]), fabs(sum[1] - out[1])), fabs(e - out[1])));
            dark = fmin(dark, sum[0] + sum[1]);
        }
        const bool ok = worst < 0.01;
        failed |= !ok;
        printf("coat %g of IOR %g, tint %g over a gloss of roughness %g, albedo %g, translucent %g, metallic %g: least "
            "returned %.4f, off its bounces by %.4f%s\n", g.coat, g.ior, g.tint, g.roughness, g.albedo, g.translucent,
            g.metallic, dark, worst, ok ? "" : "  FAILED");
    }
    // A coat over a part of the surface: one light and an even sky bring what the bare part and the coated one bring, each by
    // its share, over a diffuse and its gloss, clear and tinted, seen and lit flat and steep
    for (const Glossy g : {Glossy{0.8f, 0, 0.5f, 0, 0.5f, 1.5f, 1}, {0.8f, 0, 0.5f, 0, 0.8f, 1.9f, 1}, {0.8f, 0, 0.3f, 0, 0.5f, 1.5f, 0.4f}})
        for (const float level : {0.0f, 1.0f}) for (const float over : {0.0f, 0.6f}) {
            double worst = 0, sky = 0;
            for (const auto [v, l, turn] : {Vector<float, 3>(0.1f, 0.12f, 2.4f), Vector<float, 3>(0.98f, 0.1f, 2.4f), Vector<float, 3>(0.1f, 0.98f, 2.4f), Vector<float, 3>(0.7f, 0.6f, 1)}) {
                const Vector<float, 3> in_dir(-sqrtf(1 - v * v), 0, -v), n(0, 0, 1);
                const Vector<float, 3> to(sqrtf(1 - l * l) * cosf(turn), sqrtf(1 - l * l) * sinf(turn), l);
                double lamp[3] = {}, even[3] = {};
                for (int k = 0; k < 3; k++) {
                    Material m = coated(Vector<float, 3>(g.albedo, g.albedo, g.albedo), over);
                    m.roughness = g.roughness, m.specular_level = level, m.coat = k == 2 ? g.coat : k, m.coat_ior = g.ior;
                    m.coat_tint = Vector<float, 3>(g.tint, g.tint, g.tint);
                    for (unsigned i = 0; i < 1u << 16; i++) {
                        lamp[k] += faceBSDF(in_dir, to, n, n, m, 1, 1.5f, hash(i)).x / (1 << 16);
                        even[k] += sampleBSDF(in_dir, n, m, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 16);
                    }
                }
                worst = fmax(worst, fabs(lamp[2] / ((1 - g.coat) * lamp[0] + g.coat * lamp[1]) - 1));
                sky = fmax(sky, fabs(even[2] / ((1 - g.coat) * even[0] + g.coat * even[1]) - 1));
            }
            const bool ok = worst < 0.03 && sky < 0.03;
            failed |= !ok;
            printf("coat over %g of a surface, IOR %g, tint %g, roughness %g, gloss %g: off its two parts by %.4f of one light, "
                "%.4f of an even sky%s\n", g.coat, g.ior, g.tint, over, level, worst, sky, verdict(!ok));
        }
    // A coat that leans over a part of the surface, as a bump of the surface alone leaves it: seen or lit from under its own
    // horizon too the bare part and the coated one bring their shares
    for (const float tint : {1.0f, 0.4f}) for (const float level : {0.0f, 1.0f}) {
        const Vector<float, 3> n(0, 0, 1), low(-sqrtf(0.91f), 0, 0.3f), high(0.6f, 0, 0.8f), side(0, 0.8f, 0.6f);
        double worst = 0;
        for (const auto [v, l] : {std::pair{low, high}, {high, low}, {low, side}, {side, high}}) {
            double lamp[3] = {};
            for (int k = 0; k < 3; k++) {
                Material m = coated(Vector<float, 3>(0.8f, 0.8f, 0.8f), 0.1f);
                m.roughness = 0.4f, m.specular_level = level, m.coat = k == 2 ? 0.4f : k, m.coat_normal = Vector<float, 3>(sinf(0.5f), 0, cosf(0.5f));
                m.coat_tint = Vector<float, 3>(tint, tint, tint);
                for (unsigned i = 0; i < 1u << 16; i++) lamp[k] += faceBSDF(-v, l, n, n, m, 1, 1.5f, hash(i)).x / (1 << 16);
            }
            worst = fmax(worst, fabs(lamp[2] / (0.6 * lamp[0] + 0.4 * lamp[1]) - 1));
        }
        failed |= worst > 0.03;
        printf("coat over 0.4 of a surface it leans from, tint %g, gloss %g: off its two parts by %.4f of one light%s\n", tint, level,
            worst, verdict(worst > 0.03));
    }
    // A smooth coat of an index near the air's hardly bends the light: seen flat a tint takes its whole long way through it
    for (const float index : {1.0f, 1.02f, 1.05f, 1.1f}) {
        Material m = coated(Vector<float, 3>(0.8f, 0.8f, 0.8f), 0);
        m.roughness = 0.5f, m.coat_ior = index, m.coat_tint = Vector<float, 3>(0.6f, 0.6f, 0.6f);
        double worst = 0, back = 0;
        for (int i = 0; i < 4096; i++) {
            const double z = (i + 0.5) / 4096;
            back += 2 * z * fresnel(z, index, 1) * pow(0.6, 1 / z) / 4096;
        }
        const auto way = [&](double z) { return (1 - fresnel(z, 1, index)) * pow(0.6, 0.5 / sqrt(1 - (1 - z * z) / index / index)); };
        for (const float v : {0.26f, 0.5f, 1.0f}) for (const float l : {0.26f, 0.5f, 1.0f}) {
            const Vector<float, 3> in_dir(-sqrtf(1 - v * v), 0, -v), n(0, 0, 1), to(0, sqrtf(1 - l * l), l);
            worst = fmax(worst, fabs(faceBSDF(in_dir, to, n, n, m, 1, 1.5f, 1).x / l * 3.14159265 / (0.8 / index / index * way(v) * way(l) / (1 - 0.8 * back)) - 1));
        }
        failed |= worst > 0.03;
        printf("coat of tint 0.6, IOR %g, over a matte: off its due by %.4f of one light%s\n", index, worst, verdict(worst > 0.03));
    }
    // Under a tinted coat a diffuse and its gloss send as much from a light to a view as back, flat and steep
    for (const float over : {0.0f, 0.25f}) for (const float rough : {0.1f, 0.5f}) {
        Material m = coated(Vector<float, 3>(0.8f, 0.8f, 0.8f), over);
        m.roughness = rough, m.specular_level = 1, m.coat_tint = Vector<float, 3>(0.1f, 0.1f, 0.1f);
        double worst = 0;
        for (const float steep : {0.1f, 0.4f}) {
            const Vector<float, 3> a(sqrtf(1 - steep * steep), 0, steep), b(-0.02f, 0.3f, sqrtf(1 - 0.0904f)), n(0, 0, 1);
            double way[2] = {};
            for (unsigned i = 0; i < 1u << 16; i++) {
                way[0] += faceBSDF(Vector<float, 3>(-a.x, -a.y, -a.z), b, n, n, m, 1, 1.5f, hash(i)).x / b.z / (1 << 16);
                way[1] += faceBSDF(Vector<float, 3>(-b.x, -b.y, -b.z), a, n, n, m, 1, 1.5f, hash(i)).x / a.z / (1 << 16);
            }
            worst = fmax(worst, fabs(way[0] / way[1] - 1));
        }
        failed |= worst > 0.02;
        printf("coat of tint 0.1, roughness %g, over a gloss of %g: view and light changed over %.4f apart%s\n", over, rough, worst,
            verdict(worst > 0.02));
    }
    // Under a coat whose tint is black nothing but its own mirrored light is left, brushed and part metallic bases too:
    // every evaluation a number
    for (const float metallic : {0.3f, 0.7f, 1.0f}) for (const float rough : {0.2f, 0.6f}) {
        Material m = coated(Vector<float, 3>(0.8f, 0.8f, 0.8f), 0.1f);
        m.roughness = rough, m.metallic = metallic, m.anisotropy = 0.6f, m.tangent = Vector<float, 3>(1, 0, 0);
        m.specular_level = 1, m.coat_tint = ZERO;
        int lost = 0;
        for (unsigned i = 0; i < 1u << 14; i++) {
            const Random a = pcg(hash(4 * i)), b = pcg(a.state), c = pcg(b.state);
            const float z = 0.1f + 0.89f * a.value, y = 0.1f + 0.89f * b.value, r = sqrtf(fmaxf(1 - y * y, 0)), n_z = sqrtf(fmaxf(1 - z * z, 0));
            const Vector<float, 3> in_dir(-n_z, 0, -z), l(r * cosf(6.2831853f * c.value), r * sinf(6.2831853f * c.value), y), n(0, 0, 1);
            lost += !isfinite(faceBSDF(in_dir, l, n, n, m, 1, 1.5f, hash(i)).x);
        }
        failed |= lost > 0;
        printf("brushed base, metallic %g, roughness %g, under a black coat: %d of %d no number%s\n", metallic, rough, lost, 1 << 14, verdict(lost > 0));
    }
    // Rough metal under a coat of roughness 0.1: head on what light walked from facet to facet between the two sheets returns,
    // Smith's microfacets of both with Fresnel's and Schlick's shares alone; white under half a coat all of it, seen low too,
    // where a rough metal's light of more bounces than one crosses the coat with the first's
    struct Painted { float ior, roughness, albedo, mu, coat; double due, rest; };
    for (const Painted& p : {Painted{1.5f, 0.1f, 0.5f, 1, 1, 0.50995, 0.03}, {1.5f, 0.3f, 0.5f, 1, 1, 0.48645, 0.03},
             {1.5f, 0.3f, 0.8f, 1, 1, 0.77308, 0.03}, {1.3f, 0.1f, 0.5f, 1, 1, 0.50400, 0.03}, {1.8f, 0.1f, 0.5f, 1, 1, 0.52068, 0.03},
             {1.5f, 0.45f, 1, 0.2f, 0.5f, 1, SKY_REST}}) {
        Material m = coated(Vector<float, 3>(p.albedo, p.albedo, p.albedo), 0.1f);
        m.roughness = p.roughness, m.metallic = 1, m.coat_ior = p.ior, m.coat = p.coat;
        Mean all;
        for (unsigned i = 0; i < 1u << 17; i++) all.add(sampleBSDF(Vector<float, 3>(-sqrtf(1 - p.mu * p.mu), 0, -p.mu), Vector<float, 3>(0, 0, 1), m, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x);
        const bool bad = !(fabs(all.value() / p.due - 1) < p.rest + LIMIT * all.error());
        failed |= bad;
        printf("metal of %g, roughness %g, under %g of a coat of IOR %g at cosine %g: %.4f of %.4f%s\n", p.albedo, p.roughness, p.coat,
            p.ior, p.mu, all.value(), p.due, verdict(bad));
    }
    // Seen low, where coatMetal fades out: a view and a lamp across from it that change places give the same light
    for (const Vector<float, 3>& low : {Vector<float, 3>(0.02f, 0.05f, 0.4f), {0.02f, 0.05f, 0.1f}, {0.08f, 0.15f, 0.4f}}) {
        Material m = coated(Vector<float, 3>(0.5f, 0.5f, 0.5f), 0);
        m.roughness = low.z, m.metallic = 1;
        const Vector<float, 3> UP(0, 0, 1), v(sqrtf(1 - low.x * low.x), 0, low.x), l(-sqrtf(1 - low.y * low.y), 0, low.y);
        const double there = faceBSDF(-v, l, UP, UP, m, 1, 1.5f, 1).x / l.z, back = faceBSDF(-l, v, UP, UP, m, 1, 1.5f, 1).x / v.z;
        const bool bad = !(fabs(there / back - 1) < 0.02);
        failed |= bad;
        printf("metal of 0.5, roughness %g, under a smooth coat: %.4f from cosine %g to %g, %.4f back%s\n", low.z, there, low.x, low.y,
            back, verdict(bad));
    }
    // Rough glass, whose facets bounce on what they mask: white returns 1, plain glass as much of it on the side it came
    // from as a walk with heights on the same microsurface; and the light sample's evaluation, BSDF() with glassToward(),
    // sends as much to either side as the sampler, in every color, for coated, tinted, part metallic and brushed metal
    struct Glass { float roughness; bool inside; float cosine; double back; };
    for (const Glass g : {Glass{0.3f, false, 0.0871557f, 0.3691}, {0.3f, true, 0.8660254f, 0.1086},
             {0.6f, false, 0.4226183f, 0.0687}, {0.6f, true, 0.4226183f, 0.8616}, {1, false, 0.0871557f, 0.0720},
             {1, true, 0.8660254f, 0.4357}}) for (int k = 0; k < 5; k++) {
        Material m = {ONE, ZERO, g.roughness, 0, 1, 1.5f, ZERO, ONE, 1};
        m.coat_ior = 1.5f, m.coat_tint = ONE;
        if (k == 1) m.coat = 0.7f, m.coat_roughness = 0.2f, m.sheen = Vector<float, 3>(0.5f, 0.3f, 0.1f);
        if (k == 2) m.specular_tint = Vector<float, 3>(1, 0.5f, 0.1f), m.albedo = Vector<float, 3>(0.9f, 0.5f, 0.2f);
        if (k == 3) m.metallic = 0.5f, m.transmission = 0.6f;
        if (k == 4) m.metallic = 1;
        if (k >= 3) m.anisotropy = 0.6f, m.tangent = Vector<float, 3>(1, 0, 0);
        const float eta_i = g.inside ? 1.5f : 1, eta_o = g.inside ? 1 : 1.5f;
        const Vector<float, 3> n(0, 0, 1), in_dir(-sqrtf(1 - g.cosine * g.cosine), 0, g.inside ? g.cosine : -g.cosine);
        double drawn[6] = {}, sent[6] = {}, square[6] = {}, worst = 0;
        const unsigned count = 1u << 17;
        for (unsigned i = 0; i < count; i++) {
            const SampleBSDF q = sampleBSDF(in_dir, n, m, eta_i, eta_o, hash(i), Vector<float, 2>(0, 0));
            const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
            const float z = 2 * u.value - 1, s = sqrtf(fmaxf(0, 1 - z * z));
            const Vector<float, 3> l(s * cosf(6.2831853f * v.value), s * sinf(6.2831853f * v.value), z);
            const bool far = (l.z > 0) == g.inside, went = (q.unit_direction.z > 0) == g.inside;
            const Vector<float, 3> f = faceBSDF(in_dir, l, n, n, m, eta_i, eta_o, hash(i)) + glassToward(in_dir, l, n, m,
                eta_i, eta_o, far, drawFacets(in_dir, n, m, hash(i)), hash(i), 1, false, false);
            for (int c = 0; c < 3; c++) {
                const double sends = f[c] * 12.566371;
                drawn[3 * went + c] += q.throughput[c] / count;
                sent[3 * far + c] += sends / count, square[3 * far + c] += sends * sends / count;
            }
        }
        for (int c = 0; c < 6; c++) worst = fmax(worst, fabs(sent[c] - drawn[c])
            / sqrt(fmax(square[c] - sent[c] * sent[c], 1e-9) / count));
        const bool ok = worst < 5 && (k > 0 || (fabs(drawn[0] + drawn[3] - 1) < 1e-4 && fabs(drawn[0] - g.back) < 0.005));
        failed |= !ok;
        printf("rough glass %g %s at cosine %.2f, kind %d: back %.4f of %.4f, on %.4f, light samples off by %.1f errors%s\n",
            g.roughness, g.inside ? "from inside" : "from air", g.cosine, k, drawn[0], g.back, drawn[3], worst,
            ok ? "" : "  FAILED");
    }
    {
        // White under a coat whose normal leans returns an even sky whole, as under one that doesn't
        double worst = 0;
        for (const float lean : {15.0f, 40.0f, 70.0f}) for (const float rough : {0.1f, 0.3f, 0.6f}) for (const float mu : {1.0f, 0.5f, 0.2f}) {
            Material m = {WHITE, BLACK, 1, 0, 0, 1, BLACK, WHITE, 1};
            m.coat = 1, m.coat_roughness = rough, m.coat_ior = 1.5f, m.coat_tint = WHITE;
            m.coat_normal = V(sinf(lean * TAU / 360), 0, cosf(lean * TAU / 360));
            double all = 0;
            for (unsigned i = 0; i < 1u << 18; i++)
                all += sampleBSDF(V(-sqrtf(1 - mu * mu), 0, -mu), UP, m, 1, 1, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
            printf("white under a coat of roughness %g leaning by %g degrees, seen at cosine %g: %.4f of 1%s\n", rough, lean, mu,
                all, all > 1 + FIT_REST ? "  FAILED" : "");
            worst = fmax(worst, all);
        }
        failed |= worst > 1 + FIT_REST;
    }
    // White glass, matte in part, under a rough coat, an even sky from either side: from inside the matte has no light side
    for (const float clear : {0.1f, 0.5f, 1.0f}) for (const float rough : {0.3f, 0.6f, 1.0f}) for (const bool inside : {false, true}) {
        Material m = {WHITE, BLACK, 0.5f, 0, clear, 1.5f, BLACK, WHITE, 1};
        m.coat = 1, m.coat_roughness = rough, m.coat_ior = 1.5f, m.coat_tint = WHITE;
        double all = 0;
        for (unsigned i = 0; i < 1u << 17; i++)
            all += sampleBSDF(V(-0.6f, 0, inside ? 0.8f : -0.8f), UP, m, inside ? 1.5f : 1, inside ? 1 : 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 17);
        const bool bad = !(fabs(all - 1) < FIT_REST);
        failed |= bad;
        printf("white, %g of it rough glass, under a coat of roughness %g from %s: %.4f of 1%s\n", clear, rough, inside ? "inside" : "outside", all, bad ? "  FAILED" : "");
    }
    {
        // Coat normal tilted 20 degrees, the view at cosine 0.5 to it: E_c as about the shading normal; coated glass
        // seen from inside returns all
        Material tilted = coated(ZERO, 0.3f), glass = coated(ONE, 0.3f);
        tilted.coat_normal = Vector<float, 3>(0.34202f, 0, 0.93969f);
        glass.transmission = 1, glass.specular_level = 1, glass.roughness = 0;
        const Vector<float, 3> in_dir(-sinf(1.39626f), 0, -cosf(1.39626f)), up(0, 0, 1), inside(0.6f, 0, 0.8f);
        double e = 0, through = 0;
        for (unsigned i = 0; i < 1u << 18; i++) {
            e += sampleBSDF(in_dir, up, tilted, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
            through += sampleBSDF(inside, up, glass, 1.5f, 1, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
        }
        const bool ok = fabs(e - 0.0867) < 0.002 && fabs(through - 1) < 2e-3;
        failed |= !ok;
        printf("coat normal tilted 20 degrees: E_c %.4f of 0.0867; coated glass from inside %.4f of 1%s\n", e, through,
            ok ? "" : "  FAILED");
    }
    {
        // towardLobe toward each lobe's samples of a coated half-transmissive material replays their microfacets:
        // the sample's throughput and density within float rounding of the half vector, the coat's (LOBE_COAT 5)
        // density within 2e-4
        Material glass = coated(ONE, 0.3f);
        glass.transmission = 0.5f, glass.specular_level = 1, glass.roughness = 0.3f;
        const Vector<float, 3> in_dir(-0.6f, 0, -0.8f), up(0, 0, 1);
        int replayed = 0, off = 0, lobes[6] = {};
        for (unsigned i = 0; i < 1u << 16; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, up, glass, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
            if (!(s.pdf > 0)) continue;
            lobes[s.lobe]++;
            const SampleBSDF c = towardLobe(in_dir, s.unit_direction, up, glass, 1, 1.5f, s.lobe, hash(i));
            const float pdf_off = s.lobe == 5 ? 2e-4f : 1e-4f;
            replayed++, off += fabsf(c.pdf / s.pdf - 1) > pdf_off || fabsf(c.throughput.x / s.throughput.x - 1) > 1e-4f;
        }
        const bool bad = off > 0 || !(lobes[0] && lobes[1] && lobes[2] && lobes[5]);
        failed |= bad;
        printf("coated half-transmissive: %d of %d samples off their connection (lobes 0, 1, 2, 5: %d, %d, %d, %d)%s\n",
            off, replayed, lobes[0], lobes[1], lobes[2], lobes[5], verdict(bad));
    }
    {
        // A metal nearly black, its F82 tint 0, straight on: by definition its albedo of the light, however little
        Material metal = {V(1e-6f), BLACK, 0, 1, 0, 1.5f, BLACK, BLACK, 1};
        const float x = sampleBSDF(-UP, UP, metal, 1, 1.5f, 7, Vector<float, 2>(0, 0)).throughput.x;
        const bool bad = !(fabs(x / 1e-6 - 1) < 0.01);
        failed |= bad;
        printf("metal of albedo 1e-6 returns %.3g%s\n", x, bad ? "  FAILED" : "");
    }
    {
        // Seen along the face itself every draw is a number; and a clear face passes a light at 45 degrees under a smooth coat
        // of index 1.5 whose normal lies in the face, both of the light's crossings at 45 degrees to it: 1 - F = 0.94976
        int bad = 0;
        for (const float metal : {0.0f, 1.0f}) for (const float clear : {0.0f, 1.0f}) for (unsigned i = 0; i < 1000; i++) {
            const SampleBSDF s = sampleBSDF(V(-1, 0, 0), UP, {WHITE, BLACK, 0.5f, metal, clear, 1.5f, BLACK, WHITE, 1}, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
            bad += !(isfinite(s.throughput.x) && isfinite(s.pdf) && isfinite(s.unit_direction.x));
        }
        Material clear = {WHITE, BLACK, 0, 0, 1, 1, BLACK, WHITE, 1};
        clear.coat = 1, clear.coat_roughness = 0, clear.coat_ior = 1.5f, clear.coat_tint = WHITE, clear.coat_normal = V(1, 0, 0);
        const float x = occluderTransmittance(V(0.7071068f, 0, 0.7071068f), UP, clear, 1).x;
        const bool off = bad > 0 || !(fabsf(x - 0.94976f) < 1e-3f);
        failed |= off;
        printf("seen along the face: %d of 4000 draws no number; past a coat whose normal lies in it %.5f of 0.94976%s\n", bad, x, off ? "  FAILED" : "");
    }
    // What a smooth coat of index 1.5 passes of the emission under it, its tint taken once: due by Fresnel's equations.
    // One leaning 30 degrees toward the view passes as it does to that view upright, and one the view lies below, all
    // A sheen of 0.5, roughness 0.5: due by its lobe, Estevez and Kulla's D and Neubelt's V, summed over the hemisphere apart from
    // this code; over that coat by rays followed from layer to layer, errors under 0.0005, at 0 and 60 degrees alone: seen flatter the
    // two pass too little, 0.514 of 0.527 at 80 degrees, as layerAgain sends the sheen's light back at one angle
    const auto passes = [](double degrees) {
        const double c = cos(degrees * M_PI / 180), t = sqrt(1 - (1 - c * c) / 2.25), s = (c - 1.5 * t) / (c + 1.5 * t), p = (1.5 * c - t) / (1.5 * c + t);
        return 1 - (s * s + p * p) / 2;
    };
    struct Sheen { float degrees, alone, over; };
    for (const Sheen& sheen : {Sheen{0, 0.9583f, 0.9212f}, {60, 0.8664f, 0.7990f}, {80, 0.7618f, 0}, {89, 0.6549f, 0}}) {
        const float degrees = sheen.degrees;
        const double c = cos(degrees * M_PI / 180), due = passes(degrees), tinted = due * 0.5;
        const V v(float(sqrt(1 - c * c)), 0, float(c));
        Material m = {BLACK, WHITE, 0, 0, 0, 1, BLACK, WHITE, 1};
        const float bare = emissionPass(v, UP, m).x;
        m.coat = 1, m.coat_roughness = 0, m.coat_ior = 1.5f, m.coat_tint = V(1, 0.5f, 0);
        const V x = emissionPass(v, UP, m);
        m.coat_normal = V(0.5f, 0, 0.8660254f);
        const float leaning = emissionPass(v, UP, m).x;
        m.coat_normal = V(-0.8660254f, 0, 0.5f);
        const float below = emissionPass(v, UP, m).x;
        m.coat = 0.5f, m.coat_normal = BLACK;
        const float half = emissionPass(v, UP, m).x;
        m.sheen = V(0.5f, 0.5f, 0.5f), m.sheen_roughness = 0.5f, m.coat = 0;
        const float alone = emissionPass(v, UP, m).x;
        m.coat = 1, m.coat_tint = WHITE;
        const float over = emissionPass(v, UP, m).x;
        const bool bad = !(bare == 1 && fabs(x.x - due) < 1e-3 && fabs(x.y - tinted) < 1e-3 && x.z == 0
            && fabs(half - (1 + due) / 2) < 1e-3 && fabs(leaning - passes(degrees - 30)) < 1e-3
            && (degrees < 60 || below == 1) && fabs(alone - sheen.alone) < 1e-2 && (sheen.over == 0 || fabs(over - sheen.over) < 1e-2));
        failed |= bad;
        printf("emission at %g degrees past a coat: %.4f, due %.4f; tinted 0.5 %.4f, due %.4f; half a coat %.4f, due %.4f; leaning %.4f, due "
            "%.4f; a sheen %.4f, due %.4f", degrees, x.x, due, x.y, tinted, half, (1 + due) / 2, leaning, passes(degrees - 30), alone, sheen.alone);
        if (sheen.over > 0) printf("; over the coat %.4f, due %.4f", over, sheen.over);
        printf("%s\n", verdict(bad));
    }
    {
        // The smallest glossy toons draw their direction with a density that is a number
        int bad = 0;
        for (const float size : {1e-3f, 1.5e-4f, 1e-5f}) for (unsigned i = 0; i < 1000; i++) {
            Material toon = {WHITE, BLACK, 0, 0, 0, 1.5f, BLACK, WHITE, 1};
            toon.toon = V(-1, -size, 0);
            const SampleBSDF s = sampleBSDF(V(-0.7141428f, 0, -0.7f), UP, toon, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
            bad += !(isfinite(s.pdf) && isfinite(s.throughput.x) && s.pdf > 0);
        }
        failed |= bad > 0;
        printf("smallest glossy toons: %d of 3000 draws without a density%s\n", bad, bad > 0 ? "  FAILED" : "");
    }
    // Glass of a specular level that isn't 1 passes the same along one path from either side, F at the angle outside:
    // level 2, index 1.5, 36 degrees within, 61.8 outside: 1 - F = 0.856943, by Schlick's F0 and Fresnel apart from this code
    for (const bool inside : {true, false}) {
        const Material glass = {WHITE, BLACK, 0, 0, 1, 1.5f, BLACK, WHITE, 2};
        const float s = 0.5877853f * (inside ? 1 : 1.5f);
        const V d(-s, 0, sqrtf(1 - s * s) * (inside ? 1 : -1));
        double passed = 0;
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF x = sampleBSDF(d, UP, glass, inside ? 1.5f : 1, inside ? 1 : 1.5f, hash(i), Vector<float, 2>(0, 0));
            if (x.unit_direction.z * d.z > 0) passed += x.throughput.x / (1 << 18);
        }
        const bool bad = !(fabs(passed - 0.856943) < 4e-3);
        failed |= bad;
        printf("glass of specular level 2 passes from %s %.4f of 0.8569%s\n", inside ? "inside" : "outside", passed, bad ? "  FAILED" : "");
    }
    {
        // Behind the face no lobe of an opaque one has a density, nor one below 0, a coat's facets on the normal's far side none
        Material m = {WHITE, BLACK, 0.5f, 0, 0, 1.5f, BLACK, WHITE, 1};
        m.coat = 1, m.coat_roughness = 0.8f, m.coat_ior = 1.5f, m.coat_tint = WHITE;
        const V in(-0.9797959f, 0, -0.2f), behind(0.6f, 0, -0.8f);
        double least = 0, most = 0;
        for (unsigned i = 0; i < 1000; i++) {
            FixedArray<V, 6> f; FixedArray<float, 6> p;
            BSDF(in, behind, UP, m, 1, 1.5f, false, drawFacets(in, UP, m, hash(i)), hash(i), &f, &p);
            for (int k = 0; k < 6; k++) least = fmin(least, p[k]), most = fmax(most, p[k]);
        }
        const bool bad = !(least == 0 && most == 0);
        failed |= bad;
        printf("densities behind a coated face: %.3g to %.3g of 0%s\n", least, most, bad ? "  FAILED" : "");
    }
    {
        // Light straight behind the view has no half vector: 0, to which no lobe has a density, not a number that is none
        const V d(0.6f, 0, -0.8f), h = reflectedHalf(d, d), t = refractedHalf(-d, d, UP, 1, 1);
        int bad = !(::along(h, h) == 0 && ::along(t, t) == 0);
        for (const float metal : {0.0f, 1.0f}) for (const float clear : {0.0f, 1.0f}) for (const bool refracted : {false, true}) {
            Material m = {WHITE, BLACK, 0.3f, metal, clear, 1, BLACK, WHITE, 1};
            m.coat = 1, m.coat_roughness = 0.3f, m.coat_ior = 1.5f, m.coat_tint = WHITE;
            FixedArray<V, 6> f; FixedArray<float, 6> p;
            BSDF(d, d, UP, m, 1, 1, refracted, drawFacets(d, UP, m, 7), 7, &f, &p);
            for (int k = 0; k < 6; k++) bad += !(p[k] == 0);
        }
        failed |= bad > 0;
        printf("light straight behind the view: %d densities or halves off 0%s\n", bad, bad > 0 ? "  FAILED" : "");
    }
    {
        // Half a brushed metal of albedo 0: what its facets return in front is the same whether the other half, black in
        // front, lets light through behind or not
        double front[2] = {};
        for (const int leaf : {0, 1}) for (unsigned i = 0; i < 1u << 20; i++) {
            Material m = {BLACK, BLACK, 0.8f, 0.5f, 0, 1.5f, BLACK, WHITE, 1};
            m.anisotropy = 0.8f, m.tangent = V(1, 0, 0), m.translucent = leaf ? WHITE : BLACK;
            const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
            const float s = sqrtf(u.value), z = sqrtf(1 - u.value);
            front[leaf] += faceBSDF(V(-0.7141428f, 0, -0.7f), V(s * cosf(TAU * v.value), s * sinf(TAU * v.value), z), UP, UP, m, 1, 1.5f, hash(i)).x / z * TAU / 2 / (1 << 20);
        }
        const bool bad = !(fabs(front[1] / front[0] - 1) < 5e-3);
        failed |= bad;
        printf("half brushed metal in front %.5f, over a leaf %.5f%s\n", front[0], front[1], bad ? "  FAILED" : "");
    }
    {
        // No glass bends light by an index below 1, however strong its dispersion: Cauchy's curve at 0.78 um falls to -0.0091
        const float n = dispersedIor(1.5f, 4.6f, 0.78f);
        failed |= !(n >= 1);
        printf("index 1.5 of dispersion 4.6 at 0.78 um: %.4f, at least 1%s\n", n, n >= 1 ? "" : "  FAILED");
    }
    // A shadow ray through a clear face under a rough coat finds what a ray that goes on finds, by draws
    for (const float r : {0.3f, 1.0f}) for (const float mu : {0.7f, 0.2f, 0.05f}) {
        Material clear = {WHITE, BLACK, 0, 0, 1, 1, BLACK, WHITE, 1};
        clear.coat = 1, clear.coat_roughness = r, clear.coat_ior = 1.5f, clear.coat_tint = WHITE;
        const V d(-sqrtf(1 - mu * mu), 0, -mu);
        double passed = 0;
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(d, UP, clear, 1, 1, hash(i), Vector<float, 2>(0, 0));
            passed += (s.unit_direction.z < 0) * s.throughput.x / (1 << 18);
        }
        const float x = occluderTransmittance(d, UP, clear, 1).x;
        const bool bad = !(fabs(x - passed) < SHADOW_REST);
        failed |= bad;
        printf("shadow through a coat of roughness %g at cosine %g: %.4f, a ray %.4f%s\n", r, mu, x, passed, bad ? "  FAILED" : "");
    }
    // Light from one side
    // Layers over a white diffuse, and pairs of them
    struct Layers { const char* name; float roughness, ior, coat, coat_roughness, sheen, sheen_roughness, velvet, anisotropy; double rest; };
    const Layers LAYERS[] = {
        {"plastic", 0.1f, 1.5f}, {"plastic", 0.3f, 1.5f}, {"plastic", 0.6f, 1.5f}, {"plastic", 1, 1.5f},
        {"plastic of index 1.05", 0.3f, 1.05f, 0, 0, 0, 0, 0, 0, FAINT_REST}, {"plastic of index 1.2", 0.3f, 1.2f},
        {"plastic of index 2", 0.3f, 2}, {"brushed plastic, along", 0.6f, 1.5f, 0, 0, 0, 0, 0, 1},
        {"brushed plastic, across", 0.6f, 1.5f, 0, 0, 0, 0, 0, -1, ACROSS_REST},
        {"brushed plastic, along", 1, 1.5f, 0, 0, 0, 0, 0, 0.8f}, {"brushed plastic, across", 1, 1.5f, 0, 0, 0, 0, 0, -0.8f},
        {"brushed plastic, along", 0.8f, 1.5f, 0, 0, 0, 0, 0, 1}, {"brushed plastic, across", 0.8f, 1.5f, 0, 0, 0, 0, 0, -1},
        {"coat", 1, 1, 1, 0.1f},
        {"coat", 1, 1, 1, 0.3f}, {"coat", 1, 1, 1, 1}, {"half coat", 1, 1, 0.5f, 0.3f},
        {"coat over plastic", 0.1f, 1.5f, 1, 0.1f, 0, 0, 0, 0, SHARP_REST}, {"coat over plastic", 0.3f, 1.5f, 1, 0.3f},
        {"coat over plastic", 0.6f, 1.5f, 1, 0.6f}, {"half coat over plastic", 0.6f, 1.5f, 0.5f, 0.1f},
        {"sheen", 1, 1, 0, 0, 1, 0.05f}, {"sheen", 1, 1, 0, 0, 1, 0.3f}, {"sheen", 1, 1, 0, 0, 1, 1},
        {"velvet", 1, 1, 0, 0, 1, 0.05f, 1}, {"velvet", 1, 1, 0, 0, 1, 0.3f, 1}, {"velvet", 1, 1, 0, 0, 1, 1, 1},
        {"sheen over plastic", 0.3f, 1.5f, 0, 0, 1, 0.3f},
        {"velvet over plastic", 0.1f, 1.5f, 0, 0, 1, 0.1f, 1, 0, SHARP_REST},
        {"velvet over plastic", 0.3f, 1.5f, 0, 0, 1, 0.3f, 1}, {"sheen over a coat", 1, 1, 1, 0.3f, 1, 0.3f},
        {"velvet over a coat", 1, 1, 1, 0.3f, 1, 0.3f, 1}, {"sheen, coat and plastic", 0.3f, 1.5f, 1, 0.3f, 1, 0.3f},
        {"velvet, coat and plastic", 0.3f, 1.5f, 1, 0.3f, 1, 0.3f, 1}};
    for (const float c : LIGHTS) for (const Layers& a : LAYERS) {
        Material m = {WHITE, BLACK, a.roughness, 0, 0, a.ior, BLACK, WHITE, 1, BLACK, a.sheen > 0 ? WHITE : BLACK, a.sheen_roughness,
            a.anisotropy, 0, V(1, 0, 0), a.velvet};
        m.coat = a.coat, m.coat_roughness = a.coat_roughness, m.coat_ior = 1.5f, m.coat_tint = WHITE;
        // The lattice spreads its light by the sharper of gloss and coat
        const float r = a.coat > 0 && (a.ior == 1 || a.coat_roughness < a.roughness) ? a.coat_roughness : a.roughness;
        failed |= lightRow(a.name, m, r, c, 0, true, false, false, a.rest > 0 ? a.rest : FIT_REST);
    }
    for (const float r : {0.1f, 0.2f, 0.35f, 0.5f, 0.75f, 1.0f}) for (const float c : {1.0f, 0.3f, 0.1f, 0.03f}) failed |= wholeRow(r, c);
    // Over a white metal, even and stretched
    const Layers METALS_UNDER[] = {{"coat over metal", 0.1f, 1.5f, 1, 0.1f}, {"coat over metal", 0.3f, 1.5f, 1, 0.1f},
        {"coat over metal", 0.6f, 1.5f, 1, 0.3f}, {"coat over metal", 1, 1.5f, 1, 0.3f}, {"half coat over metal", 1, 1.5f, 0.5f, 0.3f},
        {"sheen over metal", 0.3f, 1.5f, 0, 0, 1, 0.3f}, {"sheen over metal", 1, 1.5f, 0, 0, 1, 0.3f},
        {"velvet over metal", 0.3f, 1.5f, 0, 0, 1, 0.3f, 1}, {"velvet over metal", 1, 1.5f, 0, 0, 1, 0.3f, 1},
        {"sheen, coat and metal", 0.6f, 1.5f, 1, 0.3f, 1, 0.3f}, {"coat over brushed metal, along", 0.6f, 1.5f, 1, 0.3f, 0, 0, 0, 0.8f},
        {"coat over brushed metal, across", 0.6f, 1.5f, 1, 0.3f, 0, 0, 0, -0.8f},
        {"sheen over brushed metal, along", 0.6f, 1.5f, 0, 0, 1, 0.3f, 0, 0.8f},
        {"velvet over brushed metal, along", 0.6f, 1.5f, 0, 0, 1, 0.6f, 1, 0.8f},
        {"velvet over brushed metal, across", 0.6f, 1.5f, 0, 0, 1, 0.6f, 1, -0.8f}};
    const auto metalUnderLayers = [](const Layers& a) {
        Material m = {WHITE, BLACK, a.roughness, 1, 0, a.ior, BLACK, WHITE, 1, BLACK, a.sheen > 0 ? WHITE : BLACK, a.sheen_roughness,
            fabsf(a.anisotropy), 0, a.anisotropy < 0 ? V(0, 1, 0) : V(1, 0, 0), a.velvet};
        m.coat = a.coat, m.coat_roughness = a.coat_roughness, m.coat_ior = 1.5f, m.coat_tint = WHITE;
        return m;
    };
    for (const Layers& a : METALS_UNDER) if (!(a.anisotropy < 0))
        failed |= skyRow(a.name, metalUnderLayers(a), a.anisotropy > 0 ? BRUSHED_SKY_REST : SKY_REST);
    for (const float c : LIGHTS) for (const Layers& a : METALS_UNDER) {
        const Material m = metalUnderLayers(a);
        failed |= lightRow(a.name, m, a.coat > 0 ? fminf(a.coat_roughness, a.roughness) : a.roughness, c, 0, true, false, false,
            a.velvet > 0 ? VELVET_REST : UNDER_REST);
    }
    for (const float c : LIGHTS) {
        Material lambert = {WHITE, BLACK, 1, 0, 0, 1, BLACK, WHITE, 1}, leaf = lambert;
        failed |= lightRow("white diffuse", lambert, 1, c, 0, true);
        leaf.albedo = V(0.4f), leaf.translucent = V(0.6f);
        failed |= lightRow("white translucent", leaf, 1, c, 0, true, true);
        for (const float r : WIDTHS) for (const float velvet : {0.0f, 1.0f}) {
            Material sheen = lambert;
            sheen.albedo = BLACK, sheen.sheen = WHITE, sheen.sheen_roughness = r, sheen.velvet = velvet;
            failed |= lightRow(velvet > 0 ? "velvet over black" : "sheen over black", sheen, r, c, 0, false);
        }
        // Size and Smooth in the roughness' place, glossy for a mark of -1; what lies outside its cone is absorbed
        for (const float mark : {1.0f, -1.0f}) for (const float size : {0.2f, 0.5f}) {
            Material toon = lambert;
            toon.toon = V(mark, mark * size, mark * size);
            failed |= lightRow(mark > 0 ? "toon diffuse" : "toon glossy", toon, size, c, 0, false);
        }
        for (const float r : {0.1f, 0.2f, 0.3f, 0.45f, 0.6f, 1.0f})
            failed |= lightRow("white metal", {WHITE, BLACK, r, 1, 0, 1.5f, BLACK, WHITE, 1}, r, c, 0, true, false, false, METAL_REST);
        for (const bool inside : {false, true}) for (const float r : {0.0f, 0.1f, 0.3f, 0.6f, 1.0f})
            failed |= clearRow({WHITE, BLACK, r, 0, 1, r > 0 ? 1 : 1.5f, BLACK, WHITE, 1}, c, inside);
    }
    for (const float r : WIDTHS) for (const float a : {0.5f, 1.0f}) {
        Material metal = {WHITE, BLACK, r, 1, 0, 1.5f, BLACK, WHITE, 1};
        metal.anisotropy = a, metal.tangent = V(1, 0, 0);
        failed |= evenRow("white brushed metal", metal);
    }
    {
        // A rough diffuse of no gloss: its BSDF that of Portsmouth, Kutz and Hill 2024 (eq. 15 to 20) in doubles and
        // alike from both sides, its integral and its samples' mean the albedo they give, white's 1 toward every view, no
        // more, of one light too; under a gloss, and a coat and a sheen over it, white returns at most what a smooth
        // diffuse does and 0.025 less, whatever the gloss' index, and under the gloss it is as many times the smooth one's BSDF from both sides; none through a black coat
        const Vector<float, 3> COLOR(1, 0.5f, 0.1f), up(0, 0, 1);
        for (const float r : {0.0f, 0.1f, 0.5f, 1.0f}) for (const float mu : {1.0f, 0.5f, 0.1f, 0.01f}) {
            Material rough = {COLOR, ZERO, 1, 0, 0, 1, ZERO, ONE, 1};
            const Material glossy = {ONE, ZERO, 0.3f, 0, 0, 1.5f, ZERO, ONE, 1};
            Material over[4] = {glossy, glossy, glossy, glossy};
            for (int k = 0; k < 4; k++) {
                over[k].diffuse_roughness = k & 1 ? r : 0;  // Of each two the smooth first, then the coated
                if (k < 2) continue;
                over[k].coat = 1, over[k].coat_roughness = 0.3f, over[k].coat_ior = 1.5f, over[k].coat_tint = ONE;
                over[k].sheen = Vector<float, 3>(0.5f, 0.5f, 0.5f), over[k].sheen_roughness = 0.5f;
            }
            Material black = over[3];
            black.coat_tint = ZERO;
            rough.diffuse_roughness = r;
            const Vector<float, 3> v(sqrtf(1 - mu * mu), 0, mu);
            const float dark = faceBSDF(-v, up, up, up, black, 1, 1.5f, 0).x;
            const double a = 1 / (1 + r * (0.5 - 2 / (3 * M_PI))), mean = a * (1 + r * (2.0 / 3 - 28 / (15 * M_PI)));
            const float INV_PI = 1 / M_PI;
            const auto single = [&](double c) {
                const double t = acos(c), s = sin(t);
                return a * (1 + r / M_PI * (s * (t - s * c) + 2.0 / 3 * (s / c * (1 - s * s * s) - s)));
            };
            double off = 0, swapped = 0, sum[3] = {}, drawn[3] = {}, under[4] = {}, worst = 0;
            const int N = 1 << 16;
            for (int i = 0; i < N; i++) {
                const float q = (i + 0.5f) / N, phi = 2 * M_PI * fmod(i * 0.6180339887498949, 1), z = sqrtf(1 - q);
                const Vector<float, 3> l(sqrtf(q) * cosf(phi), sqrtf(q) * sinf(phi), z);
                const Vector<float, 3> f = faceBSDF(-v, l, up, up, rough, 1, 1, 0) / Vector<float, 3>(z * INV_PI);
                const Vector<float, 3> b = faceBSDF(-l, v, up, up, rough, 1, 1, 0) / Vector<float, 3>(mu * INV_PI);
                const Vector<float, 3> d = sampleBSDF(-v, up, rough, 1, 1, hash(i), Vector<float, 2>(0, 0)).throughput;
                const double t = dot_0(v, l) - (double)mu * z, one = a * (1 + r * (t > 0 ? t / fmaxf(mu, z) : t));
                for (int c = 0; c < 3; c++) {
                    const double p = (&COLOR.x)[c], again = r > 0 ? p * mean / (1 - p * (1 - mean))
                        * (1 - single(mu)) * (1 - single(z)) / (1 - mean) : 0, due = p * (one + again);
                    off = fmax(off, fabs((&f.x)[c] / due - 1));
                    swapped = fmax(swapped, fabs((&f.x)[c] / (&b.x)[c] - 1));
                    sum[c] += (&f.x)[c] / N, drawn[c] += (&d.x)[c] / N;
                }
                double ways[2][2];
                for (int k = 0; k < 4; k++) {
                    under[k] += faceBSDF(-v, l, up, up, over[k], 1, 1.5f, 0).x / z * M_PI / N;
                    if (i % 16 || k > 1) continue;
                    const SampleBSDF to = towardLobe(-v, l, up, over[k], 1, 1.5f, 0, 0);
                    const SampleBSDF from = towardLobe(-l, v, up, over[k], 1, 1.5f, 0, 0);
                    ways[k][0] = to.throughput.x * to.pdf, ways[k][1] = from.throughput.x * from.pdf;
                    if (k) swapped = fmax(swapped, fabs(ways[1][0] / ways[0][0] / (ways[1][1] / ways[0][1]) - 1));
                }
            }
            for (int c = 0; c < 3; c++) {
                const double p = (&COLOR.x)[c], again = p * mean / (1 - p * (1 - mean)) * (1 - single(mu));
                const double due = p * (single(mu) + again);
                worst = fmax(worst, fmax(fabs(sum[c] - due), fabs(drawn[c] - due)));
            }
            const bool ok = dark >= 0 && off < 1e-4 && swapped < 1e-3 && worst < 5e-3
                && sum[0] < 1 + 5e-4 && under[1] - under[0] < 5e-4 && under[1] - under[0] > -0.025
                && under[3] - under[2] < 5e-4 && under[3] - under[2] > -0.025;
            failed |= !ok;
            printf("diffuse roughness %g at cosine %g: returns %.4f, %.4f, %.4f, off its form by %.2g, swapped %.2g, "
                "its albedo %.2g; under a gloss %.4f, smooth %.4f, coated %.4f, smooth %.4f, its reflections among them%s\n", r, mu, sum[0], sum[1],
                sum[2], off, swapped, worst, under[1], under[0], under[3], under[2], ok ? "" : "  FAILED");
        }
        // White of roughness 1 less the smooth one, less the bare one's excess, 0 over the hemisphere, which steadies it
        double most = -1, least = 1;
        for (const float index : {1.2f, 1.5f, 2.0f}) for (const float gloss : {0.1f, 0.4f, 1.0f}) for (const float coat : {0.0f, 0.1f, 0.8f})
            for (const float sheen : {0.0f, 0.3f, 1.0f}) for (const float mu : {1.0f, 0.6f, 0.2f, 0.02f}) {
            Material smooth = {ONE, ZERO, gloss, 0, 0, index, ZERO, ONE, 1}, bare = {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1};
            if (coat > 0) smooth.coat = 1, smooth.coat_roughness = coat, smooth.coat_ior = 1.5f, smooth.coat_tint = ONE;
            if (sheen > 0) smooth.sheen = ONE, smooth.sheen_roughness = sheen;
            Material rough = smooth;
            rough.diffuse_roughness = bare.diffuse_roughness = 1;
            const Vector<float, 3> v(sqrtf(1 - mu * mu), 0, mu);
            double more = 0;
            const int N = 1 << 11;
            for (int i = 0; i < N; i++) {
                const float q = (i + 0.5f) / N, phi = 2 * M_PI * fmod(i * 0.6180339887498949, 1), z = sqrtf(1 - q);
                const Vector<float, 3> l(sqrtf(q) * cosf(phi), sqrtf(q) * sinf(phi), z);
                more += ((faceBSDF(-v, l, up, up, rough, 1, index, 0).x - faceBSDF(-v, l, up, up, smooth, 1, index, 0).x)
                    / z * M_PI - 0.7 * (faceBSDF(-v, l, up, up, bare, 1, 1, 0).x / z * M_PI - 1)) / N;
            }
            most = fmax(most, more), least = fmin(least, more);
        }
        failed |= !(most < 1e-3 && least > -0.04);
        printf("rough white under 81 mixes of layers: %+.4f to %+.4f of a smooth one's%s\n", least, most,
            most < 1e-3 && least > -0.04 ? "" : "  FAILED");
        for (const float r : {0.1f, 0.5f, 1.0f}) {
            Material rough = {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1};
            rough.diffuse_roughness = r;
            for (const float c : LIGHTS) failed |= lightRow("white rough diffuse", rough, 1, c, 0, true);
            // A white leaf that reflects 0.4 and passes 0.6 returns all to both sides, its light sent on between facets whole too
            Material leaf = rough;
            leaf.albedo = Vector<float, 3>(0.4f, 0.4f, 0.4f), leaf.translucent = Vector<float, 3>(0.6f, 0.6f, 0.6f);
            for (const float c : LIGHTS) failed |= lightRow("white rough leaf", leaf, 1, c, 0, true, true);
            // Coated, its mean over even light 2 * integral E(mu) mu dmu of the form above, by its middles
            rough.albedo = COLOR, rough.coat = 1, rough.coat_roughness = 0, rough.coat_ior = 1.5f, rough.coat_tint = ONE;
            Material smooth = rough;
            smooth.diffuse_roughness = 0;
            const double a = 1 / (1 + r * (0.5 - 2 / (3 * M_PI)));
            double one = 0;
            for (int i = 0; i < 1 << 12; i++) {
                const double t = acos(sqrt((i + 0.5) / (1 << 12))), s = sin(t), c = cos(t);
                one += a * (1 + r / M_PI * (s * (t - s * c) + 2.0 / 3 * (s / c * (1 - s * s * s) - s))) / (1 << 12);
            }
            for (int c = 0; c < 3; c++) (&smooth.albedo.x)[c] = (&COLOR.x)[c] * one / (1 - (&COLOR.x)[c] * (1 - one));
            const Vector<float, 3> x = normalWeights(-up, up, rough, 1, 1).diffuse_weight, y = normalWeights(-up, up, smooth, 1, 1).diffuse_weight;
            const float off = fmaxf(fabsf(x.x / y.x - 1), fmaxf(fabsf(x.y / y.y - 1), fabsf(x.z / y.z - 1)));
            failed |= !(off < 1e-4f);
            printf("rough diffuse %g between coats' bounces: off its mean by %.2g%s\n", r, off, off < 1e-4f ? "" : "  FAILED");
        }
    }
    return failed;
}
