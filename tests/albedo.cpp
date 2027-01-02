#include <stdio.h>
#include <math.h>
#include <string.h>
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
const double ROUNDING = 1e-5;  // Of single precision, in a sum near 1
// A round metal's loss toward a light leaves white in [0.9957, 1 + 2^-22], and its ball loss at most 0.0024
const double METAL_REST = 0.0043, METAL_OVER = 1.0 / (1 << 22);
const double METAL_WHOLE_REST = 0.0043, METAL_BALL_REST = 0.0024;  // Toward a view and over a ball
// How far a white metal under a sheen, or under a velvet, may lie off 1 of one light, by metalUnder's Sinkhorn table
const double UNDER_REST = 0.022, VELVET_REST = 0.032;
const double SKY_REST = 0.010, BRUSHED_SKY_REST = 0.012;  // And of an even sky, as a mean over views
// What the fits of a layer's return and of its mean leave: everywhere, and wider only at a light of cosine 0.05
const double FIT_REST = 0.01;
const double GLOSS_REST = 0.0012;  // A white plastic toward a view lies below 1 by the fit of its gloss's mean, most at roughness 0.2
const double MEAN_REST = 0.0004;  // By which the four points' mean of what a sheen or a velvet passes may lie above its integral
const double STEEP = 3e-5;  // 2e-7 of a cosine between l and its half vector's reflection, by a velvet's slope of 109 a cosine
const double SHARP_REST = 0.012;  // Two returns of roughness 0.1, each a spike along the face, fall on one light
const double FAINT_REST = 0.036;  // An index of 1.05 returns 0.0006 head on and nearly all along the face
const double ACROSS_REST = 0.008;  // Across a brushed gloss, 28-pt VNDF lattice for the stretched return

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
    const bool bends = m.transmission > 0 && index != other && !(m.dispersion < 0);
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
    const bool bad = mean.value() < 1 - METAL_WHOLE_REST - LIMIT * mean.error()
        || mean.value() > 1 + METAL_OVER + LIMIT * mean.error() || lost > 0;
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

// FK #325: BSDF() bouncesOn without refraction, anisotropicG1 at w.z <= 0, and sampleGGXVNDF at zero stretched view
static int cornerNaNs() {
    int failed = 0;
    const auto fin3 = [](V a) { return std::isfinite(a.x) && std::isfinite(a.y) && std::isfinite(a.z); };
    {   // 1. BSDF() with bouncesOn: brushed metal (reflected & out = -n), rough glass, brushed sheet IOR 1
        Material bm = {WHITE, BLACK, 0.6f, 1, 0, 1.5f, BLACK, WHITE, 1, BLACK, BLACK, 0.5f, 0.8f, 0, V(1, 0, 0)};
        Material rg = {WHITE, BLACK, 0.6f, 0, 1, 1.5f, BLACK, WHITE, 1};
        Material bs = {WHITE, BLACK, 0.6f, 0, 1, 1.0f, BLACK, WHITE, 1, BLACK, BLACK, 0.5f, 0.8f, 0, V(1, 0, 0)};
        bs.dispersion = -1.0f;
        struct Case { const char* name; Material m; V out; bool refr; float eo; bool zero1; };
        const V in(0.6f, 0, -0.8f), ref_out(-0.5f, 0.3f, 0.8124038f), tr_out(0.5f, 0.2f, -0.8426150f);
        const Case CASES[] = {
            {"brushed metal reflected", bm, ref_out, false, 1.5f, true},
            {"brushed metal out=-n", bm, V(0, 0, -1), false, 1.5f, true},
            {"rough glass reflected", rg, ref_out, false, 1.5f, false},
            {"rough glass refracted", rg, tr_out, true, 1.5f, false},
            {"brushed sheet IOR 1 reflected", bs, ref_out, false, 1.0f, false},
            {"brushed sheet IOR 1 refracted", bs, tr_out, true, 1.0f, false},
        };
        for (const Case& c : CASES) {
            FixedArray<V, 6> thr;
            FixedArray<float, 6> pdf;
            BSDF(in, c.out, UP, c.m, 1.0f, c.eo, c.refr, drawFacets(in, UP, c.m, 12345u), 12345u, &thr, &pdf);
            bool bad = false;
            for (unsigned i = 0; i < 6; i++) bad |= !fin3(thr[i]) || !std::isfinite(pdf[i]);
            if (c.zero1) bad |= !(pdf[1] == 0.0f && thr[1].x == 0.0f && thr[1].y == 0.0f && thr[1].z == 0.0f);
            printf("corner BSDF %s: thr1=(%g,%g,%g) pdf1=%g thr2=(%g,%g,%g) pdf2=%g%s\n",
                c.name, thr[1].x, thr[1].y, thr[1].z, pdf[1], thr[2].x, thr[2].y, thr[2].z, pdf[2], verdict(bad));
            failed |= bad;
        }
    }
    {   // 2. anisotropicG1 at w.z <= 0 (matching smithG1 = 0) and positive control
        const Vector<float, 2> a(0.5f, 0.2f), z(0.0f, 0.0f);
        const float g_neg = anisotropicG1(V(0, 0, -1), a), g_zero = anisotropicG1(V(0, 0, 0), a),
            g_back = anisotropicG1(V(0.6f, 0, -0.8f), a), g_z0 = anisotropicG1(V(0, 0, -1), z),
            g_pos = anisotropicG1(V(0.6f, 0, 0.8f), a);
        const bool bad = !(g_neg == 0.0f && g_zero == 0.0f && g_back == 0.0f && g_z0 == 0.0f && std::isfinite(g_pos) && g_pos > 0.0f);
        printf("corner anisotropicG1: (0,0,-1)=%g (0,0,0)=%g back=%g alpha0=%g pos=%g%s\n",
            g_neg, g_zero, g_back, g_z0, g_pos, verdict(bad));
        failed |= bad;
    }
    {   // 3. sampleGGXVNDF at alpha=0, Ve.z=0 and sampleBSDF of smooth surfaces at cos=0
        int bad_vndf = 0, bad_bsdf = 0;
        for (int i = 0; i < 64; i++) {
            const float u1 = (i + 0.5f) / 64.0f, u2 = fmodf(i * 0.61803399f, 1.0f);
            const V h0 = sampleGGXVNDF(V(1, 0, 0), 0.0f, u1, u2), h1 = sampleGGXVNDF(V(0, 0, 0), 1.0f, u1, u2);
            bad_vndf += !(fin3(h0) && fabsf(h0.z - 1.0f) < 1e-6f && fin3(h1) && fabsf(h1.z - 1.0f) < 1e-6f);
        }
        const Material SMOOTH[] = {
            {WHITE, BLACK, 0, 0, 0, 1.5f, BLACK, WHITE, 1},
            {WHITE, BLACK, 0, 1, 0, 1.5f, BLACK, WHITE, 1},
            {WHITE, BLACK, 0, 0, 1, 1.5f, BLACK, WHITE, 1},
            {WHITE, BLACK, 0, 0, 1, 1.0f, BLACK, WHITE, 1},
        };
        for (const Material& sm : SMOOTH) for (unsigned i = 0; i < 256; i++) {
            const SampleBSDF s = sampleBSDF(V(-1, 0, 0), UP, sm, 1.0f, sm.ior, hash(i), Vector<float, 2>(0, 0));
            bad_bsdf += !(fin3(s.unit_direction) && fin3(s.throughput) && std::isfinite(s.pdf));
        }
        const bool bad = bad_vndf > 0 || bad_bsdf > 0;
        printf("corner sampleGGXVNDF/smooth cos=0: bad_vndf=%d bad_bsdf=%d%s\n", bad_vndf, bad_bsdf, verdict(bad));
        failed |= bad;
    }
    return failed;
}

int main(int argc, char** argv) {
    if (argc > 1 && strcmp(argv[1], "corners") == 0) return cornerNaNs();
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
    // A sheet of no thickness (dispersion below 0) of index 1.5, white, from either side: all light goes on behind it, none
    // of it bent on the mean at little roughness, sampled as evaluated, and its density's integral over what lies behind 1
    for (const float r : {0.1f, 0.5f, 1.0f}) for (const float mu : COSINES) for (const float side : {1.0f, -1.0f}) {
        Material sheet = {ONE, ZERO, r, 0, 1, 1.5f, ZERO, ONE, 1};
        sheet.dispersion = -1;
        const Vector<float, 3> in_dir(sqrtf(1 - mu * mu), 0, -mu * side);
        const float index = side > 0 ? 1 : 1.5f, other = side > 0 ? 1.5f : 1;
        double sum = 0, sum2 = 0, worst = 0, along_ray = 0, spread = 0;
        int back = 0;
        for (unsigned i = 0; i < 1u << 16; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, sheet, index, other, hash(i), Vector<float, 2>(0, 0));
            const float f = faceBSDF(in_dir, s.unit_direction, n, n, sheet, index, other, hash(i)).x;
            sum += s.throughput.x / (1 << 16), sum2 += s.throughput.x * s.throughput.x / (1 << 16);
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
        const double se = sqrt(fmax(sum2 - sum * sum, 0) / (1 << 16));
        const bool bad = back > 0 || sum < 1 - METAL_REST - LIMIT * se - ROUNDING || sum > 1 + METAL_OVER + LIMIT * se + ROUNDING
            || worst > 1e-3 || (r > 0.1f ? fabs(spread - 1) > 0.02 : along_ray < 0.99);
        printf("thin sheet, roughness %g, cosine %g, side %g: sends on %.5f, evaluated %.4f, along its ray %.4f, worst mismatch %.2g%s\n",
            r, mu, side, sum, spread, along_ray, worst, bad ? "  FAILED" : "");
        failed |= bad;
    }
    // FK #304: rough thin-walled glass (isotropic and brushed anisotropic) must satisfy Helmholtz reciprocity and white energy
    {
        const V v_steep(sqrtf(1 - 0.9f * 0.9f), 0, 0.9f), l_graze(sqrtf(1 - 0.05f * 0.05f), 0, -0.05f);
        for (const float aniso : {0.0f, 0.8f}) for (const float r : {0.3f, 0.5f, 1.0f}) {
            if (aniso > 0 && r != 0.5f) continue;
            Material sheet = {ONE, ZERO, r, 0, 1, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, aniso, 0, V(1, 0, 0)};
            sheet.dispersion = -1;
            double fwd = 0, rev = 0;
            const int N = aniso > 0 ? 65536 : 1;
            for (int i = 0; i < N; i++) {
                const unsigned s = hash(i);
                const auto eval = [&](V a, V b) {
                    const double once = faceBSDF(-a, b, UP, UP, sheet, 1, 1.5f, s).x;
                    return !bouncesOn(sheet, 1, 1.5f) ? once : once + glassToward(-a, b, UP, sheet, 1, 1.5f, true, drawFacets(-a, UP, sheet, s), s, 1, false, false).x;
                };
                fwd += eval(v_steep, l_graze) / (-l_graze.z) / N;
                rev += eval(l_graze, v_steep) / v_steep.z / N;
            }
            const double ratio = fwd / fmax(rev, 1e-12);
            const bool bad = !(fabs(ratio - 1) <= (aniso > 0 ? 0.03 : 1e-4));
            printf("thin glass r=%g aniso=%g reciprocity: fwd/rev %.4f (%.5f vs %.5f)%s\n", r, aniso, ratio, fwd, rev, verdict(bad));
            failed |= bad;
            for (const float c : {1.0f, 0.05f})
                failed |= lightRow(aniso > 0 ? "brushed thin glass" : "thin glass", sheet, r, c, 0, true, true, false, aniso > 0 ? 0 : METAL_REST);
        }
        // FK #321: rough thin-walled glass (thinRound and thinBrushed) under sheen/velvet must conserve energy and satisfy reciprocity
        const V va(sqrtf(1 - 0.85f * 0.85f), 0, 0.85f), lb(-sqrtf(1 - 0.2f * 0.2f) * 0.8f, sqrtf(1 - 0.2f * 0.2f) * 0.6f, -0.2f);
        for (const float aniso : {0.0f, 0.8f}) for (const float velvet : {0.0f, 1.0f}) {
            Material m = {ONE, ZERO, 0.4f, 0, 1, 1.5f, ZERO, ONE, 1, ZERO, V(1.0f, 0.4f, 0.1f), 0.3f, aniso, 0, V(1, 0, 0), velvet};
            m.dispersion = -1;
            Material bare = m; bare.sheen = ZERO;
            const V fv = faceBSDF(-va, lb, UP, UP, m, 1, 1, 13u), fl = faceBSDF(-lb, va, UP, UP, m, 1, 1, 13u);
            const V bv = faceBSDF(-va, lb, UP, UP, bare, 1, 1, 13u), bl = faceBSDF(-lb, va, UP, UP, bare, 1, 1, 13u);
            const V rv(fv.x / bv.x, fv.y / bv.y, fv.z / bv.z), rl(fl.x / bl.x, fl.y / bl.y, fl.z / bl.z);
            const float asym = fmaxf(fabsf(rv.x - rl.x), fmaxf(fabsf(rv.y - rl.y), fabsf(rv.z - rl.z)));
            m.sheen = ONE;
            Mean mf, mr;
            const int N = aniso > 0 ? 65536 : 1;
            for (int i = 0; i < N; i++) {
                const unsigned s = hash(uint32_t(i) * 13u + 7u);
                const auto eval = [&](V a, V b) {
                    const double once = faceBSDF(-a, b, UP, UP, m, 1, 1, s).x;
                    return !bouncesOn(m, 1, 1) ? once : once + glassToward(-a, b, UP, m, 1, 1, true, drawFacets(-a, UP, m, s), s, 1, false, false).x;
                };
                mf.add(eval(va, lb) / (-lb.z)), mr.add(eval(lb, va) / va.z);
            }
            const double ratio = mf.value() / fmax(mr.value(), 1e-12);
            const double se = aniso > 0 ? hypot(mf.error(), mr.error()) : 0;
            const bool bad = !(asym < 1e-5f && fabs(mf.value() - mr.value()) <= LIMIT * se + 1e-4 * mr.value());
            failed |= bad;
            printf("thin %s under %s reciprocity: coupling asym %.2g, fwd/rev %.4f%s\n",
                aniso > 0 ? "brushed" : "round", velvet > 0 ? "velvet" : "sheen", asym, ratio, verdict(bad));
            if (aniso == 0) for (const float c : {0.15f, 0.5f})
                failed |= lightRow(velvet > 0 ? "velvet over thin glass" : "sheen over thin glass", m, 0.4f, c, 0, true, true, false,
                    velvet > 0 ? VELVET_REST : UNDER_REST);
        }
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
    for (int k = 0; k < 16; k++) {
        const float r[] = {0.3f, 0.6f, 0.92f, 1}, a[] = {0, 0.5f, 0.8f, 1};
        const Material ball = {ONE, ZERO, r[k / 4], 1, 0, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, a[k % 4], 0, X};
        Mean mean;
        for (unsigned i = 0; i < 1u << 20; i++) {
            const float mu = sqrtf(((i & 1023) + 0.5f) / 1024), phi = 2 * PI * ((i >> 10) + 0.5f) / 1024, s = sqrtf(1 - mu * mu);
            mean.add(sampleBSDF(Vector<float, 3>(s * cosf(phi), s * sinf(phi), -mu), n, ball, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x);
        }
        const double off = mean.value() - 1, noise = LIMIT * mean.error() + ROUNDING + (k % 4 ? 0 : METAL_OVER);
        const bool bad = !(off <= noise && -off <= noise + (k % 4 ? 0 : METAL_BALL_REST));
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
    // Rough glass, whose facets bounce on what they mask: white returns 1, plain glass as much of it on the side it came
    // from as a walk with heights on the same microsurface; and the light sample's evaluation, BSDF() with glassToward(),
    // sends as much to either side as the sampler, in every color, for sheen, tinted, part metallic and brushed metal
    struct Glass { float roughness; bool inside; float cosine; double back; };
    for (const Glass g : {Glass{0.3f, false, 0.0871557f, 0.3691}, {0.3f, true, 0.8660254f, 0.1086},
             {0.6f, false, 0.4226183f, 0.0687}, {0.6f, true, 0.4226183f, 0.8616}, {1, false, 0.0871557f, 0.0720},
             {1, true, 0.8660254f, 0.4357}}) for (int k = 0; k < 5; k++) {
        Material m = {ONE, ZERO, g.roughness, 0, 1, 1.5f, ZERO, ONE, 1};
        if (k == 1) m.sheen = Vector<float, 3>(0.5f, 0.3f, 0.1f);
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
        clear.coat = 0.5f;
        const float half = occluderTransmittance(V(0.7071068f, 0, 0.7071068f), UP, clear, 1).x;
        const bool off = bad > 0 || x != 0.0f || !(fabsf(half - 0.5f) < 1e-6f);
        failed |= off;
        printf("seen along the face: %d of 4000 draws no number; past a coat whose normal lies in it %.5f of 0, half %.5f of 0.5%s\n", bad, x, half, off ? "  FAILED" : "");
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
        const double c = cos(degrees * M_PI / 180), t = sqrt(1 - (1 - c * c) / 2.25), due = passes(degrees),
            tinted = due * pow(0.5, 0.5 / t);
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
        // Behind the face no lobe of an opaque one has a density, nor one below 0
        Material m = {WHITE, BLACK, 0.5f, 0, 0, 1.5f, BLACK, WHITE, 1};
        const V in(-0.9797959f, 0, -0.2f), behind(0.6f, 0, -0.8f);
        double least = 0, most = 0;
        for (unsigned i = 0; i < 1000; i++) {
            FixedArray<V, 6> f; FixedArray<float, 6> p;
            BSDF(in, behind, UP, m, 1, 1.5f, false, drawFacets(in, UP, m, hash(i)), hash(i), &f, &p);
            for (int k = 0; k < 6; k++) least = fmin(least, p[k]), most = fmax(most, p[k]);
        }
        const bool bad = !(least == 0 && most == 0);
        failed |= bad;
        printf("densities behind a face: %.3g to %.3g of 0%s\n", least, most, bad ? "  FAILED" : "");
    }
    {
        // Light straight behind the view has no half vector: 0, to which no lobe has a density, not a number that is none
        const V d(0.6f, 0, -0.8f), h = reflectedHalf(d, d), t = refractedHalf(-d, d, UP, 1, 1);
        int bad = !(::along(h, h) == 0 && ::along(t, t) == 0);
        for (const float metal : {0.0f, 1.0f}) for (const float clear : {0.0f, 1.0f}) for (const bool refracted : {false, true}) {
            Material m = {WHITE, BLACK, 0.3f, metal, clear, 1, BLACK, WHITE, 1};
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
    // A shadow ray through a clear face under a coat passes only the uncovered share 1 - coat (the coated share is walked)
    for (const float w : {0.0f, 0.35f, 1.0f}) for (const float r : {0.3f, 1.0f}) for (const float mu : {0.7f, 0.05f}) {
        Material clear = {WHITE, BLACK, 0, 0, 1, 1, BLACK, WHITE, 1};
        clear.coat = w, clear.coat_roughness = r, clear.coat_ior = 1.5f, clear.coat_tint = WHITE;
        const V d(-sqrtf(1 - mu * mu), 0, -mu);
        const float x = occluderTransmittance(d, UP, clear, 1).x, due = 1.0f - w;
        const bool bad = !(fabs(x - due) < ROUNDING);
        failed |= bad;
        printf("shadow through a coat of weight %g roughness %g at cosine %g: %.4f of %.4f%s\n", w, r, mu, x, due, bad ? "  FAILED" : "");
    }
    // Light from one side
    // Layers over a white diffuse, and pairs of them
    struct Layers { const char* name; float roughness, ior, sheen, sheen_roughness, velvet, anisotropy; double rest; };
    const Layers LAYERS[] = {
        {"plastic", 0.1f, 1.5f}, {"plastic", 0.3f, 1.5f}, {"plastic", 0.6f, 1.5f}, {"plastic", 1, 1.5f},
        {"plastic of index 1.05", 0.3f, 1.05f, 0, 0, 0, 0, FAINT_REST}, {"plastic of index 1.2", 0.3f, 1.2f},
        {"plastic of index 2", 0.3f, 2}, {"brushed plastic, along", 0.6f, 1.5f, 0, 0, 0, 1},
        {"brushed plastic, across", 0.6f, 1.5f, 0, 0, 0, -1, ACROSS_REST},
        {"brushed plastic, along", 1, 1.5f, 0, 0, 0, 0.8f}, {"brushed plastic, across", 1, 1.5f, 0, 0, 0, -0.8f},
        {"brushed plastic, along", 0.8f, 1.5f, 0, 0, 0, 1}, {"brushed plastic, across", 0.8f, 1.5f, 0, 0, 0, -1},
        {"sheen", 1, 1, 1, 0.05f}, {"sheen", 1, 1, 1, 0.3f}, {"sheen", 1, 1, 1, 1},
        {"velvet", 1, 1, 1, 0.05f, 1}, {"velvet", 1, 1, 1, 0.3f, 1}, {"velvet", 1, 1, 1, 1, 1},
        {"sheen over plastic", 0.3f, 1.5f, 1, 0.3f},
        {"velvet over plastic", 0.1f, 1.5f, 1, 0.1f, 1, 0, SHARP_REST},
        {"velvet over plastic", 0.3f, 1.5f, 1, 0.3f, 1}};
    for (const float c : LIGHTS) for (const Layers& a : LAYERS) {
        Material m = {WHITE, BLACK, a.roughness, 0, 0, a.ior, BLACK, WHITE, 1, BLACK, a.sheen > 0 ? WHITE : BLACK, a.sheen_roughness,
            a.anisotropy, 0, V(1, 0, 0), a.velvet};
        failed |= lightRow(a.name, m, a.roughness, c, 0, true, false, false, a.rest > 0 ? a.rest : FIT_REST);
    }
    {   // FK #320: high-IOR (5..60) and high-specular_level (8) round and brushed dielectrics stay finite, energy-conserving, and smooth across r = 0.43
        const V v(sqrtf(0.75f), 0, 0.5f), l(sqrtf(0.64f), 0, 0.6f);
        int bad_nf = 0;
        double worst = 0, worst_jump = 0;
        for (const float aniso : {0.0f, 0.8f}) for (const float r : {0.2f, 0.4f}) {
            const float cases[][2] = {{5, 1}, {8, 1}, {10, 1}, {20, 1}, {60, 1}, {2, 8}, {3, 8}};
            for (const auto& cs : cases) {
                Material m = {WHITE, BLACK, r, 0, 0, cs[0], BLACK, WHITE, cs[1], BLACK, BLACK, 0, aniso, 0, V(1, 0, 0), 0};
                double sum = 0;
                for (int i = 0; i < 8192; i++) {
                    const SampleBSDF s = sampleBSDF(-v, UP, m, 1, cs[0], hash(uint32_t(i) * 17u + 3u), Vector<float, 2>(0, 0));
                    if (!std::isfinite(s.throughput.x)) bad_nf++; else sum += s.throughput.x / 8192;
                }
                worst = fmax(worst, fabs(sum - 1));
            }
        }
        const float ior_lo = (1 + 0.429f) / (1 - 0.429f), ior_hi = (1 + 0.431f) / (1 - 0.431f);
        for (const float aniso : {0.0f, 0.8f}) for (const float r : {0.0f, 0.2f, 0.5f, 1.0f}) {
            Material m0 = {WHITE, BLACK, r, 0, 0, ior_lo, BLACK, WHITE, 1, BLACK, BLACK, 0, aniso, 0, V(1, 0, 0), 0};
            Material m1 = m0; m1.ior = ior_hi;
            const float f0 = faceBSDF(-v, l, UP, UP, m0, 1, ior_lo, 13u).x;
            const float f1 = faceBSDF(-v, l, UP, UP, m1, 1, ior_hi, 13u).x;
            if (!std::isfinite(f0) || !std::isfinite(f1)) bad_nf++;
            else worst_jump = fmax(worst_jump, fabs(f1 - f0) / fmax(fabs(f0), 1e-6));
        }
        const bool ok320 = bad_nf == 0 && worst <= 0.015 && worst_jump <= 0.008;
        failed |= !ok320;
        printf("high-IOR/SL dielectrics (round+brushed, IOR 5..60 & SL 8): nonfinite %d, worst off 1 %.4f, r=0.43 jump %.4f%s\n",
            bad_nf, worst, worst_jump, verdict(!ok320));
        for (const float aniso : {0.0f, 0.8f}) {
            Material m = {WHITE, BLACK, 0.2f, 0, 0, 10, BLACK, WHITE, 1, BLACK, BLACK, 0, aniso, 0, V(1, 0, 0), 0};
            failed |= lightRow(aniso > 0 ? "brushed plastic of index 10" : "plastic of index 10", m, 0.2f, 0.5f, 0, true, false, false, FIT_REST);
        }
    }
    for (const float r : {0.1f, 0.2f, 0.35f, 0.5f, 0.75f, 1.0f}) for (const float c : {1.0f, 0.3f, 0.1f, 0.03f, 0.005f}) failed |= wholeRow(r, c);
    // Over a white metal, even and stretched
    const Layers METALS_UNDER[] = {
        {"sheen over metal", 0.25f, 1.5f, 1, 0.3f}, {"sheen over metal", 0.3f, 1.5f, 1, 0.3f},
        {"sheen over metal", 1, 1.5f, 1, 0.3f}, {"velvet over metal", 0.3f, 1.5f, 1, 0.3f, 1},
        {"velvet over metal", 1, 1.5f, 1, 0.3f, 1}, {"sheen over brushed metal, along", 0.6f, 1.5f, 1, 0.3f, 0, 0.8f},
        {"velvet over brushed metal, along", 0.6f, 1.5f, 1, 0.6f, 1, 0.8f},
        {"velvet over brushed metal, across", 0.6f, 1.5f, 1, 0.6f, 1, -0.8f}};
    const auto metalUnderLayers = [](const Layers& a) {
        Material m = {WHITE, BLACK, a.roughness, 1, 0, a.ior, BLACK, WHITE, 1, BLACK, a.sheen > 0 ? WHITE : BLACK, a.sheen_roughness,
            fabsf(a.anisotropy), 0, a.anisotropy < 0 ? V(0, 1, 0) : V(1, 0, 0), a.velvet};
        return m;
    };
    for (const Layers& a : METALS_UNDER) if (!(a.anisotropy < 0))
        failed |= skyRow(a.name, metalUnderLayers(a), a.anisotropy > 0 ? BRUSHED_SKY_REST : SKY_REST);
    for (const float c : LIGHTS) for (const Layers& a : METALS_UNDER) {
        const Material m = metalUnderLayers(a);
        failed |= lightRow(a.name, m, a.roughness, c, 0, true, false, false,
            a.velvet > 0 ? VELVET_REST : UNDER_REST);
    }
    {   // FK #286: colored sheen over white metal & Helmholtz reciprocity f(v,l) == f(l,v) (round and brushed)
        const V v(sqrtf(1 - 0.9f * 0.9f), 0, 0.9f), l(-sqrtf(1 - 0.2f * 0.2f) * 0.8f, sqrtf(1 - 0.2f * 0.2f) * 0.6f, 0.2f);
        for (const float aniso : {0.0f, 0.8f}) {
            Material m = {WHITE, BLACK, aniso > 0 ? 0.6f : 0.25f, 1, 0, 1.5f, BLACK, WHITE, 1, BLACK, V(1.0f, 0.4f, 0.1f), 0.3f, aniso, 0, V(1, 0, 0), 0};
            Material bare = m; bare.sheen = BLACK; Material s_only = m; s_only.albedo = BLACK;
            // Isolate the metal-under-sheen coupling p(v)*metalUnder(v,l) by cancelling stochastic brushed height-exit leaves
            const V mv = faceBSDF(-v, l, UP, UP, m, 1, 1.5f, 13u) - faceBSDF(-v, l, UP, UP, s_only, 1, 1.5f, 13u);
            const V ml = faceBSDF(-l, v, UP, UP, m, 1, 1.5f, 13u) - faceBSDF(-l, v, UP, UP, s_only, 1, 1.5f, 13u);
            const V bv = faceBSDF(-v, l, UP, UP, bare, 1, 1.5f, 13u), bl = faceBSDF(-l, v, UP, UP, bare, 1, 1.5f, 13u);
            const V rvl = aniso > 0 ? V(mv.x / bv.x, mv.y / bv.y, mv.z / bv.z) : mv * V(1.0f / l.z);
            const V rlv = aniso > 0 ? V(ml.x / bl.x, ml.y / bl.y, ml.z / bl.z) : ml * V(1.0f / v.z);
            const float asym = fmaxf(fabsf(rvl.x - rlv.x), fmaxf(fabsf(rvl.y - rlv.y), fabsf(rvl.z - rlv.z)));
            const bool rok = asym < 1e-5f * fmaxf(rvl.x, 1.0f);
            failed |= !rok;
            printf("colored sheen over %s metal reciprocity: asym %.2g%s\n", aniso > 0 ? "brushed" : "round", asym, verdict(!rok));
        }
        // FK #323: 108-view brushed metal under sheen/velvet sweep (RMS <= 1.5%, worst <= 4.8%)
        double sum2 = 0, worst = 0, gain = -1, loss = 1;
        int views = 0;
        for (const float velvet : {0.0f, 1.0f}) for (const float r : {0.3f, 0.5f, 0.6f})
            for (const float aniso : {0.5f, 0.8f, 0.95f}) {
            Material m = {WHITE, BLACK, r, 1, 0, 1.5f, BLACK, WHITE, 1, BLACK, WHITE, velvet > 0 ? 0.1f : 0.3f,
                aniso, 0, V(1, 0, 0), velvet};
            for (const float phi : {0.0f, float(M_PI * 0.5)}) for (const float c : {0.05f, 0.2f, 0.5f}) {
                const float s = sqrtf(1 - c * c);
                const V v(s * cosf(phi), s * sinf(phi), c);
                double seen = 0;
                for (int i = 0; i < 16384; i++)
                    seen += sampleBSDF(-v, UP, m, 1, 1.5f, hash(uint32_t(i) * 17u + 3u), Vector<float, 2>(0, 0)).throughput.x / 16384;
                const double e = seen - 1;
                sum2 += e * e, views++, worst = fmax(worst, fabs(e)), gain = fmax(gain, e), loss = fmin(loss, e);
            }
        }
        const double rms = sqrt(sum2 / views);
        const bool ok323 = rms <= 0.015 && worst <= 0.048;
        failed |= !ok323;
        printf("brushed metal under sheen/velvet (108 views): rms %.2f%%, worst %.2f%% (%+.2f%% / %+.2f%%)%s\n",
            100 * rms, 100 * worst, 100 * gain, 100 * loss, verdict(!ok323));
        // FK #323: near-zero anisotropy continuity (a = 0 vs 0.001) and (rot+0.25, -aniso) frame-swap invariance
        double max_jump = 0, max_swap = 0;
        const V cv(sqrtf(1 - 0.2f * 0.2f), 0, 0.2f);
        const V ov = unit(V(0.3f, 0.83f, 0.2f)), ol = unit(V(0.54f, -0.5f, 0.4f));
        for (const float velvet : {0.0f, 1.0f}) {
            Material m0 = {WHITE, BLACK, 0.3f, 1, 0, 1.5f, BLACK, WHITE, 1, BLACK, WHITE,
                velvet > 0 ? 0.1f : 0.3f, 0.0f, 0, V(1, 0, 0), velvet};
            Material m1 = m0; m1.anisotropy = 0.001f;
            const float u0 = metalUnder_0(cv, cv, UP, UP, &m0).x;
            const float u1 = metalUnder_0(cv, cv, UP, UP, &m1).x;
            max_jump = fmax(max_jump, fabs(u1 - u0) / u0);
            for (const float a : {0.2f, 0.8f, 0.99f}) {
                Material ma = m0; ma.anisotropy = a;
                Material mb = ma; mb.anisotropy = -a; mb.anisotropic_rotation = 0.25f;
                const float ua = metalUnder_0(ov, ol, UP, UP, &ma).x;
                const float ub = metalUnder_0(ov, ol, UP, UP, &mb).x;
                max_swap = fmax(max_swap, fabs(ub - ua) / ua);
            }
        }
        const bool ok_cont = max_jump < 1e-3 && max_swap < 1e-5;
        failed |= !ok_cont;
        printf("brushed metalUnder continuity/swap: jump %.4f%%, swap %.2g%s\n",
            100 * max_jump, max_swap, verdict(!ok_cont));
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
        // Size + Smooth > 1: profile.b clamps the lobe to PI / 2; toonPDF must match toonSample's support
        for (const float mark : {1.0f, -1.0f}) for (const float size : {0.5f, 1.0f}) {
            Material toon = lambert;
            toon.toon = V(mark, mark * size, mark * 0.9f);
            failed |= lightRow(mark > 0 ? "toon diffuse wide" : "toon glossy wide", toon, size, c, 0, false);
        }
        for (const float r : {0.1f, 0.2f, 0.3f, 0.45f, 0.6f, 1.0f})
            failed |= lightRow("white metal", {WHITE, BLACK, r, 1, 0, 1.5f, BLACK, WHITE, 1}, r, c, 0, true, false, false, METAL_REST);
        for (const bool inside : {false, true}) for (const float r : {0.0f, 0.1f, 0.3f, 0.6f, 1.0f})
            failed |= clearRow({WHITE, BLACK, r, 0, 1, r > 0 ? 1 : 1.5f, BLACK, WHITE, 1}, c, inside);
    }
    for (const float r : {0.05f, 0.1f, 0.2f, 0.35f, 0.5f, 0.75f, 0.92f, 1.0f})
        failed |= lightRow("white metal", {WHITE, BLACK, r, 1, 0, 1.5f, BLACK, WHITE, 1}, r, 0.005f, 0, true, false, false, METAL_REST);
    // Tinted metal (brass, copper, dark): RGB sampler vs faceBSDF quadrature, <= 1 + 2^-22, and reciprocity
    for (int k = 0; k < 3; k++) {
        const V A[] = {V(0.9f, 0.6f, 0.3f), V(0.95f, 0.64f, 0.54f), V(0.05f, 0.02f, 0)};
        const V T[] = {WHITE, V(0.9f, 0.5f, 0.1f), BLACK};
        for (const float r : {0.2f, 0.7f, 1.0f}) for (const float c : {0.8f, 0.05f}) {
            const Material m = {A[k], BLACK, r, 1, 0, 1.5f, BLACK, T[k], 1};
            const V d(sqrtf(1 - c * c), 0, c);
            Mean drawn[3], seen[3];
            for (int i = 0; i < DRAWS; i++) {
                const V t = sampleBSDF(-d, UP, m, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput;
                drawn[0].add(t.x), drawn[1].add(t.y), drawn[2].add(t.z);
            }
            const float w = r * r;
            for (int l = 0; l < 16; l++) {
                const Random u0 = pcg(hash(l)), v0 = pcg(u0.state);
                double s[3] = {};
                for (int kind : {0, 2}) for (int i = 0; i < 1024; i++) {
                    const float u = (i + u0.value) / 1024, phi = TAU * fmod(i * 0.6180339887498949 + v0.value, 1);
                    V x(sqrtf(1 - u * u * u * u) * cosf(phi), sqrtf(1 - u * u * u * u) * sinf(phi), u * u);
                    if (kind) {
                        const float t = sqrtf(u / fmaxf(1 - u, 1e-12f));
                        V h = normalize_0(V(w * t * cosf(phi), w * t * sinf(phi), 1));
                        if (dot_0(d, h) < 0) h = -h;
                        x = normalize_0(h * V(2 * dot_0(d, h)) - d);
                    }
                    if (x.z <= 0) continue;
                    const V sum = d + x, h = normalize_0(sum);
                    const double kx = h.x / w, ky = h.y / w, hk = kx * kx + ky * ky + double(h.z) * h.z;
                    const double D = 2 * fabs(h.z) / (TAU * w * w * hk * hk);
                    const double q = (1 / (2 * TAU * sqrt(fabs(x.z))) + (dot_0(sum, d) > 0 ? D / (4 * dot_0(d, h)) : 0)) * 1024;
                    const V f = faceBSDF(-d, x, UP, UP, m, 1, 1.5f, hash(4 * (l * 1024 + i) + kind));
                    s[0] += f.x / q, s[1] += f.y / q, s[2] += f.z / q;
                }
                for (int j = 0; j < 3; j++) seen[j].add(s[j]);
            }
            double recip = 0;
            for (int i = 0; i < 64; i++) {
                const float c1 = 0.05f + 0.9f * (i % 8) / 7, c2 = 0.05f + 0.9f * (i / 8) / 7;
                const V v(sqrtf(1 - c1 * c1), 0, c1), l(sqrtf(1 - c2 * c2) * 0.6f, sqrtf(1 - c2 * c2) * 0.8f, c2);
                const V f1 = faceBSDF(-v, l, UP, UP, m, 1, 1.5f, hash(i)), f2 = faceBSDF(-l, v, UP, UP, m, 1, 1.5f, hash(i));
                recip = fmax(recip, fabs(f1.x / c2 - f2.x / c1) + fabs(f1.y / c2 - f2.y / c1) + fabs(f1.z / c2 - f2.z / c1));
            }
            bool bad = recip >= 1e-4;
            for (int j = 0; j < 3; j++) {
                const double err = LIMIT * hypot(drawn[j].error(), seen[j].error()) + ROUNDING;
                bad |= fabs(drawn[j].value() - seen[j].value()) > err || seen[j].value() > 1 + METAL_OVER + LIMIT * seen[j].error();
            }
            failed |= bad;
            printf("tinted metal %d, r %g, c %g: drawn (%.4f,%.4f,%.4f) seen (%.4f,%.4f,%.4f) recip %.2e%s\n", k, r, c,
                drawn[0].value(), drawn[1].value(), drawn[2].value(), seen[0].value(), seen[1].value(), seen[2].value(),
                recip, bad ? "  FAILED" : "");
        }
    }
    // White metal normalWeights albedo stays in [0.999, 1.001], and low-angle retro-reflection matches Heitz's walk
    {
        float low = 9, high = 0;
        for (const float r : {0.0f, 0.3f, 0.7f, 1.0f}) for (const float c : {0.005f, 0.01f, 0.05f, 0.2f, 0.5f, 1.0f}) {
            const Material m = {WHITE, BLACK, r, 1, 0, 1.5f, BLACK, WHITE, 1};
            const V f = normalWeights(-V(sqrtf(1 - c * c), 0, c), UP, m, 1, 1.5f).F;
            low = fminf(low, fminf(f.x, fminf(f.y, f.z))), high = fmaxf(high, fmaxf(f.x, fmaxf(f.y, f.z)));
        }
        const float v7 = float(7 * M_PI / 180), l20 = float(20 * M_PI / 180);
        const V vd(cosf(v7), 0, sinf(v7)), ld(cosf(l20), 0, sinf(l20));
        const float f2 = faceBSDF(-vd, ld, UP, UP, {WHITE, BLACK, 0.2f, 1, 0, 1.5f, BLACK, WHITE, 1}, 1, 1.5f, 0).x;
        const float f3 = faceBSDF(-vd, ld, UP, UP, {WHITE, BLACK, 0.3f, 1, 0, 1.5f, BLACK, WHITE, 1}, 1, 1.5f, 0).x;
        const bool bad = !(low >= 0.999f && high <= 1.001f && fabs(f2 / 0.002342 - 1) <= 0.1 && fabs(f3 / 0.009654 - 1) <= 0.1);
        printf("white metal normalWeights F in [%.5f, %.5f], 7/20 deg r=0.2 %.6f (due 0.002342), r=0.3 %.6f (due 0.009654)%s\n",
            low, high, f2, f3, bad ? "  FAILED" : "");
        failed |= bad;
    }
    for (const float r : WIDTHS) for (const float a : {0.5f, 1.0f}) {
        Material metal = {WHITE, BLACK, r, 1, 0, 1.5f, BLACK, WHITE, 1};
        metal.anisotropy = a, metal.tangent = V(1, 0, 0);
        failed |= evenRow("white brushed metal", metal);
    }
    {
        // A rough diffuse of no gloss: its BSDF that of Portsmouth, Kutz and Hill 2024 (eq. 15 to 20) in doubles and
        // alike from both sides, its integral and its samples' mean the albedo they give, white's 1 toward every view, no
        // more, of one light too; under a gloss, and a sheen over it, white returns at most what a smooth
        // diffuse does and 0.025 less, whatever the gloss' index, and under the gloss it is as many times the smooth one's BSDF from both sides
        const Vector<float, 3> COLOR(1, 0.5f, 0.1f), up(0, 0, 1);
        for (const float r : {0.0f, 0.1f, 0.5f, 1.0f}) for (const float mu : {1.0f, 0.5f, 0.1f, 0.01f}) {
            Material rough = {COLOR, ZERO, 1, 0, 0, 1, ZERO, ONE, 1};
            const Material glossy = {ONE, ZERO, 0.3f, 0, 0, 1.5f, ZERO, ONE, 1};
            Material over[4] = {glossy, glossy, glossy, glossy};
            for (int k = 0; k < 4; k++) {
                over[k].diffuse_roughness = k & 1 ? r : 0;  // Of each two the smooth first, then the sheened
                if (k < 2) continue;
                over[k].sheen = Vector<float, 3>(0.5f, 0.5f, 0.5f), over[k].sheen_roughness = 0.5f;
            }
            rough.diffuse_roughness = r;
            const Vector<float, 3> v(sqrtf(1 - mu * mu), 0, mu);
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
            const bool ok = off < 1e-4 && swapped < 1e-3 && worst < 5e-3
                && sum[0] < 1 + 5e-4 && under[1] - under[0] < 5e-4 && under[1] - under[0] > -0.025
                && under[3] - under[2] < 5e-4 && under[3] - under[2] > -0.025;
            failed |= !ok;
            printf("diffuse roughness %g at cosine %g: returns %.4f, %.4f, %.4f, off its form by %.2g, swapped %.2g, "
                "its albedo %.2g; under a gloss %.4f, smooth %.4f, sheened %.4f, smooth %.4f, its reflections among them%s\n", r, mu, sum[0], sum[1],
                sum[2], off, swapped, worst, under[1], under[0], under[3], under[2], ok ? "" : "  FAILED");
        }
        // White of roughness 1 less the smooth one, less the bare one's excess, 0 over the hemisphere, which steadies it
        double most = -1, least = 1;
        for (const float index : {1.2f, 1.5f, 2.0f}) for (const float gloss : {0.1f, 0.4f, 1.0f})
            for (const float sheen : {0.0f, 0.3f, 1.0f}) for (const float mu : {1.0f, 0.6f, 0.2f, 0.02f}) {
            Material smooth = {ONE, ZERO, gloss, 0, 0, index, ZERO, ONE, 1}, bare = {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1};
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
        printf("rough white under 27 mixes of layers: %+.4f to %+.4f of a smooth one's%s\n", least, most,
            most < 1e-3 && least > -0.04 ? "" : "  FAILED");
        for (const float r : {0.1f, 0.5f, 1.0f}) {
            Material rough = {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1};
            rough.diffuse_roughness = r;
            for (const float c : LIGHTS) failed |= lightRow("white rough diffuse", rough, 1, c, 0, true);
            // A white leaf that reflects 0.4 and passes 0.6 returns all to both sides, its light sent on between facets whole too
            Material leaf = rough;
            leaf.albedo = Vector<float, 3>(0.4f, 0.4f, 0.4f), leaf.translucent = Vector<float, 3>(0.6f, 0.6f, 0.6f);
            for (const float c : LIGHTS) failed |= lightRow("white rough leaf", leaf, 1, c, 0, true, true);
        }
    }
    // Uncoated translucent under gloss, sheen, and velvet: reciprocal between opposite sides, sampled as evaluated, white returns 1
    {
        struct TransCase { const char* name; float ior, r, aniso, sheen, sr, velvet; double rest; };
        const TransCase CASES[] = {
            {"translucent under gloss", 1.5f, 0.3f, 0, 0, 0.5f, 0, FIT_REST},
            {"translucent under brushed gloss", 1.5f, 0.3f, 0.8f, 0, 0.5f, 0, ACROSS_REST},
            {"translucent under sheen", 1.0f, 1.0f, 0, 1, 0.3f, 0, FIT_REST},
            {"translucent under velvet", 1.0f, 1.0f, 0, 1, 0.3f, 1, FIT_REST},
            {"translucent under gloss+sheen", 1.5f, 0.3f, 0, 1, 0.3f, 0, FIT_REST},
            {"translucent under gloss+velvet", 1.5f, 0.3f, 0, 1, 0.3f, 1, FIT_REST},
        };
        const V v_steep(sqrtf(1 - 0.9f * 0.9f), 0, 0.9f), l_graze(sqrtf(1 - 0.05f * 0.05f), 0, -0.05f);
        for (const TransCase& tc : CASES) {
            Material m = {V(0.4f), BLACK, tc.r, 0, 0, tc.ior, BLACK, WHITE, 1, V(0.6f),
                tc.sheen > 0 ? WHITE : BLACK, tc.sr, tc.aniso, 0, V(1, 0, 0), tc.velvet};
            double fwd = 0, rev = 0, worst = 0;
            const int N = tc.ior > 1 ? 65536 : 1;
            for (int i = 0; i < N; i++) {
                fwd += faceBSDF(-v_steep, l_graze, UP, UP, m, 1, tc.ior, hash(i)).x / (-l_graze.z) / N;
                rev += faceBSDF(-l_graze, v_steep, UP, UP, m, 1, tc.ior, hash(i)).x / v_steep.z / N;
            }
            for (unsigned i = 0; i < 16384; i++) {
                const SampleBSDF s = sampleBSDF(-v_steep, UP, m, 1, tc.ior, hash(i), Vector<float, 2>(0, 0));
                if (s.pdf > 0 && s.throughput.x > 0) {
                    const SampleBSDF c = towardLobe(-v_steep, s.unit_direction, UP, m, 1, tc.ior, s.lobe, hash(i));
                    worst = fmax(worst, fmax(fabs(c.pdf / s.pdf - 1), fabs(c.throughput.x / s.throughput.x - 1)));
                }
            }
            const double ratio = fwd / rev;
            const double tol = tc.ior > 1 ? (tc.sheen > 0 ? 0.05 : 0.02) : 1e-4;
            const bool bad = !(fabs(ratio - 1) <= tol && worst <= 1e-4);
            printf("%s reciprocity: fwd/rev %.4f (%.5f vs %.5f), worst mismatch %.2g%s\n",
                tc.name, ratio, fwd, rev, worst, verdict(bad));
            failed |= bad;
            for (const float c : {1.0f, 0.05f})
                failed |= lightRow(tc.name, m, tc.r, c, 0, true, true, false, tc.rest);
        }
    }
    // FK #317: rough thin-walled glass at IOR 1.0 must pass straight through, matching occluderTransmittance
    {
        const V in_ob = V(0.5f, 0.0f, -0.8660254f), off_dir = V(-0.5f, 0.3f, -0.8124038f);
        struct Thin1Case { const char* name; float aniso, metal; };
        const Thin1Case CASES[] = {{"thinRound ior=1", 0.0f, 0.0f}, {"thinBrushed ior=1", 0.8f, 0.0f}, {"thinBrushed+metal ior=1", 0.8f, 0.5f}};
        for (const Thin1Case& tc : CASES) {
            Material m = {V(0.64f, 0.81f, 0.49f), BLACK, 0.5f, tc.metal, 1.0f, 1.0f, BLACK, WHITE, 1, BLACK, BLACK, 0.5f, tc.aniso, 0, V(1, 0, 0)};
            m.dispersion = -1.0f;
            const V occ = occluderTransmittance(in_ob, UP, m, 1.0f);
            double max_defl = 0, max_pdf = 0, max_off = 0, sum_x = 0;
            for (unsigned i = 0; i < 4096; i++) {
                const unsigned s = hash(i);
                const SampleBSDF sp = sampleBSDF(in_ob, UP, m, 1.0f, 1.0f, s, Vector<float, 2>(0, 0));
                if (sp.lobe == 1u) {
                    const double d = sp.unit_direction.x * in_ob.x + sp.unit_direction.y * in_ob.y + sp.unit_direction.z * in_ob.z;
                    max_defl = fmax(max_defl, acos(fmin(fmax(d, -1.0), 1.0)) * 57.29578);
                    max_pdf = fmax(max_pdf, fabs(double(sp.pdf)));
                    sum_x += sp.throughput.x / 4096;
                }
                max_off = fmax(max_off, double(faceBSDF(in_ob, off_dir, UP, UP, m, 1.0f, 1.0f, s).x));
            }
            const bool bad = !(max_defl < 1e-3 && max_pdf == 0.0 && max_off == 0.0 && fabs(sum_x - occ.x) < 0.02);
            printf("%s: occ %.4f, mean %.4f, maxDefl %.2f deg, maxPdf %.3g, offBSDF %.3g%s\n",
                tc.name, occ.x, sum_x, max_defl, max_pdf, max_off, verdict(bad));
            failed |= bad;
        }
    }
    {   // FK #318: HDR sheen (> 1) keeps BSDF, metalUnder, emissionPass, occluderTransmittance finite & non-negative, and preserves un-sheened base PDFs
        const V v1(sqrtf(1 - 0.9f * 0.9f), 0, 0.9f), l1(sqrtf(1 - 0.2f * 0.2f), 0, 0.2f);
        const V v2(sqrtf(1 - 0.5f * 0.5f), 0, 0.5f), l2(sqrtf(1 - 0.6f * 0.6f), 0, 0.6f);
        bool bad = false; double min_v = 1e9, max_v = -1e9;
        for (const float vel : {0.0f, 1.0f}) for (const V sh : {V(3, 0, 0), V(5, 0, 0), V(10, 0, 0), V(20, 0, 0), V(5, 5, 5)}) {
            const bool gb_free = sh.y == 0 && sh.z == 0;
            for (const float met : {0.0f, 1.0f}) {
                Material m = {WHITE, BLACK, 0.5f, met, 0, 1.5f, BLACK, WHITE, 1, BLACK, sh, 0.5f, 0, 0, V(1, 0, 0), vel};
                for (int pair = 0; pair < 2; pair++) {
                    const V vi = pair ? v2 : v1, lo = pair ? l2 : l1;
                    FixedArray<V, 6> t; FixedArray<float, 6> p;
                    BSDF(-vi, lo, UP, m, 1, 1.5f, false, drawFacets(-vi, UP, m, 7), 7, &t, &p);
                    for (int k = 0; k < 6; k++) if (p[k] > 0) for (int c = 0; c < 3; c++) {
                        const double val = t[k][c] * p[k];
                        min_v = fmin(min_v, val); max_v = fmax(max_v, val);
                        if (!std::isfinite(val) || val < 0 || val > 100) bad = true;
                    }
                    if (met == 0 && gb_free && !(p[0] > 0)) bad = true;
                    const SampleBSDF s = sampleBSDF(-vi, UP, m, 1, 1.5f, 7, Vector<float, 2>(0, 0));
                    for (int c = 0; c < 3; c++) if (!std::isfinite(s.throughput[c]) || s.throughput[c] < 0) bad = true;
                }
                const V ep = emissionPass(v2, UP, m);
                Material g1 = {WHITE, BLACK, 0, 0, 1, 1, BLACK, WHITE, 1, BLACK, sh, 0.5f, 0, 0, V(1, 0, 0), vel};
                const V oc = occluderTransmittance(-v2, UP, g1, 1);
                for (int c = 0; c < 3; c++) {
                    if (!std::isfinite(ep[c]) || ep[c] < 0 || ep[c] > 1 || !std::isfinite(oc[c]) || oc[c] < 0 || oc[c] > 1) bad = true;
                }
            }
        }
        const float mu = 0.2077f;
        const V vm(sqrtf(1 - mu * mu), 0, mu);
        Material mh = {WHITE, BLACK, 0.5f, 0, 0, 1.5f, BLACK, WHITE, 1, BLACK, V(5, 0, 0), 0.5f, 0, 0, V(1, 0, 0), 1};
        double max_b = 0;
        for (int i = 0; i < 4096; i++) {
            const SampleBSDF s = sampleBSDF(-vm, UP, mh, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
            if (!std::isfinite(s.throughput.z) || s.throughput.z < 0) bad = true;
            max_b = fmax(max_b, double(s.throughput.z));
        }
        if (!(max_b > 0 && max_b < 25)) bad = true;
        for (const V lsh : {V(1, 0, 0), V(1, 1, 1)}) {
            Material ml = {WHITE, BLACK, 0.5f, 0, 0, 1.5f, BLACK, WHITE, 1, BLACK, lsh, 0.5f, 0, 0, V(1, 0, 0), 1};
            const Facets f = drawFacets(-vm, UP, ml, 7);
            const SheenProfile sp = sheenProfile(vm, UP, ml);
            const Weights w = lobeWeights(-vm, vm, UP, f, f.h, anisotropicFrame(ml, UP), sp, ml, 1, 1.5f);
            if (w.p_sheen_velvet != rgb_to_greyscale(lsh) * sp.albedo) bad = true;
        }
        failed |= bad;
        printf("hdr sheen non-negative: range [%.4f, %.4f], velvet mu=0.2077 max_b %.3f%s\n", min_v, max_v, max_b, verdict(bad));
    }
    {   // FK #314: subunit base IOR (< 1.0) keeps front-side layering, reciprocity, furnace, and positive spectral domain
        struct SubCase { const char* name; float r, met, sheen, spec, c2; };
        for (const SubCase sc : {SubCase{"plastic r=0.3", 0.3f, 0, 0, 1, 0.2f}, {"plastic r=0.5", 0.5f, 0, 0, 1, 0.2f},
                 {"sheen opaque", 0.3f, 0, 1, 1, 0.2f}, {"met=0.5 sheen", 0.3f, 0.5f, 1, 1, 0.2f},
                 {"spec=0 r=0.3", 0.3f, 0, 0, 0, 0.2f}, {"low r=0.01", 0.01f, 0, 0, 1, 0.866f}}) {
            const V v1(sqrtf(1 - 0.9f * 0.9f), 0, 0.9f), v2(sqrtf(1 - sc.c2 * sc.c2), 0, sc.c2);
            Material m = {WHITE, BLACK, sc.r, sc.met, 0, 0.5f, BLACK, WHITE, sc.spec, BLACK, sc.sheen > 0 ? WHITE : BLACK, 0.5f};
            double f12 = 0, f21 = 0, furn1 = 0, furn2 = 0;
            for (unsigned i = 0; i < (1u << 16); i++) {
                f12 += faceBSDF(-v1, v2, UP, UP, m, 1, 0.5f, hash(i)).x / sc.c2 / (1 << 16);
                f21 += faceBSDF(-v2, v1, UP, UP, m, 1, 0.5f, hash(i)).x / 0.9f / (1 << 16);
                furn1 += sampleBSDF(-v1, UP, m, 1, 0.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 16);
                furn2 += sampleBSDF(-v2, UP, m, 1, 0.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 16);
            }
            const double ratio = f12 / f21; const bool bad = !(fabs(ratio - 1) <= 0.02 && fabs(furn1 - 1) <= 0.02 && fabs(furn2 - 1) <= 0.02);
            failed |= bad; printf("subunit ior=0.5 %s: ratio %.4f, furn (%.4f, %.4f)%s\n", sc.name, ratio, furn1, furn2, verdict(bad));
        }
        for (const float ior : {0.0f, 1e-8f}) {
            Material m = {WHITE, BLACK, 0.3f, 0, 0, ior, BLACK, WHITE, 1, BLACK, BLACK, 0.5f, 0.8f, 0, V(1, 0, 0)};
            const V v1(sqrtf(1 - 0.8f * 0.8f), 0, 0.8f), v2(sqrtf(1 - 0.3f * 0.3f), 0, 0.3f);
            double furn = 0; bool ok = std::isfinite(faceBSDF(-v1, v2, UP, UP, m, 1, ior, 7).x);
            for (unsigned i = 0; i < (1u << 14); i++) { const float t = sampleBSDF(-v1, UP, m, 1, ior, hash(i), Vector<float, 2>(0, 0)).throughput.x; ok &= std::isfinite(t); furn += t / (1 << 14); }
            const bool bad = !(ok && fabs(furn - 1) <= 0.02); failed |= bad; printf("subunit tiny ior=%g aniso=0.8 r=0.3: furn %.4f%s\n", ior, furn, verdict(bad));
        }
        float min_n = 1e9f, max_n = -1e9f;
        for (int i = 0; i <= 80; i++) { const float n = dispersedIor(0.5f, 1.43f, 0.38f + 0.005f * i); min_n = fminf(min_n, n); max_n = fmaxf(max_n, n); }
        const bool bad_d = !(min_n > 0.0f && max_n <= 1.0f && std::isfinite(min_n) && std::isfinite(max_n)); failed |= bad_d;
        printf("subunit dispersedIor(0.5, 1.43): [%.6f, %.4f]%s\n", min_n, max_n, verdict(bad_d));
    }
    {   // FK #315: exterior sheen on thick glass gates internal sheen and keeps refraction reciprocity + white furnace
        const V wa(sqrtf(1 - 0.25f * 0.25f), 0, 0.25f), wg0(-sqrtf(1 - 0.85f * 0.85f), 0, -0.85f);
        const float sg = sqrtf(1 - 0.25f * 0.25f) / 1.5f; const V ws(-sg, 0, -sqrtf(1 - sg * sg));
        for (const float r : {0.0f, 0.3f, 0.6f, 1.0f}) {
            Material m = {WHITE, BLACK, r, 0, 1, 1.5f, BLACK, WHITE, 1, BLACK, WHITE, 0.5f};
            double f12 = 0, f21 = 0, a12 = 0, a21 = 0, fa = 0, fi = 0; int sh_in = 0;
            const unsigned N = 1u << 14; const V wg = r == 0 ? ws : wg0;
            for (unsigned i = 0; i < N; i++) {
                const uint32_t h = hash(i);
                const SampleBSDF ca = sampleBSDF(-wa, UP, m, 1, 1.5f, h, Vector<float, 2>(0, 0));
                const SampleBSDF ci = sampleBSDF(-wg, UP, m, 1.5f, 1, h, Vector<float, 2>(0, 0));
                fa += ca.throughput.x / N; fi += ci.throughput.x / N; sh_in += ci.lobe == 4u;
                if (r == 0) { if (ca.refracted) f12 += ca.throughput.x / N; if (ci.refracted) f21 += ci.throughput.x / N; }
                else {
                    const V b12 = faceBSDF(-wa, wg, UP, UP, m, 1, 1.5f, h), b21 = faceBSDF(-wg, wa, UP, UP, m, 1.5f, 1, h);
                    const V g12 = glassToward(-wa, wg, UP, m, 1, 1.5f, true, drawFacets(-wa, UP, m, h), h, 1, false, false);
                    const V g21 = glassToward(-wg, wa, UP, m, 1.5f, 1, true, drawFacets(-wg, UP, m, h), h, 1, false, false);
                    f12 += b12.x / fabsf(wg.z) / N; f21 += b21.x / fabsf(wa.z) / N;
                    a12 += (b12.x + g12.x) / fabsf(wg.z) / N; a21 += (b21.x + g21.x) / fabsf(wa.z) / N;
                }
            }
            const double r1 = r == 0 ? f12 / f21 : f12 / (f21 * 2.25), ra = r == 0 ? r1 : a12 / (a21 * 2.25);
            const bool bad = !(sh_in == 0 && fabs(r1 - 1) <= 0.02 && fabs(ra - 1) <= 0.06 && fabs(fa - 1) <= 0.02 && fabs(fi - 1) <= 0.02);
            failed |= bad;
            printf("thick glass+sheen r=%g: 1b %.4f, all %.4f, furn (%.4f, %.4f), inside sheen %d/%u%s\n", r, r1, ra, fa, fi, sh_in, N, verdict(bad));
        }
        for (const float r : {0.6f, 1.0f}) for (const float c : {0.05f, 0.4f}) {
            Material m1 = {WHITE, BLACK, r, 0, 1, 1.0f, BLACK, WHITE, 1, BLACK, WHITE, 0.5f};
            const V vb(sqrtf(1 - c * c), 0, -c);
            double f = 0; for (unsigned i = 0; i < (1u << 14); i++) f += sampleBSDF(-vb, UP, m1, 1, 1, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 14);
            const bool bad = !(fabs(f - 1) <= 0.02); failed |= bad;
            printf("ior=1 sheen behind r=%g c=%g: furn %.4f%s\n", r, c, f, verdict(bad));
        }
        Material m_lo = {WHITE, BLACK, 0.1f, 0, 1, 1.5f, BLACK, WHITE, 1, BLACK, WHITE, 0.5f};
        const float ask = bouncesAsked(m_lo, 1.5f, 1, 0.95f);
        const bool bad_a = !(ask == 1.0f); failed |= bad_a;
        printf("thick glass+sheen r=0.1 bouncesAsked: %.4f%s\n", ask, verdict(bad_a));
    }
    // FK #316: rotated anisotropic frame must stay side-invariant across front/back refraction and translucency
    {
        const V v_gl(0.4f, 0.4f, 0.8246211f), l_gl(-0.15f, -0.15f, -0.9772410f);
        const V v_ob(0.4949747f, 0.4949747f, 0.7141428f), l_ob(0.2f, 0.2f, -0.9591663f);
        const V v_tr(0.55f, 0.55f, 0.6284903f), l_tr(0.68f, 0.68f, -0.2742262f);
        for (const float rot : {0.0f, 0.125f}) {
            // Thick rough anisotropic glass: f(v->l)/eta_o^2 == f(l->v)/eta_i^2
            Material g = {ONE, ZERO, 0.5f, 0, 1, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0.9f, rot, V(1, 0, 0)};
            double fwd = 0, rev = 0;
            for (int i = 0; i < 16384; i++) {
                const unsigned s = hash(i);
                const auto ev = [&](V a, V b, float ei, float eo) {
                    return faceBSDF(-a, b, UP, UP, g, ei, eo, s).x
                        + glassToward(-a, b, UP, g, ei, eo, true, drawFacets(-a, UP, g, s), s, 1, false, false).x;
                };
                fwd += ev(v_gl, l_gl, 1, 1.5f) / (-l_gl.z * 1.5f * 1.5f) / 16384;
                rev += ev(l_gl, v_gl, 1.5f, 1) / (v_gl.z) / 16384;
            }
            double ratio = fwd / fmax(rev, 1e-12);
            bool bad = !(fabs(ratio - 1) <= 0.04);
            printf("aniso glass rot=%g reciprocity: fwd/rev %.4f (%.5f vs %.5f)%s\n", rot, ratio, fwd, rev, verdict(bad));
            failed |= bad;
            // thinBrushed anisotropic glass
            Material t = {ONE, ZERO, 0.5f, 0, 1, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0.8f, rot, V(1, 0, 0)};
            t.dispersion = -1;
            fwd = rev = 0;
            for (int i = 0; i < 16384; i++) {
                const unsigned s = hash(i);
                const auto ev = [&](V a, V b) {
                    return faceBSDF(-a, b, UP, UP, t, 1, 1.5f, s).x
                        + glassToward(-a, b, UP, t, 1, 1.5f, true, drawFacets(-a, UP, t, s), s, 1, false, false).x;
                };
                fwd += ev(v_ob, l_ob) / (-l_ob.z) / 16384;
                rev += ev(l_ob, v_ob) / (v_ob.z) / 16384;
            }
            ratio = fwd / fmax(rev, 1e-12);
            bad = !(fabs(ratio - 1) <= 0.04);
            printf("thinBrushed rot=%g reciprocity: fwd/rev %.4f (%.5f vs %.5f)%s\n", rot, ratio, fwd, rev, verdict(bad));
            failed |= bad;
            // Translucent under rotated brushed gloss (exercises layersLightSlow on back faces)
            Material leaf = {V(0.4f), BLACK, 0.3f, 0, 0, 1.5f, BLACK, WHITE, 1, V(0.6f), BLACK, 0.5f, 0.8f, rot, V(1, 0, 0)};
            fwd = rev = 0;
            for (int i = 0; i < 16384; i++) {
                fwd += faceBSDF(-v_tr, l_tr, UP, UP, leaf, 1, 1.5f, hash(i)).x / (-l_tr.z) / 16384;
                rev += faceBSDF(-l_tr, v_tr, UP, UP, leaf, 1, 1.5f, hash(i)).x / (v_tr.z) / 16384;
            }
            ratio = fwd / fmax(rev, 1e-12);
            bad = !(fabs(ratio - 1) <= 0.03);
            printf("translucent brushed rot=%g reciprocity: fwd/rev %.4f (%.5f vs %.5f)%s\n", rot, ratio, fwd, rev, verdict(bad));
            failed |= bad;
        }
    }
    {   // FK #328: roughDiffuse under TIR (subunit IOR and coat_ior > base_ior) must stay non-negative, firefly-free, reciprocal, and energy-conserving
        struct TirCase { const char* name; float r, ei, eo, dr; double max_thr; };
        const TirCase CASES[] = {
            {"r=0.1 ior=0.10 dr=0.5", 0.1f, 1.0f, 0.10f, 0.5f, 35.0},
            {"r=0.1 ior=0.20 dr=1.0", 0.1f, 1.0f, 0.20f, 1.0f, 35.0},
            {"r=0.1 ior=0.35 dr=1.0", 0.1f, 1.0f, 0.35f, 1.0f, 20.0},
            {"r=0.1 ior=0.50 dr=1.0", 0.1f, 1.0f, 0.50f, 1.0f, 15.0},
            {"r=0.3 ior=0.15 dr=1.0", 0.3f, 1.0f, 0.15f, 1.0f, 55.0},
            {"r=0.3 ior=0.20 dr=1.0", 0.3f, 1.0f, 0.20f, 1.0f, 50.0},
            {"r=0.3 ior=0.50 dr=1.0", 0.3f, 1.0f, 0.50f, 1.0f, 15.0},
            {"coat 2.0->1.05 r=0.1",  0.1f, 2.0f, 1.05f, 1.0f, 15.0},
            {"coat 2.5->1.02 r=0.1",  0.1f, 2.5f, 1.02f, 1.0f, 20.0},
            {"ctrl ior=1.50 r=0.3",   0.3f, 1.0f, 1.50f, 1.0f, 15.0},
        };
        for (const TirCase& tc : CASES) {
            Material m = {WHITE, BLACK, tc.r, 0, 0, tc.eo, BLACK, WHITE, 1, BLACK, BLACK, 0.5f};
            m.diffuse_roughness = tc.dr;
            double e95 = 0, e15 = 0; float min_t = 1e9f, max_t = -1e9f; int neg = 0;
            const unsigned N = 1u << 14;
            for (int k = 0; k < 2; k++) {
                const float mu = k == 0 ? 0.95f : 0.15f;
                const V v(sqrtf(1 - mu * mu), 0, mu);
                double s = 0;
                for (unsigned i = 0; i < N; i++) {
                    const float t = sampleBSDF(-v, UP, m, tc.ei, tc.eo, hash(i + 1 + k * 99991u), Vector<float, 2>(0, 0)).throughput.x;
                    s += t / N; min_t = fminf(min_t, t); max_t = fmaxf(max_t, t); neg += !(t >= 0.0f);
                }
                if (k == 0) e95 = s; else e15 = s;
            }
            const V v1(sqrtf(1 - 0.98f * 0.98f), 0, 0.98f), v2(sqrtf(1 - 0.85f * 0.85f), 0, 0.85f);
            Material m0 = m; m0.diffuse_roughness = 0.0f;
            const SampleBSDF t12 = towardLobe(-v1, v2, UP, m, tc.ei, tc.eo, 0, 0), s12 = towardLobe(-v1, v2, UP, m0, tc.ei, tc.eo, 0, 0);
            const SampleBSDF t21 = towardLobe(-v2, v1, UP, m, tc.ei, tc.eo, 0, 0), s21 = towardLobe(-v2, v1, UP, m0, tc.ei, tc.eo, 0, 0);
            const double ratio = (s12.throughput.x > 0 && s21.throughput.x > 0) ? (t12.throughput.x / s12.throughput.x) / (t21.throughput.x / s21.throughput.x) : 1.0;
            const bool bad = !(neg == 0 && min_t >= 0.0f && max_t <= tc.max_thr && fabs(e95 - 1) <= 0.04 && fabs(e15 - 1) <= 0.04 && fabs(ratio - 1) <= 1e-4);
            failed |= bad;
            printf("tir roughDiffuse %s: E(0.95)=%.4f E(0.15)=%.4f [%.3f,%.2f] neg=%d rec=%.5f%s\n",
                tc.name, e95, e15, min_t, max_t, neg, ratio, verdict(bad));
        }
        // HDR sheen under eta_i <= eta_o must also stay strictly non-negative (roughExcess floor)
        Material mh = {WHITE, BLACK, 0.3f, 0, 0, 1.5f, BLACK, WHITE, 1, BLACK, V(10, 10, 10), 0.5f};
        mh.diffuse_roughness = 1.0f;
        float min_h = 1e9f; int neg_h = 0;
        const V vg(sqrtf(1 - 0.15f * 0.15f), 0, 0.15f);
        for (unsigned i = 0; i < 4096; i++) {
            const float t = sampleBSDF(-vg, UP, mh, 1.0f, 1.5f, hash(i + 1), Vector<float, 2>(0, 0)).throughput.x;
            min_h = fminf(min_h, t); neg_h += !(t >= 0.0f);
        }
        const bool bad_h = !(neg_h == 0 && min_h >= 0.0f && std::isfinite(min_h));
        failed |= bad_h;
        printf("tir roughDiffuse hdr-sheen=10: min=%.4f neg=%d%s\n", min_h, neg_h, verdict(bad_h));
    }
    // #506 thin film: smooth dielectric & metal vs Cycles section 3 within 0.003, glass reciprocity <= 1e-5, F + T = 1
    {
        struct Row { int metal; float nm, ior, deg, r, g, b; };
        const Row FILM[] = {
            {0, 200, 1.33f, 0, .0328f, .0404f, .0292f}, {0, 200, 1.33f, 45, .0261f, .0409f, .0509f}, {0, 200, 1.33f, 75, .1747f, .1969f, .2360f},
            {0, 200, 2.0f, 0, .1419f, .2106f, .1093f}, {0, 400, 1.33f, 0, .0178f, .0401f, .0129f}, {0, 400, 2.0f, 45, .2428f, .1244f, .1578f},
            {0, 600, 1.33f, 75, .2208f, .2533f, .1776f}, {0, 600, 2.0f, 0, .0634f, .1510f, .1370f},
            {1, 200, 1.33f, 0, .7978f, .5092f, .0935f}, {1, 200, 2.0f, 45, .6983f, .1182f, .3657f}, {1, 400, 1.33f, 75, .9005f, .4060f, .2512f},
            {1, 400, 2.0f, 0, .6597f, .4773f, .2331f}, {1, 600, 1.33f, 45, .7489f, .3520f, .2045f}, {1, 600, 2.0f, 75, .6277f, .5204f, .3726f}};
        double worst = 0, glass_diff = 0, energy_err = 0;
        for (const Row& tc : FILM) {
            Material m = {tc.metal ? V(0.8f, 0.5f, 0.2f) : BLACK, BLACK, 0, float(tc.metal), 0, 1.5f, BLACK, WHITE, 1};
            m.film = tc.nm, m.film_ior = tc.ior;
            const float rad = tc.deg * float(PI / 180), c = cosf(rad), s = sinf(rad);
            const V f = normalWeights(V(-s, 0, -c), UP, m, 1.0f, 1.5f).F;
            worst = fmax(worst, fmax(fabs(f.x - tc.r), fmax(fabs(f.y - tc.g), fabs(f.z - tc.b))));
        }
        for (const float nm : {200.0f, 400.0f, 600.0f}) for (const float ior : {1.33f, 2.0f}) for (const float deg : {0.0f, 30.0f}) {
            Material g = {WHITE, BLACK, 0, 0, 1, 1.5f, BLACK, WHITE, 1}; g.film = nm, g.film_ior = ior;
            const float si = sinf(deg * float(PI / 180)), ci = cosf(deg * float(PI / 180)), so = si * 1.5f, co = sqrtf(1 - so * so);
            const Weights out = normalWeights(V(-so, 0, -co), UP, g, 1.0f, 1.5f), in = normalWeights(V(-si, 0, -ci), UP, g, 1.5f, 1.0f);
            for (int k = 0; k < 3; k++) {
                glass_diff = fmax(glass_diff, fabs(out.F[k] - in.F[k]));
                energy_err = fmax(energy_err, fmax(fabs(out.F[k] + out.refract_weight[k] - 1), fabs(in.F[k] + in.refract_weight[k] - 1)));
            }
        }
        const bool bad = !(worst <= 0.003 && glass_diff <= 1e-5 && energy_err <= 1e-5);
        printf("thin film: worst %.5f, glass side diff %.2g, F+T err %.2g%s\n", worst, glass_diff, energy_err, verdict(bad));
        failed |= bad;
    }
    failed |= cornerNaNs();
    return failed;
}
