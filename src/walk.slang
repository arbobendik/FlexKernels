implementing pathtracer;

// FK's select(f, t, cond) for the types bsdf.slang and noise.slang give it none, within the walk alone
[ForceInline] int3 select(int3 f, int3 t, bool3 cond) { return select(cond, t, f); }
[ForceInline] bool select(bool f, bool t, bool cond) { return select<bool>(cond, t, f); }

// Paths kept between launches: suspended by waves or held by a pool
#if defined(FK_WAVE) || defined(FK_POOL)
#define FK_HELD
#endif

#ifdef FK_RESTIR

public static const uint END_NEE = 0u;
public static const uint END_EMIT = 1u;
public static const uint END_POINT = 2u;
public static const uint END_ENV = 3u;
public static const uint END_SKY = 4u;

public static const uint RC_NONE = 0u;
public static const uint RC_SURFACE = 1u;
public static const uint RC_LIGHT = 2u;
public static const uint RC_ENV = 3u;
#endif

public static const uint PATH_END = 0u;
#ifdef FK_RESTIR
public static const uint PATH_K = 5u;
public static const uint PATH_RC = 10u;
#endif
public static const uint PATH_TYPE = 12u;
#ifdef FK_RESTIR
public static const uint PATH_LOBE_PREV = 15u;
public static const uint PATH_LOBE = 18u;
public static const uint PATH_NEE = 21u;
public static const uint PATH_INSIDE = 22u;
// Of a path's parts past dispersive glass (DISPERSION_EVERY): one of a wavelength, its indices flat
public static const uint PATH_FLAT = 23u;
// and their n 1, else DISPERSION_EVERY
public static const uint PATH_PARTED = 22u;
public static const uint PATH_STRATIFIED = 24u;
public static const uint PATH_STRATUM = 25u;
// Last vertex transparent passes push the bounces to: K = b + 1 within PATH_K's 5 bits
public static const uint LAST_VERTEX = 30u;
// Bounces by kind in 6-bit fields of a count and a guard bit at these offsets: diffuse and
// glossy reflection, transmission, volume scattering and transparent passes; limits alike, 31 for none
public static const uint BOUNCE_DIFFUSE = 0u;
public static const uint BOUNCE_GLOSSY = 6u;
public static const uint BOUNCE_TRANSMISSION = 12u;
public static const uint BOUNCE_VOLUME = 18u;
public static const uint BOUNCE_TRANSPARENT = 24u;
public static const uint BOUNCE_GUARDS = 0x20820820u;
public static const uint NO_BOUNCE_LIMITS = 0x1F7DF7DFu;

public static const uint STREAM_SELECT = 193u;
public static const uint STREAM_MEDIUM = 320u;
// Tracking from the camera
public static const uint STREAM_CAMERA = 384u;
// Specular manifold sampling
public static const uint STREAM_MANIFOLD = 448u;
// Whether a reflection the facets stop meets them again
public static const uint STREAM_ONWARD = 576u;
// A bump's matte bounce into the face, for a light sample
public static const uint STREAM_BEHIND = 704u;
// Walks of subsurface scattering, whose medium this asymmetry marks, none a phase function's
public static const uint STREAM_SUBSURFACE = 512u;
public static const float PHASE_SUBSURFACE = 2.0f;
static const uint SUBSURFACE_TURNS = 524288u;
// Steps a path takes in subsurface scattering in one launch, a face met within counting for some
static const uint SUBSURFACE_SLICE = 256u;
static const uint SUBSURFACE_FACE = 8u;
static const uint SUBSURFACE_PATH = 64u;
static const uint MANIFOLD_MAX_ITER = 20u;
// Past M = MANIFOLD_SURE_TRIALS: P(R_t) = M / t, w_t = t / M
static const uint MANIFOLD_SURE_TRIALS = 64u;
// Same solution: |p_i - p_i*| < max(MANIFOLD_SAME d_i, MANIFOLD_ULPS r_i), d_i = |p_i - p_i-1|,
// r_i = |p_i| + |dp/du| + |dp/dv| >= |corners|; converged: sum |C_i|^2 < sum (MANIFOLD_EPS + MANIFOLD_ULPS r_i / d_i)^2
static const float MANIFOLD_SAME = 1e-4f;
static const float MANIFOLD_ULPS = 9.5367432e-7f;
// Pivot stepped while |det| > MANIFOLD_CONDITION |col_1| |col_2|
static const float MANIFOLD_CONDITION = 1e-6f;
// BSDF slot masks: diffuse {0, 3, 4}, transmission {1}, reflection {2}, coat {5}
static const uint4 MANIFOLD_SLOTS = uint4(25u, 2u, 4u, 32u);
// SMS at an unmixed x: its diffuse slots, else roughness >= MANIFOLD_ROUGH
static const float MANIFOLD_ROUGH = 0.1f;
// Least probability SMS runs at a vertex, the rest of it by the path's throughput
static const float MANIFOLD_SHARE = 0.25f;
static const float MANIFOLD_EPS = 1e-5f;
// Casters per chain: k <= MANIFOLD_CHAIN
static const uint MANIFOLD_CHAIN = 4u;

// No lobe: camera rays
public static const uint LOBE_NONE = 3u;

// Dispersion apart: a path keeps its three colors, F_rgb, through glass of its d line's index, and the light's parting is
// added on the same random numbers s, P_l the path at wavelength l's indices and P_d the one at the d line's:
// F(s) = F_rgb(P_d) + n (w(l) / p(l)) (F(P_l, l) - F(P_d, l)), n = DISPERSION_EVERY at every nth sample of a pixel, else 0.
// E_l[w / p F(P_d, l)] = F_rgb(P_d): unbiased for any n(s) not of l. The difference is small where the colors leave the
// glass side by side, as through a wall; where they part by more than DISPERSION_APART, the angle between the d and the F
// line, P_d ends there and n = 1, so that nothing but P_l lights what lies past.
// Every 4th: from 1 to 8 at walls of 3.5 mm each less noise by the rays traced, but 8 leaves five times 4's colored specks
public static const uint DISPERSION_EVERY = 4u;
// The sun's diameter is 0.0093: past it P_d and P_l seldom meet one light, and their difference is noise
static const float DISPERSION_APART = 0.0078125f;

public static const uint SHIFT_DEPTHS = 8u;
public static const uint SHIFT_BINS = 40u;

public static const float POW32 = 4294967296.0;
#endif

// Single-vertex roughness threshold (Sec. 4.2)
static const float RESTIR_ROUGHNESS = 0.2;
// Dual ray footprint constant c / 100 * 4 PI of Eq. 5 with c = 0.02
static const float RESTIR_FOOTPRINT = 0.0025132741228718345;
// Samples of a light's mean emission over its triangle
static const uint LIGHT_SAMPLES = 256u;
// Temporal confidence cap and its duplication-driven reduction (Sec. 5)
static const float RESTIR_CAP = 20.0;
static const float RESTIR_CAP_MIN = 1.0;
static const float RESTIR_DUPLICATION_ALPHA = 0.1;

// On CUDA the consumer's Reservoir, its reconnection a hit of its own: a uint4's alignment of 16 would pad the wave
// path's ReSTIR state it is in past its stride
__target_intrinsic(cuda, "Reservoir")
__extern_cpp public struct Reservoir {
    __extern_cpp public uint seed;
    __extern_cpp public uint path;
    // Unbiased contribution weight and confidence
    __extern_cpp public float w;
    __extern_cpp public float c;
    // Integrand of the sample in the owning pixel
    __extern_cpp public float3 f;
    // Source densities p(x_k-1 -> x_k) G(x_k-1 -> x_k) p(x_k -> x_k+1) of the reconnection
    __extern_cpp public float jac;
    // Triangle hit (instance, triangle, uv) of the reconnection vertex or NEE light (index, random state)
    __extern_cpp public uint4 rc;
    // Direction leaving the reconnection vertex and the radiance arriving along it
    __extern_cpp public float3 dir;
    __extern_cpp public float3 radiance;
    __extern_cpp public uint bounces;
}

__extern_cpp public struct Shift {
    __extern_cpp public float3 f;
    __extern_cpp public float jac;
}

__extern_cpp public struct Selection {
    __extern_cpp public Reservoir r;
    __extern_cpp public float w_sum;
    __extern_cpp public float3 color;
    __extern_cpp public uint random_state;
#ifdef FK_RESTIR
    // Emission of varying media along the path, added unresampled
    __extern_cpp public float3 glow = float3(0.0f);
    // Contributions summed, not resampled
    __extern_cpp public bool sums = false;
#endif
}

// Bounds, normal cone (w, cos_theta_o) and power phi of a node's emitters
__extern_cpp public struct LightBounds {
    __extern_cpp public float3 low;
    __extern_cpp public float3 high;
    __extern_cpp public float3 w;
    __extern_cpp public float phi;
    __extern_cpp public float cos_theta_o;
};

#ifdef FK_RESTIR
// The consumer's own on WGSL; on CUDA its FKRay, named apart from the renderer's own Ray
__target_intrinsic(wgsl, "Ray")
__target_intrinsic(cuda, "FKRay")
__extern_cpp public struct Ray {
    __extern_cpp public float3 origin;
    __extern_cpp public float3 unit_direction;
}

// On CUDA the consumer's FKHit, named apart from the renderer's own Hit
__target_intrinsic(cuda, "FKHit")
__extern_cpp public struct Hit {
    __extern_cpp public float2 uv;
    __extern_cpp public uint instance_index;
    __extern_cpp public uint triangle_index;
    __extern_cpp public uint is_point_light;
    __extern_cpp public float distance;
}

__extern_cpp public struct Domain {
    __extern_cpp public float3 x0;
    __extern_cpp public float3 x1;
    __extern_cpp public Hit hit;
    // Pixel cone: width at x0 and spread angle
    __extern_cpp public float width;
    __extern_cpp public float spread;
    __extern_cpp public float2 raster;
}

__extern_cpp public struct Vertex {
    __extern_cpp public uint lobe;
    // 0 where too smooth to reconnect through
    __extern_cpp public float pdf;
    __extern_cpp public float cos;
    __extern_cpp public bool inside;
}

// Homogeneous medium: scattering, extinction, Henyey-Greenstein g
// On CUDA the consumer's FKMedium, which its own FKSurface holds
__target_intrinsic(cuda, "FKMedium")
__extern_cpp public struct Medium {
    __extern_cpp public float3 scatter = float3(0.0f);
    __extern_cpp public float3 extinction = float3(0.0f);
    __extern_cpp public float g = 0.0f;
}

// The path a varying medium is shaded for: the camera's own segment, the lobe it left by, its bounce, length and width
// width: its cone's width, a medium's texture level; 0 on the walk's own segments, as flex-cuda-pt's tracking had
__extern_cpp public struct MediumRay {
    __extern_cpp public bool camera;
    __extern_cpp public uint lobe;
    __extern_cpp public uint depth;
    __extern_cpp public float length;
    __extern_cpp public float width;
}

// Media behind and in front of a hit's face
__extern_cpp public struct MediumSides {
    __extern_cpp public Medium behind;
    __extern_cpp public Medium front;
    // Behind: the varying medium's key and the volume alone's, then in front the same
    __extern_cpp public uint4 fillings;
    __extern_cpp public float3 face;
}

// On CUDA the consumer's FKSurface, whose fields a native build folds to constants where its scene lacks their
// features
__target_intrinsic(cuda, "FKSurface")
__extern_cpp public struct Surface {
    __extern_cpp public float3 smooth_n;
    __extern_cpp public float3 geometry_n;
    __extern_cpp public float geometry_offset;
    __extern_cpp public Material material;
    __extern_cpp public bool skip;
    __extern_cpp public uint random_state;
    // Share of rays the surface stops, the rest pass straight through
    __extern_cpp public float coverage = 1.0f;
    // Volume behind the face: its medium and a varying one's material key, else UINT_MAX
    __extern_cpp public bool encloses = false;
    __extern_cpp public Medium volume;
    __extern_cpp public uint fills = UINT_MAX;
    // Fiber tangent, its length the table level + 1, 0 off hair
    __extern_cpp public float3 hair = float3(0.0f);
    // Its closures, Mix and Add Shaders flattened: the consumer's range (offset, count) of fkClosureMaterial and
    // fkClosureWeight, read for count >= 2; else its material alone
    __extern_cpp public uint closure_offset = 0u;
    __extern_cpp public uint closure_count = 0u;
    // Of a volume alone, no surface around it: its faces change the ray's second slot alone, the medium kept
    __extern_cpp public bool alone = false;
    // Where a bump or normal map turned smooth_n, the mesh's own smooth normal, else 0
#ifdef FK_HAIR
    __extern_cpp public float3 bump_n = float3(0.0f);
#endif
}

// Media on either side of the vertex and the segment reaching it, for its shadow rays
__extern_cpp public struct ShadowContext {
    __extern_cpp public float3 extinction_behind;
    __extern_cpp public float3 extinction_front;
    __extern_cpp public uint4 fillings;
    __extern_cpp public float3 side;
    __extern_cpp public uint depth;
    __extern_cpp public uint lobe;
    __extern_cpp public bool surface;
    __extern_cpp public float length;
    __extern_cpp public float width;
    __extern_cpp public Hit own;
    __extern_cpp public bool fiber;
}

// The consumer's own on WGSL; on CUDA its FKLight, named apart from the renderer's own types
__target_intrinsic(wgsl, "Light")
__target_intrinsic(cuda, "FKLight")
__extern_cpp public struct Light {
    __extern_cpp public float3 position;
    __extern_cpp public float is_area_light;
    __extern_cpp public float3 color;
    __extern_cpp public float intensity;
    __extern_cpp public float variance;
}

__extern_cpp public struct TreeSample {
    // Direction to the light point, radiance / PDF and PDF, 0 for point lights of no radius
    __extern_cpp public float3 dir;
    __extern_cpp public float3 radiance;
    __extern_cpp public float density;
    __extern_cpp public uint random_state;
    __extern_cpp public bool lamp;  // Not a surface
#ifdef FK_BDPT
    // The light point sampled and its emitter, noHit() for point lights of no radius
    __extern_cpp public float3 emitter_point;
    __extern_cpp public Hit emitter;
#endif
}

// Light sampling at the vertex the ray left, for MIS of the emission and the sky the ray meets: its light sampled over its
// normal's side or all around, as the walk's last, and its sky
public static const uint VERTEX_LIT = 1u;
public static const uint VERTEX_AROUND = 2u;
public static const uint VERTEX_LAST = 4u;
public static const uint VERTEX_SKY = 8u;
// The ray still the camera's, passed straight through all it met
public static const uint VERTEX_VIEWED = 16u;
// The ray passed a surface straight since, where some let shadow rays alone by (shadowlessUsed)
public static const uint VERTEX_PASSED = 32u;
// The ray mirrored in front of the face, its light in a light sample only where that competes (mirroredLobes)
public static const uint VERTEX_MIRRORED = 64u;
// Which rays bring a light that a shadow ray reached, by what stands between that shadow rays pass by and paths meet:
// both, where nothing does; shadow rays alone; or, past a glowing face of the light's own object, paths alone
static const uint MET_BY_BOTH = 0u;
static const uint MET_BY_SHADOWS = 1u;
static const uint MET_BY_PATHS = 2u;
__extern_cpp public struct NEEVertex {
    __extern_cpp public uint flags;
    __extern_cpp public float pdf;
    __extern_cpp public float3 origin;
    __extern_cpp public float3 smooth_n;
    // Its shadow rays start at origin + offset * smooth_n, offset negative through a translucent face
    __extern_cpp public float offset;
    public func has(flag: uint) -> bool { return (flags & flag) != 0u; }
}

__extern_cpp public struct SkySample {
    __extern_cpp public float3 dir;
    __extern_cpp public float3 radiance;
    __extern_cpp public float3 color;
    __extern_cpp public uint random_state;
}
#endif

#ifdef FK_BDPT
// A light vertex p seen from the camera for light tracing: the lens point, the near-plane start of the camera ray
// toward p, p's continuous raster position, the importance We over the whole image (0: p not seen) and the solid-angle
// density at p of the lens point
__extern_cpp public struct CameraSample {
    __extern_cpp public float3 origin;
    __extern_cpp public float3 start;
    __extern_cpp public float2 raster;
    __extern_cpp public float importance;
    __extern_cpp public float pdf;
}

// The camera's density of a ray: its lens point and the solid-angle density of its direction over the whole image
__extern_cpp public struct CameraPdf {
    __extern_cpp public float3 origin;
    __extern_cpp public float pdf_dir;
}
#endif

#ifdef FK_RESTIR_PASSES
__extern_cpp public struct ShiftJob {
    __extern_cpp public Domain dom;
    __extern_cpp public Reservoir r;
}
#endif

// The zero T, on CUDA the consumer's own type's
#define EMPTY(V, T, F, CUDA) [ForceInline] V T F() { __target_switch { case cuda: __intrinsic_asm CUDA; \
    default: return {}; } }
EMPTY(public, Selection, emptySelection, "Selection{}")

#ifdef FK_RESTIR
[ForceInline] Hit noHit() { return Hit(float2(0.0f), UINT_MAX, 0u, 0u, 0.0f); }

[ForceInline] public Hit reservoirHit(Reservoir r) {
    __target_switch {
    case cuda: __intrinsic_asm "fcptReservoirHit($0)";
    default: return Hit(asfloat(r.rc.zw), r.rc.x, r.rc.y, 0u, 0.0f);
    }
}
EMPTY(public, Reservoir, emptyReservoir, "Reservoir{}")
[ForceInline] public void withReservoirHit(inout Reservoir r, __constref Hit hit) {
    __target_switch {
    case cuda: __intrinsic_asm "fcptWithReservoirHit($0, $1)";
    default: r.rc = uint4(hit.instance_index, hit.triangle_index, asuint(hit.uv));
    }
}

[ForceInline] public bool fullTarget() {
    __target_switch {
    case wgsl: case glsl: return false;
    default: return true;
    }
}
[ForceInline] public bool coneUsed() { return fullTarget(); }

// Of a ray, to a host that asks (pathTold()): the clear surfaces its path has passed, the depth of vertex b without them,
// the same in a medium past vertex b (UINT_MAX the camera), and the ray's length at p from where it last scattered, else
// the length given; past 31 clear surfaces, all the count holds, more count as bounces. Macros, as calls would load what
// they read on every host
#define PASSED_CLEAR (scene.pathTold() ? extractBits(counts, BOUNCE_TRANSPARENT, 5u) : 0u)
#define TOLD_DEPTH(b) (scene.pathTold() ? b - PASSED_CLEAR : b)
#define MEDIUM_DEPTH(b) (scene.pathTold() ? b + 1u - PASSED_CLEAR : select(b, 0u, b == UINT_MAX))
#define TOLD_LENGTH(from, p, along) (scene.pathTold() ? distance(from, p) : along)

// Lobe the ray arriving at vertex b left by, LOBE_NONE for camera rays
func arrivalLobe(b: uint, prev_lobe: uint) -> uint {
    return select(LOBE_NONE, prev_lobe, b > 0u);
}

// A volume alone's face: the second slot alone, leaving into the volume alone around it
func mediumSides<S: IScene>(scene: S, surface: Surface, n: float3, medium: Medium, filling: uint2, dir: float3,
    hit: Hit) -> MediumSides {
    var sides: MediumSides = MediumSides(medium, medium, uint4(filling, filling), n);
    // Its face is a vertex as any other's, spending one of the path's bounces (LAST_VERTEX)
    if (surfaceEncloses(surface) && surface.alone) {
        // One slot: a volume alone entered inside another replaces it, the outer's medium dropped inside the inner
        sides.fillings.y = surfaceFills(surface);
        if (dot(dir, n) > 0.0f) sides.fillings.w = scene.outsideAlone(hit);
    } else if (surfaceEncloses(surface)) {
        sides.behind = surfaceVolume(surface);
        sides.fillings.x = surfaceFills(surface);
        if (dot(dir, n) > 0.0f) {
            sides.front = scene.outsideMedium(hit);
            sides.fillings.z = UINT_MAX;
        }
    }
    return sides;
}

// Whether a surface bounds glass absorbing by its material: closed (encloses), as a pane built as one plane has no way through it
[ForceInline] func absorbs<S: IScene>(scene: S, surface: Surface) -> bool {
    return absorptiveUsed() && !scene.mediaUsed() && surface.material.transmission > 0.0f && surface.encloses;
}
// Its extinction: beerLambert's sigma_a = -ln(absorption)
func glassExtinction(material: Material) -> float3 {
    return - log(max(material.absorption, float3(BIAS)));
}

func shadowContext<S: IScene>(scene: S, surface: Surface, turned: bool, extinction: float3, filling: uint2, dir: float3, depth: uint, lobe: uint, length: float, width: float, own: Hit, fiber: bool) -> ShadowContext {
    var context: ShadowContext = ShadowContext(extinction, extinction, uint4(filling, filling), surface.geometry_n, depth, lobe, true, length, width, own, fiber);
    if (surfaceEncloses(surface)) {
        let sides: MediumSides = mediumSides(scene, surface, select(surface.geometry_n, - surface.geometry_n, turned),
            Medium(float3(0.0f), extinction, 0.0f), filling, dir, own);
        context = ShadowContext(sides.behind.extinction, sides.front.extinction, sides.fillings, surface.geometry_n, depth, lobe, true, length, width, own, fiber);
        if (turned) {
            context = ShadowContext(sides.front.extinction, sides.behind.extinction, sides.fillings.zwxy, surface.geometry_n, depth, lobe, true, length, width, own, fiber);
        }
    }
    if (absorbs(scene, surface)) {
        context.extinction_behind = glassExtinction(surface.material);
        if (dot(dir, surface.geometry_n) > 0.0f) context.extinction_front = float3(0.0f);
    }
    return context;
}

// T(d) = exp(-extinction * d), free flight by channel c of probability 1 / 3, PDF_c(t) = scatter_c * exp(-scatter_c * t)
// PDF(t) = sum_c scatter_c * exp(-scatter_c * t) / 3, P(t > d) = sum_c exp(-scatter_c * d) / 3
// Unscattered: T(d) / P(t > d) = 3 * exp(-extinction * d) / sum_c exp(-scatter_c * d)
// Scattered at d: scatter * T(d) / PDF(d) = 3 * scatter * exp(-extinction * d) / sum_c scatter_c * exp(-scatter_c * d)
func flightWeight(scatter: float3, extinction: float3, distance: float, scatters: bool) -> float3 {
    let survived: float3 = exp(- scatter * distance);
    let passed: float3 = 3.0f * exp(- extinction * distance);
    return select(passed / (survived.x + survived.y + survived.z), scatter * passed / dot(scatter, survived), scatters);
}
// Unscattered so far of a flight, or of a shadow ray, whose P(t > d) = 1
func flightThrough(scatter: float3, extinction: float3, distance: float, passing: bool) -> float3 {
    return flightWeight(select(scatter, float3(0.0f), passing), extinction, distance, false);
}
// z = 1 - 2 * u uniform in [-1, 1], phi = 2 * PI * v
// => uniform on the sphere, PDF = 1 / (4 * PI)
func isotropic(random_state: uint) -> float3 {
    let uv: float2 = drawPair(random_state, NOISE_PHASE_1);
    let z: float = 1.0f - 2.0f * uv.x;
    let r: float = sqrt(max(1.0f - z * z, 0.0f));
    let angle: float = 2.0f * PI * uv.y;
    return float3(r * cos(angle), r * sin(angle), z);
}
// Henyey-Greenstein phase function, mu = cos(theta) between the ray before and after scattering
// p(mu) = (1 - g^2) / (4 * PI * (1 + g^2 - 2 * g * mu)^(3/2))
func phaseHG(g: float, mu: float) -> float {
    // g = 0 => p(mu) = 1 / (4 * PI)
    if (abs(g) < 1e-3f) {
        return 0.25f * INV_PI;
    }
    let x: float = 1.0f + g * g - 2.0f * g * mu;
    return (1.0f - g * g) * 0.25f * INV_PI / (x * sqrt(x));
}
// Sample Henyey-Greenstein phase function around dir
// PDF = p(mu)
func samplePhase(g: float, dir: float3, random_state: uint, out pdf: float) -> float3 {
    if (abs(g) < 1e-3f) {
        pdf = 0.25f * INV_PI;
        return isotropic(random_state);
    }
    let uv: float2 = drawPair(random_state, NOISE_PHASE_1);
    // CDF(mu) = 2 * PI * integral_-1^mu p(t) dt
    //         = (1 - g^2) / (2 * g) * (1 / sqrt(1 + g^2 - 2 * g * mu) - 1 / (1 + g))
    //
    // CDF(mu) = u
    // => square = sqrt(1 + g^2 - 2 * g * mu) = (1 - g^2) / (1 - g + 2 * g * u)
    // => mu = (1 + g^2 - square^2) / (2 * g)
    let square: float = (1.0f - g * g) / (1.0f - g + 2.0f * g * uv.x);
    let mu: float = clamp((1.0f + g * g - square * square) / (2.0f * g), -1.0f, 1.0f);
    let r: float = sqrt(max(1.0f - mu * mu, 0.0f));
    let angle: float = 2.0f * PI * uv.y;
    pdf = phaseHG(g, mu);
    return normalize(tangentToWorld(float3(r * cos(angle), mu, r * sin(angle)), dir));
}

// Inside a transmitting surface when arriving behind its face
func arrivesBehind(dir: float3, n: float3) -> bool {
    return dot(dir, n) > 0.0f;
}
#endif

[CudaDeviceExport] public func safeDivide(a: float3, b: float3) -> float3 {
    return select(a / b, float3(0.0f), b == float3(0.0f));
}

[CudaDeviceExport] public func resamplingTarget(f: float3) -> float { return rgb_to_greyscale(abs(f)); }

// Weighted reservoir sampling (Sec. 6.3): w_sum += w, candidate kept with probability w / w_sum
[CudaDeviceExport] public func offer(inout sel: Selection, candidate: Reservoir, weight: float3) {
    let w: float = resamplingTarget(weight);
    // Reject 0, NaN and infinite weights
    if (!(w > 0.0f && w < 3.0e38f)) {
        return;
    }
#ifdef FK_RESTIR
    // ReSTIR off: contributions summed
    if (sel.sums) {
        sel.color += weight;
        return;
    }
#endif
    sel.w_sum += w;
    sel.color += weight;
    let random_value: Random = pcg(sel.random_state);
    sel.random_state = random_value.state;
    if (random_value.value * sel.w_sum <= w) {
        sel.r = candidate;
    }
}

// shifted.f = f(y) * |J|
// => resampling weight = mis * f(y) * |J| * W, candidate f = f(y), jac *= |J|
[CudaDeviceExport] public func offerShifted(inout sel: Selection, r: Reservoir, shifted: Shift, mis: float) {
    var candidate: Reservoir = r;
    candidate.f = shifted.f / shifted.jac;
    candidate.jac = r.jac * shifted.jac;
    offer(sel, candidate, mis * shifted.f * r.w);
}

[CudaDeviceExport] public func finalize(sel: Selection, c: float) -> Reservoir {
    var r: Reservoir = sel.r;
    let p_hat: float = resamplingTarget(r.f);
    r.w = select(0.0f, sel.w_sum / p_hat, p_hat > 0.0f);
    r.c = c;
    return r;
}

[CudaDeviceExport] public func withEnd(r: Reservoir, end_type: uint, end: uint, f: float3) -> Reservoir {
    var candidate: Reservoir = r;
    candidate.path = insertBits(insertBits(r.path, end, PATH_END, 5u), end_type, PATH_TYPE, 3u);
    candidate.f = f;
    return candidate;
}


// Sign turning the normals toward the arriving ray, kept for transmitting surfaces
[CudaDeviceExport] public func facingSign(transmission: float, face: float3, direction: float3) -> float {
    return select(-1.0f, 1.0f, transmission > 0.0f || dot(face, direction) < 0.0f);
}

// n.v under which a smooth normal n leaning away from the view v is turned. Bumps of slope 0.3 seen at 7 degrees miss their
// relief's light by a mean factor of e^0.14 at 0.05 and up to half of the face's g.v alike, unturned by e^0.24
static const float LEAN_WIDTH = 0.05f;

// A smooth normal's turn t to the view, 1 where it stays, and its gradients by the normal and by the view
struct Lean {
    float turn;
    float3 by_n, by_v;
}

// A bump's normal n = a g + b, a = n.g > 0, b along the face g, that leans from a flat view v, which sees no such facet:
// taken as a g + t b (leaned), t = 2 c / w - 1 from 1 at c = w to -1 at c <= 0, c = n.v on the face's side of v, there
// n's mirror image about g, in between the face itself. w <= a g.v / 2 keeps it above v's horizon and a flat face's as it
// is. The same for n and g both turned round
func leanOf(n: float3, g: float3, v: float3) -> Lean {
    let side: float = select(-1.0f, 1.0f, dot(g, v) >= 0.0f);
    let a: float = dot(n, g);
    let g_v: float = side * dot(g, v);
    let c: float = side * dot(n, v);
    let w: float = min(LEAN_WIDTH, 0.5f * a * g_v);
    if (!(w > 0.0f && c < w)) return Lean(1.0f, float3(0.0f), float3(0.0f));
    if (c <= 0.0f) return Lean(-1.0f, float3(0.0f), float3(0.0f));
    // dt = 2 / w (dc - c / w dw), dw = 0 at the full width
    let narrowed: float = select(0.0f, 0.5f * c / w, w < LEAN_WIDTH);
    return Lean(2.0f * c / w - 1.0f, 2.0f / w * (side * v - narrowed * g_v * g),
        2.0f / w * side * (n - narrowed * a * g));
}

// a g + t b of x = a g + b, linear in x
func leaned(x: float3, g: float3, turn: float) -> float3 {
    return turn * x + (1.0f - turn) * dot(x, g) * g;
}

// The smooth normal a surface met along dir is shaded by, for a renderer's denoising guides too: an opaque face's toward
// the ray's side as the face; one leaning from the ray turned, but where light passes straight at IOR 1: shadow rays pass
// there about the surface's own. An opaque face's one into the face and from the ray becomes its opposite, by which the
// BSDF shades, so that lamps are sampled by it too
[CudaDeviceExport] public func facedNormal(smooth_n: float3, geometry_n: float3, transmission: float, ior: float, dir: float3)
    -> float3 {
    let facing: float = facingSign(transmission, geometry_n, dir);
    var n: float3 = smooth_n * facing;
    // Nowhere where n.v is LEAN_WIDTH or more on the face's side of v, as in nearly every hit: leanOf's turn is 1
    if (dot(n, dir) * select(1.0f, -1.0f, dot(geometry_n * facing, dir) <= 0.0f) >= LEAN_WIDTH) return n;
    let turn: float = leanOf(n, geometry_n * facing, - dir).turn;
    if (turn < 1.0f && !(transmission > 0.0f && ior == 1.0f)) n = normalize(leaned(n, geometry_n * facing, turn));
    return n * select(1.0f, -1.0f, !(transmission > 0.0f) && dot(n, dir) > 0.0f);
}

// Russian roulette: q = min(max(throughput) / density, 1)
[CudaDeviceExport] public func survivalProbability(throughput: float3, density: float) -> float {
    let importancy_factor: float3 = throughput / density;
    return clamp(max(importancy_factor.x, max(importancy_factor.y, importancy_factor.z)), 0.0f, 1.0f);
}

float interpolate(float a, float b, float t) {
    __target_switch {
    case wgsl: __intrinsic_asm "mix($0, $1, $2)";
    default: return a + (b - a) * t;
    }
}


// cos(max(0, a - b)) = cos_a * cos_b + sin_a * sin_b, 1 for a < b
[CudaDeviceExport] public func cosSubClamped(sin_a: float, cos_a: float, sin_b: float, cos_b: float) -> float {
    return select(cos_a * cos_b + sin_a * sin_b, 1.0f, cos_a > cos_b);
}
// sin = sqrt(1 - cos^2) on [0, PI]
[CudaDeviceExport] public func sine(c: float) -> float {
    return sqrt(max(1.0f - c * c, 0.0f));
}

// Importance of a node to p
// theta_x = max(0, theta_w - theta_o), theta_p = max(0, theta_x - theta_b)
// importance = phi * cos(theta_p) / max(d^2, |diagonal|^2 / 4) * cos(max(0, theta_i - theta_b)), 1 without normal
[CudaDeviceExport] public func importance(node: LightBounds, p: float3, normal: float3) -> float {
    let center: float3 = (node.low + node.high) * 0.5f;
    let diagonal: float3 = node.high - node.low;
    let diff: float3 = p - center;
    let d2: float = dot(diff, diff);
    let inv_d: float = rsqrt(max(d2, LEAST_NORMAL));
    let wi: float3 = diff * inv_d;
    let r2: float = dot(diagonal, diagonal) / 4.0f;
    let cos_theta_w: float = abs(dot(node.w, wi));
    let sin_theta_w: float = sine(cos_theta_w);
    let sin_theta_o: float = sine(node.cos_theta_o);
    // sin(theta_b) = r / d of the bounding sphere, all directions from inside it
    let cos_theta_b: float = select(sqrt(max(1.0f - r2 * (inv_d * inv_d), 0.0f)), -1.0f, d2 < r2);
    let sin_theta_b: float = select(sqrt(r2) * inv_d, 0.0f, d2 < r2);
    let cos_theta_x: float = cosSubClamped(sin_theta_w, cos_theta_w, sin_theta_o, node.cos_theta_o);
    let sin_theta_x: float = select(sin_theta_w * node.cos_theta_o - cos_theta_w * sin_theta_o, 0.0f, cos_theta_w > node.cos_theta_o);
    let cos_theta_p: float = cosSubClamped(sin_theta_x, cos_theta_x, sin_theta_b, cos_theta_b);
    // theta_p >= theta_e = PI / 2 => no light
    if (cos_theta_p <= 0.0f) {
        return 0.0f;
    }
    let cos_theta_i: float = - dot(wi, normal);
    var facing: float = 1.0f;
    if (dot(normal, normal) != 0.0f) facing = cosSubClamped(sine(cos_theta_i), cos_theta_i, sin_theta_b, cos_theta_b);
    return max(node.phi * cos_theta_p / max(d2, r2) * facing, 0.0f);
}

// Uniform point on the triangle: PDF_area = probability / area, area = |normal| / 2
// PDF = PDF_area * |toward|^2 / |cos| , |cos| = |dot(normal, toward)| / (|normal| * |toward|)
// => PDF = 2 * probability * |toward|^3 / |dot(normal, toward)|
[CudaDeviceExport] public func solidAngle(probability: float, normal: float3, toward: float3) -> float {
    let d2: float = dot(toward, toward);
    return 2.0f * probability * d2 * sqrt(d2) / abs(dot(normal, toward));
}

// One step down the light tree by the children's importance, pick rescaled
[CudaDeviceExport] public func pickChild(first: LightBounds, second: LightBounds, p: float3, normal: float3, inout pick: float, inout probability: float) -> uint {
    let shares: float2 = float2(importance(first, p, normal), importance(second, p, normal));
    if (shares.x == 0.0f && shares.y == 0.0f) {
        return 2u;
    }
    let total: float = shares.x + shares.y;
    let child: uint = uint(shares.y > 0.0f && pick * total >= shares.x);
    pick = min((pick * total - float(child) * shares.x) / select(shares.x, shares.y, child == 1u), 0.99999994f);
    probability *= select(shares.x, shares.y, child == 1u) / total;
    return child;
}

// Probability of one step down to child
[CudaDeviceExport] public func childShare(first: LightBounds, second: LightBounds, p: float3, normal: float3, child: uint) -> float {
    let shares: float2 = float2(importance(first, p, normal), importance(second, p, normal));
    let share: float = select(shares.x, shares.y, child == 1u);
    return select(0.0f, share / (shares.x + shares.y), share > 0.0f);
}

// w = a^2 / (a^2 + b^2) = 1 / (1 + (b / a)^2), the power heuristic
[CudaDeviceExport] public func powerHeuristic(a: float, b: float) -> float {
    return select(1.0f, 1.0f / (1.0f + (b / a) * (b / a)), b > 0.0f);
}

// Uniform over the cone the sphere subtends: PDF = 1 / (2 * PI * (1 - cos_theta_max)), 1 / (4 * PI) inside
[CudaDeviceExport] public func sphereDensity(center: float3, radius: float, p: float3) -> float {
    // sin^2(theta_max) = radius^2 / distance^2
    let sin2: float = radius * radius / dot(center - p, center - p);
    if (sin2 >= 1.0f) {
        return 0.25f / PI;
    }
    // 1 - cos_theta_max = sin^2 / (1 + cos_theta_max)
    // => PDF = (1 + cos_theta_max) / (2 * PI * sin^2)
    return (1.0f + sqrt(1.0f - sin2)) / (2.0f * PI * sin2);
}

// Uniform direction in the cone toward the sphere by solid angle
[CudaDeviceExport] public func sampleSphere(center: float3, radius: float, p: float3, u1: float, u2: float) -> float3 {
    let sin2: float = radius * radius / dot(center - p, center - p);
    // 1 - cos_theta = u1 * (1 - cos_theta_max) = u1 * sin^2 / (1 + cos_theta_max), 2 * u1 inside
    let one_minus_cos: float = select(u1 * sin2 / (1.0f + sqrt(max(1.0f - sin2, 0.0f))), 2.0f * u1, sin2 >= 1.0f);
    let sin_theta: float = sqrt(max(one_minus_cos * (2.0f - one_minus_cos), 0.0f));
    let phi: float = 2.0f * PI * u2;
    return tangentToWorld(float3(sin_theta * cos(phi), 1.0f - one_minus_cos, sin_theta * sin(phi)), normalize(center - p));
}

#ifdef FK_RESTIR
// Ray sphere intersection test.
func raySphere(center: float3, radius: float, ray: Ray, max_len: float) -> float {
    let L: float3 = center - ray.origin;
    let tca: float = dot(L, ray.unit_direction);
    let perp: float3 = L - tca * ray.unit_direction;
    let d2: float = dot(perp, perp);
    if (d2 > radius * radius) {
        return POW32;
    }

    let thc: float = sqrt(radius * radius - d2);
    let t0: float = tca - thc;
    let t1: float = tca + thc;

    if (t0 > BIAS && t0 < max_len) {
        return t0;
    }

    if (t1 > BIAS && t1 < max_len) {
        return t1;
    }

    return POW32;
}

// A soft lamp's disk facing p, Cycles' soft falloff: of its radius r at its centre c, its front -(a x b) toward p,
// a = r t, b = r (w x t) for w = normalize(c - p) and t perpendicular to it => a x b = r^2 w
[CudaDeviceExport] public func softDisk(c: float3, r: float, p: float3) -> float3x3 {
    let w: float3 = normalize(c - p);
    return float3x3(c, c + r * tangentToWorld(float3(1.0f, 0.0f, 0.0f), w),
        c + r * tangentToWorld(float3(0.0f, 0.0f, 1.0f), w));
}

// Distance along the ray to a light of half axes a, b, POW32 if missed: an area light's front within its rectangle,
// (u, v) in [-1, 1]^2, or its ellipse, u^2 + v^2 <= 1; a soft lamp's (a 0, a.w > 0) its disk facing the ray's origin,
// an ellipse; else its sphere
[CudaDeviceExport] public func rayLight(light: Light, a_row: float4, b_row: float4, ray: Ray, max_len: float) -> float {
    let a: float3 = a_row.xyz;
    let b: float3 = b_row.xyz;
    let to_light: float3 = light.position - ray.origin;
    let soft: bool = !(dot(a, a) > 0.0f) && a_row.w > 0.0f && light.variance > 0.0f;
    if (!(dot(a, a) > 0.0f) && !soft) {
        return raySphere(light.position, light.variance, ray, max_len);
    }
    var n: float3 = to_light;
    if (!soft) n = cross(a, b);
    let facing: float = dot(ray.unit_direction, n);
    if (!(facing > 0.0f)) {
        return POW32;
    }
    let t: float = dot(to_light, n) / facing;
    if (!(t > BIAS && t < max_len)) {
        return POW32;
    }
    let p: float3 = ray.origin + t * ray.unit_direction - light.position;
    if (soft) return select(POW32, t, dot(p, p) <= light.variance * light.variance);
    let uv: float2 = float2(dot(p, a) / dot(a, a), dot(p, b) / dot(b, b));
    return select(POW32, t, select(max(uv.x * uv.x, uv.y * uv.y), dot(uv, uv), a_row.w > 0.0f) <= 1.0f);
}

// Whether the material is a thin surface transmitting diffusely
func isTranslucent(material: Material) -> bool {
    return rgb_to_greyscale(material.translucent) > 0.0f;
}

[ForceInline] public bool coverageUsed() { return fullTarget(); }

// Straight through at IOR 1, emission and absorption kept
func passedStraight(inout surface: Surface) {
    var material: Material = {};
    material.albedo = float3(1.0f);
    material.emissive = surface.material.emissive;
    material.transmission = 1.0f;
    material.ior = 1.0f;
    material.absorption = surface.material.absorption;
    surface.material = material;
}

func uncovered(inout surface: Surface, u: float) {
    if (coverageUsed() && !(u < surfaceCoverage(surface))) passedStraight(surface);
}

// An opaque face's bumps, seen as the relief they stand for (facingRay)
func bumped(surface: Surface) -> bool {
    return any(surfaceBumpNormal(surface) != float3(0.0f)) && !(surface.material.transmission > 0.0f)
        && !isTranslucent(surface.material) && all(surfaceHair(surface) == float3(0.0f));
}

// A bump's matte ray that went into the face met the next bump, which scatters it evenly: mirrored by the face it would
// find a low lamp far more often than that bump is lit by it
func scatterBack(inout sampled: SampleBSDF, surface: Surface) {
    if (!bumped(surface) || sampled.lobe != LOBE_DIFFUSE) return;
    let u: Random = pcg(sampled.random_state);
    sampled.unit_direction = tangentToWorld(sampleCosWeightedHemisphere(u.value, pcg(u.state).value), surface.geometry_n);
}

// Opaque surfaces face the ray with both normals, the lift on its side of the face also where the smooth one is opposed;
// for a renderer's denoising guides too. Of a bump's normal n the view v sees x = n.v / (n.b b.v) of the area it takes of
// the mesh's own b, 0 to 2 for slopes up to the view's: n itself, drawn by x to 1, else its mirror image about b, which
// so gets the 1 - x beyond its own 1
[CudaDeviceExport] public func facingRay(inout surface: Surface, dir: float3) {
    if (fullTarget() && bumped(surface)) {
        let n: float3 = surface.smooth_n * facingSign(0.0f, surface.geometry_n, dir);
        let b: float3 = surfaceBumpNormal(surface) * select(-1.0f, 1.0f, dot(surfaceBumpNormal(surface), n) >= 0.0f);
        if (!(draw(surface.random_state, NOISE_HAIR_LOBE).value * dot(n, b) * max(- dot(b, dir), 0.0f) < - dot(n, dir))) {
            surface.smooth_n = 2.0f * dot(surface.smooth_n, b) * b - surface.smooth_n;
        }
    }
    let along: float = dot(surface.smooth_n, surface.geometry_n);
    surface.smooth_n = facedNormal(surface.smooth_n, surface.geometry_n, surface.material.transmission, surface.material.ior,
        dir);
    surface.geometry_n *= facingSign(surface.material.transmission, surface.geometry_n, dir);
    surface.geometry_offset *= select(1.0f, -1.0f, along * dot(surface.smooth_n, surface.geometry_n) < 0.0f);
}

func wrongSide(is_inside: bool, refracted: bool, dir: float3, geometry_n: float3) -> bool {
    return (is_inside == refracted) != (dot(dir, geometry_n) > 0.0f);
}

// A ray sampled to the wrong side of the face, mirrored back: but of a rough transmitting face what glass sent there, all
// of a refraction and meetAgain's share of a reflection, which meets the facets again about the face's normal, as glass
func turnToSide(inout sampled: SampleBSDF, in_dir: float3, smooth_n: float3, geometry_n: float3, material: Material,
    eta: float2, facets: Facets) {
    let far: bool = sampled.refracted;
    if (material.transmission > 0.0f && material.roughness > 0.0f && (sampled.lobe == LOBE_REFRACT
        || sampled.lobe == LOBE_REFLECT)) {
        var rest: float3;
        // One that rough glass's facets bounced on (bounceOn) is glass's as it is
        var onward: float4 = float4(sampled.throughput, 1.0f);
        if (sampled.pdf >= 0.0f) onward = meetAgain(in_dir, smooth_n, material, eta, facets, far, rest);
        // Drawn from here on by numbers of its own: by the first meeting's, the facet and the lobe that sent it there would
        // choose again
        let turn: Random = pcg(stream(sampled.random_state, STREAM_ONWARD));
        if (turn.value < onward.w) {
            var glass: Material = material;
            glass.metallic = 0.0f;
            glass.transmission = 1.0f;
            // A refraction meets the face again from its other side
            let again: SampleBSDF = sampleBSDF(sampled.unit_direction, geometry_n, glass, select(eta.x, eta.y, far),
                select(eta.y, eta.x, far), drawFacets(sampled.unit_direction, geometry_n, glass, turn.state),
                turn.state, float2(0.0f));
            sampled.unit_direction = again.unit_direction;
            sampled.refracted = again.refracted != far;
            sampled.throughput = onward.xyz * again.throughput;
            sampled.lobe = again.lobe;
            return;
        }
        // Metal's and the gloss's part, as an opaque face's
        sampled.throughput *= rest;
    }
    sampled.unit_direction -= 2.0f * dot(sampled.unit_direction, geometry_n) * geometry_n;
}

// The zero Surface
[ForceInline] func emptySurface() -> Surface {
    __target_switch { case wgsl: __intrinsic_asm "Surface()"; default: return Surface(); }
}
#define SURFACE_FIELD(T, field, F, none) [ForceInline] func F(surface: Surface) -> T { \
    __target_switch { case wgsl: return none; default: return surface.field; } }
SURFACE_FIELD(float, coverage, surfaceCoverage, 1.0f)  // coverage of a surface; on wgsl one without it
SURFACE_FIELD(bool, encloses, surfaceEncloses, false)  // encloses of a surface; on wgsl one without it
SURFACE_FIELD(Medium, volume, surfaceVolume, Medium())  // volume of a surface; on wgsl one without it
SURFACE_FIELD(uint, fills, surfaceFills, UINT_MAX)  // fills of a surface; on wgsl one without it
SURFACE_FIELD(float3, hair, surfaceHair, float3(0.0f))
#ifdef FK_HAIR
SURFACE_FIELD(float3, bump_n, surfaceBumpNormal, float3(0.0f))
#else
[ForceInline] func surfaceBumpNormal(surface: Surface) -> float3 { return float3(0.0f); }
#endif
SURFACE_FIELD(uint, closure_offset, surfaceClosureOffset, 0u)
SURFACE_FIELD(uint, closure_count, surfaceClosureCount, 0u)
#define SCENE_DECL(T, N, P, W, C, ...) public T N P;
#define SCENE_DECL_CUDA(T, N, P, C) public T N P;
#define SCENE_LIST_1(X, XB) \
    X(Hit, traverseInstanceBVH, \
        (Ray ray, bool consider_point_lights, float max_len, bool surface, Hit left, bool viewed), \
        "traverseInstanceBVH($0, $1, $2, $4)", "fcptTraverseInstanceBVH($0, $1, $2, $3, $4, $5)") \
    /* Shadow ray transmittance through media and occluders */ \
    X(float3, shadowTransmittanceIn, (Ray ray, float l, float3 extinction, uint2 filling, uint random_state, \
        uint depth, uint lobe, bool surface, float length, float width, Hit left, Hit light), \
        "shadowTransmittance($0, $1, $2)", "fcptShadowTransmittanceIn($0, $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)") \
    /* Hair's tables: a record texel by index, and a texel of baked sums by image at uv */ \
    X(float4, hairRecord, (uint index), "vec4<f32>(0.0)", "fcptHairRecord($0)") \
    X(float4, hairTexel, (uint image, float2 uv), "vec4<f32>(0.0)", "fcptHairTexel($0, $1)") \
    X(Surface, lightSurfaceAt, (Hit hit, float3 point, uint init_random_state, float3 dir, uint depth, float length), \
        "surfaceAt($0, $1, $2)", "fcptLightSurfaceAt($0, $1, $2, $3, $4, $5)") \
    /* A light triangle's emission at uv toward its front, or its back, for its mean */ \
    X(float3, lightEmission, (uint light, float2 uv, bool back), "lightEmission($0, $1, $2)", \
        "fcptLightEmission($0, $1, $2)") \
    /* passed: the clear surfaces before the hit; length: the ray's from where it last scattered (pathTold) */ \
    X(Surface, surfaceAtPath, (Hit hit, float3 origin, uint init_random_state, float width, uint depth, uint lobe, \
        float3 dir, float2 raster, uint passed, float length), "surfaceAt($0, $1, $2)", \
        "fcptSurfaceAtPath($0, $1, $2, $3, $4, $5, $6, $7, $8, $9)") \
    X(float, majorant, (uint filling), "0.0f", "fcptMajorant($0)") \
    XB(bool, varyingUsed, (), false, "fcptVaryingUsed()") \
    XB(bool, subsurfaceUsed, (), false, "fcptSubsurfaceUsed()") \
    XB(bool, hairUsed, (), false, "fcptHairUsed()") \
    XB(bool, dispersionUsed, (), dispersiveUsed(), "fcptDispersionUsed()") \
    XB(bool, lampsUsed, (), true, "fcptLampsUsed()") \
    XB(bool, cameraMediaUsed, (), true, "fcptCameraMediaUsed()") \
    XB(bool, mediaUsed, (), false, "fcptMediaUsed()") \
    XB(bool, shadowFirst, (), false, "fcptShadowFirst()") \
    /* Whether shadow rays pass some object by that paths meet, and MET_BY_* of a light's past the surface hit */ \
    XB(bool, shadowlessUsed, (), false, "fcptShadowlessUsed()") \
    X(uint, shadowless, (Hit hit, Hit light), "0u", "fcptShadowless($0, $1)") \
    XB(bool, worldReadsPath, (), false, "fcptWorldReadsPath()") \
    /* Whether an escape's lobe is flagged (LOBE_ESCAPE), for a renderer's denoising guides; */ \
    /* constant where it compiles */ \
    XB(bool, flagsEscapes, (), false, "fcptFlagsEscapes()") \
    /* Whether the film is transparent: a ray still the camera's (VERTEX_VIEWED) escaping meets no sky, but hands on */ \
    /* what came straight through all it met, its share of the pixel's sum, once a path and never by a replay: alpha */ \
    /* is 1 less that sum */ \
    XB(bool, filmClear, (), false, "fcptFilmClear()") \
    X(void, viewedSky, (float3 through), "", "fcptViewedSky($0)") \
    /* Whether a renderer sums apart the emission its camera sees, as Blender's Emission pass: of surfaces, lamps and */ \
    /* varying media a ray still the camera's (VERTEX_VIEWED) meets, its share of the pixel's sum, never by a replay */ \
    XB(bool, passUsed, (), false, "fcptPassUsed()") \
    X(void, viewedLight, (float3 light), "", "fcptViewedLight($0)") \
    /* Whether a material reads Ray Depth or Ray Length, told it without the clear surfaces a path passed */ \
    XB(bool, pathTold, (), false, "fcptPathTold()") \
    XB(bool, manifoldUsed, (), false, "fcptManifoldUsed()") \
    /* A surface as SMS's walks read it: without a path's side effects (denoising guides, closure slots) */ \
    /* as a ray arriving along dir over length sees it, 0 where its constants alone are read */ \
    X(Surface, manifoldSurfaceAt, (Hit hit, float3 origin, uint init_random_state, float3 dir, float length), "Surface()", \
        "fcptSurfaceAt($0, $1, $2, $3, $4)") \
    X(float3x3, worldNormals, (uint instance_index, uint triangle_index), "mat3x3<f32>()", \
        "fcptWorldNormals($0, $1)") \
    /* A caster's shading normal where its material maps or bumps it, shaded as a path arriving along a segment of */ \
    /* the length: its unit normal, then its derivatives along the hit's uv and the length; zero where unmapped, w not */ \
    /* read. Without the rounding of a bump's height differences: walks to one solution must end at one point */ \
    X(float4x4, manifoldNormal, (Hit hit, float length), "mat4x4<f32>()", "fcptManifoldNormal($0, $1)") \
    X(bool, isManifoldCaster, (Hit hit), "false", "fcptIsManifoldCaster($0)") \
    /* A caster's material: a solution is its first guess's alone, each on casters of the materials it met */ \
    X(uint, manifoldMaterial, (Hit hit), "0u", "fcptManifoldMaterial($0)") \
    X(Hit, sampleManifoldCaster, (float3 origin, float3 axis, float3 u), "Hit()", \
        "fcptSampleManifoldCaster($0, $1, $2)") \
    X(float3, manifoldSegment, (Ray ray, float l, inout float3 extinction, inout uint2 filling, uint random_state, \
        uint depth, uint lobe, bool surface, float length, float width, Hit left, Hit light), "vec3<f32>(1.0)", \
        "fcptManifoldSegment($0, $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)") \
    /* SMS at a vertex (manifoldSample), its one compiled copy: on CUDA a direct callable of the host's */ \
    X(float3, manifoldCallable, (ManifoldVertex v, uint seed, float3 throughput, float3 spectral_weight), \
        "vec3<f32>(0.0)", "fcptManifoldCallable($0, $1, $2, $3)") \
    X(Medium, outsideMedium, (Hit hit), "Medium()", "fcptOutsideMedium($0)") \
    /* Of a volume alone's face, the volume alone a ray leaving it enters, else UINT_MAX */ \
    X(uint, outsideAlone, (Hit hit), "0xFFFFFFFFu", "fcptOutsideAlone($0)") \
    /* Medium the camera is in, its varying material key and its volume alone's, each else UINT_MAX */ \
    X(Medium, cameraMedium, (float3 direction, float distance, out uint2 filling), "Medium()", \
        "fcptCameraMedium($0, $1, $2)") \
    X(Medium, mediumAt, (uint filling, float3 p, float3 dir, MediumRay ray, out float3 glow), "Medium()", \
        "fcptMediumAt($0, $1, $2, $3, $4)") \
    X(void, scattered, (float3 scatter, float3 extinction), "", "fcptScattered($0, $1)") \
    /* A varying medium's point p in units of its majorant cells, w their count per axis, 0 for none; a cell's */ \
    /* bound, ever above the extinction within it, its index x fastest */ \
    X(float4, majorantCells, (uint filling, float3 p), "vec4<f32>(0.0)", "fcptMajorantCells($0, $1)") \
    X(float, majorantCell, (uint filling, uint cell), "0.0", "fcptMajorantCell($0, $1)") \
    X(float3, hitPosition, (Hit hit), "hitPosition($0)", "fcptHitPosition($0)") \
    X(float3x3, worldTriangle, (uint instance_index, uint triangle_index), "worldTriangle($0, $1)", \
        "fcptWorldTriangle($0, $1)") \
    X(LightBounds, lightBounds, (uint n), "lightBounds($0)", "fcptLightBounds($0)") \
    X(uint4, lightNode, (uint n), "access_light_tree(4u + 4u * $0)", "fcptLightNode($0)") \
    X(uint, lightSecond, (uint n), "access_light_tree(3u + 4u * $0).w", "fcptLightSecond($0)") \
    X(uint, lightSlot, (Hit hit), "lightSlot($0)", "fcptLightSlot($0)") \
    X(uint4, lightTrail, (uint j), "access_light_tree(access_light_tree(0u).y + $0)", "fcptLightTrail($0)") \
    X(bool, slotLeaf, (uint n, uint j, uint4 trail_texel), "($2.z == $0)", "fcptSlotLeaf($0, $1)") \
    X(Light, light, (uint index), "lights[$0]", "fcptLight($0)") \
    X(uint, triangleOffset, (uint instance_index), "(instance_uint[$0 * INSTANCE_UINT_SIZE] / TRIANGLE_SIZE)", \
        "fcptTriangleOffset($0)") \
    X(float3, calculatePointLightContrib, (uint index, float3 dir, uint depth, uint lobe, float length), \
        "calculatePointLightContrib($0)", "fcptCalculatePointLightContrib($0, $1, $2, $3, $4)") \
    X(float3, env_map_sample, (float3 dir, uint depth, uint lobe), "env_map_sample($0)", \
        "fcptEnvMapSample($0, $1, $2)") \
    X(bool, zUp, (), "(false)", "(true)", __target_intrinsic(cpp, "(true)")) \
    X(bool, twoSided, (), "(false)", "(true)", __target_intrinsic(cpp, "(true)")) \
    X(float4, environmentCdf, (uint2 cell), "textureLoad(environment_cdf, $0, 0)", "fcptEnvironmentCdf($0)") \
    X(uint2, environmentCdfSize, (), "textureDimensions(environment_cdf)", "fcptEnvironmentCdfSize()") \
    X(uint2, environmentMapSize, (), "uniforms_uint.environment_map_size", "fcptEnvironmentMapSize()") \
    X(float3, ambient, (), "uniforms_float.ambient", "fcptAmbient()") \
    X(uint, maxBounces, (), "uniforms_uint.max_bounces", "fcptMaxBounces()")
#define SCENE_LIST_4(X, XC, XB) \
    X(uint2, renderSize, (), "uniforms_uint.render_size", "fcptRenderSize()") \
    X(uint, frame, (), "uniforms_uint.frame", "fcptFrame()") \
    X(int4, pairing, (int2 texel, uint t), "textureLoad(pairing, $0, $1, 0)", "fcptPairing($0, $1)") \
    X(uint4, reservoirPrevious, (int2 q, uint layer), "textureLoad(reservoir_prev, $0, $1, 0)", \
        "fcptReservoirPrevious($0, $1)") \
    X(Domain, previousDomain, (int2 q, uint seed), "previousDomain($0)", "fcptPreviousDomain($0, $1)") \
    X(uint, restirNeighbours, (), "uniforms_uint.restir_neighbours", "fcptRestirNeighbours()") \
    X(Reservoir, loadReservoirPrevious, (int2 q), "loadReservoir(reservoir_prev, $0)", \
        "fcptLoadReservoirPrevious($0)") \
    X(Reservoir, loadReservoirInitial, (int2 p), "loadReservoir(reservoir_initial, $0)", \
        "fcptLoadReservoirInitial($0)") \
    X(Reservoir, loadReservoirTemporal, (int2 p), "loadReservoir(reservoir_temp, $0)", \
        "fcptLoadReservoirTemporal($0)") \
    X(bool, storedDomainInitial, (int2 p, uint seed, out Domain dom), "storedDomain(reservoir_initial, $0, &$2)", \
        "fcptStoredDomainInitial($0, $1, $2)") \
    X(bool, storedDomainTemporal, (int2 p, uint seed, out Domain dom), "storedDomain(reservoir_temp, $0, &$2)", \
        "fcptStoredDomainTemporal($0, $1, $2)") \
    XB(bool, sceneUnchanged, (), false, "fcptSceneUnchanged()") \
    XB(bool, previousScenes, (), false, "fcptPreviousScenes()") \
    /* Whether the reservoirs this frame ends with are read again, by its next frame or another view */ \
    XB(bool, reservoirsKept, (), true, "fcptReservoirsKept()") \
    /* Whether a pool runs its initial paths, whose replays then end where it holds their walks */ \
    XB(bool, pools, (), false, "fcptPools()") \
    XC(Domain, centerDomain, (int2 p, bool previous), "fcptCenterDomain($0, $1)") \
    XC(void, storeTemporalNeighbor, (int2 p, int2 q), "fcptStoreTemporalNeighbor($0, $1)") \
    XC(int2, loadTemporalNeighbor, (int2 p), "fcptLoadTemporalNeighbor($0)") \
    XB(bool, temporalQueued, (), true, "fcptTemporalQueued()") \
    XC(Shift, shiftPrevious, (Domain dom, Reservoir r), "fcptShiftPrevious($0, $1)") \
    XC(Shift, walkCallable, (Domain dom, Reservoir r, bool replay, float scale, inout Selection sel), \
        "fcptWalk($0, $1, $2, $3, $4)") \
    X(float2, pixelOf, (float3 position, bool previous), "pixelOf($0, $1)", "fcptPixelOf($0, $1)") \
    X(bool, restirUsed, (), "(RESTIR_USED)", "fcptRestirUsed()") \
    X(float3, missed, (int2 p, Domain dom, float scale), "missed($0, $1, $2)", "fcptMissed($0, $1, $2)") \
    X(void, addColor, (int2 p, float4 color), "addColor($0, $1)", "fcptAddColor($0, $1)")
#define SCENE_WAVE(XC) \
    XC(void, waveSave, (uint path, WaveState s, uint key), "fcptWaveSave($0, $1, $2)") \
    XC(void, waveLoad, (uint path, out WaveState s), "fcptWaveLoad($0, $1)") \
    XC(void, waveSaveRestir, (uint path, WaveRestir s), "fcptWaveSaveRestir($0, $1)") \
    XC(void, waveLoadRestir, (uint path, out WaveRestir s), "fcptWaveLoadRestir($0, $1)") \
    XC(uint, waveKey, (Hit hit), "fcptWaveKey($0)")
#define SCENE_POOL(XC) \
    /* The path a slot holds, whether it holds one; and the pixel of the path it goes on with */ \
    XC(bool, poolLoad, (uint slot, out HeldPath held), "fcptPoolLoad($0, $1)") \
    XC(void, poolSave, (uint slot, HeldPath held, bool on), "fcptPoolSave($0, $1, $2)") \
    XC(void, poolPixel, (uint slot, uint pixel), "fcptPoolPixel($0, $1)")
#define SCENE_LIST_5(X) \
    X(uint, queueCountAdd, (uint bin, uint jobs), "atomicAdd(&shift_queue.counts[$0], $1)", \
        "fcptQueueCountAdd($0, $1)") \
    X(uint, queueCountLoad, (uint bin), "atomicLoad(&shift_queue.counts[$0])", "fcptQueueCountLoad($0)") \
    X(uint, queueCursorAdd, (uint bin, uint jobs), "atomicAdd(&shift_queue.cursors[$0], $1)", \
        "fcptQueueCursorAdd($0, $1)") \
    X(void, queueJobStore, (uint index, uint job), "shift_queue.jobs[$0] = $1", "fcptQueueJobStore($0, $1)") \
    X(void, queueDispatchStore, (uint x, uint y, uint z), "shift_queue.dispatch = array<u32, 3>($0, $1, $2)", \
        "fcptQueueDispatchStore($0, $1, $2)") \
    X(uint, queuedShifts, (uint index), "queued_shifts[$0]", "fcptQueuedShifts($0)") \
    X(bool, currentDomain, (int2 p, out Domain dom), "currentDomain($0, &$1)", "fcptCurrentDomain($0, $1)") \
    X(uint, samples, (), "uniforms_uint.samples", "fcptSamples()") \
    X(uint, restirDecorrelation, (), "uniforms_uint.restir_decorrelation", "fcptRestirDecorrelation()") \
    X(void, storeReservoirInitial, (int2 p, Reservoir r, Hit x1), \
        "storeReservoirInitial($0, $1, $2)", "fcptStoreReservoirInitial($0, $1, $2)") \
    X(void, storeReservoirTemporal, (int2 p, Reservoir r, Hit x1), "storeReservoirTemporal($0, $1, $2)", \
        "fcptStoreReservoirTemporal($0, $1, $2)") \
    X(void, storeReservoirPrevious, (int2 p, Reservoir r, Hit x1), "storeReservoirPrevious($0, $1, $2)", \
        "fcptStoreReservoirPrevious($0, $1, $2)") \
    X(void, storePreviousLayer, (int2 p, uint layer, uint4 value), "textureStore(reservoir_prev_out, $0, $1, $2)", \
        "fcptStorePreviousLayer($0, $1, $2)") \
    X(uint4, duplication, (int2 q), "textureLoad(duplication, $0, 0, 0)", "fcptDuplication($0)") \
    X(void, storeDuplication, (int2 p, uint4 value), "textureStore(duplication_out, $0, 0, $1)", \
        "fcptStoreDuplication($0, $1)") \
    X(uint4, temporalShift, (int2 p, uint layer), "textureLoad(temporal_shifts, $0, $1, 0)", \
        "fcptTemporalShift($0, $1)") \
    X(void, storeTemporalShift, (int2 p, uint layer, uint4 value), "textureStore(temporal_shifts_out, $0, $1, $2)", \
        "fcptStoreTemporalShift($0, $1, $2)") \
    X(uint4, shiftData, (int2 p, uint layer), "textureLoad(shift_data, $0, $1, 0)", "fcptShiftData($0, $1)") \
    X(void, storeShiftData, (int2 p, uint layer, uint4 value), "textureStore(shift_data_out, $0, $1, $2)", \
        "fcptStoreShiftData($0, $1, $2)") \
    X(uint4, reservoirTemporal, (int2 q, uint layer), "textureLoad(reservoir_temp, $0, $1, 0)", \
        "fcptReservoirTemporal($0, $1)")
#ifdef FK_BDPT
// The bidirectional walk's camera and film: light tracing's splat, the camera seen from a point, its ray densities,
// the sphere bounding the scene a light subpath from the sky or the sun starts on, and the starts' lights: the sun lamp
// (UINT_MAX none), the shares of light subpaths starting from the sky and from the sun (asuint), whether the scene has
// volumes (bit 0) and, past it, the light subpaths per sample asked (0: one per pixel); the light slot the rest
// start from by u, by power past the sun and soft lamps, and its share of them
#define SCENE_BDPT(X) \
    X(void, splat, (float2 raster, float3 value), "splat($0, $1)", "fcptSplat($0, $1)") \
    X(CameraSample, sampleCamera, (float3 p, float2 u), "sampleCamera($0, $1)", "fcptSampleCamera($0, $1)") \
    X(CameraPdf, cameraPdf, (float3 x0, float3 dir), "cameraPdf($0, $1)", "fcptCameraPdf($0, $1)") \
    X(float4, sceneSphere, (), "uniforms_float.scene_sphere", "fcptSceneSphere()") \
    X(uint4, bdptLights, (), "uniforms_uint.bdpt_lights", "fcptBdptLights()") \
    X(uint, bdptPick, (float u), "bdptPick($0)", "fcptBdptPick($0)") \
    X(float, bdptShare, (uint j), "bdptShare($0)", "fcptBdptShare($0)")
#endif
public interface IScene {
    SCENE_LIST_1(SCENE_DECL, SCENE_DECL)
    public uint bounceLimits();
    // Hair's baked far field: throughput, PDF and a sampled direction; none where FK_HAIR leaves hair out
    public SampleBSDF connectHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, float3 out_dir) {
#ifdef FK_HAIR
        return connectBakedHair(this, hair, albedo, tint, in_dir, out_dir);
#else
        return SampleBSDF();
#endif
    }
    public SampleBSDF sampleHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, uint random_state) {
#ifdef FK_HAIR
        return sampleBakedHair(this, hair, albedo, tint, in_dir, random_state);
#else
        return SampleBSDF();
#endif
    }
#ifdef FK_RESTIR_PASSES
    SCENE_LIST_4(SCENE_DECL, SCENE_DECL_CUDA, SCENE_DECL)
    public bool regenerates() { return false; }
    public uint takeItem() { return UINT_MAX; }
    public void storePathColor(uint item, float4 color) {}
    public Shift walkRegenCallable(Domain dom, Reservoir r, float scale, inout Selection sel) {
        return Shift(float3(0.0f), 0.0f);
    }
#ifdef FK_WAVE
    SCENE_WAVE(SCENE_DECL_CUDA)
#endif
#ifdef FK_POOL
    SCENE_POOL(SCENE_DECL_CUDA)
#endif
    SCENE_LIST_5(SCENE_DECL)
#ifdef FK_BDPT
    SCENE_BDPT(SCENE_DECL)
#endif
#endif
}

#define SCENE_HOOK(T, N, P, W, C, ...) __target_intrinsic(wgsl, W) __target_intrinsic(cuda, C) __VA_ARGS__ public T N P;
#define SCENE_CUDA(T, N, P, C) __target_intrinsic(cuda, C) public T N P;
#define SCENE_BOOL(T, N, P, W, C, ...) [ForceInline] __VA_ARGS__ public T N P { \
    __target_switch { case wgsl: return W; default: __intrinsic_asm C; } }
public struct HookScene : IScene {
    SCENE_LIST_1(SCENE_HOOK, SCENE_BOOL)
    // Limits by bounce kind, none on WGSL and GLSL, fkBounceLimits on the CPU
    public uint bounceLimits() {
        __target_switch {
        case cuda: __intrinsic_asm "fcptBounceLimits()";
        case cpp:
            __requirePrelude("static uint32_t fkBounceLimits = 0x1F7DF7DFu;\n");
            __intrinsic_asm "(fkBounceLimits)";
        default: return NO_BOUNCE_LIMITS;
        }
    }
#ifdef FK_CPU
    // The CPU tests' own hair: declared without a body, its intrinsic making Slang call the tests' C++ symbol
    __target_intrinsic(wgsl, "SampleBSDF()")
    override public SampleBSDF connectHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, float3 out_dir);
    __target_intrinsic(wgsl, "SampleBSDF()")
    override public SampleBSDF sampleHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, uint random_state);
#endif
#ifdef FK_RESTIR_PASSES
    SCENE_LIST_4(SCENE_HOOK, SCENE_CUDA, SCENE_BOOL)
    SCENE_BOOL(bool, regenerates, (), false, "fcptRegenerates()", override)
    __target_intrinsic(wgsl, "0xFFFFFFFFu")
    __target_intrinsic(cuda, "fcptTakeItem()")
    override public uint takeItem();
    __target_intrinsic(wgsl, "_ = $1")
    __target_intrinsic(cuda, "fcptStorePathColor($0, $1)")
    override public void storePathColor(uint item, float4 color);
    __target_intrinsic(cuda, "fcptWalkRegen($0, $1, $2, $3)")
    override public Shift walkRegenCallable(Domain dom, Reservoir r, float scale, inout Selection sel);
#ifdef FK_WAVE
    SCENE_WAVE(SCENE_CUDA)
#endif
#ifdef FK_POOL
    SCENE_POOL(SCENE_CUDA)
#endif
    SCENE_LIST_5(SCENE_HOOK)
#ifdef FK_BDPT
    SCENE_BDPT(SCENE_HOOK)
#endif
#endif
}

#define HOOK_EXPORT(N, P, R, ...) [CudaDeviceExport] public func N##_hook P -> R { \
    HookScene scene; return N(scene, __VA_ARGS__); }
#ifndef FK_CPU
[CudaDeviceExport]
#endif
public float random(inout uint state) {
    return float((state = hash(state)) >> 8) * (1.0f / 16777216.0f);
}
// Spectral tracking under the majorant, next real scattering, past distance for none
// PDF(along) = majorant * exp(-majorant * along) => along -= log(1 - u) / majorant
// P_scatter = mean / majorant, P_null = (majorant - mean) / majorant
// scattered: weight *= at.scatter / majorant / P_scatter => weight * at.scatter / mean
// null: weight *= (majorant - at.extinction) / majorant / P_null
//    => weight * (majorant - at.extinction) / (majorant - mean)
// passing: mean = 0, ratio tracking; absorbing alone: at.extinction - at.scatter
// glowed += weight * glow / majorant at each tentative collision
// materials.y, a volume alone's: added to the medium around it (materials.x's, else medium as it is); of two varying,
// under both majorants summed, scattering the one of the two by its mean share, weight * its scatter / its share, its g
// A constant medium around, of scatter s, extinction e, is not tracked: T(t) = exp(-e t) * T_alone(t), the ray's flight
// the shorter of its own, by a channel's scattering as scatterDistance draws, and the volume alone's tracked up to it,
// two draws apart, whose densities multiply, each weighed by its own:
//   passing d: PDF = sum_c exp(-s_c d) / 3 * PDF_alone(> d) => weight * 3 * exp(-e d) / sum_c exp(-s_c d)
//   its collision at t: PDF = sum_c s_c * exp(-s_c t) / 3 * PDF_alone(> t)
//     => weight * 3 * s * exp(-e t) / sum_c s_c * exp(-s_c t)
//   the volume alone's at t: it passed t, as passing d
// flightWeight's terms, each at most 3 as e >= s; shadow rays draw none, exp(-e d). The draws depend on the uniforms
// alone, not on the throughput, so a replay of the same uniforms meets the same collisions under the same PDF
float track<S: IScene>(S scene, inout Medium medium, uint2 materials, float3 origin, float3 direction, float distance,
    inout uint state, inout float3 weight, inout float3 glowed, MediumRay ray, bool passing = false,
    bool absorbing = false) {
    const uint material = materials.x;
    const bool alone = materials.y != UINT_MAX;
    const bool apart = material == UINT_MAX;  // The medium around constant
    float limit = distance, stored = 0;
    if (apart && !passing && any(medium.scatter > 0))
        limit = min(distance, scatterDistance(medium.scatter, 3 * random(state)));
    const float3 lost = medium.extinction - select(float3(0, 0, 0), medium.scatter, absorbing);
    if (material != UINT_MAX) stored = scene.majorant(material);
    float added = 0;  // The volume alone's majorant, added to the bound of each cell; stored negative, a constant one's
    if (alone) added = scene.majorant(materials.y);
    const bool varies = added > 0;  // A varying volume alone, which its own cells bound
    added = abs(added);
    const float majorant = abs(stored) + added;
    // majorant = extinction, every collision real: weight *= at.scatter / majorant, glowed += weight * glow / majorant
    // passing => weight *= exp(-majorant * distance)
    if (stored < 0 && !alone && !absorbing) {
        if (passing) {
            weight = weight * exp(-majorant * distance);
            return distance;
        }
        const float along = -log(1 - random(state)) / majorant;
        if (!(along < distance)) return along;
        float3 glow;
        const Medium at = scene.mediumAt(material, origin + direction * along, direction, ray, glow);
        glowed = glowed + weight * glow / majorant, weight = weight * at.scatter / majorant, medium = at;
        return along;
    }
    // Of a medium with majorant cells, each cell's own bound along the ray's walk through them (Amanatides-Woo), the
    // whole's past them; a free flight's optical depth carried across cells
    // In a medium of no key, a varying volume alone's cells; a constant one keeps its whole majorant, which each of its
    // cells would equal
    const uint keyed = select(select(UINT_MAX, materials.y, varies), material, material != UINT_MAX);
    float4 c = float4(0, 0, 0, 0), e = c;  // Of no key either (none alone in a medium of none), no cells asked
    if (keyed != UINT_MAX) {
        c = scene.majorantCells(keyed, origin);
        e = scene.majorantCells(keyed, origin + direction);
    }
    const float3 d = e.xyz - c.xyz, delta = abs(1 / d);
    const int n = int(c.w);
    const int3 step = int3(sign(d));
    int3 cell = clamp(int3(floor(c.xyz)), int3(0), int3(n - 1));
    float3 next = select(delta, (float3(cell) + float3(d > 0) - c.xyz) / d, d != 0);
    // A varying volume alone adds only inside its own box, its cells' [0, w]: a face of it a ray misses (one within
    // MARGIN of a vertex) leaves its slot set past the box, where it adds nothing
    float enter = 0, leave = 1e30f;
    if (alone) {
        const float4 a = scene.majorantCells(materials.y, origin);
        const float4 b = scene.majorantCells(materials.y, origin + direction);
        const float3 v = select(float3(1e-30f), b.xyz - a.xyz, b.xyz != a.xyz), lo = -a.xyz / v, hi = (a.w - a.xyz) / v;
        if (a.w > 0) enter = max(0.0f, max(min(lo.x, hi.x), max(min(lo.y, hi.y), min(lo.z, hi.z))));
        if (a.w > 0) leave = max(enter, min(max(lo.x, hi.x), min(max(lo.y, hi.y), max(lo.z, hi.z))));
    }
    // passing a constant volume alone: weight *= exp(-extinction * its length in the box), by channel, its majorant but
    // the largest of them (a volume's around, stored negative, is gray); exact at once where the medium around is
    // constant too, else that one tracked without it
    if (passing && alone && !varies && !absorbing) {
        const float from = min(enter, distance), to = min(leave, distance);
        float3 lone;
        weight = weight * exp(scene.mediumAt(materials.y, origin + direction * ((from + to) / 2), direction, ray,
            lone).extinction * (from - to));
        if (material == UINT_MAX || stored < 0) {
            weight = weight * exp(distance
                * select(float3(1, 1, 1) * stored, -medium.extinction, material == UINT_MAX));
            return distance;
        }
        enter = 0, leave = 0;
    }
    float along = 0;
    for (float depth = -log(1 - random(state));;) {
        const bool within = n > 0 && all(cell >= 0) && all(cell < n), adds = along >= enter && along < leave;
        const float first = min(next.x, min(next.y, next.z));
        // Each cell's bound, and the whole's past them, with the volume alone's majorant added inside its box
        float bound = abs(stored);
        if (within) bound = scene.majorantCell(keyed, uint((cell.z * n + cell.y) * n + cell.x));
        if (adds && !(within && apart)) bound += added;
        float end = select(select(1e30f, leave, along < leave), enter, along < enter);  // Where the bound changes
        if (within) end = min(end, first);
        if (end < 1e30f && !(bound * (max(end, along) - along) > depth)) {  // Through the cell or box, no collision
            depth -= bound * (max(end, along) - along), along = max(end, along);
            if (!(along < limit)) break;
            if (within && end == first)
                cell += select(int3(0), step, next == first), next += select(float3(0), delta, next == first);
            continue;
        }
        along += depth / bound;
        if (!(along < limit)) break;
        float3 glow = float3(0, 0, 0), lone = float3(0, 0, 0);
        Medium at = {}, part = {};
        if (material != UINT_MAX) at = scene.mediumAt(material, origin + direction * along, direction, ray, glow);
        if (alone && adds) part = scene.mediumAt(materials.y, origin + direction * along, direction, ray, lone);
        const float own = (at.scatter.x + at.scatter.y + at.scatter.z) / 3, theirs = (part.scatter.x + part.scatter.y
            + part.scatter.z) / 3;
        at.scatter = at.scatter + part.scatter;
        at.extinction = at.extinction + part.extinction;
        glow = weight * (glow + lone) / bound;
        if (apart) glow = glow * flightThrough(medium.scatter, lost, along, passing);
        glowed = glowed + glow;
        const float mean = select(own + theirs, 0.0f, passing);
        if (random(state) * bound < mean) {
            const bool chosen = random(state) * mean < theirs;  // The volume alone's scattering
            weight = weight * select(at.scatter - part.scatter, part.scatter, chosen) / select(own, theirs, chosen);
            // Its own medium alone, the volume alone summed anew each segment; scattered by the volume alone, its g,
            // which a medium of no key (materials.x unset) keeps to its next face
            if (!apart) medium = Medium(at.scatter - part.scatter, at.extinction - part.extinction, at.g);
            medium.g = select(medium.g, part.g, chosen);
            if (apart) weight = weight * flightThrough(medium.scatter, lost, along, false);
            return along;
        }
        weight = weight * (float3(1, 1, 1) * bound - at.extinction + select(float3(0, 0, 0), at.scatter, absorbing))
            / (bound - mean);
        if (passing && all(weight == float3(0, 0, 0))) return distance;  // Ratio tracking passes nothing past a weight of 0
        depth = -log(1 - random(state));
    }
    if (!apart) return along;
    if (limit < distance) weight = weight * flightWeight(medium.scatter, lost, limit, true);
    else weight = weight * flightThrough(medium.scatter, lost, distance, passing);
    return limit;
}
// T = exp(-extinction * (to - from)), absorbing alone exp(-(extinction - scatter) * (to - from))
// Varying: ratio tracking
public float3 passing<S: IScene>(S scene, Medium medium, uint2 material, float3 origin, float3 direction, float from,
    float to, inout uint state, MediumRay ray, bool absorbing = false) {
    float3 glowed = float3(0, 0, 0);
    return passing(scene, medium, material, origin, direction, from, to, state, ray, absorbing, glowed);
}
public float3 passing<S: IScene>(S scene, Medium medium, uint2 material, float3 origin, float3 direction, float from,
    float to, inout uint state, MediumRay ray, bool absorbing, inout float3 glowed) {
    if (!scene.mediaUsed() || !scene.varyingUsed() || all(material == UINT_MAX))
        return exp(select(medium.extinction * (from - to), (medium.scatter - medium.extinction) * (to - from),
            absorbing));
    float3 passed = float3(1, 1, 1);
    track(scene, medium, material, origin + direction * from, direction, to - from, state, passed, glowed, ray, true,
        absorbing);
    return passed;
}

// Shadow test from origin lifted along lift_n toward light_dir, short of its end (light, the hit it ends on, skipped):
// the light sample's, and bidirectional tracing's connections'
[ForceInline] func lightTransmittance<S: IScene>(scene: S, origin: float3, lift_n: float3, geometry_offset: float,
    light_dir: float3, context: ShadowContext, random_state: uint, light: Hit) -> float3 {
    let unit_light_dir: float3 = normalize(light_dir);
    var transmitted: float3 = float3(0.0f);
    // Compute quick exit criterion to potentially skip expensive shadow test
    if (!(dot(lift_n, unit_light_dir) < 0.0f)) {
        // Apply geometry offset
        let offset_target: float3 = origin + geometry_offset * lift_n;
        let light_ray: Ray = Ray(offset_target, unit_light_dir);
        // Medium on the side of the light
        let front: bool = dot(context.side, light_dir + geometry_offset * lift_n) > 0.0f;
        var left: Hit;
        if (context.fiber) left = context.own; else left = noHit();
        transmitted = scene.shadowTransmittanceIn(light_ray, shadowLength(light_dir),
            select(context.extinction_behind, context.extinction_front, front),
            select(context.fillings.xy, context.fillings.zw, front), random_state, context.depth, context.lobe,
            context.surface && !context.fiber, context.length, context.width, left, light);
    }
    return transmitted;
}

// MET_BY_* of a light, none for the sky, along ray at a length past which it lies: by every surface between that its
// shadow ray passes, met one by one as a path passes them, lamps and SMS's casters, whose light it weighs, left out
func metBy<S: IScene>(scene: S, ray: Ray, length: float, surface: bool, own: Hit, light: Hit) -> uint {
    var met: uint = MET_BY_BOTH;
    var from: Ray = ray;
    var rest: float = length;
    var off: bool = surface;
    var left: Hit = own;
    while (met != MET_BY_PATHS) {
        let hit: Hit = scene.traverseInstanceBVH(from, false, rest, off, left, false);
        if (hit.instance_index == UINT_MAX || !(hit.distance < rest)) {
            break;
        }
        if (hit.is_point_light == 0u && !(scene.manifoldUsed() && scene.isManifoldCaster(hit))) {
            met = max(met, scene.shadowless(hit, light));
        }
        from.origin += hit.distance * from.unit_direction;
        rest -= hit.distance;
        off = true;
        left = hit;
    }
    return met;
}

// A leaf's triangle, rectangle or ellipse about t[0], half axes t[1] - t[0] and t[2] - t[0]; a soft lamp's (shape 3)
// its disk facing p, sampled and weighed as an ellipse: emitting its radiance toward p, the pdf alone carrying the
// disk's cosine, as Cycles' (Ng = -D)
func lightShape<S: IScene>(scene: S, leaf: uint4, triangle_index: uint, shape: uint, p: float3) -> float3x3 {
    if (shape == 3u) {
        let light: Light = scene.light(leaf.y);
        return softDisk(light.position, light.variance, p);
    }
    return scene.worldTriangle(leaf.y, triangle_index);
}

// A light shape's point t[0] + uv.x * (t[1] - t[0]) + uv.y * (t[2] - t[0]) of random_uv, uv out: uniform on a
// triangle (shape 0), a rectangle (1), an ellipse or a soft disk (2, 3)
[ForceInline] func shapePoint(t: float3x3, shape: uint, random_uv: float2, out uv: float2) -> float3 {
    let side: float = sqrt(random_uv.x);
    uv = float2(side * (1.0f - random_uv.y), side * random_uv.y);
    if (shape == 1u) {
        uv = 2.0f * random_uv - float2(1.0f);
    } else if (shape >= 2u) {
        uv = side * float2(cos(2.0f * PI * random_uv.y), sin(2.0f * PI * random_uv.y));
    }
    return select(1.0f - uv.x - uv.y, 1.0f - side, shape == 0u) * t[0] + uv.x * t[1] + uv.y * t[2];
}

// Light sampling: a light picked by the light tree, P(light) the product of child shares down to it
// Triangle, a lamp's rectangle, ellipse or soft disk (leaf.w 1, 2, 3) about t[0]: uniform point,
// PDF = solidAngle(P(light))
// Sphere: uniform in its cone, PDF = P(light) * sphereDensity
// radiance = L * T / PDF; sided: light all around, origin lifted to the light's side of the face
[noinline] public func sampleLightTree<S: IScene>(scene: S, origin: float3, smooth_n: float3, geometry_n: float3, geometry_offset: float, sided: bool, init_random_state: uint
    , context: ShadowContext
    ) -> TreeSample {
    let random_pick: Random = draw(init_random_state, NOISE_LIGHT_PICK);
    // The point's draws, a sphere's or a triangle's, past the descent
    var sample: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f, init_random_state, false);
    let normal: float3 = select(smooth_n, float3(0.0f), sided);
    var lift_n: float3 = smooth_n;
    var start: float3 = origin + geometry_offset * lift_n;
    var pick: float = random_pick.value;
    var probability: float = 1.0f;
    var n: uint = 0u;
    var leaf: uint4 = scene.lightNode(0u);
    while (leaf.x == 0u) {
        let second: uint = scene.lightSecond(n);
        let child: uint = pickChild(scene.lightBounds(n + 1u), scene.lightBounds(second), origin, normal, pick, probability);
        // Left by its one end, not returned from: a GPU's threads, which leave after different steps, run on together
        if (child > 1u) {
            probability = 0.0f;
            break;
        }
        n = select(n + 1u, second, child == 1u);
        leaf = scene.lightNode(n);
    }
    if (probability == 0.0f || (n == 0u && !(importance(scene.lightBounds(0u), origin, normal) > 0.0f))) {
        return sample;
    }
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    sample.lamp = lamp;
    var shadow: float3;
    var emitter: Hit = noHit();
    var emitter_point: float3 = float3(0.0f);
    if (lamp && shape == 0u) {
        let light: Light = scene.light(leaf.y);
        // A sphere, which the face's plane may cut, drawn from the unlifted point and lifted to the side drawn
        if (sided) {
            lift_n = smooth_n * sign(dot(geometry_n, light.position - origin));
            start = origin + select(geometry_offset, 0.0f, light.variance > 0.0f) * lift_n;
        }
        if (light.variance == 0.0f) {
            // Delta light at the center: radiance / PDF = I / (d^2 * P(light))
            shadow = light.position - start;
            sample.dir = normalize(light.position - start);
            sample.radiance = light.color * light.intensity / (dot(light.position - start, light.position - start) * probability);
        } else {
            let random_uv: float2 = drawPair(init_random_state, NOISE_LIGHT_U);
            sample.dir = sampleSphere(light.position, light.variance, start, random_uv.x, random_uv.y);
            sample.density = probability * sphereDensity(light.position, light.variance, start);
            shadow = sample.dir * raySphere(light.position, light.variance, Ray(start, sample.dir), POW32);
            emitter = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);
            emitter_point = start + shadow;
            if (sided) lift_n = smooth_n * sign(dot(geometry_n, sample.dir));
        }
    } else {
        var triangle_index: uint = UINT_MAX;
        if (!lamp) {
            triangle_index = scene.triangleOffset(leaf.y) + leaf.z;
        }
        let t: float3x3 = lightShape(scene, leaf, triangle_index, shape, start);
        // Uniform point on the triangle: (1 - sqrt(u), sqrt(u) * (1 - v), sqrt(u) * v); about t[0] on a rectangle at
        // (2 * u - 1, 2 * v - 1), on an ellipse at sqrt(u) (cos, sin)(2 * PI * v)
        let random_uv: float2 = drawPair(init_random_state, NOISE_LIGHT_U);
        var uv: float2;
        let point: float3 = shapePoint(t, shape, random_uv, uv);
        let normal: float3 = cross(t[1] - t[0], t[2] - t[0]);
        if (lamp && !(dot(normal, point - origin) > 0.0f)) {
            return sample;
        }
        if (sided) {
            lift_n = smooth_n * sign(dot(geometry_n, point - origin));
            start = origin + geometry_offset * lift_n;
        } else if (!(dot(smooth_n, point - origin) > 0.0f)) {
            return sample;
        }
        emitter = Hit(uv, leaf.y, triangle_index, uint(lamp), 0.0f);
        emitter_point = point;
        sample.dir = normalize(point - start);
        sample.density = solidAngle(probability, normal * areaOver(shape), point - start);
        shadow = point - start;
    }
    let transmitted: float3 = lightTransmittance(scene, origin, lift_n, geometry_offset, shadow, context,
        init_random_state, emitter);
    if (emitter.instance_index != UINT_MAX && (!scene.shadowFirst() || !all(transmitted == float3(0.0f)))) {
        let surface: Surface = scene.lightSurfaceAt(emitter, emitter_point, init_random_state, sample.dir,
            context.depth, length(emitter_point - origin));
        sample.random_state = surface.random_state;
        sample.radiance = select(emitted(scene, surface.material.emissive, sample.dir, surface.smooth_n), float3(0.0f), surface.skip) / sample.density;
    }
    sample.radiance = select(sample.radiance * transmitted, float3(0.0f), all(transmitted == float3(0.0f)));
    if (scene.shadowlessUsed() && sample.density > 0.0f && any(sample.radiance != float3(0.0f))) {
        var own: Hit;
        if (context.fiber) own = context.own; else own = noHit();
        let met: uint = metBy(scene, Ray(origin + geometry_offset * lift_n, normalize(shadow)), shadowLength(shadow),
            context.surface && !context.fiber, own, emitter);
        // No path competes with it, as with a delta light's; or it is the paths' alone
        if (met == MET_BY_SHADOWS) sample.density = 0.0f;
        if (met == MET_BY_PATHS) sample.radiance = float3(0.0f);
    }
#ifdef FK_BDPT
    sample.emitter_point = emitter_point;
    sample.emitter = emitter;
#endif
    return sample;
}

func emitted<S: IScene>(scene: S, emissive: float3, dir: float3, n: float3) -> float3 {
    return select(emissive * max(sign(dot(- dir, n)), 0.0f), emissive, scene.twoSided());
}

// Light power: a triangle's mean emission over its area by stratified samples, its back's where its front emits
// nothing, as a portal's, at least a thousandth of emitted, so that the light tree still reaches it
public func meanEmission<S: IScene>(scene: S, light: uint, emitted: float) -> float {
    var state: uint = hash(light);
    var mean: float = 0.0f;
    for (var i: uint = 0u; i < LIGHT_SAMPLES; ++i) {
        let side: float = sqrt((float(i) + random(state)) / float(LIGHT_SAMPLES));
        let along: float = random(state);
        let uv: float2 = float2(side * (1.0f - along), side * along);
        var emission: float3 = scene.lightEmission(light, uv, false);
        if (!(emission.x + emission.y + emission.z > 0.0f)) {
            emission = scene.lightEmission(light, uv, true);
        }
        mean += max(emission.x + emission.y + emission.z, 0.0f) / float(LIGHT_SAMPLES);
    }
    return max(mean, emitted * 0.001f);
}
#ifndef FK_PASS_KERNELS
HOOK_EXPORT(meanEmission, (light: uint, emitted: float), float, light, emitted)
#endif

// PDF = solidAngle(P(light)) or P(light) * sphereDensity, P(light) the product of child shares down the trail
// of slot j; with no smooth_n, all around
public func lightPdf<S: IScene, let REGEN: bool>(scene: S, origin: float3, smooth_n: float3, start: float3, j: uint,
    light_point: float3) -> float {
    if (j == UINT_MAX) {
        return 0.0f;
    }
    let trail_texel: uint4 = scene.lightTrail(j);
    var trail: uint2 = trail_texel.xy;
    var probability: float = 1.0f;
    var n: uint = 0u;
    var leaf: uint4 = scene.lightNode(0u);
    while (leaf.x == 0u) {
        let second: uint = scene.lightSecond(n);
        probability *= childShare(scene.lightBounds(n + 1u), scene.lightBounds(second), origin, smooth_n, trail.x & 1u);
        n = select(n + 1u, second, (trail.x & 1u) == 1u);
        trail = uint2((trail.x >> 1u) | (trail.y << 31u), trail.y >> 1u);
        leaf = scene.lightNode(n);
    }
    if (!scene.slotLeaf(n, j, trail_texel) || !(importance(scene.lightBounds(n), origin, smooth_n) > 0.0f) || (dot(smooth_n, smooth_n) > 0.0f && !(dot(smooth_n, light_point - origin) > 0.0f))) {
        return 0.0f;
    }
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    if (lamp && shape == 0u) {
        let light: Light = scene.light(leaf.y);
        return probability * sphereDensity(light.position, light.variance, start);
    }
    var triangle_index: uint = UINT_MAX;
    if (!lamp) {
        triangle_index = scene.triangleOffset(leaf.y) + leaf.z;
    }
    let t: float3x3 = lightShape(scene, leaf, triangle_index, shape, start);
    return solidAngle(probability, cross(t[1] - t[0], t[2] - t[0]) * areaOver(shape), light_point - start);
}

// throughput * PDF_hair = f * cos, radiance = L / PDF_light
// w_light = PDF_light^2 / (PDF_light^2 + PDF_hair^2) = 1 / (1 + PDF_hair^2 / PDF_light^2)
// Delta lights or no competing sample: w_light = 1
func hairLight<S: IScene>(scene: S, surface: Surface, in_dir: float3, light: TreeSample, competing: bool) -> float3 {
    let l: SampleBSDF = scene.connectHair(surfaceHair(surface), surface.material.albedo, surface.material.specular_tint, in_dir, light.dir);
    return l.throughput * l.pdf / select(1.0f, 1.0f + l.pdf * l.pdf / (light.density * light.density), competing && light.density > 0.0f) * light.radiance;
}

// A light sample through a surface's closures, weighed against sampleClosures' one density as lightBSDF weighs each
// lobe's: f = sum_k w_k sum_i throughput_ki PDF_ki, times light.density^2 / (light.density^2 + density^2) competing
func closuresLight(in_dir: float3, light: TreeSample, surface: Surface, wavelength: float, competing: bool) -> float3 {
    let refracted: bool = dot(surface.geometry_n, - in_dir) * dot(surface.geometry_n, light.dir) <= 0.0f;
    var density: float;
    let f: float3 = closuresBSDF(in_dir, light.dir, surface.smooth_n, surfaceClosureOffset(surface), surfaceClosureCount(surface),
        wavelength, refracted, surface.random_state, density);
    let weigh: bool = competing && light.density != 0.0f;
    return f * light.radiance * select(1.0f, light.density * light.density / (light.density * light.density
        + density * density), weigh);
}

func lightBSDF(in_dir: float3, light: TreeSample, smooth_n: float3, geometry_n: float3, material: Material, eta_i: float, eta_o: float, competing: bool, facets: Facets, random_state: uint, skip_slot: uint = 6u) -> float3 {
    let refracted: bool = dot(geometry_n, - in_dir) * dot(geometry_n, light.dir) <= 0.0f;
    var throughputs: float3[6];
    var pdfs: float[6];
    BSDF(in_dir, light.dir, smooth_n, material, eta_i, eta_o, refracted, facets, throughputs, pdfs);
    if (skip_slot < 6u) pdfs[skip_slot] = 0.0f;
    let weigh: bool = competing && light.density != 0.0f;
    var f: float3 = lobeSum(throughputs, pdfs, light.density, weigh);
    if (roughGlass(material, eta_i, eta_o)) {
        f += glassToward(in_dir, light.dir, smooth_n, material, eta_i, eta_o, refracted, facets, random_state,
            select(1.0f, light.density, light.density > 0.0f), weigh, false);
    }
    return f * light.radiance;
}

// The BSDF of the material, or of its closures, that mirrorsBack: f = throughput * PDF per lobe, and the PDFs
func turningLobes(in_dir: float3, toward: float3, surface: Surface, material: Material, eta: float2, wavelength: float,
    facets: Facets, out terms: float3[6], out pdfs: float[6]) {
    terms = {};
    pdfs = {};
    if (fullTarget() && surfaceClosureCount(surface) >= 2u) {
        var density: float;
        closuresLobes<true, true>(in_dir, toward, surface.smooth_n, surfaceClosureOffset(surface),
            surfaceClosureCount(surface), wavelength, false, surface.random_state, terms, pdfs, density);
    } else if (mirrorsBack(material)) {
        BSDF(in_dir, toward, surface.smooth_n, material, eta.x, eta.y, false, facets, terms, pdfs);
        for (var i: uint = 0u; i < 6u; i++) terms[i] *= pdfs[i];
    }
}

// What bounces sent behind an opaque face and turned in front of it bring from dir, f = throughput * PDF, per lobe, and
// the density each is weighed by, a mix's one for all: mirrored ones by dir's mirror image, a bump's matte ones evenly
// about the face (scatterBack), the (1 - n.g) / 2 of them that go behind, whose throughput is that of one drawn there
[noinline] func mirroredLobes(in_dir: float3, dir: float3, surface: Surface, material: Material, eta: float2,
    wavelength: float, facets: Facets, out terms: float3[6], out pdfs: float[6]) {
    let n: float3 = surface.smooth_n;
    let g: float3 = surface.geometry_n;
    terms = {};
    pdfs = {};
    if (!(dot(g, in_dir) * dot(g, dir) < 0.0f)) return;
    let behind: float3 = reflect(dir, g);
    if (dot(n, in_dir) * dot(n, behind) < 0.0f) {
        turningLobes(in_dir, behind, surface, material, eta, wavelength, facets, terms, pdfs);
    }
    let along: float = dot(n, g);
    if (fullTarget() && bumped(surface) && along < 1.0f - 1e-6f) {
        // Cosine-weighted about n and behind g: a disk's points moved along g's tilt to between its rim and g's horizon
        let u: Random = pcg(stream(surface.random_state, STREAM_BEHIND));
        let disk: float3 = sampleCosWeightedHemisphere(u.value, pcg(u.state).value);
        let tilt: float3 = normalize(g - along * n);
        let rim: float = sqrt(max(1.0f - disk.z * disk.z, 0.0f));
        let x: float = -0.5f * ((1.0f + along) * rim + (1.0f - along) * disk.x);
        let drawn: float3 = x * tilt + disk.z * cross(n, tilt) + sqrt(max(rim * rim - x * x, 0.0f)) * n;
        var matte: float3[6]; var matte_pdfs: float[6];
        turningLobes(in_dir, drawn, surface, material, eta, wavelength, facets, matte, matte_pdfs);
        let turned: float = 0.5f * (1.0f - along) * abs(dot(g, dir)) / max(dot(n, drawn), LEAST_NORMAL);
        terms[0] = matte[0] * turned;
        pdfs[0] = matte_pdfs[0] * turned;
    }
    if (fullTarget() && surfaceClosureCount(surface) >= 2u) {
        let density: float = pdfs[0] + pdfs[1] + pdfs[2] + pdfs[3] + pdfs[4] + pdfs[5];
        for (var i: uint = 0u; i < 6u; i++) pdfs[i] = select(0.0f, density, pdfs[i] > 0.0f);
    }
}

// A light sample's share, weighed as lightBSDF's, of the light mirroredLobes' bounces bring: only of a light of some
// size, which they meet
func mirroredLight(in_dir: float3, light: TreeSample, surface: Surface, material: Material, eta: float2,
    wavelength: float, facets: Facets) -> float3 {
    var f: float3 = float3(0.0f);
    if (!(light.density > 0.0f)) return f;
    var terms: float3[6]; var pdfs: float[6];
    mirroredLobes(in_dir, light.dir, surface, material, eta, wavelength, facets, terms, pdfs);
    for (var i: uint = 0u; i < 6u; i++) {
        let ratio: float = pdfs[i] / light.density;
        if (pdfs[i] > 0.0f) f += terms[i] / (1.0f + ratio * ratio);
    }
    return f * light.radiance;
}

func environmentMapped<S: IScene>(scene: S) -> bool {
    return all(scene.environmentCdfSize() > 1u) && all(scene.environmentMapSize() > 1u);
}

// p = p(row) * p(column | row), PDF_st = p * size.x * size.y
// dw = 2 * PI^2 * sin(theta) ds dt, sin(theta) = length(f.xz)
// => PDF = p * size.x * size.y / (2 * PI^2 * sin(theta))
func environmentPdf<S: IScene>(scene: S, dir: float3) -> float {
    let size: uint2 = scene.environmentCdfSize() - uint2(1u, 0u);
    let f: float3 = skyFrame(scene, dir);
    let st: float2 = float2(atan2(- f.z, - f.x) / (2.0f * PI) + 0.5f, acos(clamp(f.y, -1.0f, 1.0f)) / PI);
    let cell: uint2 = min(uint2(st * float2(size)), size - 1u);
    let p: float = scene.environmentCdf(cell).y * scene.environmentCdf(uint2(size.x, cell.y)).y;
    return p * float(size.x * size.y) / (2.0f * PI * PI * length(f.xz));
}

// The environment's y up of dir, its own inverse: z up f = (-dir.x, dir.z, dir.y)
func skyFrame<S: IScene>(scene: S, dir: float3) -> float3 {
    return select(dir, float3(- dir.x, dir.z, dir.y), scene.zUp());
}

// First entry of a row or of the marginal column of the environment CDF exceeding u
func searchCDF<S: IScene>(scene: S, start: uint2, step: uint2, count: uint, u: float) -> uint {
    var low: uint = 0u;
    var high: uint = count - 1u;
    while (low < high) {
        let middle: uint = (low + high) / 2u;
        if (scene.environmentCdf(start + step * middle).x > u) {
            high = middle;
        } else {
            low = middle + 1u;
        }
    }
    return low;
}

[noinline] func skyRadiance<S: IScene>(scene: S, origin: float3, surface: Surface, is_inside: bool, dir: float3
    , context: ShadowContext, random_state: uint
    ) -> float3 {
    let inside: bool = is_inside != wrongSide(is_inside, false, dir, surface.geometry_n);
    let ray: Ray = Ray(origin + surface.geometry_offset * select(surface.smooth_n, - surface.smooth_n, inside), dir);
    let front: bool = dot(context.side, dir) > 0.0f;
    let transmitted: float3 = scene.shadowTransmittanceIn(ray, POW32,
        select(context.extinction_behind, context.extinction_front, front),
        select(context.fillings.xy, context.fillings.zw, front), random_state, context.depth, context.lobe,
        context.surface && !context.fiber, context.length, context.width, noHit(), noHit());
    // The world shaded only where its light gets through
    if (scene.worldReadsPath() || all(transmitted == float3(0.0f))) {
        return transmitted;
    }
    return scene.env_map_sample(dir, 0u, LOBE_NONE) * transmitted;
}

// Whether the sky's light sample toward dir passes a surface by that a path would meet
func skyPassed<S: IScene>(scene: S, origin: float3, surface: Surface, is_inside: bool, dir: float3) -> bool {
    let inside: bool = is_inside != wrongSide(is_inside, false, dir, surface.geometry_n);
    let start: float3 = origin + surface.geometry_offset * select(surface.smooth_n, - surface.smooth_n, inside);
    return metBy(scene, Ray(start, dir), POW32, true, noHit(), noHit()) != MET_BY_BOTH;
}

// SKIP: the BSDF slot of the caster lobe SMS takes, none (6) where SMS is off; a constant, so that a walk without SMS
// compiles skySeen as it was
func skySeen<S: IScene, let SKIP: uint = 6u>(scene: S, in_dir: float3, dir: float3, surface: Surface, wavelength: float,
    eta: float2, is_inside: bool, facets: Facets, pdf: float, competing: bool, depth: uint) -> float3 {
    if (fullTarget() && surfaceClosureCount(surface) >= 2u) {
        return closuresSky(scene, in_dir, dir, surface.smooth_n, surface.geometry_n, surfaceClosureOffset(surface),
            surfaceClosureCount(surface), wavelength, is_inside, surface.random_state, pdf, competing, depth);
    }
    // The material at the path's wavelength, before the shadow ray
    let material: Material = pathMaterial(surface.material, wavelength);
    var terms: float3[6];
    var pdfs: float[6];
    let seen: float3 = skyLobes(in_dir, dir, surface, material, eta, is_inside, facets, pdf, competing, terms, pdfs,
        SKIP);
    // Where the world reads Light Path, the world as each lobe's ray sees it, before the shadow ray
    if (scene.worldReadsPath() && !all(seen == float3(0.0f))) {
        return skyColor(scene, dir, terms, pdfs, depth);
    }
    return seen;
}

// skySeen past SMS's caster slot skip_slot (1 or 2; 6 none), each slot its own constant
[ForceInline]
func skySeenPast<S: IScene>(scene: S, in_dir: float3, dir: float3, surface: Surface, wavelength: float, eta: float2,
    is_inside: bool, facets: Facets, pdf: float, competing: bool, depth: uint, skip_slot: uint) -> float3 {
    if (scene.manifoldUsed() && skip_slot == 1u) {
        return skySeen<S, 1u>(scene, in_dir, dir, surface, wavelength, eta, is_inside, facets, pdf, competing, depth);
    }
    if (scene.manifoldUsed() && skip_slot == 2u) {
        return skySeen<S, 2u>(scene, in_dir, dir, surface, wavelength, eta, is_inside, facets, pdf, competing, depth);
    }
    return skySeen<S, 6u>(scene, in_dir, dir, surface, wavelength, eta, is_inside, facets, pdf, competing, depth);
}

func sampleSky<S: IScene>(scene: S, ray: Ray, surface: Surface, wavelength: float, eta: float2, is_inside: bool,
    init_random_state: uint, facets: Facets, competing: bool
    , context: ShadowContext, skip_slot: uint = 6u
    ) -> SkySample {
    let dir: float3 = skyDirection(scene, init_random_state);
    let pdf: float = environmentPdf(scene, dir);
    var seen: float3 = float3(0.0f);
    if (pdf > 0.0f) {
        seen = skySeenPast(scene, ray.unit_direction, dir, surface, wavelength, eta, is_inside, facets, pdf, competing,
            context.depth, skip_slot);
        if (competing) {
            seen += mirroredSky(scene, ray.unit_direction, dir, surface, wavelength, eta, facets, pdf, context.depth);
        }
    }
    if (all(seen == float3(0.0f))) {
        return SkySample(dir, float3(0.0f), float3(0.0f), init_random_state);
    }
    let radiance: float3 = skyRadiance(scene, ray.origin, surface, is_inside, dir
        , context, init_random_state
        );
    if (scene.shadowlessUsed() && competing && any(radiance != float3(0.0f))
        && skyPassed(scene, ray.origin, surface, is_inside, dir)) {
        seen = skySeenPast(scene, ray.unit_direction, dir, surface, wavelength, eta, is_inside, facets, pdf, false,
            context.depth, skip_slot);
    }
    return SkySample(dir, radiance, seen * radiance, init_random_state);
}

// A direction by the environment's CDF: its row by the marginal, its column by the row's, uniform in the cell
[ForceInline] func skyDirection<S: IScene>(scene: S, init_random_state: uint) -> float3 {
    let size: uint2 = scene.environmentCdfSize() - uint2(1u, 0u);
    let random_cell: float2 = drawPair(init_random_state, NOISE_SKY_ROW);
    let random_uv: float2 = drawPair(init_random_state, NOISE_SKY_U);
    let row: uint = searchCDF(scene, uint2(size.x, 0u), uint2(0u, 1u), size.y, random_cell.x);
    let column: uint = searchCDF(scene, uint2(0u, row), uint2(1u, 0u), size.x, random_cell.y);
    let angles: float2 = (float2(float(column), float(row)) + random_uv) / float2(size) * float2(2.0f * PI, PI);
    return skyFrame(scene, float3(sin(angles.y) * cos(angles.x), cos(angles.y), sin(angles.y) * sin(angles.x)));
}

// Per lobe against the BSDF sampled escape of PDF pdf: w_balance = pdf / (pdf + PDF_lobe)
// => throughput * PDF_lobe / pdf * w_balance = throughput * PDF_lobe / (PDF_lobe + pdf); w_balance = 1 where no escape
// competes (the last vertex, whose BSDF ray is not traced)
// Each lobe reached toward dir by its term in terms, their sum returned
func skyLobes(in_dir: float3, dir: float3, surface: Surface, material: Material, eta: float2, is_inside: bool,
    facets: Facets, pdf: float, competing: bool, out terms: float3[6], out pdfs: float[6], skip_slot: uint = 6u) -> float3 {
    let refracted: bool = wrongSide(is_inside, false, dir, surface.geometry_n);
    BSDF(in_dir, dir, surface.smooth_n, material, eta.x, eta.y, refracted, facets, terms, pdfs);
    if (skip_slot < 6u) {
        terms[skip_slot] = float3(0.0f);
        pdfs[skip_slot] = 0.0f;
    }
    var f: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) {
            terms[i] = terms[i] * pdfs[i] / (select(0.0f, pdfs[i], competing) + pdf);
            f += terms[i];
        }
    }
    if (roughGlass(material, eta.x, eta.y)) {
        // What its facets bounce on, as leaving by the lobe of that side
        let more: float3 = glassToward(in_dir, dir, surface.smooth_n, material, eta.x, eta.y, refracted, facets,
            surface.random_state, pdf, competing, true);
        let slot: uint = select(2u, 1u, refracted);
        terms[slot] = select(float3(0.0f), terms[slot], pdfs[slot] > 0.0f) + more;
        pdfs[slot] = max(pdfs[slot], LEAST_NORMAL);
        f += more;
    }
    return f;
}

// Sky NEE through a surface's closures: weighted BSDF / (mixture density + pdf), matching escapeWeight & skyColor
[noinline] func closuresSky<S: IScene>(scene: S, in_dir: float3, dir: float3, smooth_n: float3, geometry_n: float3,
    offset: uint, count: uint, wavelength: float, is_inside: bool, random_state: uint, pdf: float, competing: bool,
    depth: uint) -> float3 {
    var terms: float3[6];
    var pdfs: float[6];
    var density: float;
    closuresLobes(in_dir, dir, smooth_n, offset, count, wavelength, wrongSide(is_inside, false, dir, geometry_n),
        random_state, terms, pdfs, density);
    var f: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) {
            terms[i] /= select(0.0f, density, competing) + pdf;
            f += terms[i];
        }
    }
    if (scene.worldReadsPath() && !all(f == float3(0.0f))) {
        return skyColor(scene, dir, terms, pdfs, depth);
    }
    return f;
}

// skyLobes' sum with the world toward dir as the ray leaving by each lobe at depth sees it; a call of its own on every
// target, so the sky sample's own code stays main's
[noinline] func skyColor<S: IScene>(scene: S, dir: float3, terms: float3[6], pdfs: float[6], depth: uint) -> float3 {
    // skyLobes' balance heuristic, lobe by lobe, at the path's wavelength
    // The world toward dir as the ray leaving by each lobe reached at depth sees it, the same for every lobe where the
    // world doesn't read Light Path
    var color: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f && any(terms[i] != float3(0.0f))) {
            color += terms[i] * scene.env_map_sample(dir, depth,
                select(select(select(i, LOBE_COAT, i == 5u), LOBE_TOON, i == 4u), LOBE_SHEEN_VELVET, i == 3u));
        }
    }
    return color;
}

// The sky's light sample of PDF pdf toward dir's share of the light mirroredLobes' bounces bring, weighed as skyLobes'
func mirroredSky<S: IScene>(scene: S, in_dir: float3, dir: float3, surface: Surface, wavelength: float, eta: float2,
    facets: Facets, pdf: float, depth: uint) -> float3 {
    var terms: float3[6]; var pdfs: float[6]; var f: float3 = float3(0.0f);
    mirroredLobes(in_dir, dir, surface, pathMaterial(surface.material, wavelength), eta, wavelength, facets, terms,
        pdfs);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) terms[i] /= pdfs[i] + pdf;
        f += terms[i];
    }
    if (scene.worldReadsPath() && !all(f == float3(0.0f))) return skyColor(scene, dir, terms, pdfs, depth);
    return f;
}

// w = PDF_lobe / (PDF_lobe + PDF_env), 1 for delta lobes and without environment sampling
func escapeWeight<S: IScene>(scene: S, pdf: float, dir: float3) -> float {
    if (pdf <= 0.0f || !environmentMapped(scene)) {
        return 1.0f;
    }
    return pdf / (pdf + environmentPdf(scene, dir));
}

[noinline] func environment<S: IScene>(scene: S, dir: float3
    , depth: uint, lobe: uint
    ) -> float3 {
    if (all(scene.environmentMapSize() > 1u)) {
        return scene.env_map_sample(dir, depth, lobe);
    }
    // If no environment map is present, use ambient color
    return scene.ambient();
}

// Whether the sky an escape toward dir meets after vertex b is lit
[noinline] func skyLit<S: IScene>(scene: S, dir: float3, b: uint, lobe: uint) -> bool {
    return any(environment(scene, dir
        , b, lobe | select(scene.flagsEscapes(), LOBE_ESCAPE, 0u)
        ) != float3(0.0f));
}

uint extractBits(uint e, uint offset, uint count) {
    __target_switch {
    case wgsl: __intrinsic_asm "extractBits($0, $1, $2)";
    default: return (e >> offset) & ((1u << count) - 1u);
    }
}

[CudaDeviceExport] public func counted(counts: uint, kind: uint) -> uint {
    return counts + select(0u, 1u << kind, extractBits(counts, kind, 5u) < 31u);
}

[CudaDeviceExport] public func withinLimits(counts: uint, limits: uint) -> bool {
    return (((limits | BOUNCE_GUARDS) - (counts & ~BOUNCE_GUARDS)) & BOUNCE_GUARDS) == BOUNCE_GUARDS;
}

[CudaDeviceExport] public func taken(counts: uint, kind: uint) -> uint {
    return counted(counts & ~BOUNCE_GUARDS, kind) | 32u << kind;
}

[CudaDeviceExport] public func suffixBounces(counts: uint, before: uint, escaped: bool) -> uint {
    let last: uint = select(0u, (counts & BOUNCE_GUARDS) >> 5u, escaped);
    let suffix: uint = (counts & ~BOUNCE_GUARDS) - last - before;
    return insertBits(suffix, extractBits(before, BOUNCE_TRANSPARENT, 5u), BOUNCE_TRANSPARENT, 5u);
}

[CudaDeviceExport] public func suffixWithin(counts: uint, suffix: uint, limits: uint) -> bool {
    let kinds: uint = insertBits(suffix, 0u, BOUNCE_TRANSPARENT, 5u);
    let left: uint = (limits | BOUNCE_GUARDS) - (counts & ~BOUNCE_GUARDS) - kinds;
    return extractBits(counts, BOUNCE_TRANSPARENT, 5u) == extractBits(suffix, BOUNCE_TRANSPARENT, 5u)
        && (left & BOUNCE_GUARDS) == BOUNCE_GUARDS;
}

// The last vertex that samples light: the bounces' last, pushed back by each transparent pass up to LAST_VERTEX, which
// resampled paths never pass
func lastVertex<S: IScene>(scene: S, counts: uint, resampled: bool) -> uint {
    let most: uint = scene.maxBounces();
    return select(min(min(most, LAST_VERTEX) + extractBits(counts, BOUNCE_TRANSPARENT, 5u), LAST_VERTEX), most,
        most > LAST_VERTEX && !resampled);
}

// Kind of a sampled lobe's bounce: diffuse and sheen reflection, transmission through the surface, else glossy
[CudaDeviceExport] public func bounceKind(lobe: uint, through: bool) -> uint {
    let spread_out: bool = lobe == LOBE_DIFFUSE || lobe == LOBE_SHEEN_VELVET || lobe == LOBE_TOON;
    let kind: uint = select(BOUNCE_GLOSSY, BOUNCE_DIFFUSE, spread_out);
    return select(kind, BOUNCE_TRANSMISSION, lobe == LOBE_REFRACT || through);
}

// Free flight by the scattering of channel c = floor(u), u in [0, 3): t = -ln(1 - (u - c)) / scatter_c
[ForceInline] func scatterDistance(scatter: float3, u: float) -> float {
    let c: uint = min(uint(u), 2u);
    return - log(1.0f - (u - float(c))) / select(select(scatter.x, scatter.y, c == 1u), scatter.z, c == 2u);
}

// dC/du, dC/dv; area = |dp/du x dp/dv|; gx = d(s.h, t.h)/dx, gl = d(s.h, t.h)/dL
struct ManifoldStep {
    float2 C, duv, eta, dC_du, dC_dv;
    float det_area, d1, d2, area;
    float3 p, dp_du, dp_dv, n_s, n_g, n_i, v_p, wo_p, h, gx_s, gx_t, gl_s, gl_t;
    bool ok;
}

// Continuous reference vector for the manifold tangent frame, fixed across a walk and its Bernoulli trials
// per triangle: ref or ref.yxz (manifoldFrameRef)
func manifoldRef(axis: float3) -> float3 {
    return select(float3(1.0f, 0.0f, 0.0f), float3(0.0f, 1.0f, 0.0f), abs(axis.x) > 0.7f);
}

// ref_t in {ref, ref.yxz}: min max_j |ref_t . n_j| over the triangle's vertex normals, constant per triangle
func manifoldFrameRef(ref: float3, vn: float3x3) -> float3 {
    let a: float3 = abs(float3(dot(ref, normalize(vn[0])), dot(ref, normalize(vn[1])), dot(ref, normalize(vn[2]))));
    let b: float3 = abs(float3(dot(ref.yxz, normalize(vn[0])), dot(ref.yxz, normalize(vn[1])), dot(ref.yxz, normalize(vn[2]))));
    return select(ref, ref.yxz, max(a.x, max(a.y, a.z)) > max(b.x, max(b.y, b.z)));
}

// Local microfacet normal offset m from isotropic GGX NDF D(m) * m.z (delta (0, 0, 1) when smooth)
func sampleManifoldFacet(alpha: float, u: float2) -> float3 {
    if (!(alpha > 0.0f)) return float3(0.0f, 0.0f, 1.0f);
    let tan2: float = alpha * alpha * u.x / max(1.0f - u.x, 1e-7f);
    let cos_t: float = rsqrt(1.0f + tan2);
    let sin_t: float = sqrt(max(1.0f - cos_t * cos_t, 0.0f));
    let phi: float = 2.0f * PI * u.y;
    return float3(sin_t * cos(phi), sin_t * sin(phi), cos_t);
}

// Derivative of a normalized vector u = raw * inv_l with respect to a surface parameter
func unitDeriv(u: float3, d_raw: float3, inv_l: float) -> float3 {
    return inv_l * (d_raw - u * dot(u, d_raw));
}

// Half-vector constraint C(p) = (s.h - m.x, t.h - m.y) and exact 2x2 Jacobian dC/d(u, v) on a triangle hit, about the
// smooth normal as facingRay turns it to v
func manifoldEval<S: IScene>(scene: S, x: float3, hit: Hit, L_vec: float3, is_distant: bool, refracting: bool,
    ior: float, ref: float3, m_local: float3) -> ManifoldStep {
    var r: ManifoldStep = {};
    let tri: float3x3 = scene.worldTriangle(hit.instance_index, hit.triangle_index);
    let vn: float3x3 = scene.worldNormals(hit.instance_index, hit.triangle_index);
    r.dp_du = tri[1] - tri[0]; r.dp_dv = tri[2] - tri[0];
    let ng_raw: float3 = cross(r.dp_du, r.dp_dv);
    let area2: float = dot(ng_raw, ng_raw);
    if (!(area2 > 1e-20f)) return r;
    let area_scale: float = sqrt(area2);
    r.n_g = ng_raw / area_scale;
    r.p = tri[0] + hit.uv.x * r.dp_du + hit.uv.y * r.dp_dv;
    let to_x: float3 = x - r.p; let d1_2: float = dot(to_x, to_x);
    if (!(d1_2 > 1e-12f)) return r;
    r.d1 = sqrt(d1_2); let inv_d1: float = 1.0f / r.d1; r.v_p = to_x * inv_d1;
    // A mapped normal shaded at the length d1 = |x - p|, d d1 / du = -v_p . dp/du: its derivatives along u, v and d1
    let mapped4: float4x4 = scene.manifoldNormal(hit, r.d1);
    let mapped: float4x3 = float4x3(mapped4[0].xyz, mapped4[1].xyz, mapped4[2].xyz, mapped4[3].xyz);
    let is_mapped: bool = dot(mapped[0], mapped[0]) > 0.0f;
    let dn_raw_du: float3 = select(vn[1] - vn[0], mapped[1] - mapped[3] * dot(r.v_p, r.dp_du), is_mapped);
    let dn_raw_dv: float3 = select(vn[2] - vn[0], mapped[2] - mapped[3] * dot(r.v_p, r.dp_dv), is_mapped);
    let n_raw: float3 = select(vn[0] + hit.uv.x * (vn[1] - vn[0]) + hit.uv.y * (vn[2] - vn[0]), mapped[0], is_mapped);
    let n_len2: float = dot(n_raw, n_raw);
    if (!(n_len2 > 1e-12f)) return r;
    let inv_nl: float = rsqrt(n_len2); r.n_s = n_raw * inv_nl;
    let dv_du: float3 = unitDeriv(r.v_p, -r.dp_du, inv_d1); let dv_dv: float3 = unitDeriv(r.v_p, -r.dp_dv, inv_d1);
    var n: float3 = r.n_s; var dn_du: float3 = unitDeriv(n, dn_raw_du, inv_nl); var dn_dv: float3 = unitDeriv(n, dn_raw_dv, inv_nl);
    var dn_dl: float3 = unitDeriv(n, mapped[3], inv_nl);
    let lean: Lean = leanOf(r.n_s, r.n_g, r.v_p); var dn_dt: float3 = float3(0.0f);
    if (lean.turn < 1.0f) {
        let turned: float3 = leaned(r.n_s, r.n_g, lean.turn); let inv_t: float = rsqrt(dot(turned, turned));
        n = turned * inv_t; dn_dt = unitDeriv(n, r.n_s - dot(r.n_s, r.n_g) * r.n_g, inv_t);
        dn_du = unitDeriv(n, leaned(dn_du, r.n_g, lean.turn), inv_t) + (dot(lean.by_n, dn_du) + dot(lean.by_v, dv_du)) * dn_dt;
        dn_dv = unitDeriv(n, leaned(dn_dv, r.n_g, lean.turn), inv_t) + (dot(lean.by_n, dn_dv) + dot(lean.by_v, dv_dv)) * dn_dt;
        dn_dl = unitDeriv(n, leaned(dn_dl, r.n_g, lean.turn), inv_t) + dot(lean.by_n, dn_dl) * dn_dt;
    }
    let n_dot_v: float = dot(n, r.v_p); let side: float = select(-1.0f, 1.0f, n_dot_v >= 0.0f);
    r.n_i = n * side;
    r.eta = float2(select(1.0f, ior, n_dot_v < 0.0f), select(ior, 1.0f, n_dot_v < 0.0f));
    let dni_du: float3 = dn_du * side; let dni_dv: float3 = dn_dv * side; let dni_dt: float3 = dn_dt * side;
    let dni_dl: float3 = dn_dl * side;
    var dwo_du: float3 = float3(0.0f); var dwo_dv: float3 = float3(0.0f);
    if (is_distant) {
        r.wo_p = L_vec;
    } else {
        let to_l: float3 = L_vec - r.p; let d2_2: float = dot(to_l, to_l);
        if (!(d2_2 > 1e-12f)) return r;
        r.d2 = sqrt(d2_2); let inv_d2: float = 1.0f / r.d2; r.wo_p = to_l * inv_d2;
        dwo_du = unitDeriv(r.wo_p, -r.dp_du, inv_d2); dwo_dv = unitDeriv(r.wo_p, -r.dp_dv, inv_d2);
    }
    let sgn: float = select(-1.0f, 1.0f, r.eta.x > r.eta.y);
    let h_raw: float3 = select(r.v_p + r.wo_p, sgn * (r.eta.x * r.v_p + r.eta.y * r.wo_p), refracting);
    let dh_raw_du: float3 = select(dv_du + dwo_du, sgn * (r.eta.x * dv_du + r.eta.y * dwo_du), refracting);
    let dh_raw_dv: float3 = select(dv_dv + dwo_dv, sgn * (r.eta.x * dv_dv + r.eta.y * dwo_dv), refracting);
    let h_len2: float = dot(h_raw, h_raw);
    if (!(h_len2 > 1e-12f)) return r;
    let inv_hl: float = rsqrt(h_len2); r.h = h_raw * inv_hl;
    let dh_du: float3 = unitDeriv(r.h, dh_raw_du, inv_hl); let dh_dv: float3 = unitDeriv(r.h, dh_raw_dv, inv_hl);
    let ref_t: float3 = manifoldFrameRef(ref, vn);
    let r_dot_n: float = dot(ref_t, r.n_i); let s_raw: float3 = ref_t - r.n_i * r_dot_n;
    let s_len2: float = dot(s_raw, s_raw);
    if (!(s_len2 > 1e-8f)) return r;
    let inv_sl: float = rsqrt(s_len2); let s: float3 = s_raw * inv_sl; let t: float3 = cross(r.n_i, s);
    let ds_du: float3 = unitDeriv(s, -dni_du * r_dot_n - r.n_i * dot(ref_t, dni_du), inv_sl);
    let ds_dv: float3 = unitDeriv(s, -dni_dv * r_dot_n - r.n_i * dot(ref_t, dni_dv), inv_sl);
    let dt_du: float3 = cross(dni_du, s) + cross(r.n_i, ds_du);
    let dt_dv: float3 = cross(dni_dv, s) + cross(r.n_i, ds_dv);
    let ds_dl: float3 = unitDeriv(s, -dni_dl * r_dot_n - r.n_i * dot(ref_t, dni_dl), inv_sl);
    let dC_dl: float2 = float2(dot(ds_dl, r.h), dot(cross(dni_dl, s) + cross(r.n_i, ds_dl), r.h));
    r.C = float2(dot(s, r.h) - m_local.x, dot(t, r.h) - m_local.y);
    let dC_du: float2 = float2(dot(ds_du, r.h) + dot(s, dh_du), dot(dt_du, r.h) + dot(t, dh_du));
    let dC_dv: float2 = float2(dot(ds_dv, r.h) + dot(s, dh_dv), dot(dt_dv, r.h) + dot(t, dh_dv));
    let det_uv: float = dC_du.x * dC_dv.y - dC_dv.x * dC_du.y;
    r.det_area = abs(det_uv) / area_scale;
    if (det_uv != 0.0f) {
        r.duv = float2(-(dC_dv.y * r.C.x - dC_dv.x * r.C.y), -(-dC_du.y * r.C.x + dC_du.x * r.C.y)) / det_uv;
        r.ok = true;
    }
    r.dC_du = dC_du; r.dC_dv = dC_dv; r.area = area_scale;
    // d(s.h)/dx = c_v / d1 (a - v (v.a)), a = (s - h (h.s)) / |h_raw|, c_v = select(1, sgn eta.x, refracting);
    // d/dL alike by wo, d2, eta.y
    let c_v: float = select(1.0f, sgn * r.eta.x, refracting); let c_w: float = select(1.0f, sgn * r.eta.y, refracting);
    let a_s: float3 = (s - r.h * dot(r.h, s)) * inv_hl; let a_t: float3 = (t - r.h * dot(r.h, t)) * inv_hl;
    // And by the turn, which moves with v
    let ds_dt: float3 = unitDeriv(s, -dni_dt * r_dot_n - r.n_i * dot(ref_t, dni_dt), inv_sl);
    let x_s: float3 = c_v * a_s + dot(ds_dt, r.h) * lean.by_v;
    let x_t: float3 = c_v * a_t + dot(cross(dni_dt, s) + cross(r.n_i, ds_dt), r.h) * lean.by_v;
    // and by the normal's length d1, d d1 / dx = v_p
    r.gx_s = inv_d1 * (x_s - r.v_p * dot(r.v_p, x_s)) + dC_dl.x * r.v_p;
    r.gx_t = inv_d1 * (x_t - r.v_p * dot(r.v_p, x_t)) + dC_dl.y * r.v_p;
    if (!is_distant) {
        r.gl_s = c_w / r.d2 * (a_s - r.wo_p * dot(r.wo_p, a_s)); r.gl_t = c_w / r.d2 * (a_t - r.wo_p * dot(r.wo_p, a_t));
    }
    return r;
}

// Trace past every surface a path may cross straight to reach a manifold caster
// own: the caster it leaves from, never met again, else noHit(); lamp hit: passed, light (the sampled one): noHit();
// a face of light's mesh that glows: noHit() with chance 1 / 2, else on, as a chain may end on it and, where it is
// glass or covers partly, pass it
func manifoldTraceCaster<S: IScene>(scene: S, origin: float3, dir: float3, max_d: float, surface: bool, own: Hit, light: Hit,
    inout rng: uint) -> Hit {
    var pos: float3 = origin; var rem: float = max_d; var surf: bool = surface; var left: Hit = own;
    for (var hop: uint = 0u; hop < 32u; hop++) { // Past all LAST_VERTEX lets a path cross
        let h: Hit = scene.traverseInstanceBVH(Ray(pos, dir), true, rem, surf, left, false);
        if (h.instance_index == UINT_MAX || (h.is_point_light != 0u && light.is_point_light != 0u
            && h.instance_index == light.instance_index)) return noHit();
        if (h.is_point_light == 0u && light.is_point_light == 0u && h.instance_index == light.instance_index
            && scene.lightSlot(h) != UINT_MAX && random(rng) < 0.5f) return noHit();
        if (h.is_point_light == 0u && scene.isManifoldCaster(h)) return h;
        let hp: float3 = pos + dir * h.distance;
        if (h.is_point_light == 0u) {
            let s: Surface = scene.manifoldSurfaceAt(h, hp, 0u, dir, h.distance); // Its coverage may read the length
            if (!(s.skip || s.alone || surfaceCoverage(s) < 1.0f || s.material.transmission > 0.0f)) return noHit();
        }
        rem -= h.distance; if (!(rem > 0.0f)) return noHit();
        pos = hp; surf = true; left = h;
    }
    return noHit();
}

// 2x2 blocks as float4 (a, b, c, d) = [[a, b], [c, d]]
func m2Mul(a: float4, b: float4) -> float4 {
    return float4(a.x * b.x + a.y * b.z, a.x * b.y + a.y * b.w, a.z * b.x + a.w * b.z, a.z * b.y + a.w * b.w);
}
func m2Apply(a: float4, u: float2) -> float2 { return float2(a.x * u.x + a.y * u.y, a.z * u.x + a.w * u.y); }
func m2Det(a: float4) -> float { return a.x * a.w - a.y * a.z; }
func m2Inverse(a: float4) -> float4 { return float4(a.w, -a.y, -a.z, a.x) / m2Det(a); }

// x -> hits[0..k-1] -> L; m_i, ior_i(λ), alpha_i, lobe_i fixed by the seed; drawn: vertex of the λ draw (0: the
// path's λ, MANIFOLD_CHAIN: none)
struct ManifoldChain {
    Hit hits[MANIFOLD_CHAIN];
    float3 m[MANIFOLD_CHAIN]; float ior[MANIFOLD_CHAIN]; float alpha[MANIFOLD_CHAIN]; bool refracting[MANIFOLD_CHAIN];
    uint material[MANIFOLD_CHAIN];
    uint k, drawn; float wavelength; float3 spectral_weight;
}

func manifoldPoint<S: IScene>(scene: S, hit: Hit) -> float3 {
    let tri: float3x3 = scene.worldTriangle(hit.instance_index, hit.triangle_index);
    return tri[0] + hit.uv.x * (tri[1] - tri[0]) + hit.uv.y * (tri[2] - tri[0]);
}

// C_i(p_i-1, p_i, p_i+1), p_-1 = x, p_k = L; err2 = sum |C_i|^2, facing: every h on its n_i's side
[noinline] func manifoldChainEval<S: IScene>(scene: S, x: float3, L_vec: float3, is_distant: bool, ref: float3, c: ManifoldChain,
    inout steps: ManifoldStep[MANIFOLD_CHAIN], out err2: float, out facing: bool) -> bool {
    err2 = 0.0f; facing = true;
    for (var i: uint = 0u; i < c.k; i++) {
        let last: bool = i + 1u == c.k;
        var prev: float3 = x; if (i > 0u) prev = steps[i - 1u].p;
        var next: float3 = L_vec; if (!last) next = manifoldPoint(scene, c.hits[i + 1u]);
        let st: ManifoldStep = manifoldEval(scene, prev, c.hits[i], next, is_distant && last, c.refracting[i], c.ior[i],
            ref, c.m[i]);
        if (!((c.k == 1u && st.ok) || (c.k > 1u && st.area > 0.0f))) return false;
        err2 += dot(st.C, st.C); facing = facing && dot(st.n_i, st.h) > 0.0f;
        steps[i] = st;
    }
    return true;
}

// dC_i / d(u, v)_j = (gs, gt) . (dp_j/du, dp_j/dv): (gl_i) j = i + 1, (gx_i) j = i - 1
func manifoldBlock(gs: float3, gt: float3, s: ManifoldStep) -> float4 {
    return float4(dot(gs, s.dp_du), dot(gs, s.dp_dv), dot(gt, s.dp_du), dot(gt, s.dp_dv));
}

// J duv = -C, J block-tridiagonal (C_i in p_i-1, p_i, p_i+1), by block LU; |det dC/dA| = prod |det pivot_i| / area_i
func manifoldChainStep(k: uint, inout steps: ManifoldStep[MANIFOLD_CHAIN], out duv: float2[MANIFOLD_CHAIN],
    out solvable: bool) -> float {
    duv = {}; solvable = true;
    if (k == 1u) { duv[0] = steps[0].duv; solvable = steps[0].ok; return steps[0].det_area; }
    var pivots: float4[MANIFOLD_CHAIN] = {}; var rhs: float2[MANIFOLD_CHAIN] = {};
    var det: float = 1.0f;
    for (var i: uint = 0u; i < k; i++) {
        let s: ManifoldStep = steps[i];
        var pivot: float4 = float4(s.dC_du.x, s.dC_dv.x, s.dC_du.y, s.dC_dv.y);
        var r: float2 = -s.C;
        if (i > 0u) {
            let q: ManifoldStep = steps[i - 1u];
            let ratio: float4 = m2Mul(manifoldBlock(s.gx_s, s.gx_t, q), m2Inverse(pivots[i - 1u]));
            pivot -= m2Mul(ratio, manifoldBlock(q.gl_s, q.gl_t, s));
            r -= m2Apply(ratio, rhs[i - 1u]);
        }
        let d: float = m2Det(pivot);
        if (d == 0.0f) return 0.0f;
        solvable = solvable && abs(d) > MANIFOLD_CONDITION * length(pivot.xz) * length(pivot.yw);
        pivots[i] = pivot; rhs[i] = r; det *= d / s.area;
    }
    if (!solvable) return abs(det);
    for (var j: uint = k; j > 0u; j--) {
        var r: float2 = rhs[j - 1u];
        if (j < k) r -= m2Apply(manifoldBlock(steps[j - 1u].gl_s, steps[j - 1u].gl_t, steps[j]), duv[j]);
        duv[j - 1u] = m2Apply(m2Inverse(pivots[j - 1u]), r);
    }
    return abs(det);
}

// Newton manifold walk across a curved triangle mesh with backtracking and BVH reprojection across triangle edges
// k > 1: p_i' off its triangle => trace p_i-1' -> p_i' (p_-1' = x_proj), same instance
[noinline] func manifoldWalk<S: IScene>(scene: S, x: float3, x_proj: float3, x_is_surface: bool, L_vec: float3,
    is_distant: bool, ref: float3, inout c: ManifoldChain, out det_area: float, out steps: ManifoldStep[MANIFOLD_CHAIN])
    -> bool {
    det_area = 0.0f; steps = {};
    var err2: float; var facing: bool;
    if (!manifoldChainEval(scene, x, L_vec, is_distant, ref, c, steps, err2, facing)) return false;
    var unused: uint = 0u; var beta: float = 1.0f; var moved: bool = true; var duv: float2[MANIFOLD_CHAIN] = {};
    // Of c's step, kept while beta alone changes: p_i, its displacement and in w the scale capping |step_i| to d_i
    var from: float3[MANIFOLD_CHAIN] = {}; var step: float4[MANIFOLD_CHAIN] = {};
    for (var iter: uint = 0u; iter <= MANIFOLD_MAX_ITER; iter++) {
        var solvable: bool = true; var tol2: float = 0.0f;
        if (moved) det_area = manifoldChainStep(c.k, steps, duv, solvable);
        for (var i: uint = 0u; i < c.k && moved; i++) {
            let tol: float = MANIFOLD_EPS + MANIFOLD_ULPS * manifoldRadius(steps[i]) / steps[i].d1;
            tol2 += tol * tol; from[i] = steps[i].p;
            let along: float3 = duv[i].x * steps[i].dp_du + duv[i].y * steps[i].dp_dv; let step_len: float = length(along);
            step[i] = float4(along, select(1.0f, steps[i].d1 / step_len, step_len > steps[i].d1));
        }
        if (err2 < tol2 && facing) {
            // Converged: one more full step, |p - p*| << MANIFOLD_SAME d1
            var cand: ManifoldChain = c; var inside: bool = solvable; var next_err2: float; var next_facing: bool;
            for (var i: uint = 0u; i < c.k; i++) {
                cand.hits[i].uv += duv[i];
                inside = inside && cand.hits[i].uv.x >= 0.0f && cand.hits[i].uv.y >= 0.0f
                    && cand.hits[i].uv.x + cand.hits[i].uv.y <= 1.0f;
            }
            // Evaluated into steps, restored from c where not taken
            if (inside) {
                if (manifoldChainEval(scene, x, L_vec, is_distant, ref, cand, steps, next_err2, next_facing)
                    && next_err2 < err2 && next_facing) {
                    c = cand; det_area = manifoldChainStep(c.k, steps, duv, solvable);
                } else manifoldChainEval(scene, x, L_vec, is_distant, ref, c, steps, err2, facing);
            }
            return det_area > 0.0f;
        }
        if (iter == MANIFOLD_MAX_ITER || !solvable) return false;
        var cand: ManifoldChain = c; var projected: bool = true;
        var origin: float3 = x_proj; var surface: bool = x_is_surface; var own: Hit = noHit();
        for (var i: uint = 0u; i < c.k && projected; i++) {
            let scale: float = beta * step[i].w;
            let next_uv: float2 = c.hits[i].uv + duv[i] * scale;
            if (next_uv.x >= 0.0f && next_uv.y >= 0.0f && next_uv.x + next_uv.y <= 1.0f) cand.hits[i].uv = next_uv;
            else {
                let to_t: float3 = from[i] + step[i].xyz * scale - origin;
                let tl2: float = dot(to_t, to_t);
                projected = tl2 > 1e-12f;
                if (projected) {
                    let proj: Hit = manifoldTraceCaster(scene, origin, to_t * rsqrt(tl2), POW32, surface, own, noHit(),
                        unused);
                    projected = proj.instance_index == c.hits[i].instance_index;
                    if (projected) cand.hits[i] = proj;
                }
            }
            origin = manifoldPoint(scene, cand.hits[i]); surface = true; own = cand.hits[i];
        }
        var next_err2: float; var next_facing: bool;
        moved = projected && manifoldChainEval(scene, x, L_vec, is_distant, ref, cand, steps, next_err2, next_facing)
            && next_err2 < err2;
        if (moved) { c = cand; err2 = next_err2; facing = next_facing; beta = min(1.0f, 2.0f * beta); }
        else { beta *= 0.5f; if (beta < 1e-3f) return false; }
    }
    return false;
}

// |p| + |dp/du| + |dp/dv|: float32 rounding scale at p
func manifoldRadius(st: ManifoldStep) -> float {
    return length(st.p) + length(st.dp_du) + length(st.dp_dv);
}

// BSDF * |cos| / D(h) at caster vertex p*, matching bsdf.slang for smooth and rough refraction/reflection
func manifoldBSDFWeight(st: ManifoldStep, mat: Material, refracting: bool) -> float3 {
    let n_i_dot_v: float = dot(st.n_i, st.v_p); let v_dot_h: float = dot(st.v_p, st.h);
    let n_i_dot_l: float = dot(st.n_i, st.wo_p); let l_dot_h: float = dot(st.wo_p, st.h);
    if (!(n_i_dot_v > 0.0f) || !(v_dot_h > 0.0f)) return float3(0.0f);
    let same_geom: bool = dot(st.n_g, st.v_p) * dot(st.n_g, st.wo_p) > 0.0f;
    if (refracting && (same_geom || !(n_i_dot_l < 0.0f) || !(l_dot_h < 0.0f))) return float3(0.0f);
    if (!refracting && (!same_geom || !(n_i_dot_l > 0.0f))) return float3(0.0f);
    if (refracting && st.eta.x * st.eta.x * (1.0f - v_dot_h * v_dot_h) >= st.eta.y * st.eta.y) return float3(0.0f);
    let alpha: float = mat.roughness * mat.roughness; let frame: AnisotropicFrame = anisotropicFrame(mat, st.n_i);
    let coat_frame: CoatFrame = coatFrame(mat, st.n_i); let coat_h: float3 = select(float3(0.0f), coat_frame.normal, coatUsed() && mat.coat > 0.0f);
    let w: Weights = lobeWeights(-st.v_p, st.v_p, st.n_i, st.h, coat_h, st.h, coat_h, frame,
        sheenProfile(st.v_p, st.n_i, mat), coat_frame, coatSeries(coat_frame, mat), mat, st.eta.x, st.eta.y);
    let g1_v: float = maskingG1(st.v_p, st.n_i, 1.0f, alpha, frame);
    let g1_l: float = maskingG1(st.wo_p, st.n_i, select(1.0f, -1.0f, refracting), alpha, frame);
    if (refracting) {
        let denom: float = st.eta.x * v_dot_h + st.eta.y * l_dot_h;
        let jac_ho: float = st.eta.y * st.eta.y * abs(l_dot_h) / max(denom * denom, LEAST_NORMAL);
        return w.refract_weight * crossingTint(mat) * (g1_v * g1_l * v_dot_h / n_i_dot_v * jac_ho);
    }
    return w.F * (g1_v * g1_l / (4.0f * n_i_dot_v))
        * layersToward(st.wo_p, st.n_i, mat, w.bare, w.crossed, w.coat_gloss, w.viewed);
}

public struct ManifoldVertex {
    public float3 x, in_dir; public bool is_surface, is_inside, mixed; public float g_in, wavelength;
    public Surface surface; public Material material; public float2 eta; public Facets facets;
    public ShadowContext context; public uint b;
    // Bounce limits
    public uint last_b, counts, limits;
}

// Evaluate vertex F_x(wi_x) (phaseHG at volume scatter or BSDF * cos at surface) and segment-1 ray origin/medium
func manifoldVertexWeight(v: ManifoldVertex, wi_x: float3, out x_start: float3, out ext_1: float3,
    out fill_1: uint2, slots: uint) -> float3 {
    if (!v.is_surface) {
        x_start = v.x; ext_1 = v.context.extinction_front; fill_1 = v.context.fillings.zw;
        return float3(phaseHG(v.g_in, dot(v.in_dir, wi_x)));
    }
    let front: bool = dot(v.context.side, wi_x) > 0.0f;
    ext_1 = select(v.context.extinction_behind, v.context.extinction_front, front);
    fill_1 = select(front, v.context.fillings.zw, v.context.fillings.xy);
    let refracted_x: bool = wrongSide(v.is_inside, false, wi_x, v.surface.geometry_n);
    x_start = v.x + v.surface.geometry_offset * select(v.surface.smooth_n, -v.surface.smooth_n, v.is_inside != refracted_x);
    if (fullTarget() && v.mixed) {
        var density_x: float; var terms: float3[6]; var lobes: float[6];
        closuresLobes(v.in_dir, wi_x, v.surface.smooth_n, surfaceClosureOffset(v.surface), surfaceClosureCount(v.surface),
            v.wavelength, refracted_x, v.surface.random_state, terms, lobes, density_x);
        var f_mixed: float3 = float3(0.0f);
        for (var i: uint = 0u; i < 6u; i++) { if ((slots >> i & 1u) != 0u) f_mixed += terms[i]; }
        return f_mixed;
    }
    var throughputs: float3[6]; var pdfs: float[6];
    BSDF(v.in_dir, wi_x, v.surface.smooth_n, v.material, v.eta.x, v.eta.y, refracted_x, v.facets, throughputs, pdfs);
    var f_x: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) { if (pdfs[i] > 0.0f && (slots >> i & 1u) != 0u) f_x += throughputs[i] * pdfs[i]; }
    return f_x;
}

// Seed: wo_i = refract(v_i, m_i), reflect(v_i, m_i) where not refracting, traced to p_i+1 while a caster, TIR => k = i + 1,
// k <= most; first: m_i ~ D, ior_i(λ), alpha_i, lobe_i, λ ~ p(λ) at an RGB path's dispersive caster;
// trial: same k, same instances and materials
[noinline] func manifoldContinue<S: IScene>(scene: S, x: float3, ref: float3, light: Hit, first: bool, most: uint,
    inout c: ManifoldChain, inout rng: uint) -> bool {
    var hit: Hit = c.hits[0]; var prev: float3 = x;
    for (var i: uint = 0u; i < most; i++) {
        if (i > 0u) {
            if (hit.instance_index == UINT_MAX) {
                if (first) c.k = i;
                return i == c.k;
            }
            if (!first && (i >= c.k || hit.instance_index != c.hits[i].instance_index)) return false;
        }
        if (!first && scene.manifoldMaterial(hit) != c.material[i]) return false;
        if (first) {
            c.material[i] = scene.manifoldMaterial(hit);
            let surf: Surface = scene.manifoldSurfaceAt(hit, manifoldPoint(scene, hit), rng,
                normalize(manifoldPoint(scene, hit) - prev), 0.0f);
            if (c.wavelength == 0.0f && scene.dispersionUsed() && dispersive(surf.material)) {
                let drawn: float2 = sampleWavelength(random(rng));
                c.wavelength = drawn.x; c.spectral_weight = wavelengthWeights(drawn.x) / drawn.y; c.drawn = i;
            }
            c.refracting[i] = surf.material.transmission > 0.0f && surf.material.ior != 1.0f;
            c.ior[i] = select(surf.material.ior, dispersedIor(surf.material.ior, surf.material.dispersion,
                c.wavelength), c.wavelength > 0.0f);
            c.alpha[i] = surf.material.roughness * surf.material.roughness;
            c.m[i] = sampleManifoldFacet(c.alpha[i], float2(random(rng), random(rng)));
        }
        c.hits[i] = hit;
        // wo by the offset normal m in manifoldEval's frame at p: h(v, wo) = m
        let p: float3 = manifoldPoint(scene, hit);
        let vn: float3x3 = scene.worldNormals(hit.instance_index, hit.triangle_index);
        let tri: float3x3 = scene.worldTriangle(hit.instance_index, hit.triangle_index);
        let n_g: float3 = normalize(cross(tri[1] - tri[0], tri[2] - tri[0])); let v_p: float3 = normalize(prev - p);
        let mapped: float3 = scene.manifoldNormal(hit, length(prev - p))[0].xyz;
        var n_s: float3 = select(normalize(vn[0] + hit.uv.x * (vn[1] - vn[0]) + hit.uv.y * (vn[2] - vn[0])), mapped,
            dot(mapped, mapped) > 0.0f);
        let turn: float = leanOf(n_s, n_g, v_p).turn;
        if (turn < 1.0f) n_s = normalize(leaned(n_s, n_g, turn));
        let n_dot_v: float = dot(n_s, v_p); let n_i: float3 = select(-n_s, n_s, n_dot_v >= 0.0f);
        let ref_t: float3 = manifoldFrameRef(ref, vn);
        let s: float3 = normalize(ref_t - n_i * dot(ref_t, n_i));
        let m: float3 = c.m[i].x * s + c.m[i].y * cross(n_i, s) + c.m[i].z * n_i;
        let cos_i: float = dot(v_p, m);
        if (!(cos_i > 0.0f)) return false;
        let ratio: float = select(1.0f / c.ior[i], c.ior[i], n_dot_v < 0.0f);
        let sin2_t: float = ratio * ratio * (1.0f - cos_i * cos_i);
        let wo: float3 = select(2.0f * cos_i * m - v_p, (ratio * cos_i - sqrt(max(1.0f - sin2_t, 0.0f))) * m
            - ratio * v_p, c.refracting[i]);
        prev = p; hit = noHit();
        if (!(c.refracting[i] && sin2_t >= 1.0f)) hit = manifoldTraceCaster(scene, p, normalize(wo), POW32, true, c.hits[i], light,
            rng);
    }
    if (first && hit.instance_index == UINT_MAX) c.k = most;
    return hit.instance_index == UINT_MAX && c.k == most;
}

// live: b + k <= last_b, counts past x's kind and c_1..c_k-1 within limits
func manifoldLive(v: ManifoldVertex, c: ManifoldChain, kind: uint) -> bool {
    var counts: uint = taken(v.counts, kind);
    for (var i: uint = 0u; i + 1u < c.k; i++) counts = taken(counts, select(BOUNCE_GLOSSY, BOUNCE_TRANSMISSION, c.refracting[i]));
    return v.b + c.k <= v.last_b && withinLimits(counts, v.limits);
}

// Solution vertex material == the seed's: lobe, ior(λ), alpha
func manifoldSameCaster(material: Material, c: ManifoldChain, i: uint) -> bool {
    let ior: float = select(material.ior, dispersedIor(material.ior, material.dispersion, c.wavelength),
        c.wavelength > 0.0f);
    return (material.transmission > 0.0f && material.ior != 1.0f) == c.refracting[i] && ior == c.ior[i]
        && material.roughness * material.roughness == c.alpha[i];
}

// Unbiased SMS solver connecting vertex v through a refractive/reflective caster, or a chain of them, to light L
// p(p*) = p D(m) |det dC/dA|, p the share of seeds whose walk reaches p*; K the first fresh trial that re-finds it,
// M = MANIFOLD_SURE_TRIALS, n_t = min(t, 2^32 - 1), R_t = R_t-1 [u_t mod n_t != 0] past M, u_t uniform in
// 0..floor(2^32 / n_t) n_t - 1: E[R_t] = prod_{s=M+1..t} (n_s - 1) / n_s, w_t = 1 / E[R_t] = max(t / M, 1) till 2^32 - 1
// E[N] = 1 + sum_{t>=1} P(K > t) E[R_t] w_t = sum_{t>=0} (1 - p)^t = 1 / p
// => contrib N
// A one-sided light shines from its back -L_n; a sphere of radius L_r from within as well, as the path tracer sees it:
// p = L - d wo inside it iff |p - c|^2 = L_r^2 + 2 L_r d L_n.wo + d^2 < L_r^2 <=> d < -2 L_r L_n.wo
[noinline] func manifoldSolve<S: IScene>(scene: S, v: ManifoldVertex, L_vec: float3, is_distant: bool, L_rad: float3,
    L_n: float3, L_hit: Hit, L_one_sided: bool, L_r: float, inout rng: uint, throughput: float3,
    spectral_weight: float3, L_soft: bool) -> float3 {
    let axis: float3 = select(normalize(L_vec - v.x), L_vec, is_distant);
    // x_proj: x offset to the side the path arrived from
    let x_proj: float3 = select(v.x, v.x + v.surface.geometry_offset * select(v.surface.smooth_n,
        -v.surface.smooth_n, dot(v.surface.geometry_n, v.in_dir) > 0.0f), v.is_surface);
    // x_seed = x_proj or x_back, 1 / 2 each, where x transmits; else x_proj
    let x_back: float3 = 2.0f * v.x - x_proj;
    let sided: bool = v.is_surface && (v.material.transmission > 0.0f || isTranslucent(v.material));
    let ref: float3 = manifoldRef(axis);
    let most: uint = select(MANIFOLD_CHAIN, 1u, is_distant); // Sky past two or more casters: the path tracer's
    var sky_rad: float3 = L_rad; var contrib: float3 = float3(0.0f);
    var dup_tol2: float[MANIFOLD_CHAIN] = {}; var star: float3[MANIFOLD_CHAIN] = {};
    var steps: ManifoldStep[MANIFOLD_CHAIN] = {};
    var slots: uint = 0u;
    var c: ManifoldChain = {};
    // A flat path's chains part their light, as its three-coloured one's do
    c.wavelength = frac(v.wavelength); c.spectral_weight = spectral_weight; c.drawn = select(MANIFOLD_CHAIN, 0u, v.wavelength > 0.0f);
    var counted: uint = 0u; var weight: float = 0.0f; var tail: float = 0.0f;
    for (var t: uint = 0u; ; t = select(t + 1u, t, t == 0xFFFFFFFFu)) {
        let x_seed: float3 = select(x_proj, x_back, sided && random(rng) < 0.5f);
        let seed_hit: Hit = scene.sampleManifoldCaster(x_seed, axis, float3(random(rng), random(rng), random(rng)));
        if (t == 0u && seed_hit.instance_index == UINT_MAX) return float3(0.0f);
        var trial: ManifoldChain = c; trial.hits[0] = seed_hit;
        var walked: bool = (t == 0u || seed_hit.instance_index == c.hits[0].instance_index)
            && manifoldContinue(scene, v.x, ref, L_hit, t == 0u, most, trial, rng);
        if (t == 0u) {
            c = trial;
            let kinds: uint3 = uint3(uint(manifoldLive(v, c, BOUNCE_DIFFUSE)), uint(manifoldLive(v, c, BOUNCE_TRANSMISSION)),
                uint(manifoldLive(v, c, BOUNCE_GLOSSY)));
            // A mixed x's closures summed per slot: its slots by kind alone
            let rough: uint = uint(v.mixed || v.material.roughness >= MANIFOLD_ROUGH);
            slots = kinds.x * MANIFOLD_SLOTS.x | kinds.y * rough * MANIFOLD_SLOTS.y | kinds.z * rough * MANIFOLD_SLOTS.z
                | kinds.z * uint(v.mixed || v.material.coat_roughness >= MANIFOLD_ROUGH) * MANIFOLD_SLOTS.w;
            if (!(walked && ((v.is_surface && slots != 0u) || (!v.is_surface && manifoldLive(v, c, BOUNCE_VOLUME)))))
                return float3(0.0f);
            if (is_distant) {
                let lobe_0: uint = select(LOBE_REFLECT, LOBE_REFRACT, c.refracting[c.k - 1u]);
                sky_rad = scene.env_map_sample(L_vec, v.context.depth + c.k, lobe_0 | select(scene.flagsEscapes(), LOBE_ESCAPE, 0u)) * L_rad;
                if (all(sky_rad == float3(0.0f))) return float3(0.0f);
            }
        }
        var det_area: float = 0.0f;
        walked = walked && manifoldWalk(scene, v.x, x_seed, v.is_surface, L_vec, is_distant, ref, trial, det_area, steps);
        if (t > 0u) {
            for (var i: uint = 0u; i < c.k && walked; i++) {
                let diff: float3 = steps[i].p - star[i];
                walked = dot(diff, diff) < dup_tol2[i];
            }
            if (walked) break;
            if (t > MANIFOLD_SURE_TRIALS) {
                rng = hash(rng);
                while (rng > 0xFFFFFFFFu - (0u - t) % t) rng = hash(rng);
                if (rng % t == 0u) break;
            }
            if (t == 0xFFFFFFFFu) {
                weight = select(float(t) / float(MANIFOLD_SURE_TRIALS), weight * float(t) / float(t - 1u), tail > 0.0f);
                tail += weight;
            } else counted = t;
            continue;
        }
        if (!walked || !(det_area > 0.0f)) return float3(0.0f);
        for (var i: uint = 0u; i < trial.k; i++) {
            if (scene.manifoldMaterial(trial.hits[i]) != trial.material[i]) return float3(0.0f);
        }
        c = trial;
        // Random states apart from the trials': T correlated with N biases E[T N]
        var shading: uint = hash(rng ^ 0x68e31da4u);
        var x_start: float3; var ext_1: float3; var fill_1: uint2;
        let f_x: float3 = manifoldVertexWeight(v, -steps[0].v_p, x_start, ext_1, fill_1, slots);
        if (all(f_x == float3(0.0f))) return float3(0.0f);
        let last: ManifoldStep = steps[c.k - 1u];
        var L_term: float3 = sky_rad;
        if (!is_distant) {
            if (L_hit.instance_index == UINT_MAX) L_term = L_rad / (last.d2 * last.d2);
            else {
                let facing: float = dot(L_n, last.wo_p);
                if (L_one_sided && !(facing > 0.0f || last.d2 < -2.0f * L_r * facing)) return float3(0.0f);
                let surf_L: Surface = scene.lightSurfaceAt(L_hit, L_vec, hash(rng ^ 0x165667b1u), last.wo_p, v.context.depth + c.k, last.d2);
                let emit_L: float3 = select(emitted(scene, surf_L.material.emissive, last.wo_p, surf_L.smooth_n),
                    float3(0.0f), surf_L.skip);
                L_term = emit_L * L_rad * (abs(facing) / (last.d2 * last.d2));
            }
            if (all(L_term == float3(0.0f))) return float3(0.0f);
        }
        // contrib = pre post, pre: x .. segment into p_split, post: p_split's BSDF .. L
        let split: uint = select(0u, c.drawn, c.drawn < MANIFOLD_CHAIN && v.wavelength == 0.0f);
        var pre: float3 = throughput * f_x; var post: float3 = float3(1.0f);
        var p_start: float3 = x_start; var left: Hit = noHit(); var lobe_p: uint = v.context.lobe;
        var surface: bool = v.is_surface; var seg1_len: float = v.context.length;
        for (var i: uint = 0u; i < c.k; i++) {
            let hit_star: Hit = c.hits[i]; let st: ManifoldStep = steps[i];
            shading = hash(shading);
            let wi_x: float3 = -st.v_p;
            let seg1: float3 = st.p - p_start;
            let surf_p: Surface = scene.manifoldSurfaceAt(hit_star, st.p, shading, wi_x, length(seg1));
            if (surf_p.skip || !manifoldSameCaster(surf_p.material, c, i)) return float3(0.0f);
            let wavelength: float = select(0.0f, c.wavelength, i >= c.drawn);
            let mat_p: Material = pathMaterial(surf_p.material, wavelength);
            let w_p: float3 = manifoldBSDFWeight(st, mat_p, c.refracting[i]) * surfaceCoverage(surf_p);
            if (all(w_p == float3(0.0f))) return float3(0.0f);
            let t1: float3 = scene.manifoldSegment(Ray(p_start, seg1 / max(length(seg1), LEAST_NORMAL)), shadowLength(seg1),
                ext_1, fill_1, hash(shading ^ 0x5bd1e995u), v.context.depth + i, lobe_p, surface, seg1_len, v.context.width, left, noHit());
            if (all(t1 == float3(0.0f))) return float3(0.0f);
            seg1_len = length(seg1);
            var beer: float3 = float3(1.0f);
            if (mat_p.transmission > 0.0f && arrivesBehind(wi_x, st.n_g)) {
                beer = beerLambert(seg1_len, pathMaterial(surf_p.material, select(0.0f, c.wavelength,
                    v.wavelength > 0.0f || i > c.drawn)).absorption);
            }
            let g_gen: float = abs(dot(st.n_g, st.v_p)) / (st.d1 * st.d1 * select(1.0f, det_area, i == 0u));
            if (i <= split) pre = pre * t1 * beer; else post = post * t1 * beer;
            if (i < split) pre = pre * (w_p * g_gen); else post = post * (w_p * g_gen);
            let faced_n: float3 = select(st.n_g, -st.n_g, facingSign(mat_p.transmission, st.n_g, wi_x) < 0.0f);
            let sides: MediumSides = mediumSides(scene, surf_p, faced_n, Medium(float3(0.0f), ext_1, 0.0f), fill_1, wi_x,
                hit_star);
            let front_p: bool = (dot(st.wo_p, st.n_g) > 0.0f) == (dot(st.n_g, faced_n) > 0.0f);
            ext_1 = select(sides.behind.extinction, sides.front.extinction, front_p);
            ext_1 = select(ext_1, float3(upsample(ext_1, wavelength)), wavelength > 0.0f);
            fill_1 = select(front_p, sides.fillings.zw, sides.fillings.xy);
            // On the side of the face that wo_p leaves by, also where the shaded normal points through it
            let along: bool = (dot(st.n_g, st.wo_p) > 0.0f) == (dot(st.n_g, st.n_s) > 0.0f);
            p_start = st.p + abs(surf_p.geometry_offset) * select(-st.n_s, st.n_s, along);
            left = hit_star; lobe_p = select(LOBE_REFLECT, LOBE_REFRACT, c.refracting[i]); surface = true;
        }
        let seg2_len: float = select(shadowLength(L_vec - p_start), POW32, is_distant);
        var disk: float = POW32;
        if (L_soft) disk = rayLight(scene.light(L_hit.instance_index), float4(0.0f, 0.0f, 0.0f, 1.0f), float4(0.0f),
            Ray(p_start, last.wo_p), POW32);
        if (L_soft && !(disk < POW32)) return float3(0.0f);
        // Toward y from its lifted start: along wo_p it would meet the light's own face short of y
        let aim: float3 = select(normalize(L_vec - p_start), last.wo_p, is_distant || L_soft);
        // What a path's ray meets blocks it, an object hidden from shadow rays too
        let t2: float3 = scene.manifoldSegment(Ray(p_start, aim), select(seg2_len, shadowLength(last.wo_p * disk),
            L_soft), ext_1, fill_1, hash(shading ^ 0x27d4eb2fu),
            v.context.depth + c.k, lobe_p, true, seg1_len, v.context.width, left, L_hit);
        if (all(t2 == float3(0.0f))) return float3(0.0f);
        post = post * t2 * L_term;
        // λ drawn at p_split: w(λ) / p(λ) upsample(pre) upsample(post)
        contrib = select(pathColor(pre * post, spectral_weight, v.wavelength),
            c.spectral_weight * upsample(pre, c.wavelength) * upsample(post, c.wavelength),
            c.drawn < MANIFOLD_CHAIN && v.wavelength == 0.0f);
        let mag: float = resamplingTarget(contrib);
        if (!(mag > 0.0f && mag < 3.0e38f)) return float3(0.0f);
        for (var i: uint = 0u; i < c.k; i++) {
            let dup_tol: float = max(MANIFOLD_SAME * steps[i].d1, MANIFOLD_ULPS * manifoldRadius(steps[i]));
            star[i] = steps[i].p;
            dup_tol2[i] = dup_tol * dup_tol;
        }
    }
    // sum_{s=1..counted} max(s / M, 1) = min(counted, M) + max(counted (counted + 1) - M (M + 1), 0) / 2M
    let m: float = float(MANIFOLD_SURE_TRIALS); let n: float = float(counted);
    return contrib * (1.0f + min(n, m) + max(n * (n + 1.0f) - m * (m + 1.0f), 0.0f) / (2.0f * m) + tail);
}

// cos_theta_o = -1: no cone culling, casters bend light from any side
func manifoldBounds<S: IScene>(scene: S, n: uint) -> LightBounds {
    var bounds: LightBounds = scene.lightBounds(n);
    bounds.cos_theta_o = -1.0f;
    return bounds;
}

// Sample one light-tree emitter and one HDRI sky direction, connecting each via unbiased SMS
[noinline] public func manifoldSample<S: IScene>(scene: S, v: ManifoldVertex, rng_seed: uint, throughput: float3,
    spectral_weight: float3) -> float3 {
    var rng: uint = rng_seed; var sum: float3 = float3(0.0f);
    // Run with q = clamp(|throughput|, MANIFOLD_SHARE, 1), weight 1 / q
    let q: float = clamp(rgb_to_greyscale(abs(throughput)), MANIFOLD_SHARE, 1.0f);
    if (!(random(rng) < q)) return float3(0.0f);
    for (var pass: uint = 0u; pass < 2u; pass++) {
        var L_vec: float3 = float3(0.0f); var L_rad: float3 = float3(0.0f); var L_n: float3 = float3(0.0f);
        var L_hit: Hit = noHit(); var is_distant: bool = false; var one_sided: bool = false; var ok: bool = false;
        var soft: bool = false; var radius: float = 0.0f;
        if (pass == 0u && scene.lightBounds(0u).phi > 0.0f) {
            var pick: float = random(rng); var prob: float = 1.0f; var n: uint = 0u;
            var leaf: uint4 = scene.lightNode(0u);
            while (leaf.x == 0u) {
                let second: uint = scene.lightSecond(n);
                let child: uint = pickChild(manifoldBounds(scene, n + 1u), manifoldBounds(scene, second), v.x,
                    float3(0.0f), pick, prob);
                if (child > 1u) { prob = 0.0f; break; }
                n = select(n + 1u, second, child == 1u); leaf = scene.lightNode(n);
            }
            if (prob > 0.0f && (n > 0u || importance(manifoldBounds(scene, 0u), v.x, float3(0.0f)) > 0.0f)) {
                let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
                let shape: uint = select(0u, leaf.w, scene.lampsUsed());
                // Soft lamp (3): y ~ its sphere, kept iff rayLight(p_k, wo_k) meets its disk
                if (lamp && (shape == 0u || shape == 3u)) {
                    let light: Light = scene.light(leaf.y);
                    soft = shape == 3u && light.variance > 0.0f;
                    if (light.variance == 0.0f) {
                        L_vec = light.position; L_rad = light.color * light.intensity / prob; ok = true;
                    } else {
                        let z: float = 1.0f - 2.0f * random(rng); let r: float = sqrt(max(1.0f - z * z, 0.0f));
                        let a: float = 2.0f * PI * random(rng); let sn: float3 = float3(r * cos(a), r * sin(a), z);
                        L_vec = light.position + light.variance * sn; L_n = -sn; one_sided = true; ok = true;
                        radius = light.variance; L_rad = float3(4.0f * PI * radius * radius / prob);
                        L_hit = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);
                    }
                } else {
                    var tri_idx: uint = UINT_MAX;
                    if (!lamp) tri_idx = scene.triangleOffset(leaf.y) + leaf.z;
                    let t: float3x3 = lightShape(scene, leaf, tri_idx, shape, v.x);
                    let u1: float = random(rng); let u2: float = random(rng); let side: float = sqrt(u1);
                    var uv: float2 = float2(side * (1.0f - u2), side * u2);
                    if (shape == 1u) uv = float2(2.0f * u1 - 1.0f, 2.0f * u2 - 1.0f);
                    else if (shape >= 2u) uv = side * float2(cos(2.0f * PI * u2), sin(2.0f * PI * u2));
                    L_vec = select(1.0f - uv.x - uv.y, 1.0f - side, shape == 0u) * t[0] + uv.x * t[1] + uv.y * t[2];
                    let nm: float3 = cross(t[1] - t[0], t[2] - t[0]); let nlen: float = length(nm);
                    if (nlen > 0.0f) {
                        L_rad = float3(0.5f * nlen * areaOver(shape) / prob); L_n = nm / nlen;
                        L_hit = Hit(uv, leaf.y, tri_idx, uint(lamp), 0.0f); one_sided = lamp; ok = true;
                    }
                }
            }
        } else if (pass == 1u && environmentMapped(scene)) {
            let size: uint2 = scene.environmentCdfSize() - uint2(1u, 0u);
            let row: uint = searchCDF(scene, uint2(size.x, 0u), uint2(0u, 1u), size.y, random(rng));
            let col: uint = searchCDF(scene, uint2(0u, row), uint2(1u, 0u), size.x, random(rng));
            let angles: float2 = (float2(float(col), float(row)) + float2(random(rng), random(rng))) / float2(size)
                * float2(2.0f * PI, PI);
            let dir: float3 = skyFrame(scene, float3(sin(angles.y) * cos(angles.x), cos(angles.y),
                sin(angles.y) * sin(angles.x)));
            let pdf: float = environmentPdf(scene, dir);
            if (pdf > 0.0f) { L_vec = dir; is_distant = true; L_rad = float3(1.0f / pdf); ok = true; }
        }
        if (ok) sum += manifoldSolve(scene, v, L_vec, is_distant, L_rad, L_n, L_hit, one_sided, radius, rng,
            throughput, spectral_weight, soft);
    }
    return sum / q;
}

// Whether a path's emission met is the camera's own ray's, told once: by no replay, nor by a dispersive sample's later
// parts (nextPart), whose straight way is its first one's
[ForceInline] func views<S: IScene>(scene: S, replay: bool, nee_vertex: NEEVertex, path: uint) -> bool {
    return scene.passUsed() && !replay && nee_vertex.has(VERTEX_VIEWED) && extractBits(path, PATH_STRATIFIED, 1u) == 0u;
}

func largest(v: float3) -> float {
    return max(v.x, max(v.y, v.z));
}

// Steps of one stay in subsurface scattering before light leaves, as a test sets them on the CPU
[ForceInline] func subsurfaceSteps() -> uint {
    __target_switch {
    case cpp:
        __requirePrelude("static uint32_t fkSubsurfaceSteps = 200000;\n");
        __intrinsic_asm "(fkSubsurfaceSteps)";
    default: return 200000u;
    }
}

// Of a path's stay in subsurface scattering: its way back out of the body it is in, a ray from within to where it came
// in, 0 past a face; its steps in all, in bodies within each other; its random numbers' state, its walk's steps and
// whether one has seen a lamp; the steps it may still take, past which it is held, to go on there in another launch,
// what its throughput was over what it carried then, and its colors' parting, which a sample's later parts read too
public struct Stay {
    public Ray back;
    public uint taken, state, steps, left;
    public float3 parting; public float top;
    public bool seen, held;
};
// None yet, of a path held after its launch's steps or of one never held
func freshStay(held: bool) -> Stay {
    return Stay(Ray(float3(0.0f), float3(0.0f)), 0u, 0u, 0u, select(UINT_MAX, SUBSURFACE_SLICE, held), float3(0.0f), 0.0f, false,
        false);
}

// Subsurface scattering's walk from hit's ray to the face it leaves its body by: isotropic, vertex b of its path
// however many steps it takes, ended by roulette on carried, what it keeps of the most it came with, a replay's too,
// which takes it alike. Whether roulette ended it. Each flight's channel c by its share of that, p_c = carried_c / sum
// carried, which bounds a long walk of unlike channels:
// PDF(t) = sum_c p_c scatter_c exp(-scatter_c t), P(t > d) = sum_c p_c exp(-scatter_c d)
// lit: the light its steps sample, against their phase rays: at step k with probability 1 / k, weighed by k, as the
// face hides all lights outside it, or at every step once one has seen a lamp, within the body then
// Approximation: past subsurfaceSteps() over
// all walks of its stay, stayed, in one body or several within each other, light flies back to where it came into this
// one (stay, a ray from within) and on, straight through every face, with all it carries
func walkSubsurface<S: IScene>(scene: S, seed: uint, b: uint, competes: bool, filling: uint2, lobe: uint, width: float,
    inout scatter: float3, inout extinction: float3, inout ray: Ray, inout hit: Hit, inout throughput: float3,
    inout lit: float3, inout stay: Stay) -> bool {
    let resumed: bool = stay.held;
    stay.held = false;
    if (!resumed) {
        if (stay.taken == 0u || all(stay.back.unit_direction == float3(0.0f))) {
            stay.back = Ray(ray.origin + 0.5f * hit.distance * ray.unit_direction, - ray.unit_direction);
        }
        stay.taken++;
        stay.state = seed;
        stay.steps = 0u;
        stay.seen = false;
    }
    // What it carries per channel over the most of them, taken from throughput: a turn at the face keeps the shares
    let top: float = select(largest(throughput), stay.top, resumed);
    var carried: float3 = select(float3(1.0f), throughput / top, top > 0.0f);
    throughput = float3(top);
    let phase: float = 0.25f * INV_PI;
    // A mean free path the coordinates cannot hold a step of, as long as 8 of their ulps, or the walk stood still
    let least: float = select(min(1.0f, 1.0f / (largest(extinction) * largest(abs(ray.origin)) * 9.5367432e-7f)), 1.0f, resumed);
    scatter *= least;
    extinction *= least;
    while (hit.instance_index != UINT_MAX) {
        if (stay.left == 0u) {
            stay.held = true;
            stay.top = top;
            break;
        }
        stay.left--;
        let share: float3 = carried / (carried.x + carried.y + carried.z);
        let c: Random = pcg(stay.state);
        let t: Random = pcg(c.state);
        let along: float = -log(1.0f - t.value) / select(select(scatter.x, scatter.y, c.value >= share.x), scatter.z,
            c.value >= share.x + share.y);
        if (!(along < hit.distance) || stay.taken >= subsurfaceSteps()) {
            // Past the bound it leaves with all it carries, whatever its last flight's length
            if (stay.taken >= subsurfaceSteps()) scatter = extinction = float3(0.0f);
            // toHit weighs the last flight by flightWeight's equal shares: theirs over these
            let survived: float3 = exp(- scatter * hit.distance);
            carried *= (survived.x + survived.y + survived.z) / (3.0f * dot(share, survived));
            break;
        }
        carried *= scatter * exp(- extinction * along) / dot(share * scatter, exp(- scatter * along));
        ray.origin += along * ray.unit_direction;
        stay.steps++;
        stay.taken++;
        let u: Random = pcg(t.state);
        let v: Random = pcg(u.state);
        let w: Random = pcg(v.state);
        let q: Random = pcg(w.state);
        stay.state = q.state;
        let taken: float = select(1.0f / float(stay.steps), 1.0f, stay.seen);
        if (w.value < taken) {
            let light: TreeSample = sampleLightTree(scene, ray.origin, float3(0.0f), float3(0.0f), 0.0f,
                true, noiseAddress(stay.state, b), ShadowContext(extinction, extinction, uint4(filling, filling),
                ray.unit_direction, b, lobe, false, along, width, noHit(), false));
            lit += throughput * carried * light.radiance * (phase / taken
                * powerHeuristic(light.density, select(0.0f, phase, competes && light.density > 0.0f)));
            stay.seen = stay.seen || any(light.radiance > float3(0.0f));
        }
        let survival_probability: float = min(largest(carried), 1.0f);
        if (!(q.value < survival_probability)) {
            return true;
        }
        carried /= survival_probability;
        let z: float = 1.0f - 2.0f * u.value;
        let r: float = sqrt(max(1.0f - z * z, 0.0f));
        ray.unit_direction = float3(r * cos(2.0f * PI * v.value), r * sin(2.0f * PI * v.value), z);
        if (stay.taken >= subsurfaceSteps()) ray = stay.back;
        hit = scene.traverseInstanceBVH(ray, true, POW32, false, noHit(), false);
    }
    throughput *= carried;
    return false;
}

[ForceInline] func crossMedium<S: IScene, let RESAMPLE: bool>(scene: S, r: Reservoir, replay: bool, stop: uint, rc: uint, scale: float,
    chain: Reservoir, chain_throughput: float3, is_inside: bool, filling: uint2, inout b: uint, inout ray: Ray,
    inout hit: Hit, inout throughput: float3, inout density: float, inout weight: float3, inout glowed: float3,
    inout scatter_in: float3, inout extinction_in: float3, inout g_in: float, inout width: float, inout spread: float,
    inout prev: Vertex, inout nee_vertex: NEEVertex, inout sel: Selection, wavelength: float,
    spectral_weight: float3, last_b: uint, limits: uint, inout counts: uint, inout manifold_state: uint,
    inout stay: Stay, inout spared: uint, out ended: Shift) -> bool {
    ended = Shift(float3(0.0f), 0.0f);
    let varying: bool = scene.varyingUsed() && any(filling != UINT_MAX);
    var collides: bool = any(scatter_in > 0.0f) && filling.x == UINT_MAX;
    if (filling.x != UINT_MAX) collides = abs(scene.majorant(filling.x)) > 0.0f;
    if (varying && filling.y != UINT_MAX) collides = collides || abs(scene.majorant(filling.y)) > 0.0f;
    if (replay && b == stop && rc == RC_SURFACE && collides) {
        return true;
    }
    if (collides) prev.pdf = 0.0f;
    // Tracking weight and emission up to the next collision
    weight = float3(1.0f);
    glowed = float3(0.0f);
    if (scene.subsurfaceUsed() && g_in == PHASE_SUBSURFACE) {
        // The end no face can put off: a path of more vertices within is cut, with what it carries
        if (spared > SUBSURFACE_TURNS) return true;
        var lit: float3 = float3(0.0f);
        let ends: bool = walkSubsurface(scene, stream(r.seed, b + STREAM_SUBSURFACE), b + 1u, b + 1u <= last_b, filling,
            arrivalLobe(b + 1u, prev.lobe), width, scatter_in, extinction_in, ray, hit, throughput, lit,
            stay);
        if (stay.held) {
            // To go on from there, the light its steps met until then added, unresampled, a replay's path failing: whether
            // a path's walk is held is told by its random numbers alone, so that no reservoir holds an end past one
            if (!replay && b + 1u <= last_b + 1u && withinLimits(counts, limits)) {
                offerEnd<S, RESAMPLE>(scene, sel, chain, END_NEE, UINT_MAX, pathColor(lit, spectral_weight, wavelength),
                    scale, density);
            } else {
                stay.held = false;
            }
            return true;
        }
        if (stay.steps > 0u) {
            scene.scattered(scatter_in, extinction_in);
            b++;
            spared++;
            if (b > last_b + 1u || !withinLimits(counts, limits)) {
                return true;
            }
            let f: float3 = pathColor(lit, spectral_weight, wavelength);
            if (replay && b == stop) {
                if (rc == RC_LIGHT && extractBits(r.path, PATH_TYPE, 3u) == END_NEE && resamplingTarget(f) > 0.0f) {
                    ended = Shift(f, 1.0f);
                }
                return true;
            }
            if (!replay) {
                offerLit<S, RESAMPLE>(scene, sel, extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE, chain, chain,
                    false, b, counts, chain_throughput, float3(0.0f), float3(0.0f), f, END_NEE, scale, density);
            }
            if (ends) {
                return true;
            }
            nee_vertex = NEEVertex(VERTEX_LIT | VERTEX_AROUND | select(0u, VERTEX_LAST, b > last_b), 0.25f * INV_PI,
                ray.origin, float3(0.0f), 0.0f);
            prev = Vertex(LOBE_DIFFUSE, 0.0f, 1.0f, is_inside);
            if (scene.manifoldUsed()) manifold_state = 0u;
            if (coneUsed()) spread += PI;
        }
        weight = flightWeight(scatter_in, extinction_in, hit.distance, false);
        return false;
    }
    while (hit.instance_index != UINT_MAX) {
        var along: float = hit.distance;
        if (varying) {
            var tracking: uint = stream(r.seed, select(b + STREAM_MEDIUM, STREAM_CAMERA, b == UINT_MAX));
            var medium: Medium = Medium(scatter_in, extinction_in, g_in);
            along = track(scene, medium, filling, ray.origin, ray.unit_direction, hit.distance, tracking, weight,
                glowed, MediumRay(prev.lobe == LOBE_NONE, prev.lobe,
                MEDIUM_DEPTH(b), TOLD_LENGTH(nee_vertex.origin, ray.origin + hit.distance
                * ray.unit_direction, hit.distance), 0.0f));
            scatter_in = medium.scatter, extinction_in = medium.extinction, g_in = medium.g;
        } else if (collides) {
            // c = floor(3 u), PDF_c(t) = scatter_c * exp(-scatter_c * t)
            // CDF_c(t) = 1 - exp(-scatter_c * t) = 3 u - c
            // => t = -ln(1 - (3 u - c)) / scatter_c
            along = scatterDistance(scatter_in, 3.0f * draw(noiseAddress(r.seed, b), NOISE_FLIGHT).value);
        }
        if (!(along < hit.distance)) {
            break;
        }
        scene.scattered(scatter_in, extinction_in);
        if (varying && !replay && b + 1u <= last_b) {
            sel.glow += pathColor(throughput * glowed, spectral_weight, wavelength) / density;
            if (views(scene, replay, nee_vertex, r.path)) {
                scene.viewedLight(pathColor(throughput * glowed, spectral_weight, wavelength) * scale / density);
            }
        }
        glowed = float3(0.0f);
        b++;
        if (b > last_b || !withinLimits(counts, limits)) {
            return true;
        }
        ray.origin += along * ray.unit_direction;
        if (!varying) {
            throughput *= flightWeight(scatter_in, extinction_in, along, true);
        } else if (wavelength > 0.0f) {
            throughput *= float3(upsample(weight, wavelength));
        } else {
            throughput *= weight;
        }
        weight = float3(1.0f);
        if (coneUsed()) {
            width += spread * along;
            spread += PI;
        }
        // Light sampled at a scattering vertex generating, or replaying at the stop a path its light sample ends: of one a
        // surface's sky sample ends, none, as a scattering vertex draws none itself
        let sampled: bool = !replay || (b == stop && extractBits(r.path, PATH_TYPE, 3u) == END_NEE);
        var light: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f, 0u, false);
        var f: float3 = float3(0.0f);
        if (sampled) {
            light = sampleLightTree(scene, ray.origin, float3(0.0f), float3(0.0f), 0.0f, true, noiseAddress(r.seed, b)
                , ShadowContext(extinction_in, extinction_in, uint4(filling, filling), ray.unit_direction,
                    TOLD_DEPTH(b), arrivalLobe(b, prev.lobe), false, TOLD_LENGTH(nee_vertex.origin,
                    ray.origin, along), width,
                noHit(), false)
                );
            // radiance = L * T / PDF_light
            // f = throughput * p(mu) * radiance * w_light, w_light = powerHeuristic(PDF_light, p(mu))
            // Delta lights and the last bounce: no competing phase sample, w_light = 1
            let phase: float = phaseHG(g_in, dot(ray.unit_direction, light.dir));
            let competing: float = select(0.0f, phase, b < last_b && light.density > 0.0f);
            f = pathColor(throughput * light.radiance * (phase * powerHeuristic(light.density, competing)),
                spectral_weight, wavelength);
        }
        if (replay && b == stop) {
            if (rc == RC_LIGHT && resamplingTarget(f) > 0.0f) ended = Shift(f, 1.0f);
            return true;
        }
        let manifolds: bool = b < last_b && withinLimits(taken(counts, BOUNCE_VOLUME), limits);
        if (scene.manifoldUsed()) manifold_state = select(0u, 1u, manifolds);
        if (!replay) {
            offerLit<S, RESAMPLE>(scene, sel, extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE, chain, chain, false,
                b, counts, chain_throughput, float3(0.0f), float3(0.0f), f, END_NEE, scale, density);
            if (scene.manifoldUsed()) {
                if (manifolds) {
                    var mv: ManifoldVertex = {};
                    mv.x = ray.origin; mv.in_dir = ray.unit_direction;
                    mv.g_in = g_in; mv.wavelength = wavelength; mv.b = b; mv.last_b = last_b; mv.counts = counts;
                    mv.limits = limits;
                    mv.context = ShadowContext(extinction_in, extinction_in, uint4(filling, filling),
                        ray.unit_direction, TOLD_DEPTH(b), arrivalLobe(b, prev.lobe), false,
                        TOLD_LENGTH(nee_vertex.origin, ray.origin, along), width, noHit(), false);
                    let mf: float3 = scene.manifoldCallable(mv, stream(r.seed, b + STREAM_MANIFOLD), throughput,
                        spectral_weight);
                    if (any(mf != float3(0.0f))) {
                        if (RESAMPLE && !sel.sums) sel.glow += mf / density;
                        else offerLit<S, RESAMPLE>(scene, sel, extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE,
                            chain, chain, false, b, counts, chain_throughput, float3(0.0f), float3(0.0f), mf, END_NEE,
                            scale, density);
                    }
                }
            }
            let survival_probability: float = survivalProbability(abs(throughput), density);
            if (survival_probability < 1.0f && survival_probability < draw(noiseAddress(r.seed, b), NOISE_RR).value) {
                return true;
            }
            density *= survival_probability;
        }
        // The last vertex's light sample takes all light but the sky, which its phase ray brings where it is lit
        var phase_pdf: float = 0.0f;
        ray.unit_direction = samplePhase(g_in, ray.unit_direction, noiseAddress(r.seed, b), phase_pdf);
        counts = taken(counts, BOUNCE_VOLUME);
        nee_vertex = NEEVertex(VERTEX_LIT | VERTEX_AROUND | select(0u, VERTEX_LAST, b >= last_b), phase_pdf, ray.origin,
            float3(0.0f), 0.0f);
        // Scattering vertex: never reconnected, PDF 0 against the sky
        prev = Vertex(LOBE_DIFFUSE, 0.0f, 1.0f, is_inside);
        if (b >= last_b && !skyLit(scene, ray.unit_direction, TOLD_DEPTH(b), prev.lobe)) {
            return true;
        }
        hit = scene.traverseInstanceBVH(ray, true, POW32, false, noHit(), false);
    }
    return false;
}

// A candidate ending at b offered, or without resampling its weight summed alone, rejected as offer rejects it
// Ends past the vertices a reservoir holds, which a stay in a subsurface's body alone reaches, are added unresampled
[ForceInline] func offerEnd<S: IScene, let RESAMPLE: bool>(scene: S, inout sel: Selection, candidate: Reservoir,
    end_type: uint, b: uint, f: float3, scale: float, density: float) {
    let weight: float3 = f * scale / density;
    let last: uint = select(LAST_VERTEX, LAST_VERTEX + 1u, end_type == END_EMIT || end_type == END_POINT);
    if (RESAMPLE && scene.subsurfaceUsed() && !sel.sums && b > last) {
        let w: float = resamplingTarget(weight);
        if (w > 0.0f && w < 3.0e38f) sel.glow += f / density;
    } else if (RESAMPLE) {
        offer(sel, withEnd(candidate, end_type, b, f), weight);
    } else {
        let w: float = resamplingTarget(weight);
        if (w > 0.0f && w < 3.0e38f) sel.color += weight;
    }
}
[ForceInline] func offerLit<S: IScene, let RESAMPLE: bool>(scene: S, inout sel: Selection, chain_found: bool,
    chain: Reservoir, here: Reservoir, footprint: bool, b: uint, counts: uint, chain_throughput: float3, dir: float3,
    radiance: float3, f: float3, end_type: uint, scale: float, density: float) {
    var candidate: Reservoir = chain;
    if (RESAMPLE && chain_found) {
        candidate.radiance = safeDivide(f, chain_throughput);
        candidate.bounces = suffixBounces(counts, chain.bounces, false);
    } else if (RESAMPLE && footprint) {
        candidate = here;
        candidate.path = insertBits(candidate.path, 1u, PATH_NEE, 1u);
        candidate.dir = dir;
        candidate.radiance = radiance;
    } else if (RESAMPLE) {
        // Forced reconnection to the light vertex (Sec. 6.2.3)
        // Forced reconnection to the environment direction
        candidate.path = insertBits(insertBits(chain.path, b + 1u, PATH_K, 5u), RC_LIGHT, PATH_RC, 2u);
    }
    offerEnd<S, RESAMPLE>(scene, sel, candidate, end_type, b, f, scale, density);
}

[ForceInline] func toHit<S: IScene>(scene: S, hit: Hit, replay: bool, viewed: bool, scale: float, filling: uint2, scatter_in: float3,
    extinction_in: float3, weight: float3, glowed: float3, spread: float, density: float, spectral_weight: float3,
    wavelength: float, inout ray: Ray, inout throughput: float3, inout width: float, inout sel: Selection) {
    // Project ray origin to hit point
    ray.origin += hit.distance * ray.unit_direction;
    if (scene.mediaUsed()) {
        // Medium transmittance to the hit, and a varying medium's emission
        if (scene.varyingUsed() && any(filling != UINT_MAX)) {
            if (!replay) {
                sel.glow += pathColor(throughput * glowed, spectral_weight, wavelength) / density;
            }
            if (viewed) {
                scene.viewedLight(pathColor(throughput * glowed, spectral_weight, wavelength) * scale / density);
            }
            throughput *= weight;
        } else if (any(extinction_in > float3(0.0f))) {
            throughput *= flightWeight(scatter_in, extinction_in, hit.distance, false);
        }
    } else if (absorptiveUsed()) {
        throughput *= exp(- extinction_in * hit.distance);
    }
    if (coneUsed()) {
        width += spread * hit.distance;
    }
}

// An escape along ray, which ends the walk: its environment weighed against the sky's light sampling, returned
// replaying, else offered into sel
func escape<S: IScene, let RESAMPLE: bool>(scene: S, r: Reservoir, replay: bool, stop: uint, rc: uint, end: uint, end_type: uint,
    scale: float, chain: Reservoir, chain_throughput: float3, b: uint, ray: Ray, throughput: float3,
    density: float, prev: Vertex, nee_vertex: NEEVertex, spectral_weight: float3, wavelength: float,
    counts: uint, inout sel: Selection) -> Shift {
    let fail: Shift = Shift(float3(0.0f), 0.0f);
    // BSDF sampled escapes share the environment with its next event estimation
    var weight: float = escapeWeight(scene, select(0.0f, nee_vertex.pdf, nee_vertex.has(VERTEX_SKY)),
        ray.unit_direction);
    if (scene.shadowlessUsed() && weight < 1.0f && nee_vertex.has(VERTEX_PASSED)
        && metBy(scene, Ray(nee_vertex.origin + nee_vertex.offset * nee_vertex.smooth_n, ray.unit_direction), POW32,
            true, noHit(), noHit()) != MET_BY_BOTH) {
        weight = select(0.0f, 1.0f, nee_vertex.has(VERTEX_MIRRORED));
    }
    var f: float3 = float3(0.0f);
    if (scene.filmClear() && nee_vertex.has(VERTEX_VIEWED)) {
        if (!replay) scene.viewedSky(pathColor(throughput, spectral_weight, wavelength) * scale / density);
    } else {
        f = pathColor(throughput * environment(scene, ray.unit_direction
            , TOLD_DEPTH(b), prev.lobe | select(0u, LOBE_ESCAPE, scene.flagsEscapes())
            ), spectral_weight, wavelength);
    }
    if (replay) {
        if (b == stop && rc == RC_ENV) {
            return Shift(f * weight / r.jac, density / r.jac);
        }
        if (rc == RC_NONE && end_type == END_ENV && b == end && !(prev.pdf > 0.0f)) {
            return Shift(f * weight, 1.0f);
        }
        return fail;
    }
    var candidate: Reservoir = chain;
    if (RESAMPLE && extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE) {
        // Escaping right after x_k, the shift evaluates the weight with the new incoming direction
        candidate.radiance = safeDivide(f * select(weight, 1.0f, extractBits(chain.path, PATH_K, 5u) == b), chain_throughput);
        candidate.bounces = suffixBounces(counts, chain.bounces, true);
    } else if (RESAMPLE && prev.pdf > 0.0f) {
        // Reconnection to the environment direction, guarded by the roughness threshold only (Sec. 4.2)
        candidate.path = insertBits(insertBits(insertBits(insertBits(chain.path, b + 1u, PATH_K, 5u), RC_ENV, PATH_RC, 2u), prev.lobe, PATH_LOBE_PREV, 3u), select(0u, 1u, prev.inside), PATH_INSIDE, 1u);
        candidate.jac = prev.pdf;
        candidate.dir = ray.unit_direction;
    }
    offerEnd<S, RESAMPLE>(scene, sel, candidate, END_ENV, b, f * weight, scale, density);
    return fail;
}

#ifdef FK_HELD
#define WAVE_LOCALS(X) X(Ray, ray) X(Hit, hit) X(float, spread) X(float, width) \
    X(float3, scatter_in) X(float3, extinction_in) X(float, g_in) X(uint2, filling) X(float3, throughput) \
    X(float, density) X(float, wavelength) X(float3, spectral_weight) X(NEEVertex, nee_vertex) X(Vertex, prev) \
    X(bool, is_inside)
#define WAVE_FIELD(T, n) T n;
public struct WaveState {
    float2 raster;  // First, its 8-byte alignment leaving no tail padding: room for a second media slot in 256 bytes
    WAVE_LOCALS(WAVE_FIELD)
    uint camera_b; uint b; float3 color; float3 glow; uint seed; uint rpath;
    uint manifold_state; uint counts;
};
// What ReSTIR keeps of a path beside its state, 128 bytes: how to reconnect to it and its selection, of a reservoir what a
// path's others don't tell: its seed is the path's, and its weight and confidence come with its end
struct WaveSample { float2 uv; uint instance_index; uint triangle_index; float3 dir; float jac; uint path; uint bounces; };
public struct WaveRestir {
    WaveSample chain; WaveSample sel_r; float3 sel_f; float3 sel_radiance; float3 chain_throughput; float threshold;
    float sel_w_sum; uint sel_random_state;
};
func waveSample(r: Reservoir) -> WaveSample {
    let hit: Hit = reservoirHit(r);
    return WaveSample(hit.uv, hit.instance_index, hit.triangle_index, r.dir, r.jac, r.path, r.bounces);
}
func waveReservoir(s: WaveSample, seed: uint) -> Reservoir {
    var r: Reservoir = emptyReservoir();
    r.seed = seed;
    r.path = s.path;
    r.jac = s.jac;
    withReservoirHit(r, Hit(s.uv, s.instance_index, s.triangle_index, 0u, 0.0f));
    r.dir = s.dir;
    r.bounces = s.bounces;
    return r;
}
// The launch's walk: the vertex to suspend at, whether resumed, whether suspended, not kept
public struct WaveWalk { WaveState s; WaveRestir x; Stay stay; uint stop; bool resume; bool suspended; };
func noWave() -> WaveWalk {
    var w: WaveWalk;
    w.stop = UINT_MAX;
    w.resume = false;
    w.suspended = false;
    w.stay = freshStay(false);
    return w;
}
#endif
[ForceInline] func pathStart(dom: Domain, r: Reservoir, out ray: Ray, out hit: Hit, out spread: float, out width: float,
    out scatter_in: float3, out extinction_in: float3,
    out g_in: float, out filling: uint2, out throughput: float3, out density: float, out is_inside: bool,
    out wavelength: float, out spectral_weight: float3, out nee_vertex: NEEVertex, out threshold: float,
    out prev: Vertex, out chain: Reservoir, out chain_throughput: float3) {
    ray = Ray(dom.x1, normalize(dom.x1 - dom.x0));
    hit = dom.hit;
    spread = 0.0f;
    width = 0.0f;
    // Medium the ray travels in, a varying one's material key or UINT_MAX, and whether facing the ray turned the face
    scatter_in = float3(0.0f);
    extinction_in = float3(0.0f);
    g_in = 0.0f;
    filling = uint2(UINT_MAX);
    if (fullTarget()) {
        // From the camera, its segment to the first hit crossed as any other's, past which dom is read no more
        ray.origin = dom.x0;
        hit.distance = length(dom.x1 - dom.x0);
        spread = dom.spread;
        width = dom.width;
    }
    throughput = float3(1.0f);
    // Replaying the densities of the reconnection, generating the product of Russian roulette survival probabilities
    density = 1.0f;
    is_inside = false;
    wavelength = 0.0f;
    spectral_weight = float3(1.0f);
    // Light sampling at the vertex the ray left, none at the camera
    nee_vertex = NEEVertex(VERTEX_VIEWED, 0.0f, float3(0.0f), float3(0.0f), 0.0f);
    threshold = 0.0f;
    prev = Vertex(LOBE_NONE, 0.0f, 0.0f, false);
    // Template for generated paths reconnecting at the first vertex meeting both footprint criteria
    chain = emptyReservoir();
    chain.seed = r.seed;
    chain.path = insertBits(0u, extractBits(r.path, PATH_STRATIFIED, 8u), PATH_STRATIFIED, 8u);
    chain_throughput = float3(0.0f);
}

// The direction the F line leaves by, come along d + parting to the facet that sends the d line from d to dir, less dir;
// where it doesn't pass, wide apart
func partingPast(parting: float3, d: float3, dir: float3, refracted: bool, eta: float2, material: Material) -> float3 {
    let ior: float = dispersedIor(material.ior, material.dispersion, LINE_F);
    let at_f: float2 = select(eta, float2(select(eta.x, ior, eta.x == material.ior), select(eta.y, ior,
        eta.y == material.ior)), refracted);
    // A facet's normal against d: eta_i d - eta_o dir refracted, d - dir mirrored
    var h: float3 = normalize(select(d - dir, eta.x * d - eta.y * dir, refracted));
    h *= - sign(dot(h, d));
    let v: float3 = normalize(d + parting);
    let c: float = - dot(v, h);
    if (!refracted) {
        return v + 2.0f * c * h - dir;
    }
    let ratio: float = at_f.x / at_f.y;
    let k: float = 1.0f - ratio * ratio * (1.0f - c * c);
    if (!(k > 0.0f)) {
        return float3(1.0f);
    }
    return ratio * v + (ratio * c - sqrt(k)) * h - dir;
}

// Walk a path from dom. Generating, every path is resampled into sel with its reconnection vertex (Sec. 6.1).
// Replaying, the hybrid shift maps r into dom (Sec. 2.3) and returns f * |J| (Eq. 2), 0 outside its image.
[ForceInline] public func walk<S: IScene, let RESAMPLE: bool = true, let REGEN: bool = false>(scene: S, dom: Domain,
    r: Reservoir, replay: bool, scale: float, inout sel: Selection) -> Shift {
#ifdef FK_HELD
    var wave: WaveWalk = noWave();
    return walkPaths<S, REGEN, RESAMPLE>(scene, dom, r, replay, scale, sel, wave);
#else
    return walkPaths<S, REGEN, RESAMPLE>(scene, dom, r, replay, scale, sel);
#endif
}

func walkPaths<S: IScene, let REGEN: bool, let RESAMPLE: bool = true, let REPLAY: bool = RESAMPLE>(scene: S,
    first: Domain, first_r: Reservoir, replay: bool, scale: float, inout sel: Selection
#ifdef FK_HELD
    , inout wave: WaveWalk
#endif
    ) -> Shift {
    let replay: bool = REPLAY && replay;
    var dom: Domain = first;
    var r: Reservoir = first_r;
    // Of a path not replayed its jac: 0, 1 once it met dispersive glass, 2 where its colours parted
    var fail: Shift = Shift(float3(0.0f), 0.0f);
    let end: uint = extractBits(r.path, PATH_END, 5u);
    let k: uint = extractBits(r.path, PATH_K, 5u);
    let rc: uint = extractBits(r.path, PATH_RC, 2u);
    let end_type: uint = extractBits(r.path, PATH_TYPE, 3u);
    // Replaying stops sampling at x_k-1 for reconnections and at the path end otherwise
    let stop: uint = select(k - 1u, end + select(0u, 1u, end_type == END_ENV), rc == RC_NONE);
    let rc_hit: Hit = reservoirHit(r);
    var ray: Ray;
    var hit: Hit;
    var spread: float;
    var width: float;
    var scatter_in: float3;
    // Varying medium's tracking weight and emission up to the hit
    var weight: float3 = float3(0.0f);
    var glowed: float3 = float3(0.0f);
    var extinction_in: float3;
    var g_in: float;
    var filling: uint2;
    var turned: bool = false;
    var throughput: float3;
    var density: float;
    var is_inside: bool;
    var wavelength: float;
    var spectral_weight: float3;
    // The F line's direction less the d line's along P_d, not 0 once it met dispersive glass
    var parting: float3 = float3(0.0f);
    var nee_vertex: NEEVertex;
    var threshold: float = 0.0f;
    var reconnection: float3 = float3(0.0f);
    var prev: Vertex;
    var chain: Reservoir = emptyReservoir();
    var chain_throughput: float3 = float3(0.0f);
#ifdef FK_HELD
    if (wave.resume) {
#define WAVE_LOAD(T, n) n = wave.s.n;
        WAVE_LOCALS(WAVE_LOAD)
        if (RESAMPLE) {
            chain = waveReservoir(wave.x.chain, r.seed);
            chain_throughput = wave.x.chain_throughput;
            threshold = wave.x.threshold;
        }
        // Constant where the scene has no volume or dispersion, a resumed path's too
        if (!scene.mediaUsed()) { scatter_in = float3(0.0f); extinction_in = float3(0.0f); g_in = 0.0f; }
        if (!scene.varyingUsed()) filling = uint2(UINT_MAX);
        if (!scene.dispersionUsed()) { wavelength = 0.0f; spectral_weight = float3(1.0f); }
        else if (wavelength == 0.0f) { parting = spectral_weight; fail.jac = select(0.0f, 1.0f, any(parting != float3(0.0f))); }
    } else
#endif
    {
        pathStart(dom, r, ray, hit, spread, width, scatter_in, extinction_in, g_in, filling,
            throughput, density, is_inside, wavelength, spectral_weight, nee_vertex, threshold, prev, chain,
            chain_throughput);
        if (scene.pathTold()) nee_vertex.origin = ray.origin;
    }
    var camera_b: uint = UINT_MAX;
    // Bounces by kind against Cycles' limits, past which a vertex meets emission alone, as one past T transparent
    // passes, T = 0 as 1
    var counts: uint = 0u;
    var manifold_state: uint = 0u;
    var limits: uint = scene.bounceLimits();
    if (extractBits(limits, BOUNCE_TRANSPARENT, 5u) > 0u) {
        limits -= 1u << BOUNCE_TRANSPARENT;
    }
    // The camera's segment through its medium is still to cross, at each path's start
    var camera_pending: bool = fullTarget();
#ifdef FK_HELD
    if (wave.resume) {
        counts = wave.s.counts;
        camera_pending = false;
        if (scene.manifoldUsed()) manifold_state = wave.s.manifold_state;
    }
#endif
    var raster: float2 = dom.raster;
    var path_done: bool = false;
    // The vertices stays in subsurface scattering spare the bounces
#ifdef FK_RESTIR_PASSES
    var stay: Stay = freshStay(replay && scene.pools());
#else
    var stay: Stay = freshStay(false);
#endif
    var spared: uint = 0u;
#ifdef FK_HELD
    if (!replay) stay = wave.stay;
    if (wave.resume) {
        camera_b = wave.s.camera_b;
        raster = wave.s.raster;
        if (scene.subsurfaceUsed()) {
            spared = wave.s.manifold_state >> 8u;
            manifold_state &= 7u;
            if (scene.dispersionUsed() && stay.held) parting = stay.parting;
        }
    }
    for (var b: uint = select(camera_b + 1u, wave.s.b, wave.resume); ; b++) {
#else
    for (var b: uint = camera_b + 1u; ; b++) {
#endif
        if (REGEN && path_done) {
#ifdef FK_RESTIR_PASSES
            if (replay || !sel.sums || !scene.regenerates() || scene.samples() != 1u) {
                break;
            }
            // Asked apart: in one condition with those above, a compiler keeps the last path's dom along the whole walk
            if (!nextPath(scene, sel, scale, float3(0.0f), fail.jac, r, dom)) {
                break;
            }
            fail.jac = 0.0f;
            parting = float3(0.0f);
            pathStart(dom, r, ray, hit, spread, width, scatter_in, extinction_in, g_in, filling,
                throughput, density, is_inside, wavelength, spectral_weight, nee_vertex, threshold, prev,
                chain, chain_throughput);
            if (scene.pathTold()) nee_vertex.origin = ray.origin;
            camera_pending = fullTarget();
            raster = dom.raster;
            b = 0u;
            counts = 0u;
            manifold_state = 0u;
            stay = freshStay(false);
            spared = 0u;
            path_done = false;
#else
            break;
#endif
        }
        if (camera_pending || (scene.subsurfaceUsed() && stay.held)) {
            // Or on with a walk in subsurface scattering where it was held, b the vertex before it
            let on: bool = scene.subsurfaceUsed() && stay.held;
            camera_pending = false;
            // Camera medium: scattering vertices count from b = 0, the camera at UINT_MAX
            if (!on) b = UINT_MAX;
            if (scene.cameraMediaUsed() && !on) {
                let camera: Medium = scene.cameraMedium(ray.unit_direction, hit.distance, filling);
                scatter_in = camera.scatter;
                extinction_in = camera.extinction;
                g_in = camera.g;
            }
            if (!scene.varyingUsed()) filling = uint2(UINT_MAX);
            var ended: Shift = {};
            // A camera in no medium has none to cross, nor, in a scene of none, its escape before the walk's own
            let in_medium: bool = on || (scene.cameraMediaUsed()
                && (any(extinction_in != float3(0.0f)) || any(filling != uint2(UINT_MAX))));
            if (in_medium && crossMedium<S, RESAMPLE>(scene, r, replay, stop, rc, scale, chain, chain_throughput,
                is_inside, filling, b, ray, hit, throughput, density, weight, glowed, scatter_in, extinction_in, g_in,
                width, spread, prev, nee_vertex, sel, wavelength, spectral_weight,
                lastVertex(scene, counts, RESAMPLE && !sel.sums) + spared, limits, counts, manifold_state, stay,
                spared, ended) && (replay || !stay.held)) {
                if (!REGEN || replay) {
                    if (scene.dispersionUsed() && !replay) return fail;
                    return ended;
                }
                path_done = true;
                continue;
            }
            if (!stay.held && (on || scene.cameraMediaUsed()) && hit.instance_index == UINT_MAX) {
                let escaped: Shift = escape<S, RESAMPLE>(scene, r, replay, stop, rc, end, end_type, scale,
                    chain, chain_throughput, b, ray, throughput, density, prev, nee_vertex, spectral_weight,
                    wavelength, counts, sel);
                if (!REGEN || replay) {
                    if (scene.dispersionUsed() && !replay) return fail;
                    return escaped;
                }
                path_done = true;
                continue;
            }
            if (!scene.subsurfaceUsed() || !stay.held) {
                toHit(scene, hit, replay, views(scene, replay, nee_vertex, r.path), scale, filling, scatter_in, extinction_in,
                    weight, glowed, spread, density, spectral_weight, wavelength, ray, throughput, width, sel);
                if (!on) camera_b = b;
                b++;
            }
        }
#ifdef FK_HELD
        if (b >= wave.stop || (scene.subsurfaceUsed() && stay.held)) {
            // No wavelength, no weight of it: in its place what the path knows of its parting
            if (scene.dispersionUsed() && wavelength == 0.0f) spectral_weight = parting;
#define WAVE_SAVE(T, n) wave.s.n = n;
            WAVE_LOCALS(WAVE_SAVE)
            if (RESAMPLE) {
                wave.x.chain = waveSample(chain);
                wave.x.chain_throughput = chain_throughput;
                wave.x.threshold = threshold;
            }
            wave.s.camera_b = camera_b; wave.s.raster = raster; wave.s.b = b;
            wave.s.manifold_state = manifold_state | spared << 8u; wave.s.counts = counts;
            // Read for reconnections alone: without resampling none kept across the walk to be stored
            if (!RESAMPLE) { wave.s.prev = Vertex(prev.lobe, 0.0f, 0.0f, false); wave.s.camera_b = 0u; }
            stay.parting = parting;
            wave.stay = stay;
            wave.suspended = true;
            return fail;
        }
#endif
        let at_raster: float2 = raster; raster = float2(-1.0f);
        let point_light_lighting: bool = scene.lampsUsed() && hit.is_point_light == 1u;
        if (replay && b == end && !(scene.subsurfaceUsed() && g_in == PHASE_SUBSURFACE)
            && end > lastVertex(scene, counts, RESAMPLE && !sel.sums) + spared
            + select(0u, 1u, end_type == END_EMIT || end_type == END_POINT)) {
            return fail;
        }
        // A reconnection ray meeting another surface first is not in the image of the shift
        if (replay && rc == RC_SURFACE && b == k
            && (hit.instance_index != rc_hit.instance_index || hit.triangle_index != rc_hit.triangle_index)) {
            return fail;
        }
        var surface: Surface = emptySurface();
        // Smooth normal the surface emits along, before it faces the ray
        var front_n: float3 = float3(0.0f);
        var scatter: bool = false;
        var straight: bool = false;
        var geometry_density: float = 0.0f;
        var inner: bool = false;
        var leaves: bool = false;
        if (!point_light_lighting) {
            let passed: uint = PASSED_CLEAR;
            let from_last: float = TOLD_LENGTH(nee_vertex.origin, ray.origin, 0.0f);
            surface = scene.surfaceAtPath(hit, ray.origin, noiseAddress(r.seed, b), width, b, arrivalLobe(b, prev.lobe), ray.unit_direction
                , at_raster, passed, from_last);
            // A subsurface's face from within its body, where the light may turn back, or from another it lies in: no
            // such face and no walk within is a bounce to any limit, as they belong to the one event that entered
            inner = scene.subsurfaceUsed() && g_in == PHASE_SUBSURFACE && surfaceEncloses(surface)
                && (surfaceVolume(surface).g == PHASE_SUBSURFACE || arrivesBehind(ray.unit_direction, surface.geometry_n));
            if (!scene.subsurfaceUsed() || g_in != PHASE_SUBSURFACE) stay.taken = 0u;
            if (inner) {
                spared++;
                stay.left -= min(stay.left, SUBSURFACE_FACE);
            }
            // Past the walk's bound no closure is left to turn it back, and no light was sampled through these faces before
            leaves = inner && stay.taken >= subsurfaceSteps();
            if (leaves) passedStraight(surface);
            nee_vertex.flags = select(nee_vertex.flags, 0u, leaves);
            if (coverageUsed() && surfaceCoverage(surface) < 1.0f) {
                uncovered(surface, draw(noiseAddress(r.seed, b), NOISE_COVERAGE).value);
            }
            front_n = surface.smooth_n;
            if (scene.mediaUsed()) {
                turned = facingSign(surface.material.transmission, surface.geometry_n, ray.unit_direction) < 0.0f;
            }
            is_inside = surface.material.transmission > 0.0f && arrivesBehind(ray.unit_direction, surface.geometry_n);
            facingRay(surface, ray.unit_direction);
            // The way through closed glass the path entered is absorbed already, unlike through glass it starts in or a pane's
            if (is_inside && (!absorptiveUsed() || scene.mediaUsed() || all(extinction_in == float3(0.0f)))) {
                throughput *= beerLambert(hit.distance, select(surface.material.absorption,
                    float3(upsample(surface.material.absorption, wavelength)), wavelength > 0.0f));
            }
            scatter = !surface.skip;
            // PDF_area = PDF_solid_angle * |cos_theta| / distance^2
            // => PDF_area / PDF_solid_angle = |dot(geometry_n, direction)| / distance^2
            geometry_density = abs(dot(surface.geometry_n, ray.unit_direction)) / (hit.distance * hit.distance);
            if (b == camera_b + 1u) {
                // Primary ray footprint (Eq. 5) of the camera's hit
                threshold = RESTIR_FOOTPRINT / geometry_density;
            }
        }
        // Formed again past the hit's shading and past the trace, not kept across them
        var last_b: uint = lastVertex(scene, counts, RESAMPLE && !sel.sums) + spared;
        let footprint: bool = scatter && prev.pdf > 0.0f && prev.pdf * geometry_density * threshold <= 1.0f
            && !(scene.manifoldUsed() && scene.isManifoldCaster(hit));
        let n_dot_v: float = dot(surface.smooth_n, - ray.unit_direction);
        // First dispersive hit: P_d keeps its colours; its parts draw λ from the seed and the sample's stratum
        // f_c = integral w_c(λ) f(λ) dλ ≈ w_c(λ) / p(λ) * f(λ)
        // u = (stratum + jitter) / 128, jitter uniform: u is uniform, its strata spread over the pixel's samples
        if (scene.dispersionUsed() && wavelength == 0.0f && scatter && dispersive(surface.material)) {
            if (!any(parting != float3(0.0f))) parting = float3(LEAST_NORMAL);
            if (!replay) fail.jac = 1.0f;
            if (extractBits(r.path, PATH_STRATIFIED, 1u) == 1u) {
                let drawn: float2 = sampleWavelength((float(extractBits(r.path, PATH_STRATUM, 7u))
                    + pcg(stream(r.seed, STREAM_WAVELENGTH)).value) / 128.0f);
                wavelength = drawn.x;
                spectral_weight = wavelengthWeights(drawn.x) / drawn.y;
                throughput = float3(upsample(throughput, wavelength));
                scatter_in = float3(upsample(scatter_in, wavelength));
                extinction_in = float3(upsample(extinction_in, wavelength));
                wavelength += float(extractBits(r.path, PATH_FLAT, 1u));
            }
        }
        var material: Material = pathMaterial(surface.material, wavelength);
        let hair: bool = scene.hairUsed() && dot(surfaceHair(surface), surfaceHair(surface)) > 0.0f;
        // Light sampled all around: hair, translucent surfaces and transmitting surfaces
        let sided: bool = hair || isTranslucent(material) || material.transmission > 0.0f;
        // The vertex's eta and facets, drawn once for its light, its sky and its bounce; hair's facets for its sky
        // alone
        var eta: float2 = wavelengthEta(material, n_dot_v, wavelength); // A mix's: its picked closure's for its bounce
        let mixed: bool = fullTarget() && surfaceClosureCount(surface) >= 2u && !leaves;
        // Within the bounces: light and a bounce; past them: emission and passes through IOR 1; past those: emission
        let live: bool = b <= last_b && withinLimits(counts, limits);
        let passing: bool = !live && b < LAST_VERTEX
            && extractBits(counts, BOUNCE_TRANSPARENT, 5u) <= extractBits(limits, BOUNCE_TRANSPARENT, 5u)
            && (!scatter || (!hair && (mixed || (material.transmission > 0.0f && material.ior == 1.0f))));
        var facets: Facets = Facets(float3(0.0f), float3(0.0f));
        if (!hair && !mixed && scatter && (live || passing)) facets = drawFacets(ray.unit_direction, surface.smooth_n,
            material, surface.random_state);
        var nee: bool = scatter && live;
        if (nee && mixed) nee = closuresNEE(surfaceClosureOffset(surface), surfaceClosureCount(surface), wavelength,
            n_dot_v);
        else if (nee) nee = neeDecision(material, n_dot_v, eta.x, eta.y);
        let at_caster: bool = scene.manifoldUsed() && !point_light_lighting && scatter && scene.isManifoldCaster(hit);
        // manifold_state s > 0: chain left x s - 1 casters back; casters s <= MANIFOLD_CHAIN and lights past: SMS only
        let manifold_from_x: bool = at_caster && manifold_state >= 1u && manifold_state <= MANIFOLD_CHAIN;
        let caster_refracting: bool = material.transmission > 0.0f && material.ior != 1.0f;
        let skip_slot: uint = select(6u, select(2u, 1u, caster_refracting), manifold_from_x);
        // Sky light past one caster is SMS's; past two or more, the path tracer's
        let sky_skip: uint = select(6u, skip_slot, manifold_state == 1u);
        // Emission met, of the surface or a point light, weighted against light sampling at the vertex the ray left
        var emission: float3 = emitted(scene, material.emissive, ray.unit_direction, front_n);
        if (point_light_lighting) {
            let depth: uint = TOLD_DEPTH(b);
            let from_last: float = TOLD_LENGTH(nee_vertex.origin, ray.origin, 0.0f); // No less than the hit's distance
            emission = scene.calculatePointLightContrib(hit.instance_index, ray.unit_direction, depth,
                arrivalLobe(b, prev.lobe), max(from_last, hit.distance));
        }
        if (scene.manifoldUsed() && manifold_state >= 2u && (point_light_lighting || scene.lightSlot(hit) != UINT_MAX)) {
            emission = float3(0.0f);
        }
        // A replay uses emission and light sampling from its stop on alone
        let used: bool = !replay || b >= stop;
        // Power heuristic of BSDF sampling at the vertex the ray left against light sampling of the point met; 0 past a
        // last vertex, whose light sample took all light at weight 1, its PDF 0
        if (used && nee_vertex.has(VERTEX_LIT) && rgb_to_greyscale(emission) > 0.0f) {
            let start: float3 = nee_vertex.origin + nee_vertex.offset * nee_vertex.smooth_n;
            let density: float = lightPdf<S, REGEN>(scene, nee_vertex.origin,
                select(nee_vertex.smooth_n, float3(0.0f), nee_vertex.has(VERTEX_AROUND)), start, scene.lightSlot(hit),
                ray.origin);
            var share: float = select(powerHeuristic(nee_vertex.pdf, density), 0.0f,
                nee_vertex.has(VERTEX_LAST) || nee_vertex.pdf == 0.0f);
            // Past a surface shadow rays pass by, a light that light sampling picks is its sample's alone, past its own
            // glow the path's; one it never picks, as a strand's, stays the path's
            if (scene.shadowlessUsed() && nee_vertex.has(VERTEX_PASSED) && !nee_vertex.has(VERTEX_LAST)
                && density > 0.0f) {
                let met: uint = metBy(scene, Ray(start, ray.unit_direction), shadowLength(ray.origin - start),
                    any(nee_vertex.smooth_n != float3(0.0f)), noHit(), hit);
                if (met != MET_BY_BOTH) share = select(1.0f, 0.0f, met == MET_BY_SHADOWS
                    && !nee_vertex.has(VERTEX_MIRRORED));
            }
            emission *= share;
        }
        // Replaying the suffix after the reconnection vertex up to the emission it ends at
        if (replay && rc == RC_SURFACE && b > k && b == end && (end_type == END_EMIT || end_type == END_POINT)) {
            if (point_light_lighting != (end_type == END_POINT)) {
                return fail;
            }
            return Shift(pathColor(throughput * emission, spectral_weight, wavelength) / r.jac, density / r.jac);
        }
        let chain_found: bool = RESAMPLE && extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE;
        // Reconnection at this vertex for paths ending here
        var here: Reservoir = chain;
        if (RESAMPLE && !replay && !sel.sums && !chain_found && footprint) {
            here.path = insertBits(insertBits(insertBits(insertBits(chain.path, b, PATH_K, 5u), RC_SURFACE, PATH_RC, 2u), prev.lobe, PATH_LOBE_PREV, 3u), select(0u, 1u, prev.inside), PATH_INSIDE, 1u);
            here.jac = prev.pdf * geometry_density;
            withReservoirHit(here, hit);
        }
        let arrived: bool = replay && rc == RC_SURFACE && b == k;
        // Light sampled once: for the replayed sample at the reconnection vertex, the forced reconnection, or the walk
        let forced: bool = b == stop && rc == RC_LIGHT && !footprint && end_type != END_SKY;
        let replayed: bool = select(forced, k == end && end_type == END_NEE && footprint, arrived);
        let samples_light: bool = nee && select(scatter, replayed, replay);
        var light: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f, 0u, false);
        var lit: float3 = float3(0.0f);
        var context: ShadowContext = ShadowContext(float3(0.0f), float3(0.0f), uint4(0u), float3(0.0f), 0u, 0u, false,
            0.0f, 0.0f, noHit(), false);
        if (nee && used) {
            context = shadowContext(scene, surface, turned, extinction_in, filling, ray.unit_direction, b,
                arrivalLobe(b, prev.lobe), hit.distance, width, hit, hair);
            if (scene.pathTold()) {
                context.depth = TOLD_DEPTH(b);
                context.length = distance(nee_vertex.origin, ray.origin);
            }
        }
        if (samples_light) {
            let light_n: float3 = select(surface.smooth_n, float3(0.0f), hair);
            light = sampleLightTree(scene, ray.origin, light_n, surface.geometry_n, surface.geometry_offset, sided, noiseAddress(r.seed, b)
                , context
                );
            if (any(light.radiance != float3(0.0f))) {
                let competing: bool = b < last_b;
                if (hair) lit = hairLight(scene, surface, ray.unit_direction, light, competing); else
                if (mixed) lit = closuresLight(ray.unit_direction, light, surface, wavelength, competing);
                else lit = lightBSDF(ray.unit_direction, light, surface.smooth_n, surface.geometry_n, material, eta.x, eta.y,
                    competing, facets, surface.random_state, skip_slot);
                if (!hair && competing) lit += mirroredLight(ray.unit_direction, light, surface, material, eta,
                    wavelength, facets);
            }
        }
        if (arrived) {
            // The stored path takes over at the reconnection vertex
            if (!footprint) {
                return fail;
            }
            throughput *= geometry_density;
            density *= geometry_density;
            if (k == end && end_type == END_EMIT) {
                return Shift(pathColor(throughput * emission, spectral_weight, wavelength) / r.jac, density / r.jac);
            }
            // Light sampling at the reconnection vertex replays its random numbers, as the light may have moved
            if (k == end && end_type == END_NEE) {
                if (!nee || !(rgb_to_greyscale(light.radiance) > 0.0f)) {
                    return fail;
                }
                return Shift(pathColor(throughput * lit, spectral_weight, wavelength) / r.jac, density / r.jac);
            }
            if (k == end && end_type == END_SKY) {
                if (!nee) {
                    return fail;
                }
                if (hair) facets = drawFacets(ray.unit_direction, surface.smooth_n, material, surface.random_state);
                let competing: bool = b < last_b && !(scene.shadowlessUsed()
                    && skyPassed(scene, ray.origin, surface, is_inside, r.dir));
                var sky_f: float3 = skySeenPast(scene, ray.unit_direction, r.dir, surface, wavelength, eta, is_inside,
                    facets, environmentPdf(scene, r.dir), competing, b, sky_skip);
                if (!hair && competing) sky_f += mirroredSky(scene, ray.unit_direction, r.dir, surface, wavelength, eta,
                    facets, environmentPdf(scene, r.dir), b);
                return Shift(pathColor(throughput * (sky_f * r.radiance), spectral_weight, wavelength) / r.jac,
                    density / r.jac);
            }
            if (nee != (extractBits(r.path, PATH_NEE, 1u) == 1u)) {
                return fail;
            }
        } else if (replay && b == stop && (!scatter || (rc != RC_SURFACE && rc != RC_ENV))) {
            if (rc == RC_LIGHT && nee && !footprint && end_type == END_SKY) {
                if (hair) {
                    return fail;
                }
                // Forced reconnection to the environment direction, drawn independently of the vertex (unit Jacobian)
                let sky: SkySample = sampleSky(scene, ray, surface, wavelength, eta, is_inside, noiseAddress(r.seed, b), facets,
                    b < last_b , context, sky_skip
                    );
                return Shift(pathColor(throughput * sky.color, spectral_weight, wavelength), 1.0f);
            }
            if (rc == RC_LIGHT && nee && !footprint) {
                // Forced reconnection to the light vertex of next event estimation (Sec. 6.2.3), the point its replayed
                // random numbers pick again (unit Jacobian)
                if (!(rgb_to_greyscale(light.radiance) > 0.0f)) {
                    return fail;
                }
                return Shift(pathColor(throughput * lit, spectral_weight, wavelength), 1.0f);
            }
            // A point light met, or emission seen right after a vertex, against its next event estimation
            if (rc == RC_NONE && ((end_type == END_POINT && point_light_lighting)
                || (end_type == END_EMIT && scatter && !footprint))) {
                return Shift(pathColor(throughput * emission, spectral_weight, wavelength), 1.0f);
            }
            return fail;
        } else if (!replay && scatter) {
            if (any(emission != float3(0.0f)) && views(scene, replay, nee_vertex, r.path)) {
                scene.viewedLight(pathColor(throughput * emission, spectral_weight, wavelength) * scale / density);
            }
            // Emission seen directly carries no randomness to resample, shading adds it
            if (b > 0u && any(emission != float3(0.0f))) {
                // here is the chain but where it reconnects here, which no found chain does
                var candidate: Reservoir = here;
                if (chain_found) {
                    candidate.radiance = safeDivide(throughput * emission, chain_throughput);
                }
                let f: float3 = pathColor(throughput * emission, spectral_weight, wavelength);
                offerEnd<S, RESAMPLE>(scene, sel, candidate, END_EMIT, b, f, scale, density);
            }
            else if (b == 0u) {
                sel.glow += pathColor(throughput * emission, spectral_weight, wavelength);
            }
            if (nee && any(lit != float3(0.0f))) {
                offerLit<S, RESAMPLE>(scene, sel, chain_found, chain, here, footprint, b, counts, chain_throughput,
                    light.dir, light.radiance, pathColor(throughput * lit, spectral_weight, wavelength), END_NEE,
                    scale, density);
            }
            if (nee && !hair && environmentMapped(scene)) {
                let sky: SkySample = sampleSky(scene, ray, surface, wavelength, eta, is_inside, noiseAddress(r.seed, b), facets,
                    b < last_b, context, sky_skip);
                if (any(sky.color != float3(0.0f))) offerLit<S, RESAMPLE>(scene, sel, chain_found, chain, here,
                    footprint, b, counts, chain_throughput, sky.dir, sky.radiance, pathColor(throughput * sky.color,
                    spectral_weight, wavelength), END_SKY, scale, density);
            }
            if (scene.manifoldUsed() && nee && !hair && !at_caster && b < last_b) {
                var mv: ManifoldVertex = {};
                mv.x = ray.origin; mv.in_dir = ray.unit_direction;
                mv.is_surface = true; mv.is_inside = is_inside; mv.mixed = mixed;
                mv.wavelength = wavelength; mv.surface = surface; mv.material = material;
                mv.eta = eta; mv.facets = facets; mv.context = context; mv.b = b; mv.last_b = last_b; mv.counts = counts;
                mv.limits = limits;
                let mf: float3 = scene.manifoldCallable(mv, stream(r.seed, b + STREAM_MANIFOLD), throughput,
                    spectral_weight);
                if (any(mf != float3(0.0f))) {
                    if (RESAMPLE && !sel.sums) sel.glow += mf / density;
                    else offerLit<S, RESAMPLE>(scene, sel, chain_found, chain, here, footprint, b, counts,
                        chain_throughput, float3(0.0f), float3(0.0f), mf, END_NEE, scale, density);
                }
            }
        }
        if (scatter && (live || passing)) {
            // Replaying, x_k-1 connects to the reconnection vertex and x_k leaves along the stored direction with the stored lobes
            let connect: bool = replay && b == stop;
            var lobe_index: uint = select(extractBits(r.path, PATH_LOBE_PREV, 3u), extractBits(r.path, PATH_LOBE, 3u), arrived);
            var dir: float3 = r.dir;
            var refracted: bool = lobe_index == LOBE_REFRACT;
            var wrong_side: bool = false;
            // Minus the pdf of a ray that rough glass's facets bounced on
            var bounced: float = 0.0f;
            // Sample leaving this vertex, without density when sampled to the wrong side of the face
            var lobe: SampleBSDF = SampleBSDF();
            var closure_total: float = 1.0f;
            if (mixed && !hair) {
                let picked: ClosurePick = closuresPick(ray.unit_direction, surface.smooth_n, surfaceClosureOffset(surface),
                    surfaceClosureCount(surface), wavelength, surface.random_state);
                closure_total = picked.total;
                if (closure_total > 0.0f) {
                    material = picked.material;
                    facets = picked.facets;
                    eta = picked.eta;
                }
            }
            if (connect) {
                if (is_inside != (extractBits(r.path, PATH_INSIDE, 1u) == 1u)) {
                    return fail;
                }
                if (rc == RC_SURFACE) {
                    reconnection = scene.hitPosition(rc_hit);
                }
                // A translucent material's diffuse lobe connects through to the other side of its smooth normal too
                refracted = refracted || (isTranslucent(material) && lobe_index == LOBE_DIFFUSE && dot(surface.smooth_n, select(r.dir, reconnection - ray.origin, rc == RC_SURFACE)) * n_dot_v < 0.0f);
                if (rc == RC_SURFACE) {
                    dir = normalize(reconnection - (ray.origin + surface.geometry_offset * select(surface.smooth_n, - surface.smooth_n, is_inside != refracted)));
                }
                // The path tracer samples again or mirrors directions sampled to the wrong side of the face, which no density reaches
                if (!hair && wrongSide(is_inside, refracted, dir, surface.geometry_n)) {
                    return fail;
                }
            } else if (!arrived) {
                var bsdf_sampled: SampleBSDF;
                if (hair) bsdf_sampled = scene.sampleHair(surfaceHair(surface), material.albedo,
                    material.specular_tint, ray.unit_direction, surface.random_state); else
                bsdf_sampled = sampleBSDF(ray.unit_direction, surface.smooth_n, material, eta.x, eta.y, facets,
                    surface.random_state, float2(0.0f));
                // No closure of any weight, or a hair sample of no density: the path ends
                if (!(select(closure_total, bsdf_sampled.pdf, hair) > 0.0f)) {
                    if (!REGEN || replay) {
                        return fail;
                    }
                    path_done = true;
                    continue;
                }
                // Rays sampled to the wrong side of the face are sampled again or mirrored, as the path tracer's
                wrong_side = !hair && wrongSide(is_inside, bsdf_sampled.refracted, bsdf_sampled.unit_direction, surface.geometry_n);
                if (wrong_side) turnToSide(bsdf_sampled, ray.unit_direction, surface.smooth_n, surface.geometry_n, material,
                    eta, facets);
                if (fullTarget() && wrong_side) scatterBack(bsdf_sampled, surface);
                if (mixed && !hair) {
                    bsdf_sampled.throughput *= closure_total;
                }
                lobe_index = bsdf_sampled.lobe;
                dir = bsdf_sampled.unit_direction;
                refracted = bsdf_sampled.refracted;
                lobe = bsdf_sampled;
                // Bounced on, a ray has no density for reuse, only its last bounce's against the light samples; in a
                // mix, whose light samples hold no such bounces, it counts as one turned back
                bounced = select(min(bsdf_sampled.pdf, 0.0f), 0.0f, wrong_side);
                wrong_side = wrong_side || (mixed && bounced < 0.0f);
                lobe.pdf = select(max(bsdf_sampled.pdf, 0.0f), 0.0f, wrong_side);
            }
            // Connections evaluate the given direction
            if (connect || arrived) {
                if (hair) {
                    lobe = scene.connectHair(surfaceHair(surface), material.albedo, material.specular_tint, ray.unit_direction,
                        dir);
                } else
                if (!mixed || closure_total > 0.0f) {
                    var throughputs: float3[6];
                    var pdfs: float[6];
                    let crossing: bool = lobe_index == LOBE_REFRACT || (lobe_index == LOBE_DIFFUSE
                        && isTranslucent(material) && dot(surface.smooth_n, dir) * n_dot_v < 0.0f);
                    BSDF(ray.unit_direction, dir, surface.smooth_n, material, eta.x, eta.y, crossing, facets,
                        throughputs, pdfs);
                    let slot: uint = lobe_index - select(0u, 1u, lobe_index == LOBE_SHEEN_VELVET)
                        - select(0u, 2u, lobe_index == LOBE_TOON);
                    // Directions the lobe can't sample carry no throughput
                    if (pdfs[slot] > 0.0f) {
                        lobe = SampleBSDF(dir, throughputs[slot] * closure_total, surface.random_state,
                            lobe_index == LOBE_REFRACT, lobe_index, pdfs[slot]);
                    }
                }
            }
            // Delta lobes have no competing light sample, straight transmission keeps the preceding vertex's weights
            // Diffuse, sheen and toon lobes are never delta
            let spread_out: bool = lobe_index == LOBE_DIFFUSE || lobe_index == LOBE_SHEEN_VELVET
                || lobe_index == LOBE_TOON;
            let roughness: float = select(material.roughness, material.coat_roughness, lobe_index == LOBE_COAT);
            let delta: bool = !hair && !spread_out && (roughness == 0.0f
                || (lobe_index == LOBE_REFRACT && eta.x == eta.y));
            straight = !hair && lobe_index == LOBE_REFRACT && material.ior == 1.0f;
            let unbent: bool = !hair && lobe_index == LOBE_REFRACT && eta.x == eta.y;
            if (!live && !straight) {
                if (!REGEN || replay) {
                    return fail;
                }
                path_done = true;
                continue;
            }
            // Translucent surfaces are thin, as in the path tracer: through is across the face, from inside toward its
            // normal, behind against it from either side
            let thin: bool = isTranslucent(material) && lobe_index == LOBE_DIFFUSE;
            let behind: bool = thin && dot(dir, surface.geometry_n) < 0.0f;
            let through: bool = thin && wrongSide(is_inside, false, dir, surface.geometry_n);
            // Inverse ray footprint criterion for the density of the direction leaving this vertex (Eq. 5)
            let inverse_footprint: bool = lobe.pdf > 0.0f
                && (spread_out || lobe.pdf * prev.cos / (hit.distance * hit.distance) * threshold <= 1.0f);
            // Whether a sampled lobe is rough enough to reconnect through (Sec. 4.2)
            let rough: bool = lobe.pdf > 0.0f && (spread_out || roughness >= RESTIR_ROUGHNESS);
            let emit_end: bool = end_type == END_EMIT || end_type == END_POINT;
            let mapped: bool = environmentMapped(scene);
            let mis_live: bool = nee && !delta && !wrong_side && lobe.pdf > 0.0f && (
                (arrived && inverse_footprint && (emit_end || (k == end && end_type == END_ENV && mapped)))
                || (!arrived && b < last_b
                    && (!connect || (rough && (emit_end || (rc == RC_ENV && mapped))))));
            var mis_pdf: float = max(lobe.pdf, -bounced);
            if (mixed && !hair && mis_live) {
                let mis_refracted: bool = refracted || (isTranslucent(material) && lobe_index == LOBE_DIFFUSE
                    && dot(surface.smooth_n, dir) * n_dot_v < 0.0f);
                mis_pdf = closuresDensity(ray.unit_direction, dir, surface.smooth_n, surfaceClosureOffset(surface),
                    surfaceClosureCount(surface), wavelength, mis_refracted, surface.random_state);
            }
            // Turned in front of the face, the density mirroredLobes weighs a light sample against it by
            var mirrored_pdf: float = 0.0f;
            if (nee && !delta && wrong_side && b < last_b && mirrorsBack(material)) {
                var terms: float3[6]; var pdfs: float[6];
                mirroredLobes(ray.unit_direction, dir, surface, material, eta, wavelength, facets, terms, pdfs);
                mirrored_pdf = pdfs[lobe_index - select(0u, 1u, lobe_index == LOBE_SHEEN_VELVET)
                    - select(0u, 2u, lobe_index == LOBE_TOON)];
            }
            if (nee && !delta && (!wrong_side || mirrored_pdf > 0.0f)) {
                nee_vertex = NEEVertex(VERTEX_LIT | select(0u, VERTEX_AROUND, sided) | select(0u, VERTEX_LAST, b >= last_b)
                    | select(VERTEX_SKY, 0u, hair) | select(0u, VERTEX_MIRRORED, wrong_side),
                    select(mis_pdf, mirrored_pdf, wrong_side), ray.origin,
                    surface.smooth_n, select(surface.geometry_offset, - surface.geometry_offset, behind));
            } else if (wrong_side || !unbent) {
                nee_vertex.flags &= select(0u, VERTEX_VIEWED, unbent);
                if (scene.pathTold()) nee_vertex.origin = ray.origin;
            }
            if (arrived) {
                if (!inverse_footprint) {
                    return fail;
                }
                if (end_type != END_EMIT && end_type != END_POINT) {
                    // An escape right after x_k is weighted against next event estimation with its new incoming direction
                    var weight: float = 1.0f;
                    if (k == end && end_type == END_ENV) {
                        weight = escapeWeight(scene, select(0.0f, mis_pdf, nee), r.dir);
                    }
                    if (k < end && !suffixWithin(counts, r.bounces, limits)) {
                        return fail;
                    }
                    return Shift(throughput * (lobe.throughput * lobe.pdf) * r.radiance * weight / r.jac, density * lobe.pdf / r.jac);
                }
                stay.left = max(stay.left, SUBSURFACE_SLICE);
                // The weight of emission depends on the reconnected BSDF, the suffix replays instead of its radiance
                throughput *= lobe.pdf;
                density *= lobe.pdf;
            }
            // A replayed path meeting the criteria before x_k is not in the image of the shift
            if ((replay && b <= stop && footprint && inverse_footprint) || (connect && !rough)) {
                return fail;
            }
            if (connect) {
                throughput *= lobe.throughput * lobe.pdf;
                density = lobe.pdf;
            } else {
                throughput *= max(lobe.throughput, float3(0.0f));
            }
            if (RESAMPLE && !replay && !sel.sums && !chain_found && footprint && inverse_footprint) {
                chain = here;
                chain.path = insertBits(insertBits(chain.path, lobe_index, PATH_LOBE, 3u), select(0u, 1u, nee), PATH_NEE, 1u);
                chain.jac *= lobe.pdf;
                chain.dir = dir;
                chain_throughput = throughput;
                chain.bounces = counts & ~BOUNCE_GUARDS;
                // Its suffix's steps apart from those before, which a shift to it takes otherwise
                stay.left = max(stay.left, SUBSURFACE_SLICE);
            }
            // Past a straight pass the ray stays of the kind it arrived as
            prev = Vertex(select(lobe_index, prev.lobe, straight), select(0.0f, lobe.pdf, rough), abs(dot(surface.geometry_n, dir)), is_inside);
            // P_d's parting past this facet, none past a lobe wide enough to reconnect at; where it leaves the glass too wide,
            // P_d ends
            if (scene.dispersionUsed() && any(parting != float3(0.0f)) && !straight && !(wavelength > 0.0f && wavelength < 1.0f)) {
                if (hair || rough || spread_out) parting = float3(LEAST_NORMAL);
                else parting = partingPast(parting, ray.unit_direction, dir, refracted, eta, material);
                // Along a facet's normal, or mirrored by it, exactly 0, which stands for no glass met
                if (!any(parting != float3(0.0f))) parting = float3(LEAST_NORMAL);
                if (refracted && is_inside && dot(parting, parting) > DISPERSION_APART * DISPERSION_APART) {
                    if (!replay) fail.jac = 2.0f;
                    if (!REGEN || replay) {
                        return fail;
                    }
                    path_done = true;
                    continue;
                }
            }
            // Its bounce by kind, a transparent pass's apart
            if (!straight && !inner) {
                counts = taken(counts, bounceKind(lobe_index, through));
            }
            if (coneUsed()) {
                // Omega = 1 / PDF ~= PI * theta^2
                // => spread += 2 * theta = 2 * sqrt(1 / (PI * PDF)), at most PI; delta lobes keep it
                spread += select(0.0f, min(2.0f * sqrt(1.0f / (PI * lobe.pdf)), PI), !delta);
            }
            if (refracted && !through) {
                is_inside = !is_inside;
            }
            if (absorbs(scene, surface)) {
                // The glass's behind its face; before it, what the path came through, unknown where it came from behind
                if (dot(dir, surface.geometry_n) < 0.0f) extinction_in = glassExtinction(material);
                else if (dot(ray.unit_direction, surface.geometry_n) > 0.0f) extinction_in = float3(0.0f);
            }
            if (scene.mediaUsed() && surfaceEncloses(surface)) {
                // Into the medium on the side the ray leaves by
                let faced_n: float3 = select(surface.geometry_n, - surface.geometry_n, turned);
                let sides: MediumSides = mediumSides(scene, surface, faced_n, Medium(scatter_in, extinction_in, g_in),
                    filling, ray.unit_direction, hit);
                let front: bool = (dot(dir, surface.geometry_n) > 0.0f) == (dot(surface.geometry_n, faced_n) > 0.0f);
                // Into another body: its own way back out
                if (dot(dir, surface.geometry_n) * dot(ray.unit_direction, surface.geometry_n) > 0.0f) {
                    stay.back.unit_direction = float3(0.0f);
                }
                scatter_in = select(sides.behind.scatter, sides.front.scatter, front);
                scatter_in = select(scatter_in, float3(upsample(scatter_in, wavelength)), wavelength > 0.0f);
                extinction_in = select(sides.behind.extinction, sides.front.extinction, front);
                extinction_in = select(extinction_in, float3(upsample(extinction_in, wavelength)), wavelength > 0.0f);
                g_in = select(sides.behind.g, sides.front.g, front);
                filling = select(sides.fillings.xy, sides.fillings.zw, front);
                if (!scene.varyingUsed()) filling = uint2(UINT_MAX);
            }
            ray.unit_direction = dir;
            ray.origin += select(surface.geometry_offset, 0.0f, straight) * select(surface.smooth_n, - surface.smooth_n, is_inside != through);
            if (scene.manifoldUsed() && !straight) {
                // A ray redrawn past the face, x's or a caster's, which no SMS solution takes, leaves its light the path tracer's
                if (manifold_from_x) manifold_state = select(0u, manifold_state + 1u, !wrong_side && bounced == 0.0f && lobe_index == select(LOBE_REFLECT, LOBE_REFRACT, caster_refracting));
                // mixed x: SMS over every non-delta closure lobe (manifoldVertexWeight)
                else manifold_state = select(0u, 1u, !wrong_side && bounced == 0.0f && nee && !hair && !at_caster && b < last_b
                    && ((mixed && !delta) || (!mixed && (spread_out || roughness >= MANIFOLD_ROUGH))));
            }
        } else {
            // Environment next event estimation never passes texels, escapes through them take the full weight; it passes
            // lamps, past which escapes keep theirs
            prev.pdf = 0.0f;
            if (!point_light_lighting && !(scene.shadowlessUsed() && scene.shadowless(hit, noHit()) != MET_BY_BOTH)) {
                nee_vertex.flags &= ~VERTEX_SKY;
            }
        }
        if (!scatter || straight) {
            counts = counted(counts, BOUNCE_TRANSPARENT);
            last_b = lastVertex(scene, counts, RESAMPLE && !sel.sums) + spared;
        }
        // A last vertex sampling light ends the walk, one without traces its BSDF ray for what it meets alone, past which
        // a vertex or medium collision ends it; one whose light sample takes no sky traces it where the sky is lit
        var last: bool = (live && b >= last_b && (nee || !scatter)) || (!live && !passing);
        if (live && last && scatter && (hair || !environmentMapped(scene))) {
            let depth: uint = TOLD_DEPTH(b);
            last = !skyLit(scene, ray.unit_direction, depth, prev.lobe)
                && !(scene.filmClear() && nee_vertex.has(VERTEX_VIEWED));
        }
        if (replay && last) {
            return fail;
        }
        if (!replay) {
            if (point_light_lighting && any(emission != float3(0.0f))) {
                let f: float3 = pathColor(throughput * emission, spectral_weight, wavelength);
                var candidate: Reservoir = chain;
                if (RESAMPLE && extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE) {
                    candidate.radiance = safeDivide(f, chain_throughput);
                }
                offerEnd<S, RESAMPLE>(scene, sel, candidate, END_POINT, b, f, scale, density);
                if (views(scene, replay, nee_vertex, r.path)) scene.viewedLight(f * scale / density);
            }
            var survival_probability: float = 1.0f;
            if (point_light_lighting || scatter) {
                survival_probability = survivalProbability(abs(throughput), density);
            }
            if (last || (survival_probability < 1.0f && survival_probability < draw(noiseAddress(r.seed, b), NOISE_RR).value)) {
                if (!REGEN) {
                    break;
                }
                path_done = true;
                continue;
            }
            density *= survival_probability;
        }
        if (!(straight || hair || point_light_lighting)) hit = noHit();
        if (scene.shadowlessUsed() && (straight || !scatter) && !point_light_lighting) {
            nee_vertex.flags |= VERTEX_PASSED;
        }
        hit = scene.traverseInstanceBVH(ray, !point_light_lighting, select(POW32, distance(reconnection, ray.origin) * 1.001f, replay && b == stop && rc == RC_SURFACE),
            !hair, hit, nee_vertex.has(VERTEX_VIEWED)
            );
        // Reaching the reconnection vertex, it is shaded exactly where the stored path has it
        if (replay && b == stop && rc == RC_SURFACE && hit.instance_index == rc_hit.instance_index && hit.triangle_index == rc_hit.triangle_index) {
            hit.uv = rc_hit.uv;
            hit.distance = distance(reconnection, ray.origin);
        }
        last_b = lastVertex(scene, counts, RESAMPLE && !sel.sums) + spared;
        // The connection to the environment direction has to escape the scene
        if (replay && b == stop && rc == RC_ENV && hit.instance_index != UINT_MAX) {
            return fail;
        }
        if (scene.mediaUsed()) {
            var ended: Shift = {};
            if (crossMedium<S, RESAMPLE>(scene, r, replay, stop, rc, scale, chain, chain_throughput, is_inside, filling, b, ray,
                hit, throughput, density, weight, glowed, scatter_in, extinction_in, g_in, width, spread, prev,
                nee_vertex, sel, wavelength, spectral_weight, last_b, limits, counts, manifold_state, stay,
                spared, ended)) {
                if (scene.subsurfaceUsed() && stay.held && !replay) {
                    b--;  // To the head of the loop, which stores it
                    continue;
                }
                if (!REGEN || replay) {
                    if (scene.dispersionUsed() && !replay) return fail;
                    return ended;
                }
                path_done = true;
                continue;
            }
        }
        if (hit.instance_index == UINT_MAX) {
            var escaped: Shift = fail;
            if ((b <= last_b || straight) && !(scene.manifoldUsed() && manifold_state == 2u
                && environmentMapped(scene))) {
                escaped = escape<S, RESAMPLE>(scene, r, replay, stop, rc, end, end_type, scale, chain, chain_throughput, b,
                    ray, throughput, density, prev, nee_vertex, spectral_weight, wavelength, counts, sel);
            }
            if (!REGEN || replay) {
                if (scene.dispersionUsed() && !replay) return fail;
                return escaped;
            }
            path_done = true;
            continue;
        }
        toHit(scene, hit, replay, views(scene, replay, nee_vertex, r.path), scale, filling, scatter_in, extinction_in, weight,
            select(glowed, float3(0.0f), b >= last_b), spread, density, spectral_weight, wavelength, ray,
            throughput, width, sel);
    }
    return fail;
}
#endif

#ifdef FK_RESTIR_PASSES
[ForceInline] int2 select(int2 f, int2 t, bool cond) { return select(cond, t, f); }
[ForceInline] int2 select(int2 f, int2 t, bool2 cond) { return select(cond, t, f); }

func previousValid<S: IScene>(scene: S, q: int2) -> bool {
    return all(q >= int2(0)) && all(q < int2(scene.renderSize())) && asfloat(scene.reservoirPrevious(q, 0u).w) > 0.0f;
}

// The domain of p's center, whatever its samples see; on wgsl a pixel's one point
func centerOf<S: IScene>(scene: S, p: int2, previous: bool) -> Domain {
    __target_switch {
    case wgsl:
        var dom: Domain = {};
        if (previous) dom = scene.previousDomain(p, 0u);
        else scene.storedDomainInitial(p, 0u, dom);
        return dom;
    default: return scene.centerDomain(p, previous);
    }
}

// Found by the pixels' centers alone: a neighbour that depended on a sample reused would leave the weights of both frames
// not summing to 1
public func temporalNeighbor<S: IScene>(scene: S, p: int2) -> int2 {
    let dom: Domain = centerOf(scene, p, false);
    if (previousValid(scene, p) && sameDomain(centerOf(scene, p, true), dom)) {
        return p;
    }
    // A center past every surface sees infinity, where samples of the pixel may still hit: a point of its ray does where
    // rays are parallel, their cone's spread 0; a blind pixel, its spread below 0, or one of no ray finds none
    let missed: bool = dom.hit.instance_index == UINT_MAX;
    if (missed && (dom.spread < 0.0f || dom.hit.distance == 0.0f)) {
        return int2(-1);
    }
    let q: int2 = int2(floor(scene.pixelOf(select(dom.x1, dom.x0 + POW32 * (dom.x1 - dom.x0),
        missed && dom.spread > 0.0f), true)));
    if (!previousValid(scene, q)) {
        return int2(-1);
    }
    if (missed) {
        return q;
    }
    let previous: Domain = centerOf(scene, q, true);
    if (previous.hit.instance_index == dom.hit.instance_index && distance(previous.x1, dom.x1) <= dom.hit.distance * 8.0f / float(scene.renderSize().x)) {
        return q;
    }
    let dual: int2 = int2(floor(float2(p + q) + 1.0f - scene.pixelOf(previous.x1, false)));
    return select(int2(-1), dual, previousValid(scene, dual));
}

func pixelNeighbor<S: IScene>(scene: S, p: int2) -> int2 {
    if (scene.sceneUnchanged()) {
        return select(int2(-1), p, previousValid(scene, p));
    }
    if (any(p >= int2(scene.renderSize()))) {
        return int2(-1);
    }
    return temporalNeighbor(scene, p);
}

// The temporal neighbour of p as the round's count pass stored it, on wgsl found again by each pass
func storedNeighbor<S: IScene>(scene: S, p: int2) -> int2 {
    __target_switch {
    case wgsl: return pixelNeighbor(scene, p);
    default: return scene.loadTemporalNeighbor(p);
    }
}

public func partner<S: IScene>(scene: S, p: int2, t: uint) -> int2 {
    var sizes: int[3] = { 254, 230, 210 };
    let size: int = sizes[t];
    let random: uint = hash(scene.frame() * 3u + t);
    let flip: int2 = select(int2(1), int2(-1), bool2((random & 1u) != 0u, (random & 2u) != 0u));
    let transpose: bool = (random & 4u) != 0u;
    let offset: int2 = int2(int((random >> 8u) & 255u), int((random >> 16u) & 255u));
    // NVIDIA's Vulkan driver takes the remainder of a negative operand as unsigned, p >= 0 keeps every operand >= 0
    // -q mod size = size - q % size
    // => texel = ((flip < 0 ? size - q % size : q % size) + offset) % size
    let q: int2 = select(p, p.yx, transpose) % size;
    let texel: int2 = (select(q, int2(size) - q, flip < int2(0)) + offset) % size;
    let delta: int2 = scene.pairing(texel, t).xy * flip;
    return p + select(delta, delta.yx, transpose);
}

func passWalk<S: IScene, let RESAMPLE: bool = true>(scene: S, dom: Domain, r: Reservoir, replay: bool, scale: float,
    inout sel: Selection) -> Shift {
    __target_switch {
    case cuda: case cpp: return scene.walkCallable(dom, r, replay, scale, sel);
    default: return walk<S, RESAMPLE>(scene, dom, r, replay, scale, sel);
    }
}
func passShift<S: IScene>(scene: S, dom: Domain, r: Reservoir) -> Shift {
    var sel: Selection = emptySelection();
    if (r.w <= 0.0f) {
        return Shift(float3(0.0f), 0.0f);
    }
    return passWalk(scene, dom, r, true, 0.0f, sel);
}

public func sameDomain(a: Domain, b: Domain) -> bool {
    return all(a.x0 == b.x0) && a.hit.instance_index == b.hit.instance_index && a.hit.triangle_index == b.hit.triangle_index && all(a.hit.uv == b.hit.uv);
}

EMPTY(, ShiftJob, emptyShiftJob, "ShiftJob{}")

// Temporal round job t of p: previous sample into its current domain (t = 0), current into its previous (t = 1);
// none in an unchanged view, where both keep their domains, or off the image
public func temporalJob<S: IScene>(scene: S, p: int2, q: int2, t: uint, inout job: ShiftJob, target: bool) -> bool {
    if (t > 1u || any(p >= int2(scene.renderSize())) || scene.sceneUnchanged() || q.x < 0) {
        return false;
    }
    if (t == 0u) {
        if (!target) {
            let head: uint4 = scene.reservoirPrevious(q, 0u);
            job.r.path = head.y;
            job.r.w = asfloat(head.z);
            return job.r.w > 0.0f;
        }
        job.r = scene.loadReservoirPrevious(q);
        return job.r.w > 0.0f && scene.storedDomainInitial(p, job.r.seed, job.dom);
    }
    job.r = scene.loadReservoirInitial(p);
    if (!target && scene.previousScenes()) {
        return job.r.w > 0.0f;
    }
    job.dom = scene.previousDomain(q, job.r.seed);
    var own: Domain = {};
    return job.r.w > 0.0f && (scene.previousScenes()
        || !(scene.storedDomainInitial(p, job.r.seed, own) && sameDomain(job.dom, own)));
}
func temporalShiftAt<S: IScene>(scene: S, p: int2, q: int2, t: uint) -> Shift {
    var job: ShiftJob = emptyShiftJob();
    if (!temporalJob(scene, p, q, t, job, true)) {
        return Shift(float3(0.0f), 0.0f);
    }
    // On wgsl job 1 too in this frame's scene, the one it keeps
    __target_switch {
    case wgsl: return passShift(scene, job.dom, job.r);
    default: if (t == 1u) return scene.shiftPrevious(job.dom, job.r);
        return passShift(scene, job.dom, job.r);
    }
}

// Spatial round job t of p: its sample into the domain of q, partner(p, t)
public func spatialJob<S: IScene>(scene: S, p: int2, q: int2, t: uint, inout job: ShiftJob, target: bool) -> bool {
    if (t > 2u || any(p < int2(0)) || any(p >= int2(scene.renderSize()))) {
        return false;
    }
    let head: uint4 = scene.reservoirTemporal(p, 0u);
    if (!target) {
        job.r.path = head.y;
        job.r.w = asfloat(head.z);
        return job.r.w > 0.0f && all(q >= int2(0)) && all(q < int2(scene.renderSize()));
    }
    if (!(asfloat(head.z) > 0.0f) || !scene.storedDomainTemporal(q, head.x, job.dom)) {
        return false;
    }
    // Without a reconnection vertex or direction a replay reads the seed and the path alone
    let rc: uint = extractBits(head.y, PATH_RC, 2u);
    if (rc == RC_SURFACE || rc == RC_ENV) {
        job.r = scene.loadReservoirTemporal(p);
    } else {
        job.r.seed = head.x;
        job.r.path = head.y;
        job.r.w = asfloat(head.z);
    }
    return true;
}

public func shiftBin(r: Reservoir) -> uint {
    let rc: uint = extractBits(r.path, PATH_RC, 2u);
    let kind: uint = select(rc, 4u, rc == RC_LIGHT && extractBits(r.path, PATH_TYPE, 3u) == END_SKY);
    let depth: uint = select(extractBits(r.path, PATH_K, 5u), extractBits(r.path, PATH_END, 5u) + 1u, rc == RC_NONE);
    return kind * SHIFT_DEPTHS + clamp(depth, 1u, SHIFT_DEPTHS) - 1u;
}

public func temporalBins<S: IScene>(scene: S, p: int2) -> uint[3] {
    var bins: uint[3] = { SHIFT_BINS, SHIFT_BINS, SHIFT_BINS };
    let q: int2 = storedNeighbor(scene, p);
    for (var t: uint = 0u; t < 2u; t++) {
        var job: ShiftJob = emptyShiftJob();
        if (temporalJob(scene, p, q, t, job, false)) {
            bins[t] = shiftBin(job.r);
        }
    }
    return bins;
}

public func spatialBins<S: IScene>(scene: S, p: int2) -> uint[3] {
    var bins: uint[3] = { SHIFT_BINS, SHIFT_BINS, SHIFT_BINS };
    for (var t: uint = 0u; t < min(scene.restirNeighbours(), 3u); t++) {
        var job: ShiftJob = emptyShiftJob();
        // The job replayed in p's domain, its partner's sample, so that a group's jobs start at neighbouring pixels
        if (spatialJob(scene, partner(scene, p, t), p, t, job, false)) {
            bins[t] = shiftBin(job.r);
        }
    }
    return bins;
}

groupshared Atomic<uint> bin_jobs[SHIFT_BINS];
groupshared uint bin_offsets[SHIFT_BINS];

[ForceInline] void zeroBins(uint local_invocation_index) {
    __target_switch {
    case spirv: case cuda:
        if (local_invocation_index < SHIFT_BINS) {
            bin_jobs[local_invocation_index].store(0u);
        }
        GroupMemoryBarrierWithGroupSync();
    default:
        return;
    }
}

public func queueShifts<S: IScene, let COUNT: bool>(scene: S, p: int2, bins: uint[3], global_invocation_id: uint3,
    local_invocation_index: uint) {
    __target_switch {
    case cpp:
        for (var t: uint = 0u; t < 3u; t++) {
            if (bins[t] < SHIFT_BINS && COUNT) {
                scene.queueCountAdd(bins[t], 1u);
            } else if (bins[t] < SHIFT_BINS) {
                var start: uint = 0u;
                for (var bin: uint = 0u; bin < bins[t]; bin++) {
                    start += scene.queueCountLoad(bin);
                }
                scene.queueJobStore(start + scene.queueCursorAdd(bins[t], 1u), uint(p.x) | (uint(p.y) << 14u) | (t << 28u));
            }
        }
    default:
        zeroBins(local_invocation_index);
        var slots: uint[3] = {};
        for (var t: uint = 0u; t < 3u; t++) {
            if (bins[t] < SHIFT_BINS && COUNT) {
                bin_jobs[bins[t]].add(1u);
            } else if (bins[t] < SHIFT_BINS) {
                slots[t] = bin_jobs[bins[t]].add(1u);
            }
        }
        GroupMemoryBarrierWithGroupSync();
        if (local_invocation_index < SHIFT_BINS) {
            let jobs: uint = bin_jobs[local_invocation_index].load();
            if (jobs > 0u && COUNT) {
                scene.queueCountAdd(local_invocation_index, jobs);
            } else if (jobs > 0u) {
                var start: uint = 0u;
                for (var bin: uint = 0u; bin < local_invocation_index; bin++) {
                    start += scene.queueCountLoad(bin);
                }
                bin_offsets[local_invocation_index] = start + scene.queueCursorAdd(local_invocation_index, jobs);
            }
        }
        if (COUNT) {
            return;
        }
        GroupMemoryBarrierWithGroupSync();
        for (var t: uint = 0u; t < 3u; t++) {
            if (bins[t] < SHIFT_BINS) {
                scene.queueJobStore(bin_offsets[bins[t]] + slots[t], uint(p.x) | (uint(p.y) << 14u) | (t << 28u));
            }
        }
    }
    if (!COUNT && all(global_invocation_id.xy == uint2(0u))) {
        var groups: uint = 0u;
        for (var bin: uint = 0u; bin < SHIFT_BINS; bin++) {
            groups += (scene.queueCountLoad(bin) + 63u) / 64u;
        }
        scene.queueDispatchStore(min(groups, 65535u), (groups + 65534u) / 65535u, 1u);
    }
}

public func queuedShift<S: IScene>(scene: S, workgroup_id: uint3, local_invocation_index: uint) -> uint {
    var group: uint = workgroup_id.y * 65535u + workgroup_id.x;
    var start: uint = 0u;
    for (var bin: uint = 0u; bin < SHIFT_BINS; bin++) {
        let jobs: uint = scene.queuedShifts(3u + bin);
        let groups: uint = (jobs + 63u) / 64u;
        if (group < groups) {
            let index: uint = group * 64u + local_invocation_index;
            if (index < jobs) {
                return scene.queuedShifts(3u + 2u * SHIFT_BINS + start + index);
            }
            return UINT_MAX;
        }
        group -= groups;
        start += jobs;
    }
    return UINT_MAX;
}

func seedDomain<S: IScene>(scene: S, p: int2, seed: uint, inout dom: Domain) -> bool {
    __target_switch {
    case wgsl: return dom.hit.instance_index != UINT_MAX;
    default: return scene.storedDomainInitial(p, seed, dom);
    }
}

func beginPath<S: IScene>(scene: S, p: int2, pixel: uint, k: uint, dom: Domain, scale: float, out r: Reservoir,
    out path: Domain, inout seen: float3) -> bool {
    r = emptyReservoir();
    r.seed = noiseOrigin(uint2(p), k);
    r.path = insertBits(0u, wavelengthStratum(pixel, k), PATH_STRATUM, 7u);
    path = dom;
    if (seedDomain(scene, p, r.seed, path)) {
        return true;
    }
    seen += scene.missed(p, path, scale);
    return false;
}

// Sample k's next part (DISPERSION_EVERY) once a path of it ended as end tells: P_d, then n (P_l - P_d at l), summed as
// n (P_l - (P_d at l - P_d / n)) in sel's sums alone, what they held before unchanged; false once the sample is whole.
// Of a resampled P_d the parts, no candidates as they may be negative, go into its glow, its reservoir untouched
func nextPart(inout sel: Selection, inout r: Reservoir, end: float, pixel: uint, k: uint, resampled: bool,
    samples: uint) -> bool {
    var by: float = -1.0f;
    var more: bool = true;
    if (extractBits(r.path, PATH_STRATIFIED, 1u) == 0u) {
        if (!(end > 0.0f) || (end < 2.0f && (hash(pixel) + k) % DISPERSION_EVERY != 0u)) {
            return false;
        }
        r.path = insertBits(r.path, select(6u, 7u, end == 2.0f), PATH_PARTED, 3u);
        by = -1.0f / select(float(DISPERSION_EVERY), 1.0f, end == 2.0f);
        if (resampled) {
            sel.color = float3(0.0f);
            sel.sums = true;
        }
    } else if (extractBits(r.path, PATH_FLAT, 1u) == 1u) {
        r.path = insertBits(r.path, 0u, PATH_FLAT, 1u);
    } else {
        by = select(float(DISPERSION_EVERY), 1.0f, extractBits(r.path, PATH_PARTED, 1u) == 1u);
        more = false;
    }
    sel.color *= by;
    sel.glow *= by;
    if (resampled && !more) {
        sel.glow += sel.color * float(samples);
        sel.sums = false;
    }
    return more;
}

func nextPath<S: IScene>(scene: S, inout sel: Selection, scale: float, seen: float3, end: float, inout r: Reservoir,
    out path: Domain) -> bool {
    path = {};
    let size: uint2 = scene.renderSize();
    var color: float3 = seen;
    var w: float = 1.0f;
    // The same item again for the ended path's next part
    var again: bool = scene.dispersionUsed() && nextPart(sel, r, end, sel.random_state % (size.x * size.y),
        scene.frame() + sel.random_state / (size.x * size.y), false, 1u);
    let part: uint = r.path;
    for (;;) {
        if (!again) {
            color += sel.glow / float(scene.samples());
            scene.storePathColor(sel.random_state, float4(color + sel.color, w));
            sel.color = float3(0.0f);
            sel.glow = float3(0.0f);
            color = float3(0.0f);
            sel.random_state = scene.takeItem();
        }
        if (sel.random_state == UINT_MAX) {
            return false;
        }
        let pixel: uint = sel.random_state % (size.x * size.y);
        let p: int2 = int2(int(pixel % size.x), int(pixel / size.x));
        var dom: Domain = {};
        w = select(0.0f, 1.0f, scene.currentDomain(p, dom));
        // The item's sample k of the pixel, as restir_initial's of frame + sample at one path per pixel
        let k: uint = scene.frame() + sel.random_state / (size.x * size.y);
        if (w > 0.0f && beginPath(scene, p, pixel, k, dom, scale, r, path, color)) {
            if (again) r.path = part;
            return true;
        }
        again = false;
    }
    return false;
}

public func restir_initial<S: IScene, let STORE: bool = true>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) {
        if (STORE) scene.storeReservoirInitial(p, emptyReservoir(), dom.hit);
        return;
    }
    let pixel: uint = global_invocation_id.x + scene.renderSize().x * global_invocation_id.y;
    let pixel_seed: uint = stream(hash(scene.frame()), pixel);
    var initial: Selection = emptySelection();
    initial.random_state = stream(pixel_seed, STREAM_SELECT);
    initial.sums = !scene.restirUsed();
    initial.r.seed = stream(pixel_seed, 0u);
    var hit: Hit = dom.hit;
    let scale: float = 1.0f / float(scene.samples());
    var seen: float3 = float3(0.0f);
    var r: Reservoir;
    var path: Domain;
    // Past dispersive glass a sample's next part is one turn more of this loop
    var again: bool = false;
    for (var i: uint = 0u; i < scene.samples(); i += select(1u, 0u, again)) {
        let k: uint = scene.frame() * scene.samples() + i;
        if (!again && !beginPath(scene, p, pixel, k, dom, scale, r, path, seen)) {
            continue;
        }
        let end: float = passWalk<S, STORE>(scene, path, r, false, scale, initial).jac;
        again = scene.dispersionUsed() && nextPart(initial, r, end, pixel, k, scene.restirUsed(), scene.samples());
        if (STORE && initial.r.seed == r.seed) {
            hit = path.hit;
        }
    }
    seen += initial.glow / float(scene.samples());
    // p's layer: sel.color + seen + primary emission (none where sel.sums); not by initial under ReSTIR
    scene.addColor(p, float4(select(seen, seen + initial.color, initial.sums), 1.0f));
    if (STORE) scene.storeReservoirInitial(p, finalize(initial, 1.0f), hit);
}

public func restir_initial_regen<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    let pixel: uint = global_invocation_id.x + scene.renderSize().x * global_invocation_id.y;
    if (!scene.currentDomain(p, dom)) {
        scene.storeReservoirInitial(p, emptyReservoir(), dom.hit);
        scene.storePathColor(pixel, float4(0.0f));
        return;
    }
    let pixel_seed: uint = stream(hash(scene.frame()), pixel);
    var initial: Selection = emptySelection();
    initial.random_state = pixel;
    initial.sums = true;
    initial.r.seed = stream(pixel_seed, 0u);
    var hit: Hit = dom.hit;
    let scale: float = 1.0f / float(scene.samples());
    var seen: float3 = float3(0.0f);
    var r: Reservoir;
    var path: Domain;
    let begun: bool = beginPath(scene, p, pixel, scene.frame(), dom, scale, r, path, seen);
    if (begun && initial.r.seed == r.seed) {
        hit = path.hit;
    }
    if (begun || nextPath(scene, initial, scale, seen, 0.0f, r, path)) {
        __target_switch {
        case cuda: case cpp: scene.walkRegenCallable(path, r, scale, initial); break;
        default: walk<S, false, true>(scene, path, r, false, scale, initial);
        }
    }
    scene.storeReservoirInitial(p, finalize(initial, 1.0f), hit);
}

func roundShift<S: IScene>(scene: S, p: int2, q: int2, t: uint, queued: bool) -> float4 {
    __target_switch {
    case wgsl: return asfloat(scene.temporalShift(p, t));
    default:
        if (queued) return asfloat(scene.temporalShift(p, t));
        let shifted: Shift = temporalShiftAt(scene, p, q, t);
        return float4(shifted.f, shifted.jac);
    }
}

public func restir_temporal<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) {
        scene.storeReservoirTemporal(p, emptyReservoir(), dom.hit);
        return;
    }
    var r: Reservoir = scene.loadReservoirInitial(p);
    let queued: bool = scene.temporalQueued();
    var q: int2;
    if (scene.sceneUnchanged() || !queued) q = pixelNeighbor(scene, p);
    else q = storedNeighbor(scene, p);
    if (q.x >= 0) {
        let temporal: Reservoir = scene.loadReservoirPrevious(q);
        // Temporal confidence cap (Sec. 5), optionally lowered where the previous frame duplicated samples, biased
        var c_t: float = min(temporal.c, RESTIR_CAP);
        if (scene.restirDecorrelation() == 1u) {
            let duplicated: float = asfloat(scene.duplication(q).x);
            c_t = min(temporal.c, interpolate(RESTIR_CAP, RESTIR_CAP_MIN, pow(duplicated, RESTIR_DUPLICATION_ALPHA)));
        }
        // Unchanged view: both samples keep their domains; else the round's shifts, zero where none ran
        let unchanged: bool = scene.sceneUnchanged();
        var to_current: float4 = float4(temporal.f, 1.0f);
        if (!unchanged) to_current = roundShift(scene, p, q, 0u, queued);
        var own: Domain = {};
        let previous_identity: bool = unchanged || (!scene.previousScenes() && r.w > 0.0f
            && scene.storedDomainInitial(p, r.seed, own) && sameDomain(scene.previousDomain(q, r.seed), own));
        var to_previous: float4 = float4(r.f, 1.0f);
        if (!previous_identity) to_previous = roundShift(scene, p, q, 1u, queued);
        let p_c: float = resamplingTarget(r.f);
        let p_t: float = resamplingTarget(temporal.f);
        var sel: Selection = emptySelection();
        sel.random_state = stream(stream(hash(scene.frame()), global_invocation_id.x + scene.renderSize().x * global_invocation_id.y), STREAM_SELECT + 1u);
        // Temporal MIS weights, p_t->c = g_previous the previous sample shifted here, p_c->t = g_current
        // m_c = c * p_c / (c * p_c + c_t * p_t->c)
        // m_t = c_t * p_t / (c_t * p_t + c * p_c->t)
        let weights: float2 = float2(r.c * p_c / (r.c * p_c + c_t * resamplingTarget(to_previous.xyz)), c_t * p_t / (c_t * p_t + r.c * resamplingTarget(to_current.xyz)));
        offerShifted(sel, r, Shift(r.f, 1.0f), weights.x);
        offerShifted(sel, temporal, Shift(to_current.xyz, to_current.w), weights.y);
        r = finalize(sel, r.c + c_t);
    }
    scene.storeReservoirTemporal(p, r, dom.hit);
}

public func restir_temporal_count<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    // The neighbour once per pixel and frame, which the round's later passes load; none to store unchanged, nor on
    // wgsl, whose passes find it again
    let p: int2 = int2(global_invocation_id.xy);
    __target_switch {
    case wgsl: break;
    default:
        if (!scene.sceneUnchanged() && all(p < int2(scene.renderSize()))) {
            scene.storeTemporalNeighbor(p, pixelNeighbor(scene, p));
        }
    }
    queueShifts<S, true>(scene, p, temporalBins(scene, p), global_invocation_id, local_invocation_index);
}

public func restir_temporal_prepass<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    let p: int2 = int2(global_invocation_id.xy);
    let bins: uint[3] = temporalBins(scene, p);
    for (var t: uint = 0u; t < 2u; t++) {
        if (bins[t] == SHIFT_BINS) {
            scene.storeTemporalShift(p, t, uint4(0u));
        }
    }
    queueShifts<S, false>(scene, p, bins, global_invocation_id, local_invocation_index);
}

public func restir_temporal_shift<S: IScene>(scene: S, workgroup_id: uint3, local_invocation_index: uint) {
    let job: uint = queuedShift(scene, workgroup_id, local_invocation_index);
    if (job != UINT_MAX) {
        let p: int2 = int2(uint2(job, job >> 14u) & uint2(16383u));
        let shifted: Shift = temporalShiftAt(scene, p, storedNeighbor(scene, p), job >> 28u);
        scene.storeTemporalShift(p, job >> 28u, uint4(asuint(shifted.f), asuint(shifted.jac)));
    }
}

public func restir_count<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    let p: int2 = int2(global_invocation_id.xy);
    queueShifts<S, true>(scene, p, spatialBins(scene, p), global_invocation_id, local_invocation_index);
}

public func restir_prepass<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    let p: int2 = int2(global_invocation_id.xy);
    let bins: uint[3] = spatialBins(scene, p);
    for (var t: uint = 0u; t < 3u; t++) {
        if (bins[t] == SHIFT_BINS) {
            // Its partner's shift; off the image, where no pixel stands for it, p's own
            let q: int2 = partner(scene, p, t);
            let seen: bool = all(q >= int2(0)) && all(q < int2(scene.renderSize()));
            scene.storeShiftData(select(p, q, seen), t, uint4(0u));
        }
    }
    queueShifts<S, false>(scene, p, bins, global_invocation_id, local_invocation_index);
}

public func restir_shift<S: IScene>(scene: S, workgroup_id: uint3, local_invocation_index: uint) {
    let job: uint = queuedShift(scene, workgroup_id, local_invocation_index);
    if (job != UINT_MAX) {
        let q: int2 = int2(uint2(job, job >> 14u) & uint2(16383u));
        let p: int2 = partner(scene, q, job >> 28u);
        var shift_job: ShiftJob = emptyShiftJob();
        var shifted: Shift = Shift(float3(0.0f), 0.0f);
        if (spatialJob(scene, p, q, job >> 28u, shift_job, true)) {
            shifted = passShift(scene, shift_job.dom, shift_job.r);
        }
        scene.storeShiftData(p, job >> 28u, uint4(asuint(shifted.f), asuint(shifted.jac)));
    }
}

// offerShifted of what the weight and the target need of a reservoir, its place in the pass in the seed's
[ForceInline] func offerFrom(inout sel: Selection, place: uint, w: float, jac: float, shifted: Shift, mis: float) {
    var r: Reservoir = emptyReservoir();
    r.seed = place;
    r.w = w;
    r.jac = jac;
    offerShifted(sel, r, shifted, mis);
}

// Paired spatial reuse with pairwise MIS (Sec. 3) and shading with vector-valued weights (Sec. 6.3)
public func restir_spatial<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) {
        // p's layer: sky
        scene.storeReservoirPrevious(p, emptyReservoir(), dom.hit);
        return;
    }
    // Of a reservoir its layers 0 and 1 alone, seed, path, w, c, then f and jac
    let head: float4 = asfloat(scene.reservoirTemporal(p, 0u));
    let target: float4 = asfloat(scene.reservoirTemporal(p, 1u));
    var count: float = 0.0f;
    var c_sum: float = head.w;
    // Each neighbour's partner and whether it has a domain, once for both loops, then p; partner() takes t < 3
    var partners: int2[4];
    partners[3] = p;
    var w_n: float[3];
    var c_n: float[3];
    var domains: uint = 0u;
    for (var t: uint = 0u; t < scene.restirNeighbours(); t++) {
        let q: int2 = partner(scene, p, t);
        partners[t] = q;
        var neighbor: Domain = {};
        if (scene.currentDomain(q, neighbor)) {
            domains |= 1u << t;
            count += 1.0f;
            let neighbor_head: float4 = asfloat(scene.reservoirTemporal(q, 0u));
            w_n[t] = neighbor_head.z;
            c_n[t] = neighbor_head.w;
            c_sum += c_n[t];
        }
    }
    let c_pair: float = head.w / max(count, 1.0f);
    let p_c: float = resamplingTarget(target.xyz);
    var canonical_mis: float = select(0.0f, 1.0f, count == 0.0f);
    var sel: Selection = emptySelection();
    sel.random_state = stream(stream(hash(scene.frame()), global_invocation_id.x + scene.renderSize().x * global_invocation_id.y), STREAM_SELECT + 2u);
    for (var t: uint = 0u; t < scene.restirNeighbours(); t++) {
        let q: int2 = partners[t];
        if ((domains >> t & 1u) != 0u) {
            let share: float = (c_n[t] + c_pair) / c_sum;
            if (p_c > 0.0f) {
                let to_there: float4 = asfloat(scene.shiftData(p, t));
                // Pairwise MIS weight of the canonical sample, g_there its target shifted to the neighbor
                canonical_mis += share * c_pair * p_c / (c_pair * p_c + c_n[t] * resamplingTarget(to_there.xyz));
            }
            let to_here: float4 = asfloat(scene.shiftData(q, t));
            if (any(to_here.xyz != float3(0.0f)) && c_n[t] > 0.0f) {
                let neighbor: float4 = asfloat(scene.reservoirTemporal(q, 1u));
                // Pairwise MIS weight of the neighbor's sample, g_here its target shifted to the current pixel
                let p_n: float = resamplingTarget(neighbor.xyz);
                offerFrom(sel, t, w_n[t], neighbor.w, Shift(to_here.xyz, to_here.w),
                    share * c_n[t] * p_n / (c_n[t] * p_n + c_pair * resamplingTarget(to_here.xyz)));
            }
        }
    }
    offerFrom(sel, 3u, head.z, target.w, Shift(target.xyz, 1.0f), canonical_mis);
    if (scene.reservoirsKept()) {
        // The rest of the sample selected, none where nothing was offered
        var kept: Reservoir = emptyReservoir();
        if (sel.w_sum > 0.0f) kept = scene.loadReservoirTemporal(partners[sel.r.seed]);
        kept.f = sel.r.f;
        kept.jac = sel.r.jac;
        sel.r = kept;
        scene.storeReservoirPrevious(p, finalize(sel, c_sum), dom.hit);
        scene.storePreviousLayer(p, 5u, uint4(asuint(dom.hit.uv), 0u, 0u));
    }
    scene.addColor(p, float4(sel.color, 0.0f));
}

groupshared uint duplication_seeds[576];

// Seed of last frame's reservoir at q, 0 for none or outside the image
uint previousSeed<S: IScene>(S scene, int2 q) {
    if (!(all(q >= int2(0)) && all(q < int2(scene.renderSize())))) {
        return 0u;
    }
    let l0: uint4 = scene.reservoirPrevious(q, 0u);
    return select(0u, l0.x, asfloat(l0.z) > 0.0f);
}

public func restir_duplicates<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_id: uint3, local_invocation_index: uint) {
    __target_switch {
    case cpp:
        let own: uint = previousSeed(scene, int2(global_invocation_id.xy));
        var count: uint = 0u;
        for (var y: int = -8; y <= 8; y++) {
            for (var x: int = -8; x <= 8; x++) {
                count += select(0u, 1u, previousSeed(scene, int2(global_invocation_id.xy) + int2(x, y)) == own);
            }
        }
        let score: float = select(0.0f, float(count - 1u) / 288.0f, own != 0u);
        scene.storeDuplication(int2(global_invocation_id.xy), uint4(asuint(score), 0u, 0u, 0u));
    default:
        let corner: int2 = int2(global_invocation_id.xy - local_invocation_id.xy) - 8;
        for (var i: uint = local_invocation_index; i < 576u; i += 64u) {
            duplication_seeds[i] = previousSeed(scene, corner + int2(int(i % 24u), int(i / 24u)));
        }
        GroupMemoryBarrierWithGroupSync();
        let own: uint = duplication_seeds[(local_invocation_id.y + 8u) * 24u + local_invocation_id.x + 8u];
        if (own == 0u) {
            scene.storeDuplication(int2(global_invocation_id.xy), uint4(0u));
            return;
        }
        var count: uint = 0u;
        for (var y: uint = 0u; y < 17u; y++) {
            for (var x: uint = 0u; x < 17u; x++) {
                count += select(0u, 1u, duplication_seeds[(local_invocation_id.y + y) * 24u + local_invocation_id.x + x] == own);
            }
        }
        let score: float = float(count - 1u) / 288.0f;
        scene.storeDuplication(int2(global_invocation_id.xy), uint4(asuint(score), 0u, 0u, 0u));
    }
}
#endif

#ifdef FK_RESTIR
#ifndef FK_PASS_KERNELS
// A consumer's shadow ray through a varying medium's segment from to to, as the walk tracks it
HOOK_EXPORT(passing, (medium: Medium, material: uint2, origin: float3, direction: float3, from: float, to: float,
    inout state: uint, ray: MediumRay, absorbing: bool, inout glowed: float3), float3, medium, material, origin,
    direction, from, to, state, ray, absorbing, glowed)
// SMS at vertex v, the scene's manifoldCallable on HookScene: CUDA's direct callable runs it
[CudaDeviceExport] public func manifold_hook(v: ManifoldVertex, seed: uint, throughput: float3, spectral_weight: float3)
    -> float3 {
    __target_switch {
    case cuda:
    case cpp:
        HookScene scene;
        return manifoldSample(scene, v, seed, throughput, spectral_weight);
    default: return float3(0.0f);
    }
}
#ifndef FK_REGEN_ALONE
HOOK_EXPORT(walk, (dom: Domain, r: Reservoir, replay: bool, scale: float, inout sel: Selection), Shift, dom, r, replay,
    scale, sel)
#endif
#if defined(FK_REGEN) && !defined(FK_WAVE_ALONE)
[CudaDeviceExport] public func walk_regen_hook(dom: Domain, r: Reservoir, scale: float, inout sel: Selection) -> Shift {
    HookScene scene;
    return walk<HookScene, false, true>(scene, dom, r, false, scale, sel);
}
HOOK_EXPORT(restir_initial_regen, (global_invocation_id: uint3), void, global_invocation_id)
#endif
#ifdef FK_WAVE
func wave<S: IScene>(scene: S, path: uint, resume: bool, stop: uint) {
    let size: uint2 = scene.renderSize();
    let p: int2 = int2(int(path % size.x), int(path / size.x));
    let scale: float = 1.0f / float(scene.samples());
    var sel: Selection = emptySelection();
    sel.sums = !scene.restirUsed();
    var r: Reservoir = emptyReservoir();
    var dom: Domain = {};
    var wave: WaveWalk = noWave();
    // Seeds the selection, and its reservoir where no path is selected
    let pixel_seed: uint = stream(hash(scene.frame()), path);
    if (resume) {
        scene.waveLoad(path, wave.s);
        sel.color = wave.s.color; sel.glow = wave.s.glow; r.seed = wave.s.seed; r.path = wave.s.rpath;
        if (!sel.sums) {
            scene.waveLoadRestir(path, wave.x);
            sel.w_sum = wave.x.sel_w_sum; sel.random_state = wave.x.sel_random_state;
            sel.r = waveReservoir(wave.x.sel_r, select(stream(pixel_seed, 0u), r.seed, sel.w_sum > 0.0f));
            sel.r.f = wave.x.sel_f; sel.r.radiance = wave.x.sel_radiance;
        }
    } else {
        if (!scene.currentDomain(p, dom)) {
            if (!sel.sums) scene.storeReservoirInitial(p, emptyReservoir(), dom.hit);
            scene.waveSave(path, wave.s, UINT_MAX);
            return;
        }
        sel.random_state = stream(pixel_seed, STREAM_SELECT);
        sel.r.seed = stream(pixel_seed, 0u);
        var seen: float3 = float3(0.0f);
        if (!beginPath(scene, p, path, scene.frame() * scene.samples(), dom, scale, r, dom, seen)) {
            scene.addColor(p, float4(seen, 1.0f));
            if (!sel.sums) scene.storeReservoirInitial(p, finalize(sel, 1.0f), dom.hit);
            scene.waveSave(path, wave.s, UINT_MAX);
            return;
        }
    }
    wave.stop = select(stop, max(stop, wave.s.b + 1u), resume);
    wave.resume = resume;
    for (;;) {
        var ended: Shift;
        if (sel.sums) ended = walkPaths<S, false, false, false>(scene, dom, r, false, scale, sel, wave);
        else ended = walkPaths<S, false, true, false>(scene, dom, r, false, scale, sel, wave);
        if (wave.suspended) {
            // Of resampled paths no one reads the sum
            wave.s.color = select(float3(0.0f), sel.color, sel.sums);
            wave.s.glow = sel.glow; wave.s.seed = r.seed; wave.s.rpath = r.path;
            if (!sel.sums) {
                wave.x.sel_r = waveSample(sel.r); wave.x.sel_f = sel.r.f; wave.x.sel_radiance = sel.r.radiance;
                wave.x.sel_w_sum = sel.w_sum; wave.x.sel_random_state = sel.random_state;
                scene.waveSaveRestir(path, wave.x);
            }
            scene.waveSave(path, wave.s, scene.waveKey(wave.s.hit));
            return;
        }
        if (!scene.dispersionUsed() || !nextPart(sel, r, ended.jac, path, scene.frame() * scene.samples(),
            scene.restirUsed(), scene.samples())) {
            break;
        }
        // The next part of a sample past dispersive glass, to its end in this launch, by the walks above
        wave = noWave();
        scene.currentDomain(p, dom);
        seedDomain(scene, p, r.seed, dom);
    }
    let seen: float3 = sel.glow / float(scene.samples());
    scene.addColor(p, float4(select(seen, seen + sel.color, sel.sums), 1.0f));
    // Its hit the path's own, none once resumed: CUDA, which alone has waves, stores none
    if (!sel.sums) scene.storeReservoirInitial(p, finalize(sel, 1.0f), dom.hit);
    scene.waveSave(path, wave.s, UINT_MAX);
}
HOOK_EXPORT(wave, (path: uint, resume: bool, stop: uint), void, path, resume, stop)
#endif
#ifdef FK_POOL
// A path of the pool as its slot keeps it between two launches: its pixel and its sample of it
public struct HeldPath { public WaveState s; public Stay stay; public uint pixel; public uint k; };
// Slot's share of a launch in a scene of subsurface scattering, in place of the initial pass: on with the path it holds,
// else with the next of the launch's items, until it has taken SUBSURFACE_SLICE steps, whose walk then stays held here
// for another launch: no launch lasts longer than its slots' steps, however long a walk. A path counts for some steps
// itself. Each item's sample counts as it starts, its light as it ends; a resampled one's reservoir is stored when its
// walk is first held or ended, past which its light is summed
public func pool<S: IScene>(scene: S, slot: uint) {
    let size: uint2 = scene.renderSize();
    let scale: float = 1.0f / float(scene.samples());
    var held: HeldPath;
    var on: bool = scene.poolLoad(slot, held);
    var again: bool = false;  // The same sample's next part
    var others: bool = false;  // A pixel's paths past its sample's first, summed
    var spent: uint = 0u;
    var sel: Selection = emptySelection();
    var r: Reservoir = emptyReservoir();
    while (on || again || spent < SUBSURFACE_SLICE) {
        var dom: Domain = {};
        var wave: WaveWalk = noWave();
        if (on) {
            wave.s = held.s;
            wave.stay = held.stay;
            wave.x.chain.path = 0u;  // Held paths resample no more
            wave.resume = true;
            sel.sums = true;
            sel.color = held.s.color; sel.glow = held.s.glow;
            r.seed = held.s.seed; r.path = held.s.rpath;
        } else if (!again) {
            let item: uint = scene.takeItem();
            if (item == UINT_MAX) break;
            held.pixel = item % (size.x * size.y);
            held.k = scene.frame() * scene.samples() + item / (size.x * size.y);
            others = item >= size.x * size.y;
        }
        let p: int2 = int2(int(held.pixel % size.x), int(held.pixel / size.x));
        scene.poolPixel(slot, held.pixel);
        if (again) {
            scene.currentDomain(p, dom);
            seedDomain(scene, p, r.seed, dom);
        } else if (!on) {
            // As restir_initial starts it
            let pixel_seed: uint = stream(hash(held.k), held.pixel);
            sel = emptySelection();
            sel.sums = !scene.restirUsed() || others;
            sel.random_state = stream(pixel_seed, STREAM_SELECT);
            sel.r.seed = stream(pixel_seed, 0u);
            var seen: float3 = float3(0.0f);
            let any_seen: bool = scene.currentDomain(p, dom);
            let begun: bool = any_seen && beginPath(scene, p, held.pixel, held.k, dom, scale, r, dom, seen);
            if (any_seen) scene.addColor(p, float4(seen, select(1.0f, 0.0f, others)));
            spent += SUBSURFACE_PATH;
            if (!begun) {
                if (!sel.sums) scene.storeReservoirInitial(p, finalize(sel, 1.0f), dom.hit);
                continue;
            }
        }
        wave.stay.left = SUBSURFACE_SLICE;
        // By walk's own instance, summing or not, so that a scene without a pool compiles no walk for one
        let ended: Shift = walkPaths<S, false>(scene, dom, r, false, scale, sel, wave);
        spent += SUBSURFACE_SLICE - wave.stay.left;
        if (!sel.sums) {
            scene.storeReservoirInitial(p, finalize(sel, 1.0f), dom.hit);
            sel.sums = true;
            sel.color = float3(0.0f);
        }
        on = wave.suspended;
        if (on) {
            held.s = wave.s;
            held.stay = wave.stay;
            held.s.color = sel.color; held.s.glow = sel.glow;
            held.s.seed = r.seed; held.s.rpath = r.path;
            break;
        }
        again = scene.dispersionUsed() && nextPart(sel, r, ended.jac, held.pixel, held.k, false, 1u);
        if (!again) scene.addColor(p, float4(sel.color + sel.glow / float(scene.samples()), 0.0f));
    }
    scene.poolSave(slot, held, on);
}
HOOK_EXPORT(pool, (slot: uint), void, slot)
#endif
#if defined(FK_RESTIR_PASSES) && !defined(FK_REGEN_ALONE)
HOOK_EXPORT(restir_initial, (global_invocation_id: uint3), void, global_invocation_id)
HOOK_EXPORT(restir_temporal, (global_invocation_id: uint3), void, global_invocation_id)
HOOK_EXPORT(restir_temporal_shift, (workgroup_id: uint3, local_invocation_index: uint), void, workgroup_id,
    local_invocation_index)
HOOK_EXPORT(restir_shift, (workgroup_id: uint3, local_invocation_index: uint), void, workgroup_id,
    local_invocation_index)
HOOK_EXPORT(restir_spatial, (global_invocation_id: uint3), void, global_invocation_id)
#endif
#endif
#if defined(FK_RESTIR_PASSES) && !defined(FK_RAYGEN_PASSES)
#ifndef FK_PASS_KERNELS
[CudaDeviceExport] public func pt_initial_hook(id: uint3) { restir_initial<HookScene, false>(HookScene(), id); }
HOOK_EXPORT(restir_temporal_count, (global_invocation_id: uint3, local_invocation_index: uint), void,
    global_invocation_id, local_invocation_index)
HOOK_EXPORT(restir_temporal_prepass, (global_invocation_id: uint3, local_invocation_index: uint), void,
    global_invocation_id, local_invocation_index)
#endif
HOOK_EXPORT(restir_count, (global_invocation_id: uint3, local_invocation_index: uint), void,
    global_invocation_id, local_invocation_index)
HOOK_EXPORT(restir_prepass, (global_invocation_id: uint3, local_invocation_index: uint), void,
    global_invocation_id, local_invocation_index)
HOOK_EXPORT(restir_duplicates, (global_invocation_id: uint3, local_invocation_id: uint3, local_invocation_index: uint),
    void, global_invocation_id, local_invocation_id, local_invocation_index)
#endif
#endif
