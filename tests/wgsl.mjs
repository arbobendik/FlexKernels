// Usage: node wgsl.mjs shader.wgsl [--flexlight] < golden.txt
// node wgsl.mjs --slang prints the kernel as Slang over the module pathtracer, whose SPIR-V
// node wgsl.mjs kernel.spv build/parity-vulkan < golden.txt runs by tests/vulkan.cpp
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { create, globals } from "webgpu";

const FLEXLIGHT = process.argv.includes("--flexlight");
const OUTPUTS = 156;
// No blue-noise tensor bound
const NOISE = /* wgsl */ `
fn fkBlueNoise(x: u32, y: u32, t: u32) -> u32 { return 0xFFFFFFFFu; }
fn fkBlueNoiseSize() -> u32 { return 512u; }
`;
// No surface of two or more closures
const CLOSURES = /* wgsl */ `
fn fkClosureMaterial(offset: u32, k: u32) -> Material { var material: Material; return material; }
fn fkClosureWeight(offset: u32, k: u32) -> f32 { return 0.0; }
`;
const LIGHT_TREE = /* wgsl */ `
struct LightBounds { low: vec3<f32>, high: vec3<f32>, w: vec3<f32>, phi: f32, cos_theta_o: f32 }
fn parity_cosSubClamped(sin_a: f32, cos_a: f32, sin_b: f32, cos_b: f32) -> f32 {
    if (cos_a > cos_b) { return 1.0; }
    return cos_a * cos_b + sin_a * sin_b;
}
fn parity_sinSubClamped(sin_a: f32, cos_a: f32, sin_b: f32, cos_b: f32) -> f32 {
    if (cos_a > cos_b) { return 0.0; }
    return sin_a * cos_b - cos_a * sin_b;
}
fn parity_sine(c: f32) -> f32 { return sqrt(max(1.0 - c * c, 0.0)); }
fn parity_importance(node: LightBounds, p: vec3<f32>, normal: vec3<f32>) -> f32 {
    let center = (node.low + node.high) * 0.5;
    let diagonal = node.high - node.low;
    let wi = normalize(p - center);
    let d2 = dot(p - center, p - center);
    let r2 = dot(diagonal, diagonal) / 4.0;
    let cos_theta_w = abs(dot(node.w, wi));
    let sin_theta_o = parity_sine(node.cos_theta_o);
    var cos_theta_b = -1.0;
    if (!(d2 < r2)) { cos_theta_b = sqrt(max(1.0 - r2 / d2, 0.0)); }
    let sin_theta_b = parity_sine(cos_theta_b);
    let cos_theta_x = parity_cosSubClamped(parity_sine(cos_theta_w), cos_theta_w, sin_theta_o, node.cos_theta_o);
    let sin_theta_x = parity_sinSubClamped(parity_sine(cos_theta_w), cos_theta_w, sin_theta_o, node.cos_theta_o);
    let cos_theta_p = parity_cosSubClamped(sin_theta_x, cos_theta_x, sin_theta_b, cos_theta_b);
    if (cos_theta_p <= 0.0) { return 0.0; }
    let cos_theta_i = - dot(wi, normal);
    var facing = 1.0;
    if (dot(normal, normal) != 0.0) {
        facing = parity_cosSubClamped(parity_sine(cos_theta_i), cos_theta_i, sin_theta_b, cos_theta_b);
    }
    return max(node.phi * cos_theta_p / max(d2, r2) * facing, 0.0);
}
`;
// FK's lobes by their BSDF and PDF functions, toward a given out_dir as the walk's replay takes them
const LOBES = /* wgsl */ `
const ROUGH_GLASS: bool = true;
fn parity_throughput(l: vec3<f32>, v: vec3<f32>, n_i: vec3<f32>, alpha: f32, material: Material, lobes: Weights,
    lobe: u32) -> vec3<f32> {
    let frame = anisotropicFrame(material, n_i);
    if (lobe == 0u) { return diffuseBSDF(l, v, n_i, material, lobes); }
    if (lobe == 1u) { return refractBSDF(maskingG1(l, n_i, -1.0, alpha, frame), material, lobes); }
    return reflectBSDF(maskingG1(l, n_i, 1.0, alpha, frame), lobes);
}
fn parity_density(n_i_dot_l: f32, l_dot_h: f32, n_i_dot_v: f32, alpha: f32, lobes: Weights, eta_i: f32,
    eta_o: f32, lobe: u32, v: vec3<f32>, h: vec3<f32>, n_i: vec3<f32>, material: Material) -> f32 {
    let frame = anisotropicFrame(material, n_i);
    if (lobe == 0u) { return diffusePDF(n_i_dot_l, n_i_dot_v, material, lobes); }
    let pdf_h = vndfPDF(v, h, n_i, n_i_dot_v, alpha, frame, lobes.v_dot_h);
    if (lobe == 1u) { return refractPDF(l_dot_h, pdf_h, lobes, eta_i, eta_o); }
    return reflectPDF(pdf_h, lobes);
}
fn parity_toward(in_dir: vec3<f32>, out_dir: vec3<f32>, n: vec3<f32>, material: Material, eta_i: f32, eta_o: f32,
    lobe: u32, random_state: u32) -> SampleBSDF {
    let v = - in_dir;
    let n_dot_v = dot(n, v);
    let n_i = n * sign(n_dot_v);
    let alpha = material.roughness * material.roughness;
    let frame = anisotropicFrame(material, n_i);
    var l_dot_h = 0.0;
    var ggx_n = reflectedHalf(in_dir, out_dir);
    if (lobe == 1u) {
        ggx_n = refractedHalf(v, out_dir, n_i, eta_i, eta_o);
        l_dot_h = dot(out_dir, ggx_n);
    }
    let facets = drawFacets(in_dir, n, material, random_state);
    let lobes = lobeWeights(in_dir, v, n_i, facets, ggx_n,
        vec3<f32>(0.0), frame, sheenProfile(v, n_i, material), CoatFrame(vec3<f32>(0.0), 0.0, 0.0, 0.0),
        material, eta_i, eta_o);
    // Off rough glass the chance to leave, in the density
    var leaves = 1.0;
    var carried = vec3<f32>(1.0);
    if (lobe != 0u && bouncesOn(material, eta_i, eta_o)) {
        leaves = glassLeaving(lobes, random_state, v, out_dir, n_i, alpha, frame, lobe == 1u, &carried);
        carried /= maskingG1(out_dir, n_i, select(1.0, -1.0, lobe == 1u), alpha, frame);
    }
    let pdf = leaves * parity_density(dot(n_i, out_dir), l_dot_h, abs(n_dot_v), alpha, lobes, eta_i, eta_o, lobe, v,
        ggx_n, n_i, material);
    if (!(pdf > 0.0)) {
        return SampleBSDF();
    }
    return SampleBSDF(out_dir, parity_throughput(out_dir, v, n_i, alpha, material, lobes, lobe) * carried, random_state,
        lobe == 1u, lobe, pdf);
}
// BSDF toward out_dir, across the face where in_dir and out_dir lie on opposite sides of g_n
fn parity_face(in_dir: vec3<f32>, out_dir: vec3<f32>, n: vec3<f32>, g_n: vec3<f32>, material: Material, eta_i: f32,
    eta_o: f32, random_state: u32) -> vec3<f32> {
    var throughputs: array<vec3<f32>, 6>;
    var pdfs: array<f32, 6>;
    BSDF(in_dir, out_dir, n, material, eta_i, eta_o, dot(g_n, - in_dir) * dot(g_n, out_dir) <= 0.0,
        drawFacets(in_dir, n, material, random_state), random_state, &throughputs, &pdfs);
    var f = vec3<f32>(0.0);
    for (var i = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0) {
            f += throughputs[i] * pdfs[i];
        }
    }
    return f;
}
// BSDF's lobes by the sky's balance or the light's power heuristic against a sample of PDF pdf
fn parity_nee(in_dir: vec3<f32>, out_dir: vec3<f32>, n: vec3<f32>, material: Material, eta_i: f32, eta_o: f32,
    refracted: bool, pdf: f32, power: bool, random_state: u32) -> vec3<f32> {
    var throughputs: array<vec3<f32>, 6>;
    var pdfs: array<f32, 6>;
    BSDF(in_dir, out_dir, n, material, eta_i, eta_o, refracted, drawFacets(in_dir, n, material, random_state), random_state,
        &throughputs, &pdfs);
    var f = vec3<f32>(0.0);
    for (var i = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0) {
            let ratio = pdfs[i] / pdf;
            if (power) {
                f += throughputs[i] * pdfs[i] / (pdf * (1.0 + ratio * ratio));
            } else {
                f += throughputs[i] * pdfs[i] / (pdfs[i] + pdf);
            }
        }
    }
    return f;
}
`;
const THROUGHPUT = FLEXLIGHT ? "lobeThroughput" : "parity_throughput";
const DENSITY = FLEXLIGHT ? "lobeDensity" : "parity_density";
const KERNEL = /* wgsl */ `
struct ParityCase { v: array<f32, 20>, random_state: u32 }
@group(0) @binding(0) var<storage, read> parity_cases: array<ParityCase>;
@group(0) @binding(1) var<storage, read_write> parity_results: array<array<u32, ${OUTPUTS}>>;

fn parity_put(r: ptr<function, array<u32, ${OUTPUTS}>>, i: u32, x: vec3<f32>) {
    (*r)[i] = bitcast<u32>(x.x);
    (*r)[i + 1u] = bitcast<u32>(x.y);
    (*r)[i + 2u] = bitcast<u32>(x.z);
}

@compute @workgroup_size(64)
fn parity(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x >= arrayLength(&parity_cases)) {
        return;
    }
    let v = parity_cases[id.x].v;
    let random_state = parity_cases[id.x].random_state;
    let in_dir = vec3<f32>(v[0], v[1], v[2]);
    let out_dir = vec3<f32>(v[3], v[4], v[5]);
    let n = vec3<f32>(v[6], v[7], v[8]);
    let albedo = vec3<f32>(v[12], v[13], v[14]);
    let alpha = v[16] * v[16];
    let n_i = n * sign(dot(n, - in_dir));
    var r: array<u32, ${OUTPUTS}>;
    let p = pcg(random_state);
    r[0] = hash(random_state);
    r[1] = stream(random_state, 64u);
    r[2] = p.state;
    r[3] = bitcast<u32>(p.value);
    r[4] = bitcast<u32>(rgb_to_greyscale(albedo));
    r[5] = bitcast<u32>(smithG1(alpha, abs(dot(n, in_dir))));
    r[6] = bitcast<u32>(trowbridgeReitz(alpha, ${FLEXLIGHT ? "abs(dot(n, out_dir))" : "n, out_dir"}));
    r[7] = bitcast<u32>(fresnel(abs(dot(n, in_dir)), v[18], v[19]));
    var h_state = random_state;
    let h = sampleHalfVector(- in_dir, n_i, alpha, AnisotropicFrame(vec3<f32>(0.0), vec2<f32>(0.0)),
        &h_state${FLEXLIGHT ? "" : ", 0u"});
    r[8] = h_state;
    parity_put(&r, 9u, h);
    parity_put(&r, 12u, sampleCosWeightedHemisphere(albedo.x, albedo.y));
    parity_put(&r, 15u, tangentToWorld(out_dir, n));
    parity_put(&r, 18u, worldToTangent(out_dir, n));
    parity_put(&r, 21u, sampleGGXVNDF(vec3<f32>(out_dir.xy, abs(out_dir.z)), alpha, albedo.x, albedo.z));
    parity_put(&r, 24u, safeDivide(albedo, vec3<f32>(v[15], v[17], v[16])));
    r[37] = bitcast<u32>(smithG1(alpha, abs(dot(n, in_dir))));
    let uv = albedo.xy;
    // The stored values are a right-handed frame's, whose T ran against u where this one is left-handed
    let tbn = normalMapTBN(in_dir, out_dir, vec3<f32>(v[9], v[10], v[11]), uv, vec2<f32>(uv.x + 0.5, uv.y + 0.1 * albedo.z),
        vec2<f32>(uv.x + 0.2 * albedo.x, uv.y + 0.6), n);
    parity_put(&r, 38u, tangentToWorldNormalMap(out_dir * vec3<f32>(sign(determinant(tbn)), 1.0, 1.0), tbn));
    let material = Material(albedo, vec3<f32>(0.0), v[16], v[15], v[17], max(v[18], v[19])${FLEXLIGHT ? "" : `, vec3<f32>(0.0), vec3<f32>(1.0), 1.0, vec3<f32>(0.0), vec3<f32>(0.0), 0.5, 0.0, 0.0, vec3<f32>(0.0), 0.0, 0.0, 0.0, 0.03, 1.5,
        vec3<f32>(1.0), vec3<f32>(0.0)`});
    let ggx_n = normalize(- in_dir + out_dir);
    let lobes = ${FLEXLIGHT
        ? "bsdfLobes(in_dir, - in_dir, n_i, ggx_n, material, v[18], v[19], anisotropicFrame(material, n_i))"
        : `lobeWeights(in_dir, - in_dir, n_i, Facets(ggx_n, vec3<f32>(0.0), vec3<f32>(1.0), vec3<f32>(0.0)), ggx_n, vec3<f32>(0.0), anisotropicFrame(material, n_i),
            sheenProfile(- in_dir, n_i, material), CoatFrame(vec3<f32>(0.0), 0.0, 0.0, 0.0),
            material, v[18], v[19])`};
    r[41] = bitcast<u32>(lobes.v_dot_h);
    r[42] = bitcast<u32>(${FLEXLIGHT ? "lobes.n_dot_h" : "dot(n_i, ggx_n)"});
    parity_put(&r, 43u, lobes.refracted);
    parity_put(&r, 46u, lobes.F);
    r[49] = bitcast<u32>(${FLEXLIGHT ? "lobes.F_greyscale" : "rgb_to_greyscale(lobes.F)"});
    r[50] = bitcast<u32>(lobes.reflect_weight);
    r[51] = bitcast<u32>(lobes.diffuse_weight${FLEXLIGHT ? "" : ".x"});
    r[52] = bitcast<u32>(lobes.refract_weight${FLEXLIGHT ? "" : ".x"});
    r[53] = bitcast<u32>(lobes.p_diffuse);
    r[54] = bitcast<u32>(lobes.p_reflect);
    r[55] = bitcast<u32>(lobes.p_refract);
    var p_lobe = array<f32, 3>(lobes.p_diffuse, lobes.p_refract, lobes.p_reflect);
    for (var lobe = 0u; lobe < 3u; lobe++) {
        let side = (lobe == 1u && dot(n_i, out_dir) < 0.0) || (lobe != 1u && dot(n_i, out_dir) > 0.0);
        var throughput = vec3<f32>(0.0);
        if (p_lobe[lobe] > 1e-6 && side) {
            throughput = ${THROUGHPUT}(out_dir, ${FLEXLIGHT ? "" : "- in_dir, "}n_i, alpha, material, lobes, lobe);
        }
        parity_put(&r, 56u + 4u * lobe, throughput);
        r[59u + 4u * lobe] = bitcast<u32>(${DENSITY}(dot(n_i, out_dir), dot(out_dir, ggx_n), abs(dot(n, in_dir)), alpha,
            lobes, v[18], v[19], lobe${FLEXLIGHT ? "" : ", - in_dir, ggx_n, n_i, material"}));
    }
    let sample = sampleBSDF(in_dir, n, material, v[18], v[19], drawFacets(in_dir, n, material, random_state),
        random_state, vec2<f32>(0.0));
    parity_put(&r, 68u, sample.unit_direction);
    parity_put(&r, 71u, sample.throughput);
    r[74] = sample.random_state;
    r[75] = u32(sample.refracted);
    r[76] = sample.lobe;
    r[77] = bitcast<u32>(sample.pdf);
    for (var lobe = 0u; lobe < 3u; lobe++) {
        let connected = ${FLEXLIGHT ? "lobeBSDF" : "parity_toward"}(in_dir, out_dir, n, material, v[18], v[19], lobe,
            random_state);
        parity_put(&r, 78u + 4u * lobe, connected.throughput * connected.pdf);
        r[81u + 4u * lobe] = bitcast<u32>(connected.pdf);
    }
    parity_put(&r, 90u, ${FLEXLIGHT ? "BSDF" : "parity_face"}(in_dir, out_dir, n, vec3<f32>(v[9], v[10], v[11]),
        material, v[18], v[19], random_state));
    r[93] = u32(neeDecision(material, dot(n, - in_dir), v[18], v[19]));
    var a = Reservoir();
    a.seed = random_state;
    a.f = albedo;
    a.w = 0.5 + v[15];
    a.jac = 2.0;
    var b = Reservoir();
    b.seed = hash(random_state);
    b.f = albedo.yzx;
    b.w = 1.5;
    b.jac = 0.25 + v[16];
    var sel = Selection();
    sel.random_state = random_state;
    offerShifted(&sel, a, Shift(albedo, 1.0), 0.3 + 0.4 * v[16]);
    offerShifted(&sel, b, Shift(abs(out_dir), 0.5 + v[17]), 0.6);
    let reservoir = finalize(sel, 3.0);
    r[94] = reservoir.seed;
    r[95] = bitcast<u32>(reservoir.w);
    r[96] = bitcast<u32>(reservoir.c);
    parity_put(&r, 97u, reservoir.f);
    r[100] = bitcast<u32>(reservoir.jac);
    r[101] = bitcast<u32>(sel.w_sum);
    parity_put(&r, 102u, sel.color);
    r[105] = sel.random_state;
    r[106] = withEnd(reservoir, 1u, 3u, albedo).path;
    parity_put(&r, 107u, ${FLEXLIGHT ? "parity_beerLambert" : "beerLambert"}(v[18] + v[19], albedo));
    ${FLEXLIGHT ? "" : "parity_put(&r, 110u, pointLightRadiance(albedo, v[18], 1.0 + v[16]));"}
    let g_n = vec3<f32>(v[9], v[10], v[11]);
    let refracted = (dot(in_dir, g_n) <= 0.0) != (dot(out_dir, g_n) > 0.0);
    let pdf = 0.5 + v[17];
    ${FLEXLIGHT ? `parity_put(&r, 113u, skyBSDF(in_dir, out_dir, Surface(n, g_n, 0.0, material, false, 0u),
        vec2<f32>(v[18], v[19]), dot(in_dir, g_n) > 0.0, drawFacets(in_dir, n, material, random_state), pdf));
    var power = vec3<f32>(0.0);
    for (var lobe = 0u; lobe < 3u; lobe++) {
        if ((lobe == 1u) == refracted) {
            let l = lobeBSDF(in_dir, out_dir, n, material, v[18], v[19], lobe, random_state);
            power += l.throughput * (l.pdf * (1.0 / (1.0 + (l.pdf / pdf) * (l.pdf / pdf)))) / pdf;
        }
    }
    parity_put(&r, 116u, power);` : `
    parity_put(&r, 113u, parity_nee(in_dir, out_dir, n, material, v[18], v[19], refracted, pdf, false,
        random_state));
    parity_put(&r, 116u, parity_nee(in_dir, out_dir, n, material, v[18], v[19], refracted, pdf, true,
        random_state));`}
    ${FLEXLIGHT ? `let straight = bsdfLobes(in_dir, - in_dir, n_i, n_i, material, 1.0, 1.0, anisotropicFrame(material, n_i));
    let through = lobeThroughput(in_dir, n_i, alpha, material, straight, 1u) * straight.p_refract;
    parity_put(&r, 119u, select(vec3<f32>(0.0), through, straight.p_refract > 0.0));` : `
    parity_put(&r, 119u, straightThrough(material));`}
    let first = LightBounds(min(in_dir, out_dir), max(in_dir, out_dir) + albedo * 0.5, n, 1.0 + albedo.x,
        2.0 * albedo.y - 1.0);
    let second = LightBounds(min(n, g_n) - vec3<f32>(0.25), max(n, g_n) + vec3<f32>(albedo.z), g_n, albedo.z * v[15],
        1.0 - 2.0 * v[17]);
    let light_point = in_dir * (1.0 + 3.0 * v[16]) + g_n;
    let facing = out_dir * f32(v[17] < 1.0);
    var pick = albedo.y;
    var probability = 1.0;
    ${FLEXLIGHT ? `let shares = vec2<f32>(parity_importance(first, light_point, facing),
        parity_importance(second, light_point, facing));
    var child = 2u;
    if (!(shares.x == 0.0 && shares.y == 0.0)) {
        let total = shares.x + shares.y;
        child = u32(shares.y > 0.0 && pick * total >= shares.x);
        pick = min((pick * total - f32(child) * shares.x) / shares[child], 0.99999994);
        probability *= shares[child] / total;
    }
    r[122] = bitcast<u32>(shares.x);
    r[123] = bitcast<u32>(shares.y);
    r[124] = child;
    r[127] = bitcast<u32>(select(0.0, shares.x / (shares.x + shares.y), shares.x > 0.0));
    r[128] = bitcast<u32>(select(0.0, shares.y / (shares.x + shares.y), shares.y > 0.0));
    let toward = out_dir * (1.0 + v[15]);
    r[129] = bitcast<u32>(2.0 * (0.3 + albedo.x) * pow(length(toward), 3.0) / abs(dot(n * (1.0 + v[16]), toward)));
    let ratio = 3.0 * albedo.y / (0.5 + v[17]);
    r[130] = bitcast<u32>(select(1.0, 1.0 / (1.0 + ratio * ratio), 3.0 * albedo.y > 0.0));
    r[131] = bitcast<u32>(1.0);` : `
    r[122] = bitcast<u32>(importance(first, light_point, facing));
    r[123] = bitcast<u32>(importance(second, light_point, facing));
    r[124] = pickChild(first, second, light_point, facing, &pick, &probability);
    r[127] = bitcast<u32>(childShare(first, second, light_point, facing, 0u));
    r[128] = bitcast<u32>(childShare(first, second, light_point, facing, 1u));
    r[129] = bitcast<u32>(solidAngle(0.3 + albedo.x, n * (1.0 + v[16]), out_dir * (1.0 + v[15])));
    r[130] = bitcast<u32>(powerHeuristic(0.5 + v[17], 3.0 * albedo.y));
    r[131] = bitcast<u32>(powerHeuristic(0.5 + v[17], 0.0));`}
    let center = 2.0 * g_n;
    let radius = 0.5 + 2.0 * v[16];
    ${FLEXLIGHT ? `let sin2 = radius * radius / dot(center - in_dir, center - in_dir);
    var cone = 2.0;
    if (sin2 < 1.0) { cone = 1.0 - sqrt(1.0 - sin2); }
    r[132] = bitcast<u32>(1.0 / (2.0 * PI * cone));
    let cos_theta = 1.0 - albedo.x * cone;
    let sin_theta = sqrt(1.0 - cos_theta * cos_theta);
    parity_put(&r, 133u, tangentToWorld(vec3<f32>(sin_theta * cos(2.0 * PI * albedo.z), cos_theta,
        sin_theta * sin(2.0 * PI * albedo.z)), normalize(center - in_dir)));` : `
    r[132] = bitcast<u32>(sphereDensity(center, radius, in_dir));
    parity_put(&r, 133u, sampleSphere(center, radius, in_dir, albedo.x, albedo.z));`}
    r[125] = bitcast<u32>(pick);
    r[126] = bitcast<u32>(probability);
    let d_here = 0.5 + v[16];
    let d_start = 1.0 + v[17];
    let throughput = albedo * (1.0 + 2.0 * v[16]);
    let density = 0.25 + v[17];
    let r_c = 1.0 + 3.0 * albedo.x;
    let p_c = rgb_to_greyscale(albedo);
    let c_n = 2.0 * albedo.y;
    let c_pair = 0.5 + albedo.x;
    let c_sum = 3.0 + albedo.z;
    let p_pair = v[17] - 0.5;
    ${FLEXLIGHT ? `r[136] = bitcast<u32>(select(-1.0f, 1.0f, v[17] > 0.0f || dot(g_n, in_dir) < 0.0f));
    let geometry_density = abs(dot(g_n, out_dir)) / (d_here * d_here);
    let threshold = RESTIR_FOOTPRINT / (abs(dot(n, in_dir)) / (d_start * d_start));
    r[139] = u32(v[17] < 1.0 && v[15] < 1.0 && 400.0 * albedo.x * geometry_density * threshold <= 1.0f);
    r[140] = u32(400.0 * albedo.y > 0.0f && (v[17] == 0.0 || 400.0 * albedo.y * abs(dot(g_n, in_dir)) / (d_here * d_here) * threshold <= 1.0f));
    r[141] = u32(albedo.z - 0.2 > 0.0f && (v[15] == 0.0 || v[16] >= RESTIR_ROUGHNESS));
    let importancy_factor: vec3<f32> = throughput / density;
    r[142] = bitcast<u32>(clamp(max(importancy_factor.x, max(importancy_factor.y, importancy_factor.z)), 0.0f, 1.0f));
    let cap: f32 = mix(RESTIR_CAP, RESTIR_CAP_MIN, pow(albedo.x * v[17], RESTIR_DUPLICATION_ALPHA));
    r[144] = bitcast<u32>(r_c * p_c / (r_c * p_c + cap * albedo.z));
    r[145] = bitcast<u32>(cap * albedo.y / (cap * albedo.y + r_c * v[16]));
    let share: f32 = (c_n + c_pair) / c_sum;
    var canonical = 0.0;
    if (p_pair > 0.0f) {
        canonical += share * c_pair * p_pair / (c_pair * p_pair + c_n * albedo.x);
    }
    r[146] = bitcast<u32>(share * c_n * albedo.z / (c_n * albedo.z + c_pair * v[16]));
    r[147] = bitcast<u32>(canonical);
    r[137] = bitcast<u32>(geometry_density);
    r[138] = bitcast<u32>(threshold);
    r[143] = bitcast<u32>(cap);` : `r[136] = bitcast<u32>(facingSign(v[17], g_n, in_dir));
    r[142] = bitcast<u32>(survivalProbability(throughput, density));`}
    let t = mat3x3<f32>(in_dir, out_dir, g_n);
    let normals = mat3x3<f32>(n, n + 0.2 * v[16] * in_dir, n * (1.0 + v[17]) + 0.1 * g_n);
    let geometry_uvw = vec3<f32>(1.0 - 0.5 * albedo.x - 0.5 * albedo.y, 0.5 * albedo.x, 0.5 * albedo.y);
    let offset_ray_target = t[0] * geometry_uvw.x + t[1] * geometry_uvw.y + t[2] * geometry_uvw.z + 0.05 * albedo.z * n;
    let geometry_n: vec3<f32> = normalize(cross(t[1] - t[0], t[2] - t[0]));
    ${FLEXLIGHT ? `let edge1: vec3<f32> = t[1] - t[0];
    let edge2: vec3<f32> = t[2] - t[0];
    let edge3: vec3<f32> = t[2] - t[1];
    let min_edge_length: f32 = min(length(edge1), min(length(edge2), length(edge3)));
    let diffs: vec3<f32> = vec3<f32>(
        distance(offset_ray_target, t[0]),
        distance(offset_ray_target, t[1]),
        distance(offset_ray_target, t[2])
    );
    let angles: vec3<f32> = acos(abs(vec3<f32>(
        dot(geometry_n, normalize(normals[0])),
        dot(geometry_n, normalize(normals[1])),
        dot(geometry_n, normalize(normals[2]))
    )));
    let angle_tan: vec3<f32> = clamp(tan(angles), vec3<f32>(0.0f), vec3<f32>(PI * 0.25f));
    r[148] = bitcast<u32>(clamp(dot(diffs * angle_tan, geometry_uvw), 0.0f, min_edge_length * 0.125f));` : `r[148] = bitcast<u32>(geometryOffset(t[0], t[1], t[2], normals[0], normals[1], normals[2], geometry_n, geometry_uvw,
        offset_ray_target));`}
    let shadow_start = 2.0 * in_dir;
    let shadow = out_dir * (1.0 + 3.0 * v[16]) - in_dir;
    let light_offset = 0.1 * albedo.x * (1.0 - v[17]);
    ${FLEXLIGHT ? `parity_put(&r, 149u, n * (sign(dot(n, shadow_start - out_dir)) * light_offset));
    r[152] = bitcast<u32>(length(shadow) * (1.0f - 1e-4f));
    parity_put(&r, 153u, select(vec3<f32>(0.0), select(vec3<f32>(0.0), through, straight.p_refract > 0.0), material.ior == 1.0f) * albedo.z + (1.0f - albedo.z));` : `r[152] = bitcast<u32>(shadowLength(shadow));
    parity_put(&r, 153u, occluderTransmittance(in_dir, n, material, albedo.z));`}
    parity_results[id.x] = r;
}`;
// The renderer's module, whose material has a toon lobe, no blue-noise tensor bound and no surface of two closures
const MODULE = `import pathtracer;
export public uint fkBlueNoise(uint x, uint y, uint t) { return NOISE_UNBOUND; }
export public uint fkBlueNoiseSize() { return 512u; }
export public bool fkRoughGlassUsed() { return true; }
export public bool fkRoughDiffuseUsed() { return true; }
export public bool fkThinUsed() { return true; }
export public bool fkSheenUsed() { return true; }
export public bool fkVelvetUsed() { return true; }
export public bool fkAnisotropyUsed() { return true; }
export public bool fkTranslucencyUsed() { return true; }
export public bool fkCoatUsed() { return true; }
export public bool fkCoatBumpedUsed() { return true; }
export public bool fkMixedMetalUsed() { return true; }
export public bool fkCoatTintUsed() { return true; }
export public bool fkCoatPartUsed() { return true; }
export public Material fkClosureMaterial(uint offset, uint k) { Material material = {}; return material; }
export public float fkClosureWeight(uint offset, uint k) { return 0.0f; }
`;
// The kernel's WGSL as Slang: what each of its forms is there, every one of which it has
const SLANG = [
  [/const ROUGH_GLASS.*/, ""],
  [/@group.*parity_cases.*\n@group.*parity_results.*/, `struct ParityResult { uint r[${OUTPUTS}]; }
[[vk::push_constant]] cbuffer Parity { ParityCase* parity_cases; ParityResult* parity_results; uint parity_count; }`],
  [/struct ParityCase .*/, "struct ParityCase { float v[20]; uint random_state; }"],
  [/@compute @workgroup_size\(64\)/, '[shader("compute")] [numthreads(64, 1, 1)]'],
  [/@builtin\(global_invocation_id\) id: vec3<u32>/, "id: uint3 : SV_DispatchThreadID"],
  [/arrayLength\(&parity_cases\)/, "parity_count"],
  [/parity_results\[id.x\] = r/, "parity_results[id.x].r = r"],
  [/0\.0, 0\.0, 0\.0, 0\.03, 1\.5/, "0.0, float3(0.0), 0.0, 0.0, 0.03, 1.5"],
  [/(\w+): ptr<function, (.*)>,/, "inout $1: $2,"],
  [/\(\*r\)/g, "r"],
  [/([(,]\s*)&(\w)/g, "$1$2"],
  [/bitcast<u32>/g, "asuint"],
  [/\bf32\b/g, "float"],
  [/\bu32\b/g, "uint"],
  [/\b(?:vec|mat3x)([23])<float>/g, (form, n) => form.startsWith("mat") ? "float3x3" : `float${n}`],
  [/= array<float, 3>\((.*)\);/, ": float[3] = { $1 };"],
  [/array<(\w+), (\d+)>/g, "$1[$2]"],
  [/var (\w+) = (\w+)\(\);/g, "var $1: $2 = {};"],
  [/return SampleBSDF\(\);/, "return {};"],
  [/\bfn /g, "func "]
];
if (process.argv[2] === "--slang") {
  console.log(SLANG.reduce((code, [form, slang]) => {
    if (code.search(form) < 0) throw new Error(`the kernel has no ${form}`);
    return code.replace(form, slang);
  }, MODULE + LOBES + KERNEL));
  process.exit();
}

// Unsigned columns of the outputs, the others are floats
const UNSIGNED = [0, 1, 2, 8, 27, 29, 33, 74, 75, 76, 93, 94, 105, 106, 124, 139, 140, 141];

const lines = readFileSync(0, "utf8").trim().split("\n").map((line) => line.trim().split(/\s+/));
const inputs = new ArrayBuffer(lines.length * 21 * 4);
lines.forEach((line, i) => {
  new Float32Array(inputs, i * 84, 20).set(line.slice(0, 20).map(Number));
  new Uint32Array(inputs, i * 84 + 80, 1)[0] = Number(line[20]);
});
function print(results) {
  const words = new Uint32Array(results);
  const floats = new Float32Array(words.buffer);
  lines.forEach((line, i) => {
    if (!FLEXLIGHT) {
      // Radiance over a diffuse sphere integrates to its power, 4 * PI * intensity
      const radius = Math.fround(1 + Number(line[16])), area = 4 * Math.PI * radius ** 2;
      for (let channel = 0; channel < 3; channel++) {
        const power = 4 * Math.PI * Number(line[18]) * Number(line[12 + channel]);
        const emitted = floats[i * OUTPUTS + 110 + channel] * Math.PI * area;
        if (!(Math.abs(emitted - power) <= 1e-5 * Math.max(1, power))) throw new Error(`case ${i}: point light power mismatch`);
      }
    }
    const outputs = Array.from({ length: OUTPUTS }, (_, j) => j).filter((j) => j < 110 || j >= 113)
      .map((j) => (UNSIGNED.includes(j) ? words : floats)[i * OUTPUTS + j]);
    console.log(line.slice(0, 21).concat(outputs).join(" "));
  });
}
if (process.argv[2].endsWith(".spv")) {
  print(new Uint8Array(execFileSync(process.argv[3], [process.argv[2]], { input: new Uint8Array(inputs) })).buffer);
  process.exit();
}

Object.assign(globalThis, globals);
// Kept referenced: the device is torn down with the GPU object
const gpu = create([]);
const device = await (await gpu.requestAdapter({ powerPreference: "high-performance" })).requestDevice();
const buffer = (size, usage) => device.createBuffer({ size, usage });
const cases = buffer(inputs.byteLength, GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST);
const results = buffer(lines.length * OUTPUTS * 4, GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_SRC);
const readback = buffer(results.size, GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST);
device.queue.writeBuffer(cases, 0, inputs);
let source = readFileSync(process.argv[2], "utf8");
if (FLEXLIGHT) {
  source = source.replace("return vec3<f32>(lobes.refract_weight * G1_l * (1.0f - lobes.F_greyscale) / lobes.p_refract);",
    "return lobes.refract_weight * G1_l * material.albedo / lobes.p_refract;")
    .replace("mix(lobes.F, vec3<f32>(lobes.F_greyscale), lobes.colorless_reflection)", "lobes.F")
    .replace("n_dot_h * n_dot_h * (numerator - 1.0f) + 1.0f;\n    return numerator / max(PI * denom * denom, BIAS);",
      "(1.0f - n_dot_h) * (1.0f + n_dot_h) + numerator * n_dot_h * n_dot_h;\n" +
      "    return numerator / max(PI * denom * denom, 1.17549435e-38f);")
    .replace("let k: f32 = alpha * 0.5f;\n    return n_dot_x / max(n_dot_x * (1.0f - k) + k, BIAS);",
      "return smithG1(alpha, n_dot_x);")
    .replace("(1.0f - material.metallic);", "(1.0f - material.metallic) * (1.0f - fresnel(abs(v_dot_h), eta_i, eta_o));")
    .replace("max(diffuse_weight * (1.0f - F_greyscale), 0.0f);", "max(diffuse_weight, 0.0f);")
    .replace("= material.transmission;",
      "= material.transmission * (1.0f - material.metallic) * (1.0f - fresnel(abs(v_dot_h), eta_i, eta_o));")
    .replace("max(refract_weight * (1.0f - F_greyscale) * sign(length(refracted)), 0.0f);",
      "max(refract_weight * sign(length(refracted)), 0.0f);");
  source += source.match(/fn beerLambert\([^]*?\n\}/)[0]
    .replace("beerLambert", "parity_beerLambert")
    .replace("instance_index: u32", "absorption: vec3<f32>")
    .replace("instance_material[instance_index].albedo", "absorption");
}
const module = device.createShaderModule({ code: (FLEXLIGHT ? LIGHT_TREE : LOBES + NOISE + CLOSURES) + source
    + KERNEL });
const pipeline = device.createComputePipeline({ layout: "auto", compute: { module, entryPoint: "parity" } });
const bindGroup = device.createBindGroup({
  layout: pipeline.getBindGroupLayout(0),
  entries: [{ binding: 0, resource: { buffer: cases } }, { binding: 1, resource: { buffer: results } }]
});
const encoder = device.createCommandEncoder();
const pass = encoder.beginComputePass();
pass.setPipeline(pipeline);
pass.setBindGroup(0, bindGroup);
pass.dispatchWorkgroups(Math.ceil(lines.length / 64));
pass.end();
encoder.copyBufferToBuffer(results, 0, readback, 0, results.size);
device.queue.submit([encoder.finish()]);
await readback.mapAsync(GPUMapMode.READ);
print(readback.getMappedRange());
