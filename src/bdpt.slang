implementing pathtracer;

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
[ForceInline] func bdptMis(x: float) -> float {
    return x * x;
}
// The partial weights dVCM and dVC, sums of squares, are kept by their roots: rough glass of an IOR near 1 has
// densities of a million, whose squares over a path leave a float's range, and infinity times a density of 0 is no
// number. The root of a sum of squares, a, b >= 0, by the larger, so that no square leaves it either
[ForceInline] func bdptRoot(a: float, b: float) -> float {
    let most: float = max(a, b);
    let ratio: float = min(a, b) / max(most, LEAST_NORMAL);
    return most * sqrt(1.0f + ratio * ratio);
}
// The tests' switches: FK_BDPT_STRATEGY one kind of strategy alone, unweighted, the light subpath untraced for s = 0
// (1 s = 0, 2 s = 1, 3 t = 1, 4 s, t >= 2); FK_BDPT_LENGTH the camera subpath's emission met at t = FK_BDPT_LENGTH alone
#ifndef FK_BDPT_STRATEGY
#define FK_BDPT_STRATEGY 0
#endif
#ifndef FK_BDPT_LENGTH
#define FK_BDPT_LENGTH 0
#endif
[ForceInline] func bdptStrategy(w: float, kind: uint) -> float {
    if (FK_BDPT_STRATEGY == 0) return w;
    return select(0.0f, 1.0f, kind == uint(FK_BDPT_STRATEGY));
}

// The path tracer's limits of bounces by kind, the transparent's T - 1 (T = 0 as 1): it scatters at a vertex as the
// kinds of the lobes sampled at the vertices before it allow, the last scattering vertex, next to the light, by every
// lobe. A path's kinds labelling its vertices but the last scattering one, and its transparent passes on every edge but
// the last, the light's, are within the limits for every strategy sampling it or for none
func bdptLimits<S: IScene>(scene: S) -> uint {
    let limits: uint = scene.bounceLimits();
    return limits - select(0u, 1u << BOUNCE_TRANSPARENT, extractBits(limits, BOUNCE_TRANSPARENT, 5u) > 0u);
}

// A light subpath's vertex y_index: its hit and point, the unit direction toward y_index-1, the throughput reaching it,
// its partial weights (y_1's without the light tree's density of y_0) and the noise address it is shaded by; in a
// medium its phase function's g, no hit
struct BdptVertex {
    Hit hit;
    float3 p;
    float3 l;
    float3 beta;
    float dvcm;
    float dvc;
    uint state;
    uint index;
    bool medium;
    float g;
    float size;  // Its triangle's largest corner coordinate, 0 in a medium
    // The bounces by kind of y_2 .. y_index-1 and the transparent passes on the edges from y_1 on
    uint counts;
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
struct BdptStart {
    float3 p;
    uint slot;
    float cos;
    // 0 an emitter, 1 the sky, 2 the sun, the two at infinity toward omega, 3 a soft lamp, a beam toward -omega
    uint kind;
    float3 omega;
    float4 lamp;  // A soft lamp's centre and radius
    float size;  // What its ray's start errs by (offFace), 0 of a soft lamp or at infinity, starting past a margin
    // For a world reading Light Path: the lobe y_1 scatters by toward y_2, and the one light crossing its face takes
    uint first;
    uint crossing;
}

// The world as the ray leaving a vertex at depth by a bounce of row kind sees it toward dir, crossing the lobe across its
// face
func bdptWorld<S: IScene>(scene: S, dir: float3, depth: uint, kind: uint, crossing: uint) -> float3 {
    return scene.env_map_sample(dir, depth, select(select(LOBE_DIFFUSE, LOBE_REFLECT, kind == 1u), crossing, kind == 2u));
}

// The lobe light crossing a surface's face takes
func bdptCrossing(surface: Surface) -> uint {
    return select(LOBE_REFRACT, LOBE_DIFFUSE, isTranslucent(surface.material) && !(surface.material.transmission > 0.0f));
}

// What the sky a light subpath started from adds to its throughput, 1 where it holds its radiance: a world reading Light
// Path as y_1 sees it at depth, joined by a bounce of row kind or, past y_1, by the lobe sampled there
func bdptSky<S: IScene>(scene: S, start: BdptStart, y: BdptVertex, kind: uint, depth: uint) -> float3 {
    if (!scene.worldReadsPath() || start.kind != 1u) {
        return float3(1.0f);
    }
    if (y.index >= 2u) {
        return scene.env_map_sample(start.omega, depth, start.first);
    }
    return bdptWorld(scene, start.omega, depth, kind, start.crossing);
}

// A light vertex's surface seen from origin, its neighbour toward the camera, along in_dir, which their points don't
// tell where both round to one, its colours RGB
func bdptShade<S: IScene>(scene: S, vertex: BdptVertex, origin: float3, in_dir: float3) -> Surface {
    return scene.surfaceAtPath(vertex.hit, origin, vertex.state, 0.0f, 1u, LOBE_NONE | LOBE_LIGHT, in_dir,
        float2(-1.0f));
}

// The surface faced as the ray arriving along in_dir faces it, and its eta
func bdptFaced(surface: Surface, in_dir: float3, wavelength: float, out eta: float2) -> Surface {
    var faced: Surface = surface;
    facingRay(faced, in_dir);
    eta = wavelengthEta(faced.material, dot(faced.smooth_n, - in_dir), wavelength);
    return faced;
}

// Light sampled all around the surface
func bdptSided(surface: Surface) -> bool {
    return isTranslucent(surface.material) || surface.material.transmission > 0.0f;
}

// The kind of bounce a BSDF slot's lobe makes toward a direction across the face or not, the path tracer's bounceKind:
// 0 diffuse (the diffuse reflected, sheen, toon), 1 glossy (reflection, coat), 2 transmission (refraction, the diffuse
// through); 6 times it the kind's count's bits
func bdptSlotKind(i: uint, refracted: bool) -> uint {
    return select(select(0u, 1u, i == 2u || i == 5u), 2u, i == 1u || (i == 0u && refracted));
}

// f(v, l) * |ns.l| toward out_dir of v = -in_dir at the wavelength's indices by the kind of bounce (rows), the facets drawn
// from v by the surface's random_state: the path tracer's light sample of unit radiance lobe by lobe, unweighted
func bdptTerms(surface: Surface, in_dir: float3, out_dir: float3, wavelength: float) -> float3x3 {
    var eta: float2;
    let faced: Surface = bdptFaced(surface, in_dir, wavelength, eta);
    let refracted: bool = dot(faced.geometry_n, - in_dir) * dot(faced.geometry_n, out_dir) <= 0.0f;
    var terms: float3[6];
    var pdfs: float[6];
    if ((fullTarget() && surfaceClosureCount(faced) >= 2u)) {
        var density: float;
        closuresLobes(in_dir, out_dir, faced.smooth_n, surfaceClosureOffset(faced), surfaceClosureCount(faced),
            wavelength, refracted, faced.random_state, terms, pdfs, density);
    } else {
        let material: Material = faced.material;
        BSDF(in_dir, out_dir, faced.smooth_n, material, eta.x, eta.y, refracted,
            drawFacets(in_dir, faced.smooth_n, material, faced.random_state), terms, pdfs);
        for (var i: uint = 0u; i < 6u; i++) terms[i] *= pdfs[i];
        metalGlossy(material, terms, pdfs);
    }
    var f: float3x3 = float3x3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) f[bdptSlotKind(i, refracted)] += terms[i];
    }
    return f;
}

// A material's MIS densities toward out_dir by the kind of bounce: its lobes' with the pair's own half vector as the
// facets, the coat's the reflective one, 0 for delta lobes
// One function in SPIR-V, as passWalk: copied into 92 calls it made most of the program
#ifdef FK_NOISE_LINKED
[ForceInline] func bdptLobesDensity(in_dir: float3, out_dir: float3, n: float3, material: Material, eta: float2,
    refracted: bool) -> float3 {
    lend(material); // As bsdf.slang's
    return bdptLobesDensityLent(in_dir, out_dir, n, eta, refracted);
}
[noinline] func bdptLobesDensityLent(in_dir: float3, out_dir: float3, n: float3, eta: float2, refracted: bool) -> float3 {
    let material: Material = lent();
#else
func bdptLobesDensity(in_dir: float3, out_dir: float3, n: float3, material: Material, eta: float2, refracted: bool)
    -> float3 {
#endif
    let n_i: float3 = n * sign(dot(n, - in_dir));
    let h: float3 = select(reflectedHalf(in_dir, out_dir), refractedHalf(in_dir, out_dir, n, eta.x, eta.y), refracted);
    let coat_h: float3 = select(float3(0.0f), select(h, n_i, refracted), material.coat > 0.0f);
    var throughputs: float3[6];
    var pdfs: float[6];
    BSDF(in_dir, out_dir, n, material, eta.x, eta.y, refracted, Facets(h, coat_h), throughputs, pdfs);
    metalGlossy(material, throughputs, pdfs);
    var density: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) density[bdptSlotKind(i, refracted)] += pdfs[i];
    }
    return density;
}

// The MIS densities of sampling out_dir from v = -in_dir by the kind of bounce, closures by their weights' shares, at
// hero's indices
func bdptDensity(surface: Surface, in_dir: float3, out_dir: float3, wavelength: float) -> float3 {
    var eta: float2;
    let faced: Surface = bdptFaced(surface, in_dir, wavelength, eta);
    let refracted: bool = dot(faced.geometry_n, - in_dir) * dot(faced.geometry_n, out_dir) <= 0.0f;
    let count: uint = surfaceClosureCount(faced);
    if (!(fullTarget() && count >= 2u)) {
        return bdptLobesDensity(in_dir, out_dir, faced.smooth_n, faced.material, eta,
            refracted);
    }
    let offset: uint = surfaceClosureOffset(faced);
    var total: float = 0.0f;
    var density: float3 = float3(0.0f);
    for (var k: uint = 0u; k < count; k++) {
        let weight: float = closureWeight(offset, k);
        total += weight;
        let closure: Material = closureMaterial(offset, k);
        // Each closure refracts by its own IOR
        let closure_eta: float2 = wavelengthEta(closure, dot(faced.smooth_n, - in_dir), wavelength);
        density += weight * bdptLobesDensity(in_dir, out_dir, faced.smooth_n, closure,
            closure_eta, refracted);
    }
    return select(float3(0.0f), density / total, total > 0.0f);
}
#endif
