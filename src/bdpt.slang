implementing pathtracer;

#ifdef FK_HELD
#define HELD __constref
#else
#define HELD
#endif

#if defined(FK_BDPT) && defined(FK_RESTIR_PASSES)
// Bidirectional path tracing: per camera sample one light subpath y_0 .. and one camera subpath z_0 .. (z_0 the lens),
// every connection of s light and t camera vertices, light tracing (t = 1) splatted, weighed by MIS through the
// recursive partial weights dVCM and dVC (Georgiev 2012, vertex connection alone)
// k = s + t - 1 edges, at most maxBounces + 2 as the path tracer's; every strategy evaluates the path tracer's
// integrand: f(v, l) |ns.l| / |ng.l| per vertex, v toward the camera along the full path, its material shaded as seen
// from that neighbour; geometric cosines per edge
// MIS densities are deterministic functions of the path, the same in every strategy, so that the weights of the
// strategies sampling a path sum to 1; the throughputs divide by the densities that sampled them
// The camera's density is the whole image's (pbrt-v3), one light subpath per camera sample: no light subpath count in
// any weight; the direct view of an emitter (s = 0, t = 2) weighs 1 as the path tracer's glow, s = 1 with t = 1 none
// Full BDPT does not support per-ray-kind visibility (veiledUsed: hosts fall back to PT); bdptLightSample still
// unpacks lightVeils defensively so sampleLightTree's veil bits never corrupt delta light densities or leak veiled lights

// Light subpath vertices kept for connections, y_1 .. y_BDPT_VERTICES, one per bounce of the longest path
static const uint BDPT_VERTICES = LAST_VERTEX + 1u;
// Light subpath noise addresses past every camera bounce's: y_0's, then per surface met its sampling and its shading
// seen from the camera's side
static const uint BDPT_LIGHT_ADDRESS = 128u;
// Surfaces either subpath meets at most, vertices and passes
static const uint BDPT_SURFACES = 64u;
// Lamps of this radius or more, the sun's sphere 1e9 away, start no light subpath
static const float BDPT_SUN = 1.0e4f;
// Flagging the lobe surfaceAtPath is asked with at a light subpath's vertex, which no camera path reaches: where the
// renderer keeps a hit's closures, so that the camera path's vertex keeps its own meanwhile, and its denoising guides,
// which take none of it; the lobe past the flag LOBE_NONE, depth 1, as a camera ray's first bounce
public static const uint LOBE_LIGHT = 16u;

// Power heuristic
[ForceInline] func bdptMis(x: float) -> float { return x * x; }
// The least density of a lobe in the weights, which any density alike for all strategies keeps whole: the one height of
// rough glass's facets lets next to nothing leave along the face, height^Lambda, and 1 over it was no number
static const float BDPT_LEAST_DENSITY = 1e-12f;
// The partial weights dVCM and dVC, sums of squares, are kept by their roots: rough glass of an IOR near 1 has
// densities of a million, whose squares over a path leave a float's range, and infinity times a density of 0 is no
// number. The root of a sum of squares, a, b >= 0, by the larger, so that no square leaves it either
[ForceInline] func bdptRoot(a: float, b: float) -> float {
    let most: float = max(a, b);
    let ratio: float = min(a, b) / max(most, LEAST_NORMAL);
    return most * sqrt(1.0f + ratio * ratio);
}
// The tests' switch: FK_BDPT_STRATEGY one kind of strategy alone, unweighted, the light subpath untraced for s = 0
// (1 s = 0, 2 s = 1, 3 t = 1, 4 s, t >= 2)
#ifndef FK_BDPT_STRATEGY
#define FK_BDPT_STRATEGY 0
#endif
[ForceInline] func bdptStrategy(w: float, kind: uint) -> float {
    return select(select(0.0f, 1.0f, kind == uint(FK_BDPT_STRATEGY)), w, FK_BDPT_STRATEGY == 0);
}

// The path tracer's limits of bounces by kind, the transparent's T - 1 (T = 0 as 1): it scatters at a vertex as the
// kinds of the lobes sampled at the vertices before it allow, the last scattering vertex, next to the light, by every
// lobe. A path's kinds labelling its vertices but the last scattering one, and its transparent passes on every edge but
// the last, the light's, are within the limits for every strategy sampling it or for none
func bdptLimits<S: IScene>(scene: S) -> uint {
    let limits: uint = scene.bounceLimits();
    return limits - select(0u, 1u << BOUNCE_TRANSPARENT, extractBits(limits, BOUNCE_TRANSPARENT, 5u) > 0u);
}

// Whether a camera's path may pass no further: past the limit of transparent passes emission is met alone; past a
// vertex sampling light, no delta, its next vertex tells, as its shadow rays pass without limit
[ForceInline] func bdptPassed(prev_delta: bool, counts: uint, limits: uint) -> bool {
    return prev_delta && !withinLimits(counts & (31u << BOUNCE_TRANSPARENT), limits);
}

// A light subpath's vertex y_index: its surface hit (instance_index == UINT_MAX in a medium) and point, the unit
// direction toward y_index-1, throughput reaching it, partial weights (y_1's without y_0's light-tree density), noise
// address, phase g (in a medium) or triangle size (on a surface), and bounce counts
public struct BdptVertex {
    public float2 uv;
    public uint instance_index;
    public uint triangle_index;
    public float distance;
    public float3 p;
    public float3 l;
    public float3 beta;
    public float dvcm;
    public float dvc;
    public uint state;
    public float g_size;
    // The bounces by kind of y_2 .. y_index-1 and the transparent passes on the edges from y_1 on
    public uint counts;
}
[ForceInline] func bdptIsMedium(HELD v: BdptVertex) -> bool { return v.instance_index == UINT_MAX; }
// Where the camera's rays aim from a scattering vertex in a medium (samplePhaseAimed), as from the path tracer's: its lobe,
// of the point alone, so that both subpaths ask one density of it. A light vertex keeps it in what only surfaces have
[ForceInline] func bdptAim<S: IScene>(scene: S, p: float3, g: float) -> float4 {
    if (!scene.aimUsed() || withinSubsurface(scene, g)) return float4(0.0f);
    return scene.aim(p);
}
[ForceInline] func bdptAimOf(HELD v: BdptVertex) -> float4 { return float4(v.uv, v.distance, asfloat(v.triangle_index)); }
// Where the camera's rays aim from an opaque surface vertex (aimLobe), matching walkPaths where neeDecision holds: of its lifted point alone
[ForceInline] func bdptSurfaceAim<S: IScene>(scene: S, HELD surface: Surface, HELD nee: BdptNee) -> float4 {
    if (!scene.aimUsed() || (fullTarget() && surfaceClosureCount(surface) >= 2u)
        || bdptHairy(scene, surface) || surface.material.transmission > 0.0f
        || isTranslucent(surface.material)) return float4(0.0f);
    return scene.aim(nee.p + nee.offset * nee.smooth_n);
}

// A vertex as the light tree samples from it: its point, its smooth and geometry normals and lift (all 0 in a medium),
// light all around it
struct BdptNee {
    float3 p;
    float3 smooth_n;
    float3 geometry_n;
    float offset;
    bool sided;
}

// The light subpath's start y_0: its point, slot and cosine toward y_1, or the light at infinity it comes from
public struct BdptStart {
    public float3 p;
    public uint slot;
    public float cos;
    // 0 an emitter, omega its normal at y_0, 1 the sky, 2 the sun, the two at infinity toward omega, 3 a soft lamp, a
    // beam toward -omega, 4 a delta point or spot lamp at p
    public uint kind;
    public float3 omega;
    public float4 lamp;  // A soft lamp's centre and radius
    public float size;  // What its ray's start errs by (offFace), 0 of a soft lamp, delta lamp or at infinity, starting past a margin
    // For a world reading Light Path: the lobe y_1 scatters by toward y_2, and the one light crossing its face takes
    public uint first;
    public uint crossing;
    public uint limit;  // The lamp's own limit of bounces, UINT_MAX none; the world's asked by its shader (bdptSky)
}

// The world as the ray leaving a vertex at depth by a bounce of row kind sees it toward dir, crossing the lobe across its
// face
func bdptWorld<S: IScene>(scene: S, dir: float3, depth: uint, kind: uint, crossing: uint) -> float3 {
    return scene.env_map_sample(dir, depth, select(select(LOBE_DIFFUSE, LOBE_REFLECT, kind == 1u), crossing, kind == 2u));
}
// The lobe light crossing a surface's face takes
func bdptCrossing(HELD surface: Surface) -> uint {
    return select(LOBE_REFRACT, LOBE_DIFFUSE_TRANSMISSION, isTranslucent(surface.material) && !(surface.material.transmission > 0.0f));
}
// What the sky a light subpath started from adds to its throughput, 1 where it holds its radiance: a world reading Light
// Path as y_1 sees it at depth, joined by a bounce of row kind or, past y_1, by the lobe sampled there
func bdptSky<S: IScene>(scene: S, HELD start: BdptStart, y_index: uint, kind: uint, depth: uint) -> float3 {
    if (!scene.worldReadsPath() || start.kind != 1u) return float3(1.0f);
    if (y_index >= 2u) return scene.env_map_sample(start.omega, depth, start.first);
    return bdptWorld(scene, start.omega, depth, kind, start.crossing);
}

// A light vertex's surface seen from origin, its neighbour toward the camera, along in_dir, which their points don't
// tell where both round to one, its colours RGB
func bdptShade<S: IScene>(scene: S, HELD vertex: BdptVertex, origin: float3, in_dir: float3) -> Surface {
    return scene.surfaceAtPath(Hit(vertex.uv, vertex.instance_index, vertex.triangle_index, 0u, vertex.distance),
        origin, vertex.state, 0.0f, 1u, LOBE_NONE | LOBE_LIGHT, in_dir, float2(-1.0f));
}

// Whether any surface has a bump, as the scene's reliefUsed
#ifdef FK_NOISE_LINKED
extern public bool fkReliefUsed();
#endif
[ForceInline] func bdptRelief() -> bool {
    __target_switch {
#ifdef FK_NOISE_LINKED
    case spirv: return fkReliefUsed();
#endif
    case cuda: __intrinsic_asm "fcptReliefUsed()";
    case cpp: __intrinsic_asm "fcptReliefUsed()";
    default: return true;
    }
}

// Face a surface in place for a ray arriving along in_dir, meet its groove, other whether on its other side, and return
// its eta
[ForceInline] func bdptFace(inout surface: Surface, in_dir: float3, wavelength: float, out other: bool) -> float2 {
    facingRay(surface, in_dir);
    let n: float3 = surface.smooth_n;
    if (bdptRelief()) reliefMet(surface, in_dir, true);
    other = any(surface.smooth_n != n); // Only the draw changes it; a side of its very bits is as good as the bump's own
    return wavelengthEta(surface.material, dot(surface.smooth_n, - in_dir), wavelength);
}
[ForceInline] func bdptFace(inout surface: Surface, in_dir: float3, wavelength: float) -> float2 {
    var other: bool;
    return bdptFace(surface, in_dir, wavelength, other);
}

// Light sampled all around the surface
func bdptSided(HELD surface: Surface) -> bool {
    return isTranslucent(surface.material) || surface.material.transmission > 0.0f;
}

// The kind of bounce a BSDF slot's lobe makes toward a direction across the face or not, the path tracer's bounceKind:
// 0 diffuse (the diffuse reflected, sheen, diffuse toon), 1 glossy (reflection, coat, glossy toon), 2 transmission
// (refraction, the diffuse through); 6 times it the kind's count's bits
func bdptSlotKind(i: uint, refracted: bool) -> uint {
    return select(select(0u, 1u, i == 2u || i == 5u), 2u, i == 1u || (i == 0u && refracted));
}

// f(v, l) * |ns.l| toward out_dir of v = -in_dir at the wavelength's indices by the kind of bounce (rows), the facets drawn
// from v by the surface's random_state: the path tracer's light sample of unit radiance lobe by lobe, unweighted
[noinline] func bdptTerms(HELD surface: Surface, in_dir: float3, out_dir: float3, wavelength: float) -> float3x3 {
    var faced: Surface = surface;
    let eta: float2 = bdptFace(faced, in_dir, wavelength);
    var f: float3x3 = float3x3(0.0f);
    var covered: bool = false;
    if (coatUsed()) {
        var material: Material = faced.material;
        var total: float = 1.0f;
        if (fullTarget() && surfaceClosureCount(faced) >= 2u) {
            let picked: ClosurePick = closuresPick(in_dir, faced.smooth_n, surfaceClosureOffset(faced),
                surfaceClosureRaw(faced), wavelength, faced.random_state);
            material = picked.material;
            total = picked.total;
        }
        covered = total > 0.0f && coatCovers(material, faced.random_state);
        if (covered) {
            let to: Toward[2] = {Toward(out_dir, 1.0f, false, false, float3(0.0f)), Toward(out_dir, 0.0f, false, false, float3(0.0f))};
            var c_lit: float3x3[2];
            var coat_flags: uint;
            coatOn(faced, material, in_dir, wavelength, uint2(0u), to, c_lit, coat_flags, false, 1u);
            f = c_lit[0] * total;
        }
    }
    if ((covered && !(fullTarget() && surfaceClosureCount(faced) >= 2u)) || (bdptRelief() && reliefStops(faced, out_dir))) return f;
    let refracted: bool = dot(faced.geometry_n, - in_dir) * dot(faced.geometry_n, out_dir) <= 0.0f;
    var terms: float3[6];
    var pdfs: float[6];
    if ((fullTarget() && surfaceClosureCount(faced) >= 2u)) {
        var density: float;
        var rough: bool;
        mixLobes(in_dir, out_dir, faced.smooth_n, surfaceClosureOffset(faced), surfaceClosureRaw(faced),
            wavelength, refracted, faced.random_state, terms, pdfs, density, rough);
    } else {
        BSDF(in_dir, out_dir, faced.smooth_n, faced.material, eta.x, eta.y, refracted,
            pathFacets(in_dir, faced.smooth_n, faced.material, faced.random_state, wavelength), faced.random_state,
            terms, pdfs);
        for (var i: uint = 0u; i < 6u; i++) terms[i] *= pdfs[i];
        metalGlossy(faced.material, terms, pdfs);
    }
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) f[bdptSlotKind(i, refracted)] += terms[i];
    }
    return f;
}

// A material's MIS densities toward out_dir by the kind of bounce: its lobes' with the pair's own half vector as the
// facets, a coat's mirror and refracted underlay summed by its share, 0 for delta lobes
// One function in SPIR-V, as passWalk: copied into 92 calls it made most of the program
[noinline] func bdptLobesDensity<S: IScene>(scene: S, in_dir: float3, out_dir: float3, n: float3, HELD material: Material,
    eta: float2, refracted: bool, aim: float4 = float4(0.0f), gn: float3 = float3(0.0f)) -> float3 {
    let n_i: float3 = select(n, - n, dot(n, in_dir) > 0.0f);
    if (coatUsed() && material.coat > 0.0f) {
        let ior: float = max(material.coat_ior, 1.0f);
        let thick: bool = material.transmission > 0.0f && !isThin(material);
        let g_n: float3 = select(n, gn, any(gn != float3(0.0f)));
        let in_glass: bool = thick && dot(g_n, in_dir) > 0.0f;
        let out_air: bool = select(dot(n_i, out_dir) > 0.0f, dot(g_n, out_dir) > 0.0f, thick);
        let n_air: float3 = select(n_i, - n_i, in_glass);
        let n_c0: float3 = select(n_air, coatNormal(material, n_air), ior > 1.0f);
        let over: float3 = 2.0f * dot(n_c0, n_air) * n_air;
        let own_groove: bool = ior > 1.0f && dot(material.coat_normal, material.coat_normal) > 0.0f && dot(over, over) < 4.0f * (1.0f - BIAS);
        let sides: uint = select(1u, 2u, own_groove);
        var lobes: float3 = float3(0.0f);
        var throughputs: float3[6];
        var pdfs: float[6];
        if (!in_glass) for (var s: uint = 0u; s < sides; s++) {
            let n_c: float3 = select(n_c0, over - n_c0, s == 1u);
            lobes.y += select(1.0f, 0.5f, own_groove) * material.coat
                * coatMirror(- in_dir, out_dir, n_c, material.coat_roughness * material.coat_roughness, ior);
        }
        let both: bool = (material.transmission > 0.0f && isThin(material)) || (!(material.transmission > 0.0f) && isTranslucent(material));
        for (var p: uint = 0u; p < 2u; p++) {
            let w: float = select(material.coat, 1.0f - material.coat, p == 1u);
            if (!(w > 0.0f) || (refracted && !(material.transmission > 0.0f || isTranslucent(material)))) continue;
            let n_in: uint = select(1u, sides, p == 0u && !in_glass);
            let flip_out: bool = both && dot(n_i, out_dir) < 0.0f;
            let coat_out: bool = p == 0u && (out_air || flip_out);
            let n_out: uint = select(1u, sides, coat_out);
            let share_s: float = w / float(n_in * n_out);
            let n_g: float = select(eta.y, eta.x, dot(n, in_dir) > 0.0f && material.transmission > 0.0f);
            let net_eta: float2 = select(eta, select(float2(1.0f, n_g), float2(n_g, 1.0f), in_glass), thick);
            let eta_b: float2 = select(eta, select(net_eta, select(float2(ior, n_g), float2(n_g, ior), in_glass), refracted || !in_glass), p == 0u && thick);
            var mat_b: Material = material;
            if (p == 0u && ior > 1.0f && material.coat_roughness > 0.0f) {
                let cr: float = material.coat_roughness;
                if (mat_b.roughness > 0.0f)
                    mat_b.roughness = min(1.0f, sqrt(mat_b.roughness * mat_b.roughness + cr * cr));
#ifdef FK_TOON
                if (mat_b.toon.x < 0.0f) {
                    let a0: float = clamp(mat_b.toon.y / mat_b.toon.x, 1e-5f, 1.0f);
                    let s0: float = clamp(mat_b.toon.z / mat_b.toon.x, 0.0f, 1.0f);
                    let da: float = cr * cr * (2.0f * INV_PI);
                    let ds: float = cr * (2.0f * INV_PI);
                    mat_b.toon = float3(mat_b.toon.x,
                        mat_b.toon.x * min(1.0f, sqrt(a0 * a0 + da * da)),
                        mat_b.toon.x * min(1.0f, sqrt(s0 * s0 + ds * ds)));
                }
#endif
            }
            for (var si: uint = 0u; si < n_in; si++) {
                let n_ci: float3 = select(n_c0, over - n_c0, si == 1u);
                if (p == 0u && !in_glass && !(dot(n_ci, in_dir) < 0.0f)) continue;
                let x: float3 = select(refract(in_dir, n_ci, 1.0f / ior), in_dir, p == 1u || in_glass);
                if (dot(x, x) == 0.0f || (p == 0u && !in_glass && !(dot(n_air, x) < 0.0f))) continue;
                for (var so: uint = 0u; so < n_out; so++) {
                    let n_co: float3 = select(n_c0, over - n_c0, so == 1u) * select(1.0f, -1.0f, flip_out);
                    if (coat_out && !(dot(n_co, out_dir) > 0.0f)) continue;
                    let y: float3 = select(- refract(- out_dir, n_co, 1.0f / ior), out_dir, !coat_out);
                    let n_out_air: float3 = n_air * select(1.0f, -1.0f, flip_out);
                    if (dot(y, y) == 0.0f || (coat_out && !(dot(n_out_air, y) > 0.0f))) continue;
                    let flux: float = select(1.0f, coatFlux(n_out_air, ior, y, out_dir), coat_out);
                    let h_xy: float3 = select(reflectedHalf(x, y), crossedHalf(- x, y, n_i, eta_b.x, eta_b.y, mat_b), refracted);
                    BSDF(x, y, n, mat_b, eta_b.x, eta_b.y, refracted, facetsAt(x, n_i, h_xy, mat_b), 0u, throughputs, pdfs);
                    metalGlossy(mat_b, throughputs, pdfs);
                    for (var i: uint = 0u; i < 6u; i++) if (pdfs[i] > 0.0f) lobes[bdptSlotKind(i, refracted)] += share_s * pdfs[i] * flux;
                }
            }
        }
        return max(lobes, float3(BDPT_LEAST_DENSITY));
    }
    let h: float3 = select(reflectedHalf(in_dir, out_dir), crossedHalf(- in_dir, out_dir, n_i, eta.x, eta.y, material),
        refracted);
    // Rough glass's facets stand by one number at every vertex, alike for all strategies
    var throughputs: float3[6];
    var pdfs: float[6];
    BSDF(in_dir, out_dir, n, material, eta.x, eta.y, refracted, facetsAt(in_dir, n_i, h, material), 0u, throughputs, pdfs);
    let aiming: bool = scene.aimUsed() && aim.w > 0.0f && !refracted && dot(aim.xyz, n) * dot(n, - in_dir) > 0.0f;
    if (aiming) for (var i: uint = 0u; i < 6u; i++) if (pdfs[i] > 0.0f) throughputs[i] *= pdfs[i];
    metalGlossy(material, throughputs, pdfs);
    var density: float3 = float3(0.0f);
    var all: float = 0.0f;
    var kind_f: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) {
            let k: uint = bdptSlotKind(i, refracted);
            density[k] += select(pdfs[i], max(pdfs[i], BDPT_LEAST_DENSITY), roughGlassUsed());
            if (aiming && i != 1u) {
                let f: float = rgb_to_greyscale(throughputs[i]);
                all += f;
                kind_f[k] += f;
            }
        }
    }
    if (aiming) {
        let q: float = scene.aimShare();
        density *= 1.0f - q;
        if (all > 0.0f) density += (q * aimPdf(aim, out_dir) / all) * kind_f;
    }
    return density;
}

// What rough glass's and brushed metal's facets bounce on toward out_dir, which bdptTerms leaves out as two strategies
// alone hold it: the camera's ray, s = 0, and the light sample of PDF direct, s = 1, 0 where no ray competes with it. By
// the one density p of the last bounce, w = 1 / (1 + Mis(p / direct)), the ray's 1 / (1 + Mis(direct / p))
[noinline] func bdptOnward(HELD surface: Surface, in_dir: float3, out_dir: float3, wavelength: float, direct: float) -> float3 {
    var faced: Surface = surface;
    let eta: float2 = bdptFace(faced, in_dir, wavelength);
    if ((!(fullTarget() && surfaceClosureCount(faced) >= 2u) && coatCovers(faced.material, faced.random_state))
        || (bdptRelief() && reliefStops(faced, out_dir))) return float3(0.0f);
    let refracted: bool = dot(faced.geometry_n, - in_dir) * dot(faced.geometry_n, out_dir) <= 0.0f;
    return facetsToward(in_dir, out_dir, faced, wavelength, eta, refracted,
        pathFacets(in_dir, faced.smooth_n, faced.material, faced.random_state, wavelength),
        select(1.0f, direct, direct > 0.0f), direct > 0.0f, false);
}

// What a groove's sides bounce on toward a light sample of the density, 0 of a light without size, against the camera's ray,
// which alone else holds it, by its last bounce's; without what leaves by the kinds hidden
[noinline] func bdptBounced(HELD surface: Surface, in_dir: float3, out_dir: float3, wavelength: float, density: float, hidden: uint = 0u)
    -> float3 {
    var faced: Surface = surface;
    let eta: float2 = bdptFace(faced, in_dir, wavelength);
    if (coatUsed()) {
        var material: Material = faced.material;
        var total: float = 1.0f;
        var part: float = 1.0f;
        if (fullTarget() && surfaceClosureCount(faced) >= 2u) {
            let picked: ClosurePick = closuresPick(in_dir, faced.smooth_n, surfaceClosureOffset(faced),
                surfaceClosureRaw(faced), wavelength, faced.random_state);
            material = picked.material;
            total = picked.total;
            part = closureShare(surfaceClosureOffset(faced), surfaceClosureCount(faced), faced.random_state, total);
        }
        if (total > 0.0f && coatCovers(material, faced.random_state)) {
            let to: Toward[2] = {
                Toward(out_dir, select(1.0f, density / part, density > 0.0f), density > 0.0f, false, float3(0.0f)),
                Toward(out_dir, 0.0f, false, false, float3(0.0f))};
            var c_lit: float3x3[2];
            var coat_flags: uint;
            coatOn(faced, material, in_dir, wavelength, uint2(hidden, 0u), to, c_lit, coat_flags, false, 2u);
            return (c_lit[0][0] + c_lit[0][1] + c_lit[0][2]) * total;
        }
    }
    if (surfaceGroove(faced) == 0.0f) return float3(0.0f);
    let facets: Facets = pathFacets(in_dir, faced.smooth_n, faced.material, faced.random_state, wavelength);
    return reliefToward(in_dir, out_dir, faced, wavelength, eta, facets, select(1.0f, density, density > 0.0f),
        density > 0.0f, false, hidden);
}

// The MIS densities of sampling out_dir from v = -in_dir by the kind of bounce, closures by their weights' shares, at
// hero's indices
[noinline] func bdptSideDensity<S: IScene>(scene: S, HELD faced: Surface, in_dir: float3, out_dir: float3, wavelength: float,
    aim: float4 = float4(0.0f)) -> float3 {
    let refracted: bool = dot(faced.geometry_n, - in_dir) * dot(faced.geometry_n, out_dir) <= 0.0f;
    let count: uint = surfaceClosureCount(faced);
    if (!(fullTarget() && count >= 2u)) {
        return bdptLobesDensity(scene, in_dir, out_dir, faced.smooth_n, faced.material,
            wavelengthEta(faced.material, dot(faced.smooth_n, - in_dir), wavelength), refracted, aim, faced.geometry_n);
    }
    let offset: uint = surfaceClosureOffset(faced);
    var total: float = 0.0f;
    var density: float3 = float3(0.0f);
    for (var k: uint = 0u; k < count; k++) {
        let closure: Material = closureAt(offset, k, surfaceFlipped(faced));
        let weight: float = closureWeight(offset, k);
        total += weight;
        // Each closure refracts by its own IOR
        let eta: float2 = wavelengthEta(closure, dot(faced.smooth_n, - in_dir), wavelength);
        density += weight * bdptLobesDensity(scene, in_dir, out_dir, faced.smooth_n, closure, eta, refracted, float4(0.0f), faced.geometry_n);
    }
    return select(float3(0.0f), density / total, total > 0.0f);
}

// Those of a bump by the chances its groove shows v either side, as reliefMet draws it: what of them the groove stops
// counts, as the weights ask no more than one density for all strategies
[noinline] func bdptDensity<S: IScene>(scene: S, HELD surface: Surface, in_dir: float3, out_dir: float3, wavelength: float,
    aim: float4 = float4(0.0f)) -> float3 {
    var faced: Surface = surface;
    facingRay(faced, in_dir);
    var G: float3;
    var shown: float;
    let grooved: bool = bdptRelief() && reliefShown(faced, in_dir, G, shown, true);
    let p: float = clamp(shown, 0.0f, 1.0f);
    var density: float3 = float3(0.0f);
    for (var side: uint = 0u; side < select(1u, 2u, grooved); side++) {
        if (side == 1u) faced.smooth_n = reliefOther(faced.smooth_n, G);
        density += select(1.0f, select(p, 1.0f - p, side == 1u), grooved)
            * bdptSideDensity(scene, faced, in_dir, out_dir, wavelength, aim);
    }
    return density;
}

// A camera vertex's in a medium keeps its aim where a surface has its smooth normal and offset
[ForceInline] func bdptAimAt(HELD surface: Surface) -> float4 { return float4(surface.smooth_n, surface.geometry_offset); }
// A vertex's forward and reverse MIS densities by the kind of bounce, a phase function's symmetric but for the camera's
// aim, which a medium's vertex has forward, asked for the camera's alone
[noinline] func bdptVertexDensities<S: IScene>(scene: S, HELD surface: Surface, medium: bool, g: float, in_dir: float3, out_dir: float3,
    hero: float, out forward: float3, out reverse: float3, aim_forward: float4 = float4(0.0f), aim_reverse: float4 = float4(0.0f)) {
    if (medium) {
        forward = float3(phaseHG(g, dot(in_dir, out_dir)), 0.0f, 0.0f);
        reverse = forward;
        if (scene.aimUsed()) forward.x = aimedPdf(scene, bdptAimAt(surface), reverse.x, out_dir);
        return;
    }
    for (var k: uint = 0u; k < 2u; k++) {
        let d: float3 = bdptDensity(scene, surface, select(in_dir, - out_dir, k == 1u),
            select(out_dir, - in_dir, k == 1u), hero, k == 1u ? aim_reverse : aim_forward);
        if (k == 0u) forward = d;
        else reverse = d;
    }
}

// The share the sample toward o of the side met from the light at l, other or not, has of light vertex's either side's, over
// the chance of that side, by the kind of its lobe: w_m / q_m = D_m / (q_n D_n + q_n' D_n'), or 1 / q_m of a lobe without
// spread, where the camera from o meets that side too (camera_other). The sides as drawn, not the nearer by its normal: where
// the two are one but for rounding, that was the side not met, 1 / q_m of 1e7
func bdptGrooved<S: IScene>(scene: S, HELD surface: Surface, HELD camera: Surface, camera_other: bool, l: float3, o: float3, other: bool,
    wavelength: float, delta: bool, kind: uint) -> float {
    if (reliefStops(camera, l)) return 0.0f;
    var faced: Surface = surface;
    facingRay(faced, - l);
    var G: float3;
    var shown: float;
    if (!reliefShown(faced, - l, G, shown, true)) return 1.0f;
    let p: float = clamp(shown, 0.0f, 1.0f);
    if (delta) return select(0.0f, 1.0f / select(p, 1.0f - p, other), other == camera_other);
    var drawn: float = 0.0f;
    var total: float = 0.0f;
    for (var side: uint = 0u; side < 2u; side++) {
        if (side == 1u) faced.smooth_n = reliefOther(faced.smooth_n, G);
        let d: float = bdptSideDensity(scene, faced, - l, o, wavelength)[kind];
        if ((side == 1u) == other) drawn = d;
        total += select(p, 1.0f - p, side == 1u) * d;
    }
    return select(0.0f, drawn / total, drawn > 0.0f && total > 0.0f);
}

// Counts of bounces by kind summed field by field, each at most 31 as counted keeps it
func bdptAdd(a: uint, b: uint) -> uint {
    var sum: uint = 0u;
    for (var bits: uint = 0u; bits <= BOUNCE_TRANSPARENT; bits += 6u)
        sum |= min(extractBits(a, bits, 5u) + extractBits(b, bits, 5u), 31u) << bits;
    return sum;
}
// The depth hooks are asked with past bounces of a path's and the transparent passes among counts, as seenDepth's
[ForceInline] func bdptDepth<S: IScene>(scene: S, bounces: uint, counts: uint) -> uint {
    return bounces + select(0u, extractBits(counts, BOUNCE_TRANSPARENT, 5u) << 16u, scene.passesSeen());
}
// The surfaces a connection edge crosses short of its end, each a transparent pass of the path tracer's sampled edges:
// lamps and straight passes; own, the surface the edge leaves (none from the camera), never met again, as its shadow
// query has it; traced where the limits or the world it started from ask for them, added onto counts
func bdptEdge<S: IScene>(scene: S, HELD start: BdptStart, limits: uint, origin: float3, target: float3, own: Hit,
    inout counts: uint) -> uint {
    var told: uint = counts;
    if (extractBits(limits, BOUNCE_TRANSPARENT, 5u) < 30u
        || (scene.passesSeen() && scene.worldReadsPath() && start.kind == 1u)) {
        let toward: float3 = target - origin;
        let reach: float = length(toward);
        var ray: Ray = Ray(origin, normalize(toward));
        var along: float = 0.0f;
        var left: Hit = own;
        for (var passes: uint = 0u; passes < 32u; passes++) {
            let hit: Hit = scene.traverseInstanceBVH(ray, true, reach - along, left.is_point_light == 0u, left, false,
                KIND_CAMERA, along);
            if (hit.instance_index == UINT_MAX || !(hit.distance < reach - along)) break;
            along += hit.distance; ray.origin += hit.distance * ray.unit_direction; left = hit;
            told = counted(told, BOUNCE_TRANSPARENT);
        }
        if (extractBits(limits, BOUNCE_TRANSPARENT, 5u) < 30u) counts = told;
    }
    return told;
}
// The light tree's solid-angle density at the light point of slot j as sampled from the surface at p, its smooth
// normal faced toward the point, lifted toward it as sampleLightTree lifts it: strategy s = 1's, whichever subpath
// holds the vertex
func bdptNeePdf<S: IScene>(scene: S, HELD nee: BdptNee, j: uint, light_point: float3) -> float {
    let n: float3 = nee.smooth_n * sign(dot(nee.geometry_n, light_point - nee.p));
    let start: float3 = nee.p + nee.offset * n;
    // 0 on the light itself, its limit nearing it, where a path meets the light no distance from its start, up to a few
    // roundings of the point: not 0 / 0, nor without bound where those leave the two aside in the light's plane
    let toward: float3 = light_point - start;
    if (dot(toward, toward) <= 1e-13f * dot(light_point, light_point)) return 0.0f;
    return lightPdf<S, false>(scene, nee.p, select(n, float3(0.0f), nee.sided), start, j, light_point);
}
// The normal a surface faced lifts its rays along, a groove's sides seeing what stands above the mesh
[ForceInline] func bdptLift(HELD faced: Surface) -> float3 {
    if (bdptRelief() && surfaceGroove(faced) != 0.0f) return reliefNormal(faced);
    return faced.smooth_n;
}

// A surface vertex's light sampling as the ray arriving along in_dir faces it
func bdptSurfaceNee(HELD surface: Surface, p: float3, in_dir: float3) -> BdptNee {
    var faced: Surface = surface;
    bdptFace(faced, in_dir, 0.0f);
    return BdptNee(p, bdptLift(faced), faced.geometry_n, faced.geometry_offset, bdptSided(surface));
}
// The share of light subpaths starting from slot j of the light tree, its leaf and the leaf's node out, 0 where none:
// of the starts past the sky's and the sun's, the host's by power
func bdptTreeShare<S: IScene>(scene: S, j: uint, out leaf: uint4, out n: uint) -> float {
    leaf = uint4(0u); n = 0u;
    if (j == UINT_MAX) return 0.0f;
    let share: float = scene.bdptShare(j);
    if (!(share > 0.0f)) return 0.0f;
    let trail_texel: uint4 = scene.lightTrail(j);
    var trail: uint2 = trail_texel.xy;
    leaf = scene.lightNode(0u);
    while (leaf.x == 0u) {
        n = select(n + 1u, scene.lightSecond(n), (trail.x & 1u) == 1u);
        trail = uint2((trail.x >> 1u) | (trail.y << 31u), trail.y >> 1u);
        leaf = scene.lightNode(n);
    }
    if (!scene.slotLeaf(n, j, trail_texel)) return 0.0f;
    let lights: uint4 = scene.bdptLights();
    return (1.0f - asfloat(lights.y) - asfloat(lights.z)) * share;
}
// The areas, seen along omega, of the scene's box's faces across x, y and z: |omega_k| times the face's own. Their sum
// is the box's, a uniform point of which has density one over it across omega
func bdptFaces<S: IScene>(scene: S, omega: float3) -> float3 {
    let h: float3 = scene.sceneExtent();
    return 4.0f * abs(omega) * h.yzx * h.zxy;
}
// The camera about which light from infinity starts more densely, its lens's centre, and the radius of its even middle
func bdptEye<S: IScene>(scene: S, sphere: float4) -> float4 {
    return float4(scene.sampleCamera(sphere.xyz, float2(0.0f)).origin, sphere.w / 1024.0f);
}
// The most a light subpath from infinity starts aside of the camera over the middle's radius, squared: past all of the
// scene
func bdptEyeMost(sphere: float4, eye: float4) -> float {
    let most: float = (sphere.w + distance(eye.xyz, sphere.xyz)) / eye.w;
    return most * most;
}
// Density over the plane across omega of a light subpath's start whose line passes p: half uniform on the scene's box
// seen along omega, half about the camera at a distance d by 1 / (PI ln(1 + most) (d^2 + r^2))
func bdptDisk<S: IScene>(scene: S, p: float3, omega: float3) -> float {
    let sphere: float4 = scene.sceneSphere();
    if (!(sphere.w > 0.0f)) return 0.0f;
    let h: float3 = scene.sceneExtent();
    let hits_box: bool = all(abs(cross(p - sphere.xyz, omega)) <= h.yzx * abs(omega.zxy) + h.zxy * abs(omega.yzx));
    let area: float = dot(bdptFaces(scene, omega), float3(1.0f));
    let eye: float4 = bdptEye(scene, sphere);
    let most: float = bdptEyeMost(sphere, eye);
    let near: float3 = cross(p - eye.xyz, omega) / eye.w;
    let d2: float = dot(near, near);
    return 0.5f * (select(0.0f, 1.0f / area, hits_box && area > 0.0f)
        + INV_PI * select(0.0f, 1.0f / (log(1.0f + most) * (d2 + 1.0f) * eye.w * eye.w), d2 <= most));
}
// Density of a light subpath from the sky toward omega through p: P_sky * PDF_environment(omega) * PDF_disk
func bdptSkyEmission<S: IScene>(scene: S, p: float3, omega: float3) -> float {
    let share: float = asfloat(scene.bdptLights().y);
    if (!(share > 0.0f)) return 0.0f;
    return share * environmentPdf(scene, omega) * bdptDisk(scene, p, omega);
}
// An emitter's shape: a lamp's (c, c + a, c + b), a triangle's corners
func bdptShape<S: IScene>(scene: S, leaf: uint4, lamp: bool) -> float3x3 {
    if (lamp) return scene.worldTriangle(leaf.y, UINT_MAX);
    return scene.worldTriangle(leaf.y, scene.triangleOffset(leaf.y) + leaf.z);
}
// A lamp's directions over all: a spot's (its leaf's cone of cosine cos_o about w, -1 for a point lamp's) inside its cone
// alone, over its share 2 PI (1 - cos_o) / (4 PI) of them
func bdptWithin<S: IScene>(scene: S, node: uint, out_dir: float3) -> float {
    let cone: LightBounds = scene.lightBounds(node);
    return select(0.0f, 2.0f / (1.0f - cone.cos_theta_o), dot(out_dir, cone.w) >= cone.cos_theta_o);
}
// Density of a light subpath starting at the light point of the emitter hit leaving along out_dir to p: PDF_area *
// PDF_direction, cosine-distributed about the emitting side's normal, either side of a two-sided triangle by half, a
// soft lamp's its beam's through the light point; cos_light out, the emitting normal's, 1 at infinity and for a soft
// lamp's beam; 0 for the emitters starting none
func bdptEmission<S: IScene>(scene: S, hit: Hit, light_point: float3, p: float3, out_dir: float3, out cos_light: float)
    -> float {
    cos_light = 0.0f;
    let sun: uint = scene.bdptLights().x;
    if (scene.lampsUsed() && hit.is_point_light == 1u && hit.instance_index == sun) {
        // The sun at infinity: P_sun * PDF_cone(omega) * PDF_disk
        cos_light = 1.0f;
        let light: Light = scene.light(sun);
        let centre: float3 = scene.sceneSphere().xyz;
        let to_sun: float3 = light.position - centre;
        let across: float3 = cross(- out_dir, normalize(to_sun));
        let sun_pdf: float = select(0.0f, sphereDensity(light.position, light.variance, centre), dot(- out_dir, to_sun) > 0.0f
            && dot(across, across) <= light.variance * light.variance / dot(to_sun, to_sun));
        return asfloat(scene.bdptLights().z) * sun_pdf * bdptDisk(scene, p, - out_dir);
    }
    var leaf: uint4; var node: uint;
    let probability: float = bdptTreeShare(scene, scene.lightSlot(hit), leaf, node);
    if (!(probability > 0.0f)) return 0.0f;
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    if (lamp && (shape == 0u || shape == 3u)) {
        let light: Light = scene.light(leaf.y);
        if (light.variance == 0.0f) {
            cos_light = 1.0f;
            return probability * 0.25f * INV_PI * bdptWithin(scene, node, out_dir);
        }
        if (shape == 0u) {
            if (!(light.variance > 0.0f && light.variance < BDPT_SUN)) {
                return 0.0f;
            }
            cos_light = dot(normalize(light_point - light.position), out_dir);
            return select(0.0f, probability / (4.0f * PI * light.variance * light.variance) * cos_light * INV_PI
                * bdptWithin(scene, node, out_dir), cos_light > 0.0f);
        }
        // The beam's: the ray's point across out_dir at the centre within the radius
        let across: float3 = light_point + dot(light.position - light_point, out_dir) * out_dir - light.position;
        cos_light = 1.0f;
        return select(0.0f, probability / (PI * light.variance * light.variance) * 0.25f * INV_PI
            * bdptWithin(scene, node, out_dir),
            dot(across, across) <= light.variance * light.variance);
    }
    let t: float3x3 = bdptShape(scene, leaf, lamp);
    let face: float3 = cross(t[1] - t[0], t[2] - t[0]);
    cos_light = dot(normalize(face), out_dir);
    // Lamps emit toward -(a x b), triangles about their face, both sides by half where two-sided
    var side: float = 1.0f;
    if (lamp) {
        cos_light = - cos_light;
    } else if (scene.twoSided()) {
        cos_light = abs(cos_light);
        side = 0.5f;
    }
    // A flat lamp's within its spread alone, over its share of the cosines: sin^2 of the angle about the normal below it
    var spread: float = 1.0f;
    if (lamp) spread = scene.lightSpread(leaf.y);
    let across: float3 = cross(out_dir, normalize(face));
    return select(0.0f, probability / (length(face) * areaOver(shape) * 0.5f) * cos_light * INV_PI * side / spread,
        cos_light > 0.0f && (spread >= 1.0f || dot(across, across) <= spread));
}

// Where the ray from p toward a soft lamp's beam start (omega) meets the disk facing p about the lamp's centre, the
// light tree's sample of it from p
func bdptSoftPoint(HELD start: BdptStart, p: float3) -> float3 {
    let to_centre: float3 = start.lamp.xyz - p;
    return p + dot(to_centre, to_centre) / dot(start.omega, to_centre) * start.omega;
}

// Whether a soft lamp's beam start sends light to p: the ray from p back toward omega within the lamp's disk facing p
func bdptSoftSends(HELD start: BdptStart, p: float3) -> bool {
    let to_centre: float3 = start.lamp.xyz - p;
    let across: float3 = bdptSoftPoint(start, p) - start.lamp.xyz;
    return dot(start.omega, to_centre) > 0.0f && dot(across, across) <= start.lamp.w * start.lamp.w;
}

// A light vertex's dVCM: y_1's times the light tree's area density of y_0 as sampled from y_1, shaded as connected
// y_0 at infinity: the solid-angle density of the sky's or the sun's light sample toward omega
func bdptFirst<S: IScene>(scene: S, HELD vertex: BdptVertex, y_index: uint, HELD nee: BdptNee, HELD start: BdptStart) -> float {
    // 0 too where y_1 scattered so near y_0 that both round to one point, 0 / 0 below: its d^2 over the density's
    if (y_index != 1u || vertex.dvcm == 0.0f) return vertex.dvcm;
    if (start.kind == 1u) return vertex.dvcm * environmentPdf(scene, start.omega);
    if (start.kind == 2u) return vertex.dvcm * bdptNeePdf(scene, nee, start.slot, vertex.p + start.omega);
    if (start.kind == 3u) return vertex.dvcm * bdptNeePdf(scene, nee, start.slot, bdptSoftPoint(start, vertex.p));
    if (start.kind == 4u) return vertex.dvcm * bdptNeePdf(scene, nee, start.slot, start.p);
    // The density of a direction, not of y_0: the camera's side samples from the start lifted off y_1 and meets the
    // light where the same direction leads. y_0 itself lies aside from there, in the light's plane at a lift's distance
    let start_p: float3 = nee.p + nee.offset * nee.smooth_n * sign(dot(nee.geometry_n, vertex.l));
    let along: float = dot(start.omega, start_p - start.p) / start.cos;
    if (!(along > 0.0f)) return 0.0f;
    let to_start: float3 = start.p - vertex.p;
    return vertex.dvcm * bdptNeePdf(scene, nee, start.slot, start_p + along * vertex.l) * start.cos
        / dot(to_start, to_start);
}

// A light vertex seen from origin, its neighbour toward the camera along in_dir, by the kind of bounce (rows, one of a
// phase function in a medium): f(v, l) |ns.l| / |ng.l| toward the light at hero's indices, the MIS densities of
// in_dir's continuation from the light (forward) and of the light's from in_dir (reverse); its light sampling
func bdptLightTerms<S: IScene>(scene: S, HELD vertex: BdptVertex, origin: float3, in_dir: float3, hero: float,
    out forward: float3, out reverse: float3, out nee: BdptNee) -> float3x3 {
    if (bdptIsMedium(vertex)) {
        let phase: float = phaseHG(vertex.g_size, dot(in_dir, vertex.l));
        forward = float3(phase, 0.0f, 0.0f);
        reverse = forward;
        if (scene.aimUsed()) reverse.x = aimedPdf(scene, bdptAimOf(vertex), phase, vertex.l);
        nee = BdptNee(vertex.p, float3(0.0f), float3(0.0f), 0.0f, true);
        return float3x3(float3(phase), float3(0.0f), float3(0.0f));
    }
    let surface: Surface = bdptShade(scene, vertex, origin, in_dir);
    nee = bdptSurfaceNee(surface, vertex.p, in_dir);
    let aim: float4 = bdptSurfaceAim(scene, surface, nee);
    bdptVertexDensities(scene, surface, false, 0.0f, - vertex.l, - in_dir, hero, forward, reverse, float4(0.0f), aim);
    return bdptTerms(surface, in_dir, vertex.l, hero) / abs(dot(surface.geometry_n, vertex.l));
}

// A vertex's count bits of the kind of bounce of row k: in a medium the volume's
[ForceInline] func bdptKindBits(k: uint, medium: bool) -> uint {
    return select(6u * k, BOUNCE_VOLUME, medium);
}

// Free flight over the ray's segment to distance in the medium and its slots: the distance of the collision sampled,
// past distance where none; the throughput's weight to it, emission met; a varying medium's local coefficients at it
// and the collision's phase g without overwriting the surrounding medium's
func bdptFlight<S: IScene>(scene: S, ray: Ray, distance: float, inout medium: Medium, filling: uint2, flight: float,
    tracking: uint, along: MediumRay, out weight: float3, out glowed: float3, out scatter_g: float) -> float {
    weight = float3(1.0f);
    glowed = float3(0.0f);
    scatter_g = medium.g;
    if (!(distance > 0.0f)) return POW32;
    let varying: bool = scene.varyingUsed() && anyFillVarying(filling);
    if (varying) {
        let g_around: float = medium.g;
        var state: uint = tracking;
        let collision: float = track(scene, medium, filling, ray.origin, ray.unit_direction, distance, state, weight,
            glowed, along);
        scatter_g = medium.g;
        medium.g = g_around;
        return collision;
    }
    var collision: float = POW32;
    if (any(medium.scatter > 0.0f)) collision = scatterDistance(medium.scatter, flight);
    weight = flightWeight(medium.scatter, medium.extinction, min(collision, distance), collision < distance);
    return collision;
}

// The medium past a face the ray leaves along out_dir, arriving along in_dir: the side mediumSides gives it, as the path
// tracer switches media
func bdptCross<S: IScene>(scene: S, HELD surface: Surface, raw_gn: float3, hit: Hit, in_dir: float3, out_dir: float3,
    inout medium: Medium, inout filling: uint2) {
    if (!surfaceEncloses(surface)) {
        return;
    }
    let sides: MediumSides = mediumSides(scene, surface, raw_gn, medium, filling, in_dir, hit);
    let front: bool = dot(out_dir, raw_gn) > 0.0f;
    medium = sides.behind;
    filling = sides.fillings.xy;
    if (front) {
        medium = sides.front;
        filling = sides.fillings.zw;
    }
    if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
}

// The medium a light subpath starts in: that past the first face along its first ray arrived at from behind and not
// entered on the way, its volume's, and a volume alone's around it; none past every face
func bdptStartMedium<S: IScene>(scene: S, ray: Ray, left: Hit, on_surface: bool, out filling: uint2) -> Medium {
    var medium: Medium = Medium(float3(0.0f), float3(0.0f), 0.0f);
    filling = uint2(UINT_MAX);
    var probe: Ray = ray;
    var skip: Hit = left;
    var prev_skip: Hit = noHit();
    // The volumes and the volumes alone entered on the way and not left
    var entered: uint2 = uint2(0u);
    var found_ordinary: bool = false;
    for (var i: uint = 0u; i < BDPT_SURFACES; i++) {
        let hit: Hit = scene.traverseInstanceBVH(probe, false, POW32, select(on_surface, skip.is_point_light == 0u, i > 0u),
            skip, false, KIND_CAMERA, 0.0f);
        if (hit.instance_index == UINT_MAX) {
            break;
        }
        if (i > 0u && hit.distance <= COPLANAR_EPS && hit.instance_index == prev_skip.instance_index
            && hit.triangle_index == prev_skip.triangle_index) {
            probe.origin += COPLANAR_EPS * probe.unit_direction; skip = noHit(); prev_skip = noHit(); continue;
        }
        if (!(scene.lampsUsed() && hit.is_point_light == 1u)) {
            let surface: Surface = scene.surfaceAtPath(hit, probe.origin, 0u, 0.0f, 1u, LOBE_NONE | LOBE_LIGHT,
                probe.unit_direction, float2(-1.0f));
            if (surfaceEncloses(surface)) {
                let kind: uint = uint(surface.alone);
                if (!(dot(probe.unit_direction, surface.geometry_n) > 0.0f)) {
                    entered[kind]++;
                } else if (entered[kind] > 0u) {
                    entered[kind]--;
                } else if (!surface.alone) {
                    if (!found_ordinary) {
                        medium = surfaceVolume(surface);
                        filling.x = surfaceFills(surface);
                        found_ordinary = true;
                        if (!scene.varyingUsed() || filling.y != UINT_MAX) break;
                    }
                } else if (filling.y == UINT_MAX) {
                    filling.y = surfaceFills(surface);
                    if (found_ordinary) break;
                }
            }
        }
        probe.origin += max(hit.distance, 0.0f) * probe.unit_direction;
        prev_skip = skip;
        skip = hit;
    }
    if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
    return medium;
}

// Light tracing, t = 1: the light vertex seen through a lens point, splatted at its raster position, each kind of
// bounce of y_j (j >= 2) within the limits
// C = beta * f(e, l) |ns.l| / |ng.l| * |ng.e| * We / PDF_lens, PDF_lens the lens point's solid-angle density at y
// w = 1 / (1 + Mis(PDF_camera_area) * (dVCM + dVC * Mis(PDF_reverse)))
func bdptSplat<S: IScene>(scene: S, HELD vertex: BdptVertex, y_index: uint, HELD start: BdptStart, scale: float, hero: float,
    spectral_weight: float3, limits: uint, parted: bool) {
    let seen: CameraSample = scene.sampleCamera(vertex.p, drawPair(vertex.state, NOISE_LENS_X));
    if (!(seen.importance > 0.0f && seen.pdf > 0.0f)) return;
    let to_camera: float3 = seen.origin - vertex.p;
    let d2: float = dot(to_camera, to_camera);
    let e: float3 = to_camera * rsqrt(d2);
    var forward: float3;
    var reverse: float3;
    var nee: BdptNee;
    let f: float3x3 = bdptLightTerms(scene, vertex, seen.origin, - e, hero, forward, reverse, nee);
    if (all(f[0] == float3(0.0f)) && all(f[1] == float3(0.0f)) && all(f[2] == float3(0.0f))) return;
    let y_medium: bool = bdptIsMedium(vertex);
    let cos_y: float = select(abs(dot(nee.geometry_n, e)), 1.0f, y_medium);
    // The vertex lifted toward the camera, the camera ray from the near plane short of it
    let lifted: float3 = offFace(vertex.p + nee.offset * nee.smooth_n * sign(dot(nee.geometry_n, e)),
        nee.geometry_n * sign(dot(nee.geometry_n, e)), select(vertex.g_size, 0.0f, y_medium) + sqrt(d2));
    let toward: float3 = lifted - seen.start;
    let ray: Ray = Ray(seen.start, normalize(toward));
    var filling: uint2;
    let camera: Medium = scene.cameraMedium(ray.unit_direction, length(toward), filling);
    if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
    let transmitted: float3 = scene.shadowTransmittanceIn(ray, length(toward), camera.extinction, filling,
        vertex.state, 0u, LOBE_NONE | select(0u, LOBE_PASSING, scene.shadowsApart()), false, length(toward), 0.0f,
        noHit(), noHit());
    if (all(transmitted == float3(0.0f))) return;
    var counts: uint = vertex.counts;
    let told: uint = bdptEdge(scene, start, limits, seen.start, lifted, noHit(), counts);
    let camera_area: float = seen.importance / seen.pdf * cos_y;
    let first: float = bdptFirst(scene, vertex, y_index, nee, start);
    var color: float3 = float3(0.0f);
    for (var k: uint = 0u; k < select(3u, 1u, y_medium); k++) {
        if (all(f[k] == float3(0.0f)) || !withinLimits(select(counts, counted(counts, bdptKindBits(k, y_medium)),
            y_index >= 2u), limits)) continue;
        let w_light: float = bdptMis(camera_area * bdptRoot(first, vertex.dvc * reverse[k]));
        color += vertex.beta * f[k] * cos_y * seen.importance / seen.pdf * transmitted
            * bdptSky(scene, start, y_index, k, bdptDepth(scene, y_index - 1u, told)) * bdptStrategy(1.0f / (1.0f + w_light), 3u);
    }
    let value: float3 = finite(pathColor(color, spectral_weight, hero) * scale);
    if (parted) scene.splatParting(seen.raster, value);
    else scene.splat(seen.raster, value);
}

// A cell's point of a bundle's 8 x 8 grid of light rays: the cell (column cell % 8, row cell / 8) of the square of the
// given width at origin, jittered within it, mirrored back into [0, 1]^2 at every edge. Uniform on [0, 1]^2 for an
// origin uniform on [0, 2)^2, the fold's period, whatever the cell and jitter
func bundlePoint(origin: float2, cell: uint, jitter: float2, width: float) -> float2 {
    let x: float2 = origin + width * (float2(float(cell % 8u), float(cell / 8u)) + jitter) / 8.0f;
    let folded: float2 = x - 2.0f * floor(0.5f * x);
    return select(folded > 1.0f, 2.0f - folded, folded);
}

// The width, in random numbers, of a bundle's square of directions and of an emitter's patch of start points
static const float BDPT_SPREAD = 0.02f;
static const float BDPT_PATCH = 0.125f;
// The width of a bundle's patch on a sphere, tan 5 degrees
static const float BDPT_ARC = 0.0875f;

// A bundle's turn of the sphere at its address, rows e1, e2, c: its centre c uniform on the sphere (z = 1 - 2 u,
// phi = 2 PI v) and a uniform twist about it, a uniformly random rotation: any pattern about +z it turns lands uniform
// on the sphere
func bdptTurn(address: uint) -> float3x3 {
    let random_c: float2 = drawPair(address, NOISE_PHASE_1);
    let z: float = 1.0f - 2.0f * random_c.x;
    let r: float = sqrt(max(1.0f - z * z, 0.0f));
    let c: float3 = float3(r * cos(2.0f * PI * random_c.y), r * sin(2.0f * PI * random_c.y), z);
    let twist: float = 2.0f * PI * draw(address, NOISE_SELECT).value;
    let e1: float3 = tangentToWorld(float3(cos(twist), 0.0f, sin(twist)), c);
    return float3x3(e1, cross(c, e1), c);
}

// A cell's unit vector of a bundle's 8 x 8 grid about +z, BDPT_ARC wide, jittered within it
func bdptCap(cell: uint, jitter: float2) -> float3 {
    return normalize(float3(BDPT_ARC * ((float2(float(cell % 8u), float(cell / 8u)) + jitter) / 8.0f - 0.5f), 1.0f));
}

// The random numbers (side^2, angle / 2 PI) of q's point on the unit disk by the concentric map (Shirley and Chiu),
// uniform as q is: a square of q a square patch of the disk, or of an ellipse through shapePoint
func bdptConcentric(q: float2) -> float2 {
    let a: float2 = 2.0f * q - float2(1.0f);
    let wide: bool = abs(a.x) > abs(a.y);
    let r: float = select(a.x, a.y, !wide);
    let phi: float = select(0.25f * PI * a.y / a.x, 0.5f * PI - 0.25f * PI * a.x / a.y, !wide);
    let d: float2 = select(r == 0.0f, float2(0.0f), r * float2(cos(phi), sin(phi)));
    let turn: float = atan2(d.y, d.x) * 0.5f * INV_PI;
    return float2(dot(d, d), turn - floor(turn));
}

// A cell's direction of a bundle's grid in a spot's cone of cosine cos_o about w: uniform in the cone (PDF 1 / Omega,
// Omega = 2 PI (1 - cos_o)), the bundle's on a square BDPT_ARC across through the concentric map, mirrored back at the
// cone's edge, turned about w at random
func bdptCone(cone: LightBounds, address: uint, cell: uint, jitter: float2) -> float3 {
    let turn: float2 = bdptConcentric(bundlePoint(2.0f * drawPair(address, NOISE_BDPT_DIR), cell, jitter,
        min(BDPT_ARC / (2.0f * acos(cone.cos_theta_o)), 1.0f)));
    let rise: float = turn.x * (1.0f - cone.cos_theta_o);
    let sin_t: float = sqrt(max(rise * (2.0f - rise), 0.0f));
    let phi: float = 2.0f * PI * (turn.y + draw(address, NOISE_SELECT).value);
    return tangentToWorld(float3(sin_t * cos(phi), 1.0f - rise, sin_t * sin(phi)), cone.w);
}

// A light subpath's start: the sky, the sun or an emitter of the light tree by the host's shares, the pick the
// bundle's (bundle.x the noise origin of its tile's first pixel, bundle.y the ray's cell). An emitter's uniform point
// and a cosine direction about its emitting side, a triangle's, a rectangle's or an ellipse's on the bundle's grids:
// points over a patch BDPT_PATCH wide, directions over a square BDPT_SPREAD wide, both placed by the bundle, a
// two-sided triangle's side the bundle's; a sphere lamp's points and a soft lamp's directions on a grid BDPT_ARC wide
// about +z turned at random by the bundle (bdptTurn); at infinity the bundle's direction toward the sky by its CDF or
// into the sun's cone, from a uniform point of the scene's box seen along it, a patch BDPT_PATCH wide of one of the
// faces it shows, the bundle's rays parallel. PDF_area and PDF_direction carry the share; false where none starts
func bdptEmit<S: IScene>(scene: S, address: uint, bundle: uint2, out start: BdptStart, out dir: float3,
    out pdf_area: float, out pdf_dir: float, out radiance: float3, out emitter: Hit) -> bool {
    // The emitter shaded from this one place for every kind of start: OptiX inlines the shading at each call
    var at: float3;
    var span: float;
    let valid: bool = bdptEmitStart(scene, address, bundle, start, dir, pdf_area, pdf_dir, radiance, emitter, at,
        span);
    if (valid && span > 0.0f) {
        let surface: Surface = scene.lightSurfaceAt(emitter, at, address, - dir, 0u, span);
        radiance = select(emitted(scene, surface.material.emissive, - dir, surface.smooth_n), float3(0.0f),
            surface.skip);
        if (scene.lampsUsed() && emitter.is_point_light == 1u) start.limit = scene.lampLimit(emitter.instance_index);
    }
    return valid && any(radiance > float3(0.0f));
}

// bdptEmit but for its emitter's shading: the light's point at and the length span its shading takes, 0 for the sky's,
// whose radiance is given; false where none starts
[noinline] func bdptEmitStart<S: IScene>(scene: S, address: uint, bundle: uint2, out start: BdptStart, out dir: float3,
    out pdf_area: float, out pdf_dir: float, out radiance: float3, out emitter: Hit, out at: float3, out span: float)
    -> bool {
    at = float3(0.0f);
    span = 0.0f;
    start = BdptStart(float3(0.0f), UINT_MAX, 0.0f, 0u, float3(0.0f), float4(0.0f), 0.0f, LOBE_DIFFUSE, LOBE_DIFFUSE,
        UINT_MAX);
    dir = float3(0.0f);
    pdf_area = 0.0f;
    pdf_dir = 0.0f;
    radiance = float3(0.0f);
    emitter = noHit();
    let lights: uint4 = scene.bdptLights();
    let sky: float = asfloat(lights.y);
    let sun: float = asfloat(lights.z);
    // The bundle's numbers at its first pixel's light address: its pick that pixel's own, its squares' origins of
    // variables no light subpath's start draws
    let shared: uint = noiseAddress(bundle.x, BDPT_LIGHT_ADDRESS);
    let pick: float = draw(shared, NOISE_LIGHT_PICK).value;
    var random_uv: float2 = drawPair(address, NOISE_LIGHT_U);
    var random_dir: float2 = drawPair(address, NOISE_DIR_1);
    if (pick < sky + sun) {
        let sphere: float4 = scene.sceneSphere();
        let center: float3 = sphere.xyz;
        let extent: float3 = scene.sceneExtent();
        if (pick < sky) {
            start.kind = 1u;
            start.omega = skyDirection(scene, shared);
            pdf_dir = sky * environmentPdf(scene, start.omega);
            // A world reading Light Path at its joining (bdptSky)
            radiance = float3(1.0f);
            if (!scene.worldReadsPath()) radiance = scene.env_map_sample(start.omega, 0u, LOBE_NONE);
        } else {
            let light: Light = scene.light(lights.x);
            start.kind = 2u;
            let random_sun: float2 = drawPair(shared, NOISE_DIR_1);
            start.omega = sampleSphere(light.position, light.variance, center, random_sun.x, random_sun.y);
            pdf_dir = sun * sphereDensity(light.position, light.variance, center);  // Drawn within the cone
            emitter = Hit(float2(0.0f), lights.x, 0u, 1u, 0.0f);
            start.slot = scene.lightSlot(emitter);
            at = light.position - start.omega * light.variance;
            span = distance(at, center);
        }
        // Half uniform on a face of the scene's box seen along omega (a patch BDPT_PATCH wide), half about the camera
        // (bdptEye, 32 rays per bundle stratified over radius and azimuth); all 64 rays parallel across the bundle
        let sel: float = draw(shared, NOISE_SELECT).value;
        let eye_half: bool = (sel < 0.5f) != ((bundle.y & 1u) != 0u);
        if (!eye_half) {
            let patch: float2 = bundlePoint(2.0f * drawPair(shared, NOISE_CAMERA_X), bundle.y, random_uv, BDPT_PATCH);
            let faces: float3 = bdptFaces(scene, start.omega);
            let u: float = frac(2.0f * sel) * dot(faces, float3(1.0f));
            let uv: float2 = 2.0f * patch - 1.0f;
            let side: float3 = sign(start.omega);
            let on_z: float3 = float3(uv, side.z);
            let on_y: float3 = float3(uv.x, side.y, uv.y);
            let on_x: float3 = float3(side.x, uv);
            let q: float3 = select(select(on_z, on_y, u < faces.x + faces.y), on_x, u < faces.x);
            start.p = center + extent * q + length(extent) * start.omega;
        } else {
            let k: uint = bundle.y >> 1u;
            let patch: float2 = frac(drawPair(shared, NOISE_CAMERA_X)
                + float2((float(k) + random_uv.x) / 32.0f, (float((k * 7u) & 31u) + random_uv.y) / 32.0f));
            let eye: float4 = bdptEye(scene, sphere);
            let grown: float = exp(patch.x * log(1.0f + bdptEyeMost(sphere, eye)));
            let r: float = eye.w * sqrt(max(grown - 1.0f, 0.0f));
            start.p = eye.xyz + (dot(center - eye.xyz, start.omega) + sphere.w) * start.omega + tangentToWorld(float3(
                r * cos(2.0f * PI * patch.y), 0.0f, r * sin(2.0f * PI * patch.y)), start.omega);
        }
        start.cos = 1.0f;
        pdf_area = bdptDisk(scene, start.p, start.omega);
        dir = - start.omega;
        return pdf_area > 0.0f && pdf_dir > 0.0f;
    }
    let j: uint = scene.bdptPick((pick - sky - sun) / (1.0f - sky - sun));
    var leaf: uint4;
    var node: uint;
    let probability: float = bdptTreeShare(scene, j, leaf, node);
    if (!(probability > 0.0f)) {
        return false;
    }
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    if (!lamp || shape != 0u) {
        random_uv = bundlePoint(2.0f * drawPair(shared, NOISE_CAMERA_X), bundle.y, random_uv, BDPT_PATCH);
        if (lamp && shape >= 2u) random_uv = bdptConcentric(random_uv);
    }
    // Below a half-sphere's a flat lamp's spread is the bundle's own patch, its 8 x 8 grid over all of it, shifted
    let raw_dir: float2 = random_dir;
    var spread: float = 1.0f;
    if (lamp && (shape == 1u || shape == 2u)) spread = scene.lightSpread(leaf.y);
    if (spread < 1.0f) {
        random_dir = drawPair(shared, NOISE_BDPT_DIR)
            + (float2(float(bundle.y % 8u), float(bundle.y / 8u)) + random_dir) / 8.0f;
        random_dir = random_dir - floor(random_dir);
        random_dir.x *= spread;
    } else if (!lamp || shape != 3u) {
        random_dir = bundlePoint(2.0f * drawPair(shared, NOISE_BDPT_DIR), bundle.y, random_dir, BDPT_SPREAD);
    }
    // Cosine about the emitting normal: cos = sqrt(1 - u), PDF = cos / (PI spread), u below the spread
    var cos_light: float = sqrt(1.0f - random_dir.x);
    let local: float3 = float3(sqrt(random_dir.x) * cos(2.0f * PI * random_dir.y), cos_light,
        sqrt(random_dir.x) * sin(2.0f * PI * random_dir.y));
    pdf_dir = cos_light * INV_PI / spread;
    var normal: float3;
    let cone: LightBounds = scene.lightBounds(node);
    if (lamp && (shape == 0u || shape == 3u)) {
        let light: Light = scene.light(leaf.y);
        if (light.variance == 0.0f) {
            // Delta point or spot lamp at light.position: uniform on sphere or within spot cone
            if (cone.cos_theta_o > -1.0f) dir = bdptCone(cone, shared, bundle.y, raw_dir);
            else dir = mul(bdptCap(bundle.y, raw_dir), bdptTurn(shared));
            start.p = light.position;
            start.kind = 4u;
            start.omega = float3(0.0f);
            start.cos = 1.0f;
            start.size = 0.0f;
            start.slot = j;
            pdf_area = probability;
            pdf_dir = 0.5f * INV_PI / (1.0f - cone.cos_theta_o);
            emitter = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);
            at = light.position;
            span = 1.0f;
            return pdf_area > 0.0f && pdf_dir > 0.0f;
        }
        // The lamps bdptEmission gives no density, the sun's, start none
        if (shape == 0u && !(light.variance > 0.0f && light.variance < BDPT_SUN)) {
            return false;
        }
    }
    if (lamp && shape == 3u) {
        // A soft lamp (Cycles' soft falloff): its emitter is the disk facing each receiver, of its radius r about its
        // centre c, so no surface. A beam instead: omega uniform on the sphere (PDF 1 / (4 PI)) from a uniform point of
        // the disk across it at c (PDF_area 1 / (PI r^2), cos 1), as the sun's but near; its first vertex keeps it only
        // where the ray back from there toward -omega meets that vertex's own disk, the light the lamp sends it there
        // The bundle's omegas its 8 x 8 grid about +z turned by its turn, each uniform, its disks' points its patch;
        // a soft spot's uniform in its cone instead (bdptCone): it shines by omega alone, wherever on the disk
        let light: Light = scene.light(leaf.y);
        if (cone.cos_theta_o > -1.0f) {
            dir = bdptCone(cone, shared, bundle.y, random_dir);
        } else {
            dir = mul(bdptCap(bundle.y, random_dir), bdptTurn(shared));
        }
        let rho: float = light.variance * sqrt(random_uv.x);
        start.p = light.position + tangentToWorld(float3(rho * cos(2.0f * PI * random_uv.y), 0.0f,
            rho * sin(2.0f * PI * random_uv.y)), dir);
        start.kind = 3u;
        start.omega = - dir;
        start.lamp = float4(light.position, light.variance);
        start.cos = 1.0f;
        start.slot = j;
        pdf_area = probability / (PI * light.variance * light.variance);
        pdf_dir = 0.5f * INV_PI / (1.0f - cone.cos_theta_o);
        emitter = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);
        at = start.p;
        span = 1.0f;
        return light.variance > 0.0f && pdf_area > 0.0f;
    }
    if (lamp && shape == 0u) {
        let light: Light = scene.light(leaf.y);
        if (cone.cos_theta_o > -1.0f) {
            // A spot lamp, shining into its leaf's cone alone: omega uniform in the cone (bdptCone), from a uniform
            // point of the disk across omega at the centre, the bundle's on a patch BDPT_ARC / 2 wide, carried along
            // omega onto the sphere: PDF_area * PDF_direction = 1 / (4 PI r^2) * 4 PI / Omega * cos / PI, the sphere's
            // in the cone
            dir = bdptCone(cone, shared, bundle.y, drawPair(address, NOISE_DIR_1));
            let across: float2 = bdptConcentric(bundlePoint(2.0f * drawPair(shared, NOISE_CAMERA_X), bundle.y,
                random_uv, 0.5f * BDPT_ARC));
            cos_light = sqrt(max(1.0f - across.x, 0.0f));
            normal = tangentToWorld(float3(sqrt(across.x) * cos(2.0f * PI * across.y), cos_light,
                sqrt(across.x) * sin(2.0f * PI * across.y)), dir);
            pdf_dir = 2.0f * cos_light * INV_PI / (1.0f - cone.cos_theta_o);
        } else {
            // Uniform on the sphere: the bundle's 8 x 8 grid of points about +z and each one's direction about it
            // turned by its turn, each point uniform, each direction cosine about its point's normal
            let turn: float3x3 = bdptTurn(shared);
            let q: float3 = bdptCap(bundle.y, random_uv);
            normal = mul(q, turn);
            dir = mul(tangentToWorld(local, q), turn);
        }
        // Within the lamp, which blocks nothing, by the rounding its ray's start is lifted by and as much again: a wall
        // touching it lies past the start
        start.p = light.position + light.variance * normal;
        start.size = largest(start.p);
        start.p = offFace(start.p, -2.0f * normal, start.size);
        pdf_area = probability / (4.0f * PI * light.variance * light.variance);
        emitter = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);
    } else {
        let t: float3x3 = bdptShape(scene, leaf, lamp);
        var uv: float2;
        start.p = shapePoint(t, shape, random_uv, uv);
        let face: float3 = cross(t[1] - t[0], t[2] - t[0]);
        pdf_area = probability / (length(face) * areaOver(shape) * 0.5f);
        normal = normalize(face);
        if (lamp) {
            normal = - normal;
        } else if (scene.twoSided()) {
            normal = select(normal, - normal, draw(shared, NOISE_LOBE).value < 0.5f);
            pdf_dir *= 0.5f;
        }
        var triangle_index: uint = UINT_MAX;
        start.size = sceneSize(scene);
        if (!lamp) {
            triangle_index = scene.triangleOffset(leaf.y) + leaf.z;
            start.size = largest(t);
        }
        emitter = Hit(uv, leaf.y, triangle_index, uint(lamp), 0.0f);
        dir = tangentToWorld(local, normal);
    }
    start.slot = j;
    start.cos = cos_light;
    start.omega = normal;
    at = start.p;
    span = 1.0f;
    return pdf_area > 0.0f && pdf_dir > 0.0f;
}

// The factor of light vertex y's sample toward o at hero's indices, seen from its neighbour there: the camera's side of
// the lobe sampled from the light's, f(o, l) |ns.l| / |ng.l| * |ng.o| / PDF_light(o) of its slot, a closure picked by
// the light side's weights reweighed, w_k(camera) / w_k(light) * W(light) f_k / PDF_k; a delta lobe's weight, the
// same from either side but for the shading normal's cosines and, through a refraction, the projected solid angle:
// eta_camera^2 dsigma_camera = eta_light^2 dsigma_light
// Painted-normal draw probability over symmetric V-groove weight for groove wall side (0 painted, 1 opposite):
// p(side | d) / clamp(shown_side(d), 0, 2)
[ForceInline] func bdptCoatWall(shown: float, side: bool) -> float {
    let p0: float = clamp(shown, 0.0f, 1.0f);
    let p: float = select(p0, 1.0f - p0, side);
    let eff: float = clamp(select(shown, 2.0f - shown, side), 0.0f, 2.0f);
    return select(0.0f, p / eff, p > 0.0f && eff > 0.0f);
}

[noinline] func bdptFactor<S: IScene>(scene: S, HELD surface: Surface, HELD y: BdptVertex, o: float3, sampled: SampleBSDF, picked: uint, picked_weight: float,
    total: float, delta_eta: float2, other: bool, coated: bool, coat_flags: uint, wavelength: float) -> float3 {
    let cos_out: float = abs(dot(surface.geometry_n, o));
    let cos_l: float = abs(dot(surface.geometry_n, y.l));
    var camera: Surface = surface;
    var camera_other: bool;
    var eta: float2 = bdptFace(camera, - o, wavelength, camera_other);
    var material: Material = camera.material;
    var reweigh: float = 1.0f;
    if ((fullTarget() && surfaceClosureCount(camera) >= 2u)) {
        material = closureAt(surfaceClosureOffset(camera), picked, surfaceFlipped(camera));
        eta = wavelengthEta(material, dot(camera.smooth_n, o), wavelength);  // The picked closure's own IOR's
        reweigh = select(0.0f, closureWeight(surfaceClosureOffset(camera), picked) / picked_weight,
            picked_weight > 0.0f);
    }
    let refracted: bool = dot(surface.geometry_n, o) * dot(surface.geometry_n, y.l) <= 0.0f;
    let slot: uint = lobeSlot(sampled.lobe);
    if (bdptRelief() && !coated) reweigh *= bdptGrooved(scene, surface, camera, camera_other, y.l, o, other, wavelength, !(sampled.pdf > 0.0f),
        bdptSlotKind(select(slot, 2u, sampled.lobe == LOBE_METAL || sampled.lobe == LOBE_TOON_GLOSSY), refracted));
    if (coated) {
        let own: bool = dot(material.coat_normal, material.coat_normal) > 0.0f;
        if (bdptRelief() && !own && surfaceGroove(camera) != 0.0f) {
            var faced_c: Surface = surface;
            facingRay(faced_c, - o);
            var G_c: float3;
            var shown_c: float;
            if (reliefShown(faced_c, - o, G_c, shown_c, true) && dot(G_c, G_c) < 4.0f * (1.0f - BIAS)) {
                let s_out: bool = other != ((coat_flags & 4u) != 0u);
                reweigh *= 2.0f * bdptCoatWall(shown_c, s_out);
            }
        } else if (own && sampled.lobe != LOBE_SHEEN_VELVET) {
            let thick: bool = material.transmission > 0.0f && !isThin(material);
            let cam_in: bool = thick && dot(- o, surface.geometry_n) > 0.0f;
            if (!cam_in) {
                let g_c: float3 = facing(select(camera.smooth_n, reliefNormal(camera), bdptRelief() && surfaceGroove(camera) != 0.0f), o);
                let n_c: float3 = facing(normalize(material.coat_normal), g_c);
                let over: float3 = 2.0f * dot(n_c, g_c) * g_c;
                if (dot(over, over) < 4.0f * (1.0f - BIAS)) {
                    let go: float = dot(over, o);
                    let w_c: float = select(0.0f, bdptCoatWall(2.0f * dot(n_c, o) / go, (coat_flags & 4u) != 0u), go > 0.0f);
                    reweigh *= 2.0f * w_c;
                }
            }
        }
    }
    if (!(sampled.pdf > 0.0f) || coated) {
        var mirrored: float3 = camera.smooth_n;
        if (coated && surfaceGroove(camera) != 0.0f) mirrored = reliefNormal(camera);
        return sampled.throughput * total * reweigh * cos_out / cos_l * abs(dot(mirrored, y.l))
            / abs(dot(mirrored, o)) * (delta_eta.x * delta_eta.x) / (delta_eta.y * delta_eta.y);
    }
    var throughputs: float3[6];
    var pdfs: float[6];
    BSDF(- o, y.l, camera.smooth_n, material, eta.x, eta.y, refracted,
        pathFacets(- o, camera.smooth_n, material, camera.random_state, wavelength), camera.random_state,
        throughputs, pdfs);
    return select(float3(0.0f), throughputs[slot] * pdfs[slot], pdfs[slot] > 0.0f) * total * reweigh / sampled.pdf
        * cos_out / cos_l;
}

// What a vertex that scatters brings by its connections, for those passed through too: 1 / (1 - P), P the chance of
// sampleBSDF's straight pass (IOR 1) at the facets drawn from state, which is no vertex and connects to nothing, 1
// where no closure passes. No weight holds P: every strategy ending at the vertex has it alike
[noinline] func bdptScattered(HELD faced: Surface, in_dir: float3, state: uint) -> float {
    let count: uint = surfaceClosureCount(faced);
    let mixed: bool = fullTarget() && count >= 2u;
    let offset: uint = surfaceClosureOffset(faced);
    var total: float = 0.0f;
    var passing: float = 0.0f;
    for (var k: uint = 0u; k < select(1u, count, mixed); k++) {
        var closure: Material = faced.material;
        var weight: float = 1.0f;
        if (mixed) {
            closure = closureAt(offset, k, surfaceFlipped(faced));
            weight = closureWeight(offset, k);
        }
        total += weight;
        if (closure.transmission > 0.0f && closure.ior == 1.0f) {
            let v: float3 = - in_dir;
            let n_i: float3 = faced.smooth_n * sign(dot(faced.smooth_n, v));
            let facets: Facets = drawFacets(in_dir, faced.smooth_n, closure, state);
            if (!coatCovers(closure, state)) passing += weight * lobeWeights(in_dir, v, n_i, facets, facets.h,
                anisotropicFrame(closure, faced.smooth_n), sheenProfile(v, n_i, closure), closure, 1.0f, 1.0f).p_refract;
        }
    }
    // Exactly 1 where none passes, under fast math too
    return select(1.0f, total / (total - passing), passing > 0.0f && passing < total);
}

// Whether a subpath of three colours or flat indices (hero 0 or from 1 on) ends at its bounce from in_dir, as the walk's:
// where the colours leave the glass more than DISPERSION_APART apart, parts then 2. parting is the F line's direction less
// the subpath's, 0 before any glass that parts light and LEAST_NORMAL past a wide lobe
func bdptPartsWide(inout parting: float3, inout parts: uint, hero: float, in_dir: float3, sampled: SampleBSDF,
    is_inside: bool, eta: float2, material: Material) -> bool {
    if ((hero > 0.0f && hero < 1.0f) || (!any(parting != float3(0.0f)) && !dispersive(material))) return false;
    let wide: bool = sampled.lobe == LOBE_DIFFUSE || sampled.lobe == LOBE_DIFFUSE_TRANSMISSION || sampled.lobe == LOBE_SHEEN_VELVET || sampled.lobe == LOBE_TOON
        || sampled.lobe == LOBE_TOON_GLOSSY || sampled.lobe == LOBE_METAL || sampled.pdf < 0.0f || (sampled.pdf > 0.0f && select(material.roughness, material.coat_roughness, sampled.lobe == LOBE_COAT)
        >= RESTIR_ROUGHNESS);
    if (wide) parting = float3(LEAST_NORMAL);
    else parting = partingPast(parting, in_dir, sampled.unit_direction, sampled.refracted, eta, material);
    if (!any(parting != float3(0.0f))) parting = float3(LEAST_NORMAL);
    if (!(sampled.refracted && is_inside && dot(parting, parting) > DISPERSION_APART * DISPERSION_APART)) return false;
    parts = 2u;
    return true;
}

// The light subpath of a camera sample: its vertices y_1 .. into lights, then each traced to the camera; their count,
// up to last - 1 past y_0 (paths of k = s + t - 1 <= last edges, t >= 1) and up to y_(L + 1) of the scene's most light
// bounces L. Its throughput in three colours, its
// indices those of the wavelength hero, 0 the d line's; parts from 1 on where it met glass that parts light
func bdptLightPath<S: IScene>(scene: S, seed: uint, bundle: uint2, last: uint, scale: float, share: float, hero: float,
    spectral_weight: float3, parted: bool, inout parts: uint, inout lights: BdptVertex[BDPT_VERTICES],
    out start: BdptStart) -> uint {
    let address: uint = noiseAddress(seed, BDPT_LIGHT_ADDRESS);
    var dir: float3;
    var pdf_area: float;
    var pdf_dir: float;
    var radiance: float3;
    var emitter: Hit;
    if (!bdptEmit(scene, address, bundle, start, dir, pdf_area, pdf_dir, radiance, emitter)) return 0u;
    // dVCM = Mis(PDF_direct_area / PDF_emission), PDF_direct_area of the light tree from y_1 alone, at its use
    // dVC = Mis(cos / PDF_emission)
    let emission: float = pdf_area * pdf_dir;
    var beta: float3 = radiance * start.cos / emission;
    // Over the share of camera paths a light subpath pairs with (the light-subpath strategies' count n_L = share
    // against the camera's n_C = 1): the C strategies s = 0 and s = 1 enter the light side through these alone
    var dvcm: float = 1.0f / (emission * share);
    var dvc: float = select(start.cos / (emission * share), 0.0f, start.kind == 4u);
    // Off a triangle or a lamp past no margin, as where a wall may stand; a soft lamp's beam, from no surface, past it
    var ray: Ray = Ray(offFace(start.p, start.omega, start.size), dir);
    var left: Hit = emitter;
    if (start.size > 0.0f) left = noHit();
    var on_surface: bool = !(start.size > 0.0f);
    var prev_p: float3 = start.p;
    // The medium it starts in where the scene has volumes, the host's flag
    var filling: uint2 = uint2(UINT_MAX);
    var medium: Medium = Medium(float3(0.0f), float3(0.0f), 0.0f);
    if ((scene.bdptLights().w & 1u) != 0u) medium = bdptStartMedium(scene, ray, left, on_surface, filling);
    let start_medium: float3 = medium.extinction;
    let start_filling: uint2 = filling;
    // The last vertex's sample, its throughput and weights awaiting its neighbour toward the camera
    var pending: bool = false;
    var sampled: SampleBSDF = SampleBSDF();
    var picked: uint = 0u;
    var picked_weight: float = 1.0f;
    var total: float = 1.0f;
    var delta_eta: float2 = float2(1.0f);
    var other: bool = false;
    var coated: bool = false;
    var coat_flags: uint = 0u;
    var parting: float3 = float3(0.0f);
    let most: uint = min(min(last - 2u, BDPT_VERTICES - 1u),
        min(start.limit, scene.lightBounces())) + 1u;
    // The bounces by kind of the vertices past y_1 and the passes from y_1 on, labelled by the lobes sampled
    let limits: uint = bdptLimits(scene);
    var counts: uint = 0u;
    var count: uint = 0u;
    var surface: Surface;
    var cop: CoplanarMedium = {};
    for (var step: uint = 0u; step < BDPT_SURFACES; step++) {
        let hit: Hit = scene.traverseInstanceBVH(ray, true, POW32, on_surface, left, false, KIND_CAMERA, 0.0f);
        let state: uint = noiseAddress(seed, BDPT_LIGHT_ADDRESS + 1u + 2u * step);
        // Free flight to the hit, media being closed by surfaces
        var weight: float3 = float3(1.0f);
        var glowed: float3;
        var scatter_g: float = medium.g;
        var collision: float = POW32;
        if (hit.instance_index != UINT_MAX) collision = bdptFlight(scene, ray, hit.distance, medium, filling,
            3.0f * draw(state, NOISE_FLIGHT).value, stream(seed, BDPT_LIGHT_ADDRESS + STREAM_MEDIUM + step),
            MediumRay(false, LOBE_NONE, 0u, hit.distance, 0.0f), weight, glowed, scatter_g);
        let scattered: bool = collision < hit.distance;
        if (!scattered && hit.instance_index == UINT_MAX) break;
        if (scene.mediaUsed() && (scattered || hit.distance > COPLANAR_EPS)) cop.n = float3(0.0f);
        let p: float3 = ray.origin + select(hit.distance, collision, scattered) * ray.unit_direction;
        if (pending) {
            // y_count's sample seen from its neighbour; a phase function's: beta *= 1
            pending = false;
            let yi: uint = count - 1u;
            let o: float3 = ray.unit_direction;
            // The light's own edge: its passes count where y_1's lobe is a delta, whose light no shadow ray brings, but
            // one, as emission is met past the last pass within the limit
            if (count == 1u) counts = select(counts - min(counts, 1u << BOUNCE_TRANSPARENT), 0u, sampled.pdf > 0.0f);
            var factor: float3 = float3(1.0f);
            if (bdptIsMedium(lights[yi])) {
                // dVC = Mis(1 / PDF) * (dVC * Mis(PDF_camera) + dVCM), dVCM = Mis(1 / PDF), the phase symmetric but for
                // the camera's aim
                var camera_pdf: float = sampled.pdf;
                if (scene.aimUsed()) camera_pdf = aimedPdf(scene, bdptAimOf(lights[yi]), sampled.pdf, lights[yi].l);
                dvc = bdptRoot(dvc * camera_pdf, bdptFirst(scene, lights[yi], count, BdptNee(lights[yi].p,
                    float3(0.0f), float3(0.0f), 0.0f, true), start)) / sampled.pdf;
                dvcm = 1.0f / sampled.pdf;
                if (count >= 2u) counts = counted(counts, BOUNCE_VOLUME);
            } else {
                surface = bdptShade(scene, lights[yi], p, - o);
                factor = bdptFactor(scene, surface, lights[yi], o, sampled, picked, picked_weight, total, delta_eta, other,
                    coated, coat_flags, hero);
                let cos_out: float = abs(dot(surface.geometry_n, o));
                // y's label: the kind of bounce of the lobe sampled, across the face or not between its camera's side
                // and its light's
                let kind: uint = bdptSlotKind(select(lobeSlot(sampled.lobe), 2u, sampled.lobe == LOBE_METAL || sampled.lobe == LOBE_TOON_GLOSSY),
                    dot(surface.geometry_n, o) * dot(surface.geometry_n, lights[yi].l)
                    <= 0.0f);
                if (count >= 2u) counts = counted(counts, 6u * kind);
                else start.first = lobeRead(sampled.lobe);
                if (sampled.pdf > 0.0f) {
                    var forward_d: float3;
                    var reverse_d: float3;
                    let light_nee: BdptNee = bdptSurfaceNee(surface, lights[yi].p, - o);
                    let aim: float4 = bdptSurfaceAim(scene, surface, light_nee);
                    bdptVertexDensities(scene, surface, false, 0.0f, - lights[yi].l, o, hero, forward_d, reverse_d, float4(0.0f), aim);
                    let forward: float = forward_d[kind];
                    if (!(forward > 0.0f)) break;
                    // dVC = Mis(cos_out / PDF_forward) * (dVC * Mis(PDF_reverse) + dVCM), dVCM = Mis(1 / PDF_forward)
                    dvc = cos_out / forward * bdptRoot(dvc * reverse_d[kind],
                        bdptFirst(scene, lights[yi], count, light_nee, start));
                    dvcm = 1.0f / forward;
                } else {
                    // Its pick's density taken as the same from either side, the delta's cancelling:
                    // dVC *= Mis(cos_out)
                    dvcm = 0.0f;
                    dvc *= cos_out;
                }
            }
            beta *= max(factor, float3(0.0f));
            // Russian roulette on the throughput relative to y_1's
            let survival: float = min(max(max(beta.x, max(beta.y, beta.z)) / max(max(lights[0].beta.x,
                max(lights[0].beta.y, lights[0].beta.z)), LEAST_NORMAL), 0.0f), 1.0f);
            if (!(survival > 0.0f) || (survival < 1.0f && survival < draw(lights[yi].state, NOISE_RR).value)) break;
            beta /= survival;
            if (!withinLimits(counts, limits)) break;
        }
        // The edge's free flight, on the camera's side of the vertex left
        beta *= weight;
        let to_prev: float3 = p - prev_p;
        let v_state: uint = noiseAddress(seed, BDPT_LIGHT_ADDRESS + 2u + 2u * step);
        let v_counts: uint = select(counts, 0u, count == 0u);
        if (scattered) {
            // y_count+1 in the medium: dVCM * Mis(d^2), its distance density outside the weights
            if (count > 0u || start.kind == 0u || start.kind == 4u) dvcm *= dot(to_prev, to_prev);
            if (count == 0u && start.kind == 3u && !bdptSoftSends(start, p)) break;
            count++;
            lights[count - 1u] = BdptVertex(float2(0.0f), UINT_MAX, 0u, POW32, p, - ray.unit_direction, beta,
                dvcm, dvc, v_state, scatter_g, v_counts);
            if (scene.aimUsed()) {
                let aim: float4 = bdptAim(scene, p, scatter_g);
                lights[count - 1u].uv = aim.xy;
                lights[count - 1u].distance = aim.z;
                lights[count - 1u].triangle_index = asuint(aim.w);
            }
            if (count >= most) break;
            var phase_pdf: float;
            let out_dir: float3 = samplePhase(scatter_g, ray.unit_direction, v_state, phase_pdf);
            sampled = SampleBSDF(out_dir, float3(1.0f), v_state, false, LOBE_DIFFUSE, phase_pdf);
            pending = true;
            prev_p = p;
            ray = Ray(p, out_dir);
            left = noHit();
            on_surface = false;
            continue;
        }
        if (scene.lampsUsed() && hit.is_point_light == 1u) {
            // Lamps occlude nothing, passed through as the path tracer's rays pass them, a transparent pass from y_1 on
            // but the one it starts in
            if (count > 0u || hit.instance_index != emitter.instance_index || emitter.is_point_light == 0u)
                counts = counted(counts, BOUNCE_TRANSPARENT);
            if (count > 0u && !withinLimits(counts, limits)) break;
            // From no margin, as a wall may stand right behind it
            ray.origin = p;
            left = hit;
            on_surface = false;
            continue;
        }
        surface = scene.surfaceAtPath(hit, prev_p, state, 0.0f, 1u, LOBE_NONE | LOBE_LIGHT,
            ray.unit_direction, float2(-1.0f));
        if (fullTarget() && surfaceCoverage(surface) < 1.0f) uncovered(surface, draw(state, NOISE_COVERAGE).value);
        if (surface.skip) {
            // No surface to its shader: a transparent pass, as the path tracer's
            counts = counted(counts, BOUNCE_TRANSPARENT);
            if (count > 0u && !withinLimits(counts, limits)) break;
            ray.origin = p;
            left = hit;
            on_surface = true;
            continue;
        }
        if (bdptHairy(scene, surface)) break;
        // The light's side samples the next direction, which also tells a straight pass from a vertex
        let in_dir: float3 = ray.unit_direction;
        if (scene.dispersionUsed() && surfaceDispersive(surface)) parts = max(parts, 1u);
        let is_inside: bool = surface.material.transmission > 0.0f && dot(in_dir, surface.geometry_n) > 0.0f;
        // The way through coloured glass, as the path tracer's
        if (is_inside) beta *= beerLambert(hit.distance, surface.material.absorption);
        let raw_gn: float3 = surface.geometry_n;
        var faced_base: Surface = surface;
        facingRay(faced_base, in_dir);
        var eta: float2 = bdptFace(surface, in_dir, hero, other);
        var material: Material = surface.material;
        total = 1.0f;
        var facets: Facets;
        if ((fullTarget() && surfaceClosureCount(surface) >= 2u)) {
            let pick: ClosurePick = closuresPick(in_dir, surface.smooth_n, surfaceClosureOffset(surface),
                surfaceClosureRaw(surface), hero, state);
            total = pick.total;
            if (!(total > 0.0f)) break;
            material = pick.material;
            facets = pick.facets;
            eta = pick.eta;  // The picked closure's own IOR's, for its sample and its delta
            picked = pick.index;
            picked_weight = closureWeight(surfaceClosureOffset(surface), pick.index);
        } else {
            facets = pathFacets(in_dir, surface.smooth_n, material, state, hero);
            picked = 0u;
            picked_weight = 1.0f;
        }
        coated = coatCovers(material, state);
        coat_flags = 0u;
        if (coated) {
            let r_n: float3 = surfaceRelief(surface);
            if (bdptRelief() && surfaceGroove(surface) != 0.0f && dot(r_n, r_n) < 4.0f * (1.0f - BIAS)
                && !(dot(material.coat_normal, material.coat_normal) > 0.0f)) {
                surface = faced_base;
                let pre_sn: float3 = surface.smooth_n;
                reliefMet(surface, in_dir, true, false, true);
                other = any(surface.smooth_n != pre_sn);
            }
            let none: Toward[2] = {};
            var drop: float3x3[2];
            sampled = coatOn(surface, material, in_dir, hero, uint2(0u), none, drop, coat_flags, true);
            sampled.pdf = select(max(abs(sampled.pdf), BDPT_LEAST_DENSITY), 0.0f, (coat_flags & 2u) != 0u);
        } else sampled = sampleBSDF(in_dir, surface.smooth_n, material, eta.x, eta.y, facets, state, float2(0.0f));
        let coplanar: bool = scene.mediaUsed() && isCoplanar(cop, hit.distance, raw_gn);
        if (!coated && sampled.lobe == LOBE_REFRACT && material.ior == 1.0f) {
            // A straight pass is no vertex: the shadow rays' transmittance over the edge through it
            counts = counted(counts, BOUNCE_TRANSPARENT);
            if (count > 0u && !withinLimits(counts, limits)) break;
            beta *= sampled.throughput * total;
            if (scene.mediaUsed() && surfaceEncloses(surface)) coplanarRecord(cop, coplanar, medium, filling, raw_gn);
            bdptCross(scene, surface, raw_gn, hit, in_dir, in_dir, medium, filling);
            ray.origin = p;
            left = hit;
            on_surface = true;
            continue;
        }
        // y_count+1: dVCM * Mis(d^2) / Mis(cos), dVC / Mis(cos), from the unlifted neighbour, y_1 of a light at
        // infinity without the first edge's distance
        let cos_in: float = abs(dot(raw_gn, in_dir));
        if (!(cos_in > 0.0f)) break;
        if (count > 0u || start.kind == 0u || start.kind == 4u) dvcm *= dot(to_prev, to_prev);
        dvcm /= cos_in;
        dvc /= cos_in;
        let tri_size: float = largest(scene.worldTriangle(hit.instance_index, hit.triangle_index));
        // A soft lamp's beam lights y_1 only where y_1's disk takes the ray back
        if (count == 0u && start.kind == 3u && !bdptSoftSends(start, p)) break;
        count++;
        if (count == 1u) start.crossing = bdptCrossing(surface);
        lights[count - 1u] = BdptVertex(hit.uv, hit.instance_index, hit.triangle_index, hit.distance, p, - in_dir,
            beta * bdptScattered(surface, in_dir, state), dvcm, dvc, v_state, tri_size, v_counts);
        let out_dir: float3 = sampled.unit_direction;
        // A ray that rough glass's facets or a coat's bounces sent on is the camera subpath's alone, of no density
        if (count >= most || (roughGlassUsed() && sampled.pdf < 0.0f) || (coated && (coat_flags & 8u) != 0u)
            || wrongSide(is_inside, sampled.refracted, out_dir, surface.geometry_n)
            || (scene.dispersionUsed() && bdptPartsWide(parting, parts, hero, in_dir, sampled, is_inside, eta, material)))
            break;
        delta_eta = select(float2(1.0f), wavelengthEta(material, select(1.0f, -1.0f, dot(in_dir, raw_gn) > 0.0f), hero),
            sampled.refracted && !isThin(material) && material.transmission > 0.0f);
        pending = true;
        prev_p = p;
        bdptCross(scene, surface, raw_gn, hit, in_dir, out_dir, medium, filling);
        if (scene.mediaUsed()) coplanarResolve(scene, cop, coplanar, surfaceEncloses(surface), p, raw_gn, in_dir,
            out_dir, hit, medium, filling);
        let up: float = sign(dot(out_dir, surface.geometry_n));
        ray = Ray(offFace(p + surface.geometry_offset * bdptLift(surface) * up, up * surface.geometry_n,
            tri_size + hit.distance), out_dir);
        left = noHit();
        on_surface = false;
    }
    // Soft lamp beam starts at start.p on the centre plane across dir; y_1's facing disk lies back along start.omega:
    // y_0 = bdptSoftPoint(start, y_1), back = (y_0 - start.p).omega >= 0 => T(y_0, y_1) = T(y_0, start.p) * T(start.p, y_1)
    if (count > 0u && start.kind == 3u) {
        let back: float = dot(bdptSoftPoint(start, lights[0].p) - start.p, start.omega);
        if (back > 0.0f) {
            let soft_t: float3 = scene.shadowTransmittanceIn(Ray(start.p, start.omega), back,
                start_medium, start_filling, stream(seed, BDPT_LIGHT_ADDRESS + STREAM_MEDIUM + BDPT_SURFACES + 1u), 0u,
                LOBE_NONE | select(0u, LOBE_PASSING, scene.shadowsApart()), false, back, 0.0f, noHit(), noHit());
            if (all(soft_t == float3(0.0f))) return 0u;
            for (var j: uint = 0u; j < count; j++) lights[j].beta *= soft_t;
        }
    }
    // Each vertex traced to the camera, t = 1, from one place: the module's compile inlines bdptSplat (it traces) at
    // every call
    for (var j: uint = 0u; j < count; j++) {
        bdptSplat(scene, lights[j], j + 1u, start, scale / share, hero, spectral_weight, limits, parted);
    }
    return count;
}

// Emission met by the camera subpath, t >= 2, against the light tree's sample from the vertex left (none past a delta
// lobe) and every light subpath start; dVCM and dVC those leaving the vertex left
// w = 1 / (1 + Mis(PDF_direct_area) * dVCM_z + Mis(PDF_emission) * dVC_z), dVCM_z and dVC_z arriving
// = 1 / (1 + Mis(PDF_direct) * dVCM + Mis(PDF_emission) * dVC / Mis(cos_light)), the distance cancelling
func bdptEmitted<S: IScene>(scene: S, hit: Hit, light_point: float3, in_dir: float3, dvcm: float, dvc: float,
    HELD prev: BdptNee, prev_delta: bool, share: float) -> float {
    var cos_light: float;
    let emission: float = bdptEmission(scene, hit, light_point, prev.p, - in_dir, cos_light);
    var w_camera: float = 0.0f;
    if (!prev_delta) w_camera = bdptMis(bdptNeePdf(scene, prev, scene.lightSlot(hit), light_point) * dvcm);
    if (emission > 0.0f) w_camera += bdptMis(emission * share * dvc / cos_light);
    return bdptStrategy(1.0f / (1.0f + w_camera), 1u);
}

// A camera vertex's BSDF or phase function toward out_dir by the kind of bounce: f(v, l) |ns.l|, the phase
func bdptVertexTerms(HELD surface: Surface, medium: bool, g: float, in_dir: float3, out_dir: float3, wavelength: float)
    -> float3x3 {
    if (medium) {
        return float3x3(float3(phaseHG(g, dot(in_dir, out_dir))), float3(0.0f), float3(0.0f));
    }
    return bdptTerms(surface, in_dir, out_dir, wavelength);
}

// Whether a surface is hair, which ends light subpaths: a camera's goes on by the path tracer's strategies, s = 0 and s = 1,
// alone
[ForceInline] func bdptHairy<S: IScene>(scene: S, HELD surface: Surface) -> bool {
    return scene.hairUsed() && dot(surfaceHair(surface), surfaceHair(surface)) > 0.0f;
}
// Hair's f(v, l) cos and MIS density toward dir, in the row of its bounce
func bdptHair<S: IScene>(scene: S, HELD surface: Surface, in_dir: float3, dir: float3, out density: float3)
    -> float3x3 {
    let l: SampleBSDF = scene.connectHair(surfaceHair(surface), surface.material.albedo, surface.material.specular_tint,
        in_dir, dir);
    var f: float3x3 = float3x3(0.0f);
    density = float3(0.0f);
    f[bounceKind(l.lobe, false) / 6u] = l.throughput * l.pdf;
    density[bounceKind(l.lobe, false) / 6u] = l.pdf;
    return f;
}

// The light tree's sample at a camera vertex by the path tracer's own weight, and the sky's sample's BSDF over its
// density alike
[noinline] func bdptWalked<S: IScene>(scene: S, HELD surface: Surface, medium: bool, g: float, in_dir: float3, HELD light: TreeSample,
    wavelength: float, competing: bool, hidden: uint = 0u) -> float3 {
    if (medium) {
        if ((hidden & 8u) != 0u) return float3(0.0f);
        let phase: float = phaseHG(g, dot(in_dir, light.dir));
        var pdf: float = phase;
        if (scene.aimUsed()) pdf = aimedPdf(scene, bdptAimAt(surface), phase, light.dir);
        return light.radiance * phase * powerHeuristic(light.density, select(0.0f, pdf, competing
            && light.density > 0.0f));
    }
    if (bdptHairy(scene, surface)) {
        if ((hidden & 2u) != 0u) return float3(0.0f);
        return hairLight(scene, surface, in_dir, light, competing);
    }
    var faced: Surface = surface;
    let eta: float2 = bdptFace(faced, in_dir, wavelength);
    var lit: float3 = float3(0.0f);
    let mixed: bool = fullTarget() && surfaceClosureCount(faced) >= 2u;
    var covered: bool = false;
    if (coatUsed()) {
        var material: Material = faced.material;
        var total: float = 1.0f;
        var part: float = 1.0f;
        if (mixed) {
            let picked: ClosurePick = closuresPick(in_dir, faced.smooth_n, surfaceClosureOffset(faced),
                surfaceClosureRaw(faced), wavelength, faced.random_state);
            material = picked.material;
            total = picked.total;
        }
        covered = total > 0.0f && coatCovers(material, faced.random_state);
        if (covered) {
            if (mixed) part = closureShare(surfaceClosureOffset(faced), surfaceClosureCount(faced), faced.random_state, total);
            var coat_lit: float3x3[2] = {};
            var coat_flags: uint = 0u;
            let to: Toward[2] = {
                Toward(light.dir, select(1.0f, light.density / part, light.density > 0.0f), competing && light.density > 0.0f, false, float3(0.0f)),
                Toward(light.dir, 0.0f, false, false, float3(0.0f))};
            coatOn(faced, material, in_dir, wavelength, uint2(hidden, 0u), to, coat_lit, coat_flags);
            lit = (coat_lit[0][0] + coat_lit[0][1] + coat_lit[0][2]) * total;
        }
    }
    if (covered && !mixed) return lit * light.radiance;
    let facets: Facets = pathFacets(in_dir, faced.smooth_n, faced.material, faced.random_state, wavelength);
    var terms: float3[6];
    var pdfs: float[6];
    return (lit + towardLobes(false, bdptRelief(), bdptRelief(), false, in_dir, light.dir, faced, wavelength, eta,
        dot(faced.geometry_n, - in_dir) * dot(faced.geometry_n, light.dir) <= 0.0f, facets, light.density,
        competing, 6u, hidden, terms, pdfs)) * light.radiance;
}
[noinline] func bdptWalkedSky<S: IScene>(scene: S, HELD surface: Surface, in_dir: float3, dir: float3, pdf: float, wavelength: float,
    is_inside: bool, competing: bool, depth: uint) -> float3 {
    var faced: Surface = surface;
    let eta: float2 = bdptFace(faced, in_dir, wavelength);
    var color: float3 = float3(0.0f);
    let mixed: bool = fullTarget() && surfaceClosureCount(faced) >= 2u;
    var covered: bool = false;
    if (coatUsed()) {
        var material: Material = faced.material;
        var total: float = 1.0f;
        var part: float = 1.0f;
        if (mixed) {
            let picked: ClosurePick = closuresPick(in_dir, faced.smooth_n, surfaceClosureOffset(faced),
                surfaceClosureRaw(faced), wavelength, faced.random_state);
            material = picked.material;
            total = picked.total;
        }
        covered = total > 0.0f && coatCovers(material, faced.random_state);
        if (covered) {
            if (mixed) part = closureShare(surfaceClosureOffset(faced), surfaceClosureCount(faced), faced.random_state, total);
            var coat_lit: float3x3[2] = {};
            var coat_flags: uint = 0u;
            let to: Toward[2] = {
                Toward(dir, 0.0f, false, false, float3(0.0f)),
                Toward(dir, pdf / part, competing, true, float3(0.0f))};
            coatOn(faced, material, in_dir, wavelength, uint2(0u), to, coat_lit, coat_flags);
            let cs: float3x3 = coat_lit[1] * (total / part);
            color = cs[0] + cs[1] + cs[2];
            if (scene.worldReadsPath() && any(color != float3(0.0f))) {
                let d0: bool = diffuseLobe(material) == LOBE_DIFFUSE;
                let far: bool = wrongSide(is_inside, false, dir, faced.geometry_n);
                let dt: bool = isTranslucent(material) && !(material.transmission > 0.0f) && far;
                var cterms: float3[6] = {select(float3(0.0f), cs[0], d0) + select(float3(0.0f), cs[2], dt),
                    select(cs[2], float3(0.0f), dt), cs[1], select(cs[0], float3(0.0f), d0), float3(0.0f), float3(0.0f)};
                var cpdfs: float[6] = {float(any(cterms[0] != float3(0.0f))), float(any(cterms[1] != float3(0.0f))),
                    float(any(cs[1] != float3(0.0f))), float(!d0 && any(cs[0] != float3(0.0f))), 0.0f, 0.0f};
                color = skyColor(scene, dir, cterms, cpdfs, depth, far);
            }
        }
    }
    if (covered && !mixed) return color;
    return color + skySeen(scene, in_dir, dir, faced, wavelength, eta, is_inside, pathFacets(in_dir, faced.smooth_n,
        faced.material, faced.random_state, wavelength), pdf, competing, depth, 6u);
}

// s = 1 at the camera vertex z_t, the last scattering vertex: the light tree's sample and the sky's, each kind of
// bounce of z_t by its own densities; f the BSDF or phase toward a direction
// w = 1 / (Mis(PDF_bsdf / PDF_direct) + 1 + Mis(PDF_emission cos_z / (PDF_direct cos_light))
//     * (dVCM + dVC * Mis(PDF_reverse)))
// Where surfaces pass a shadow ray otherwise than a path's (shadowsApart), T_shadow and T_path, no other strategy
// brings their difference: T_path w + (T_shadow - T_path) w_walk by the path tracer's weight, whose expected value it
// then has; in two calls of the same sample, T_shadow w_walk, then (passing) T_path (w - w_walk)
func bdptLightSample<S: IScene>(scene: S, HELD surface: Surface, medium: bool, g: float, HELD nee: BdptNee, in_dir: float3,
    HELD context: ShadowContext, address: uint, b: uint, lobe: uint, beta: float3, dvcm: float, dvc: float,
    hero: float, is_inside: bool, filling: uint2,
    extinction: float3, share: float, passing: bool, competing: bool, aim: float4) -> float3 {
    var color: float3 = float3(0.0f);
    let p: float3 = nee.p;
    let kinds: uint = select(3u, 1u, medium);
    let hair: bool = !medium && bdptHairy(scene, surface);
    var forward: float3;
    let weighed: bool = passing || !scene.shadowsApart();
    var crossing: ShadowContext = context;
    if (passing) crossing.lobe |= LOBE_PASSING;
    // The light tree's sample
    var light: TreeSample = sampleLightTree(scene, p, select(nee.smooth_n, float3(0.0f), medium),
        select(nee.geometry_n, float3(0.0f), medium), nee.offset, nee.sided, address, crossing, false);
    var hidden: uint = 0u;
    if (scene.veiledUsed()) hidden = lightVeils(scene, light);
    if (scene.shadowsApart() && any(light.radiance > float3(0.0f))) {
        // Whole past what shadow rays pass by and paths meet, as the path tracer's (metBy)
        var met: uint = 0u;
        if (scene.shadowlessUsed() && light.density > 0.0f) {
            let start: float3 = p + nee.offset * select(nee.smooth_n * select(1.0f, sign(dot(nee.geometry_n, light.dir)), nee.sided),
                float3(0.0f), medium);
            var left: Hit = noHit();
            if (hair) left = context.own;
            met = metBy(scene, Ray(start, light.dir), shadowLength(light.emitter_point - start), !medium && !hair,
                left, light.emitter);
        }
        color = select(1.0f, -1.0f, passing) * beta * bdptWalked(scene, surface, medium, g, in_dir, light, hero,
            competing && met == 0u, hidden) * bdptStrategy(select(0.0f, 1.0f, met < MET_GLOW), 2u);
    }
    if (weighed && any(light.radiance > float3(0.0f))) {
        var f: float3x3;
        if (hair) f = bdptHair(scene, surface, in_dir, light.dir, forward);
        else f = bdptVertexTerms(surface, medium, g, in_dir, light.dir, hero);
        if (scene.veiledUsed() && hidden != 0u) {
            if (medium) {
                if ((hidden & 8u) != 0u) f[0] = float3(0.0f);
            } else {
                for (var k: uint = 0u; k < 3u; k++) if (((hidden >> k) & 1u) != 0u) f[k] = float3(0.0f);
            }
        }
        let onward_ok: bool = roughGlassUsed() && !medium && !hair && (!scene.veiledUsed()
            || ((hidden >> select(1u, 2u, dot(surface.geometry_n, - in_dir) * dot(surface.geometry_n, light.dir) <= 0.0f)) & 1u) == 0u);
        let delta: bool = !(light.density > 0.0f);
        let to_light: float3 = light.emitter_point - p;
        let d2: float = dot(to_light, to_light);
        if (light.emitter.instance_index == UINT_MAX || !(d2 > 0.0f)) {
            // No emitter or zero distance: no other strategy reaching it
            color += beta * (f[0] + f[1] + f[2]) * light.radiance * bdptStrategy(1.0f, 2u);
            if (onward_ok) color += beta * bdptOnward(surface, in_dir, light.dir, hero, 0.0f)
                * light.radiance * bdptStrategy(1.0f, 2u);
        } else {
            let l: float3 = normalize(to_light);
            let direct: float = bdptNeePdf(scene, nee, scene.lightSlot(light.emitter), light.emitter_point)
                * select(1.0f, d2, delta);
            if (direct > 0.0f) {
                var cos_light: float;
                let emission: float = bdptEmission(scene, light.emitter, light.emitter_point, p, - l, cos_light);
                let cos_z: float = select(abs(dot(nee.geometry_n, l)), 1.0f, medium);
                var reverse: float3 = float3(0.0f);
                if (!hair) bdptVertexDensities(scene, surface, medium, g, in_dir, l, hero, forward, reverse, aim);
                for (var k: uint = 0u; k < kinds; k++) {
                    if (all(f[k] == float3(0.0f))) {
                        continue;
                    }
                    var w_camera: float = 0.0f;
                    if (emission > 0.0f) w_camera = bdptMis(emission * share * cos_z / (direct * cos_light)
                        * bdptRoot(dvcm, dvc * reverse[k]));
                    let w_s0: float = select(bdptMis(forward[k] / direct), 0.0f, delta);
                    color += beta * f[k] * light.radiance
                        * bdptStrategy(1.0f / (w_s0 + 1.0f + w_camera), 2u);
                }
                if (onward_ok) color += beta * bdptOnward(surface, in_dir, light.dir, hero, select(direct, 0.0f, delta))
                    * light.radiance * bdptStrategy(1.0f, 2u);
            }
        }
        if ((bdptRelief() || coatUsed()) && !medium && !hair) color += beta * bdptBounced(surface, in_dir, light.dir, hero,
            light.density, hidden) * light.radiance * bdptStrategy(1.0f, 2u);
    }
    // The sky's sample by its CDF, the path tracer's at a surface
    if (environmentMapped(scene) && (scene.fogSkyUsed() || weighed || !medium)) {
        // The direction the path tracer's sky sample draws; the terms of the strategies toward it first, so that no
        // shadow ray is traced where no lobe reaches the sky, then the light along it through one shadow ray, a
        // surface's lifted off its side toward dir, through the medium on that side
        let dir: float3 = skyDirection(scene, address);
        let pdf: float = environmentPdf(scene, dir);
        var f: float3x3;
        if (hair) f = bdptHair(scene, surface, in_dir, dir, forward);
        else f = bdptVertexTerms(surface, medium, g, in_dir, dir, hero);
        var bounced: float3 = float3(0.0f);
        if ((bdptRelief() || coatUsed()) && !medium && !hair && pdf > 0.0f) bounced = bdptBounced(surface, in_dir, dir, hero, pdf);
        var radiance: float3 = float3(0.0f);
        var onward: float3 = float3(0.0f);
        if (roughGlassUsed() && !medium && !hair && pdf > 0.0f) onward = bdptOnward(surface, in_dir, dir, hero, pdf);
        if (pdf > 0.0f && (any(f[0] != float3(0.0f)) || any(f[1] != float3(0.0f)) || any(f[2] != float3(0.0f))
            || (roughGlassUsed() && any(onward != float3(0.0f)))
            || ((bdptRelief() || coatUsed()) && any(bounced != float3(0.0f))))) {
            let inside: bool = is_inside != wrongSide(is_inside, false, dir, surface.geometry_n);
            let front: bool = dot(context.side, dir) > 0.0f;
            var left: Hit = noHit();
            if (hair) left = context.own;
            radiance = scene.shadowTransmittanceIn(Ray(select(p, p + surface.geometry_offset
                * select(nee.smooth_n, - nee.smooth_n, inside), !medium), dir), POW32,
                select(extinction, select(context.extinction_behind, context.extinction_front, front), !medium),
                select(filling, select(context.fillings.xy, context.fillings.zw, front), !medium), address,
                select(b, context.depth, !medium), select(lobe, context.lobe, !medium)
                | select(0u, LOBE_PASSING, passing),
                !medium && context.surface && !context.fiber, context.length, select(0.0f, context.width, !medium),
                left, noHit());
            // The world shaded only where its light gets through
            if (!scene.worldReadsPath() && any(radiance != float3(0.0f)))
                radiance *= scene.env_map_sample(dir, 0u, LOBE_NONE);
            // The path tracer samples no sky at hair, nor in a medium without fogSkyUsed
            if (scene.shadowsApart() && !hair && (scene.fogSkyUsed() || !medium) && any(radiance > float3(0.0f))) {
                var walked: float3 = radiance;
                var met: uint = 0u;
                if (scene.shadowlessUsed() && competing) {
                    if (medium) met = metBy(scene, Ray(p, dir), POW32, false, noHit(), noHit());
                    else met = skyPast(scene, p, surface, is_inside, dir);
                }
                if (scene.fogSkyUsed() && medium) {
                    var aim: float4 = float4(0.0f);
                    if (scene.aimUsed()) aim = bdptAimAt(surface);
                    walked *= skyPhase(scene, g, in_dir, dir, competing && met == 0u, aim);
                    if (scene.worldReadsPath()) walked *= scene.env_map_sample(dir, b, LOBE_DIFFUSE);
                } else {
                    walked *= bdptWalkedSky(scene, surface, in_dir, dir, pdf, hero, is_inside, competing && met == 0u,
                        context.depth);
                }
                color += select(1.0f, -1.0f, passing) * beta * walked * bdptStrategy(1.0f, 2u);
            }
        }
        if (weighed && any(radiance > float3(0.0f))) {
            let cos_z: float = select(abs(dot(nee.geometry_n, dir)), 1.0f, medium);
            var reverse: float3 = float3(0.0f);
            if (!hair) bdptVertexDensities(scene, surface, medium, g, in_dir, dir, hero, forward, reverse, aim);
            let emission: float = bdptSkyEmission(scene, p, dir);
            for (var k: uint = 0u; k < kinds; k++) {
                if (all(f[k] == float3(0.0f))) {
                    continue;
                }
                let w_camera: float = bdptMis(emission * share * cos_z / pdf * bdptRoot(dvcm, dvc * reverse[k]));
                var world: float3 = float3(1.0f);
                if (scene.worldReadsPath()) world = bdptWorld(scene, dir, b, k, bdptCrossing(surface));
                color += beta * f[k] * radiance * world / pdf
                    * bdptStrategy(1.0f / (bdptMis(forward[k] / pdf) + 1.0f + w_camera), 2u);
            }
            if (roughGlassUsed() && any(onward != float3(0.0f))) {
                let far: bool = dot(surface.geometry_n, - in_dir) * dot(surface.geometry_n, dir) <= 0.0f;
                if (scene.worldReadsPath()) onward *= bdptWorld(scene, dir, b, select(1u, 2u, far), bdptCrossing(surface));
                color += beta * onward * radiance / pdf * bdptStrategy(1.0f, 2u);
            }
            if ((bdptRelief() || coatUsed()) && any(bounced != float3(0.0f))) {
                if (scene.worldReadsPath()) {
                    let glossy: float3 = bdptBounced(surface, in_dir, dir, hero, pdf, 5u);
                    let trans: float3 = bdptBounced(surface, in_dir, dir, hero, pdf, 3u);
                    bounced = max(bounced - glossy - trans, float3(0.0f)) * bdptWorld(scene, dir, b, 0u, bdptCrossing(surface))
                        + glossy * bdptWorld(scene, dir, b, 1u, bdptCrossing(surface))
                        + trans * bdptWorld(scene, dir, b, 2u, bdptCrossing(surface));
                }
                color += beta * bounced * radiance / pdf * bdptStrategy(1.0f, 2u);
            }
        }
    }
    return color;
}

// s >= 2: the camera vertex z_t joined to light vertex y, shaded as seen from z_t, each pair of kinds of bounce of
// theirs within the limits (y_1, the last scattering vertex, by every kind), counts the camera's bounces by kind up to
// z_t-1 and passes up to z_t
// w = 1 / (Mis(PDF_camera_area) * (dVCM_y + dVC_y * Mis(PDF_y_reverse)) + 1
//     + Mis(PDF_light_area) * (dVCM_z + dVC_z * Mis(PDF_z_reverse)))
func bdptJoin<S: IScene>(scene: S, HELD surface: Surface, medium: bool, g: float, HELD nee: BdptNee, in_dir: float3,
    HELD context: ShadowContext, HELD y: BdptVertex, y_index: uint, HELD start: BdptStart, b: uint, beta: float3,
    dvcm: float, dvc: float, hero: float, counts: uint, limits: uint, aim: float4) -> float3 {
    let p: float3 = nee.p;
    let to_y: float3 = y.p - p;
    let d2: float = dot(to_y, to_y);
    if (!(d2 > 0.0f)) return float3(0.0f);
    let e: float3 = to_y * rsqrt(d2);
    let f_z: float3x3 = bdptVertexTerms(surface, medium, g, in_dir, e, hero);
    if (all(f_z[0] == float3(0.0f)) && all(f_z[1] == float3(0.0f)) && all(f_z[2] == float3(0.0f))) return float3(0.0f);
    var light_forward: float3;
    var light_reverse: float3;
    var light_nee: BdptNee;
    let f_y: float3x3 = bdptLightTerms(scene, y, p, e, hero, light_forward, light_reverse, light_nee);
    let y_medium: bool = bdptIsMedium(y);
    let cos_z: float = select(abs(dot(nee.geometry_n, e)), 1.0f, medium);
    let cos_y: float = select(abs(dot(light_nee.geometry_n, e)), 1.0f, y_medium);
    let lift_y: float3 = offFace(y.p - light_nee.offset * light_nee.smooth_n * sign(dot(light_nee.geometry_n, e)),
        - light_nee.geometry_n * sign(dot(light_nee.geometry_n, e)), select(y.g_size, 0.0f, y_medium) + sqrt(d2));
    let lift_z: float3 = select(nee.smooth_n * sign(dot(nee.geometry_n, e)), e, medium);
    var crossing: ShadowContext = context;
    crossing.lobe |= select(0u, LOBE_PASSING, scene.shadowsApart());
    let transmitted: float3 = lightTransmittance(scene, p, lift_z, nee.offset, lift_y - (p + nee.offset * lift_z),
        crossing, y.state, noHit());
    if (all(transmitted == float3(0.0f))) return float3(0.0f);
    var joined: uint = bdptAdd(counts, y.counts);
    let told: uint = bdptEdge(scene, start, limits, p + nee.offset * lift_z, lift_y, context.own, joined);
    var camera_forward: float3;
    var camera_reverse: float3;
    bdptVertexDensities(scene, surface, medium, g, in_dir, e, hero, camera_forward, camera_reverse, aim);
    let first: float = bdptFirst(scene, y, y_index, light_nee, start);
    var color: float3 = float3(0.0f);
    for (var kz: uint = 0u; kz < select(3u, 1u, medium); kz++) {
        if (all(f_z[kz] == float3(0.0f))) continue;
        let through_z: uint = counted(joined, bdptKindBits(kz, medium));
        for (var ky: uint = 0u; ky < select(3u, 1u, y_medium); ky++) {
            if (all(f_y[ky] == float3(0.0f)) || !withinLimits(select(through_z,
                counted(through_z, bdptKindBits(ky, y_medium)), y_index >= 2u), limits)) continue;
            let w_light: float = bdptMis(camera_forward[kz] * cos_y / d2 * bdptRoot(first, y.dvc * light_reverse[ky]));
            let w_cam: float = bdptMis(light_forward[ky] * cos_z / d2 * bdptRoot(dvcm, dvc * camera_reverse[kz]));
            let camera: float3 = beta * f_z[kz] * cos_y / d2 * transmitted * bdptSky(scene, start, y_index, ky, bdptDepth(scene, b + y_index, told));
            color += camera * f_y[ky] * y.beta * bdptStrategy(1.0f / (w_light + 1.0f + w_cam), 4u);
        }
    }
    return color;
}

// A camera vertex's dVC split by the strategies it weighs, dvc[i] that of those of i + 2 more light vertices than the
// connection's own, kept up to L + 2 light vertices of the scene's most light bounces L (reach = L + 1 parts): the
// strategies past it, which no light subpath traces, weigh nothing. The first n parts' together, none for n <= 0
func bdptParts(HELD dvc: float[BDPT_VERTICES], n: int) -> float {
    var sum: float = 0.0f;
    for (var i: int = 0; i < min(n, int(BDPT_VERTICES)); i++) sum = bdptRoot(sum, dvc[i]);
    return sum;
}

// dVC's parts past a scatter: each one strategy further, times scale, the first the vertex left's dVCM's term
func bdptShift(inout dvc: float[BDPT_VERTICES], reach: uint, first: float, scale: float) {
    for (var i: uint = reach - 1u; i > 0u; i--) dvc[i] = dvc[i - 1u] * scale;
    dvc[0] = first;
}

// A camera vertex z_t awaiting its connections: what bdptLightSample and bdptJoin read of it
public struct BdptJoining {
    Surface surface;
    bool medium;
    float g;
    BdptNee nee;
    float3 in_dir;
    ShadowContext context;
    uint address;
    uint lobe;
    float3 beta;
    float dvcm;
    bool is_inside;
    uint2 filling;
    float3 extinction;
    uint counts;
    uint t;
    float4 aim;
};

// Hands a renderer's pass the emission seen directly: once a sample, by its part of three colours (hero 0), its others
// seeing the same
[ForceInline] func bdptView<S: IScene>(scene: S, light: float3, hero: float) {
    if (hero == 0.0f) scene.viewedLight(UINT_MAX, finite(light) / float(scene.samples()));
}
[ForceInline] func bdptQueue(inout j: BdptJoining, medium: bool, g: float, nee: BdptNee, in_dir: float3,
    HELD context: ShadowContext, address: uint, lobe: uint, beta: float3, dvcm: float, is_inside: bool,
    filling: uint2, extinction: float3, counts: uint, t: uint, aim: float4 = float4(0.0f)) {
    j.medium = medium; j.g = g; j.nee = nee; j.in_dir = in_dir; j.context = context; j.address = address;
    j.lobe = lobe; j.beta = beta; j.dvcm = dvcm; j.is_inside = is_inside; j.filling = filling;
    j.extinction = extinction; j.counts = counts; j.t = t; j.aim = aim;
}
[ForceInline] func bdptHitEmit<S: IScene>(scene: S, hit: Hit, p: float3, in_dir: float3, emission: float3,
    beta: float3, t: uint, last: uint, lit: bool, dvcm: float, dvc: float, HELD prev: BdptNee, prev_delta: bool,
    share: float, hero: float, inout color: float3) {
    if (t == 1u) { color += beta * emission; if (scene.passUsed()) bdptView(scene, beta * emission, hero); }
    else if (t <= last && lit) color += beta * emission * bdptEmitted(scene, hit, p, in_dir, dvcm, dvc, prev, prev_delta, share);
}

// SMS at a camera vertex x that is seen only past sharp glass: no light subpath joins the camera there, none a vertex
// before it (dVCM = dVC = 0) nor the smooth casters past it, so that the path a ray off x follows through them to a light
// is the camera subpath's alone, of weight 1. SMS brings it as in the path tracer, the ray only where SMS doesn't find it
// again: each such path once. state: 1 off such an x, 1 + k past k smooth casters since, 0 else
func bdptRefound<S: IScene>(scene: S, hit: Hit, light: float3, state: uint, trail: ManifoldTrail, hero: float, seed: uint) -> bool {
    if (!scene.manifoldUsed() || state < 2u) return false;
    let sky: bool = hit.instance_index == UINT_MAX;
    if (sky && (state > 2u || !environmentMapped(scene) || !(environmentPdf(scene, light) > 0.0f))) return false;
    if (!sky) {
        let slot: uint = scene.lightSlot(hit); var held: bool = false;
        if (slot != UINT_MAX && scene.lightBounds(0u).phi > 0.0f) lightLeaf(scene, slot, held);
        if (!held) return false;
    }
    var met: ManifoldTrail = trail;
    met.kind = 1u | ((state - 1u) << 2u) | select(0u, trail.kind & MANIFOLD_TURNED, manifoldGrooved(scene));
    met.wavelength = select(hero, 1.0f, hero == 0.0f);
    return scene.manifoldRefound(met, light, hit, seed);
}

// A camera vertex's light samples, and its join with a light vertex, each on CUDA in an OptiX direct callable of its own,
// called from the one place that makes them: OptiX holds the deepest callable's stack twice, which with them inlined was
// most of the camera subpath's
func bdptLit<S: IScene>(scene: S, HELD joining: BdptJoining, dvc: float, hero: float, share: float, passing: bool,
    last: uint) -> float3 {
    return bdptLightSample(scene, joining.surface, joining.medium, joining.g, joining.nee, joining.in_dir,
        joining.context, joining.address, joining.context.depth, joining.lobe, joining.beta, joining.dvcm, dvc, hero,
        joining.is_inside, joining.filling, joining.extinction, share, passing, joining.t + 2u <= last, joining.aim);
}
func bdptJoined<S: IScene>(scene: S, HELD joining: BdptJoining, HELD y: BdptVertex, y_index: uint, HELD start: BdptStart,
    dvcm: float, dvc: float, hero: float, limits: uint) -> float3 {
    return bdptJoin(scene, joining.surface, joining.medium, joining.g, joining.nee, joining.in_dir, joining.context, y,
        y_index, start, joining.t - 1u, joining.beta, dvcm, dvc, hero, joining.counts, limits, joining.aim);
}
func bdptLitCuda(HELD joining: BdptJoining, dvc: float, hero: float, share: float, passing: bool, last: uint) -> float3 {
    __target_switch {
    case cuda: __intrinsic_asm "fcptBdptLit($0, $1, $2, $3, $4, $5)";
    }
}
func bdptJoinedCuda(HELD joining: BdptJoining, HELD y: BdptVertex, y_index: uint, HELD start: BdptStart, dvcm: float,
    dvc: float, hero: float, limits: uint) -> float3 {
    __target_switch {
    case cuda: __intrinsic_asm "fcptBdptJoined($0, $1, $2, $3, $4, $5, $6, $7)";
    }
}
// One camera sample past its light subpath, count vertices of it kept: its camera subpath from the domain met, segment
// by segment through the media in three colours, its indices those of the wavelength hero, 0 the d line's; every
// strategy's contribution and the emission seen directly to color, splats to the film
func bdptSample<S: IScene>(scene: S, dom: Domain, seed: uint, last: uint, share: float, count: uint,
    inout lights: BdptVertex[BDPT_VERTICES], HELD start: BdptStart, hero: float,
    inout parts: uint, inout color: float3) {
    // The camera: dVCM = Mis(1 / PDF_camera), dVC = 0, its segment from the near plane in the camera's medium
    var ray: Ray = Ray(dom.x0, normalize(dom.x1 - dom.x0));
    let camera: CameraPdf = scene.cameraPdf(dom.x0, ray.unit_direction);
    if (!(camera.pdf_dir > 0.0f)) {
        return;
    }
    var hit: Hit = dom.hit;
    hit.distance = length(dom.x1 - dom.x0);
    var filling: uint2;
    var medium: Medium = scene.cameraMedium(ray.unit_direction, hit.distance, filling);
    if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
    var dvcm: float = 1.0f / camera.pdf_dir;
    let reach: uint = min(scene.lightBounces(), BDPT_VERTICES - 1u) + 1u;
    var dvc: float[BDPT_VERTICES];
    for (var i: uint = 0u; i < BDPT_VERTICES; i++) dvc[i] = 0.0f;
    var beta: float3 = float3(1.0f);
    var viewed: bool = true;
    // The vertex the ray left, for the light tree's density of the emission met, delta lobes none
    var prev: BdptNee = BdptNee(camera.origin, float3(0.0f), float3(0.0f), 0.0f, true);
    var prev_delta: bool = true;
    var parting: float3 = float3(0.0f);
    // The t of the last lamp gone past
    var lamps_t: uint = 0u;
    // Whether the ray was aimed at the sun, and refracted alone since
    var aimed: bool = false;
    // Whether the vertex left is hair, or one whose facets or groove the ray bounced on in, which no light subpath joins: no
    // strategy but the light sample there shares what the ray off it meets
    var apart: bool = false;
    var prev_lobe: uint = LOBE_NONE;
    var t: uint = 1u;
    // The bounces by kind up to z_t-1 and the passes up to here (counts), those but z_t-1's and the passes past it
    // (counts_left): z_t-1's label, the lobe it sampled, and the last edge's passes uncounted where it is the last
    // scattering vertex
    let limits: uint = bdptLimits(scene);
    var counts: uint = 0u;
    var counts_left: uint = 0u;
    // A vertex's connections, s = 1 and s >= 2, made from one place, at the loop's next turn (the module's compile
    // inlines them, as they trace, at every call)
    var pending: bool = false;
    var shift_pending: bool = false;
    var shift_first: float = 0.0f;
    var shift_scale: float = 0.0f;
    var finished: bool = false;
    var joining: BdptJoining;
    var manifold_state: uint = 0u;
    var trail: ManifoldTrail = {};
    var cop: CoplanarMedium = {};
    for (var b: uint = 0u; b <= BDPT_SURFACES; b++) {
        if (pending) {
            pending = false;
            // s = 1, then s = j + 2: the strategies of up to L + 2 light vertices
            for (var k: uint = 0u; k < select(1u, 2u, scene.shadowsApart()); k++) {
                __target_switch {
                case cuda: color += bdptLitCuda(joining, bdptParts(dvc, int(reach) - 1), hero, share, k == 1u, last);
                default: color += bdptLightSample(scene, joining.surface, joining.medium, joining.g, joining.nee,
                    joining.in_dir, joining.context, joining.address, joining.context.depth, joining.lobe, joining.beta,
                    joining.dvcm, bdptParts(dvc, int(reach) - 1), hero, joining.is_inside, joining.filling,
                    joining.extinction, share, k == 1u, joining.t + 2u <= last, joining.aim);
                }
            }
            let joined: uint = select(count, 0u, !joining.medium && bdptHairy(scene, joining.surface));
            for (var j: uint = 0u; j < joined && joining.t + j <= min(last - 2u, start.limit); j++) {
                __target_switch {
                case cuda: color += bdptJoinedCuda(joining, lights[j], j + 1u, start,
                    select(j + 2u <= reach, joining.dvcm, 0.0f), bdptParts(dvc, int(reach) - int(j) - 2), hero,
                    limits) / share;
                default: color += bdptJoin(scene, joining.surface, joining.medium, joining.g, joining.nee, joining.in_dir,
                    joining.context, lights[j], j + 1u, start, joining.t - 1u, joining.beta,
                    select(j + 2u <= reach, joining.dvcm, 0.0f), bdptParts(dvc, int(reach) - int(j) - 2), hero,
                    joining.counts, limits, joining.aim) / share;
                }
            }
            if (shift_pending) {
                shift_pending = false;
                bdptShift(dvc, reach, shift_first, shift_scale);
            }
        }
        if (finished || b == BDPT_SURFACES) {
            break;
        }
        // Emission met past z_t-1, the last scattering vertex: the volume bounces before it
        let lit: bool = withinLimits(counts_left, limits);
        let lobe: uint = arrivalLobe(b, prev_lobe);
        let depth: uint = bdptDepth(scene, t - 1u, counts);
        let in_dir: float3 = ray.unit_direction;
        let address: uint = noiseAddress(seed, b);
        // Free flight to the hit from the vertex left (the camera's b - 1 = UINT_MAX), media being closed by surfaces;
        // a varying medium's emission met, the camera's alone, up to t <= last - 1 as the path tracer's
        var weight: float3 = float3(1.0f);
        var glowed: float3 = float3(0.0f);
        var scatter_g: float = medium.g;
        var collision: float = POW32;
        if (scene.mediaUsed() && (hit.instance_index == UINT_MAX || hit.distance > COPLANAR_EPS)) cop.n = float3(0.0f);
        if (hit.instance_index != UINT_MAX) collision = bdptFlight(scene, ray, hit.distance, medium, filling,
            3.0f * draw(noiseAddress(seed, b - 1u), NOISE_FLIGHT).value,
            stream(seed, select(b - 1u + STREAM_MEDIUM, STREAM_CAMERA, b == 0u)),
            MediumRay(prev_lobe == LOBE_NONE, lobeRead(prev_lobe), select(select(b - 1u, 0u, b == 0u), depth, scene.passesSeen()), hit.distance,
            0.0f), weight, glowed, scatter_g);
        if (t + 1u <= last) color += beta * glowed;
        beta *= weight;
        if (collision < hit.distance) {
            if (scene.mediaUsed()) cop.n = float3(0.0f);
            // A medium vertex z_t: dVCM * Mis(d^2), its distance density outside the weights
            scene.scattered(medium.scatter, medium.extinction);
            if (t + 1u > last || !withinLimits(counts, limits)) {
                finished = true;
                continue;
            }
            viewed = false;
            manifold_state = 0u;
            let p: float3 = ray.origin + collision * in_dir;
            dvcm *= select(dot(p - prev.p, p - prev.p), 0.0f, apart);
            apart = false;
            let nee: BdptNee = BdptNee(p, float3(0.0f), float3(0.0f), 0.0f, true);
            var aim: float4 = float4(0.0f);
            if (scene.aimUsed()) {
                aim = bdptAim(scene, p, scatter_g);
                joining.surface.smooth_n = aim.xyz;
                joining.surface.geometry_offset = aim.w;
            }
            bdptQueue(joining, true, scatter_g, nee, in_dir, ShadowContext(medium.extinction, medium.extinction,
                uint4(filling, filling), in_dir, depth, lobe, false, collision, 0.0f, noHit(), false), address, lobe,
                beta, dvcm, false, filling, medium.extinction, counts, t);
            pending = true;
            var phase_pdf: float;
            // No roulette of an aimed ray while it refracts alone, as the walk's: its throughput is small by its density alone
            var out_dir: float3;
            shift_scale = 1.0f;
            if (scene.aimUsed()) {
                out_dir = samplePhaseAimed(scene, scatter_g, in_dir, aim, address, phase_pdf, aimed);
                shift_scale = phaseHG(scatter_g, dot(in_dir, out_dir)) / phase_pdf;
                beta *= shift_scale;
            } else out_dir = samplePhase(scatter_g, in_dir, address, phase_pdf);
            shift_pending = true; shift_first = dvcm / phase_pdf;
            dvcm = 1.0f / phase_pdf;
            var survival: float = survivalProbability(abs(beta), 1.0f);
            if (scene.aimUsed() && aimed && survival > 0.0f) survival = 1.0f;
            if (!(survival > 0.0f) || (survival < 1.0f && survival < draw(address, NOISE_RR).value)) {
                finished = true;
                continue;
            }
            beta /= survival;
            prev = nee;
            prev_delta = false;
            prev_lobe = LOBE_DIFFUSE;
            counts_left = counts;
            counts = counted(counts, BOUNCE_VOLUME);
            ray = Ray(p, out_dir);
            t++;
            hit = scene.traverseInstanceBVH(ray, true, POW32, false, noHit(), false, KIND_CAMERA, 0.0f);
            continue;
        }
        if (hit.instance_index == UINT_MAX) {
            // Escaped after z_t-1: s = 0 against the sky's sample from it and its light subpaths
            // A camera ray's, on a transparent film: its share told once a sample, by its part of three colours (hero 0)
            if (t <= last && lit && !(prev_lobe == LOBE_NONE && scene.clears(select(0.0f,
                clearShare(beta) / float(scene.samples()), hero == 0.0f)))
                && !bdptRefound(scene, hit, in_dir, manifold_state, trail, hero, hash(stream(seed, b + STREAM_MANIFOLD)))) {
                var w_camera: float = bdptMis(bdptSkyEmission(scene, prev.p, in_dir) * share * bdptParts(dvc, int(reach)));
                if (!prev_delta && environmentMapped(scene)) {
                    w_camera += bdptMis(environmentPdf(scene, in_dir) * dvcm);
                }
                color += beta * environment(scene, in_dir, depth - 1u, lobeRead(prev_lobe)
                    | select(0u, LOBE_ESCAPE, scene.flagsEscapes()))
                    * bdptStrategy(1.0f / (1.0f + w_camera), 1u);
            }
            finished = true;
            continue;
        }
        // The surface shaded as seen from the ray's origin, as the path tracer's: programs reading the incoming
        // direction (Backfacing, Fresnel) through it
        let from: float3 = ray.origin;
        ray.origin += hit.distance * in_dir;
        let gone: float = select(0.0f, distance(prev.p, ray.origin), scene.lampsUsed());
        if (scene.lampsUsed() && hit.is_point_light == 1u) {
            // A lamp met, emitting and passed through as the path tracer's
            let emission: float3 = scene.calculatePointLightContrib(hit.instance_index, in_dir, depth, lobe,
                hit.distance, ray.origin);
            let left: bool = lamps_t == t && lampLeft(scene, hit, ray.origin, in_dir, prev.p);
            lamps_t = t;
            if (!left && any(emission > float3(0.0f)) && !(t <= last && lit && bdptRefound(scene, hit, ray.origin, manifold_state,
                trail, hero, hash(stream(seed, b + STREAM_MANIFOLD))))) bdptHitEmit(scene, hit, ray.origin, in_dir, emission, beta,
                t, last, lit, dvcm, bdptParts(dvc, int(reach)), prev, prev_delta, share, hero, color);
            if (bdptPassed(prev_delta, counts, limits)) {
                finished = true;
                continue;
            }
            counts = counted(counts, BOUNCE_TRANSPARENT);
            hit = scene.traverseInstanceBVH(ray, true, POW32, false, hit, viewed, KIND_CAMERA, gone);
            continue;
        }
        joining.surface = scene.surfaceAtPath(hit, from, address, 0.0f, seenDepth(scene, b, 0u, counts), lobe, in_dir,
            select(float2(-1.0f), dom.raster, b == 0u));
        if (fullTarget() && surfaceCoverage(joining.surface) < 1.0f) {
            uncovered(joining.surface, draw(address, NOISE_COVERAGE).value);
        }
        let raw_gn: float3 = joining.surface.geometry_n;
        let cos_in: float = abs(dot(raw_gn, in_dir));
        if (!(cos_in > 0.0f)) {
            finished = true;
            continue;
        }
        if (scene.dispersionUsed() && !joining.surface.skip && surfaceDispersive(joining.surface)) parts = max(parts, 1u);
        let is_inside: bool = joining.surface.material.transmission > 0.0f && dot(in_dir, raw_gn) > 0.0f;
        // The way through coloured glass, as the path tracer's
        if (is_inside) beta *= beerLambert(hit.distance, joining.surface.material.absorption);
        // Emission met: s = 0
        let emission: float3 = emitted(scene, joining.surface.material.emissive, in_dir, joining.surface.smooth_n);
        if (any(emission > float3(0.0f)) && !(t <= last && lit && bdptRefound(scene, hit, ray.origin, manifold_state, trail,
            hero, hash(stream(seed, b + STREAM_MANIFOLD))))) bdptHitEmit(scene, hit, ray.origin, in_dir, emission, beta, t, last, lit,
            dvcm, bdptParts(dvc, int(reach)), prev, prev_delta, share, hero, color);
        if (joining.surface.skip) {
            // No surface to its shader: a transparent pass, as the path tracer's
            if (bdptPassed(prev_delta, counts, limits)) {
                finished = true;
                continue;
            }
            counts = counted(counts, BOUNCE_TRANSPARENT);
            hit = scene.traverseInstanceBVH(ray, true, POW32, true, hit, viewed, KIND_CAMERA, gone);
            continue;
        }
        if (bdptHairy(scene, joining.surface)) {
            // A hair's vertex as the path tracer's, no light subpath's strategy reaching it or the paths up to it
            finished = !withinLimits(counts, limits);
            if (finished) {
                continue;
            }
            viewed = false;
            manifold_state = 0u;
            dvcm = 0.0f;
            for (var i: uint = 0u; i < reach; i++) dvc[i] = 0.0f;
            let p: float3 = ray.origin;
            let nee: BdptNee = BdptNee(p, joining.surface.smooth_n, raw_gn, joining.surface.geometry_offset, true);
            if (t + 1u <= last) {
                bdptQueue(joining, false, 0.0f, nee, in_dir, shadowContext(scene, joining.surface, false,
                    medium.extinction, filling, in_dir, depth, lobe, hit.distance, 0.0f, hit, true), address, lobe,
                    beta, dvcm, false, filling, medium.extinction, counts, t);
                pending = true;
            }
            if (scene.mediaUsed()) cop.n = float3(0.0f);
            let sampled: SampleBSDF = scene.sampleHair(surfaceHair(joining.surface), joining.surface.material.albedo,
                joining.surface.material.specular_tint, in_dir, joining.surface.random_state);
            if (sampled.pdf > 0.0f) beta *= max(sampled.throughput, float3(0.0f));
            else beta = float3(0.0f);
            let survival: float = survivalProbability(abs(beta), 1.0f);
            if (t + 1u > last || !(survival > 0.0f) || (survival < 1.0f && survival < draw(address, NOISE_RR).value)) {
                finished = true;
                continue;
            }
            beta /= survival;
            // The light sampled at the hair alone against what its ray meets
            dvcm = 1.0f / sampled.pdf;
            apart = true;
            prev = nee;
            prev_delta = false;
            prev_lobe = sampled.lobe;
            counts_left = counts;
            counts = counted(counts, bounceKind(sampled.lobe, false));
            ray = Ray(p, sampled.unit_direction);
            t++;
            hit = scene.traverseInstanceBVH(ray, true, POW32, false, hit, false, KIND_CAMERA, 0.0f);
            continue;
        }
        let turned: bool = facingSign(joining.surface.material.transmission, raw_gn, in_dir) < 0.0f;
        facingRay(joining.surface, in_dir);
        let saved_sn: float3 = joining.surface.smooth_n;
        let saved_rn: float3 = surfaceRelief(joining.surface);
        let saved_gr: float = surfaceGroove(joining.surface);
        let saved_off: float = joining.surface.geometry_offset;
        if (bdptRelief()) reliefMet(joining.surface, in_dir, true);
        let mirrored: bool = manifoldGrooved(scene) && any(joining.surface.smooth_n != saved_sn);
        var eta: float2 = wavelengthEta(joining.surface.material, dot(joining.surface.smooth_n, - in_dir), hero);
        var material: Material = joining.surface.material;
        var total: float = 1.0f;
        var facets: Facets;
        if ((fullTarget() && surfaceClosureCount(joining.surface) >= 2u)) {
            let picked: ClosurePick = closuresPick(in_dir, joining.surface.smooth_n, surfaceClosureOffset(joining.surface),
                surfaceClosureRaw(joining.surface), hero, joining.surface.random_state);
            total = picked.total;
            material = picked.material;
            facets = picked.facets;
            eta = picked.eta;  // The picked closure's own IOR's
        } else {
            facets = pathFacets(in_dir, joining.surface.smooth_n, material, joining.surface.random_state, hero);
        }
        var sampled: SampleBSDF = SampleBSDF();
        let coated: bool = total > 0.0f && coatCovers(material, joining.surface.random_state);
        var coat_flags: uint = 0u;
        if (coated) {
            let none: Toward[2] = {};
            var drop: float3x3[2];
            sampled = coatOn(joining.surface, material, in_dir, hero, uint2(0u), none, drop, coat_flags);
            sampled.pdf = abs(sampled.pdf);
        } else if (total > 0.0f) sampled = sampleBSDF(in_dir, joining.surface.smooth_n, material, eta.x, eta.y, facets,
            joining.surface.random_state, float2(0.0f));
        let coplanar: bool = scene.mediaUsed() && isCoplanar(cop, hit.distance, raw_gn);
        if (!coated && total > 0.0f && sampled.lobe == LOBE_REFRACT && material.ior == 1.0f) {
            // A straight pass, no vertex, as the path tracer's
            if (bdptPassed(prev_delta, counts, limits)) {
                finished = true;
                continue;
            }
            beta *= sampled.throughput * total;
            counts = counted(counts, BOUNCE_TRANSPARENT);
            if (scene.mediaUsed() && surfaceEncloses(joining.surface)) coplanarRecord(cop, coplanar, medium, filling, raw_gn);
            bdptCross(scene, joining.surface, raw_gn, hit, in_dir, in_dir, medium, filling);
            hit = scene.traverseInstanceBVH(ray, true, POW32, true, hit, viewed, KIND_CAMERA, gone);
            continue;
        }
        if (!withinLimits(counts, limits)) {
            finished = true;
            continue;
        }
        viewed = false;
        // Vertex z_t: dVCM * Mis(d^2) / Mis(cos), dVC / Mis(cos), from the unlifted vertex left
        let p: float3 = ray.origin;
        dvcm *= select(dot(p - prev.p, p - prev.p) / cos_in, 0.0f, apart);
        apart = false;
        for (var i: uint = 0u; i < reach; i++) dvc[i] /= cos_in;
        let nee: BdptNee = BdptNee(p, bdptLift(joining.surface), joining.surface.geometry_n,
            joining.surface.geometry_offset, bdptSided(joining.surface));
        let surface_aim: float4 = bdptSurfaceAim(scene, joining.surface, nee);
        if (t + 1u <= last) {
            var context: ShadowContext = shadowContext(scene, joining.surface, turned,
                medium.extinction, filling, in_dir, depth, lobe, hit.distance, 0.0f, hit, false);
            if (coplanar) shadowCoplanar(context, in_dir, cop.before.extinction, cop.filling);
            else if (scene.mediaUsed() && !surfaceEncloses(joining.surface) && nee.sided) {
                var far_m: Medium = medium; var far_f: uint2 = filling;
                if (crossCoplanar(scene, p, raw_gn, in_dir, hit, far_m, far_f))
                    shadowCoplanar(context, -in_dir, far_m.extinction, far_f);
            }
            bdptQueue(joining, false, 0.0f, nee, in_dir, context, address, lobe,
                beta * bdptScattered(joining.surface, in_dir, joining.surface.random_state), dvcm, is_inside, filling,
                medium.extinction, counts, t, surface_aim);
            pending = true;
        }
        let at_caster: bool = scene.manifoldUsed() && scene.isManifoldCaster(hit) && manifoldEligible(joining.surface.material);
        let mixed: bool = fullTarget() && surfaceClosureCount(joining.surface) >= 2u;
        var solved: bool = scene.manifoldUsed() && !at_caster && total > 0.0f && t + 2u <= last && dvcm == 0.0f;
        for (var i: uint = 0u; i < reach && solved; i++) solved = dvc[i] == 0.0f;
        if (solved) {
            let n_dot_v: float = dot(liftNormal(scene, joining.surface), - in_dir);
            var around: bool = false;
            if (!mixed) solved = neeDecision(material, n_dot_v, eta.x, eta.y);
            else solved = closuresNEE(surfaceClosureOffset(joining.surface), surfaceClosureCount(joining.surface), hero, n_dot_v, around);
        }
        if (solved) {
            // Its casters by the indices of the sample's part, the d line's in three colours, which the parts of a wavelength
            // then set right as the rest: they follow whatever glass the camera's own ray meets
            if (scene.dispersionUsed()) parts = max(parts, 1u);
            var mv: ManifoldVertex = {};
            mv.x = p; mv.in_dir = in_dir; mv.is_surface = true; mv.is_inside = is_inside; mv.mixed = mixed;
            mv.wavelength = select(hero, 1.0f, hero == 0.0f);
            mv.surface = joining.surface; mv.material = material; mv.eta = eta; mv.facets = facets; mv.context = joining.context;
            mv.b = t + 1u; mv.last_b = last; mv.counts = counts; mv.limits = limits; mv.sharp = true;
            color += scene.manifoldCallable(mv, stream(seed, b + STREAM_MANIFOLD), joining.beta, float3(1.0f));
        }
        let faced_off: float = joining.surface.geometry_offset;
        // What a groove's other side stops bounces on, the camera subpath's alone too but for the vertex's light samples
        var bounced: float = 0.0f;
        var zero_dvc: bool = false;
        var unsolved: bool = false;  // Whether its ray leaves by a way no SMS solution takes
        var aimed_here: bool = false;
        var grooved: bool = false;
        if (t + 1u <= last && total > 0.0f && coated && (coat_flags & 8u) != 0u) {
            bounced = sampled.pdf;
            if (fullTarget() && surfaceClosureCount(joining.surface) >= 2u) bounced *= closureShare(surfaceClosureOffset(joining.surface),
                surfaceClosureCount(joining.surface), joining.surface.random_state, total);
            sampled.pdf = 0.0f;
            zero_dvc = true;
            unsolved = true;
            grooved = true;
        }
        if (t + 1u <= last && total > 0.0f && bdptRelief() && !coated && reliefStops(joining.surface, sampled.unit_direction)) {
            sampled.throughput *= total;
            total = 1.0f;
            var none: Toward = Toward(float3(0.0f), 0.0f, false, false, float3(0.0f));
            sampled = reliefOn(joining.surface, sampled, hero, none, 0u);
            bounced = - sampled.pdf;
            sampled.pdf = 0.0f;
            zero_dvc = true;
            unsolved = true;
            grooved = true;
        }
        if (t + 1u <= last && total > 0.0f && scene.aimUsed() && !coated && surface_aim.w > 0.0f
            && dot(surface_aim.xyz, joining.surface.smooth_n) * dot(joining.surface.smooth_n, - in_dir) > 0.0f) {
            let u: float = draw(address, NOISE_AIM).value / scene.aimShare();
            var toward: float3 = sampled.unit_direction;
            if (u < 1.0f) toward = sampleAim(surface_aim, drawPair(address, NOISE_PHASE_1));
            var throughputs: float3[6]; var pdfs: float[6];
            BSDF(in_dir, toward, joining.surface.smooth_n, material, eta.x, eta.y, false, facets,
                joining.surface.random_state, throughputs, pdfs);
            if (u < 1.0f) {
                sampled = sampleAimLobe(toward, diffuseLobe(material), toonLobe(material), throughputs, pdfs, joining.surface.random_state, u);
                if (bdptRelief() && reliefStops(joining.surface, toward)) sampled.throughput = float3(0.0f);
                aimed_here = any(sampled.throughput > float3(0.0f));
                bounced = 0.0f; zero_dvc = false; unsolved = false; grooved = false;
            }
            aimLobe(scene, surface_aim, throughputs, pdfs, grooved, sampled);
        }
        // Restore faced surface before reliefMet for joining (s >= 1) and bdptVertexDensities
        joining.surface.smooth_n = saved_sn;
        joining.surface.relief_n = saved_rn;
        joining.surface.groove = saved_gr;
        joining.surface.geometry_offset = saved_off;
        if (t + 1u > last || !(total > 0.0f)) {
            finished = true;
            continue;
        }
        // Continue: the path tracer's BSDF sample. What it turns back from the wrong side of the face no density nor
        // evaluation reaches: the camera subpath's alone, of no density and with no strategy up to here to share it
        if (wrongSide(is_inside, sampled.refracted, sampled.unit_direction, joining.surface.geometry_n)) {
            sampled.unit_direction -= 2.0f * dot(sampled.unit_direction, joining.surface.geometry_n) * joining.surface.geometry_n;
            sampled.pdf = 0.0f;
            bounced = 0.0f;
            zero_dvc = true;
            unsolved = true;
        }
        if (scene.dispersionUsed() && bdptPartsWide(parting, parts, hero, in_dir, sampled, is_inside, eta, material)) {
            finished = true;
            continue;
        }
        // Nor what rough glass's facets bounced on, but for the light samples, by its last bounce's density (bdptOnward)
        if (roughGlassUsed() && sampled.pdf < 0.0f) {
            bounced = - sampled.pdf;
            if (fullTarget() && surfaceClosureCount(joining.surface) >= 2u) bounced *= closureShare(surfaceClosureOffset(joining.surface),
                surfaceClosureCount(joining.surface), joining.surface.random_state, total);
            sampled.pdf = 0.0f;
            zero_dvc = true;
        }
        let out_dir: float3 = sampled.unit_direction;
        let cos_out: float = abs(dot(raw_gn, out_dir));
        // Its label, the kind of bounce of the lobe sampled, as the path tracer counts it
        let through: bool = isTranslucent(material) && (sampled.lobe == LOBE_DIFFUSE || sampled.lobe == LOBE_DIFFUSE_TRANSMISSION)
            && wrongSide(is_inside, false, out_dir, joining.surface.geometry_n);
        let kind: uint = bounceKind(sampled.lobe, through);
        if (sampled.pdf > 0.0f) {
            var forward_d: float3;
            var reverse_d: float3;
            bdptVertexDensities(scene, joining.surface, false, 0.0f, in_dir, out_dir, hero, forward_d, reverse_d, surface_aim);
            let forward: float = forward_d[kind / 6u];
            if (!(forward > 0.0f)) {
                finished = true;
                continue;
            }
            shift_pending = true; shift_first = cos_out / forward * dvcm;
            shift_scale = cos_out / forward * reverse_d[kind / 6u];
            dvcm = 1.0f / forward;
        } else {
            // Its pick's density taken as the same from either side, the delta's cancelling
            shift_pending = true; shift_first = 0.0f; shift_scale = select(cos_out, 0.0f, zero_dvc);
            dvcm = 0.0f;
        }
        if ((roughGlassUsed() || bdptRelief() || coatUsed()) && bounced > 0.0f) {
            dvcm = 1.0f / max(bounced, LEAST_NORMAL);
            apart = true;
        }
        beta *= max(sampled.throughput * total, float3(0.0f));
        var survival: float = survivalProbability(abs(beta), 1.0f);
        if (scene.aimUsed()) {
            aimed = aimed_here || (aimed && sampled.lobe == LOBE_REFRACT);
            if (aimed && survival > 0.0f) survival = 1.0f;
        }
        if (!(survival > 0.0f) || (survival < 1.0f && survival < draw(address, NOISE_RR).value)) {
            finished = true;
            continue;
        }
        beta /= survival;
        prev = nee;
        prev_delta = !(sampled.pdf > 0.0f) && !apart;
        if (scene.manifoldUsed()) {
            let spread_out: bool = sampled.lobe == LOBE_DIFFUSE || sampled.lobe == LOBE_DIFFUSE_TRANSMISSION || sampled.lobe == LOBE_SHEEN_VELVET || sampled.lobe == LOBE_TOON
                || sampled.lobe == LOBE_TOON_GLOSSY || sampled.lobe == LOBE_METAL;
            let roughness: float = select(material.roughness, material.coat_roughness, sampled.lobe == LOBE_COAT);
            let refracting: bool = material.transmission > 0.0f && material.ior != 1.0f;
            if (unsolved || bounced > 0.0f || (coatUsed() && coated && ((coat_flags & 1u) != 0u || mixed))) manifold_state = 0u;
            else if (at_caster) {
                if (manifold_state >= 1u && manifold_state <= MANIFOLD_CHAIN && material.roughness == 0.0f
                    && sampled.lobe == select(LOBE_REFLECT, LOBE_REFRACT, refracting)) {
                    trail.at[manifold_state - 1u] = ManifoldPoint(hit.uv, hit.instance_index, hit.triangle_index);
                    if (mirrored) trail.kind |= 1u << (manifold_state + 15u);
                    manifold_state++;
                } else manifold_state = 0u;
            } else {
                manifold_state = select(0u, 1u, solved && (spread_out || select(roughness >= MANIFOLD_ROUGH,
                    roughness > 0.0f && !(sampled.lobe == LOBE_REFRACT && eta.x == eta.y), mixed)));
                if (manifold_state == 1u) trail = {};
            }
        }
        prev_lobe = sampled.lobe;
        counts_left = counts;
        counts = counted(counts, kind);
        bdptCross(scene, joining.surface, raw_gn, hit, in_dir, out_dir, medium, filling);
        if (scene.mediaUsed()) coplanarResolve(scene, cop, coplanar, surfaceEncloses(joining.surface), p, raw_gn,
            in_dir, out_dir, hit, medium, filling);
        let inside_after: bool = is_inside != (sampled.refracted && !through);
        ray = Ray(p + faced_off * select(nee.smooth_n, - nee.smooth_n, inside_after != through),
            out_dir);
        if (scene.manifoldUsed() && manifold_state == 1u) trail.x = ray.origin;
        t++;
        hit = scene.traverseInstanceBVH(ray, true, POW32, true, noHit(), false, KIND_CAMERA, 0.0f);
    }
}

// Rank of i in a permutation of [0, n) hashed by seed (Kensler's permute: a bijection on the next power of two,
// walked until it lands below n)
func bdptRank(index: uint, n: uint, seed: uint) -> uint {
    var w: uint = n - 1u;
    w |= w >> 1u;
    w |= w >> 2u;
    w |= w >> 4u;
    w |= w >> 8u;
    w |= w >> 16u;
    var i: uint = index;
    for (;;) {
        i ^= seed;
        i *= 0xe170893du;
        i ^= seed >> 16u;
        i ^= (i & w) >> 4u;
        i ^= seed >> 8u;
        i *= 0x0929eb3fu;
        i ^= seed >> 23u;
        i ^= (i & w) >> 1u;
        i *= 1u | seed >> 27u;
        i *= 0x6935fa69u;
        i ^= (i & w) >> 11u;
        i *= 0x74dcb303u;
        i ^= (i & w) >> 2u;
        i *= 0x9e501cc3u;
        i ^= (i & w) >> 2u;
        i *= 0xc860a3dfu;
        i &= w;
        i ^= i >> 5u;
        if (i < n) {
            break;
        }
    }
    // The seed's remainder: their sum past 2^32 would turn over, two ranks meeting
    return (i + seed % n) % n;
}

// On CUDA, each phase of a sample runs in its own OptiX direct callable so their stacks don't sum in one frame
func bdptLightCuda(seed: uint, bundle: uint2, last: uint, scale: float, share: float, hero: float,
    spectral_weight: float3, parted: bool, inout parts: uint, inout lights: BdptVertex[BDPT_VERTICES],
    out start: BdptStart) -> uint {
    __target_switch {
    case cuda: __intrinsic_asm "fcptBdptLight($0, $1, $2, $3, $4, $5, $6, $7, $8, $9, $10)";
    }
}
func bdptSampleCuda(dom: Domain, seed: uint, last: uint, share: float, count: uint,
    inout lights: BdptVertex[BDPT_VERTICES], start: BdptStart, hero: float, inout parts: uint,
    inout color: float3) {
    __target_switch {
    case cuda: __intrinsic_asm "fcptBdptSample($0, $1, $2, $3, $4, $5, $6, $7, $8, $9)";
    }
}
func bdptLightCall<S: IScene>(scene: S, seed: uint, bundle: uint2, last: uint, scale: float, share: float, hero: float,
    spectral_weight: float3, parted: bool, inout parts: uint, inout lights: BdptVertex[BDPT_VERTICES],
    out start: BdptStart) -> uint {
    __target_switch {
    case cuda: return bdptLightCuda(seed, bundle, last, scale, share, hero, spectral_weight, parted, parts, lights, start);
    default: return bdptLightPath(scene, seed, bundle, last, scale, share, hero, spectral_weight, parted, parts, lights, start);
    }
}
func bdptSampleCall<S: IScene>(scene: S, dom: Domain, seed: uint, last: uint, share: float, count: uint,
    inout lights: BdptVertex[BDPT_VERTICES], start: BdptStart, hero: float, inout parts: uint,
    inout color: float3) {
    __target_switch {
    case cuda: bdptSampleCuda(dom, seed, last, share, count, lights, start, hero, parts, color);
    default: bdptSample(scene, dom, seed, last, share, count, lights, start, hero, parts, color);
    }
}

public func bdpt<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) {
        return;
    }
    let pixel: uint = global_invocation_id.x + scene.renderSize().x * global_invocation_id.y;
    let scale: float = 1.0f / float(scene.samples());
    // Light subpaths per sample (a pass over the image), all lights together, in bundles of 64: the camera paths of
    // the 8 x 8 tiles of pixels whose tile's rank in the pass's hashed permutation of the tiles is below the asked
    // count / 64, rounded up, pair with one each (0: every one), a bundle each tile; share, the chance of a pixel's, the
    // light-subpath strategies' count against the camera's
    let tiles_x: uint = (scene.renderSize().x + 7u) / 8u;
    let tiles: uint = tiles_x * ((scene.renderSize().y + 7u) / 8u);
    let asked: uint = scene.bdptLights().w >> 1u;
    let bundles: uint = select(tiles, min((asked + 63u) / 64u, tiles), asked > 0u);
    let share: float = float(bundles) / float(tiles);
    let tile: uint2 = global_invocation_id.xy / 8u;
    let cell: uint = (global_invocation_id.x & 7u) | (global_invocation_id.y & 7u) << 3u;
    let last: uint = min(scene.maxBounces() + 2u, BDPT_VERTICES + 1u);
    var seen: float3 = float3(0.0f);
    var color: float3 = float3(0.0f);
    for (var i: uint = 0u; i < scene.samples(); i++) {
        let k: uint = scene.frame() * scene.samples() + i;
        let seed: uint = noiseOrigin(uint2(p), k);
        var path: Domain = dom;
        let begun: bool = seedDomain(scene, p, seed, path);
        if (!begun) {
            seen += scene.missed(p, path, scale);
        }
        let paired: bool = bundles >= tiles || bdptRank(tile.x + tiles_x * tile.y, tiles, pcg(k ^ 0x9E3779B9u).state)
            < bundles;
        let bundle: uint2 = uint2(noiseOrigin(tile * 8u, k), cell);
        // The sample in its three colours, every index the d line's, then its parts at the path tracer's wavelength λ
        // (DISPERSION_EVERY): + n at λ's indices, - n at the d line's (λ + 1). n = 1 where a subpath of three colours
        // ended (parts 2), their paths lying apart, else at every nth sample that met glass that parts light (1), or at
        // the turns of a host's second sum, with n = 1, into that (partsApart)
        let apart: bool = scene.dispersionUsed() && scene.partsApart();
        let turn: uint = scene.partingTurn(k);
        if (apart && turn != UINT_MAX) scene.addParting(p, float4(0.0f, 0.0f, 0.0f, 1.0f));
        let due: bool = select((hash(pixel) + k) % DISPERSION_EVERY == 0u, turn != UINT_MAX, apart);
        var parts: uint = 0u;
        for (var part: uint = 0u; part == 0u || (part < 3u && (parts == 2u
            || (parts == 1u && due))); part++) {
            let parted: bool = apart && part > 0u && parts == 1u;
            var by: float = 1.0f;
            var hero: float = 0.0f;
            var spectral_weight: float3 = float3(1.0f);
            if (part > 0u) {
                let drawn: float2 = sampleWavelength((float(wavelengthStratum(pixel, select(k, turn, parted)))
                    + pcg(stream(seed, STREAM_WAVELENGTH)).value) / 128.0f);
                by = select(float(DISPERSION_EVERY), 1.0f, parts == 2u || apart) * select(-1.0f, 1.0f, part == 1u);
                hero = drawn.x + float(part - 1u);
                spectral_weight = wavelengthWeights(drawn.x) / drawn.y;
            }
            // The light subpath, from this one place, whose code and stack every call would add again: also of a camera
            // sample that meets nothing
            var lights: BdptVertex[BDPT_VERTICES];
            var start: BdptStart;
            var count: uint = 0u;
            if (FK_BDPT_STRATEGY != 1 && paired) count = bdptLightCall(scene, seed, bundle, last,
                by * select(scale, 1.0f, parted), share, hero, spectral_weight, parted, parts, lights, start);
            if (begun) {
                var met: float3 = float3(0.0f);
                bdptSampleCall(scene, path, seed, last, share, count, lights, start, hero, parts, met);
                let light: float3 = by * finite(pathColor(met, spectral_weight, hero));
                if (parted) scene.addParting(p, float4(light, 0.0f));
                else color += light;
            }
        }
    }
    scene.addColor(p, float4(seen + color * scale, 1.0f));
}
// The rank of pixel p's tile among those whose camera paths pair with a light subpath at sample k: theirs are the bundles'
// (bdpt), so that by it a renderer keeps what light subpaths need for their pixels alone
[CudaDeviceExport] public func bdpt_rank_hook(p: uint2, k: uint) -> uint {
    HookScene scene;
    let tiles_x: uint = (scene.renderSize().x + 7u) / 8u;
    return bdptRank(p.x / 8u + tiles_x * (p.y / 8u), tiles_x * ((scene.renderSize().y + 7u) / 8u),
        pcg(k ^ 0x9E3779B9u).state);
}
[CudaDeviceExport] public func bdpt_light_hook(seed: uint, bundle: uint2, last: uint, scale: float, share: float,
    hero: float, spectral_weight: float3, parted: bool, inout parts: uint, inout lights: BdptVertex[BDPT_VERTICES],
    out start: BdptStart) -> uint {
    HookScene scene;
    return bdptLightPath(scene, seed, bundle, last, scale, share, hero, spectral_weight, parted, parts, lights, start);
}
[CudaDeviceExport] public func bdpt_lit_hook(HELD joining: BdptJoining, dvc: float, hero: float, share: float, passing: bool,
    last: uint) -> float3 {
    HookScene scene;
    return bdptLit(scene, joining, dvc, hero, share, passing, last);
}
[CudaDeviceExport] public func bdpt_joined_hook(HELD joining: BdptJoining, HELD y: BdptVertex, y_index: uint,
    HELD start: BdptStart, dvcm: float, dvc: float, hero: float, limits: uint) -> float3 {
    HookScene scene;
    return bdptJoined(scene, joining, y, y_index, start, dvcm, dvc, hero, limits);
}
[CudaDeviceExport] public func bdpt_sample_hook(dom: Domain, seed: uint, last: uint, share: float, count: uint,
    inout lights: BdptVertex[BDPT_VERTICES], start: BdptStart, hero: float, inout parts: uint,
    inout color: float3) {
    HookScene scene;
    bdptSample(scene, dom, seed, last, share, count, lights, start, hero, parts, color);
}
[CudaDeviceExport] public func bdpt_hook(global_invocation_id: uint3) { HookScene scene; bdpt(scene, global_invocation_id); }
#endif
