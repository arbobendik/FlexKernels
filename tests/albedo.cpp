#include <stdio.h>
#include <math.h>
#include <initializer_list>
#include "pathtracer.cpp"
#include "terms.h"

int main() {
    const float COSINES[] = {1, 0.5f, 0.2f};
    const Vector<float, 3> ZERO(0, 0, 0), ONE(1, 1, 1);
    const Material MATERIALS[] = {{ONE, ZERO, 0.5f, 1, 0, 1.5f, ZERO, ONE, 1}, {ONE, ZERO, 0.2f, 0, 0, 1.5f, ZERO, ONE, 1},
        {ONE, ZERO, 1, 0, 0, 1.5f, ZERO, ONE, 1}, {Vector<float, 3>(0.5f, 0.5f, 0.5f), ZERO, 0.2f, 1, 1, 1.5f, ZERO, ONE, 1}};
    // White returns 1, a metal's bounce by what it loses, too; grey metal at r 0.2: the mean of F_s(v.h) * G1(l) over
    // GGX's visible normals with its rebounces, rising toward grazing
    const float ALBEDOS[][3] = {{1, 1, 1}, {1, 1, 1}, {1, 1, 1},
        {0.4992f, 0.5139f, 0.6379f}};
    int failed = 0;
    for (int m = 0; m < 4; m++) for (int k = 0; k < 3; k++) {
        double sum = 0;
        const Vector<float, 3> in_dir(sqrtf(1 - COSINES[k] * COSINES[k]), 0, -COSINES[k]), n(0, 0, 1);
        for (unsigned i = 0; i < 1u << 18; i++)
            sum += sampleBSDF(in_dir, n, MATERIALS[m], 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x;
        const bool bad = fabs(sum / (1 << 18) - ALBEDOS[m][k]) > 0.01;
        printf("albedo of material %d at cosine %g: %.4f, exact %.4f%s\n", m, COSINES[k], sum / (1 << 18), ALBEDOS[m][k], bad ? "  FAILED" : "");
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
        printf("specular %d: %.4f %.4f %.4f\n", m, sum[0], sum[1], sum[2]);
        for (int c = 0; c < 3; c++) failed |= m < 3 ? fabs(sum[c] - REFLECTED[m][c]) > 0.002f
            : sum[c] > 1.002f || (m > 3 && sum[c] < 0.99f);
    }
    // The lobes' albedos seen straight on: a white dielectric's reflection F0 = 0.04, its diffuse the 0.96 left
    const Weights seen = normalWeights(normal, n, MATERIALS[2], 1, 1.5f);
    printf("normal weights: F %.4f, diffuse %.4f\n", seen.F.x, seen.diffuse_weight.x);
    failed |= fabs(seen.F.x - 0.04f) > 1e-4f || fabs(seen.diffuse_weight.x - 0.96f) > 1e-4f;
    const Material TRANSLUCENT[] = {{ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ONE},
        {Vector<float, 3>(0.5f, 0.5f, 0.5f), ZERO, 1, 0, 0, 1, ZERO, ONE, 1, Vector<float, 3>(0.5f, 0.5f, 0.5f)}};
    for (int m = 0; m < 2; m++) for (int k = 0; k < 3; k++) {
        double sum = 0, through = 0, worst = 0;
        const Vector<float, 3> in_dir(sqrtf(1 - COSINES[k] * COSINES[k]), 0, -COSINES[k]);
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, TRANSLUCENT[m], 1, 1, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF c = towardLobe(in_dir, s.unit_direction, n, TRANSLUCENT[m], 1, 1, 0u, hash(i));
            const float f = faceBSDF(in_dir, s.unit_direction, n, n, TRANSLUCENT[m], 1, 1, hash(i)).x;
            const float back = s.unit_direction.z < 0;
            sum += s.throughput.x, through += back * s.throughput.x;
            failed |= s.refracted != back || (m == 0 && !back);
            worst = fmax(worst, fmax(fabs(c.pdf / s.pdf - 1), fabs(f / (s.throughput.x * s.pdf) - 1)));
        }
        printf("translucent %d at cosine %g: %.4f, through %.4f, worst density or BSDF mismatch %.2g\n", m, COSINES[k],
            sum / (1 << 18), through / (1 << 18), worst);
        failed |= fabs(sum / (1 << 18) - 1) > 0.002f || fabs(through / (1 << 18) - (m ? 0.5f : 1)) > 0.01f || worst > 1e-5;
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
    printf("translucent tilted: worst bin off its density by %.2f of the tolerance\n", worst_bin);
    failed |= worst_bin > 1;
    const float ROUGHNESSES[] = {0.05f, 0.1f, 0.3f, 0.5f, 1}, VIEWS[] = {1, 0.5f, 0.2f, 0.02f};
    for (const float r : ROUGHNESSES) for (const float mu : VIEWS) {
        const Vector<float, 3> in_dir(sqrtf(1 - mu * mu), 0, -mu), v(-in_dir.x, 0, mu);
        const Material SHEEN[] = {{ZERO, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, r},
            {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1, ZERO, ONE, r}};
        // By quadrature: the sheen lobe alone, E / max(E_table, 1), and over white, at most 1 where E_table >= E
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
                worst = fmax(worst, fmax(fabs(c.pdf / w.pdf - 1), fabs(c.throughput.x / w.throughput.x - 1)));
        }
        // 4 standard errors of the sampled means
        const double se = 4 * sqrt(fmax(alone2 - alone * alone, 0) / (1 << 18)) + 0.002,
            over_se = 4 * sqrt(fmax(over2 - over * over, 0) / (1 << 18)) + 0.002;
        const bool bad = fabs(alone - albedo) > se || fabs(over - white) > over_se || white > 1.002 || white < 0.99
            || worst > 1e-5;
        printf("sheen %g at cosine %g: alone %.4f of %.4f, over white %.4f of %.4f, worst mismatch %.2g%s\n", r, mu,
            alone, albedo, over, white, worst, bad ? "  FAILED" : "");
        failed |= bad;
    }
    // White velvet: alone its albedo E, over a white diffuse at most what it receives within its mean's fit, 0.0004, sampled as connected and
    // evaluated, f(l, v) = f(v, l)
    const float VELVET_ROUGHNESSES[] = {0.01f, 0.03f, 0.1f, 0.3f, 0.6f, 1};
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
                worst = fmax(worst, fmax(fabs(c.pdf / w.pdf - 1), fabs(c.throughput.x / w.throughput.x - 1)));
        }
        // 4 standard errors of the sampled means
        const double se = 4 * sqrt(fmax(alone2 - alone * alone, 0) / (1 << 18)) + 0.002,
            over_se = 4 * sqrt(fmax(over2 - over * over, 0) / (1 << 18)) + 0.002;
        const bool bad = fabs(alone - albedo) > se || fabs(over - white) > over_se || white > 1.0005 || worst > 1e-5
            || asymmetry > 1e-3;
        printf("velvet %g at cosine %g: alone %.4f of %.4f, over white %.4f of %.4f, worst mismatch %.2g, asymmetry "
            "%.2g%s\n", r, mu, alone, albedo, over, white, worst, asymmetry, bad ? "  FAILED" : "");
        failed |= bad;
    }
    // Velvet's mean albedo over rings of view cosine and over the hemisphere, 2 * integral E(mu) * mu dmu, by midpoint
    // quadrature, against Blender's closure integrated apart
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
        for (int q = 0; q < 3; q++) off = fmax(off, fabs(ring[q] / weight[q] - RINGS[k][q]));
        off = fmax(off, fabs(hemisphere - RINGS[k][3]));
        printf("velvet %g rings %.5f %.5f %.5f, hemisphere %.5f, off by %.2g\n", RING_SIGMAS[k], ring[0] / weight[0],
            ring[1] / weight[1], ring[2] / weight[2], hemisphere, off);
        failed |= off > 1e-3;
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
        printf("anisotropic %g %g: D %.5f, visible normals %.5f %.5f %.5f %.5f %.5f %.5f\n", a[0], a[1], d, visible[0],
            visible[1], visible[2], visible[3], visible[4], visible[5]);
        failed |= fabs(d - 1) > 1e-3;
        for (const double x : visible) failed |= fabs(x - 1) > 1e-3;
    }
    const Vector<float, 3> X(1, 0, 0), COLORS[] = {RED, Vector<float, 3>(0, 0, 1)};
    const float ANISOTROPIES[] = {0.8f, -0.5f, 0.8f}, ROUGHNESS = 0.5f, ALPHA = ROUGHNESS * ROUGHNESS;
    const auto stretched = [&](int m, Vector<float, 3> albedo) {
        return Material{albedo, ZERO, ROUGHNESS, float(m < 2), float(m == 2), 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, ANISOTROPIES[m], 0.1f, X};
    };
    const auto unit = [&](Vector<float, 3> a) { const float l = sqrtf(dot(a, a)); return Vector<float, 3>(a.x / l, a.y / l, a.z / l); };
    const Vector<float, 3> T(cosf(0.2f * PI), sinf(0.2f * PI), 0), B(-T.y, T.x, 0);
    for (int m = 0; m < 3; m++) for (int k = 0; k < 6; k++) {
        const Material M = stretched(m, ONE);
        const float aspect = sqrtf(1 - 0.9f * fabsf(ANISOTROPIES[m])), ax = ANISOTROPIES[m] < 0 ? ALPHA * aspect : ALPHA / aspect,
            ay = ALPHA * ALPHA / ax, sine = sqrtf(1 - COSINES[k / 2] * COSINES[k / 2]);
        const auto D = [&](Vector<float, 3> h) { const float x = dot(h, T) / ax, y = dot(h, B) / ay; return 1 / (PI * ax * ay * powf(x * x + y * y + h.z * h.z, 2)); };
        const auto G1 = [&](Vector<float, 3> w) { return 2 * w.z / (w.z + sqrtf(powf(ax * dot(w, T), 2) + powf(ay * dot(w, B), 2) + w.z * w.z)); };
        // White metal's one bounce, and the rebounces' term beside it, per cosine
        const auto once = [&](Vector<float, 3> v, Vector<float, 3> l) { return D(unit(v + l)) * G1(v) * G1(l) / (4 * v.z * l.z); };
        const auto f = [&](Vector<float, 3> v, Vector<float, 3> l) { return faceBSDF(Vector<float, 3>(-v.x, -v.y, -v.z), l, n, n, M, 1, 1.5f, 0u).x / l.z; };
        const auto rebound = [&](Vector<float, 3> v, Vector<float, 3> l) { return f(v, l) - once(v, l); };
        const Vector<float, 3> in_dir(k % 2 ? 0 : sine, k % 2 ? sine : 0, -COSINES[k / 2]), v(-in_dir.x, -in_dir.y, -in_dir.z);
        double albedo = 0, sum = 0, squares = 0, colored[2][3] = {}, varied[2][3] = {}, worst = 0,
            integrated[2][3] = {};
        for (int i = 0; i < 1024; i++) for (int j = 0; j < 1024; j++) {
            const float t = (i + 0.5f) / 1024 * PI, phi = (j + 0.5f) / 1024 * 2 * PI;
            const Vector<float, 3> l(sinf(t) * cosf(phi), sinf(t) * sinf(phi), cosf(t));
            albedo += faceBSDF(in_dir, l, n, n, M, 1, 1.5f, 0u).x * sinf(t) * (PI / 1024) * (2 * PI / 1024);
            const unsigned seed = hash(i * 1024 + j);  // Glass bounces on what its facets mask
            if (m >= 2) albedo += glassToward(in_dir, l, n, M, 1, 1.5f, l.z < 0, drawFacets(in_dir, n, M, seed), seed, 1, false,
                false).x * sinf(t) * (PI / 1024) * (2 * PI / 1024);
            for (int r = 0; m < 2 && r < 2; r++) {
                const Vector<float, 3> f = faceBSDF(in_dir, l, n, n, stretched(m, COLORS[r]), 1, 1.5f, 0u);
                const double w = sinf(t) * (PI / 1024) * (2 * PI / 1024);
                integrated[r][0] += f.x * w, integrated[r][1] += f.y * w, integrated[r][2] += f.z * w;
            }
        }
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(in_dir, n, M, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
            const SampleBSDF c = towardLobe(in_dir, s.unit_direction, n, M, 1, 1.5f, s.lobe, hash(i));
            const Vector<float, 3> l = s.unit_direction;
            const float seen = faceBSDF(in_dir, l, n, n, M, 1, 1.5f, hash(i)).x;
            sum += s.throughput.x / (1 << 18), squares += s.throughput.x * s.throughput.x / (1 << 18);
            if (s.pdf > 0 && s.throughput.x > 0) worst = fmax(worst, fmax(fabs(c.pdf / s.pdf - 1),
                fabs((m < 2 ? c.throughput.x * c.pdf : seen) / (s.throughput.x * s.pdf) - 1)));
            // Alike from both sides, and the rebounds' term a product of one function of each
            if (m < 2 && s.throughput.x > 0) worst = fmax(worst, fmax(fabs(f(v, l) / f(l, v) - 1),
                fabs(rebound(v, l) - rebound(v, n) * rebound(n, l) / rebound(n, n)) / f(v, l)));
            for (int r = 0; m < 2 && r < 2; r++) {
                const Vector<float, 3> t = sampleBSDF(in_dir, n, stretched(m, COLORS[r]), 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput;
                for (int ch = 0; ch < 3; ch++) {
                    const double x = ch ? ch == 1 ? t.y : t.z : t.x;
                    colored[r][ch] += x / (1 << 18), varied[r][ch] += x * x / (1 << 18);
                }
            }
        }
        const double error = m < 2 ? 3 * sqrt(fmax(squares - sum * sum, 0) / (1 << 18)) : 0.005;
        // At most 1 at every view, metal's rebounces included within their fit
        bool bad = albedo > (m < 2 ? 1.053 : 1) + error || fabs(sum - albedo) > error || worst > 1e-4;
        // Each color's sampled, its integrated, by each channel's own error: blue's varies 1.6 times white's
        for (int r = 0; m < 2 && r < 2; r++) for (int ch = 0; ch < 3; ch++)
            bad |= fabs(colored[r][ch] - integrated[r][ch])
                > 4 * sqrt(fmax(varied[r][ch] - colored[r][ch] * colored[r][ch], 0) / (1 << 18));
        printf("anisotropic %s %g along %c at cosine %g: albedo %.4f, sampled %.4f +- %.4f", m < 2 ? "metal" : "glass",
            ANISOTROPIES[m], k % 2 ? 'y' : 'x', COSINES[k / 2], albedo, sum, error);
        if (m < 2) printf(", red %.4f, blue %.4f", colored[0][0], colored[1][2]);
        printf(", worst mismatch %.2g%s\n", worst, bad ? " FAILED" : "");
        failed |= bad;
    }
    // What a bounce off a round white metal loses, against the integral of 1 - G1_l over Smith's visible normals,
    // computed apart from this code, by roughness and cosine, and its cosine mean against that of metalLoss itself
    const float LOSSES[8][5] = {{0.0562f, 0.0058f, 0.0006f, 0.0000f, 0.0000f}, {0.1175f, 0.0723f, 0.0115f, 0.0032f, 0.0015f},
        {0.1005f, 0.1246f, 0.0547f, 0.0188f, 0.0094f}, {0.0999f, 0.1331f, 0.1168f, 0.0598f, 0.0323f},
        {0.1161f, 0.1457f, 0.1702f, 0.1294f, 0.0842f}, {0.1480f, 0.1757f, 0.2207f, 0.2166f, 0.1755f},
        {0.2559f, 0.2872f, 0.3552f, 0.4144f, 0.4448f}, {0.4042f, 0.4421f, 0.5279f, 0.6164f, 0.6931f}};
    for (int k = 0; k < 8; k++) {
        const float r[] = {0.1f, 0.2f, 0.3f, 0.4f, 0.5f, 0.6f, 0.8f, 1}, mu[] = {0.03f, 0.1f, 0.3f, 0.6f, 1};
        double off = 0, steep = 0, mean = 0;
        for (int i = 0; i < 5; i++) {
            double& worst = i < 2 ? off : steep;
            worst = fmax(worst, fabs(metalLoss(r[k] * r[k], mu[i]) - LOSSES[k][i]));
        }
        for (int i = 0; i < 4096; i++) mean += metalLoss(r[k] * r[k], sqrtf((i + 0.5f) / 4096)) / 4096;
        const double fitted = metalLossMean(r[k] * r[k]);
        const bool bad = !(off < 0.012 && steep < 0.004 && fabs(fitted - mean) < 0.007 * mean + 1e-4);
        printf("white metal's loss at roughness %g: off by %.4f flat, %.4f steep, mean %.5f of %.5f%s\n", r[k], off,
            steep, fitted, mean, bad ? " FAILED" : "");
        failed |= bad;
    }
    // White metal balls in a white world of 1 by roughness and anisotropy: the 1 they receive within the losses' fits
    for (int k = 0; k < 12; k++) {
        const float r[] = {0.3f, 0.6f, 1}, a[] = {0, 0.5f, 0.8f, 1};
        const Material ball = {ONE, ZERO, r[k / 4], 1, 0, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, a[k % 4], 0, X};
        double sum = 0;
        for (unsigned i = 0; i < 1u << 20; i++) {
            const float mu = sqrtf(((i & 1023) + 0.5f) / 1024), phi = 2 * PI * ((i >> 10) + 0.5f) / 1024, s = sqrtf(1 - mu * mu);
            sum += sampleBSDF(Vector<float, 3>(s * cosf(phi), s * sinf(phi), -mu), n, ball, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x;
        }
        const double seen = sum / (1 << 20);
        const bool bad = !(seen > (k % 4 ? 0.98 : 0.99) && seen < (k % 4 ? 1.01 : 1.005));
        printf("white metal ball, roughness %g, anisotropy %g: %.4f of 1%s\n", r[k / 4], a[k % 4], seen,
            bad ? " FAILED" : "");
        failed |= bad;
    }
    // White metal in flat light: all that leaves it for each light from one direction, the 1 received within the fit,
    // toward a view at the same cosine alike, by its roughness and anisotropy, the light's cosine
    // and its azimuth from the rougher axis
    const float FLAT[][4] = {{0.6f, 1, 0.05f, 0.4f}, {0.6f, 0.5f, 0.05f, 0}, {1, 0.8f, 0.05f, 0}, {1, 0.8f, 0.05f, PI / 2}, {1, 0.5f, 0.2f, 0},
        {0.3f, 0, 0.1f}, {0.4f, 0, 0.3f}, {0.5f, 0, 0.05f}, {0.8f, 0, 0.05f}, {0.8f, 0, 1}, {1, 0, 0.05f}, {1, 0, 0.7f}, {1, 0, 1}};
    for (const auto &b : FLAT) {
        const Material metal = {ONE, ZERO, b[0], 1, 0, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, b[1], 0, X};
        const float s = sqrtf(1 - b[2] * b[2]);
        const Vector<float, 3> l(s * cosf(b[3]), s * sinf(b[3]), b[2]);
        double sum = 0;
        for (int i = 0; i < 1024; i++) for (int j = 0; j < 2048; j++) {
            const float mu = (i + 0.5f) / 1024, phi = (j + 0.5f) / 2048 * 2 * PI, across = sqrtf(1 - mu * mu);
            sum += faceBSDF(Vector<float, 3>(-across * cosf(phi), -across * sinf(phi), -mu), l, n, n, metal, 1, 1.5f, 0u).x / l.z * mu * 2 * PI / 1024 / 2048;
        }
        double seen = 0;
        for (unsigned i = 0; i < 1u << 18; i++) seen += sampleBSDF(Vector<float, 3>(-l.x, -l.y, -l.z), n, metal, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
        const bool bad = !(sum < (b[1] > 0 ? 1.053 : 1.01) && sum > (b[1] > 0 ? 0.947 : 0.985)
            && fabs(seen - sum) < 0.006);
        printf("white metal in flat light, roughness %g, anisotropy %g, cosine %g, azimuth %.2f: %.4f leaves of 1; toward that view %.4f%s\n", b[0], b[1], b[2], b[3],
            sum, seen, bad ? " FAILED" : "");
        failed |= bad;
    }
    // White metal set to transmit returns what it does opaque, seen head on and flat
    for (const float transmission : {0.5f, 1.0f}) for (const float mu : {1.0f, 0.1f}) {
        const Material metal = {ONE, ZERO, 1, 1, transmission, 1.5f, ONE, ONE, 1};
        const Vector<float, 3> in_dir(sqrtf(1 - mu * mu), 0, -mu);
        double seen = 0;
        for (unsigned i = 0; i < 1u << 18; i++)
            seen += sampleBSDF(in_dir, n, metal, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
        const bool bad = !(fabs(seen - 1) < 0.01);
        printf("white metal of roughness 1 set to transmit %g at cosine %g: %.4f of 1%s\n", transmission, mu, seen,
            bad ? " FAILED" : "");
        failed |= bad;
    }
    // White plastic, gloss over a diffuse, in flat light: all that leaves it for light from one direction, the 1 received
    // within the fit, and as much toward a view at the same cosine, by its roughness, index, that cosine and its
    // anisotropy, along x
    const float PLASTIC[][4] = {{0.1f, 1.5f, 0.2f}, {0.3f, 1.5f, 0.05f}, {0.3f, 1.5f, 0.2f}, {0.6f, 1.5f, 0.1f}, {0.3f, 1.05f, 0.05f},
        {0.3f, 2, 0.1f}, {0.3f, 1.5f, 0.9f}, {0.4f, 1.5f, 0.1f, 1}, {0.4f, 1.5f, 0.1f, -1},
        {0.6f, 1.5f, 0.3f, -1}, {0.6f, 1.5f, 0.3f, 1}, {0.8f, 1.5f, 0.2f, -1}, {1, 1.5f, 0.1f, -1}, {0.6f, 1.2f, 0.3f, -1}};
    for (const auto &b : PLASTIC) {
        const Material plastic = {ONE, ZERO, b[0], 0, 0, b[1], ZERO, ONE, 1, ZERO, ZERO, 0.5f, b[3], 0, X};
        const Vector<float, 3> l(sqrtf(1 - b[2] * b[2]), 0, b[2]), from(-l.x, -l.y, -l.z);
        double seen = 0, gloss = 0, sum = 0;
        // The gloss's return, alike from both sides, by sampling, as no grid of views holds a narrow highlight
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(from, n, plastic, 1, b[1], hash(i), Vector<float, 2>(0, 0));
            seen += s.throughput.x / (1 << 18), gloss += (s.lobe == 2u) * s.throughput.x / (1 << 18);
        }
        for (int i = 0; i < 512; i++) for (int j = 0; j < 1024; j++) {
            const float mu = (i + 0.5f) / 512, phi = (j + 0.5f) / 1024 * 2 * PI, across = sqrtf(1 - mu * mu);
            const SampleBSDF d = towardLobe(Vector<float, 3>(-across * cosf(phi), -across * sinf(phi), -mu), l, n, plastic, 1, b[1], 0u, hash(1024 * i + j));
            sum += d.throughput.x * d.pdf / l.z * mu * 2 * PI / 512 / 1024;
        }
        const double within = b[3] != 0 ? 0.04 : 0.03;  // Stretched, its mean by two azimuths
        const bool bad = !(fabs(gloss + sum - 1) < within && fabs(seen - 1) < (b[3] != 0 ? 4e-3 : 1e-3));
        printf("white plastic in flat light, roughness %g, index %g, cosine %g, anisotropy %g: %.4f leaves, of 1 within %g; toward that view %.4f of 1%s\n",
            b[0], b[1], b[2], b[3], gloss + sum, within, seen, bad ? " FAILED" : "");
        failed |= bad;
    }
    // A coat in flat light over a diffuse and over a plastic: all that leaves for light from one direction, by its
    // roughness, index and share, the base's gloss (index 1 for none) and albedo and the light's cosine. White returns the
    // 1 received, grey E + (1 - E) * albedo * (1 - R_i) / (1 - albedo * R_i), the coat's return E integrated apart
    // from this code; toward a view at that cosine the same. The last ones' normals lean aside from the light and, below 0,
    // toward it, E then a face of slopes', each as much of it as is lit and seen past the upright risers between them
    const float COATS[][8] = {{0.3f, 1.5f, 1, 1, 1, 0.05f, 1}, {0.3f, 1.5f, 1, 1, 1, 0.2f, 1}, {0.3f, 1.5f, 1, 1, 1, 0.9f, 1}, {0.1f, 1.5f, 1, 1, 1, 0.1f, 1},
        {0.6f, 1.5f, 1, 1, 1, 0.1f, 1}, {0.3f, 2, 1, 1, 1, 0.1f, 1}, {0.3f, 1.5f, 0.5f, 1, 1, 0.1f, 1}, {0.3f, 1.5f, 1, 1.5f, 1, 0.1f, 1},
        {0.3f, 1.5f, 0.5f, 1.5f, 1, 0.05f, 1}, {0.3f, 1.5f, 1, 1, 0.2f, 0.05f, 0.4179f}, {0.3f, 1.5f, 1, 1, 0.2f, 0.9f, 0.1288f},
        {0.3f, 1.5f, 1, 1, 1, 0.05f, 1, 10}, {0.3f, 1.5f, 1, 1, 1, 0.05f, 1, -10}, {0.3f, 1.5f, 1, 1, 1, 0.2f, 1, -25},
        {0.3f, 1.5f, 1, 1, 0, 0.05f, 0.2299f, -10}, {0.3f, 1.5f, 1, 1, 0, 0.05f, 0.0964f, -25}, {0.3f, 1.5f, 1, 1, 0, 0.2f, 0.0651f, -25}};
    for (const auto &b : COATS) {
        Material m = {Vector<float, 3>(b[4], b[4], b[4]), ZERO, 0.3f, 0, 0, b[3], ZERO, ONE, 1, ZERO, ZERO, 0.5f};
        m.coat = b[2], m.coat_roughness = b[0], m.coat_ior = b[1], m.coat_tint = ONE;
        const float lean = sinf(fabsf(b[7]) * PI / 180);
        if (lean > 0) m.coat_normal = Vector<float, 3>(b[7] < 0 ? lean : 0, b[7] < 0 ? 0 : lean, cosf(b[7] * PI / 180));
        const Vector<float, 3> l(sqrtf(1 - b[5] * b[5]), 0, b[5]), from(-l.x, -l.y, -l.z);
        double seen = 0, sum = 0;
        // The coat's own return, alike from both sides, by sampling, as no grid of views holds a narrow highlight
        for (unsigned i = 0; i < 1u << 18; i++) {
            const SampleBSDF s = sampleBSDF(from, n, m, 1, b[3], hash(i), Vector<float, 2>(0, 0));
            seen += s.throughput.x / (1 << 18), sum += (s.lobe == 5u && !(lean > 0)) * s.throughput.x / (1 << 18);
        }
        for (int i = 0; i < 512; i++) for (int j = 0; j < 1024; j++) {
            const float mu = (i + 0.5f) / 512, phi = (j + 0.5f) / 1024 * 2 * PI, across = sqrtf(1 - mu * mu);
            for (const unsigned lobe : {0u, 2u, 5u}) {
                if (lobe == 5u && !(lean > 0)) continue;
                const SampleBSDF d = towardLobe(Vector<float, 3>(-across * cosf(phi), -across * sinf(phi), -mu), l, n, m, 1, b[3], lobe, hash(1024 * i + j));
                if (d.pdf > 0) sum += d.throughput.x * d.pdf / l.z * mu * 2 * PI / 512 / 1024;
            }
        }
        const bool bad = !(fabs(sum - b[6]) < 0.03 && fabs(seen - b[6]) < 0.005);
        printf("coat %g of roughness %g, index %g over index %g, albedo %g, tilted %g degrees, in flat light at cosine %g: %.4f leaves, of %.4f within 0.03; toward that view %.4f%s\n",
            b[2], b[0], b[1], b[3], b[4], b[7], b[5], sum, b[6], seen, bad ? " FAILED" : "");
        failed |= bad;
    }
    // A sheen and a velvet in flat light over a diffuse, a plastic, a coat and both: white returns the 1 received, grey
    // E + (1 - E) * albedo, E integrated apart from this code; toward a view at that cosine the same
    // By velvet, the sheen's roughness, the base's index (1 for no gloss), coat, albedo and the light's cosine
    const float SHEENS[][8] = {{0, 0.3f, 1, 0, 1, 0.05f, 1}, {0, 0.3f, 1, 0, 1, 0.3f, 1}, {0, 0.3f, 1, 0, 1, 0.9f, 1}, {0, 1, 1, 0, 1, 0.05f, 1},
        {1, 0.3f, 1, 0, 1, 0.05f, 1}, {1, 0.3f, 1, 0, 1, 0.3f, 1}, {1, 1, 1, 0, 1, 0.05f, 1}, {1, 1, 1, 0, 1, 0.9f, 1},
        {0, 0.3f, 1.5f, 0, 1, 0.1f, 1, 0.03f}, {1, 0.3f, 1.5f, 0, 1, 0.1f, 1, 0.03f}, {0, 0.3f, 1, 1, 1, 0.1f, 1, 0.03f},
        {1, 0.3f, 1.5f, 1, 1, 0.1f, 1, 0.03f},
        {0, 0.3f, 1, 0, 0.2f, 0.1f, 0.6915f}, {1, 0.3f, 1, 0, 0.2f, 0.1f, 0.7819f}};
    for (const auto &b : SHEENS) {
        Material m = {Vector<float, 3>(b[4], b[4], b[4]), ZERO, 0.3f, 0, 0, b[2], ZERO, ONE, 1, ZERO, ONE, b[1], 0, 0, ZERO, b[0]};
        m.coat = b[3], m.coat_roughness = 0.3f, m.coat_ior = 1.5f, m.coat_tint = ONE;
        const Vector<float, 3> l(sqrtf(1 - b[5] * b[5]), 0, b[5]), from(-l.x, -l.y, -l.z);
        double seen = 0, sum = 0;
        for (unsigned i = 0; i < 1u << 18; i++) seen += sampleBSDF(from, n, m, 1, b[2], hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
        for (int i = 0; i < 512; i++) for (int j = 0; j < 1024; j++) {
            const float mu = (i + 0.5f) / 512, phi = (j + 0.5f) / 1024 * 2 * PI, across = sqrtf(1 - mu * mu);
            sum += faceBSDF(Vector<float, 3>(-across * cosf(phi), -across * sinf(phi), -mu), l, n, n, m, 1, b[2], hash(1024 * i + j)).x
                / l.z * mu * 2 * PI / 512 / 1024;
        }
        const double within = b[7] > 0 ? b[7] : 0.01;
        const bool bad = !(fabs(sum - b[6]) < within && fabs(seen - b[6]) < 0.005);
        printf("%s of roughness %g over index %g, coat %g, albedo %g in flat light at cosine %g: %.4f leaves, of %.4f within %g; toward that view %.4f%s\n",
            b[0] > 0 ? "velvet" : "sheen", b[1], b[2], b[3], b[4], b[5], sum, b[6], within, seen, bad ? " FAILED" : "");
        failed |= bad;
    }
    // White metal under a coat, a sheen, a velvet and a coat under a velvet, whose reflections they weigh both ways: by its
    // roughness, the coat, the sheen, the velvet and the light's cosine
    const float LAYERED[][5] = {{0.3f, 1, 0, 0, 0.1f}, {0.6f, 1, 0, 0, 0.05f}, {1, 1, 0, 0, 0.05f}, {1, 1, 0, 0, 0.9f}, {0.6f, 0, 1, 0, 0.05f},
        {0.6f, 0, 1, 1, 0.05f}, {1, 1, 1, 1, 0.05f}, {1, 1, 1, 1, 0.9f}};
    for (const auto &b : LAYERED) {
        Material m = {ONE, ZERO, b[0], 1, 0, 1.5f, ZERO, ONE, 1, ZERO, Vector<float, 3>(b[2], b[2], b[2]), 0.3f, 0, 0, ZERO, b[3]};
        m.coat = b[1], m.coat_roughness = 0.3f, m.coat_ior = 1.5f, m.coat_tint = ONE;
        const Vector<float, 3> l(sqrtf(1 - b[4] * b[4]), 0, b[4]), from(-l.x, -l.y, -l.z);
        double seen = 0, sum = 0;
        for (unsigned i = 0; i < 1u << 18; i++) seen += sampleBSDF(from, n, m, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
        for (int i = 0; i < 512; i++) for (int j = 0; j < 1024; j++) {
            const float mu = (i + 0.5f) / 512, phi = (j + 0.5f) / 1024 * 2 * PI, across = sqrtf(1 - mu * mu);
            sum += faceBSDF(Vector<float, 3>(-across * cosf(phi), -across * sinf(phi), -mu), l, n, n, m, 1, 1.5f, hash(1024 * i + j)).x
                / l.z * mu * 2 * PI / 512 / 1024;
        }
        const bool bad = !(sum > 0.92 && sum < 1.04 && fabs(seen - 1) < 0.015);
        printf("white metal of roughness %g under a coat of %g, sheen %g, velvet %g in flat light at cosine %g: %.4f leaves, 0.92 to 1.04; "
            "toward that view %.4f of 1%s\n", b[0], b[1], b[2], b[3], b[4], sum, seen, bad ? " FAILED" : "");
        failed |= bad;
    }
    // White glass under a sheen and a velvet: toward a view what they return and, of the rest, what the bare glass does
    for (const float velvet : {0.0f, 1.0f}) for (const float mu : {0.2f, 0.8f}) {
        Material m = {ONE, ZERO, 0.3f, 0, 1, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.3f, 0, 0, ZERO, velvet};
        const Vector<float, 3> in_dir(-sqrtf(1 - mu * mu), 0, -mu);
        double bare = 0, seen = 0;
        for (int sheen = 0; sheen < 2; sheen++) {
            m.sheen = sheen ? ONE : ZERO;
            for (unsigned i = 0; i < 1u << 18; i++)
                (sheen ? seen : bare) += sampleBSDF(in_dir, n, m, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
        }
        const double e = fmin(sheenProfile(-in_dir, n, m).albedo, 1), want = e + (1 - e) * bare;
        const bool bad = !(fabs(seen - want) < 0.005);
        printf("white glass under a %s at cosine %g: %.4f of %.4f%s\n", velvet > 0 ? "velvet" : "sheen", mu, seen, want,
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
    printf("anisotropic glass toward isotropic: worst mismatch %.2g\n", limit);
    failed |= limit > 1e-4;
    near.anisotropy = 0.8f, near.tangent = n;
    const SampleBSDF along = sampleBSDF(oblique, n, near, 1, 1.5f, hash(0), Vector<float, 2>(0, 0));
    printf("anisotropic glass of a tangent along the normal: %g\n", along.throughput.x * along.pdf);
    failed |= !isfinite(along.throughput.x * along.pdf);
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
        printf("anisotropic %s density: worst bin off by %.2f of the tolerance\n", m < 2 ? "metal" : "glass", worst_bin);
        failed |= worst_bin > 1;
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
    printf("hair along the fiber: worst row and column miss %g\n", hair_miss);
    failed |= !(hair_miss < 0.01f);
    failed |= !(fabsf(asinf(hairDirection(Vector<float, 3>(-1, 0, 0), Vector<float, 3>(0, 0, 1), 0, 128, 170, 0.05f, 0.035f, 256, 512).z) + 0.0704f) < 0.001f);
    failed |= hairRow(oblique, FIBERS[2], FIBERS[1], 5, 0.3f, 0.035f, 256) != hairRow(oblique, FIBERS[2], FIBERS[1], 1, 0.3f, 0.035f, 256);
    // Coat over a base of specular_level 0 (IOR 1.5, roughness r): white returns 1 on average; over black its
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
        double w = 0, b = 0, e = 0, e2 = 0;
        for (unsigned i = 0; i < 1u << 18; i++) {
            w += sampleBSDF(in_dir, n, white, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
            b += sampleBSDF(in_dir, n, black, 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / (1 << 18);
            const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
            const float s = sqrtf(fmaxf(0, 1 - u.value * u.value));
            const Vector<float, 3> l(s * cosf(6.2831853f * v.value), s * sinf(6.2831853f * v.value), u.value);
            const double f = faceBSDF(in_dir, l, n, n, black, 1, 1.5f, hash(i)).x * 6.2831853;
            e += f / (1 << 18), e2 += f * f / (1 << 18);
        }
        const double se = sqrt(fmax(e2 - e * e, 0) / (1 << 18));
        const bool ok = fabs(w - 1) < 1e-3 && fabs(b - E_C[j][k]) < 0.002
            && (j == 0 || fabs(e - E_C[j][k]) < fmax(4 * se, 0.002));
        failed |= !ok;
        printf("coat r %g at cosine %g: white %.4f, E_c %.4f of %.4f, BSDF() %.4f%s\n", COAT_R[j], COSINES[k], w, b,
            E_C[j][k], e, ok ? "" : "  FAILED");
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
        const bool ok = worst < 1e-3 && off < 4;
        failed |= !ok;
        printf("coat of IOR %g over white, %g of it translucent: sampled off 1 by %.4f, BSDF() by %.1f errors%s\n", ior,
            share, worst, off, ok ? "" : "  FAILED");
    }
    // Coats over translucent bases with a gloss: what the base returns in front and behind without the coat, bounced
    // between it and the coat one crossing after the other, against the sampler in front and behind and BSDF() behind
    struct Glossy { float albedo, translucent, roughness, metallic, coat, ior, tint; };
    for (const Glossy g : {Glossy{0, 1, 0, 0, 1, 1.5f, 1}, {0, 1, 0.5f, 0, 1, 1.5f, 1},
             {0.6f, 0.4f, 0.5f, 0, 0.5f, 2, 1}, {0.6f, 0.4f, 0, 0.5f, 1, 1.5f, 1},
             {0.2f, 0.7f, 0, 0.4f, 0.7f, 1.5f, 0.6f}}) {
        Material m = coated(Vector<float, 3>(g.albedo, g.albedo, g.albedo), 0);
        m.translucent = Vector<float, 3>(g.translucent, g.translucent, g.translucent), m.specular_level = 1;
        m.roughness = g.roughness, m.metallic = g.metallic, m.coat = g.coat, m.coat_ior = g.ior;
        m.coat_tint = Vector<float, 3>(g.tint, g.tint, g.tint);
        Material bare = m;
        bare.coat = 0;
        double r_i = 0, worst = 0, dark = 1;
        for (int i = 0; i < 4096; i++) r_i += fresnel((i + 0.5f) / 4096, 1, g.ior) * (2 * i + 1) / 4096 / 4096;
        r_i = 1 - (1 - r_i) / g.ior / g.ior;
        const double behind = (1 - g.metallic) * g.translucent;
        const double front = (1 - g.metallic) * g.albedo + g.metallic * (g.albedo + (1 - g.albedo) / 21);
        for (int k = 0; k < 3; k++) {
            const Vector<float, 3> in_dir(-sqrtf(1 - COSINES[k] * COSINES[k]), 0, -COSINES[k]), n(0, 0, 1);
            double sum[2][2] = {}, e = 0;
            for (unsigned i = 0; i < 1u << 17; i++) {
                for (int c = 0; c < 2; c++) {
                    const SampleBSDF s = sampleBSDF(in_dir, n, c ? m : bare, 1, 1.5f, hash(i), Vector<float, 2>(0, 0));
                    sum[c][s.unit_direction.z < 0] += s.throughput.x / (1 << 17);
                }
                const Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
                const float s = sqrtf(fmaxf(0, 1 - u.value * u.value));
                const Vector<float, 3> l(s * cosf(6.2831853f * v.value), s * sinf(6.2831853f * v.value), -u.value);
                e += faceBSDF(in_dir, l, n, n, m, 1, 1.5f, hash(i)).x * 6.2831853 / (1 << 17);
            }
            const double f_c = fresnel(COSINES[k], 1, g.ior);
            double out[2] = {f_c, 0}, up = (1 - f_c) * g.tint * sum[0][0], down = (1 - f_c) * g.tint * sum[0][1];
            for (int bounce = 0; bounce < 200; bounce++) {
                out[0] += up * (1 - r_i) * g.tint, out[1] += down;
                down = up * r_i * behind, up *= r_i * front;
            }
            for (int c = 0; c < 2; c++) out[c] = g.coat * out[c] + (1 - g.coat) * sum[0][c];
            worst = fmax(worst, fmax(fmax(fabs(sum[1][0] - out[0]), fabs(sum[1][1] - out[1])), fabs(e - out[1])));
            dark = fmin(dark, sum[1][0] + sum[1][1]);
        }
        const bool ok = worst < 0.01;
        failed |= !ok;
        printf("coat %g of IOR %g, tint %g over a gloss of roughness %g, albedo %g, translucent %g, metallic %g: least "
            "returned %.4f, off its bounces by %.4f%s\n", g.coat, g.ior, g.tint, g.roughness, g.albedo, g.translucent,
            g.metallic, dark, worst, ok ? "" : "  FAILED");
    }
    // Rough glass, whose facets bounce on what they mask: white returns 1, plain glass as much of it on the side it came
    // from as a walk with heights on the same microsurface; and the light sample's evaluation, BSDF() with glassToward(),
    // sends as much to either side as the sampler, in every color, for coated, tinted and part metallic, stretched too
    struct Glass { float roughness; bool inside; float cosine; double back; };
    for (const Glass g : {Glass{0.3f, false, 0.0871557f, 0.3691}, {0.3f, true, 0.8660254f, 0.1086},
             {0.6f, false, 0.4226183f, 0.0687}, {0.6f, true, 0.4226183f, 0.8616}, {1, false, 0.0871557f, 0.0720},
             {1, true, 0.8660254f, 0.4357}}) for (int k = 0; k < 4; k++) {
        Material m = {ONE, ZERO, g.roughness, 0, 1, 1.5f, ZERO, ONE, 1};
        m.coat_ior = 1.5f, m.coat_tint = ONE;
        if (k == 1) m.coat = 0.7f, m.coat_roughness = 0.2f, m.sheen = Vector<float, 3>(0.5f, 0.3f, 0.1f);
        if (k == 2) m.specular_tint = Vector<float, 3>(1, 0.5f, 0.1f), m.albedo = Vector<float, 3>(0.9f, 0.5f, 0.2f);
        if (k == 3) m.metallic = 0.5f, m.transmission = 0.6f;
        if (k == 3) m.anisotropy = 0.6f, m.tangent = Vector<float, 3>(1, 0, 0);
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
        const bool ok = worst < 5 && (k > 0 || (fabs(drawn[0] + drawn[3] - 1) < 1e-4 && fabs(drawn[0] - g.back) < 0.03));
        failed |= !ok;
        printf("rough glass %g %s at cosine %.2f, kind %d: back %.4f of %.4f, on %.4f, light samples off by %.1f errors%s\n",
            g.roughness, g.inside ? "from inside" : "from air", g.cosine, k, drawn[0], g.back, drawn[3], worst,
            ok ? "" : "  FAILED");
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
        failed |= off > 0 || !(lobes[0] && lobes[1] && lobes[2] && lobes[5]);
        printf("coated half-transmissive: %d of %d samples off their connection (lobes 0, 1, 2, 5: %d, %d, %d, %d)%s\n",
            off, replayed, lobes[0], lobes[1], lobes[2], lobes[5], off > 0 ? "  FAILED" : "");
    }
    {
        // A rough diffuse of no gloss: its BSDF that of Portsmouth, Kutz and Hill 2024 (eq. 15 to 20) in doubles and
        // alike from both sides, its integral and its samples' mean the albedo they give, white's 1 toward every view;
        // under a gloss, and a coat and a sheen over it, white returns at most 0.003 more than a smooth diffuse and
        // 0.02 less, and under the gloss it is as many times the smooth one's BSDF from both sides; none through a black
        // coat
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
                    under[k] += sampleBSDF(-v, up, over[k], 1, 1.5f, hash(i), Vector<float, 2>(0, 0)).throughput.x / N;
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
            const bool ok = dark >= 0 && off < 1e-3 && swapped < 1e-3 && worst < 5e-3
                && fabs(under[1] - under[0] + 0.0085) < 0.0115 && fabs(under[3] - under[2] + 0.0085) < 0.0115;
            failed |= !ok;
            printf("diffuse roughness %g at cosine %g: returns %.4f, %.4f, %.4f, off its form by %.2g, swapped %.2g, "
                "its albedo %.2g; under a gloss %.4f, smooth %.4f, coated %.4f, smooth %.4f%s\n", r, mu, sum[0], sum[1],
                sum[2], off, swapped, worst, under[1], under[0], under[3], under[2], ok ? "" : "  FAILED");
        }
    }
    return failed;
}
