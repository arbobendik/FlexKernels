// sampleBSDF's lobe toward a given out_dir by its half vector's weights and its BSDF and PDF functions, as the walk's
// replay takes it: diffuse 0, refract 1, reflect 2, sheen 4, coat 5, toon 6, directions it can't sample carrying
// nothing
#ifdef __CUDACC__
#define TERMS __device__ static
using TermsV = float3;
using TermsV2 = float2;
using TermsM = BSDFMaterial;
// float3(x) is (x, 0, 0) to nvcc
TERMS float3 splat(float x) { return make_float3(x, x, x); }
#else
#define TERMS static
using TermsV = Vector<float, 3>;
using TermsV2 = Vector<float, 2>;
using TermsM = Material;
TERMS TermsV splat(float x) { return TermsV(x); }
#endif
// The tests' own: Slang numbers its dot of two and of three components by which comes first, and C++ takes either
TERMS float dot3(TermsV a, TermsV b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
// sampleBSDF with its facets drawn from random_init, as the walk draws a vertex's
TERMS SampleBSDF sampleBSDF(TermsV in_dir, TermsV n, TermsM m, float eta_i, float eta_o, unsigned random_init,
    TermsV2 screen_space) {
    return sampleBSDF(in_dir, n, m, eta_i, eta_o, drawFacets(in_dir, n, m, random_init), random_init, screen_space);
}
TERMS SampleBSDF towardLobe(TermsV in_dir, TermsV out_dir, TermsV n, TermsM m, float eta_i, float eta_o,
    unsigned lobe, unsigned random_init) {
    const TermsV v = -in_dir;
    const float n_dot_v = dot3(n, v), alpha = m.roughness * m.roughness;
    const TermsV n_i = n * splat(float((n_dot_v > 0) - (n_dot_v < 0)));
    const float n_i_dot_l = dot3(n_i, out_dir), n_i_dot_v = fabsf(n_dot_v);
    const AnisotropicFrame frame = anisotropicFrame(m, n_i);
    const SheenProfile sheen_profile = sheenProfile(v, n_i, m);
    const CoatFrame coat_frame = coatFrame(m, n_i);
    const TermsV coat_series = coatSeries(coat_frame, m);
    TermsV h = reflectedHalf(in_dir, out_dir);
    if (lobe == 1) h = refractedHalf(v, out_dir, n_i, eta_i, eta_o);
    const Facets facets = drawFacets(in_dir, n, m, random_init);
    // The coat's own microfacet out_dir's reflective one, over the vertex's half vector
    const TermsV coat_n = dot3(facets.coat_h, facets.coat_h) > 0 ? reflectedHalf(in_dir, out_dir) : TermsV{};
    const Weights w = lobeWeights(in_dir, v, n_i, facets.h, facets.coat_h, h, coat_n, frame, sheen_profile, coat_frame,
        coat_series, m, eta_i, eta_o);
    float pdf;
    TermsV throughput;
    if (lobe == 0) {
        pdf = diffusePDF(n_i_dot_l, n_i_dot_v, m, w);
        throughput = diffuseBSDF(out_dir, v, n_i, m, w);
    } else if (lobe == 1) {
        pdf = refractPDF(dot3(out_dir, h), vndfPDF(v, h, n_i, n_i_dot_v, alpha, frame, w.v_dot_h), w, eta_i, eta_o);
        throughput = refractBSDF(maskingG1(out_dir, n_i, -1.0f, alpha, frame), m, w);
    } else if (lobe == 5) {
        pdf = coatPDF(v, coat_n, coat_frame, w);
        throughput = coatBSDF(w) * sheenToward(out_dir, v, n_i, m);
    } else if (lobe == 4) {
        pdf = sheenVelvetPDF(n_i_dot_l, n_i_dot_v, w);
        throughput = sheenVelvetBSDF(out_dir, v, h, n_i, m, w);
#ifndef FK_UNTOON
    } else if (lobe == 6) {
        const ToonProfile profile = toonProfile(v, n_i, m);
        pdf = toonPDF(out_dir, n_i, profile, w);
        throughput = toonBSDF(out_dir, n_i, profile, w);
#endif
    } else {
        pdf = reflectPDF(vndfPDF(v, h, n_i, n_i_dot_v, alpha, frame, w.v_dot_h), w);
        throughput = reflectBSDF(maskingG1(out_dir, n_i, 1.0f, alpha, frame), w)
            * layersToward(out_dir, n_i, m, w.bare, w.crossed, w.coat_gloss, w.viewed);
    }
    if ((lobe == 1 || lobe == 2) && roughGlass(m, eta_i, eta_o)) {
        // The chance to leave, in the density
        const float leaves = maskingG1(out_dir, n_i, lobe == 1 ? -1.0f : 1.0f, alpha, frame);
        pdf *= leaves;
        throughput = leaves > 0 ? throughput / TermsV(leaves) : TermsV{};
    }
    if (!(pdf > 0)) return SampleBSDF{};
    return SampleBSDF{out_dir, throughput, random_init, lobe == 1, lobe, pdf};
}

// BSDF toward out_dir, across the face where in_dir and out_dir lie on opposite sides of g_n
TERMS TermsV faceBSDF(TermsV in_dir, TermsV out_dir, TermsV n, TermsV g_n, TermsM m, float eta_i, float eta_o,
    unsigned random_state) {
    FixedArray<TermsV, 6> throughputs;
    FixedArray<float, 6> pdfs;
    BSDF(in_dir, out_dir, n, m, eta_i, eta_o, dot3(g_n, -in_dir) * dot3(g_n, out_dir) <= 0,
        drawFacets(in_dir, n, m, random_state), &throughputs, &pdfs);
    TermsV f = {};
    for (unsigned i = 0; i < 6; i++) {
        if (pdfs[i] > 0) f = f + throughputs[i] * splat(pdfs[i]);
    }
    return f;
}
