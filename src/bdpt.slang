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

// Power heuristic
[ForceInline] func bdptMis(x: float) -> float {
    return x * x;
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

// A light subpath's vertex y_index: its hit and point, the unit direction toward y_index-1, the throughput reaching it,
// its partial weights (y_1's without the light tree's density of y_0) and the noise address it is shaded by
struct BdptVertex {
    Hit hit;
    float3 p;
    float3 l;
    float3 beta;
    float dvcm;
    float dvc;
    uint state;
    uint index;
}

// The light subpath's start y_0: its point, slot and cosine toward y_1, or the light at infinity it comes from
struct BdptStart {
    float3 p;
    uint slot;
    float cos;
    // 0 an emitter, 1 the sky, 2 the sun, the last two at infinity toward omega
    uint kind;
    float3 omega;
}

// A light vertex's surface seen from origin, its neighbour toward the camera
func bdptShade<S: IScene>(scene: S, vertex: BdptVertex, origin: float3, wavelength: float) -> Surface {
    var surface: Surface = scene.surfaceAt(vertex.hit, origin, vertex.state);
    surface.material = pathMaterial(surface.material, wavelength);
    return surface;
}

// The surface faced as the ray arriving along in_dir faces it, and its eta
func bdptFaced(surface: Surface, in_dir: float3, wavelength: float, out eta: float2) -> Surface {
    var faced: Surface = surface;
    facingRay(faced, in_dir);
    eta = wavelengthEta(faced.material, dot(faced.smooth_n, - in_dir), wavelength);
    return faced;
}

// Light sampled all around the surface
func bdptSided<S: IScene>(scene: S, surface: Surface, hit: Hit) -> bool {
    return isTranslucent(surface.material) || (surface.material.transmission > 0.0f && scene.layers(hit) == 1u);
}

// f(v, l) * |ns.l| toward out_dir of v = -in_dir, the facets drawn from v by the surface's random_state: the path
// tracer's light sample of unit radiance, unweighted
func bdptTerms(surface: Surface, in_dir: float3, out_dir: float3, wavelength: float) -> float3 {
    var eta: float2;
    let faced: Surface = bdptFaced(surface, in_dir, wavelength, eta);
    let unit: TreeSample = TreeSample(out_dir, float3(1.0f), 0.0f, faced.random_state);
    if (closuresActive(surfaceClosureCount(faced) >= 2u)) {
        return closuresLight(in_dir, unit, faced, wavelength, eta, false);
    }
    return lightBSDF(in_dir, unit, faced.smooth_n, faced.geometry_n, faced.material, eta.x, eta.y, false,
        drawFacets(in_dir, faced.smooth_n, faced.material, faced.random_state));
}

// A material's MIS density toward out_dir: its lobes' with the pair's own half vector as the facets, the coat's the
// reflective one, 0 for delta lobes
func bdptLobesDensity(in_dir: float3, out_dir: float3, n: float3, material: Material, eta: float2, refracted: bool)
    -> float {
    let n_i: float3 = n * sign(dot(n, - in_dir));
    let h: float3 = select(reflectedHalf(in_dir, out_dir), refractedHalf(in_dir, out_dir, n, eta.x, eta.y), refracted);
    let coat_h: float3 = select(float3(0.0f), select(h, n_i, refracted), material.coat > 0.0f);
    var throughputs: float3[6];
    var pdfs: float[6];
    BSDF(in_dir, out_dir, n, material, eta.x, eta.y, refracted, Facets(h, coat_h), throughputs, pdfs);
    var density: float = 0.0f;
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) density += pdfs[i];
    }
    return density;
}

// The MIS density of sampling out_dir from v = -in_dir, closures by their weights' shares
func bdptDensity(surface: Surface, in_dir: float3, out_dir: float3, wavelength: float) -> float {
    var eta: float2;
    let faced: Surface = bdptFaced(surface, in_dir, wavelength, eta);
    let refracted: bool = dot(faced.geometry_n, - in_dir) * dot(faced.geometry_n, out_dir) <= 0.0f;
    let count: uint = surfaceClosureCount(faced);
    if (!closuresActive(count >= 2u)) {
        return bdptLobesDensity(in_dir, out_dir, faced.smooth_n, faced.material, eta, refracted);
    }
    let offset: uint = surfaceClosureOffset(faced);
    var total: float = 0.0f;
    var density: float = 0.0f;
    for (var k: uint = 0u; k < count; k++) {
        let weight: float = closureWeight(offset, k);
        total += weight;
        density += weight * bdptLobesDensity(in_dir, out_dir, faced.smooth_n,
            pathMaterial(closureMaterial(offset, k), wavelength), eta, refracted);
    }
    return select(0.0f, density / total, total > 0.0f);
}

// The light tree's solid-angle density at the light point of slot j as sampled from the surface at p, its smooth
// normal faced toward the point, lifted toward it as sampleLightTree lifts it: strategy s = 1's, whichever subpath
// holds the vertex
func bdptNeePdf<S: IScene>(scene: S, surface: Surface, p: float3, sided: bool, j: uint, light_point: float3) -> float {
    let n: float3 = surface.smooth_n * sign(dot(surface.geometry_n, light_point - p));
    return lightPdf<S, false>(scene, p, select(n, float3(0.0f), sided), p + surface.geometry_offset * n, j,
        light_point);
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
// centre, 0 outside it
func bdptSunDensity<S: IScene>(scene: S, sun: uint, omega: float3) -> float {
    let light: Light = scene.light(sun);
    let centre: float3 = scene.sceneSphere().xyz;
    let to_sun: float3 = light.position - centre;
    let cos_max: float = sqrt(max(1.0f - light.variance * light.variance / dot(to_sun, to_sun), 0.0f));
    return select(0.0f, sphereDensity(light.position, light.variance, centre), dot(omega, normalize(to_sun)) >= cos_max);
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
// PDF_direction, cosine-distributed about the emitting side's normal, either side of a two-sided triangle by half;
// cos_light out, the emitting normal's, 1 at infinity; 0 for the emitters starting none (soft disks)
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
        return 0.0f;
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

// A light vertex's dVCM: y_1's times the light tree's area density of y_0 as sampled from y_1, shaded as connected
// y_0 at infinity: the solid-angle density of the sky's or the sun's light sample toward omega
func bdptFirst<S: IScene>(scene: S, vertex: BdptVertex, surface: Surface, start: BdptStart) -> float {
    if (vertex.index != 1u) {
        return vertex.dvcm;
    }
    if (start.kind == 1u) {
        return vertex.dvcm * bdptMis(environmentPdf(scene, start.omega));
    }
    let sided: bool = bdptSided(scene, surface, vertex.hit);
    if (start.kind == 2u) {
        return vertex.dvcm * bdptMis(bdptNeePdf(scene, surface, vertex.p, sided, start.slot,
            vertex.p + start.omega));
    }
    let to_start: float3 = start.p - vertex.p;
    return vertex.dvcm * bdptMis(bdptNeePdf(scene, surface, vertex.p, sided, start.slot, start.p) * start.cos
        / dot(to_start, to_start));
}

// Light tracing, t = 1: the light vertex seen through a lens point, splatted at its raster position
// C = beta * f(e, l) |ns.l| / |ng.l| * |ng.e| * We / PDF_lens, PDF_lens the lens point's solid-angle density at y
// w = 1 / (1 + Mis(PDF_camera_area) * (dVCM + dVC * Mis(PDF_reverse)))
func bdptSplat<S: IScene>(scene: S, vertex: BdptVertex, start: BdptStart, scale: float, wavelength: float) {
    let seen: CameraSample = scene.sampleCamera(vertex.p, drawPair(vertex.state, NOISE_LENS_X));
    if (!(seen.importance > 0.0f && seen.pdf > 0.0f)) {
        return;
    }
    let to_camera: float3 = seen.origin - vertex.p;
    let d2: float = dot(to_camera, to_camera);
    let e: float3 = to_camera * rsqrt(d2);
    let surface: Surface = bdptShade(scene, vertex, seen.origin, wavelength);
    let f: float3 = bdptTerms(surface, - e, vertex.l, wavelength);
    if (all(f == float3(0.0f))) {
        return;
    }
    let g: float3 = surface.geometry_n;
    let cos_y: float = abs(dot(g, e));
    // The vertex lifted toward the camera, the camera ray from the near plane short of it
    let lifted: float3 = vertex.p + surface.geometry_offset * surface.smooth_n * sign(dot(g, e));
    let toward: float3 = lifted - seen.start;
    let ray: Ray = Ray(seen.start, normalize(toward));
    var filling: uint2;
    let camera: Medium = scene.cameraMedium(ray.unit_direction, length(toward), filling);
    if (!scene.varyingUsed()) filling = uint2(UINT_MAX);
    let transmitted: float3 = scene.shadowTransmittanceIn(ray, shadowLength(toward), camera.extinction, filling,
        vertex.state, 0u, LOBE_NONE, false, length(toward), 0.0f, noHit(), noHit());
    if (all(transmitted == float3(0.0f))) {
        return;
    }
    let camera_area: float = scene.cameraPdf(seen.start, - e).pdf_dir * cos_y / d2;
    let w_light: float = bdptMis(camera_area) * (bdptFirst(scene, vertex, surface, start)
        + vertex.dvc * bdptMis(bdptDensity(surface, - e, vertex.l, wavelength)));
    let contribution: float3 = vertex.beta * f / abs(dot(g, vertex.l)) * cos_y * seen.importance / seen.pdf
        * transmitted;
    scene.splat(seen.raster, contribution * scale * bdptStrategy(1.0f / (1.0f + w_light), 3u));
}

// A light subpath's start: the sky, the sun or an emitter of the light tree by the host's shares. An emitter's uniform
// point and a cosine direction about its emitting side; at infinity a direction toward the sky by its CDF or into the
// sun's cone, from a uniform point of the disk of the scene's bounding sphere across it. PDF_area and PDF_direction
// carry the share; false where none starts
func bdptEmit<S: IScene>(scene: S, address: uint, out start: BdptStart, out dir: float3, out pdf_area: float,
    out pdf_dir: float, out radiance: float3, out emitter: Hit) -> bool {
    start = BdptStart(float3(0.0f), UINT_MAX, 0.0f, 0u, float3(0.0f));
    dir = float3(0.0f);
    pdf_area = 0.0f;
    pdf_dir = 0.0f;
    radiance = float3(0.0f);
    emitter = noHit();
    let lights: uint4 = scene.bdptLights();
    let sky: float = asfloat(lights.y);
    let sun: float = asfloat(lights.z);
    let pick: float = draw(address, NOISE_LIGHT_PICK).value;
    let random_uv: float2 = drawPair(address, NOISE_LIGHT_U);
    let random_dir: float2 = drawPair(address, NOISE_DIR_1);
    if (pick < sky + sun) {
        let sphere: float4 = scene.sceneSphere();
        if (pick < sky) {
            start.kind = 1u;
            start.omega = skyDirection(scene, address);
            pdf_dir = sky * environmentPdf(scene, start.omega);
            radiance = scene.env_map_sample(start.omega, 0u, LOBE_NONE);
        } else {
            let light: Light = scene.light(lights.x);
            start.kind = 2u;
            start.omega = sampleSphere(light.position, light.variance, sphere.xyz, random_dir.x, random_dir.y);
            pdf_dir = sun * bdptSunDensity(scene, lights.x, start.omega);
            emitter = Hit(float2(0.0f), lights.x, 0u, 1u, 0.0f);
            start.slot = scene.lightSlot(emitter);
            start.p = light.position - start.omega * light.variance;
            let surface: Surface = scene.lightSurfaceAt(emitter, start.p, address, start.omega, 0u,
                distance(start.p, sphere.xyz));
            radiance = select(emitted(scene, surface.material.emissive, start.omega, surface.smooth_n), float3(0.0f),
                surface.skip);
        }
        // Uniform on the disk across omega outside the sphere: r = R sqrt(u), PDF_area = 1 / (PI R^2)
        let r: float = sphere.w * sqrt(random_uv.x);
        start.p = sphere.xyz + sphere.w * start.omega + tangentToWorld(float3(r * cos(2.0f * PI * random_uv.y), 0.0f,
            r * sin(2.0f * PI * random_uv.y)), start.omega);
        start.cos = 1.0f;
        pdf_area = 1.0f / (PI * sphere.w * sphere.w);
        dir = - start.omega;
        return pdf_area > 0.0f && pdf_dir > 0.0f && any(radiance > float3(0.0f));
    }
    let j: uint = scene.bdptPick((pick - sky - sun) / (1.0f - sky - sun));
    var leaf: uint4;
    let probability: float = bdptTreeShare(scene, j, leaf);
    if (!(probability > 0.0f)) {
        return false;
    }
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    // Cosine about the emitting normal: cos = sqrt(1 - u), PDF = cos / PI
    let cos_light: float = sqrt(1.0f - random_dir.x);
    let local: float3 = float3(sqrt(random_dir.x) * cos(2.0f * PI * random_dir.y), cos_light,
        sqrt(random_dir.x) * sin(2.0f * PI * random_dir.y));
    pdf_dir = cos_light * INV_PI;
    var normal: float3;
    if (lamp && shape == 0u) {
        let light: Light = scene.light(leaf.y);
        // Uniform on the sphere: z = 1 - 2 u, phi = 2 PI v
        let z: float = 1.0f - 2.0f * random_uv.x;
        let r: float = sqrt(max(1.0f - z * z, 0.0f));
        normal = float3(r * cos(2.0f * PI * random_uv.y), r * sin(2.0f * PI * random_uv.y), z);
        start.p = light.position + light.variance * normal;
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
            normal = select(normal, - normal, draw(address, NOISE_LOBE).value < 0.5f);
            pdf_dir *= 0.5f;
        }
        var triangle_index: uint = UINT_MAX;
        if (!lamp) triangle_index = scene.triangleOffset(leaf.y) + leaf.z;
        emitter = Hit(uv, leaf.y, triangle_index, uint(lamp), 0.0f);
    }
    dir = tangentToWorld(local, normal);
    start.slot = j;
    start.cos = cos_light;
    let surface: Surface = scene.lightSurfaceAt(emitter, start.p, address, - dir, 0u, 1.0f);
    radiance = select(emitted(scene, surface.material.emissive, - dir, surface.smooth_n), float3(0.0f), surface.skip);
    return pdf_area > 0.0f && pdf_dir > 0.0f && any(radiance > float3(0.0f));
}

// The light subpath of a camera sample: its vertices y_1 .. into lights, each traced to the camera; their count
// Up to last - 1 vertices past y_0: paths of k = s + t - 1 <= last edges, t >= 1
func bdptLightPath<S: IScene>(scene: S, seed: uint, last: uint, scale: float, wavelength: float,
    inout lights: BdptVertex[BDPT_VERTICES], out start: BdptStart) -> uint {
    let address: uint = noiseAddress(seed, BDPT_LIGHT_ADDRESS);
    var dir: float3;
    var pdf_area: float;
    var pdf_dir: float;
    var radiance: float3;
    var emitter: Hit;
    if (!bdptEmit(scene, address, start, dir, pdf_area, pdf_dir, radiance, emitter)) {
        return 0u;
    }
    // dVCM = Mis(PDF_direct_area / PDF_emission), PDF_direct_area of the light tree from y_1 alone, at its use
    // dVC = Mis(cos / PDF_emission)
    let emission: float = pdf_area * pdf_dir;
    var beta: float3 = radiance * start.cos / emission;
    var dvcm: float = 1.0f / bdptMis(emission);
    var dvc: float = bdptMis(start.cos / emission);
    var ray: Ray = Ray(start.p, dir);
    var left: Hit = emitter;
    var prev_p: float3 = start.p;
    // The last vertex's sample, its throughput and weights awaiting its neighbour toward the camera
    var pending: bool = false;
    var sampled: SampleBSDF = SampleBSDF();
    var picked: uint = 0u;
    var picked_weight: float = 1.0f;
    var total: float = 1.0f;
    var delta_eta: float2 = float2(1.0f);
    let most: uint = min(last - 1u, BDPT_VERTICES);
    var count: uint = 0u;
    for (var step: uint = 0u; step < BDPT_SURFACES; step++) {
        let hit: Hit = scene.traverseInstanceBVH(ray, false, POW32, true, left, false);
        if (hit.instance_index == UINT_MAX) {
            break;
        }
        let p: float3 = ray.origin + hit.distance * ray.unit_direction;
        if (pending) {
            // y_count's sample seen from its neighbour: its surface shaded from there, the camera's side of the lobe
            // sampled from the light's, f(o, l) |ns.l| of its slot
            // beta *= f(o, l) |ns.l| / |ng.l| * |ng.o| / PDF_light(o)
            pending = false;
            let y: BdptVertex = lights[count - 1u];
            let o: float3 = ray.unit_direction;
            let surface: Surface = bdptShade(scene, y, p, wavelength);
            let cos_out: float = abs(dot(surface.geometry_n, o));
            let cos_l: float = abs(dot(surface.geometry_n, y.l));
            var factor: float3;
            var eta: float2;
            let camera: Surface = bdptFaced(surface, - o, wavelength, eta);
            // A closure picked by the light side's weights: w_k(camera) / w_k(light) * W(light) f_k / PDF_k
            var material: Material = camera.material;
            var reweigh: float = 1.0f;
            if (closuresActive(surfaceClosureCount(camera) >= 2u)) {
                material = pathMaterial(closureMaterial(surfaceClosureOffset(camera), picked), wavelength);
                reweigh = closureWeight(surfaceClosureOffset(camera), picked) / picked_weight;
            }
            if (sampled.pdf > 0.0f) {
                var throughputs: float3[6];
                var pdfs: float[6];
                BSDF(- o, y.l, camera.smooth_n, material, eta.x, eta.y,
                    dot(surface.geometry_n, o) * dot(surface.geometry_n, y.l) <= 0.0f,
                    drawFacets(- o, camera.smooth_n, material, camera.random_state), throughputs, pdfs);
                let slot: uint = sampled.lobe - select(0u, 1u, sampled.lobe == LOBE_SHEEN_VELVET)
                    - select(0u, 2u, sampled.lobe == LOBE_TOON);
                factor = select(float3(0.0f), throughputs[slot] * pdfs[slot], pdfs[slot] > 0.0f) * total * reweigh
                    / sampled.pdf * cos_out / cos_l;
                let forward: float = bdptDensity(surface, - y.l, o, wavelength);
                if (!(forward > 0.0f)) {
                    break;
                }
                // dVC = Mis(cos_out / PDF_forward) * (dVC * Mis(PDF_reverse) + dVCM), dVCM = Mis(1 / PDF_forward)
                dvc = bdptMis(cos_out / forward) * (dvc * bdptMis(bdptDensity(surface, - o, y.l, wavelength))
                    + bdptFirst(scene, y, surface, start));
                dvcm = 1.0f / bdptMis(forward);
            } else {
                // A delta lobe's weight, the same from either side but for the shading normal's cosines and, through a
                // refraction, the projected solid angle: eta_camera^2 dsigma_camera = eta_light^2 dsigma_light
                factor = sampled.throughput * total * reweigh * cos_out / cos_l * abs(dot(surface.smooth_n, y.l))
                    / abs(dot(surface.smooth_n, o)) * (delta_eta.x * delta_eta.x) / (delta_eta.y * delta_eta.y);
                // Its pick's density taken as the same from either side, the delta's cancelling: dVC *= Mis(cos_out)
                dvcm = 0.0f;
                dvc *= bdptMis(cos_out);
            }
            beta *= max(factor, float3(0.0f));
            // Russian roulette on the throughput relative to y_1's
            let survival: float = min(max(max(beta.x, max(beta.y, beta.z)) / max(max(lights[0].beta.x,
                max(lights[0].beta.y, lights[0].beta.z)), LEAST_NORMAL), 0.0f), 1.0f);
            if (!(survival > 0.0f) || (survival < 1.0f && survival < draw(y.state, NOISE_RR).value)) {
                break;
            }
            beta /= survival;
        }
        if (scene.lampsUsed() && hit.is_point_light == 1u) {
            // Lamps occlude nothing, passed through as the path tracer's rays pass them
            ray.origin = p;
            left = hit;
            continue;
        }
        let state: uint = noiseAddress(seed, BDPT_LIGHT_ADDRESS + 1u + 2u * step);
        var surface: Surface = scene.surfaceAt(hit, prev_p, state);
        if (coverageUsed() && coverageOf(surface) < 1.0f) {
            uncovered(surface, draw(state, NOISE_COVERAGE).value);
        }
        if (surface.skip || (scene.hairUsed() && dot(surfaceHair(surface), surfaceHair(surface)) > 0.0f)) {
            break;
        }
        surface.material = pathMaterial(surface.material, wavelength);
        // The light's side samples the next direction, which also tells a straight pass from a vertex
        let in_dir: float3 = ray.unit_direction;
        let is_inside: bool = surface.material.transmission > 0.0f && arrivesBehind(in_dir, surface.geometry_n);
        var eta: float2;
        let faced: Surface = bdptFaced(surface, in_dir, wavelength, eta);
        var material: Material = faced.material;
        total = 1.0f;
        var facets: Facets;
        if (closuresActive(surfaceClosureCount(faced) >= 2u)) {
            let pick: ClosurePick = closuresPick(in_dir, faced.smooth_n, surfaceClosureOffset(faced),
                surfaceClosureCount(faced), wavelength, state);
            total = pick.total;
            if (!(total > 0.0f)) {
                break;
            }
            material = pick.material;
            facets = pick.facets;
            picked = pick.index;
            picked_weight = closureWeight(surfaceClosureOffset(faced), pick.index);
        } else {
            facets = drawFacets(in_dir, faced.smooth_n, material, state);
        }
        sampled = sampleBSDF(in_dir, faced.smooth_n, material, eta.x, eta.y, facets, state, float2(0.0f));
        if (sampled.lobe == LOBE_REFRACT && material.ior == 1.0f) {
            // A straight pass is no vertex: the shadow rays' transmittance over the edge through it
            beta *= sampled.throughput * total;
            ray.origin = p;
            left = hit;
            continue;
        }
        // y_count+1: dVCM * Mis(d^2) / Mis(cos), dVC / Mis(cos), from the unlifted neighbour
        let cos_in: float = abs(dot(surface.geometry_n, in_dir));
        if (!(cos_in > 0.0f)) {
            break;
        }
        // y_1 of a light at infinity without the first edge's distance
        let to_prev: float3 = p - prev_p;
        if (count > 0u || start.kind == 0u) dvcm *= bdptMis(dot(to_prev, to_prev));
        dvcm /= bdptMis(cos_in);
        dvc /= bdptMis(cos_in);
        var vertex: BdptVertex;
        vertex.hit = hit;
        vertex.p = p;
        vertex.l = - in_dir;
        vertex.beta = beta;
        vertex.dvcm = dvcm;
        vertex.dvc = dvc;
        vertex.state = noiseAddress(seed, BDPT_LIGHT_ADDRESS + 2u + 2u * step);
        count++;
        vertex.index = count;
        lights[count - 1u] = vertex;
        bdptSplat(scene, vertex, start, scale, wavelength);
        let out_dir: float3 = sampled.unit_direction;
        if (count >= most || wrongSide(is_inside, sampled.refracted, out_dir, faced.geometry_n)) {
            break;
        }
        delta_eta = select(float2(1.0f), eta, sampled.lobe == LOBE_REFRACT);
        pending = true;
        prev_p = p;
        ray = Ray(p + surface.geometry_offset * faced.smooth_n * sign(dot(out_dir, faced.geometry_n)), out_dir);
        left = noHit();
    }
    return count;
}

// Emission met by the camera subpath, t >= 2, against the light tree's sample from the vertex left (none past a delta
// lobe) and every light subpath start; dVCM and dVC those leaving the vertex left
// w = 1 / (1 + Mis(PDF_direct_area) * dVCM_z + Mis(PDF_emission) * dVC_z), dVCM_z and dVC_z arriving
// = 1 / (1 + Mis(PDF_direct) * dVCM + Mis(PDF_emission) * dVC / Mis(cos_light)), the distance cancelling
func bdptEmitted<S: IScene>(scene: S, hit: Hit, light_point: float3, in_dir: float3, dvcm: float, dvc: float,
    prev_surface: Surface, prev_p: float3, prev_sided: bool, prev_delta: bool) -> float {
    var cos_light: float;
    let emission: float = bdptEmission(scene, hit, light_point, - in_dir, cos_light);
    var w_camera: float = 0.0f;
    if (!prev_delta) w_camera = bdptMis(bdptNeePdf(scene, prev_surface, prev_p, prev_sided, scene.lightSlot(hit),
        light_point)) * dvcm;
    if (emission > 0.0f) w_camera += bdptMis(emission) * dvc / bdptMis(cos_light);
    return bdptStrategy(1.0f / (1.0f + w_camera), 1u);
}

// One camera sample: its light subpath, then its camera subpath from the domain met, every strategy's contribution to
// color (the glow of emission seen directly apart), splats to the film
func bdptSample<S: IScene>(scene: S, dom: Domain, seed: uint, scale: float, inout color: float3, inout glow: float3) {
    let wavelength: float = 0.0f;
    let last: uint = min(scene.maxBounces() + 2u, BDPT_VERTICES + 1u);
    var lights: BdptVertex[BDPT_VERTICES];
    var start: BdptStart;
    var count: uint = 0u;
    if (FK_BDPT_STRATEGY != 1) count = bdptLightPath(scene, seed, last, scale, wavelength, lights, start);
    // The camera: dVCM = Mis(1 / PDF_camera), dVC = 0
    var ray: Ray = Ray(dom.x1, normalize(dom.x1 - dom.x0));
    let camera: CameraPdf = scene.cameraPdf(dom.x0, ray.unit_direction);
    if (!(camera.pdf_dir > 0.0f)) {
        return;
    }
    var hit: Hit = dom.hit;
    var dvcm: float = 1.0f / bdptMis(camera.pdf_dir);
    var dvc: float = 0.0f;
    var beta: float3 = float3(1.0f);
    var viewed: bool = true;
    // The vertex the ray left: its surface and point, for the light tree's density of the emission met, delta lobes none
    var prev_surface: Surface = emptySurface();
    var prev_p: float3 = camera.origin;
    var prev_sided: bool = false;
    var prev_delta: bool = true;
    var prev_lobe: uint = LOBE_NONE;
    var t: uint = 1u;
    for (var b: uint = 0u; b < BDPT_SURFACES; b++) {
        let lobe: uint = arrivalLobe(b, prev_lobe);
        let in_dir: float3 = ray.unit_direction;
        if (scene.lampsUsed() && hit.is_point_light == 1u) {
            // A lamp met, emitting and passed through as the path tracer's
            let emission: float3 = scene.calculatePointLightContrib(hit.instance_index, in_dir, b, lobe, hit.distance);
            if (any(emission > float3(0.0f))) {
                if (t == 1u) {
                    glow += beta * emission;
                } else if (t <= last) {
                    color += beta * emission * bdptEmitted(scene, hit, ray.origin, in_dir, dvcm, dvc, prev_surface,
                        prev_p, prev_sided, prev_delta);
                }
            }
            hit = scene.traverseInstanceBVH(ray, false, POW32, true, hit, viewed);
        } else {
            let address: uint = noiseAddress(seed, b);
            var surface: Surface = scene.surfaceAtPath(hit, ray.origin, address, 0.0f, 0u, b, lobe, in_dir,
                select(float2(-1.0f), dom.raster, b == 0u));
            if (coverageUsed() && coverageOf(surface) < 1.0f) {
                uncovered(surface, draw(address, NOISE_COVERAGE).value);
            }
            surface.material = pathMaterial(surface.material, wavelength);
            let front_n: float3 = surface.smooth_n;
            let cos_in: float = abs(dot(surface.geometry_n, in_dir));
            if (!(cos_in > 0.0f)) {
                break;
            }
            // Emission met: s = 0
            let emission: float3 = emitted(scene, surface.material.emissive, in_dir, front_n);
            if (any(emission > float3(0.0f)) && (FK_BDPT_LENGTH == 0 || t == uint(FK_BDPT_LENGTH))) {
                if (t == 1u) {
                    glow += beta * emission;
                } else if (t <= last) {
                    color += beta * emission * bdptEmitted(scene, hit, ray.origin, in_dir, dvcm, dvc, prev_surface,
                        prev_p, prev_sided, prev_delta);
                }
            }
            if (surface.skip || (scene.hairUsed() && dot(surfaceHair(surface), surfaceHair(surface)) > 0.0f)) {
                break;
            }
            let is_inside: bool = surface.material.transmission > 0.0f && arrivesBehind(in_dir, surface.geometry_n);
            var eta: float2;
            let faced: Surface = bdptFaced(surface, in_dir, wavelength, eta);
            let mixed: bool = closuresActive(surfaceClosureCount(faced) >= 2u);
            var material: Material = faced.material;
            var total: float = 1.0f;
            var facets: Facets;
            if (mixed) {
                let picked: ClosurePick = closuresPick(in_dir, faced.smooth_n, surfaceClosureOffset(faced),
                    surfaceClosureCount(faced), wavelength, faced.random_state);
                total = picked.total;
                material = picked.material;
                facets = picked.facets;
            } else {
                facets = drawFacets(in_dir, faced.smooth_n, material, faced.random_state);
            }
            var sampled: SampleBSDF = SampleBSDF();
            if (total > 0.0f) sampled = sampleBSDF(in_dir, faced.smooth_n, material, eta.x, eta.y, facets,
                faced.random_state, float2(0.0f));
            if (total > 0.0f && sampled.lobe == LOBE_REFRACT && material.ior == 1.0f) {
                // A straight pass, no vertex, as the path tracer's
                beta *= sampled.throughput * total;
                hit = scene.traverseInstanceBVH(ray, true, POW32, true, hit, viewed);
            } else {
                viewed = false;
                // Vertex z_t: dVCM * Mis(d^2) / Mis(cos), dVC / Mis(cos), from the unlifted vertex left
                let p: float3 = ray.origin;
                let to_prev: float3 = p - prev_p;
                dvcm *= bdptMis(dot(to_prev, to_prev)) / bdptMis(cos_in);
                dvc /= bdptMis(cos_in);
                let sided: bool = bdptSided(scene, surface, hit);
                let context: ShadowContext = ShadowContext(float3(0.0f), float3(0.0f), uint4(UINT_MAX),
                    surface.geometry_n, b, lobe, true, hit.distance, 0.0f, hit, false);
                if (t + 1u <= last) {
                    // s = 1, the light tree's sample
                    // w = 1 / (Mis(PDF_bsdf / PDF_direct) + 1 + Mis(PDF_emission cos_z / (PDF_direct cos_light))
                    //     * (dVCM + dVC * Mis(PDF_reverse)))
                    let light: TreeSample = sampleLightTree(scene, p, faced.smooth_n, faced.geometry_n,
                        faced.geometry_offset, sided, address, context);
                    if (any(light.radiance > float3(0.0f))) {
                        let f: float3 = bdptTerms(surface, in_dir, light.dir, wavelength);
                        if (!(light.density > 0.0f)) {
                            // A point light of no radius, no other strategy reaching it
                            color += beta * f * light.radiance;
                        } else if (any(f > float3(0.0f))) {
                            let l: float3 = normalize(light.emitter_point - p);
                            let direct: float = bdptNeePdf(scene, surface, p, sided, scene.lightSlot(light.emitter),
                                light.emitter_point);
                            if (direct > 0.0f) {
                                var cos_light: float;
                                let emission_pdf: float = bdptEmission(scene, light.emitter, light.emitter_point, - l,
                                    cos_light);
                                let w_light: float = bdptMis(bdptDensity(surface, in_dir, l, wavelength) / direct);
                                var w_camera: float = 0.0f;
                                if (emission_pdf > 0.0f) w_camera = bdptMis(emission_pdf
                                    * abs(dot(surface.geometry_n, l)) / (direct * cos_light)) * (dvcm + dvc
                                    * bdptMis(bdptDensity(surface, - l, - in_dir, wavelength)));
                                color += beta * f * light.radiance * bdptStrategy(1.0f / (w_light + 1.0f + w_camera), 2u);
                            }
                        }
                    }
                    // s = 1 of the sky: the path tracer's sample of the environment's CDF, no light subpath from it
                    if (environmentMapped(scene)) {
                        let sky: SkySample = sampleSky(scene, Ray(p, in_dir), faced, wavelength, eta, is_inside,
                            address, facets, true, context);
                        let pdf: float = environmentPdf(scene, sky.dir);
                        if (pdf > 0.0f && any(sky.radiance > float3(0.0f))) {
                            let f: float3 = bdptTerms(surface, in_dir, sky.dir, wavelength);
                            let w_light: float = bdptMis(bdptDensity(surface, in_dir, sky.dir, wavelength) / pdf);
                            let w_camera: float = bdptMis(bdptSkyEmission(scene, sky.dir)
                                * abs(dot(surface.geometry_n, sky.dir)) / pdf) * (dvcm + dvc
                                * bdptMis(bdptDensity(surface, - sky.dir, - in_dir, wavelength)));
                            color += beta * f * sky.radiance / pdf * bdptStrategy(1.0f / (w_light + 1.0f + w_camera),
                                2u);
                        }
                    }
                    // s >= 2: every light vertex within the path's length, shaded as seen from z_t
                    // w = 1 / (Mis(PDF_camera_area) * (dVCM_y + dVC_y * Mis(PDF_y_reverse)) + 1
                    //     + Mis(PDF_light_area) * (dVCM_z + dVC_z * Mis(PDF_z_reverse)))
                    for (var j: uint = 0u; j < count && t + j + 2u <= last; j++) {
                        let y: BdptVertex = lights[j];
                        let to_y: float3 = y.p - p;
                        let d2: float = dot(to_y, to_y);
                        let e: float3 = to_y * rsqrt(d2);
                        let f_z: float3 = bdptTerms(surface, in_dir, e, wavelength);
                        if (all(f_z == float3(0.0f))) {
                            continue;
                        }
                        let light_surface: Surface = bdptShade(scene, y, p, wavelength);
                        let f_y: float3 = bdptTerms(light_surface, e, y.l, wavelength);
                        if (all(f_y == float3(0.0f))) {
                            continue;
                        }
                        let cos_z: float = abs(dot(surface.geometry_n, e));
                        let cos_y: float = abs(dot(light_surface.geometry_n, e));
                        let lift_y: float3 = y.p - light_surface.geometry_offset * light_surface.smooth_n
                            * sign(dot(light_surface.geometry_n, e));
                        let lift_z: float3 = faced.smooth_n * sign(dot(faced.geometry_n, e));
                        let transmitted: float3 = lightTransmittance(scene, p, lift_z, faced.geometry_offset,
                            lift_y - (p + faced.geometry_offset * lift_z), context, y.state, noHit());
                        if (all(transmitted == float3(0.0f))) {
                            continue;
                        }
                        let camera_area: float = bdptDensity(surface, in_dir, e, wavelength) * cos_y / d2;
                        let light_area: float = bdptDensity(light_surface, - y.l, - e, wavelength) * cos_z / d2;
                        let w_light: float = bdptMis(camera_area) * (bdptFirst(scene, y, light_surface, start)
                            + y.dvc * bdptMis(bdptDensity(light_surface, e, y.l, wavelength)));
                        let w_camera: float = bdptMis(light_area) * (dvcm + dvc
                            * bdptMis(bdptDensity(surface, - e, - in_dir, wavelength)));
                        color += beta * f_z * cos_y / d2 * f_y / abs(dot(light_surface.geometry_n, y.l)) * y.beta
                            * transmitted * bdptStrategy(1.0f / (w_light + 1.0f + w_camera), 4u);
                    }
                }
                if (t + 1u > last || !(total > 0.0f)) {
                    break;
                }
                // Continue: the path tracer's BSDF sample, the wrong side of the face ending the subpath
                let out_dir: float3 = sampled.unit_direction;
                if (wrongSide(is_inside, sampled.refracted, out_dir, faced.geometry_n)) {
                    break;
                }
                let cos_out: float = abs(dot(surface.geometry_n, out_dir));
                if (sampled.pdf > 0.0f) {
                    let forward: float = bdptDensity(surface, in_dir, out_dir, wavelength);
                    if (!(forward > 0.0f)) {
                        break;
                    }
                    dvc = bdptMis(cos_out / forward) * (dvc * bdptMis(bdptDensity(surface, - out_dir, - in_dir,
                        wavelength)) + dvcm);
                    dvcm = 1.0f / bdptMis(forward);
                } else {
                    // Its pick's density taken as the same from either side, the delta's cancelling
                    dvcm = 0.0f;
                    dvc *= bdptMis(cos_out);
                }
                beta *= max(sampled.throughput * total, float3(0.0f));
                let survival: float = survivalProbability(abs(beta), 1.0f);
                if (!(survival > 0.0f) || (survival < 1.0f && survival < draw(address, NOISE_RR).value)) {
                    break;
                }
                beta /= survival;
                prev_surface = surface;
                prev_p = p;
                prev_sided = sided;
                prev_delta = !(sampled.pdf > 0.0f);
                prev_lobe = sampled.lobe;
                let through: bool = isTranslucent(material) && sampled.lobe == LOBE_DIFFUSE
                    && dot(out_dir, faced.geometry_n) < 0.0f;
                let inside_after: bool = (sampled.refracted && !through) ? !is_inside : is_inside;
                ray = Ray(p + faced.geometry_offset * select(faced.smooth_n, - faced.smooth_n, inside_after != through),
                    out_dir);
                t++;
                hit = scene.traverseInstanceBVH(ray, true, POW32, true, noHit(), false);
            }
        }
        if (hit.instance_index == UINT_MAX) {
            // Escaped after z_t-1: s = 0 against the sky's sample from it
            if (t <= last) {
                var w_camera: float = bdptMis(bdptSkyEmission(scene, ray.unit_direction)) * dvc;
                if (!prev_delta && environmentMapped(scene)) {
                    w_camera += bdptMis(environmentPdf(scene, ray.unit_direction)) * dvcm;
                }
                color += beta * environment(scene, ray.unit_direction, b, prev_lobe
                    | select(0u, LOBE_ESCAPE, scene.flagsEscapes())) * bdptStrategy(1.0f / (1.0f + w_camera), 1u);
            }
            break;
        }
        ray.origin += hit.distance * ray.unit_direction;
    }
}

public func bdpt<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) {
        return;
    }
    let scale: float = 1.0f / float(scene.samples());
    var seen: float3 = float3(0.0f);
    var color: float3 = float3(0.0f);
    var glow: float3 = float3(0.0f);
    for (var i: uint = 0u; i < scene.samples(); i++) {
        let seed: uint = noiseOrigin(uint2(p), scene.frame() * scene.samples() + i);
        var path: Domain = dom;
        if (seedDomain(scene, p, seed, path)) {
            bdptSample(scene, path, seed, scale, color, glow);
        } else {
            seen += scene.missed(p, path, scale);
            // The light subpath of a camera sample that met nothing traced all the same
            var lights: BdptVertex[BDPT_VERTICES];
            var start: BdptStart;
            bdptLightPath(scene, seed, min(scene.maxBounces() + 2u, BDPT_VERTICES + 1u), scale, 0.0f, lights, start);
        }
    }
    scene.addColor(p, float4(seen + (color + glow) * scale, 1.0f));
}
[CudaDeviceExport] public func bdpt_hook(global_invocation_id: uint3) { HookScene scene; bdpt(scene, global_invocation_id); }
#endif
