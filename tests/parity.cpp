#include <stdio.h>
#include <vector>
#ifdef __CUDACC__
// The structs the kernels leave to their CUDA consumer: Material's fields and Reservoir's, in their order
struct BSDFMaterial {
    float3 albedo, emissive; float roughness, metallic, transmission, ior; float3 absorption, specular_tint{1, 1, 1};
    float specular_level = 1; float3 translucent{}, sheen{}; float sheen_roughness = 0.5f, anisotropy = 0,
        anisotropic_rotation = 0; float3 tangent{}; float velvet = 0, dispersion = 0, coat = 0, coat_roughness = 0.03f,
        coat_ior = 1.5f; float3 coat_tint{1, 1, 1}, coat_normal{};
};
struct Reservoir { unsigned seed, path; float w, c; float3 f; float jac; uint4 rc; float3 dir, radiance; unsigned bounces; };
// No blue-noise tensor bound
__device__ unsigned fkBlueNoise(unsigned, unsigned, unsigned) { return 0xFFFFFFFFu; }
__device__ unsigned fkBlueNoiseSize() { return 512u; }
// No surface of closures
__device__ BSDFMaterial fkClosureMaterial(unsigned, unsigned) { return {}; }
__device__ float fkClosureWeight(unsigned, unsigned) { return 0; }
#include "pathtracer.cuh"
#include "terms.h"
typedef float3 Vec;
typedef float2 Vec2;
typedef BSDFMaterial Mat;
__device__ Vec vec(const float* a) { return make_float3(a[0], a[1], a[2]); }
__device__ Vec2 vec2(const float* a) { return make_float2(a[0], a[1]); }
__device__ float rnorm(const float* a) { return rnorm3df(a[0], a[1], a[2]); }
#else
#include "pathtracer.cpp"
#include "terms.h"
#define __device__
#define __global__
typedef Vector<float, 3> Vec;
typedef Vector<float, 2> Vec2;
typedef Material Mat;
Vec vec(const float* a) { return Vec(a[0], a[1], a[2]); }
Vec2 vec2(const float* a) { return Vec2(a[0], a[1]); }
float rnorm(const float* a) { return 1 / sqrtf(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]); }
#endif

// in_dir out_dir n g_n albedo metallic roughness transparency eta_i eta_o
struct Case { float in[20]; unsigned random_state; };
struct Result {
    unsigned hash, stream, pcg_state; float pcg_value, greyscale, smith_g1, trowbridge_reitz, fresnel;
    unsigned h_state; Vec h, cosine_hemisphere, tangent_to_world, world_to_tangent, vndf, safe_divide;
    unsigned normal_state; float normal_value; unsigned sphere_state; Vec sphere; unsigned hemisphere_state; Vec hemisphere;
    float g1; Vec normal_map;
    Weights lobes; float n_dot_h, grey_F; Vec lobe_throughput[3]; float lobe_density[3]; SampleBSDF sample;
    Vec connected[3]; float connected_pdf[3]; Vec bsdf; unsigned nee; Reservoir r; Selection sel; unsigned path;
    Vec beer_lambert, point_light, nee_balance, nee_power, straight_through;
    float importance_first, importance_second; unsigned child;
    float pick, probability, share_first, share_second, solid_angle, power_weight, power_full, sphere_density;
    Vec sphere_direction;
    float facing, geometry_density, threshold; unsigned footprint, inverse_footprint, rough; float survival, cap;
    Vec2 temporal; float neighbor, canonical, geometry_offset; Vec lift; float shadow_length; Vec transmittance;
};

__device__ float dot3(Vec a, Vec b) { return a.x * b.x + a.y * b.y + a.z * b.z; }

__device__ Result evaluate(const Case& c) {
    const Vec in_dir = vec(c.in), out_dir = vec(c.in + 3), n = vec(c.in + 6), albedo = vec(c.in + 12);
    const float alpha = c.in[16] * c.in[16], n_dot_in = dot3(n, in_dir), n_dot_v = - n_dot_in;
    const float sign = float((n_dot_v > 0) - (n_dot_v < 0));
    const float minus_in[] = {- c.in[0], - c.in[1], - c.in[2]}, n_i[] = {n.x * sign, n.y * sign, n.z * sign};
    const Random p = pcg(c.random_state);
    Result r = {hash(c.random_state), stream(c.random_state, 64u), p.state, p.value, rgb_to_greyscale(albedo),
        smithG1(alpha, fabsf(n_dot_in)), trowbridgeReitz(alpha, n, out_dir),
        fresnel(fabsf(n_dot_in), c.in[18], c.in[19]), c.random_state};
    r.h = sampleHalfVector(vec(minus_in), vec(n_i), alpha, AnisotropicFrame{}, &r.h_state, 0u);
    r.cosine_hemisphere = sampleCosWeightedHemisphere(albedo.x, albedo.y);
    r.tangent_to_world = tangentToWorld(out_dir, n);
    r.world_to_tangent = worldToTangent(out_dir, n);
    const float ve[] = {out_dir.x, out_dir.y, fabsf(out_dir.z)};
    r.vndf = sampleGGXVNDF(vec(ve), alpha, albedo.x, albedo.z);
    const float divisor[] = {c.in[15], c.in[17], c.in[16]};
    r.safe_divide = safeDivide(albedo, vec(divisor));
    const Random normal = normal_distribution(c.random_state);
    const RandomSphere sphere = random_sphere(c.random_state);
    r.normal_state = normal.state;
    r.normal_value = normal.value;
    r.sphere_state = sphere.state;
    r.sphere = sphere.value;
    r.g1 = smithG1(alpha, fabsf(n_dot_in));
    const float uv[][2] = {{c.in[12], c.in[13]}, {c.in[12] + 0.5f, c.in[13] + 0.1f * c.in[14]},
        {c.in[12] + 0.2f * c.in[12], c.in[13] + 0.6f}};
    // The stored values are a right-handed frame's, whose T ran against u where this one is left-handed
    const auto tbn = normalMapTBN(in_dir, out_dir, vec(c.in + 9), vec2(uv[0]), vec2(uv[1]), vec2(uv[2]), n);
    const Vec map_x = tbn[0], map_y = tbn[1];
    const float map_z[] = {map_x.y * map_y.z - map_x.z * map_y.y, map_x.z * map_y.x - map_x.x * map_y.z,
        map_x.x * map_y.y - map_x.y * map_y.x};
    const float right_handed[] = {dot3(vec(map_z), n) < 0 ? - out_dir.x : out_dir.x, out_dir.y, out_dir.z};
    r.normal_map = tangentToWorldNormalMap(vec(right_handed), tbn);
    const float zero[] = {0, 0, 0}, one[] = {1, 1, 1};
    const Mat material = {albedo, vec(zero), c.in[16], c.in[15], c.in[17], fmaxf(c.in[18], c.in[19]), vec(zero), vec(one),
        1};
    const float h[] = {minus_in[0] + c.in[3], minus_in[1] + c.in[4], minus_in[2] + c.in[5]}, scale = rnorm(h);
    const float ggx_n[] = {h[0] * scale, h[1] * scale, h[2] * scale};
    const Vec v = vec(minus_in);
    const AnisotropicFrame frame = anisotropicFrame(material, vec(n_i));
    r.lobes = lobeWeights(in_dir, v, vec(n_i), vec(ggx_n), vec(zero), vec(ggx_n), vec(zero), frame,
        sheenProfile(v, vec(n_i), material), CoatFrame{}, vec(zero), material, c.in[18], c.in[19]);
    r.n_dot_h = dot3(vec(n_i), vec(ggx_n));
    r.grey_F = rgb_to_greyscale(r.lobes.F);
    const float p_lobe[] = {r.lobes.p_diffuse, r.lobes.p_refract, r.lobes.p_reflect};
    for (unsigned lobe = 0; lobe < 3; lobe++) {
        const bool side = lobe == 1 ? dot3(vec(n_i), out_dir) < 0 : dot3(vec(n_i), out_dir) > 0;
        const Vec throughput = lobe == 0 ? diffuseBSDF(out_dir, vec(n_i), material, r.lobes)
            : lobe == 1 ? refractBSDF(maskingG1(out_dir, vec(n_i), -1.0f, alpha, frame), material, r.lobes)
            : reflectBSDF(maskingG1(out_dir, vec(n_i), 1.0f, alpha, frame), r.lobes);
        r.lobe_throughput[lobe] = p_lobe[lobe] > 1e-6f && side ? throughput : vec(zero);
        const float n_i_dot_l = dot3(vec(n_i), out_dir), l_dot_h = dot3(out_dir, vec(ggx_n));
        const float n_i_dot_v = fabsf(n_dot_v);
        const float pdf_h = vndfPDF(v, vec(ggx_n), vec(n_i), n_i_dot_v, alpha, frame, r.lobes.v_dot_h);
        r.lobe_density[lobe] = lobe == 0 ? diffusePDF(n_i_dot_l, n_i_dot_v, material, r.lobes)
            : lobe == 1 ? refractPDF(l_dot_h, pdf_h, r.lobes, c.in[18], c.in[19]) : reflectPDF(pdf_h, r.lobes);
    }
    r.sample = sampleBSDF(in_dir, n, material, c.in[18], c.in[19], c.random_state, Vec2{});
    for (unsigned lobe = 0; lobe < 3; lobe++) {
        const SampleBSDF s = towardLobe(in_dir, out_dir, n, material, c.in[18], c.in[19], lobe, c.random_state);
        const float weighted[] = {s.throughput.x * s.pdf, s.throughput.y * s.pdf, s.throughput.z * s.pdf};
        r.connected[lobe] = vec(weighted);
        r.connected_pdf[lobe] = s.pdf;
    }
    r.bsdf = faceBSDF(in_dir, out_dir, n, vec(c.in + 9), material, c.in[18], c.in[19], c.random_state);
    r.nee = neeDecision(material, dot_0(n, -in_dir), c.in[18], c.in[19]);
    Reservoir a = {}, b = {};
    const float turned[] = {c.in[13], c.in[14], c.in[12]};
    a.seed = c.random_state; a.f = albedo; a.w = 0.5f + c.in[15]; a.jac = 2;
    b.seed = hash(c.random_state); b.f = vec(turned); b.w = 1.5f; b.jac = 0.25f + c.in[16];
    r.sel = {};
    r.sel.random_state = c.random_state;
    offerShifted(&r.sel, a, Shift{albedo, 1}, 0.3f + 0.4f * c.in[16]);
    const float shifted[] = {fabsf(c.in[3]), fabsf(c.in[4]), fabsf(c.in[5])};
    offerShifted(&r.sel, b, Shift{vec(shifted), 0.5f + c.in[17]}, 0.6f);
    r.r = finalize(r.sel, 3);
    r.path = withEnd(r.r, 1, 3, albedo).path;
    r.beer_lambert = beerLambert(c.in[18] + c.in[19], albedo);
    r.point_light = pointLightRadiance(albedo, c.in[18], 1.0f + c.in[16]);
    const bool refracted = (dot3(in_dir, vec(c.in + 9)) <= 0) != (dot3(out_dir, vec(c.in + 9)) > 0);
    FixedArray<Vec, 6> throughputs;
    FixedArray<float, 6> pdfs;
    BSDF(in_dir, out_dir, n, material, c.in[18], c.in[19], refracted, drawFacets(in_dir, n, material, c.random_state),
        &throughputs, &pdfs);
    const float pdf = 0.5f + c.in[17];
    float balance[3] = {}, power[3] = {};
    for (int i = 0; i < 6; i++) {
        if (!(pdfs[i] > 0)) continue;
        const float ratio = pdfs[i] / pdf;
        const float t[] = {throughputs[i].x * pdfs[i], throughputs[i].y * pdfs[i], throughputs[i].z * pdfs[i]};
        for (int k = 0; k < 3; k++) {
            balance[k] += t[k] / (pdfs[i] + pdf);
            power[k] += t[k] / (pdf * (1 + ratio * ratio));
        }
    }
    r.nee_balance = vec(balance);
    r.nee_power = vec(power);
    r.straight_through = straightThrough(material);
    float low_first[3], high_first[3], low_second[3], high_second[3];
    float light_point[3], facing[3], normal_scaled[3], toward[3];
    for (int i = 0; i < 3; i++) {
        low_first[i] = fminf(c.in[i], c.in[3 + i]), high_first[i] = fmaxf(c.in[i], c.in[3 + i]) + c.in[12 + i] * 0.5f;
        low_second[i] = fminf(c.in[6 + i], c.in[9 + i]) - 0.25f;
        high_second[i] = fmaxf(c.in[6 + i], c.in[9 + i]) + c.in[14];
        light_point[i] = c.in[i] * (1 + 3 * c.in[16]) + c.in[9 + i], facing[i] = c.in[3 + i] * float(c.in[17] < 1);
        normal_scaled[i] = c.in[6 + i] * (1 + c.in[16]), toward[i] = c.in[3 + i] * (1 + c.in[15]);
    }
    const LightBounds first = {vec(low_first), vec(high_first), n, 1 + albedo.x, 2 * albedo.y - 1};
    const LightBounds second = {vec(low_second), vec(high_second), vec(c.in + 9), albedo.z * c.in[15], 1 - 2 * c.in[17]};
    r.importance_first = importance(first, vec(light_point), vec(facing));
    r.importance_second = importance(second, vec(light_point), vec(facing));
    r.pick = albedo.y, r.probability = 1;
    r.child = pickChild(first, second, vec(light_point), vec(facing), &r.pick, &r.probability);
    r.share_first = childShare(first, second, vec(light_point), vec(facing), 0);
    r.share_second = childShare(first, second, vec(light_point), vec(facing), 1);
    r.solid_angle = solidAngle(0.3f + albedo.x, vec(normal_scaled), vec(toward));
    r.power_weight = powerHeuristic(0.5f + c.in[17], 3 * albedo.y);
    r.power_full = powerHeuristic(0.5f + c.in[17], 0);
    const float center[] = {2 * c.in[9], 2 * c.in[10], 2 * c.in[11]}, radius = 0.5f + 2 * c.in[16];
    r.sphere_density = sphereDensity(vec(center), radius, in_dir);
    r.sphere_direction = sampleSphere(vec(center), radius, in_dir, albedo.x, albedo.z);
    const Vec g_n = vec(c.in + 9);
    r.facing = facingSign(c.in[17], g_n, in_dir);
    const float throughput[] = {albedo.x * (1 + 2 * c.in[16]), albedo.y * (1 + 2 * c.in[16]), albedo.z * (1 + 2 * c.in[16])};
    r.survival = survivalProbability(vec(throughput), 0.25f + c.in[17]);
    const float u = 0.5f * albedo.x, w = 0.5f * albedo.y, e1[] = {c.in[3] - c.in[0], c.in[4] - c.in[1], c.in[5] - c.in[2]},
        e2[] = {c.in[9] - c.in[0], c.in[10] - c.in[1], c.in[11] - c.in[2]};
    const float cross[] = {e1[1] * e2[2] - e1[2] * e2[1], e1[2] * e2[0] - e1[0] * e2[2], e1[0] * e2[1] - e1[1] * e2[0]},
        inverse = rnorm(cross), face[] = {cross[0] * inverse, cross[1] * inverse, cross[2] * inverse};
    float n1[3], n2[3], position[3];
    for (int i = 0; i < 3; i++) {
        n1[i] = c.in[6 + i] + 0.2f * c.in[16] * c.in[i], n2[i] = c.in[6 + i] * (1 + c.in[17]) + 0.1f * c.in[9 + i];
        position[i] = c.in[i] * (1 - u - w) + c.in[3 + i] * u + c.in[9 + i] * w + 0.05f * albedo.z * c.in[6 + i];
    }
    const float uvw[] = {1 - u - w, u, w};
    r.geometry_offset = geometryOffset(in_dir, out_dir, g_n, n, vec(n1), vec(n2), vec(face), vec(uvw), vec(position));
    const float shadow[] = {c.in[3] * (1 + 3 * c.in[16]) - c.in[0], c.in[4] * (1 + 3 * c.in[16]) - c.in[1],
        c.in[5] * (1 + 3 * c.in[16]) - c.in[2]};
    r.shadow_length = shadowLength(vec(shadow));
    r.transmittance = occluderTransmittance(in_dir, n, material, albedo.z);
    return r;
}

__global__ void kernel(const Case* cases, Result* results, unsigned count) {
#ifdef __CUDACC__
    const unsigned i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < count) results[i] = evaluate(cases[i]);
#else
    for (unsigned i = 0; i < count; i++) results[i] = evaluate(cases[i]);
#endif
}

static void print(Vec a) { printf(" %.9g %.9g %.9g", a.x, a.y, a.z); }

int main() {
    std::vector<Case> cases;
    for (Case c; scanf("%f", c.in) == 1; cases.push_back(c)) {
        for (int i = 1; i < 20; i++) scanf("%f", c.in + i);
        scanf("%u%*[^\n]", &c.random_state);
    }
    std::vector<Result> results(cases.size());
#ifdef __CUDACC__
    Case* device_cases;
    Result* device_results;
    cudaMalloc(&device_cases, cases.size() * sizeof(Case));
    cudaMalloc(&device_results, results.size() * sizeof(Result));
    cudaMemcpy(device_cases, cases.data(), cases.size() * sizeof(Case), cudaMemcpyHostToDevice);
    kernel<<<(cases.size() + 63) / 64, 64>>>(device_cases, device_results, cases.size());
    cudaMemcpy(results.data(), device_results, results.size() * sizeof(Result), cudaMemcpyDeviceToHost);
#else
    // A normal map's x runs along u and its y up the image, against v, on a triangle with edges (1, 0, 0) and (0, 1, 0),
    // along which u and v rise or fall, mirrored where one of them does
    for (const float u : {1.0f, -1.0f}) for (const float v : {1.0f, -1.0f}) {
        const float corners[3][3] = {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}}, uv[3][2] = {{0, 0}, {u, 0}, {0, v}}, up[] = {0, 0, 1};
        const auto tbn = normalMapTBN(vec(corners[0]), vec(corners[1]), vec(corners[2]), vec2(uv[0]), vec2(uv[1]),
            vec2(uv[2]), vec(up));
        if (!(fabsf(tbn[0].x - u) < 1e-6f && fabsf(tbn[1].y + v) < 1e-6f)) {
            fprintf(stderr, "normal map with u %g, v %g: x %g along u, y %g against v\n", u, v, tbn[0].x * u, - tbn[1].y * v);
            return 1;
        }
    }
    kernel(cases.data(), results.data(), cases.size());
#endif
    for (size_t i = 0; i < cases.size(); i++) {
        const Case& c = cases[i];
        const Result& r = results[i];
        // Radiance over a diffuse sphere integrates to its power, 4 * PI * intensity
        const double pi = 3.141592653589793, radius = 1.0f + c.in[16], area = 4 * pi * radius * radius;
        const float radiance[] = {r.point_light.x, r.point_light.y, r.point_light.z};
        for (unsigned channel = 0; channel < 3; channel++) {
            const double power = 4 * pi * c.in[18] * c.in[12 + channel];
            if (!(fabs(radiance[channel] * pi * area - power) <= 1e-5 * fmax(1.0, power))) {
                fprintf(stderr, "case %zu: point light power mismatch\n", i);
                return 1;
            }
        }
        for (float x : c.in) printf(" %.9g", x);
        printf(" %u", c.random_state);
        printf(" %u %u %u %.9g %.9g", r.hash, r.stream, r.pcg_state, r.pcg_value, r.greyscale);
        printf(" %.9g %.9g %.9g", r.smith_g1, r.trowbridge_reitz, r.fresnel);
        printf(" %u", r.h_state); print(r.h);
        print(r.cosine_hemisphere); print(r.tangent_to_world); print(r.world_to_tangent); print(r.vndf);
        print(r.safe_divide);
        printf(" %u %.9g %u", r.normal_state, r.normal_value, r.sphere_state); print(r.sphere);
        printf(" %u", r.hemisphere_state); print(r.hemisphere);
        const Weights& l = r.lobes;
        printf(" %.9g", r.g1); print(r.normal_map);
        printf(" %.9g %.9g", l.v_dot_h, r.n_dot_h); print(l.refracted); print(l.F);
        printf(" %.9g %.9g %.9g %.9g %.9g %.9g %.9g", r.grey_F, l.reflect_weight, l.diffuse_weight.x,
            l.refract_weight.x, l.p_diffuse, l.p_reflect, l.p_refract);
        for (unsigned lobe = 0; lobe < 3; lobe++) { print(r.lobe_throughput[lobe]); printf(" %.9g", r.lobe_density[lobe]); }
        print(r.sample.unit_direction); print(r.sample.throughput);
        printf(" %u %u %u %.9g", r.sample.random_state, r.sample.refracted, r.sample.lobe, r.sample.pdf);
        for (unsigned lobe = 0; lobe < 3; lobe++) { print(r.connected[lobe]); printf(" %.9g", r.connected_pdf[lobe]); }
        print(r.bsdf); printf(" %u", r.nee);
        printf(" %u %.9g %.9g", r.r.seed, r.r.w, r.r.c); print(r.r.f); printf(" %.9g %.9g", r.r.jac, r.sel.w_sum);
        print(r.sel.color); printf(" %u %u", r.sel.random_state, r.path); print(r.beer_lambert);
        print(r.nee_balance); print(r.nee_power); print(r.straight_through);
        printf(" %.9g %.9g %u %.9g %.9g %.9g %.9g %.9g", r.importance_first, r.importance_second, r.child, r.pick,
            r.probability, r.share_first, r.share_second, r.solid_angle);
        printf(" %.9g %.9g", r.power_weight, r.power_full);
        printf(" %.9g", r.sphere_density); print(r.sphere_direction);
        printf(" %.9g %.9g %.9g %u %u %u %.9g %.9g", r.facing, r.geometry_density, r.threshold, r.footprint,
            r.inverse_footprint, r.rough, r.survival, r.cap);
        printf(" %.9g %.9g %.9g %.9g %.9g", r.temporal.x, r.temporal.y, r.neighbor, r.canonical, r.geometry_offset);
        print(r.lift); printf(" %.9g", r.shadow_length); print(r.transmittance);
        printf("\n");
    }
}
