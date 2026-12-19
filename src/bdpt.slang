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
    // 0 an emitter, omega its normal at y_0, 1 the sky, 2 the sun, the two at infinity toward omega, 3 a soft lamp, a
    // beam toward -omega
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
    let n_i: float3 = select(n, - n, dot(n, in_dir) > 0.0f);
    let h: float3 = select(reflectedHalf(in_dir, out_dir), refractedHalf(- in_dir, out_dir, n_i, eta.x, eta.y),
        refracted);
    let coat_h: float3 = select(float3(0.0f), select(h, n_i, refracted),
        dot(coatFrame(material, n_i).normal, in_dir) < 0.0f);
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

// Counts of bounces by kind summed field by field, each at most 31 as counted keeps it
func bdptAdd(a: uint, b: uint) -> uint {
    var sum: uint = 0u;
    for (var bits: uint = 0u; bits <= BOUNCE_TRANSPARENT; bits += 6u) {
        sum |= min(extractBits(a, bits, 5u) + extractBits(b, bits, 5u), 31u) << bits;
    }
    return sum;
}

// The surfaces a connection edge crosses short of its end, each a transparent pass of the path tracer's sampled edges:
// lamps and straight passes; own, the surface the edge leaves (none from the camera), never met again, as its shadow
// query has it
func bdptPasses<S: IScene>(scene: S, origin: float3, target: float3, own: Hit) -> uint {
    let toward: float3 = target - origin;
    let reach: float = length(toward);
    var ray: Ray = Ray(origin, normalize(toward));
    var along: float = 0.0f;
    var left: Hit = own;
    var passes: uint = 0u;
    for (; passes < 32u; passes++) {
        let hit: Hit = scene.traverseInstanceBVH(ray, true, reach - along, left.is_point_light == 0u, left, false,
            along);
        if (hit.instance_index == UINT_MAX || !(hit.distance < reach - along)) {
            break;
        }
        along += hit.distance;
        ray.origin += hit.distance * ray.unit_direction;
        left = hit;
    }
    return passes;
}

// The light tree's solid-angle density at the light point of slot j as sampled from the surface at p, its smooth
// normal faced toward the point, lifted toward it as sampleLightTree lifts it: strategy s = 1's, whichever subpath
// holds the vertex
func bdptNeePdf<S: IScene>(scene: S, nee: BdptNee, j: uint, light_point: float3) -> float {
    let n: float3 = nee.smooth_n * sign(dot(nee.geometry_n, light_point - nee.p));
    let start: float3 = nee.p + nee.offset * n;
    // 0 on the light itself, its limit nearing it, where a path meets the light no distance from its start, up to a few
    // roundings of the point: not 0 / 0, nor without bound where those leave the two aside in the light's plane
    let toward: float3 = light_point - start;
    if (dot(toward, toward) <= 1e-13f * dot(light_point, light_point)) {
        return 0.0f;
    }
    return lightPdf<S, false>(scene, nee.p, select(n, float3(0.0f), nee.sided), start, j, light_point);
}

// A surface vertex's light sampling as the ray arriving along in_dir faces it
func bdptSurfaceNee(surface: Surface, p: float3, in_dir: float3) -> BdptNee {
    var faced: Surface = surface;
    facingRay(faced, in_dir);
    return BdptNee(p, faced.smooth_n, faced.geometry_n, faced.geometry_offset, bdptSided(surface));
}

// The share of light subpaths starting from slot j of the light tree, its leaf out, 0 where none: of the starts past
// the sky's and the sun's, the host's by power
func bdptTreeShare<S: IScene>(scene: S, j: uint, out leaf: uint4) -> float {
    leaf = uint4(0u);
    if (j == UINT_MAX) {
        return 0.0f;
    }
    let share: float = scene.bdptShare(j);
    if (!(share > 0.0f)) {
        return 0.0f;
    }
    let trail_texel: uint4 = scene.lightTrail(j);
    var trail: uint2 = trail_texel.xy;
    var n: uint = 0u;
    leaf = scene.lightNode(0u);
    while (leaf.x == 0u) {
        n = select(n + 1u, scene.lightSecond(n), (trail.x & 1u) == 1u);
        trail = uint2((trail.x >> 1u) | (trail.y << 31u), trail.y >> 1u);
        leaf = scene.lightNode(n);
    }
    if (!scene.slotLeaf(n, j, trail_texel)) {
        return 0.0f;
    }
    let lights: uint4 = scene.bdptLights();
    return (1.0f - asfloat(lights.y) - asfloat(lights.z)) * share;
}

// The sun's density of a light subpath's direction omega toward it: uniform in the cone it subtends from the scene's
// centre, 0 outside it, by the sine of the angle between them, as a small sun's cosines all round to 1
func bdptSunDensity<S: IScene>(scene: S, sun: uint, omega: float3) -> float {
    let light: Light = scene.light(sun);
    let centre: float3 = scene.sceneSphere().xyz;
    let to_sun: float3 = light.position - centre;
    let across: float3 = cross(omega, normalize(to_sun));
    return select(0.0f, sphereDensity(light.position, light.variance, centre), dot(omega, to_sun) > 0.0f
        && dot(across, across) <= light.variance * light.variance / dot(to_sun, to_sun));
}

// Density of a light subpath from the sky toward omega: P_sky * PDF_environment(omega) / (PI R^2), its origin on the
// disk of the scene's bounding sphere across omega
func bdptSkyEmission<S: IScene>(scene: S, omega: float3) -> float {
    let share: float = asfloat(scene.bdptLights().y);
    if (!(share > 0.0f)) {
        return 0.0f;
    }
    let radius: float = scene.sceneSphere().w;
    return share * environmentPdf(scene, omega) / (PI * radius * radius);
}

// An emitter's shape: a lamp's (c, c + a, c + b), a triangle's corners
func bdptShape<S: IScene>(scene: S, leaf: uint4, lamp: bool) -> float3x3 {
    if (lamp) {
        return scene.worldTriangle(leaf.y, UINT_MAX);
    }
    return scene.worldTriangle(leaf.y, scene.triangleOffset(leaf.y) + leaf.z);
}

// Density of a light subpath starting at the light point of the emitter hit leaving along out_dir: PDF_area *
// PDF_direction, cosine-distributed about the emitting side's normal, either side of a two-sided triangle by half, a
// soft lamp's its beam's through the light point; cos_light out, the emitting normal's, 1 at infinity and for a soft
// lamp's beam; 0 for the emitters starting none
func bdptEmission<S: IScene>(scene: S, hit: Hit, light_point: float3, out_dir: float3, out cos_light: float) -> float {
    cos_light = 0.0f;
    let sun: uint = scene.bdptLights().x;
    if (scene.lampsUsed() && hit.is_point_light == 1u && hit.instance_index == sun) {
        // The sun at infinity: P_sun * PDF_cone(omega) / (PI R^2), the disk across omega
        let radius: float = scene.sceneSphere().w;
        cos_light = 1.0f;
        return asfloat(scene.bdptLights().z) * bdptSunDensity(scene, sun, - out_dir) / (PI * radius * radius);
    }
    var leaf: uint4;
    let probability: float = bdptTreeShare(scene, scene.lightSlot(hit), leaf);
    if (!(probability > 0.0f)) {
        return 0.0f;
    }
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    if (lamp && shape == 0u) {
        let light: Light = scene.light(leaf.y);
        if (!(light.variance > 0.0f && light.variance < BDPT_SUN)) {
            return 0.0f;
        }
        cos_light = dot(normalize(light_point - light.position), out_dir);
        return select(0.0f, probability / (4.0f * PI * light.variance * light.variance) * cos_light * INV_PI,
            cos_light > 0.0f);
    }
    if (lamp && shape == 3u) {
        // The beam's: the ray's point across out_dir at the centre within the radius
        let light: Light = scene.light(leaf.y);
        let across: float3 = light_point + dot(light.position - light_point, out_dir) * out_dir - light.position;
        cos_light = 1.0f;
        return select(0.0f, probability / (PI * light.variance * light.variance) * 0.25f * INV_PI,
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
    return select(0.0f, probability / (length(face) * areaOver(shape) * 0.5f) * cos_light * INV_PI * side,
        cos_light > 0.0f);
}

// Where the ray from p toward a soft lamp's beam start (omega) meets the disk facing p about the lamp's centre, the
// light tree's sample of it from p
func bdptSoftPoint(start: BdptStart, p: float3) -> float3 {
    let to_centre: float3 = start.lamp.xyz - p;
    return p + dot(to_centre, to_centre) / dot(start.omega, to_centre) * start.omega;
}

// Whether a soft lamp's beam start sends light to p: the ray from p back toward omega within the lamp's disk facing p
func bdptSoftSends(start: BdptStart, p: float3) -> bool {
    let to_centre: float3 = start.lamp.xyz - p;
    let across: float3 = bdptSoftPoint(start, p) - start.lamp.xyz;
    return dot(start.omega, to_centre) > 0.0f && dot(across, across) <= start.lamp.w * start.lamp.w;
}

// A light vertex's dVCM: y_1's times the light tree's area density of y_0 as sampled from y_1, shaded as connected
// y_0 at infinity: the solid-angle density of the sky's or the sun's light sample toward omega
func bdptFirst<S: IScene>(scene: S, vertex: BdptVertex, nee: BdptNee, start: BdptStart) -> float {
    // 0 too where y_1 scattered so near y_0 that both round to one point, 0 / 0 below: its d^2 over the density's
    if (vertex.index != 1u || vertex.dvcm == 0.0f) {
        return vertex.dvcm;
    }
    if (start.kind == 1u) {
        return vertex.dvcm * environmentPdf(scene, start.omega);
    }
    if (start.kind == 2u) {
        return vertex.dvcm * bdptNeePdf(scene, nee, start.slot, vertex.p + start.omega);
    }
    if (start.kind == 3u) {
        // A soft lamp's beam: the light tree's solid-angle density toward omega, at the point it meets y_1's disk
        return vertex.dvcm * bdptNeePdf(scene, nee, start.slot, bdptSoftPoint(start, vertex.p));
    }
    // The density of a direction, not of y_0: the camera's side samples from the start lifted off y_1 and meets the
    // light where the same direction leads. y_0 itself lies aside from there, in the light's plane at a lift's distance
    let start_p: float3 = nee.p + nee.offset * nee.smooth_n * sign(dot(nee.geometry_n, vertex.l));
    let along: float = dot(start.omega, start_p - start.p) / start.cos;
    if (!(along > 0.0f)) {
        return 0.0f;
    }
    let to_start: float3 = start.p - vertex.p;
    return vertex.dvcm * bdptNeePdf(scene, nee, start.slot, start_p + along * vertex.l) * start.cos
        / dot(to_start, to_start);
}

// A light vertex seen from origin, its neighbour toward the camera along in_dir, by the kind of bounce (rows, one of a
// phase function in a medium): f(v, l) |ns.l| / |ng.l| toward the light at hero's indices, the MIS densities of
// in_dir's continuation from the light (forward) and of the light's from in_dir (reverse); its light sampling
func bdptLightTerms<S: IScene>(scene: S, vertex: BdptVertex, origin: float3, in_dir: float3, hero: float,
    out forward: float3, out reverse: float3, out nee: BdptNee) -> float3x3 {
    if (vertex.medium) {
        let phase: float = phaseHG(vertex.g, dot(in_dir, vertex.l));
        forward = float3(phase, 0.0f, 0.0f);
        reverse = forward;
        nee = BdptNee(vertex.p, float3(0.0f), float3(0.0f), 0.0f, true);
        return float3x3(float3(phase), float3(0.0f), float3(0.0f));
    }
    let surface: Surface = bdptShade(scene, vertex, origin, in_dir);
    forward = bdptDensity(surface, - vertex.l, - in_dir, hero);
    reverse = bdptDensity(surface, in_dir, vertex.l, hero);
    nee = bdptSurfaceNee(surface, vertex.p, in_dir);
    return bdptTerms(surface, in_dir, vertex.l, hero) / abs(dot(surface.geometry_n, vertex.l));
}

// A vertex's count bits of the kind of bounce of row k: in a medium the volume's
[ForceInline] func bdptKindBits(k: uint, medium: bool) -> uint {
    return select(6u * k, BOUNCE_VOLUME, medium);
}

#endif
