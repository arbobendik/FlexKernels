implementing pathtracer;

// Its arguments only in the FK_FCPT_WALK build, else nothing
#ifdef FK_FCPT_WALK
#define AT_FCPT(...) __VA_ARGS__
#else
#define AT_FCPT(...)
#endif

#ifdef FK_RESTIR
// ReSTIR PT Enhanced (Lin, Kettunen and Wyman 2026)

// How a path ends: next event estimation, emissive surface, point light sphere, environment or environment by next event estimation
public static const uint END_NEE = 0u;
public static const uint END_EMIT = 1u;
public static const uint END_POINT = 2u;
public static const uint END_ENV = 3u;
public static const uint END_SKY = 4u;

// Reconnection vertex: none (pure random replay), triangle hit, NEE light vertex or environment direction
public static const uint RC_NONE = 0u;
public static const uint RC_SURFACE = 1u;
public static const uint RC_LIGHT = 2u;
public static const uint RC_ENV = 3u;
#endif

// Bit offsets of the packed path description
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
public static const uint PATH_SPECTRAL = 23u;
// The path's wavelength number in stratum PATH_STRATUM of 128 when PATH_STRATIFIED is set, else drawn uniformly
public static const uint PATH_STRATIFIED = 24u;
public static const uint PATH_STRATUM = 25u;
// Last vertex transparent passes push the bounces to: K = b + 1 within PATH_K's 5 bits
public static const uint LAST_VERTEX = 30u;
// Bounces by kind in 6-bit fields of a count and a guard bit at these offsets, as Cycles counts them: diffuse and
// glossy reflection, transmission, volume scattering and transparent passes; limits alike, 31 for none
public static const uint BOUNCE_DIFFUSE = 0u;
public static const uint BOUNCE_GLOSSY = 6u;
public static const uint BOUNCE_TRANSMISSION = 12u;
public static const uint BOUNCE_VOLUME = 18u;
public static const uint BOUNCE_TRANSPARENT = 24u;
public static const uint BOUNCE_GUARDS = 0x20820820u;
public static const uint NO_BOUNCE_LIMITS = 0x1F7DF7DFu;
// Bit of Reservoir.bounces set for a contribution Cycles clamps as direct
public static const uint BOUNCES_DIRECT = 30u;

// Random streams besides the noise addresses of the vertices
public static const uint STREAM_SELECT = 193u;
// Tracking through a varying medium
public static const uint STREAM_MEDIUM = 320u;
// Tracking from the camera
public static const uint STREAM_CAMERA = 384u;

// No lobe: camera rays
public static const uint LOBE_NONE = 3u;

// Stream compaction of the temporal and paired spatial shifts (Sec. 6.2.2), sorted into bins of equal reconnection type and replay depth
public static const uint SHIFT_DEPTHS = 8u;
public static const uint SHIFT_BINS = 40u;

public static const float POW32 = 4294967296.0;
#endif

// Single-vertex roughness threshold (Sec. 4.2)
static const float RESTIR_ROUGHNESS = 0.2;
// Dual ray footprint constant c / 100 * 4 PI of Eq. 5 with c = 0.02
static const float RESTIR_FOOTPRINT = 0.0025132741228718345;
// Temporal confidence cap and its duplication-driven reduction (Sec. 5)
static const float RESTIR_CAP = 20.0;
static const float RESTIR_CAP_MIN = 1.0;
static const float RESTIR_DUPLICATION_ALPHA = 0.1;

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
    // Bounces by kind of a stored suffix, and the transparent passes before it
    __extern_cpp public uint bounces;
}

__target_intrinsic(cuda, "Shift")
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
    // Cycles' clamps of direct and indirect contributions times their scale, 0 for none
    __extern_cpp public float2 clamps = float2(0.0f);
#endif
}

// Bounds, normal cone (w, cos_theta_o) and power phi of a node's emitters
__target_intrinsic(cuda, "LightNode")
__extern_cpp public struct LightBounds {
    __extern_cpp public float3 low;
    __extern_cpp public float3 high;
    __extern_cpp public float3 w;
    __extern_cpp public float phi;
    __extern_cpp public float cos_theta_o;
#ifdef FK_FCPT_WALK
    // 0 lit on both faces, 1 on w's side alone (a lamp, or a node of lamps alone), 2 a planar lamp's leaf, dark
    // behind its plane through the bounds' centre
    __extern_cpp public uint8_t facing = 0;
#endif
};

#ifdef FK_RESTIR
__target_intrinsic(wgsl, "Ray")
__target_intrinsic(cuda, "FKRay")
__extern_cpp public struct Ray {
    __extern_cpp public float3 origin;
    __extern_cpp public float3 unit_direction;
}

__target_intrinsic(wgsl, "Hit")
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
#ifdef FK_FCPT_WALK
    // Pixel cone: width at x0 and spread angle
    __extern_cpp public float width;
    __extern_cpp public float spread;
    // The camera's raster point of the sample, (-1, -1) for none
    __extern_cpp public float2 raster;
#endif
}

// Sampling record of the previous path vertex for the reconnection criteria (Sec. 4)
__extern_cpp public struct Vertex {
    __extern_cpp public bool rough;
    __extern_cpp public uint lobe;
    __extern_cpp public float pdf;
    __extern_cpp public float cos;
    __extern_cpp public bool inside;
}

// Homogeneous medium: scattering, extinction, Henyey-Greenstein g
__target_intrinsic(cuda, "FKMedium")
__extern_cpp public struct Medium {
    __extern_cpp public float3 scatter = float3(0.0f);
    __extern_cpp public float3 extinction = float3(0.0f);
    __extern_cpp public float g = 0.0f;
}

// Media behind and in front of a hit's face
__extern_cpp public struct MediumSides {
    __extern_cpp public Medium behind;
    __extern_cpp public Medium front;
    __extern_cpp public uint2 fillings;
    __extern_cpp public float3 face;
}

__target_intrinsic(wgsl, "Surface")
__target_intrinsic(cuda, "FKSurface")
__extern_cpp public struct Surface {
    __extern_cpp public float3 smooth_n;
    __extern_cpp public float3 geometry_n;
    __extern_cpp public float geometry_offset;
    __extern_cpp public Material material;
    __extern_cpp public bool skip;
    __extern_cpp public uint random_state;
#ifdef FK_FCPT_WALK
    // Share of rays the surface stops, the rest pass straight through
    __extern_cpp public float coverage = 1.0f;
    // Volume behind the face: its medium and a varying one's material key, else UINT_MAX
    __extern_cpp public bool encloses = false;
    __extern_cpp public Medium volume;
    __extern_cpp public uint fills = UINT_MAX;
    // Fiber tangent, its length the table level + 1, 0 off hair
    __extern_cpp public float3 hair = float3(0.0f);
#endif
    // Its closures, Mix and Add Shaders flattened: the consumer's range (offset, count) of fkClosureMaterial and
    // fkClosureWeight, read for count >= 2; else its material alone
    __extern_cpp public uint closure_offset = 0u;
    __extern_cpp public uint closure_count = 0u;
}

#ifdef FK_FCPT_WALK
// Media on either side of the vertex and the segment reaching it, for its shadow rays
__extern_cpp public struct ShadowContext {
    __extern_cpp public float3 extinction_behind;
    __extern_cpp public float3 extinction_front;
    __extern_cpp public uint2 fillings;
    __extern_cpp public float3 side;
    __extern_cpp public uint depth;
    __extern_cpp public uint lobe;
    __extern_cpp public bool surface;
    __extern_cpp public float length;
    __extern_cpp public float width;
    // Hit the shadow ray starts on, skipped by its traversal
    __extern_cpp public Hit own;
    __extern_cpp public bool fiber;
}
#endif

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
}

// Light sampling at the vertex the ray left, for MIS of the emission the ray meets
__extern_cpp public struct NEEVertex {
    __extern_cpp public bool none;
    __extern_cpp public float pdf;
    __extern_cpp public float3 origin;
    __extern_cpp public float3 smooth_n;
    __extern_cpp public float3 start;
}

__extern_cpp public struct SkySample {
    __extern_cpp public float3 dir;
    __extern_cpp public float3 radiance;
    // Radiance times the weighted BSDF of skyBSDF
    __extern_cpp public float3 color;
    __extern_cpp public uint random_state;
}
#endif

#ifdef FK_RESTIR_PASSES
__extern_cpp public struct ShiftJob {
    __extern_cpp public Domain dom;
    __extern_cpp public Reservoir r;
}
#endif

[ForceInline] func addGlow(inout sel: Selection, glow: float3) {
    AT_FCPT(sel.glow += glow;)
}
[ForceInline] public Selection emptySelection() {
    __target_switch {
    case cuda: __intrinsic_asm "Selection{}";
    default: return {};
    }
}

#ifdef FK_RESTIR
[ForceInline] Hit noHit() { return Hit(float2(0.0f), UINT_MAX, 0u, 0u, 0.0f); }

[ForceInline] public Hit reservoirHit(Reservoir r) {
    __target_switch {
    case cuda: __intrinsic_asm "fcptReservoirHit($0)";
    default: return Hit(asfloat(r.rc.zw), r.rc.x, r.rc.y, 0u, 0.0f);
    }
}
[ForceInline] public Reservoir emptyReservoir() {
    __target_switch {
    case cuda: __intrinsic_asm "Reservoir{}";
    default: return {};
    }
}
[ForceInline] public void withReservoirHit(inout Reservoir r, __constref Hit hit) {
    __target_switch {
    case cuda: __intrinsic_asm "fcptWithReservoirHit($0, $1)";
    default: r.rc = uint4(hit.instance_index, hit.triangle_index, asuint(hit.uv));
    }
}

[ForceInline] public bool coneUsed() {
    __target_switch {
    case wgsl: case glsl: return false;
    default: return true;
    }
}
[ForceInline] func coneOf(dom: Domain) -> float2 {
#ifdef FK_FCPT_WALK
    return float2(dom.width, dom.spread);
#else
    return float2(0.0f);
#endif
}

// Lobe the ray arriving at vertex b left by, LOBE_NONE for camera rays
func arrivalLobe(b: uint, prev_lobe: uint) -> uint {
    return select(LOBE_NONE, prev_lobe, b > 0u);
}

[ForceInline] public bool mediaUsed() {
    __target_switch {
    case wgsl: case glsl: return false;
    default: return true;
    }
}

func boundsVolume(surface: Surface) -> bool {
#ifdef FK_FCPT_WALK
    return surface.encloses;
#else
    return false;
#endif
}
// Leaving a volume enters the medium outside it
func mediumSides(surface: Surface, medium: Medium, filling: uint, dir: float3, outside: Medium) -> MediumSides {
    var sides: MediumSides = MediumSides(medium, medium, uint2(filling), surface.geometry_n);
#ifdef FK_FCPT_WALK
    if (surface.encloses) {
        sides.behind = surface.volume;
        sides.fillings.x = surface.fills;
        if (dot(dir, surface.geometry_n) > 0.0f) {
            sides.front = outside;
            sides.fillings.y = UINT_MAX;
        }
    }
#endif
    return sides;
}

#ifdef FK_FCPT_WALK
func shadowContext(surface: Surface, turned: bool, extinction: float3, filling: uint, dir: float3, depth: uint, lobe: uint, length: float, width: float, own: Hit, fiber: bool, outside: Medium) -> ShadowContext {
    // A face bounding no volume: the same medium on both sides
    var context: ShadowContext = ShadowContext(extinction, extinction, uint2(filling), surface.geometry_n, depth, lobe, true, length, width, own, fiber);
    if (surface.encloses) {
        var faced: Surface = surface;
        faced.geometry_n = select(surface.geometry_n, - surface.geometry_n, turned);
        let sides: MediumSides = mediumSides(faced, Medium(float3(0.0f), extinction, 0.0f), filling, dir, outside);
        // The face's sides as the faced normal sees them
        context = ShadowContext(sides.behind.extinction, sides.front.extinction, sides.fillings, surface.geometry_n, depth, lobe, true, length, width, own, fiber);
        if (turned) {
            context = ShadowContext(sides.front.extinction, sides.behind.extinction, sides.fillings.yx, surface.geometry_n, depth, lobe, true, length, width, own, fiber);
        }
    }
    return context;
}
#endif

// T(d) = exp(-extinction * d), free flight by channel c of probability 1 / 3, PDF_c(t) = scatter_c * exp(-scatter_c * t)
// PDF(t) = sum_c scatter_c * exp(-scatter_c * t) / 3, P(t > d) = sum_c exp(-scatter_c * d) / 3
// Unscattered: T(d) / P(t > d) = 3 * exp(-extinction * d) / sum_c exp(-scatter_c * d)
// Scattered at d: scatter * T(d) / PDF(d) = 3 * scatter * exp(-extinction * d) / sum_c scatter_c * exp(-scatter_c * d)
func flightWeight(scatter: float3, extinction: float3, distance: float, scatters: bool) -> float3 {
    let survived: float3 = exp(- scatter * distance);
    let passed: float3 = 3.0f * exp(- extinction * distance);
    return select(passed / (survived.x + survived.y + survived.z), scatter * passed / dot(scatter, survived), scatters);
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
    // Inversion divides by g, sample isotropic instead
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
    // Uniform azimuth around dir
    let r: float = sqrt(max(1.0f - mu * mu, 0.0f));
    let angle: float = 2.0f * PI * uv.y;
    pdf = phaseHG(g, mu);
    return normalize(tangentToWorld(float3(r * cos(angle), mu, r * sin(angle)), dir));
}

[ForceInline] public bool layersUsed() {
    __target_switch {
    case wgsl: case glsl: return false;
    default: return true;
    }
}

// Inside a layer passed on to when arriving behind its face
func arrivesBehind(dir: float3, n: float3) -> bool {
    return dot(dir, n) > 0.0f;
}
#endif

[CudaDeviceExport] public func safeDivide(a: float3, b: float3) -> float3 {
    return select(a / b, float3(0.0f), b == float3(0.0f));
}

// Resampling target: greyscale of the magnitude, > 0 wherever a signed f is not 0
[CudaDeviceExport] public func resamplingTarget(f: float3) -> float { return rgb_to_greyscale(abs(f)); }

// Weighted reservoir sampling (Sec. 6.3): w_sum += w, candidate kept with probability w / w_sum
[CudaDeviceExport] public func offer(inout sel: Selection, candidate: Reservoir, weight: float3) {
    let w: float = resamplingTarget(weight);
    // Reject 0, NaN and infinite weights
    if (!(w > 0.0f && w < 3.0e38f)) {
        return;
    }
    var clamped: float3 = weight;
#ifdef FK_RESTIR
    // Clamped as Cycles clamps each contribution
    let direct: bool = extractBits(candidate.bounces, BOUNCES_DIRECT, 1u) == 1u;
    clamped = clampContribution(weight, select(sel.clamps.y, sel.clamps.x, direct));
#endif
#ifdef FK_FCPT_WALK
    // ReSTIR off: contributions summed
    if (sel.sums) {
        sel.color += clamped;
        return;
    }
#endif
    sel.w_sum += w;
    sel.color += clamped;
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
#ifdef FK_RESTIR
    // Clamped before its MIS weight, as Cycles clamps a sample: clamp(mis x, mis c) = mis clamp(x, c)
    let clamps: float2 = sel.clamps;
    sel.clamps = clamps * mis;
#endif
    offer(sel, candidate, mis * shifted.f * r.w);
#ifdef FK_RESTIR
    sel.clamps = clamps;
#endif
}

[CudaDeviceExport] public func finalize(sel: Selection, c: float) -> Reservoir {
    var r: Reservoir = sel.r;
    let p_hat: float = resamplingTarget(r.f);
    r.w = select(0.0f, sel.w_sum / p_hat, p_hat > 0.0f);
    r.c = c;
    return r;
}

// Direct as Cycles clamps it: light sampled at the first vertex, and emission met by its bounce, past counts by kind
[CudaDeviceExport] public func withEnd(r: Reservoir, end_type: uint, end: uint, f: float3, counts: uint) -> Reservoir {
    var candidate: Reservoir = r;
    candidate.path = insertBits(insertBits(r.path, end, PATH_END, 5u), end_type, PATH_TYPE, 3u);
    candidate.f = f;
#ifdef FK_RESTIR
    let bounces: uint = counts & (NO_BOUNCE_LIMITS & ~(31u << BOUNCE_TRANSPARENT));
    let met: bool = end_type == END_EMIT || end_type == END_POINT || end_type == END_ENV;
    let direct: bool = bounces == 0u || (met && (bounces & ~0x41041u) == 0u && (bounces & (bounces - 1u)) == 0u);
    candidate.bounces = insertBits(r.bounces, select(0u, 1u, direct), BOUNCES_DIRECT, 1u);
#endif
    return candidate;
}

// A contribution scaled to Cycles' clamp c, sum(|rgb|) <= 3 c, none for c = 0, its components not finite 0 first
[CudaDeviceExport] public func clampContribution(color: float3, clamp: float) -> float3 {
    let finite: float3 = select(float3(0.0f), color, isfinite(color));
    let sum: float = abs(finite.x) + abs(finite.y) + abs(finite.z);
    return finite * select(1.0f, 3.0f * clamp / sum, clamp > 0.0f && sum > 3.0f * clamp);
}


// Sign turning the normals toward the arriving ray, kept for transmitting surfaces
[CudaDeviceExport] public func facingSign(transmission: float, face: float3, direction: float3) -> float {
    return select(-1.0f, 1.0f, transmission > 0.0f || dot(face, direction) < 0.0f);
}

// Russian roulette: q = min(max(throughput) / density, 1)
[CudaDeviceExport] public func survivalProbability(throughput: float3, density: float) -> float {
    __target_switch {
    case wgsl:
    let importancy_factor: float3 = throughput / density;
    return clamp(max(importancy_factor.x, max(importancy_factor.y, importancy_factor.z)), 0.0f, 1.0f);
    default:
    return min(max(max(throughput.x, max(throughput.y, throughput.z)) / density, 0.0f), 1.0f);
    }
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
    let wi: float3 = normalize(p - center);
    let d2: float = dot(p - center, p - center);
    let r2: float = dot(diagonal, diagonal) / 4.0f;
#ifdef FK_FCPT_WALK
    if (node.facing == 2u && !(dot(node.w, p - center) > 0.0f)) {
        return 0.0f;
    }
    let cos_theta_w: float = select(abs(dot(node.w, wi)), dot(node.w, wi), node.facing != 0u);
#else
    let cos_theta_w: float = abs(dot(node.w, wi));
#endif
    let sin_theta_o: float = sine(node.cos_theta_o);
    // sin(theta_b) = r / d of the bounding sphere, all directions from inside it
    let cos_theta_b: float = select(sqrt(max(1.0f - r2 / d2, 0.0f)), -1.0f, d2 < r2);
    let sin_theta_b: float = sine(cos_theta_b);
    let cos_theta_x: float = cosSubClamped(sine(cos_theta_w), cos_theta_w, sin_theta_o, node.cos_theta_o);
    let sin_theta_x: float = select(sine(cos_theta_w) * node.cos_theta_o - cos_theta_w * sin_theta_o, 0.0f, cos_theta_w > node.cos_theta_o);
    let cos_theta_p: float = cosSubClamped(sin_theta_x, cos_theta_x, sin_theta_b, cos_theta_b);
    // theta_p >= theta_e = PI / 2 => no light
    if (cos_theta_p <= 0.0f) {
        return 0.0f;
    }
    let cos_theta_i: float = - dot(wi, normal);
    return max(node.phi * cos_theta_p / max(d2, r2)
        * select(cosSubClamped(sine(cos_theta_i), cos_theta_i, sin_theta_b, cos_theta_b), 1.0f, dot(normal, normal) == 0.0f), 0.0f);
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
    pick = min((pick * total - float(child) * shares.x) / shares[child], 0.99999994f);
    probability *= shares[child] / total;
    return child;
}

// Probability of one step down to child
[CudaDeviceExport] public func childShare(first: LightBounds, second: LightBounds, p: float3, normal: float3, child: uint) -> float {
    let shares: float2 = float2(importance(first, p, normal), importance(second, p, normal));
    return select(0.0f, shares[child] / (shares.x + shares.y), shares[child] > 0.0f);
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
    var a: float3 = a_row.xyz;
    var b: float3 = b_row.xyz;
    if (!(dot(a, a) > 0.0f) && a_row.w > 0.0f) {
        let disk: float3x3 = softDisk(light.position, light.variance, ray.origin);
        a = disk[1] - disk[0];
        b = disk[2] - disk[0];
    }
    if (!(dot(a, a) > 0.0f)) {
        return raySphere(light.position, light.variance, ray, max_len);
    }
    let n: float3 = cross(a, b);
    let facing: float = dot(ray.unit_direction, n);
    if (!(facing > 0.0f)) {
        return POW32;
    }
    let t: float = dot(light.position - ray.origin, n) / facing;
    if (!(t > BIAS && t < max_len)) {
        return POW32;
    }
    let p: float3 = ray.origin + t * ray.unit_direction - light.position;
    let uv: float2 = float2(dot(p, a) / dot(a, a), dot(p, b) / dot(b, b));
    return select(POW32, t, select(max(uv.x * uv.x, uv.y * uv.y), dot(uv, uv), a_row.w > 0.0f) <= 1.0f);
}

// Whether the material is a thin surface transmitting diffusely
func isTranslucent(material: Material) -> bool {
    return rgb_to_greyscale(material.translucent) > 0.0f;
}

[ForceInline] public bool coverageUsed() {
    __target_switch {
    case wgsl: case glsl: return false;
    default: return true;
    }
}

// WGSL and GLSL mix no closures; folding mixed to false drops the closure path from their walk
[ForceInline] func closuresActive(active: bool) -> bool {
    __target_switch {
    case wgsl: case glsl: return false;
    default: return active;
    }
}
[ForceInline] func coverageOf(surface: Surface) -> float {
#ifdef FK_FCPT_WALK
    return surface.coverage;
#else
    return 1.0f;
#endif
}

// Uncovered: straight through at IOR 1, emission and absorption kept
func uncovered(surface: Surface, u: float) -> Surface {
    if (!coverageUsed() || u < coverageOf(surface)) {
        return surface;
    }
    var material: Material = {};
    material.albedo = float3(1.0f);
    material.emissive = surface.material.emissive;
    material.transmission = 1.0f;
    material.ior = 1.0f;
    material.absorption = surface.material.absorption;
    var through: Surface = surface;
    through.material = material;
    return through;
}

// Opaque surfaces face the ray with both normals
func facingRay(surface: Surface, dir: float3) -> Surface {
    let facing: float = facingSign(surface.material.transmission, surface.geometry_n, dir);
#ifdef FK_FCPT_WALK
    var faced: Surface = surface;
    faced.smooth_n = surface.smooth_n * facing;
    faced.geometry_n = surface.geometry_n * facing;
    return faced;
#else
    return Surface(surface.smooth_n * facing, surface.geometry_n * facing, surface.geometry_offset, surface.material, surface.skip, surface.random_state);
#endif
}

// Whether the path tracer considers dir to point towards the incorrect side of the surface
func wrongSide(is_inside: bool, refracted: bool, dir: float3, geometry_n: float3) -> bool {
    return (is_inside == refracted) != (dot(dir, geometry_n) > 0.0f);
}
#endif

#ifdef FK_RESTIR
public interface IScene {
    public Hit traverseInstanceBVH(Ray ray, bool consider_point_lights, float max_len, bool surface, Hit left, bool viewed);
#ifndef FK_FCPT_WALK
    public float3 shadowTransmittance(Ray ray, float l);
#endif
    public float3 shadowTransmittanceIn(Ray ray, float l, float3 extinction, uint filling, uint random_state, uint depth, uint lobe, bool surface, float length, float width, Hit left, Hit light);
    public Surface surfaceAt(Hit hit, float3 origin, uint init_random_state);
    public SampleBSDF connectHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, float3 out_dir);
    public SampleBSDF sampleHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, uint random_state);
    public Surface lightSurfaceAt(Hit hit, float3 point, uint init_random_state, float3 dir, uint depth, float length);
    public Surface surfaceAtPath(Hit hit, float3 origin, uint init_random_state, float width, uint layer, uint depth, uint lobe, float3 dir
        AT_FCPT(, float2 raster));
    public uint layers(Hit hit);
    public float majorant(uint filling);
    public bool varyingUsed();
    public bool hairUsed();
    public bool dispersionUsed();
    public bool lampsUsed();
    public bool shadowFirst();
    public bool worldReadsPath();
    public bool flagsEscapes();
    public Medium outsideMedium(Hit hit);
    public Medium cameraMedium(float3 direction, float distance, out uint filling);
    public float trackMedium(uint filling, float3 origin, float3 dir, float distance, inout uint random_state, inout float3 weight, inout float3 glowed, inout float3 scatter, inout float3 extinction, inout float g, uint depth, uint lobe, bool camera);
    public void scattered(float3 scatter, float3 extinction);
    public float3 hitPosition(Hit hit);
    public float3x3 worldTriangle(uint instance_index, uint triangle_index);
    public LightBounds lightBounds(uint n);
    public uint4 lightNode(uint n);
    public uint lightSecond(uint n);
    public uint lightSlot(Hit hit);
#ifdef FK_FCPT_WALK
    public bool lightMisOff(Hit hit);
#endif
    public uint4 lightTrail(uint j);
    public bool slotLeaf(uint n, uint j, uint4 trail_texel);
    public Light light(uint index);
    public uint triangleOffset(uint instance_index);
#ifdef FK_FCPT_WALK
    // Cycles' light distribution, which a scene with its light tree off picks lights by in place of the light tree:
    // whether it is off, its entries' count, cumulative shares and slots, and a slot's share
    public bool lightTreeOff();
    public uint distributionCount();
    public float distributionCdf(uint i);
    public uint distributionSlot(uint i);
    public float distributionShare(uint j);
#endif
    public float3 calculatePointLightContrib(uint index, float3 dir, uint depth, uint lobe, float length);
    public float3 env_map_sample(float3 dir, uint depth, uint lobe);
    public bool zUp();
    public bool twoSided();
    public float4 environmentCdf(uint2 cell);
    public uint2 environmentCdfSize();
    public uint2 environmentMapSize();
    public float3 ambient();
    public uint maxBounces();
    public uint bounceLimits();
    public float clampDirect();
    public float clampIndirect();
    public float filterGlossy();
    public uint caustics();
#ifdef FK_RESTIR_PASSES
    public uint2 renderSize();
    public uint frame();
    public float3x3 viewMatrix();
    public float3 cameraPosition();
    public float3x3 prevViewMatrix();
    public float3 prevCameraPosition();
    public int4 pairing(int2 texel, uint t);
    public uint4 reservoirPrevious(int2 q, uint layer);
    // Domain of the sample of seed as the previous frame traced it at q
    public Domain previousDomain(int2 q, uint seed);
    public uint restirNeighbours();
    public Reservoir loadReservoirPrevious(int2 q);
    public Reservoir loadReservoirInitial(int2 p);
    public Reservoir loadReservoirTemporal(int2 p);
    // Domain of the sample of seed at p
    public bool storedDomainInitial(int2 p, uint seed, out Domain dom);
    public bool storedDomainTemporal(int2 p, uint seed, out Domain dom);
    // Whether the previous frame had this frame's camera and scene, so that every sample keeps the domain it had
    // there; and whether shifts reach the previous frame's scene
    public bool sceneUnchanged();
    public bool previousScenes();
    // The temporal neighbour of p's sample, as the round's count pass stored it this frame
    public void storeTemporalNeighbor(int2 p, int2 q);
    public int2 loadTemporalNeighbor(int2 p);
    // Whether the temporal round's shifts come from its queue, else restir_temporal makes each pixel's itself
    public bool temporalQueued();
    // Shift of r into dom in the previous frame's scene
    public Shift shiftPrevious(Domain dom, Reservoir r);
    // The walk, run on cuda by the consumer
    public Shift walkCallable(Domain dom, Reservoir r, bool replay, float scale, inout Selection sel);
    // Pixel coordinates of position seen by the previous or the current frame's camera
    public float2 pixelOf(float3 position, bool previous);
    // Reuse on, or each path's contribution summed
    public bool restirUsed();
    // The colour a path of p sees whose camera ray dom met nothing, at its weight scale
    public float3 missed(int2 p, Domain dom, float scale);
    // Color added to p's accumulation, w its sample count
    public void addColor(int2 p, float4 color);
#ifdef FK_REGEN
    // Path regeneration, ReSTIR off at one path per pixel, under a camera in no medium: a walk takes the next work
    // item where its path ends, UINT_MAX where none is left, and stores each item's colour, w its sample count
    public bool regenerates();
    public uint takeItem();
    public void storePathColor(uint item, float4 color);
    // The regenerating walk, run on cuda by the consumer
    public Shift walkRegenCallable(Domain dom, Reservoir r, float scale, inout Selection sel);
#endif
    public uint queueCountAdd(uint bin, uint jobs);
    public uint queueCountLoad(uint bin);
    public uint queueCursorAdd(uint bin, uint jobs);
    public void queueJobStore(uint index, uint job);
    public void queueDispatchStore(uint x, uint y, uint z);
    public uint queuedShifts(uint index);
    public bool currentDomain(int2 p, out Domain dom);
    public uint samples();
    public uint restirDecorrelation();
    public uint isTemporal();
    public float3x3 invViewMatrix();
    public void storeReservoirInitial(int2 p, Reservoir r, Hit x1);
    public void storeReservoirTemporal(int2 p, Reservoir r, Hit x1);
    public void storeReservoirPrevious(int2 p, Reservoir r, Hit x1);
    public void storePreviousLayer(int2 p, uint layer, uint4 value);
    public uint4 duplication(int2 q);
    public void storeDuplication(int2 p, uint4 value);
    public uint4 temporalShift(int2 p, uint layer);
    public void storeTemporalShift(int2 p, uint layer, uint4 value);
    public uint4 shiftData(int2 p, uint layer);
    public void storeShiftData(int2 p, uint layer, uint4 value);
    public uint4 reservoirTemporal(int2 q, uint layer);
    public void storeColor(int2 p, uint layer, float4 color);
#endif
}
#endif

#ifdef FK_RESTIR
public struct HookScene : IScene {
    __target_intrinsic(wgsl, "traverseInstanceBVH($0, $1, $2, $4)")
    __target_intrinsic(cuda, "fcptTraverseInstanceBVH($0, $1, $2, $3, $4, $5)")
    public Hit traverseInstanceBVH(Ray ray, bool consider_point_lights, float max_len, bool surface, Hit left, bool viewed);
#ifndef FK_FCPT_WALK
    __target_intrinsic(wgsl, "shadowTransmittance($0, $1)")
    __target_intrinsic(cuda, "fcptShadowTransmittance($0, $1)")
    public float3 shadowTransmittance(Ray ray, float l);
#endif
    // Shadow ray transmittance through media and occluders
    __target_intrinsic(wgsl, "shadowTransmittance($0, $1)")
    __target_intrinsic(cuda, "fcptShadowTransmittanceIn($0, $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)")
    public float3 shadowTransmittanceIn(Ray ray, float l, float3 extinction, uint filling, uint random_state, uint depth, uint lobe, bool surface, float length, float width, Hit left, Hit light);
    __target_intrinsic(wgsl, "surfaceAt($0, $1, $2)")
    __target_intrinsic(cuda, "fcptSurfaceAt($0, $1, $2)")
    public Surface surfaceAt(Hit hit, float3 origin, uint init_random_state);
    // Hair's baked far field: throughput, PDF and a sampled direction
    __target_intrinsic(wgsl, "SampleBSDF()")
    __target_intrinsic(cuda, "fcptConnectHair($0, $1, $2, $3, $4)")
    public SampleBSDF connectHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, float3 out_dir);
    __target_intrinsic(wgsl, "SampleBSDF()")
    __target_intrinsic(cuda, "fcptSampleHair($0, $1, $2, $3, $4)")
    public SampleBSDF sampleHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, uint random_state);
    __target_intrinsic(wgsl, "surfaceAt($0, $1, $2)")
    __target_intrinsic(cuda, "fcptLightSurfaceAt($0, $1, $2, $3, $4, $5)")
    public Surface lightSurfaceAt(Hit hit, float3 point, uint init_random_state, float3 dir, uint depth, float length);
    __target_intrinsic(wgsl, "surfaceAt($0, $1, $2)")
#ifdef FK_FCPT_WALK
    __target_intrinsic(cuda, "fcptSurfaceAtPath($0, $1, $2, $3, $4, $5, $6, $7, $8)")
#else
    __target_intrinsic(cuda, "fcptSurfaceAtPath($0, $1, $2, $3, $4, $5, $6, $7)")
#endif
    public Surface surfaceAtPath(Hit hit, float3 origin, uint init_random_state, float width, uint layer, uint depth, uint lobe, float3 dir
        AT_FCPT(, float2 raster));
    __target_intrinsic(wgsl, "1u")
    __target_intrinsic(cuda, "fcptLayers($0)")
    public uint layers(Hit hit);
    __target_intrinsic(wgsl, "0.0f")
    __target_intrinsic(cuda, "fcptMajorant($0)")
    public float majorant(uint filling);
    __target_intrinsic(wgsl, "false")
    __target_intrinsic(cuda, "fcptVaryingUsed()")
    public bool varyingUsed();
    __target_intrinsic(wgsl, "false")
    __target_intrinsic(cuda, "fcptHairUsed()")
    public bool hairUsed();
    __target_intrinsic(wgsl, "(true)")
    __target_intrinsic(cuda, "fcptDispersionUsed()")
    public bool dispersionUsed();
    // Whether the scene has lamps, else no light leaf or hit is one
    __target_intrinsic(wgsl, "(true)")
    __target_intrinsic(cuda, "fcptLampsUsed()")
    public bool lampsUsed();
    // Whether an emitter is shaded only after its shadow test passes
    __target_intrinsic(wgsl, "false")
    __target_intrinsic(cuda, "fcptShadowFirst()")
    public bool shadowFirst();
    // Whether the world's program reads the ray's depth or kind (Light Path), so that a sky sample asks it per lobe
    __target_intrinsic(wgsl, "false")
    __target_intrinsic(cuda, "fcptWorldReadsPath()")
    public bool worldReadsPath();
    // Whether an escape's lobe is flagged (LOBE_ESCAPE), for a renderer's denoising guides; constant where it compiles
    __target_intrinsic(wgsl, "false")
    __target_intrinsic(cuda, "fcptFlagsEscapes()")
    public bool flagsEscapes();
    // Medium a ray enters leaving the volume of hit's face, none by default
    __target_intrinsic(wgsl, "Medium()")
    __target_intrinsic(cuda, "fcptOutsideMedium($0)")
    public Medium outsideMedium(Hit hit);
    // Medium the camera is in, its varying material key or UINT_MAX
    __target_intrinsic(wgsl, "Medium()")
    __target_intrinsic(cuda, "fcptCameraMedium($0, $1, $2)")
    public Medium cameraMedium(float3 direction, float distance, out uint filling);
    __target_intrinsic(wgsl, "0.0f")
    __target_intrinsic(cuda, "fcptTrackMedium($0, $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)")
    public float trackMedium(uint filling, float3 origin, float3 dir, float distance, inout uint random_state, inout float3 weight, inout float3 glowed, inout float3 scatter, inout float3 extinction, inout float g, uint depth, uint lobe, bool camera);
    __target_intrinsic(wgsl, "")
    __target_intrinsic(cuda, "fcptScattered($0, $1)")
    public void scattered(float3 scatter, float3 extinction);
    __target_intrinsic(wgsl, "hitPosition($0)")
    __target_intrinsic(cuda, "fcptHitPosition($0)")
    public float3 hitPosition(Hit hit);
    __target_intrinsic(wgsl, "worldTriangle($0, $1)")
    __target_intrinsic(cuda, "fcptWorldTriangle($0, $1)")
    public float3x3 worldTriangle(uint instance_index, uint triangle_index);
    __target_intrinsic(wgsl, "lightBounds($0)")
    __target_intrinsic(cuda, "fcptLightBounds($0)")
    public LightBounds lightBounds(uint n);
    __target_intrinsic(wgsl, "access_light_tree(4u + 4u * $0)")
    __target_intrinsic(cuda, "fcptLightNode($0)")
    public uint4 lightNode(uint n);
    __target_intrinsic(wgsl, "access_light_tree(3u + 4u * $0).w")
    __target_intrinsic(cuda, "fcptLightSecond($0)")
    public uint lightSecond(uint n);
    __target_intrinsic(wgsl, "lightSlot($0)")
    __target_intrinsic(cuda, "fcptLightSlot($0)")
    public uint lightSlot(Hit hit);
#ifdef FK_FCPT_WALK
    __target_intrinsic(cuda, "fcptLightMisOff($0)")
    public bool lightMisOff(Hit hit);
#endif
    __target_intrinsic(wgsl, "access_light_tree(access_light_tree(0u).y + $0)")
    __target_intrinsic(cuda, "fcptLightTrail($0)")
    public uint4 lightTrail(uint j);
    __target_intrinsic(wgsl, "($2.z == $0)")
    __target_intrinsic(cuda, "fcptSlotLeaf($0, $1)")
    public bool slotLeaf(uint n, uint j, uint4 trail_texel);
    __target_intrinsic(wgsl, "lights[$0]")
    __target_intrinsic(cuda, "fcptLight($0)")
    public Light light(uint index);
    __target_intrinsic(wgsl, "(instance_uint[$0 * INSTANCE_UINT_SIZE] / TRIANGLE_SIZE)")
    __target_intrinsic(cuda, "fcptTriangleOffset($0)")
    public uint triangleOffset(uint instance_index);
#ifdef FK_FCPT_WALK
    __target_intrinsic(wgsl, "(false)")
    __target_intrinsic(cuda, "fcptLightTreeOff()")
    public bool lightTreeOff();
    __target_intrinsic(wgsl, "(0u)")
    __target_intrinsic(cuda, "fcptDistributionCount()")
    public uint distributionCount();
    __target_intrinsic(wgsl, "(1.0f)")
    __target_intrinsic(cuda, "fcptDistributionCdf($0)")
    public float distributionCdf(uint i);
    __target_intrinsic(wgsl, "(0u)")
    __target_intrinsic(cuda, "fcptDistributionSlot($0)")
    public uint distributionSlot(uint i);
    __target_intrinsic(wgsl, "(0.0f)")
    __target_intrinsic(cuda, "fcptDistributionShare($0)")
    public float distributionShare(uint j);
#endif
    __target_intrinsic(wgsl, "calculatePointLightContrib($0)")
    __target_intrinsic(cuda, "fcptCalculatePointLightContrib($0, $1, $2, $3, $4)")
    public float3 calculatePointLightContrib(uint index, float3 dir, uint depth, uint lobe, float length);
    __target_intrinsic(wgsl, "env_map_sample($0)")
    __target_intrinsic(cuda, "fcptEnvMapSample($0, $1, $2)")
    public float3 env_map_sample(float3 dir, uint depth, uint lobe);
    // The scene's up axis, z or else y, the environment map's own
    __target_intrinsic(wgsl, "(false)")
    __target_intrinsic(cuda, "(true)")
    __target_intrinsic(cpp, "(true)")
    public bool zUp();
    // Whether emitters emit on both sides, else toward their front alone
    __target_intrinsic(wgsl, "(false)")
    __target_intrinsic(cuda, "(true)")
    __target_intrinsic(cpp, "(true)")
    public bool twoSided();
    __target_intrinsic(wgsl, "textureLoad(environment_cdf, $0, 0)")
    __target_intrinsic(cuda, "fcptEnvironmentCdf($0)")
    public float4 environmentCdf(uint2 cell);
    __target_intrinsic(wgsl, "textureDimensions(environment_cdf)")
    __target_intrinsic(cuda, "fcptEnvironmentCdfSize()")
    public uint2 environmentCdfSize();
    __target_intrinsic(wgsl, "uniforms_uint.environment_map_size")
    __target_intrinsic(cuda, "fcptEnvironmentMapSize()")
    public uint2 environmentMapSize();
    __target_intrinsic(wgsl, "uniforms_float.ambient")
    __target_intrinsic(cuda, "fcptAmbient()")
    public float3 ambient();
    __target_intrinsic(wgsl, "uniforms_uint.max_bounces")
    __target_intrinsic(cuda, "fcptMaxBounces()")
    public uint maxBounces();
    // Cycles' limits by bounce kind, none on WGSL and GLSL, the tests' fkBounceLimits on the CPU
    public uint bounceLimits() {
        __target_switch {
        case cuda: __intrinsic_asm "fcptBounceLimits()";
        case cpp:
            __requirePrelude("static uint32_t fkBounceLimits = 0x1F7DF7DFu;\n");
            __intrinsic_asm "(fkBounceLimits)";
        default: return NO_BOUNCE_LIMITS;
        }
    }
    // Cycles' clamps of direct and indirect contributions, none on WGSL and GLSL, the tests' on the CPU
    public float clampDirect() {
        __target_switch {
        case cuda: __intrinsic_asm "fcptClampDirect()";
        case cpp:
            __requirePrelude("static float fkClampDirect = 0.0f;\n");
            __intrinsic_asm "(fkClampDirect)";
        default: return 0.0f;
        }
    }
    public float clampIndirect() {
        __target_switch {
        case cuda: __intrinsic_asm "fcptClampIndirect()";
        case cpp:
            __requirePrelude("static float fkClampIndirect = 0.0f;\n");
            __intrinsic_asm "(fkClampIndirect)";
        default: return 0.0f;
        }
    }
    // Cycles' Filter Glossy, none on WGSL and GLSL, the tests' on the CPU
    public float filterGlossy() {
        __target_switch {
        case cuda: __intrinsic_asm "fcptFilterGlossy()";
        case cpp:
            __requirePrelude("static float fkFilterGlossy = 0.0f;\n");
            __intrinsic_asm "(fkFilterGlossy)";
        default: return 0.0f;
        }
    }
    // Cycles' reflective (bit 0) and refractive (bit 1) caustics, both on WGSL and GLSL, the tests' on the CPU
    public uint caustics() {
        __target_switch {
        case cuda: __intrinsic_asm "fcptCaustics()";
        case cpp:
            __requirePrelude("static uint32_t fkCaustics = 3u;\n");
            __intrinsic_asm "(fkCaustics)";
        default: return 3u;
        }
    }
#ifdef FK_RESTIR_PASSES
    __target_intrinsic(wgsl, "uniforms_uint.render_size")
    __target_intrinsic(cuda, "fcptRenderSize()")
    public uint2 renderSize();
    __target_intrinsic(wgsl, "uniforms_uint.frame")
    __target_intrinsic(cuda, "fcptFrame()")
    public uint frame();
    __target_intrinsic(wgsl, "uniforms_float.view_matrix")
    __target_intrinsic(cuda, "fcptViewMatrix()")
    public float3x3 viewMatrix();
    __target_intrinsic(wgsl, "uniforms_float.camera_position")
    __target_intrinsic(cuda, "fcptCameraPosition()")
    public float3 cameraPosition();
    __target_intrinsic(wgsl, "uniforms_float.prev_view_matrix")
    __target_intrinsic(cuda, "fcptPrevViewMatrix()")
    public float3x3 prevViewMatrix();
    __target_intrinsic(wgsl, "uniforms_float.prev_camera_position")
    __target_intrinsic(cuda, "fcptPrevCameraPosition()")
    public float3 prevCameraPosition();
    __target_intrinsic(wgsl, "textureLoad(pairing, $0, $1, 0)")
    __target_intrinsic(cuda, "fcptPairing($0, $1)")
    public int4 pairing(int2 texel, uint t);
    __target_intrinsic(wgsl, "textureLoad(reservoir_prev, $0, $1, 0)")
    __target_intrinsic(cuda, "fcptReservoirPrevious($0, $1)")
    public uint4 reservoirPrevious(int2 q, uint layer);
    __target_intrinsic(wgsl, "previousDomain($0)")
    __target_intrinsic(cuda, "fcptPreviousDomain($0, $1)")
    public Domain previousDomain(int2 q, uint seed);
    __target_intrinsic(wgsl, "uniforms_uint.restir_neighbours")
    __target_intrinsic(cuda, "fcptRestirNeighbours()")
    public uint restirNeighbours();
    __target_intrinsic(wgsl, "loadReservoir(reservoir_prev, $0)")
    __target_intrinsic(cuda, "fcptLoadReservoirPrevious($0)")
    public Reservoir loadReservoirPrevious(int2 q);
    __target_intrinsic(wgsl, "loadReservoir(reservoir_initial, $0)")
    __target_intrinsic(cuda, "fcptLoadReservoirInitial($0)")
    public Reservoir loadReservoirInitial(int2 p);
    __target_intrinsic(wgsl, "loadReservoir(reservoir_temp, $0)")
    __target_intrinsic(cuda, "fcptLoadReservoirTemporal($0)")
    public Reservoir loadReservoirTemporal(int2 p);
    // On wgsl a pixel's one domain, every seed's
    __target_intrinsic(wgsl, "storedDomain(reservoir_initial, $0, &$2)")
    __target_intrinsic(cuda, "fcptStoredDomainInitial($0, $1, $2)")
    public bool storedDomainInitial(int2 p, uint seed, out Domain dom);
    __target_intrinsic(wgsl, "storedDomain(reservoir_temp, $0, &$2)")
    __target_intrinsic(cuda, "fcptStoredDomainTemporal($0, $1, $2)")
    public bool storedDomainTemporal(int2 p, uint seed, out Domain dom);
    __target_intrinsic(wgsl, "(false)")
    __target_intrinsic(cuda, "fcptSceneUnchanged()")
    public bool sceneUnchanged();
    __target_intrinsic(wgsl, "(false)")
    __target_intrinsic(cuda, "fcptPreviousScenes()")
    public bool previousScenes();
    __target_intrinsic(cuda, "fcptStoreTemporalNeighbor($0, $1)")
    public void storeTemporalNeighbor(int2 p, int2 q);
    __target_intrinsic(cuda, "fcptLoadTemporalNeighbor($0)")
    public int2 loadTemporalNeighbor(int2 p);
    __target_intrinsic(wgsl, "(true)")
    __target_intrinsic(cuda, "fcptTemporalQueued()")
    public bool temporalQueued();
    __target_intrinsic(cuda, "fcptShiftPrevious($0, $1)")
    public Shift shiftPrevious(Domain dom, Reservoir r);
    __target_intrinsic(cuda, "fcptWalk($0, $1, $2, $3, $4)")
    public Shift walkCallable(Domain dom, Reservoir r, bool replay, float scale, inout Selection sel);
    __target_intrinsic(cuda, "fcptPixelOf($0, $1)")
    public float2 pixelOf(float3 position, bool previous);
    __target_intrinsic(wgsl, "(true)")
    __target_intrinsic(cuda, "fcptRestirUsed()")
    public bool restirUsed();
    // On wgsl no path misses, a pixel's every path its domain's, and restir_spatial stores the colour
    __target_intrinsic(wgsl, "vec3<f32>(0.0f)")
    __target_intrinsic(cuda, "fcptMissed($0, $1, $2)")
    public float3 missed(int2 p, Domain dom, float scale);
    __target_intrinsic(wgsl, "_ = $1")
    __target_intrinsic(cuda, "fcptAddColor($0, $1)")
    public void addColor(int2 p, float4 color);
#ifdef FK_REGEN
    __target_intrinsic(wgsl, "(false)")
    __target_intrinsic(cuda, "fcptRegenerates()")
    public bool regenerates();
    __target_intrinsic(wgsl, "0xFFFFFFFFu")
    __target_intrinsic(cuda, "fcptTakeItem()")
    public uint takeItem();
    __target_intrinsic(wgsl, "_ = $1")
    __target_intrinsic(cuda, "fcptStorePathColor($0, $1)")
    public void storePathColor(uint item, float4 color);
    __target_intrinsic(cuda, "fcptWalkRegen($0, $1, $2, $3)")
    public Shift walkRegenCallable(Domain dom, Reservoir r, float scale, inout Selection sel);
#endif
    __target_intrinsic(wgsl, "atomicAdd(&shift_queue.counts[$0], $1)")
    __target_intrinsic(cuda, "fcptQueueCountAdd($0, $1)")
    public uint queueCountAdd(uint bin, uint jobs);
    __target_intrinsic(wgsl, "atomicLoad(&shift_queue.counts[$0])")
    __target_intrinsic(cuda, "fcptQueueCountLoad($0)")
    public uint queueCountLoad(uint bin);
    __target_intrinsic(wgsl, "atomicAdd(&shift_queue.cursors[$0], $1)")
    __target_intrinsic(cuda, "fcptQueueCursorAdd($0, $1)")
    public uint queueCursorAdd(uint bin, uint jobs);
    __target_intrinsic(wgsl, "shift_queue.jobs[$0] = $1")
    __target_intrinsic(cuda, "fcptQueueJobStore($0, $1)")
    public void queueJobStore(uint index, uint job);
    __target_intrinsic(wgsl, "shift_queue.dispatch = array<u32, 3>($0, $1, $2)")
    __target_intrinsic(cuda, "fcptQueueDispatchStore($0, $1, $2)")
    public void queueDispatchStore(uint x, uint y, uint z);
    __target_intrinsic(wgsl, "queued_shifts[$0]")
    __target_intrinsic(cuda, "fcptQueuedShifts($0)")
    public uint queuedShifts(uint index);
    __target_intrinsic(wgsl, "currentDomain($0, &$1)")
    __target_intrinsic(cuda, "fcptCurrentDomain($0, $1)")
    public bool currentDomain(int2 p, out Domain dom);
    __target_intrinsic(wgsl, "uniforms_uint.samples")
    __target_intrinsic(cuda, "fcptSamples()")
    public uint samples();
    __target_intrinsic(wgsl, "uniforms_uint.restir_decorrelation")
    __target_intrinsic(cuda, "fcptRestirDecorrelation()")
    public uint restirDecorrelation();
    __target_intrinsic(wgsl, "uniforms_uint.is_temporal")
    __target_intrinsic(cuda, "fcptIsTemporal()")
    public uint isTemporal();
    __target_intrinsic(wgsl, "uniforms_float.inv_view_matrix")
    __target_intrinsic(cuda, "fcptInvViewMatrix()")
    public float3x3 invViewMatrix();
    __target_intrinsic(wgsl, "storeReservoir(reservoir_initial_out, $0, $1, $2)")
    __target_intrinsic(cuda, "fcptStoreReservoirInitial($0, $1, $2)")
    public void storeReservoirInitial(int2 p, Reservoir r, Hit x1);
    __target_intrinsic(wgsl, "storeReservoir(reservoir_temp_out, $0, $1, $2)")
    __target_intrinsic(cuda, "fcptStoreReservoirTemporal($0, $1, $2)")
    public void storeReservoirTemporal(int2 p, Reservoir r, Hit x1);
    __target_intrinsic(wgsl, "storeReservoir(reservoir_prev_out, $0, $1, $2)")
    __target_intrinsic(cuda, "fcptStoreReservoirPrevious($0, $1, $2)")
    public void storeReservoirPrevious(int2 p, Reservoir r, Hit x1);
    __target_intrinsic(wgsl, "textureStore(reservoir_prev_out, $0, $1, $2)")
    __target_intrinsic(cuda, "fcptStorePreviousLayer($0, $1, $2)")
    public void storePreviousLayer(int2 p, uint layer, uint4 value);
    __target_intrinsic(wgsl, "textureLoad(duplication, $0, 0, 0)")
    __target_intrinsic(cuda, "fcptDuplication($0)")
    public uint4 duplication(int2 q);
    __target_intrinsic(wgsl, "textureStore(duplication_out, $0, 0, $1)")
    __target_intrinsic(cuda, "fcptStoreDuplication($0, $1)")
    public void storeDuplication(int2 p, uint4 value);
    __target_intrinsic(wgsl, "textureLoad(temporal_shifts, $0, $1, 0)")
    __target_intrinsic(cuda, "fcptTemporalShift($0, $1)")
    public uint4 temporalShift(int2 p, uint layer);
    __target_intrinsic(wgsl, "textureStore(temporal_shifts_out, $0, $1, $2)")
    __target_intrinsic(cuda, "fcptStoreTemporalShift($0, $1, $2)")
    public void storeTemporalShift(int2 p, uint layer, uint4 value);
    __target_intrinsic(wgsl, "textureLoad(shift_data, $0, $1, 0)")
    __target_intrinsic(cuda, "fcptShiftData($0, $1)")
    public uint4 shiftData(int2 p, uint layer);
    __target_intrinsic(wgsl, "textureStore(shift_data_out, $0, $1, $2)")
    __target_intrinsic(cuda, "fcptStoreShiftData($0, $1, $2)")
    public void storeShiftData(int2 p, uint layer, uint4 value);
    __target_intrinsic(wgsl, "textureLoad(reservoir_temp, $0, $1, 0)")
    __target_intrinsic(cuda, "fcptReservoirTemporal($0, $1)")
    public uint4 reservoirTemporal(int2 q, uint layer);
    __target_intrinsic(wgsl, "textureStore(compute_out, $0, $1, $2)")
    __target_intrinsic(cuda, "fcptStoreColor($0, $1, $2)")
    public void storeColor(int2 p, uint layer, float4 color);
#endif
}
#endif

#ifdef FK_RESTIR
// Shadow test toward a light sample, short of its end
func lightTransmittance<S: IScene>(scene: S, origin: float3, smooth_n: float3, geometry_offset: float, light_dir: float3
    AT_FCPT(, context: ShadowContext, random_state: uint, light: Hit)
    ) -> float3 {
    let unit_light_dir: float3 = normalize(light_dir);
    // Compute quick exit criterion to potentially skip expensive shadow test
    if (dot(smooth_n, unit_light_dir) < 0.0f) {
        return float3(0.0f);
    }
    // Apply geometry offset
    let offset_target: float3 = origin + geometry_offset * smooth_n;
    let light_ray: Ray = Ray(offset_target, unit_light_dir);
#ifdef FK_FCPT_WALK
    // Medium on the side of the light
    let front: bool = dot(context.side, light_dir + geometry_offset * smooth_n) > 0.0f;
    var left: Hit;
    if (context.fiber) left = context.own; else left = noHit();
    return scene.shadowTransmittanceIn(light_ray, shadowLength(light_dir), select(context.extinction_behind, context.extinction_front, front), select(context.fillings.x, context.fillings.y, front), random_state, context.depth, context.lobe, context.surface && !context.fiber, context.length, context.width, left, light);
#else
    return scene.shadowTransmittance(light_ray, shadowLength(light_dir));
#endif
}

#ifdef FK_FCPT_WALK
// A rectangle's point by solid angle from p, as Cycles samples a rect lamp (kernel/light/area.h, after Urena et al.
// 2013, "An Area-Preserving Parametrization for Spherical Rectangles"): the rectangle about c of half axes a and b,
// rand in [0, 1)^2; returns the point in xyz and the density of its direction per steradian in w. Of a rectangle too
// small or seen too grazing for single precision, the planar density, as Cycles falls back to
public func rectSolidAngle(p: float3, c: float3, a: float3, b: float3, rand: float2, sample_point: bool) -> float4 {
    let len_u: float = 2.0f * length(a);
    let len_v: float = 2.0f * length(b);
    let x: float3 = a / (0.5f * len_u);
    let y: float3 = b / (0.5f * len_v);
    var z: float3 = cross(x, y);
    let dir: float3 = c - p;
    var z0: float = dot(dir, z);
    if (z0 > 0.0f) {
        z = - z;
        z0 = - z0;
    }
    let xc: float = dot(dir, x);
    let yc: float = dot(dir, y);
    let x0: float = xc - 0.5f * len_u;
    let x1: float = xc + 0.5f * len_u;
    let y0: float = yc - 0.5f * len_v;
    let y1: float = yc + 0.5f * len_v;
    var nz: float4 = float4(- y0, x1, y1, - x0);
    nz /= sqrt(nz * nz + z0 * z0);
    let g0: float = asin(clamp(- nz.x * nz.y, -1.0f, 1.0f));
    let g1: float = asin(clamp(- nz.y * nz.z, -1.0f, 1.0f));
    let g2: float = asin(clamp(- nz.z * nz.w, -1.0f, 1.0f));
    let g3: float = asin(clamp(- nz.w * nz.x, -1.0f, 1.0f));
    let S: float = - (g0 + g1 + g2 + g3);
    var point: float3 = c;
    if (sample_point) {
        let b0: float = nz.x;
        let b1: float = nz.z;
        let au: float = rand.x * S + g2 + g3;
        let sau: float = sin(au);
        let fu: float = select((cos(au) * b0 + b1) / sau, 0.0f, sau == 0.0f);
        var cu: float = select(-1.0f, 1.0f, fu >= 0.0f) / sqrt(fu * fu + b0 * b0);
        cu = clamp(cu, -1.0f, 1.0f);
        var xu: float = - (cu * z0) / max(sqrt(1.0f - cu * cu), 1e-7f);
        xu = clamp(xu, x0, x1);
        let d2: float = xu * xu + z0 * z0;
        let h0: float = y0 / sqrt(d2 + y0 * y0);
        let h1: float = y1 / sqrt(d2 + y1 * y1);
        let hv: float = h0 + rand.y * (h1 - h0);
        let hv2: float = hv * hv;
        let yv: float = select(y1, hv * sqrt(d2 / (1.0f - hv2)), hv2 < 1.0f - 1e-6f);
        point = p + xu * x + yv * y + z0 * z;
    }
    let nz2: float4 = nz * nz;
    if (S < 1e-5f || min(min(nz2.x, nz2.y), min(nz2.z, nz2.w)) > 0.99999f) {
        let t: float = length(dir);  // To the centre, as Cycles: the same density sampled and evaluated
        let planar: float = - t * t * t / (z0 * len_u * len_v);
        return float4(point, select(planar, 0.0f, !(planar > 0.0f) || isinf(planar)));
    }
    return float4(point, 1.0f / S);
}
// Whether the plane through p of normal n leaves t whole on one side: a triangle, or (rect) the rectangle about t[0]
func oneSide(p: float3, n: float3, t: float3x3, rect: bool) -> bool {
    let c: float3 = float3(dot(n, t[0] - p), dot(n, t[1] - t[0]), dot(n, t[2] - t[0]));
    var s: float4 = float4(c.x, c.x + c.y, c.x + c.z, c.x);
    if (rect) {
        s = float4(c.x + c.y + c.z, c.x + c.y - c.z, c.x - c.y + c.z, c.x - c.y - c.z);
    }
    return all(s > 0.0f) || all(s < 0.0f);
}
// Whether an emissive triangle is drawn by solid angle from p, as Cycles' (kernel/light/triangle.h): its longest edge
// squared above its plane's distance in its normal's own units, else by area
func triangleSpherical(p: float3, t: float3x3) -> bool {
    let n: float3 = cross(t[1] - t[0], t[2] - t[0]);
    let e: float3 = float3(dot(t[1] - t[0], t[1] - t[0]), dot(t[2] - t[0], t[2] - t[0]), dot(t[2] - t[1], t[2] - t[1]));
    let d: float = dot(n, t[0] - p) / dot(n, n);
    return max(e.x, max(e.y, e.z)) > d * d;
}
// The spherical triangle p sees t as: its solid angle; with rand, a direction uniform in it (James Arvo, "Stratified
// Sampling of Spherical Triangles", as Cycles' triangle_light_sample) in xyz, the solid angle in w
public func sphericalTriangle(p: float3, t: float3x3, rand: float2) -> float4 {
    let A: float3 = normalize(t[0] - p);
    let B: float3 = normalize(t[1] - p);
    let C: float3 = normalize(t[2] - p);
    let cos_a: float = dot(B, C);
    let cos_b: float = dot(A, C);
    let cos_c: float = dot(A, B);
    let solid_angle: float = 2.0f * atan2(abs(dot(A, cross(B, C))), 1.0f + cos_a + cos_b + cos_c);
    let cos_alpha: float = clamp(dot(safeNormalize(cross(A, B)), safeNormalize(cross(A, C))), -1.0f, 1.0f);
    let sin_alpha: float = sqrt(max(1.0f - cos_alpha * cos_alpha, 0.0f));
    let alpha: float = acos(cos_alpha);
    let A_hat: float = rand.x * solid_angle;
    let sin_phi: float = sin(A_hat - alpha);
    let cos_phi: float = cos(A_hat - alpha);
    let u: float = cos_phi - cos_alpha;
    let v: float = sin_phi + sin_alpha * cos_c;
    let num: float = (v * cos_phi - u * sin_phi) * cos_alpha - v;
    let den: float = (v * sin_phi + u * cos_phi) * sin_alpha;
    let q: float = select(num / den, 1.0f, den == 0.0f);
    let U: float3 = safeNormalize(C - cos_b * A);
    let C_: float3 = safeNormalize(q * A + sqrt(max(1.0f - q * q, 0.0f)) * U);
    let z: float = 1.0f - rand.y * (1.0f - dot(C_, B));
    let D: float3 = z * B + sqrt(max(1.0f - z * z, 0.0f)) * safeNormalize(C_ - dot(C_, B) * B);
    return float4(D, solid_angle);
}
// Cycles' safe_normalize: a zero vector kept
func safeNormalize(v: float3) -> float3 {
    let l: float = length(v);
    return select(v, v / l, l != 0.0f);
}
#endif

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

#ifdef FK_FCPT_WALK
// Cycles' light distribution in place of the tree where the scene turns its light tree off (Cycles' light_distribution:
// lamps uniform, emissive triangles by area, the host's CDF), none where it has no entries
func distributed<S: IScene>(scene: S) -> bool { return scene.lightTreeOff() && scene.distributionCount() > 0u; }
// The entry u in [0, 1) falls on in the distribution's CDF, cdf(i) the share up to and with i
func distributionSearch<S: IScene>(scene: S, u: float) -> uint {
    var low: uint = 0u;
    var high: uint = scene.distributionCount() - 1u;
    while (low < high) {
        let middle: uint = (low + high) / 2u;
        if (scene.distributionCdf(middle) > u) {
            high = middle;
        } else {
            low = middle + 1u;
        }
    }
    return low;
}
// Slot j's leaf, down its trail
func trailLeaf<S: IScene>(scene: S, j: uint) -> uint {
    var trail: uint2 = scene.lightTrail(j).xy;
    var n: uint = 0u;
    while (scene.lightNode(n).x == 0u) {
        n = select(n + 1u, scene.lightSecond(n), (trail.x & 1u) == 1u);
        trail = uint2((trail.x >> 1u) | (trail.y << 31u), trail.y >> 1u);
    }
    return n;
}
#endif

// Light sampling: a light picked by the light tree, P(light) the product of child shares down to it
// Triangle, a lamp's rectangle, ellipse or soft disk (leaf.w 1, 2, 3) about t[0]: uniform point,
// PDF = solidAngle(P(light))
// Sphere: uniform in its cone, PDF = P(light) * sphereDensity
// radiance = L * T / PDF; sided: light all around, origin lifted to the light's side of the face
[noinline] public func sampleLightTree<S: IScene>(scene: S, origin: float3, smooth_n: float3, geometry_n: float3, geometry_offset: float, sided: bool, init_random_state: uint
    AT_FCPT(, context: ShadowContext)
    ) -> TreeSample {
    let random_pick: Random = draw(init_random_state, NOISE_LIGHT_PICK);
    // The point's draws, a sphere's or a triangle's, past the descent
    var sample: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f, init_random_state);
    let normal: float3 = select(smooth_n, float3(0.0f), sided);
    var lift_n: float3 = smooth_n;
    var start: float3 = origin + geometry_offset * lift_n;
    // From the root down to either child by its share of importance
    var pick: float = random_pick.value;
    var probability: float = 1.0f;
    var n: uint = 0u;
#ifdef FK_FCPT_WALK
    // Light tree off: the light Cycles' distribution picks, P its share; else the tree's descent
    let distribution: bool = distributed(scene);
    if (distribution) {
        let j: uint = scene.distributionSlot(distributionSearch(scene, pick));
        n = trailLeaf(scene, j);
        probability = scene.distributionShare(j);
    } else {
#endif
    while (scene.lightNode(n).x == 0u) {
        let second: uint = scene.lightSecond(n);
        let child: uint = pickChild(scene.lightBounds(n + 1u), scene.lightBounds(second), origin, normal, pick, probability);
        if (child > 1u) {
            return sample;
        }
        n = select(n + 1u, second, child == 1u);
    }
    if (n == 0u && !(importance(scene.lightBounds(0u), origin, normal) > 0.0f)) {
        return sample;
    }
#ifdef FK_FCPT_WALK
    }
#endif
    let leaf: uint4 = scene.lightNode(n);
    // A lamp's leaf and shape, none where the scene uses no lamp
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    // Vector from start to the end of the shadow ray
    var shadow: float3;
    AT_FCPT(var emitter: Hit = noHit();)
    AT_FCPT(var emitter_point: float3 = float3(0.0f);)
    if (lamp && shape == 0u) {
        let light: Light = scene.light(leaf.y);
        if (sided) {
            lift_n = smooth_n * sign(dot(geometry_n, light.position - origin));
            start = origin + geometry_offset * lift_n;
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
            sample.radiance = pointLightRadiance(light.color, light.intensity, light.variance) / sample.density;
            shadow = sample.dir * raySphere(light.position, light.variance, Ray(start, sample.dir), POW32);
            AT_FCPT(emitter = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);)  // Its emission shaded as an emitter's
            AT_FCPT(emitter_point = start + shadow;)
        }
    } else {
        var triangle_index: uint = UINT_MAX;
        if (!lamp) {
            triangle_index = scene.triangleOffset(leaf.y) + leaf.z;
        }
        // A soft lamp's disk facing the shadow ray's start, as rays leaving it meet the disk facing their origin: the
        // start lifted toward the lamp's centre, as a sphere's
        if (shape == 3u && sided) {
            lift_n = smooth_n * sign(dot(geometry_n, scene.light(leaf.y).position - origin));
            start = origin + geometry_offset * lift_n;
        }
        let t: float3x3 = lightShape(scene, leaf, triangle_index, shape, start);
        // Uniform point on the triangle: (1 - sqrt(u), sqrt(u) * (1 - v), sqrt(u) * v); about t[0] on a rectangle at
        // (2 * u - 1, 2 * v - 1), on an ellipse at sqrt(u) (cos, sin)(2 * PI * v)
        let random_uv: float2 = drawPair(init_random_state, NOISE_LIGHT_U);
        let side: float = sqrt(random_uv.x);
        var uv: float2 = float2(side * (1.0f - random_uv.y), side * random_uv.y);
        if (shape == 1u) {
            uv = 2.0f * random_uv - float2(1.0f);
        } else if (shape >= 2u) {
            uv = side * float2(cos(2.0f * PI * random_uv.y), sin(2.0f * PI * random_uv.y));
        }
#ifdef FK_FCPT_WALK
        var point: float3 = mul(float3(select(1.0f - uv.x - uv.y, 1.0f - side, shape == 0u), uv), t);
        // A rect lamp by solid angle from the shadow ray's start, as Cycles, and an emissive triangle where Cycles takes
        // it so: a sided point lifted first toward the lamp's centre or the triangle's centroid, its final start, which
        // chooses, samples and weighs alike; its uv where the point lies; angle.w the density per steradian. Of a sided
        // point lifted off a surface its plane cuts, by area, each point from its own side; unlifted, each point's side
        // the shadow ray's
        let whole: bool = !sided || geometry_offset == 0.0f || oneSide(origin, smooth_n, t, lamp);
        let rect_lamp: bool = lamp && shape == 1u && whole;
        if (sided && whole && (rect_lamp || !lamp && shape == 0u)) {
            lift_n = smooth_n * sign(dot(geometry_n, select(t[0], (t[0] + t[1] + t[2]) / 3.0f, !lamp) - origin));
            start = origin + geometry_offset * lift_n;
        }
        let spherical: bool = !lamp && shape == 0u && whole && triangleSpherical(start, t);
        var angle: float4 = float4(0.0f);
        if (rect_lamp) {
            let a: float3 = t[1] - t[0];
            let b: float3 = t[2] - t[0];
            angle = rectSolidAngle(start, t[0], a, b, random_uv, true);
            point = angle.xyz;
            uv = float2(dot(point - t[0], a) / dot(a, a), dot(point - t[0], b) / dot(b, b));
        } else if (spherical) {  // The direction's point on its plane: inside the triangle but for rounding, kept (Cycles
            // drops what its intersection test misses by rounding, a bias where it grazes)
            let drawn: float4 = sphericalTriangle(start, t, random_uv);
            let e1: float3 = t[1] - t[0];
            let e2: float3 = t[2] - t[0];
            let n: float3 = cross(e1, e2);
            point = start + drawn.xyz * (dot(n, t[0] - start) / dot(n, drawn.xyz));
            angle.w = 1.0f / drawn.w;
            let w: float3 = point - t[0];
            let det: float = dot(e1, e1) * dot(e2, e2) - dot(e1, e2) * dot(e1, e2);
            uv = float2(dot(e2, e2) * dot(w, e1) - dot(e1, e2) * dot(w, e2),
                dot(e1, e1) * dot(w, e2) - dot(e1, e2) * dot(w, e1)) / det;
            if (!(drawn.w > 0.0f) || !(dot(n, t[0] - start) / dot(n, drawn.xyz) > 0.0f)) {
                return sample;
            }
        }
#else
        let point: float3 = mul(float3(select(1.0f - uv.x - uv.y, 1.0f - side, shape == 0u), uv), t);
#endif
        let normal: float3 = cross(t[1] - t[0], t[2] - t[0]);
        if (lamp && !(dot(normal, point - origin) > 0.0f)) {
            return sample;  // A lamp lit from its front alone
        }
        if (sided) {
            lift_n = select(smooth_n * sign(dot(geometry_n, point - origin)), lift_n,
                shape == 3u AT_FCPT(|| (rect_lamp || spherical) && geometry_offset > 0.0f));
            start = origin + geometry_offset * lift_n;
        } else if (!(dot(smooth_n, point - origin) > 0.0f)) {
            return sample;
        }
        // Emission at the point as the path tracer shades it
#ifdef FK_FCPT_WALK
        emitter = Hit(uv, leaf.y, triangle_index, uint(lamp), 0.0f);
        emitter_point = point;
        sample.dir = normalize(point - start);
        sample.density = select(solidAngle(probability, normal * areaOver(shape), point - start), probability * angle.w,
            rect_lamp || spherical);
        shadow = point - start;
#else
        let surface: Surface = scene.surfaceAt(Hit(uv, leaf.y, triangle_index, 0u, 0.0f), point, init_random_state);
        sample.random_state = surface.random_state;
        sample.dir = normalize(point - start);
        sample.density = solidAngle(probability, normal, point - start);
        sample.radiance = select(emitted(scene, surface.material.emissive, sample.dir, surface.smooth_n), float3(0.0f), surface.skip) / sample.density;
        shadow = point - start;
#endif
    }
    let transmitted: float3 = lightTransmittance(scene, origin, lift_n, geometry_offset, shadow
        AT_FCPT(, context, init_random_state, emitter)
        );
#ifdef FK_FCPT_WALK
    // Emitter shaded after its shadow test passes, unless shaded first; emitters emit on both sides
    if (emitter.instance_index != UINT_MAX && (!scene.shadowFirst() || !all(transmitted == float3(0.0f)))) {
        let surface: Surface = scene.lightSurfaceAt(emitter, emitter_point, init_random_state, sample.dir,
            context.depth, length(emitter_point - origin));
        sample.random_state = surface.random_state;
        sample.radiance = select(emitted(scene, surface.material.emissive, sample.dir, surface.smooth_n), float3(0.0f), surface.skip) / sample.density;
    }
#endif
    // A light whose MIS is off (Cycles' use_mis), which no ray but a camera's counts: its sample takes all of its
    // light, unweighed as a delta light's (density 0). Casting no shadow changes only its shadow ray, not this
    AT_FCPT(if (emitter.instance_index != UINT_MAX && scene.lightMisOff(emitter)) sample.density = 0.0f;)
    sample.radiance = select(sample.radiance * transmitted, float3(0.0f), all(transmitted == float3(0.0f)));
    return sample;
}

// Emission of a face of normal n seen along dir
func emitted<S: IScene>(scene: S, emissive: float3, dir: float3, n: float3) -> float3 {
    return select(emissive * max(sign(dot(- dir, n)), 0.0f), emissive, scene.twoSided());
}

// PDF = solidAngle(P(light)) or P(light) * sphereDensity, P(light) the product of child shares down the trail
#ifdef FK_REGEN
// of slot j; with no smooth_n, all around. An instance per walk instance (REGEN), each of one caller, which the
// compiler inlines as it did the one walk's
public func lightPdf<S: IScene, let REGEN: bool>(scene: S, origin: float3, smooth_n: float3, start: float3, j: uint,
    light_point: float3) -> float {
#else
// of slot j; with no smooth_n, all around
public func lightPdf<S: IScene>(scene: S, origin: float3, smooth_n: float3, start: float3, j: uint, light_point: float3) -> float {
#endif
#ifdef FK_FCPT_WALK
    // Lights of no slot are never sampled
    if (j == UINT_MAX) {
        return 0.0f;
    }
#endif
    let trail_texel: uint4 = scene.lightTrail(j);
    var trail: uint2 = trail_texel.xy;
    var probability: float = 1.0f;
    var n: uint = 0u;
#ifdef FK_FCPT_WALK
    // Light tree off: Cycles' distribution's share of the slot, its leaf down the trail alone, as sampleLightTree picks;
    // else the tree's descent, as before
    let distribution: bool = distributed(scene);
    if (distribution) {
        n = trailLeaf(scene, j);
        probability = scene.distributionShare(j);
        if (!scene.slotLeaf(n, j, trail_texel) || !(probability > 0.0f) || (dot(smooth_n, smooth_n) > 0.0f && !(dot(smooth_n, light_point - origin) > 0.0f))) {
            return 0.0f;
        }
    } else {
#endif
    while (scene.lightNode(n).x == 0u) {
        let second: uint = scene.lightSecond(n);
        probability *= childShare(scene.lightBounds(n + 1u), scene.lightBounds(second), origin, smooth_n, trail.x & 1u);
        n = select(n + 1u, second, (trail.x & 1u) == 1u);
        trail = uint2((trail.x >> 1u) | (trail.y << 31u), trail.y >> 1u);
    }
    if (!scene.slotLeaf(n, j, trail_texel) || !(importance(scene.lightBounds(n), origin, smooth_n) > 0.0f) || (dot(smooth_n, smooth_n) > 0.0f && !(dot(smooth_n, light_point - origin) > 0.0f))) {
        return 0.0f;
    }
#ifdef FK_FCPT_WALK
    }
#endif
    let leaf: uint4 = scene.lightNode(n);
    // A lamp's leaf and shape, none where the scene uses no lamp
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
#ifdef FK_FCPT_WALK
    // A rect lamp's direction by solid angle, as sampleLightTree draws it: whole from a sided point's lifted start
    let whole: bool = dot(smooth_n, smooth_n) > 0.0f || all(start == origin) || oneSide(origin, start - origin, t, lamp);
    if (lamp && shape == 1u && whole) {
        return probability * rectSolidAngle(start, t[0], t[1] - t[0], t[2] - t[0], float2(0.0f), false).w;
    }
    if (!lamp && shape == 0u && whole && triangleSpherical(start, t)) {  // An emissive triangle's likewise
        let solid_angle: float = sphericalTriangle(start, t, float2(0.0f)).w;
        return select(probability / solid_angle, 0.0f, !(solid_angle > 0.0f));
    }
#endif
    return solidAngle(probability, cross(t[1] - t[0], t[2] - t[0]) * areaOver(shape), light_point - start);
}

#ifdef FK_FCPT_WALK
// throughput * PDF_hair = f * cos, radiance = L / PDF_light
// w_light = PDF_light^2 / (PDF_light^2 + PDF_hair^2) = 1 / (1 + PDF_hair^2 / PDF_light^2)
// Delta lights or no competing sample: w_light = 1
func hairLight<S: IScene>(scene: S, surface: Surface, in_dir: float3, light: TreeSample, competing: bool) -> float3 {
    let l: SampleBSDF = scene.connectHair(surface.hair, surface.material.albedo, surface.material.specular_tint, in_dir, light.dir);
    return l.throughput * l.pdf / select(1.0f, 1.0f + l.pdf * l.pdf / (light.density * light.density), competing && light.density > 0.0f) * light.radiance;
}
#endif

// radiance = L / PDF_light
// Per lobe: w_power = PDF_light^2 / (PDF_light^2 + PDF_lobe^2)
// => throughput * PDF_lobe / PDF_light * w_power = throughput * PDF_lobe / (PDF_light * (1 + (PDF_lobe / PDF_light)^2))
// Delta lights or no competing BSDF sample: w_power = 1
// A light sample through a surface's closures, weighed against sampleClosures' one density as lightBSDF weighs each
// lobe's: f = sum_k w_k sum_i throughput_ki PDF_ki, times light.density^2 / (light.density^2 + density^2) competing
func closuresLight(in_dir: float3, light: TreeSample, surface: Surface, wavelength: float, blur: float, mask: uint,
    eta: float2, competing: bool) -> float3 {
    let refracted: bool = dot(surface.geometry_n, - in_dir) * dot(surface.geometry_n, light.dir) <= 0.0f;
    var density: float;
    let f: float3 = closuresBSDF(in_dir, light.dir, surface.smooth_n, surface.closure_offset, surface.closure_count,
        wavelength, blur, mask, eta.x, eta.y, refracted, surface.random_state, density);
    let weigh: bool = competing && light.density != 0.0f;
    return f * light.radiance * select(1.0f, light.density * light.density / (light.density * light.density
        + density * density), weigh);
}

func lightBSDF(in_dir: float3, light: TreeSample, smooth_n: float3, geometry_n: float3, material: Material,
    eta_i: float, eta_o: float, competing: bool, facets: Facets, mask: uint) -> float3 {
    let refracted: bool = dot(geometry_n, - in_dir) * dot(geometry_n, light.dir) <= 0.0f;
    var throughputs: float3[6];
    var pdfs: float[6];
    BSDF(in_dir, light.dir, smooth_n, material, eta_i, eta_o, refracted, facets, throughputs, pdfs);
    let weigh: bool = competing && light.density != 0.0f;
    var f: float3 = float3(0.0f);
    let dropped: uint = droppedLobes(mask, material);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f && (dropped >> i & 1u) == 0u) {
            if (weigh) {
                let ratio: float = pdfs[i] / light.density;
                f += throughputs[i] * pdfs[i] / (light.density * (1.0f + ratio * ratio));
            } else {
                f += throughputs[i] * pdfs[i];
            }
        }
    }
    return select(f * light.radiance, f * light.radiance * light.density, weigh);
}

#ifdef FK_REGEN
// Power heuristic of BSDF sampling at the vertex the ray left against light sampling of the point met; an instance
// per walk instance (REGEN)
func emissionWeight<S: IScene, let REGEN: bool>(scene: S, vertex: NEEVertex, hit: Hit, light_point: float3) -> float {
#else
// Power heuristic of BSDF sampling at the vertex the ray left against light sampling of the point met
func emissionWeight<S: IScene>(scene: S, vertex: NEEVertex, hit: Hit, light_point: float3) -> float {
#endif
    if (vertex.none) {
        return 1.0f;
    }
#ifdef FK_REGEN
    return powerHeuristic(vertex.pdf, lightPdf<S, REGEN>(scene, vertex.origin, vertex.smooth_n, vertex.start,
        scene.lightSlot(hit), light_point));
#else
    return powerHeuristic(vertex.pdf, lightPdf(scene, vertex.origin, vertex.smooth_n, vertex.start, scene.lightSlot(hit), light_point));
#endif
}
#endif

#ifdef FK_RESTIR
// Whether the environment is light sampled: a map with its luminance distribution
func environmentMapped<S: IScene>(scene: S) -> bool {
#ifdef FK_FCPT_WALK
    if (!all(scene.environmentCdfSize() > 1u)) {
        return false;
    }
#endif
    return all(scene.environmentMapSize() > 1u);
}

// p = p(row) * p(column | row), PDF_st = p * size.x * size.y
// dw = 2 * PI^2 * sin(theta) ds dt, sin(theta) = length(f.xz)
// => PDF = p * size.x * size.y / (2 * PI^2 * sin(theta))
func environmentPdf<S: IScene>(scene: S, dir: float3) -> float {
    let size: uint2 = scene.environmentCdfSize() - uint2(1u, 0u);
    // Same coordinates as env_map_sample, f of y up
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

// Radiance the path tracer's ray from a vertex along dir receives from the environment map if it hits nothing on the way.
[noinline] func skyRadiance<S: IScene>(scene: S, origin: float3, surface: Surface, is_inside: bool, dir: float3
    AT_FCPT(, context: ShadowContext, random_state: uint)
    ) -> float3 {
    let inside: bool = is_inside != wrongSide(is_inside, false, dir, surface.geometry_n);
    let ray: Ray = Ray(origin + surface.geometry_offset * select(surface.smooth_n, - surface.smooth_n, inside), dir);
#ifdef FK_FCPT_WALK
    // Medium on the side of dir
    let front: bool = dot(context.side, dir) > 0.0f;
    // The transmittance alone where the world reads Light Path, its world then taken per lobe by skyColor
    var world: float3;
    if (scene.worldReadsPath()) world = float3(1.0f); else world = scene.env_map_sample(dir, 0u, LOBE_NONE);
    return world * scene.shadowTransmittanceIn(ray, POW32,
        select(context.extinction_behind, context.extinction_front, front),
        select(context.fillings.x, context.fillings.y, front), random_state, context.depth, context.lobe,
        context.surface && !context.fiber, context.length, context.width, noHit(), noHit());
#else
    return scene.env_map_sample(dir, 0u, LOBE_NONE) * scene.shadowTransmittance(ray, POW32);
#endif
}

// Next event estimation toward the environment map, drawing a direction by its luminance
func sampleSky<S: IScene>(scene: S, ray: Ray, surface: Surface, wavelength: float, blur: float, mask: uint,
    eta: float2, is_inside: bool,
    init_random_state: uint, facets: Facets
    AT_FCPT(, context: ShadowContext)
    ) -> SkySample {
    let size: uint2 = scene.environmentCdfSize() - uint2(1u, 0u);
    let random_cell: float2 = drawPair(init_random_state, NOISE_SKY_ROW);
    let random_uv: float2 = drawPair(init_random_state, NOISE_SKY_U);
    let row: uint = searchCDF(scene, uint2(size.x, 0u), uint2(0u, 1u), size.y, random_cell.x);
    let column: uint = searchCDF(scene, uint2(0u, row), uint2(1u, 0u), size.x, random_cell.y);
    let angles: float2 = (float2(float(column), float(row)) + random_uv) / float2(size) * float2(2.0f * PI, PI);
    let dir: float3 = skyFrame(scene, float3(sin(angles.y) * cos(angles.x), cos(angles.y), sin(angles.y) * sin(angles.x)));
    let pdf: float = environmentPdf(scene, dir);
    // Only trace toward directions that contribute
    if (!(pdf > 0.0f)) {
        return SkySample(dir, float3(0.0f), float3(0.0f), init_random_state);
    }
    var seen: float3;
    if (closuresActive(true) && surface.closure_count >= 2u) {
        seen = closuresSky(scene, ray.unit_direction, dir, surface.smooth_n, surface.geometry_n,
            surface.closure_offset, surface.closure_count, wavelength, blur, mask, eta.x, eta.y, is_inside,
            surface.random_state, pdf AT_FCPT(, context.depth + 1u));
    } else {
        // The material at the path's wavelength, before the shadow ray
        let material: Material = pathMaterial(surface.material, wavelength);
        var terms: float3[6];
        var pdfs: float[6];
        seen = skyLobes(ray.unit_direction, dir, surface, material, eta, is_inside, facets, pdf, mask, terms, pdfs);
#ifdef FK_FCPT_WALK
        // Where the world reads Light Path, the world as each lobe's ray sees it, the ray toward the sky being the
        // path's next; taken before the shadow ray, so nothing of the surface stays live across its trace
        if (scene.worldReadsPath() && !all(seen == float3(0.0f))) {
            seen = skyColor(scene, dir, terms, pdfs, context.depth + 1u);
        }
#endif
    }
    if (all(seen == float3(0.0f))) {
        return SkySample(dir, float3(0.0f), float3(0.0f), init_random_state);
    }
    let radiance: float3 = skyRadiance(scene, ray.origin, surface, is_inside, dir
        AT_FCPT(, context, init_random_state)
        );
    // radiance is the transmittance where the world reads Light Path
    return SkySample(dir, radiance, seen * radiance, init_random_state);
}

// Per lobe against the BSDF sampled escape of PDF pdf: w_balance = pdf / (pdf + PDF_lobe)
// => throughput * PDF_lobe / pdf * w_balance = throughput * PDF_lobe / (PDF_lobe + pdf)
// Each lobe reached toward dir by its term in terms, their sum returned
func skyLobes(in_dir: float3, dir: float3, surface: Surface, material: Material, eta: float2, is_inside: bool,
    facets: Facets, pdf: float, mask: uint, out terms: float3[6], out pdfs: float[6]) -> float3 {
    let refracted: bool = wrongSide(is_inside, false, dir, surface.geometry_n);
    BSDF(in_dir, dir, surface.smooth_n, material, eta.x, eta.y, refracted, facets, terms, pdfs);
    var f: float3 = float3(0.0f);
    let dropped: uint = droppedLobes(mask, material);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) {
            terms[i] = select(terms[i] * pdfs[i] / (pdfs[i] + pdf), float3(0.0f), (dropped >> i & 1u) == 1u);
            f += terms[i];
        }
    }
    return f;
}

// Sky NEE through a surface's closures: weighted BSDF / (mixture density + pdf), matching escapeWeight & skyColor
[noinline] func closuresSky<S: IScene>(scene: S, in_dir: float3, dir: float3, smooth_n: float3, geometry_n: float3,
    offset: uint, count: uint, wavelength: float, blur: float, mask: uint, eta_i: float, eta_o: float, is_inside: bool,
    random_state: uint, pdf: float AT_FCPT(, depth: uint)) -> float3 {
    var terms: float3[6];
    var pdfs: float[6];
    var density: float;
    closuresLobes(in_dir, dir, smooth_n, offset, count, wavelength, blur, mask, eta_i, eta_o,
        wrongSide(is_inside, false, dir, geometry_n), random_state, terms, pdfs, density);
    var f: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) {
            terms[i] /= density + pdf;
            f += terms[i];
        }
    }
#ifdef FK_FCPT_WALK
    if (scene.worldReadsPath() && !all(f == float3(0.0f))) {
        return skyColor(scene, dir, terms, pdfs, depth);
    }
#endif
    return f;
}

// skyLobes' sum
[CudaDeviceExport] public func skyBSDF(in_dir: float3, dir: float3, surface: Surface, material: Material, eta: float2,
    is_inside: bool, facets: Facets, pdf: float) -> float3 {
    var terms: float3[6];
    var pdfs: float[6];
    return skyLobes(in_dir, dir, surface, material, eta, is_inside, facets, pdf, 0u, terms, pdfs);
}

#ifdef FK_FCPT_WALK
// skyBSDF with the world toward dir as the ray leaving by each lobe at depth sees it; a call of its own on every
// target, as skyBSDF is, so the sky sample's own code stays main's
[noinline] func skyColor<S: IScene>(scene: S, dir: float3, terms: float3[6], pdfs: float[6], depth: uint) -> float3 {
    // skyBSDF's balance heuristic, lobe by lobe, at the path's wavelength
    // The world toward dir as the ray leaving by each lobe reached at depth sees it, the same for every lobe where the
    // world doesn't read Light Path
    var color: float3 = float3(0.0f);
    var world: float3 = float3(0.0f);
    var shaded: bool = false;
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) {
            if (scene.worldReadsPath() || !shaded) {
                world = scene.env_map_sample(dir, depth,
                    select(select(select(i, LOBE_COAT, i == 5u), LOBE_TOON, i == 4u), LOBE_SHEEN_VELVET, i == 3u));
                shaded = true;
            }
            color += terms[i] * world;
        }
    }
    return color;
}
#endif

// w = PDF_lobe / (PDF_lobe + PDF_env), 1 for delta lobes and without environment sampling
func escapeWeight<S: IScene>(scene: S, pdf: float, dir: float3) -> float {
    if (pdf <= 0.0f || !environmentMapped(scene)) {
        return 1.0f;
    }
    return pdf / (pdf + environmentPdf(scene, dir));
}

// Environment toward dir, from the depth and lobe of the vertex the ray left
[noinline] func environment<S: IScene>(scene: S, dir: float3
    AT_FCPT(, depth: uint, lobe: uint)
    ) -> float3 {
    if (all(scene.environmentMapSize() > 1u)) {
#ifdef FK_FCPT_WALK
        return scene.env_map_sample(dir, depth, lobe);
#else
        return scene.env_map_sample(dir, 0u, LOBE_NONE);
#endif
    }
    // If no environment map is present, use ambient color
    return scene.ambient();
}
#endif

#ifdef FK_RESTIR
uint extractBits(uint e, uint offset, uint count) {
    __target_switch {
    case wgsl: __intrinsic_asm "extractBits($0, $1, $2)";
    default: return (e >> offset) & ((1u << count) - 1u);
    }
}

// One more bounce of the kind at its offset, its count held at 31, which no limit stops
[CudaDeviceExport] public func counted(counts: uint, kind: uint) -> uint {
    return counts + select(0u, 1u << kind, extractBits(counts, kind, 5u) < 31u);
}

// Every kind's count within its limit: no field borrows from its guard bit, the kind last taken's marker aside
[CudaDeviceExport] public func withinLimits(counts: uint, limits: uint) -> bool {
    return (((limits | BOUNCE_GUARDS) - (counts & ~BOUNCE_GUARDS)) & BOUNCE_GUARDS) == BOUNCE_GUARDS;
}

// One more bounce taken, of the kind marked in its guard bit as the last
[CudaDeviceExport] public func taken(counts: uint, kind: uint) -> uint {
    return counted(counts & ~BOUNCE_GUARDS, kind) | 32u << kind;
}

// A stored suffix's bounces by kind from its reconnection vertex's on, up to the vertex it ends at, past an escape the
// last bounce taken apart, and the transparent passes before it, from counts before the reconnection vertex's bounce
// Bit 31 set where Filter Glossy blurs a vertex of the path up to its end
[CudaDeviceExport] public func suffixBounces(counts: uint, before: uint, escaped: bool, blurs: bool) -> uint {
    let last: uint = select(0u, (counts & BOUNCE_GUARDS) >> 5u, escaped);
    let suffix: uint = (counts & ~BOUNCE_GUARDS) - last - before;
    let kinds: uint = insertBits(suffix, extractBits(before, BOUNCE_TRANSPARENT, 5u), BOUNCE_TRANSPARENT, 5u);
    return insertBits(kinds, select(0u, 1u, blurs), 31u, 1u);
}

// Filter Glossy's microfacet roughness past directions of least density min_pdf: alpha = sqrt(1 - filter * min_pdf) / 2
// below density 1 / filter, as roughness sqrt(alpha)
[CudaDeviceExport] public func blurOf(filter: float, min_pdf: float) -> float {
    return select(0.0f, sqrt(sqrt(1.0f - filter * min_pdf) * 0.5f), blurs(filter, min_pdf));
}

// Whether Filter Glossy blurs past min_pdf, set (filter not POW32) and above density 1 / filter
[CudaDeviceExport] public func blurs(filter: float, min_pdf: float) -> bool {
    return filter < POW32 && filter * min_pdf < 1.0f;
}

// A stored suffix within the limits past a prefix of counts, which passes the same transparent surfaces
[CudaDeviceExport] public func suffixWithin(counts: uint, suffix: uint, limits: uint) -> bool {
    let kinds: uint = insertBits(suffix, 0u, BOUNCE_TRANSPARENT, 5u);
    let left: uint = (limits | BOUNCE_GUARDS) - (counts & ~BOUNCE_GUARDS) - kinds;
    return extractBits(counts, BOUNCE_TRANSPARENT, 5u) == extractBits(suffix, BOUNCE_TRANSPARENT, 5u)
        && (left & BOUNCE_GUARDS) == BOUNCE_GUARDS;
}

// Cycles' kind of a sampled lobe's bounce: diffuse and sheen reflection, transmission through the surface, else glossy
[CudaDeviceExport] public func bounceKind(lobe: uint, through: bool) -> uint {
    let spread_out: bool = lobe == LOBE_DIFFUSE || lobe == LOBE_SHEEN_VELVET || lobe == LOBE_TOON;
    let kind: uint = select(BOUNCE_GLOSSY, BOUNCE_DIFFUSE, spread_out);
    return select(kind, BOUNCE_TRANSMISSION, lobe == LOBE_REFRACT || through);
}

// Medium between ray.origin and hit: scattering vertices by free flight or tracking, with light sampling
// True where the walk ends there, ended its result
[ForceInline] func crossMedium<S: IScene>(scene: S, r: Reservoir, replay: bool, stop: uint, rc: uint, scale: float,
    chain: Reservoir, chain_throughput: float3, is_inside: bool, filling: uint, inout b: uint, inout ray: Ray,
    inout hit: Hit, inout throughput: float3, inout density: float, inout weight: float3, inout glowed: float3,
    inout scatter_in: float3, inout extinction_in: float3, inout g_in: float, inout width: float, inout spread: float,
    inout prev: Vertex, inout nee_vertex: NEEVertex, inout sky_pdf: float, inout sel: Selection, wavelength: float,
    spectral_weight: float3, last_b: uint, limits: uint, inout counts: uint, filter: float, inout min_pdf: float,
    inout diffused: bool,
    out ended: Shift) -> bool {
    ended = Shift(float3(0.0f), 0.0f);
    // Free flight by a channel's scattering coefficient, drawn uniformly, or tracking under a varying medium's majorant
    let varying: bool = scene.varyingUsed() && filling != UINT_MAX;
    // Collisions: under a varying medium's majorant, else of any channel's scattering
    var collides: bool;
    if (varying) collides = scene.majorant(filling) > 0.0f; else collides = any(scatter_in > 0.0f);
    if (replay && b == stop && rc == RC_SURFACE && collides) {
        return true;
    }
    prev.rough = prev.rough && !collides;
    var tracking: uint = stream(r.seed, select(b + STREAM_MEDIUM, STREAM_CAMERA, b == UINT_MAX));
    // Tracking weight and emission up to the next collision
    weight = float3(1.0f);
    glowed = float3(0.0f);
    while (hit.instance_index != UINT_MAX) {
        // Nothing to scatter at: no flight
        var along: float = hit.distance;
        if (varying) {
            along = scene.trackMedium(filling, ray.origin, ray.unit_direction, hit.distance, tracking, weight, glowed,
                scatter_in, extinction_in, g_in, select(b, 0u, b == UINT_MAX),
                select(prev.lobe, LOBE_NONE, b == UINT_MAX), b == UINT_MAX);
        } else if (collides) {
            // c = floor(3 u), PDF_c(t) = scatter_c * exp(-scatter_c * t)
            // CDF_c(t) = 1 - exp(-scatter_c * t) = 3 u - c
            // => t = -ln(1 - (3 u - c)) / scatter_c
            let u: float = 3.0f * draw(noiseAddress(r.seed, b), NOISE_FLIGHT).value;
            let c: uint = min(uint(u), 2u);
            along = - log(1.0f - (u - float(c))) / scatter_in[c];
        }
        if (!(along < hit.distance)) {
            break;
        }
        scene.scattered(scatter_in, extinction_in);
        if (varying && !replay && b + 1u <= last_b) {
            addGlow(sel, pathColor(throughput * glowed, spectral_weight, wavelength) / density);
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
        tracking = stream(r.seed, b + STREAM_MEDIUM);
        weight = float3(1.0f);
        if (coneUsed()) {
            width += spread * along;
            spread += PI;
        }
        // Light sampled at the scattering vertex, all around
        // Light sampled at a scattering vertex generating, or replaying at the stop in a homogeneous medium
        let sampled: bool = !replay || (b == stop && !varying);
        var light: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f, 0u);
        var f: float3 = float3(0.0f);
        if (sampled) {
            light = sampleLightTree(scene, ray.origin, ray.unit_direction, ray.unit_direction, 0.0f, true, noiseAddress(r.seed, b)
#ifdef FK_FCPT_WALK
                , ShadowContext(extinction_in, extinction_in, uint2(filling), ray.unit_direction, b,
                    arrivalLobe(b, prev.lobe), false, along, width,
                noHit(), false)
#endif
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
            if (rc == RC_LIGHT && resamplingTarget(f) > 0.0f) {
                ended = Shift(f, 1.0f);
                return true;
            }
            return true;
        }
        // Generating ends at a scattering vertex at the last bounce
        if (replay && b >= last_b) {
            return true;
        }
        if (!replay) {
            var candidate: Reservoir = chain;
            // The wavelength's stratum, kept
            let strata: uint = insertBits(0u, extractBits(chain.path, PATH_STRATIFIED, 8u), PATH_STRATIFIED, 8u);
            if (extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE) {
                candidate.radiance = safeDivide(f, chain_throughput);
                candidate.bounces = suffixBounces(counts, chain.bounces, false, blurs(filter, min_pdf));
            } else {
                candidate.path = insertBits(insertBits(strata, b + 1u, PATH_K, 5u), RC_LIGHT, PATH_RC, 2u);
            }
            offer(sel, withEnd(candidate, END_NEE, b, f, counts), f * scale / density);
            let survival_probability: float = survivalProbability(abs(throughput), density);
            if (b >= last_b || (survival_probability < 1.0f && survival_probability < draw(noiseAddress(r.seed, b), NOISE_RR).value)) {
                return true;
            }
            density *= survival_probability;
        }
        var phase_pdf: float = 0.0f;
        ray.unit_direction = samplePhase(g_in, ray.unit_direction, noiseAddress(r.seed, b), phase_pdf);
        counts = taken(counts, BOUNCE_VOLUME);
        min_pdf = min(min_pdf, phase_pdf);
        diffused = false;
        // Emission met next is weighed against the light sampled here
        nee_vertex = NEEVertex(false, phase_pdf, ray.origin, float3(0.0f), ray.origin);
        // Scattering vertex: never reconnected, PDF 0 against the sky
        prev = Vertex(false, LOBE_DIFFUSE, 0.0f, 1.0f, is_inside);
        sky_pdf = prev.pdf;
        hit = scene.traverseInstanceBVH(ray, true, POW32, false, noHit(), false);
    }
    return false;
}

// The ray carried to hit through its medium, and its cone widened
[ForceInline] func toHit<S: IScene>(scene: S, hit: Hit, replay: bool, filling: uint, scatter_in: float3,
    extinction_in: float3, weight: float3, glowed: float3, spread: float, density: float, spectral_weight: float3,
    wavelength: float, inout ray: Ray, inout throughput: float3, inout width: float, inout sel: Selection) {
    // Project ray origin to hit point
    ray.origin += hit.distance * ray.unit_direction;
    if (mediaUsed()) {
        // Medium transmittance to the hit, and a varying medium's emission
        if (scene.varyingUsed() && filling != UINT_MAX) {
            if (!replay) {
                addGlow(sel, pathColor(throughput * glowed, spectral_weight, wavelength) / density);
            }
            throughput *= weight;
        } else if (any(extinction_in > float3(0.0f))) {  // Outside a medium, 1
            throughput *= flightWeight(scatter_in, extinction_in, hit.distance, false);
        }
    }
    if (coneUsed()) {
        width += spread * hit.distance;
    }
}

// An escape along ray, which ends the walk: its environment weighed against the sky's light sampling, returned
// replaying, else offered into sel
func escape<S: IScene>(scene: S, r: Reservoir, replay: bool, stop: uint, rc: uint, end: uint, end_type: uint,
    scale: float, strata: uint, chain: Reservoir, chain_throughput: float3, b: uint, ray: Ray, throughput: float3,
    density: float, prev: Vertex, nee_vertex: NEEVertex, sky_pdf: float, spectral_weight: float3, wavelength: float,
    counts: uint, blurs: bool, inout sel: Selection) -> Shift {
    let fail: Shift = Shift(float3(0.0f), 0.0f);
    // BSDF sampled escapes share the environment with its next event estimation
    let weight: float = escapeWeight(scene, select(0.0f, sky_pdf, !nee_vertex.none), ray.unit_direction);
    let f: float3 = pathColor(throughput * environment(scene, ray.unit_direction
        AT_FCPT(, b, prev.lobe | select(scene.flagsEscapes(), LOBE_ESCAPE, 0u))
        ), spectral_weight, wavelength);
    if (replay) {
        if (b == stop && rc == RC_ENV) {
            return Shift(f * weight / r.jac, density / r.jac);
        }
        if (rc == RC_NONE && end_type == END_ENV && b == end && !prev.rough) {
            return Shift(f * weight, 1.0f);
        }
        return fail;
    }
    var candidate: Reservoir = chain;
    if (extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE) {
        // Escaping right after x_k, the shift evaluates the weight with the new incoming direction
        candidate.radiance = safeDivide(f * select(weight, 1.0f, extractBits(chain.path, PATH_K, 5u) == b), chain_throughput);
        candidate.bounces = suffixBounces(counts, chain.bounces, true, blurs);
    } else if (prev.rough) {
        // Reconnection to the environment direction, guarded by the roughness threshold only (Sec. 4.2)
        candidate.path = insertBits(insertBits(insertBits(insertBits(strata, b + 1u, PATH_K, 5u), RC_ENV, PATH_RC, 2u), prev.lobe, PATH_LOBE_PREV, 3u), select(0u, 1u, prev.inside), PATH_INSIDE, 1u);
        candidate.jac = prev.pdf;
        candidate.dir = ray.unit_direction;
    }
    offer(sel, withEnd(candidate, END_ENV, b, f * weight, counts), f * weight * scale / density);
    return fail;
}

#ifdef FK_REGEN
// The state of a path from dom of r's seed and wavelength stratum, before its camera segment
[ForceInline] func pathStart(dom: Domain, r: Reservoir, out ray: Ray, out hit: Hit, out spread: float, out width: float,
    out layer: uint, out passed: bool, out passes: bool, out scatter_in: float3, out weight: float3, out glowed: float3,
    out extinction_in: float3, out g_in: float, out filling: uint, out turned: bool, out throughput: float3,
    out density: float, out is_inside: bool, out wavelength: float, out spectral_weight: float3,
    out nee_vertex: NEEVertex, out threshold: float, out reconnection: float3, out prev: Vertex, out sky_pdf: float,
    out chain: Reservoir, out strata: uint, out chain_throughput: float3) {
    ray = Ray(dom.x1, normalize(dom.x1 - dom.x0));
    hit = dom.hit;
    // Path cone: width at the hit and spread
    spread = 0.0f;
    width = 0.0f;
    // Layer of the hit's material the ray meets, and whether it came from another layer of the hit
    layer = 0u;
    passed = false;
    passes = false;
    // Medium the ray travels in, a varying one's material key or UINT_MAX, and whether facing the ray turned the face
    scatter_in = float3(0.0f);
    // Varying medium's tracking weight and emission up to the hit
    weight = float3(1.0f);
    glowed = float3(0.0f);
    extinction_in = float3(0.0f);
    g_in = 0.0f;
    filling = UINT_MAX;
    turned = false;
    if (coneUsed()) {
        spread = coneOf(dom).y;
        width = coneOf(dom).x + spread * length(dom.x1 - dom.x0);
    }
    throughput = float3(1.0f);
    // Replaying the densities of the reconnection, generating the product of Russian roulette survival probabilities
    density = 1.0f;
    is_inside = false;
    // Wavelength from the first dispersive hit on, 0 before
    wavelength = 0.0f;
    // Colour weight w_c(λ) / p(λ) of a spectral path, which its colour takes at accumulation
    spectral_weight = float3(1.0f);
    // Light sampling at the vertex the ray left, none at the camera
    nee_vertex = NEEVertex(true, 0.0f, float3(0.0f), float3(0.0f), float3(0.0f));
    threshold = 0.0f;
    reconnection = {};
    prev = {};
    // Density of the direction an escape leaves along, which the escape weighs against sky light sampling
    sky_pdf = 0.0f;
    // Template for generated paths reconnecting at the first vertex meeting both footprint criteria
    chain = emptyReservoir();
    chain.seed = r.seed;
    // Every candidate keeps the wavelength's stratum, which its replays draw again
    strata = insertBits(0u, extractBits(r.path, PATH_STRATIFIED, 8u), PATH_STRATIFIED, 8u);
    chain.path = strata;
    chain_throughput = float3(0.0f);
}

#endif
// Walk a path from dom. Generating, every path is resampled into sel with its reconnection vertex (Sec. 6.1).
// Replaying, the hybrid shift maps r into dom (Sec. 2.3) and returns f * |J| (Eq. 2), 0 outside its image.
#ifdef FK_REGEN
[ForceInline] public func walk<S: IScene>(scene: S, dom: Domain, r: Reservoir, replay: bool, scale: float,
    inout sel: Selection) -> Shift {
    return walkPaths<S, false>(scene, dom, r, replay, scale, sel);
}

// The walk; REGEN, generating where regenerating, each next path walked from its own dom and r where one ends, their
// lets below r's, which hold no end. Its instance of no REGEN is the walk's alone, every other launch's
func walkPaths<S: IScene, let REGEN: bool>(scene: S, first: Domain, first_r: Reservoir, replay: bool, scale: float,
    inout sel: Selection) -> Shift {
    var dom: Domain = first;
    var r: Reservoir = first_r;
#else
public func walk<S: IScene>(scene: S, dom: Domain, r: Reservoir, replay: bool, scale: float, inout sel: Selection) -> Shift {
#endif
    let fail: Shift = Shift(float3(0.0f), 0.0f);
    let end: uint = extractBits(r.path, PATH_END, 5u);
    let k: uint = extractBits(r.path, PATH_K, 5u);
    let rc: uint = extractBits(r.path, PATH_RC, 2u);
    let end_type: uint = extractBits(r.path, PATH_TYPE, 3u);
    // Replaying stops sampling at x_k-1 for reconnections and at the path end otherwise
    let stop: uint = select(k - 1u, end + select(0u, 1u, end_type == END_ENV), rc == RC_NONE);
    let rc_hit: Hit = reservoirHit(r);
#ifdef FK_REGEN
    // The path's state, as pathStart begins it
    var ray: Ray;
    var hit: Hit;
    var spread: float;
    var width: float;
    var layer: uint;
    var passed: bool;
    var passes: bool;
    var scatter_in: float3;
    var weight: float3;
    var glowed: float3;
    var extinction_in: float3;
    var g_in: float;
    var filling: uint;
    var turned: bool;
    var throughput: float3;
    var density: float;
    var is_inside: bool;
    var wavelength: float;
    var spectral_weight: float3;
    var nee_vertex: NEEVertex;
    var threshold: float;
    var reconnection: float3;
    var prev: Vertex;
    var sky_pdf: float;
    var chain: Reservoir;
    var strata: uint;
    var chain_throughput: float3;
    pathStart(dom, r, ray, hit, spread, width, layer, passed, passes, scatter_in, weight, glowed, extinction_in, g_in,
        filling, turned, throughput, density, is_inside, wavelength, spectral_weight, nee_vertex, threshold,
        reconnection, prev, sky_pdf, chain, strata, chain_throughput);
#else
    var ray: Ray = Ray(dom.x1, normalize(dom.x1 - dom.x0));
    var hit: Hit = dom.hit;
    // Path cone: width at the hit and spread
    var spread: float = 0.0f;
    var width: float = 0.0f;
    // Layer of the hit's material the ray meets, and whether it came from another layer of the hit
    var layer: uint = 0u;
    var passed: bool = false;
    var passes: bool = false;
    // Medium the ray travels in, a varying one's material key or UINT_MAX, and whether facing the ray turned the face
    var scatter_in: float3 = float3(0.0f);
    // Varying medium's tracking weight and emission up to the hit
    var weight: float3 = float3(1.0f);
    var glowed: float3 = float3(0.0f);
    var extinction_in: float3 = float3(0.0f);
    var g_in: float = 0.0f;
    var filling: uint = UINT_MAX;
    var turned: bool = false;
    if (coneUsed()) {
        spread = coneOf(dom).y;
        width = coneOf(dom).x + spread * length(dom.x1 - dom.x0);
    }
    var throughput: float3 = float3(1.0f);
    // Replaying the densities of the reconnection, generating the product of Russian roulette survival probabilities
    var density: float = 1.0f;
    var is_inside: bool = false;
    // Wavelength from the first dispersive hit on, 0 before
    var wavelength: float = 0.0f;
    // Colour weight w_c(λ) / p(λ) of a spectral path, which its colour takes at accumulation
    var spectral_weight: float3 = float3(1.0f);
#endif
    // Seen straight from the camera: past refractions at equal indices only, no scattering
    AT_FCPT(var viewed: bool = true;)
#ifdef FK_REGEN
#else
    // Light sampling at the vertex the ray left, none at the camera
    var nee_vertex: NEEVertex = NEEVertex(true, 0.0f, float3(0.0f), float3(0.0f), float3(0.0f));
    var threshold: float = 0.0f;
    var reconnection: float3 = {};
    var prev: Vertex = {};
    // Density of the direction an escape leaves along, which the escape weighs against sky light sampling
    var sky_pdf: float = 0.0f;
    // Template for generated paths reconnecting at the first vertex meeting both footprint criteria
    var chain: Reservoir = emptyReservoir();
    chain.seed = r.seed;
    // Every candidate keeps the wavelength's stratum, which its replays draw again
    let strata: uint = insertBits(0u, extractBits(r.path, PATH_STRATIFIED, 8u), PATH_STRATIFIED, 8u);
    chain.path = strata;
    var chain_throughput: float3 = float3(0.0f);
#endif
    // Last vertex of the camera's segment
    AT_FCPT(var camera_b: uint = UINT_MAX;)
    // Last vertex of the bounces, pushed back by each transparent pass, which counts as none; resampled, vertex 30 at
    // most, past which the reservoir's 5-bit indices hold no path
    var last_b: uint = scene.maxBounces();
    AT_FCPT(if (!sel.sums)) last_b = min(last_b, LAST_VERTEX);
    // Bounces by kind against Cycles' limits, past which a vertex meets emission alone, as one past T transparent
    // passes, T = 0 as 1
    var counts: uint = 0u;
    var layered: bool = false;
    // Cycles' Filter Glossy: past a direction of density below 1 / filter, microfacets blurred
    let filter: float = select(POW32, 1.0f / scene.filterGlossy(), scene.filterGlossy() > 0.0f);
    var min_pdf: float = POW32;
    // Cycles' caustics: past a diffuse bounce, transparent passes aside, the lobes of BSDF's arrays it drops
    let caustics: uint = scene.caustics();
    let uncaustic: uint = select(36u, 0u, (caustics & 1u) != 0u) | select(2u, 0u, (caustics & 2u) != 0u);
    var diffused: bool = false;
    var limits: uint = scene.bounceLimits();
    if (extractBits(limits, BOUNCE_TRANSPARENT, 5u) > 0u) {
        limits -= 1u << BOUNCE_TRANSPARENT;
    }
    if (mediaUsed()) {
        // Camera medium: scattering vertices count from b = 0, the camera at UINT_MAX
        var b: uint = UINT_MAX;
        ray.origin = dom.x0;
        hit.distance = length(dom.x1 - dom.x0);
        let camera: Medium = scene.cameraMedium(ray.unit_direction, hit.distance, filling);
        filling = select(UINT_MAX, filling, scene.varyingUsed());
        scatter_in = camera.scatter;
        extinction_in = camera.extinction;
        g_in = camera.g;
        if (coneUsed()) {
            width = coneOf(dom).x;
        }
        var ended: Shift = {};
        AT_FCPT(let unscattered: uint = b;)
        if (crossMedium(scene, r, replay, stop, rc, scale, chain, chain_throughput, is_inside, filling, b, ray, hit,
            throughput, density, weight, glowed, scatter_in, extinction_in, g_in, width, spread, prev, nee_vertex,
            sky_pdf, sel, wavelength, spectral_weight, last_b, limits, counts, filter, min_pdf, diffused, ended)) {
            return ended;
        }
        AT_FCPT(viewed = viewed && b == unscattered;)  // A scattering vertex counts in b
        // Escape ends the walk
        if (hit.instance_index == UINT_MAX) {
            return escape(scene, r, replay, stop, rc, end, end_type, scale, strata, chain, chain_throughput, b, ray,
                throughput, density, prev, nee_vertex, sky_pdf, spectral_weight, wavelength, counts,
                blurs(filter, min_pdf), sel);
        }
        toHit(scene, hit, replay, filling, scatter_in, extinction_in, weight, glowed, spread, density, spectral_weight,
            wavelength, ray, throughput, width, sel);
        AT_FCPT(camera_b = b;)
    }
    // The sample's raster point at the first hit, (-1, -1) past it
    AT_FCPT(var raster: float2 = dom.raster;)
#ifdef FK_REGEN
    // A generated path's end, every one taken at the loop's head
    var path_done: bool = false;
#endif
#ifdef FK_FCPT_WALK
    for (var b: uint = camera_b + 1u; ; b++) {
#else
    for (var b: uint = 0u; ; b++) {
#endif
#ifdef FK_REGEN
        if (REGEN && path_done) {
#ifdef FK_RESTIR_PASSES
            if (replay || !regenerating(scene, sel.sums) || !nextPath(scene, sel, scale, float3(0.0f), r, dom)) {
                break;
            }
            pathStart(dom, r, ray, hit, spread, width, layer, passed, passes, scatter_in, weight, glowed, extinction_in,
                g_in, filling, turned, throughput, density, is_inside, wavelength, spectral_weight, nee_vertex,
                threshold, reconnection, prev, sky_pdf, chain, strata, chain_throughput);
            AT_FCPT(viewed = true;)
            if (mediaUsed()) {
                // The camera's segment, in no medium where regenerating, to the hit its domain has
                ray.origin = dom.x0;
                hit.distance = length(dom.x1 - dom.x0);
                if (coneUsed()) {
                    width = coneOf(dom).x;
                }
                toHit(scene, hit, replay, filling, scatter_in, extinction_in, weight, glowed, spread, density,
                    spectral_weight, wavelength, ray, throughput, width, sel);
            }
            AT_FCPT(raster = dom.raster;)
            b = 0u;
            last_b = scene.maxBounces();
            AT_FCPT(if (!sel.sums)) last_b = min(last_b, LAST_VERTEX);
            counts = 0u;
            layered = false;
            min_pdf = POW32;
            diffused = false;
            path_done = false;
#else
            break;
#endif
        }
#endif
        AT_FCPT(let at_raster: float2 = raster; raster = float2(-1.0f);)
        let point_light_lighting: bool = scene.lampsUsed() && hit.is_point_light == 1u;
        // The sky is sampled before the last bounce, emission met past it, by its BSDF ray where it samples no light
        if (replay && b == end && end + select(0u, 1u, end_type == END_SKY)
            > last_b + select(0u, 1u, end_type == END_EMIT || end_type == END_POINT)) {
            return fail;
        }
        // A reconnection ray meeting another surface first is not in the image of the shift
        if (replay && rc == RC_SURFACE && b == k
            && (hit.instance_index != rc_hit.instance_index || hit.triangle_index != rc_hit.triangle_index)) {
            return fail;
        }
        var surface: Surface = Surface();
        // Smooth normal the surface emits along, before it faces the ray
        var front_n: float3 = float3(0.0f);
        var scatter: bool = false;
        // Leaving straight through the hit at IOR 1
        var straight: bool = false;
        var geometry_density: float = 0.0f;
        if (!point_light_lighting) {
            if (coneUsed() || layersUsed()) {
                surface = scene.surfaceAtPath(hit, ray.origin, noiseAddress(r.seed, b), width, layer, b, arrivalLobe(b, prev.lobe), ray.unit_direction
                    AT_FCPT(, at_raster));
            } else {
                surface = scene.surfaceAt(hit, ray.origin, noiseAddress(r.seed, b));
            }
            if (layersUsed()) {
                // Only the top layer emits
                surface.material.emissive = select(surface.material.emissive, float3(0.0f), passed);
            }
            if (coverageUsed()) {
                surface = uncovered(surface, draw(noiseAddress(r.seed, b), NOISE_COVERAGE).value);
            }
            front_n = surface.smooth_n;
            if (mediaUsed()) {
                turned = facingSign(surface.material.transmission, surface.geometry_n, ray.unit_direction) < 0.0f;
            }
#ifdef FK_FCPT_WALK
            // Inside a transmitting surface when arriving behind its face
            is_inside = surface.material.transmission > 0.0f && arrivesBehind(ray.unit_direction, surface.geometry_n);
#endif
            surface = facingRay(surface, ray.unit_direction);
            if (layersUsed() && passed) {
                is_inside = arrivesBehind(ray.unit_direction, surface.geometry_n);
            }
            if (is_inside) {
                throughput *= beerLambert(hit.distance, select(surface.material.absorption,
                    float3(upsample(surface.material.absorption, wavelength)), wavelength > 0.0f));
            }
            scatter = !surface.skip;
            // PDF_area = PDF_solid_angle * |cos_theta| / distance^2
            // => PDF_area / PDF_solid_angle = |dot(geometry_n, direction)| / distance^2
            geometry_density = abs(dot(surface.geometry_n, ray.unit_direction)) / (hit.distance * hit.distance);
#ifdef FK_FCPT_WALK
            if (b == camera_b + 1u) {
#else
            if (b == 0u) {
#endif
                // Primary ray footprint (Eq. 5) of the camera's hit
                threshold = RESTIR_FOOTPRINT / geometry_density;
            }
        }
        // Ray footprint criterion for reconnecting from the previous vertex to this one (Eq. 5), past no layer pass,
        // which pushes the bounces back uncounted by the transparent passes
        let footprint: bool = scatter && prev.rough && prev.pdf * geometry_density * threshold <= 1.0f && !layered;
        let n_dot_v: float = dot(surface.smooth_n, - ray.unit_direction);
        // First dispersive hit: λ from the seed and the path's stratum, which every replay draws again
        // f_c = integral w_c(λ) f(λ) dλ ≈ w_c(λ) / p(λ) * f(λ)
        // u = (stratum + jitter) / 128, jitter uniform: u is uniform, its strata spread over the pixel's samples
        if (scene.dispersionUsed() && wavelength == 0.0f && scatter && dispersive(surface.material)) {
            let jitter: float = pcg(stream(r.seed, STREAM_WAVELENGTH)).value;
            let u: float = select(jitter, (float(extractBits(r.path, PATH_STRATUM, 7u)) + jitter) / 128.0f,
                extractBits(r.path, PATH_STRATIFIED, 1u) == 1u);
            let drawn: float2 = sampleWavelength(u);
            wavelength = drawn.x;
            // Spectral from here: the colour weight aside, the RGB throughput so far a reflectance at λ
            spectral_weight = wavelengthWeights(drawn.x) / drawn.y;
            throughput = float3(upsample(throughput, wavelength));
            scatter_in = float3(upsample(scatter_in, wavelength));
            extinction_in = float3(upsample(extinction_in, wavelength));
        }
        let blur: float = blurOf(filter, min_pdf);
        surface.material = blurred(surface.material, blur);
        // The lobes of BSDF's arrays it drops past a diffuse bounce
        let mask: uint = select(0u, uncaustic, diffused);
        // The material's colours at the path's wavelength past its first dispersive hit
        var material: Material = pathMaterial(surface.material, wavelength);
#ifdef FK_FCPT_WALK
        let hair: bool = scene.hairUsed() && dot(surface.hair, surface.hair) > 0.0f;  // A strand's fiber: no side of it wrong, none opaque
        // Light sampled all around: hair, translucent surfaces and transmitting surfaces of one layer
        let sided: bool = hair || isTranslucent(material) || (material.transmission > 0.0f && scene.layers(hit) == 1u);
#else
        let sided: bool = isTranslucent(material);
#endif
        // The vertex's eta and facets, drawn once for its light, its sky and its bounce; hair's facets for its sky
        // alone
        let eta: float2 = wavelengthEta(material, n_dot_v, wavelength);
        var facets: Facets;
        AT_FCPT(if (hair) facets = Facets(float3(0.0f), float3(0.0f)); else)
        facets = drawFacets(ray.unit_direction, surface.smooth_n, material, surface.random_state);
        let mixed: bool = closuresActive(surface.closure_count >= 2u);  // Of closures: theirs in place of the material's BSDF
        // Within the bounces: light sampled and a bounce taken, past them emission met and transparent passes alone,
        // and past the transparent ones emission alone
        let live: bool = b <= last_b && withinLimits(counts, limits);
        let passing: bool = !live && b < LAST_VERTEX
            && extractBits(counts, BOUNCE_TRANSPARENT, 5u) <= extractBits(limits, BOUNCE_TRANSPARENT, 5u);
        var nee: bool = scatter && live;
        if (nee && mixed) nee = closuresNEE(surface.closure_offset, surface.closure_count, wavelength, blur, n_dot_v,
            eta.x, eta.y);
        else if (nee) nee = neeDecision(material, n_dot_v, eta.x, eta.y);
        // Light is sampled at the top layer alone
        if (layersUsed() && (passed || layer != 0u)) {
            nee = false;
        }
        // Emission met, of the surface or a point light, weighted against light sampling at the vertex the ray left
        var emission: float3 = emitted(scene, material.emissive, ray.unit_direction, front_n);
        if (point_light_lighting) {
            emission = scene.calculatePointLightContrib(hit.instance_index, ray.unit_direction, b,
                arrivalLobe(b, prev.lobe), hit.distance);
        }
        // A replay uses emission and light sampling from its stop on alone
        let used: bool = !replay || b >= stop;
        // A light whose MIS is off counts where a camera ray meets it alone, as Cycles': none after any bounce, a
        // delta one's too, its light sample taking all of its light
#ifdef FK_FCPT_WALK
        if (used && !viewed && rgb_to_greyscale(emission) > 0.0f && scene.lightMisOff(hit)) {
            emission = float3(0.0f);
        }
#endif
        if (used && rgb_to_greyscale(emission) > 0.0f) {
#ifdef FK_REGEN
            emission *= emissionWeight<S, REGEN>(scene, nee_vertex, hit, ray.origin);
#else
            emission *= emissionWeight(scene, nee_vertex, hit, ray.origin);
#endif
        }
        // Replaying the suffix after the reconnection vertex up to the emission it ends at
        if (replay && rc == RC_SURFACE && b > k && b == end && (end_type == END_EMIT || end_type == END_POINT)) {
            if (point_light_lighting != (end_type == END_POINT)) {
                return fail;
            }
            return Shift(pathColor(throughput * emission, spectral_weight, wavelength) / r.jac, density / r.jac);
        }
        let chain_found: bool = extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE;
        // Reconnection at this vertex for paths ending here
        var here: Reservoir = chain;
        here.path = insertBits(insertBits(insertBits(insertBits(strata, b, PATH_K, 5u), RC_SURFACE, PATH_RC, 2u), prev.lobe, PATH_LOBE_PREV, 3u), select(0u, 1u, prev.inside), PATH_INSIDE, 1u);
        here.path = insertBits(here.path, select(0u, 1u, wavelength > 0.0f), PATH_SPECTRAL, 1u);
        here.jac = prev.pdf * geometry_density;
        withReservoirHit(here, hit);
        let arrived: bool = replay && rc == RC_SURFACE && b == k;
        // Light sampled once: for the replayed sample at the reconnection vertex, the forced reconnection, or the walk
        let forced: bool = b == stop && (!scatter || (rc != RC_SURFACE && rc != RC_ENV)) && rc == RC_LIGHT && !footprint
            && end_type != END_SKY;
        let replayed: bool = select(arrived, k == end && end_type == END_NEE && hit.instance_index == rc_hit.instance_index
            && hit.triangle_index == rc_hit.triangle_index && footprint, forced);
        let samples_light: bool = nee && select(replay, replayed, scatter);
        var light: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f, 0u);
        var lit: float3 = float3(0.0f);
#ifdef FK_FCPT_WALK
        // Shared by the vertex's light and sky samples
        var context: ShadowContext = ShadowContext(float3(0.0f), float3(0.0f), uint2(0u), float3(0.0f), 0u, 0u, false,
            0.0f, 0.0f, noHit(), false);
        if (nee && used) {
            context = shadowContext(surface, turned, extinction_in, filling, ray.unit_direction, b,
                arrivalLobe(b, prev.lobe), hit.distance, width, hit, hair, scene.outsideMedium(hit));
        }
#endif
        if (samples_light) {
            var light_n: float3 = surface.smooth_n;
            AT_FCPT(light_n = select(light_n, float3(0.0f), hair);)
            light = sampleLightTree(scene, ray.origin, light_n, surface.geometry_n, surface.geometry_offset, sided, noiseAddress(r.seed, b)
                AT_FCPT(, context)
                );
            // BSDF only for samples bringing light
            if (any(light.radiance != float3(0.0f))) {
                let competing: bool = b < last_b;
                AT_FCPT(if (hair) lit = hairLight(scene, surface, ray.unit_direction, light, competing); else)
                if (mixed) lit = closuresLight(ray.unit_direction, light, surface, wavelength, blur, mask, eta,
                    competing);
                else lit = lightBSDF(ray.unit_direction, light, surface.smooth_n, surface.geometry_n, material, eta.x, eta.y,
                    competing, facets, mask);
            }
        }
        if (arrived) {
            // The stored path takes over at the reconnection vertex
            if (!footprint) {
                return fail;
            }
            // Its stored radiance, f / chain_throughput, holds only for the same spectral state at x_k
            if ((wavelength > 0.0f) != (extractBits(r.path, PATH_SPECTRAL, 1u) == 1u)) {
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
                // Hair's facets, undrawn for its own lobes, for the surface lobes of a sky sample replayed onto it
                AT_FCPT(if (hair) facets = drawFacets(ray.unit_direction, surface.smooth_n, material, surface.random_state);)
                if (mixed) {
                    let sky_f: float3 = closuresSky(scene, ray.unit_direction, r.dir, surface.smooth_n,
                        surface.geometry_n, surface.closure_offset, surface.closure_count, wavelength, blur, mask,
                        eta.x, eta.y, is_inside, surface.random_state, environmentPdf(scene, r.dir) AT_FCPT(, b + 1u));
                    return Shift(pathColor(throughput * (sky_f * r.radiance), spectral_weight, wavelength) / r.jac,
                        density / r.jac);
                }
#ifdef FK_FCPT_WALK
                if (scene.worldReadsPath()) {
                    let pdf: float = environmentPdf(scene, r.dir);
                    var terms: float3[6];
                    var pdfs: float[6];
                    skyLobes(ray.unit_direction, r.dir, surface, material, eta, is_inside, facets, pdf, mask, terms,
                        pdfs);
                    return Shift(pathColor(throughput * (skyColor(scene, r.dir, terms, pdfs, b + 1u) * r.radiance),
                        spectral_weight, wavelength) / r.jac, density / r.jac);
                }
#endif
                var terms: float3[6];
                var pdfs: float[6];
                return Shift(pathColor(throughput * skyLobes(ray.unit_direction, r.dir, surface, material, eta,
                    is_inside, facets, environmentPdf(scene, r.dir), mask, terms, pdfs) * r.radiance, spectral_weight,
                    wavelength) / r.jac, density / r.jac);
            }
            if (nee != (extractBits(r.path, PATH_NEE, 1u) == 1u)) {
                return fail;
            }
        } else if (replay && b == stop && (!scatter || (rc != RC_SURFACE && rc != RC_ENV))) {
            if (rc == RC_LIGHT && nee && !footprint && end_type == END_SKY) {
#ifdef FK_FCPT_WALK
                // No sky sample at hair, as generated
                if (hair) {
                    return fail;
                }
#endif
                // Forced reconnection to the environment direction, drawn independently of the vertex (unit Jacobian)
                let sky: SkySample = sampleSky(scene, ray, surface, wavelength, blur, mask, eta, is_inside,
                    noiseAddress(r.seed, b), facets
                    AT_FCPT(, context)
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
            if (rc == RC_NONE && end_type == END_POINT && point_light_lighting) {
                return Shift(pathColor(throughput * emission, spectral_weight, wavelength), 1.0f);
            }
            // Emission seen right after a vertex, against its next event estimation
            if (rc == RC_NONE && end_type == END_EMIT && scatter && !footprint) {
                return Shift(pathColor(throughput * emission, spectral_weight, wavelength), 1.0f);
            }
            return fail;
        } else if (!replay && scatter) {
            // Emission seen directly carries no randomness to resample, shading adds it
            if (b > 0u) {
                var candidate: Reservoir = chain;
                if (chain_found) {
                    candidate.radiance = safeDivide(throughput * emission, chain_throughput);
                } else if (footprint) {
                    candidate = here;
                }
                let f: float3 = pathColor(throughput * emission, spectral_weight, wavelength);
                offer(sel, withEnd(candidate, END_EMIT, b, f, counts), f * scale / density);
            }
#ifdef FK_FCPT_WALK
            else {
                // Seen from the camera through its medium
                addGlow(sel, clampContribution(pathColor(throughput * emission, spectral_weight, wavelength),
                    sel.clamps.x / scale));
            }
#endif
            if (nee) {
                let f: float3 = pathColor(throughput * lit, spectral_weight, wavelength);
                var candidate: Reservoir = chain;
                if (chain_found) {
                    candidate.radiance = safeDivide(f, chain_throughput);
                    candidate.bounces = suffixBounces(counts, chain.bounces, false, blurs(filter, min_pdf));
                } else if (footprint) {
                    candidate = here;
                    candidate.path = insertBits(candidate.path, 1u, PATH_NEE, 1u);
                    candidate.dir = light.dir;
                    candidate.radiance = light.radiance;
                } else {
                    // Forced reconnection to the light vertex (Sec. 6.2.3)
                    candidate.path = insertBits(insertBits(strata, b + 1u, PATH_K, 5u), RC_LIGHT, PATH_RC, 2u);
                }
                offer(sel, withEnd(candidate, END_NEE, b, f, counts), f * scale / density);
            }
            // No sky sample at hair
            if (nee AT_FCPT(&& !hair) && environmentMapped(scene) && b < last_b) {
                let sky: SkySample = sampleSky(scene, ray, surface, wavelength, blur, mask, eta, is_inside,
                    noiseAddress(r.seed, b), facets
                    AT_FCPT(, context)
                    );
                let f: float3 = pathColor(throughput * sky.color, spectral_weight, wavelength);
                var candidate: Reservoir = chain;
                if (chain_found) {
                    candidate.radiance = safeDivide(f, chain_throughput);
                    candidate.bounces = suffixBounces(counts, chain.bounces, false, blurs(filter, min_pdf));
                } else if (footprint) {
                    candidate = here;
                    candidate.path = insertBits(candidate.path, 1u, PATH_NEE, 1u);
                    candidate.dir = sky.dir;
                    candidate.radiance = sky.radiance;
                } else {
                    // Forced reconnection to the environment direction
                    candidate.path = insertBits(insertBits(strata, b + 1u, PATH_K, 5u), RC_LIGHT, PATH_RC, 2u);
                }
                offer(sel, withEnd(candidate, END_SKY, b, f, counts), f * scale / density);
            }
        }
        if (scatter && (live || passing)) {
            // Replaying, x_k-1 connects to the reconnection vertex and x_k leaves along the stored direction with the stored lobes
            let connect: bool = replay && b == stop;
            var lobe_index: uint = select(extractBits(r.path, PATH_LOBE_PREV, 3u), extractBits(r.path, PATH_LOBE, 3u), arrived);
            var dir: float3 = r.dir;
            var refracted: bool = lobe_index == LOBE_REFRACT;
            var wrong_side: bool = false;
            // Sample leaving this vertex, without density when sampled to the wrong side of the face
            var lobe: SampleBSDF = SampleBSDF();
            var closure_total: float = 1.0f;
            if (mixed AT_FCPT(&& !hair)) {
                let picked: ClosurePick = closuresPick(ray.unit_direction, surface.smooth_n, surface.closure_offset,
                    surface.closure_count, wavelength, blur, surface.random_state);
                closure_total = picked.total;
                if (closure_total > 0.0f) {
                    material = picked.material;
                    facets = picked.facets;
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
                if (AT_FCPT(!hair &&) wrongSide(is_inside, refracted, dir, surface.geometry_n)) {
                    return fail;
                }
            } else if (!arrived) {
                if (mixed AT_FCPT(&& !hair) && !(closure_total > 0.0f)) {
                    if (replay) {
                        return fail;
                    }
#ifdef FK_REGEN
                    if (!REGEN) {
                        break;
                    }
                    path_done = true;
                    continue;
#else
                    break;
#endif
                }
                var bsdf_sampled: SampleBSDF;
                AT_FCPT(if (hair) bsdf_sampled = scene.sampleHair(surface.hair, material.albedo,
                    material.specular_tint, ray.unit_direction, surface.random_state); else)
                bsdf_sampled = sampleBSDF(ray.unit_direction, surface.smooth_n, material, eta.x, eta.y, facets,
                    surface.random_state, float2(0.0f));
#ifdef FK_FCPT_WALK
                if (hair && !(bsdf_sampled.pdf > 0.0f)) {
                    // Hair's row past a pole: no direction
                    if (replay) {
                        return fail;
                    }
#ifdef FK_REGEN
                    if (!REGEN) {
                        break;
                    }
                    path_done = true;
                    continue;
#else
                    break;
#endif
                }
#endif
                // Rays sampled to the wrong side of the face are sampled again or mirrored, as the path tracer's
                wrong_side = AT_FCPT(!hair &&) wrongSide(is_inside, bsdf_sampled.refracted, bsdf_sampled.unit_direction, surface.geometry_n);
                if (wrong_side && material.transmission > 0.0f && material.roughness > 0.0f) {
                    let geometry_bsdf_sampled: SampleBSDF = sampleBSDF(bsdf_sampled.unit_direction, surface.geometry_n, material, eta.x, eta.y, drawFacets(bsdf_sampled.unit_direction, surface.geometry_n, material, bsdf_sampled.random_state), bsdf_sampled.random_state, float2(0.0f));
                    bsdf_sampled.unit_direction = geometry_bsdf_sampled.unit_direction;
                    bsdf_sampled.refracted = geometry_bsdf_sampled.refracted;
                    bsdf_sampled.throughput = geometry_bsdf_sampled.throughput;
                    bsdf_sampled.lobe = geometry_bsdf_sampled.lobe;
                } else if (wrong_side) {
                    bsdf_sampled.unit_direction -= 2.0f * dot(bsdf_sampled.unit_direction, surface.geometry_n) * surface.geometry_n;
                }
                if (mixed AT_FCPT(&& !hair)) {
                    bsdf_sampled.throughput *= closure_total;
                }
                lobe_index = bsdf_sampled.lobe;
                dir = bsdf_sampled.unit_direction;
                refracted = bsdf_sampled.refracted;
                lobe = bsdf_sampled;
                lobe.pdf = select(bsdf_sampled.pdf, 0.0f, wrong_side);
            }
            // Connections evaluate the given direction
            if (connect || arrived) {
#ifdef FK_FCPT_WALK
                if (hair) {
                    lobe = scene.connectHair(surface.hair, material.albedo, material.specular_tint, ray.unit_direction,
                        dir);
                } else
#endif
                if (!mixed || closure_total > 0.0f) {
                    // The stored lobe toward dir by the vertex's facets and dir's half vector
                    let in_dir: float3 = ray.unit_direction;
                    let v: float3 = negate(in_dir);
                    let n_i: float3 = surface.smooth_n * sign(n_dot_v);
                    let n_i_dot_l: float = dot(n_i, dir);
                    let alpha: float = material.roughness * material.roughness;
                    let frame: AnisotropicFrame = anisotropicFrame(material, n_i);
                    let sheen_profile: SheenProfile = sheenProfile(v, n_i, material);
                    let coat_frame: CoatFrame = coatFrame(material, n_i);
                    let coat_series: float3 = coatSeries(coat_frame, material);
                    let reflected: float3 = reflectedHalf(in_dir, dir);
                    var ggx_n: float3 = reflected;
                    if (lobe_index == LOBE_REFRACT) {
                        ggx_n = refractedHalf(in_dir, dir, surface.smooth_n, eta.x, eta.y);
                    }
                    // The coat's own microfacet dir's reflective one, over the vertex's half vector
                    let coat_n: float3 = select(float3(0.0f), reflected, dot(facets.coat_h, facets.coat_h) > 0.0f);
                    let w: Weights = lobeWeights(in_dir, v, n_i, facets.h, facets.coat_h, ggx_n, coat_n, frame,
                        sheen_profile, coat_frame, coat_series, material, eta.x, eta.y);
                    var pdf: float = 0.0f;
                    var lobe_throughput: float3 = float3(0.0f);
                    switch (lobe_index) {
                    case LOBE_DIFFUSE:
                        pdf = diffusePDF(n_i_dot_l, abs(n_dot_v), material, w);
                        lobe_throughput = diffuseBSDF(dir, n_i, material, w);
                        break;
                    case LOBE_REFRACT:  // By the VNDF's density of the half vector, as the reflection
                        pdf = refractPDF(dot(dir, ggx_n), vndfPDF(v, ggx_n, n_i, abs(n_dot_v), alpha, frame,
                            w.v_dot_h), w, eta.x, eta.y);
                        lobe_throughput = refractBSDF(maskingG1(dir, n_i, -1.0f, alpha, frame), material, w);
                        break;
                    case LOBE_SHEEN_VELVET:
                        pdf = sheenVelvetPDF(n_i_dot_l, abs(n_dot_v), w);
                        lobe_throughput = sheenVelvetBSDF(dir, v, reflected, n_i, material, w);
                        break;
                    case LOBE_COAT:
                        pdf = coatPDF(v, coat_n, coat_frame, w);
                        lobe_throughput = coatBSDF(w);
                        break;
#ifdef FK_TOON
                    case LOBE_TOON: {
                        let profile: ToonProfile = toonProfile(v, n_i, material);
                        pdf = toonPDF(dir, n_i, profile, w);
                        lobe_throughput = toonBSDF(dir, n_i, profile, w);
                        break;
                    }
#endif
                    default:
                        pdf = reflectPDF(vndfPDF(v, ggx_n, n_i, abs(n_dot_v), alpha, frame, w.v_dot_h), w);
                        lobe_throughput = reflectBSDF(maskingG1(dir, n_i, 1.0f, alpha, frame), w);
                        break;
                    }
                    // Directions the lobe can't sample carry no throughput
                    if (pdf > 0.0f) {
                        if (mixed) {
                            lobe_throughput *= closure_total;
                        }
                        lobe = SampleBSDF(dir, lobe_throughput, surface.random_state, lobe_index == LOBE_REFRACT,
                            lobe_index, pdf);
                    }
                }
            }
            // Delta lobes have no competing light sample, straight transmission keeps the preceding vertex's weights
            // Diffuse, sheen and toon lobes are never delta
            let spread_out: bool = lobe_index == LOBE_DIFFUSE || lobe_index == LOBE_SHEEN_VELVET
                || lobe_index == LOBE_TOON;
            // The coat lobe's roughness is the coat's
            let roughness: float = select(material.roughness, material.coat_roughness, lobe_index == LOBE_COAT);
            let delta: bool = AT_FCPT(!hair &&) !spread_out && (roughness == 0.0f
                || (lobe_index == LOBE_REFRACT && eta.x == eta.y));
#ifdef FK_FCPT_WALK
            straight = !hair && lobe_index == LOBE_REFRACT && material.ior == 1.0f;
            // Camera status kept by a refraction at equal indices, which bends no ray
            viewed = viewed && !hair && lobe_index == LOBE_REFRACT && eta.x == eta.y;
#else
            straight = lobe_index == LOBE_REFRACT && material.ior == 1.0f;
#endif
            // Past the bounces a transparent pass alone goes on, past a diffuse bounce no dropped lobe
            if ((!live && !straight) || (AT_FCPT(!hair &&) (droppedLobes(mask, material) >> lobe_index & 1u) == 1u)) {
                if (replay) {
                    return fail;
                }
#ifdef FK_REGEN
                if (!REGEN) {
                    break;
                }
                path_done = true;
                continue;
#else
                break;
#endif
            }
            // Translucent surfaces are thin, as in the path tracer
            let through: bool = isTranslucent(material) && lobe_index == LOBE_DIFFUSE && dot(dir, surface.geometry_n) < 0.0f;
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
            var mis_pdf: float = lobe.pdf;
            if (mixed AT_FCPT(&& !hair) && (mis_live || filter < POW32)) {
                let mis_refracted: bool = refracted || (isTranslucent(material) && lobe_index == LOBE_DIFFUSE
                    && dot(surface.smooth_n, dir) * n_dot_v < 0.0f);
                mis_pdf = closuresDensity(ray.unit_direction, dir, surface.smooth_n, surface.closure_offset,
                    surface.closure_count, wavelength, blur, eta.x, eta.y, mis_refracted, surface.random_state);
            }
            if (nee && !delta && !wrong_side) {
                let offset_n: float3 = select(surface.smooth_n, - surface.smooth_n, through);
                nee_vertex = NEEVertex(false, mis_pdf, ray.origin, select(surface.smooth_n, float3(0.0f), sided),
                    ray.origin + surface.geometry_offset * offset_n);
            } else if (AT_FCPT(hair ||) lobe_index != LOBE_REFRACT || eta.x != eta.y) {
                nee_vertex.none = true;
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
                    // The stored suffix past this prefix: within the limits, after as many transparent passes
                    if (k < end && !suffixWithin(counts, r.bounces, limits)) {
                        return fail;
                    }
                    // A suffix stored past no blur and blurred by no direction of this prefix
                    let blurred: bool = blurs(filter, min(min_pdf, mis_pdf));
                    if (k < end && (blurred || extractBits(r.bounces, 31u, 1u) == 1u)) {
                        return fail;
                    }
                    return Shift(throughput * (lobe.throughput * lobe.pdf) * r.radiance * weight / r.jac, density * lobe.pdf / r.jac);
                }
                // The weight of emission depends on the reconnected BSDF, the suffix replays instead of its radiance
                throughput *= lobe.pdf;
                density *= lobe.pdf;
            }
            if (layersUsed()) {
                // Other layer met: refracting into it, or reflecting between the layers
                passes = scene.layers(hit) > 1u && (lobe_index == LOBE_REFRACT) != passed;
            }
            // A connection meeting another layer is not in the image of the shift
            if (layersUsed() && connect && passes) {
                return fail;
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
            if (!replay && !chain_found && footprint && inverse_footprint) {
                chain = here;
                chain.path = insertBits(insertBits(chain.path, lobe_index, PATH_LOBE, 3u), select(0u, 1u, nee), PATH_NEE, 1u);
                chain.jac *= lobe.pdf;
                chain.dir = dir;
                chain_throughput = throughput;
                chain.bounces = counts & ~BOUNCE_GUARDS;
            }
            prev = Vertex(rough, lobe_index, lobe.pdf, abs(dot(surface.geometry_n, dir)), is_inside);
            if (!delta && !straight && !passes) {
                min_pdf = min(min_pdf, mis_pdf);
            }
            // Its bounce by Cycles' kind, a transparent pass's or a layer's apart, and whether diffuse
            if (!straight && !passes) {
                counts = taken(counts, bounceKind(lobe_index, through));
                diffused = spread_out;
            }
            // Straight transmission keeps the preceding vertex's density against the sky
            sky_pdf = select(mis_pdf, sky_pdf, lobe_index == LOBE_REFRACT && eta.x == eta.y);
            AT_FCPT(sky_pdf = select(sky_pdf, 0.0f, hair);)  // Hair's sky is unsampled
            if (coneUsed()) {
                // Omega = 1 / PDF ~= PI * theta^2
                // => spread += 2 * theta = 2 * sqrt(1 / (PI * PDF)), at most PI; delta lobes keep it
                spread += select(0.0f, min(2.0f * sqrt(1.0f / (PI * lobe.pdf)), PI), !delta);
            }
            if (refracted && !through) {
                is_inside = !is_inside;
            }
            if (mediaUsed() && boundsVolume(surface) && !(layersUsed() && passes)) {
                // Into the medium on the side the ray leaves by
                var faced: Surface = surface;
                faced.geometry_n = select(surface.geometry_n, - surface.geometry_n, turned);
                let sides: MediumSides = mediumSides(faced, Medium(scatter_in, extinction_in, g_in), filling,
                    ray.unit_direction, scene.outsideMedium(hit));
                let front: bool = (dot(dir, surface.geometry_n) > 0.0f) == (dot(surface.geometry_n, faced.geometry_n) > 0.0f);
                // A spectral path's medium at λ, grey in all three channels
                scatter_in = select(sides.behind.scatter, sides.front.scatter, front);
                scatter_in = select(scatter_in, float3(upsample(scatter_in, wavelength)), wavelength > 0.0f);
                extinction_in = select(sides.behind.extinction, sides.front.extinction, front);
                extinction_in = select(extinction_in, float3(upsample(extinction_in, wavelength)), wavelength > 0.0f);
                g_in = select(sides.behind.g, sides.front.g, front);
                filling = select(UINT_MAX, select(sides.fillings.x, sides.fillings.y, front), scene.varyingUsed());
            }
            ray.unit_direction = dir;
            if (!(layersUsed() && passes)) {
                // Straight passes leave from the hit itself, fibers from their vertex
                ray.origin += select(surface.geometry_offset, 0.0f, straight) * select(surface.smooth_n, - surface.smooth_n, is_inside != through);
            }
        } else {
            prev.rough = false;
            // Environment next event estimation never passes texels, escapes through them take the full weight
            prev.pdf = 0.0f;
            sky_pdf = 0.0f;
        }
        // Transparent passes count no bounce
        if ((!scatter || straight || passes) && last_b < LAST_VERTEX) {
            last_b++;
        }
        if (!scatter || straight) {
            counts = counted(counts, BOUNCE_TRANSPARENT);
        }
        layered = layered || passes;
        // A last vertex sampling light ends the walk, one without traces its BSDF ray for what it meets alone, past which
        // a vertex or medium collision ends it
        var last: bool = b >= last_b && (nee || !scatter);
        if (!live) last = !passing;
        if (replay && last) {
            return fail;
        }
        if (!replay) {
            if (point_light_lighting) {
                let f: float3 = pathColor(throughput * emission, spectral_weight, wavelength);
                var candidate: Reservoir = chain;
                if (extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE) {
                    candidate.radiance = safeDivide(f, chain_throughput);
                }
                offer(sel, withEnd(candidate, END_POINT, b, f, counts), f * scale / density);
            }
            var survival_probability: float = 1.0f;
            if (point_light_lighting || scatter) {
                survival_probability = survivalProbability(abs(throughput), density);
            }
            if (last || (survival_probability < 1.0f && survival_probability < draw(noiseAddress(r.seed, b), NOISE_RR).value)) {
#ifdef FK_REGEN
                if (!REGEN) {
                    break;
                }
                path_done = true;
                continue;
#else
                break;
#endif
            }
            density *= survival_probability;
        }
        if (layersUsed()) {
            // Passing, the next vertex is the same hit in the other layer, reached without distance
            passed = passes;
            layer = select(0u, layer ^ 1u, passes);
            passes = false;
            if (passed) {
                // Its footprint never reconnects between layers
                prev.rough = false;
                hit.distance = 0.0f;
                continue;
            }
        }
        if (!(straight AT_FCPT(|| hair || point_light_lighting))) hit = noHit();  // Its fiber or lamp passed skipped
        // Only occluders in front of the reconnection vertex matter
        hit = scene.traverseInstanceBVH(ray, !point_light_lighting, select(POW32, distance(reconnection, ray.origin) * 1.001f, replay && b == stop && rc == RC_SURFACE),
#ifdef FK_FCPT_WALK
            !hair, hit, viewed
#else
            true, hit, false
#endif
            );
        // Reaching the reconnection vertex, it is shaded exactly where the stored path has it
        if (replay && b == stop && rc == RC_SURFACE && hit.instance_index == rc_hit.instance_index && hit.triangle_index == rc_hit.triangle_index) {
            hit.uv = rc_hit.uv;
            hit.distance = distance(reconnection, ray.origin);
        }
        // The connection to the environment direction has to escape the scene
        if (replay && b == stop && rc == RC_ENV && hit.instance_index != UINT_MAX) {
            return fail;
        }
        if (mediaUsed()) {
            var ended: Shift = {};
            AT_FCPT(let unscattered: uint = b;)
            if (crossMedium(scene, r, replay, stop, rc, scale, chain, chain_throughput, is_inside, filling, b, ray,
                hit, throughput, density, weight, glowed, scatter_in, extinction_in, g_in, width, spread, prev,
                nee_vertex, sky_pdf, sel, wavelength, spectral_weight, last_b, limits, counts, filter, min_pdf,
                diffused, ended)) {
#ifdef FK_REGEN
                if (!REGEN || replay) {
                    return ended;
                }
                path_done = true;
                continue;
#else
                return ended;
#endif
            }
            AT_FCPT(viewed = viewed && b == unscattered;)
        }
        if (hit.instance_index == UINT_MAX) {
            // The sky is sampled before the last vertex alone, so it is not met past it either, but straight through
#ifdef FK_REGEN
            if (!REGEN) {
                if (b >= last_b && !straight) {
                    return fail;
                }
                return escape(scene, r, replay, stop, rc, end, end_type, scale, strata, chain, chain_throughput, b,
                    ray, throughput, density, prev, nee_vertex, sky_pdf, spectral_weight, wavelength, counts,
                    blurs(filter, min_pdf), sel);
            }
            if (replay && b >= last_b && !straight) {
#else
            if (b >= last_b && !straight) {
#endif
                return fail;
            }
#ifdef FK_REGEN
            if (replay) {
                return escape(scene, r, replay, stop, rc, end, end_type, scale, strata, chain, chain_throughput, b,
                    ray, throughput, density, prev, nee_vertex, sky_pdf, spectral_weight, wavelength, counts,
                    blurs(filter, min_pdf), sel);
            }
            if (b < last_b || straight) {
                escape(scene, r, replay, stop, rc, end, end_type, scale, strata, chain, chain_throughput, b, ray,
                    throughput, density, prev, nee_vertex, sky_pdf, spectral_weight, wavelength, counts,
                    blurs(filter, min_pdf), sel);
            }
            path_done = true;
            continue;
#else
            return escape(scene, r, replay, stop, rc, end, end_type, scale, strata, chain, chain_throughput, b, ray,
                throughput, density, prev, nee_vertex, sky_pdf, spectral_weight, wavelength, counts,
                blurs(filter, min_pdf), sel);
#endif
        }
        // No glow past the last vertex, as none before the vertex a light sampling one ends at
        toHit(scene, hit, replay, filling, scatter_in, extinction_in, weight,
            select(glowed, float3(0.0f), b >= last_b), spread, density, spectral_weight, wavelength, ray,
            throughput, width, sel);
    }
    return fail;
}
#endif

#ifdef FK_RESTIR_PASSES
[ForceInline] int2 select(int2 f, int2 t, bool cond) { return select(cond, t, f); }
[ForceInline] int2 select(int2 f, int2 t, bool2 cond) { return select(cond, t, f); }

func project<S: IScene>(scene: S, view: float3x3, camera: float3, position: float3) -> float2 {
    let clip_space: float3 = mul(position - camera, view);
    let screen_space: float2 = (clip_space.xy / clip_space.z) * 0.5f + 0.5f;
    return float2(screen_space.x, 1.0f - screen_space.y) * float2(scene.renderSize());
}

// Pixel coordinates of position seen by the previous or the current frame's camera, on wgsl through its view matrix
func pixelOf<S: IScene>(scene: S, position: float3, previous: bool) -> float2 {
    __target_switch {
    case wgsl: if (previous) return project(scene, scene.prevViewMatrix(), scene.prevCameraPosition(), position);
        return project(scene, scene.viewMatrix(), scene.cameraPosition(), position);
    default: return scene.pixelOf(position, previous);
    }
}

func previousValid<S: IScene>(scene: S, q: int2) -> bool {
    return all(q >= int2(0)) && all(q < int2(scene.renderSize())) && asfloat(scene.reservoirPrevious(q, 0u).w) > 0.0f;
}

// Backprojection of the camera motion, or the dual motion vector of the surface previously seen there (Sec. 6.4)
public func temporalNeighbor<S: IScene>(scene: S, p: int2, dom: Domain, seed: uint) -> int2 {
    // The same domain of the sample of seed at p, which reprojecting a still view can round to a neighbour
    if (previousValid(scene, p) && sameDomain(scene.previousDomain(p, seed), dom)) {
        return p;
    }
    // A missed sample keeps no other neighbour
    if (dom.hit.instance_index == UINT_MAX) {
        return int2(-1);
    }
    // Primary hits are rasterized at pixel centers
    let q: int2 = int2(floor(pixelOf(scene, dom.x1, true)));
    if (!previousValid(scene, q)) {
        return int2(-1);
    }
    // Of q's previous sample
    let previous: Domain = scene.previousDomain(q, scene.reservoirPrevious(q, 0u).x);
    if (previous.hit.instance_index == dom.hit.instance_index && distance(previous.x1, dom.x1) <= dom.hit.distance * 8.0f / float(scene.renderSize().x)) {
        return q;
    }
    let dual: int2 = int2(floor(float2(p + q) + 1.0f - pixelOf(scene, previous.x1, false)));
    return select(int2(-1), dual, previousValid(scene, dual));
}

// Temporal neighbour of p's sample of seed: p itself in an unchanged view, where every sample keeps its domain, a
// missed one too; else by its domain's reprojection, none for a missed sample or off the image
func sampleNeighbor<S: IScene>(scene: S, p: int2, seed: uint) -> int2 {
    if (scene.sceneUnchanged()) {
        return select(int2(-1), p, previousValid(scene, p));
    }
    var dom: Domain = {};
    if (any(p >= int2(scene.renderSize())) || !scene.storedDomainInitial(p, seed, dom)) {
        return int2(-1);
    }
    return temporalNeighbor(scene, p, dom, seed);
}

// The temporal neighbour of p's sample as the round's count pass stored it, on wgsl found again by each pass
func storedNeighbor<S: IScene>(scene: S, p: int2) -> int2 {
    __target_switch {
    case wgsl: return sampleNeighbor(scene, p, scene.loadReservoirInitial(p).seed);
    default: return scene.loadTemporalNeighbor(p);
    }
}

// Partner of p in reuse texture t, randomly flipped, transposed and offset every frame (Sec. 3.2)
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

#endif

#ifdef FK_RESTIR
public func shift<S: IScene>(scene: S, dom: Domain, r: Reservoir) -> Shift {
    var sel: Selection = emptySelection();
    if (r.w <= 0.0f) {
        return Shift(float3(0.0f), 0.0f);
    }
    return walk(scene, dom, r, true, 0.0f, sel);
}

#ifdef FK_RESTIR_PASSES
// The passes' walk, on cuda one callable of the consumer's in place of a copy per pass
func passWalk<S: IScene>(scene: S, dom: Domain, r: Reservoir, replay: bool, scale: float, inout sel: Selection)
    -> Shift {
    __target_switch {
    case cuda: case cpp: return scene.walkCallable(dom, r, replay, scale, sel);
    default: return walk(scene, dom, r, replay, scale, sel);
    }
}
func passShift<S: IScene>(scene: S, dom: Domain, r: Reservoir) -> Shift {
    var sel: Selection = emptySelection();
    if (r.w <= 0.0f) {
        return Shift(float3(0.0f), 0.0f);
    }
    return passWalk(scene, dom, r, true, 0.0f, sel);
}
#endif

// Shifting into an identical domain is the identity
public func sameDomain(a: Domain, b: Domain) -> bool {
    return all(a.x0 == b.x0) && a.hit.instance_index == b.hit.instance_index && a.hit.triangle_index == b.hit.triangle_index && all(a.hit.uv == b.hit.uv);
}
#endif

#ifdef FK_RESTIR_PASSES
// On cuda the consumer's own Reservoir, empty by value initialization
[ForceInline] ShiftJob emptyShiftJob() {
    __target_switch {
    case cuda: __intrinsic_asm "ShiftJob{}";
    default: return {};
    }
}

// Temporal round job t of p: previous sample into its current domain (t = 0), current into its previous (t = 1);
// none in an unchanged view, where both keep their domains, or off the image
public func temporalJob<S: IScene>(scene: S, p: int2, q: int2, t: uint, inout job: ShiftJob, target: bool) -> bool {
    if (t > 1u || any(p >= int2(scene.renderSize())) || scene.sceneUnchanged() || q.x < 0) {
        return false;
    }
    if (t == 0u) {
        // Count and prepass, target false, read the 16-byte header alone and trace no target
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
    // Without previous scenes the same domain is the identity
    var own: Domain = {};
    return job.r.w > 0.0f && (scene.previousScenes()
        || !(scene.storedDomainInitial(p, job.r.seed, own) && sameDomain(job.dom, own)));
}
// Shift t of p's temporal round with its neighbour q, zero where it has no job: job 1 into the previous frame's scene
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

// Spatial round job t of p: its sample into the domain of partner t
public func spatialJob<S: IScene>(scene: S, p: int2, t: uint, inout job: ShiftJob
    AT_FCPT(, target: bool)
    ) -> bool {
    if (t > 2u || any(p >= int2(scene.renderSize()))) {
        return false;
    }
#ifdef FK_FCPT_WALK
    let head: uint4 = scene.reservoirTemporal(p, 0u);
    let q: int2 = partner(scene, p, t);
    // Count and prepass, target false, judge the partner by the image alone
    if (!target) {
        job.r.path = head.y;
        job.r.w = asfloat(head.z);
        return job.r.w > 0.0f && all(q >= int2(0)) && all(q < int2(scene.renderSize()));
    }
    if (!(asfloat(head.z) > 0.0f) || !scene.storedDomainTemporal(q, head.x, job.dom)) {
        return false;
    }
    job.r = scene.loadReservoirTemporal(p);
    return true;
#else
    job.r = scene.loadReservoirTemporal(p);
    return job.r.w > 0.0f && scene.storedDomainTemporal(partner(scene, p, t), job.r.seed, job.dom);
#endif
}

// Compaction bin of shifting r: reconnection type, with environment next event estimation apart from light sampling, and replay depth
func shiftBinPath(path: uint) -> uint {
    let rc: uint = extractBits(path, PATH_RC, 2u);
    let kind: uint = select(rc, 4u, rc == RC_LIGHT && extractBits(path, PATH_TYPE, 3u) == END_SKY);
    let depth: uint = select(extractBits(path, PATH_K, 5u), extractBits(path, PATH_END, 5u) + 1u, rc == RC_NONE);
    return kind * SHIFT_DEPTHS + clamp(depth, 1u, SHIFT_DEPTHS) - 1u;
}

public func shiftBin(r: Reservoir) -> uint { return shiftBinPath(r.path); }

// Bins of the jobs of p, SHIFT_BINS for shifts without work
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
#ifdef FK_FCPT_WALK
    let size: int2 = int2(scene.renderSize());
    if (any(p >= size)) {
        return bins;
    }
    let head: uint4 = scene.reservoirTemporal(p, 0u);
    if (!(asfloat(head.z) > 0.0f)) {
        return bins;
    }
    let bin: uint = shiftBinPath(head.y);
    let n: uint = min(scene.restirNeighbours(), 3u);
    for (var t: uint = 0u; t < n; t++) {
        let q: int2 = partner(scene, p, t);
        if (all(q >= int2(0)) && all(q < size)) {
            bins[t] = bin;
        }
    }
#else
    for (var t: uint = 0u; t < scene.restirNeighbours(); t++) {
        var job: ShiftJob = emptyShiftJob();
        if (spatialJob(scene, p, t, job)) {
            bins[t] = shiftBin(job.r);
        }
    }
#endif
    return bins;
}
#endif

#ifdef FK_RESTIR_PASSES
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

// Count the jobs of the workgroup per bin
public func countShifts<S: IScene>(scene: S, bins: uint[3], local_invocation_index: uint) {
    __target_switch {
    case cpp:
        for (var t: uint = 0u; t < 3u; t++) {
            if (bins[t] < SHIFT_BINS) {
                scene.queueCountAdd(bins[t], 1u);
            }
        }
    default:
        zeroBins(local_invocation_index);
        for (var t: uint = 0u; t < 3u; t++) {
            if (bins[t] < SHIFT_BINS) {
                bin_jobs[bins[t]].add(1u);
            }
        }
        GroupMemoryBarrierWithGroupSync();
        if (local_invocation_index < SHIFT_BINS) {
            let jobs: uint = bin_jobs[local_invocation_index].load();
            if (jobs > 0u) {
                scene.queueCountAdd(local_invocation_index, jobs);
            }
        }
    }
}

// Write the jobs of the workgroup bin by bin into the queue and the size of the indirect dispatch running them
public func queueShifts<S: IScene>(scene: S, p: int2, bins: uint[3], global_invocation_id: uint3, local_invocation_index: uint) {
    __target_switch {
    case cpp:
        for (var t: uint = 0u; t < 3u; t++) {
            if (bins[t] < SHIFT_BINS) {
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
            if (bins[t] < SHIFT_BINS) {
                slots[t] = bin_jobs[bins[t]].add(1u);
            }
        }
        GroupMemoryBarrierWithGroupSync();
        if (local_invocation_index < SHIFT_BINS) {
            let jobs: uint = bin_jobs[local_invocation_index].load();
            if (jobs > 0u) {
                var start: uint = 0u;
                for (var bin: uint = 0u; bin < local_invocation_index; bin++) {
                    start += scene.queueCountLoad(bin);
                }
                bin_offsets[local_invocation_index] = start + scene.queueCursorAdd(local_invocation_index, jobs);
            }
        }
        GroupMemoryBarrierWithGroupSync();
        for (var t: uint = 0u; t < 3u; t++) {
            if (bins[t] < SHIFT_BINS) {
                scene.queueJobStore(bin_offsets[bins[t]] + slots[t], uint(p.x) | (uint(p.y) << 14u) | (t << 28u));
            }
        }
    }
    if (all(global_invocation_id.xy == uint2(0u))) {
        var groups: uint = 0u;
        for (var bin: uint = 0u; bin < SHIFT_BINS; bin++) {
            groups += (scene.queueCountLoad(bin) + 63u) / 64u;
        }
        scene.queueDispatchStore(min(groups, 65535u), (groups + 65534u) / 65535u, 1u);
    }
}

// Queued job of an invocation of the indirect shift passes, UINT_MAX for none. Every workgroup works on a single bin.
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
#endif

#ifdef FK_RESTIR_PASSES
// The domain of the path of seed at p, on wgsl the pixel's own, dom as given
func seedDomain<S: IScene>(scene: S, p: int2, seed: uint, inout dom: Domain) -> bool {
    __target_switch {
    case wgsl: return true;
    default: return scene.storedDomainInitial(p, seed, dom);
    }
}

#ifdef FK_REGEN
// The path of p's sample k: its seed and wavelength stratum in r, its domain the seed's, from p's dom; false where it
// misses, the world it sees at the paths' share added to seen
func beginPath<S: IScene>(scene: S, p: int2, pixel: uint, k: uint, dom: Domain, scale: float, out r: Reservoir,
    out path: Domain, inout seen: float3) -> bool {
    r = emptyReservoir();
    r.seed = noiseOrigin(uint2(p), k);
    r.path = insertBits(insertBits(0u, 1u, PATH_STRATIFIED, 1u), wavelengthStratum(pixel, k), PATH_STRATUM, 7u);
    path = dom;
    if (seedDomain(scene, p, r.seed, path)) {
        return true;
    }
    seen += scene.missed(p, path, scale);
    return false;
}

// Whether a walk takes the next path where its path ends: its paths' contributions summed, one per pixel
func regenerating<S: IScene>(scene: S, sums: bool) -> bool {
    return sums && scene.regenerates() && scene.samples() == 1u;
}

// The colour of sel's item, its random state summing, seen and its glow added as restir_initial adds a pixel's, stored
// and sel emptied; then the next item that begins a path, r and path its, false where none is left. An item outside
// the image stores w 0, none
func nextPath<S: IScene>(scene: S, inout sel: Selection, scale: float, seen: float3, out r: Reservoir,
    out path: Domain) -> bool {
    r = emptyReservoir();
    path = {};
    var color: float3 = seen;
    var w: float = 1.0f;
    for (;;) {
        color += sel.glow / float(scene.samples());
        scene.storePathColor(sel.random_state, float4(color + sel.color, w));
        sel.color = float3(0.0f);
        sel.glow = float3(0.0f);
        color = float3(0.0f);
        sel.random_state = scene.takeItem();
        if (sel.random_state == UINT_MAX) {
            return false;
        }
        let size: uint2 = scene.renderSize();
        let pixel: uint = sel.random_state % (size.x * size.y);
        let p: int2 = int2(int(pixel % size.x), int(pixel / size.x));
        var dom: Domain = {};
        w = select(0.0f, 1.0f, scene.currentDomain(p, dom));
        // The item's sample k of the pixel, as restir_initial's of frame + sample at one path per pixel
        let k: uint = scene.frame() + sel.random_state / (size.x * size.y);
        if (w > 0.0f && beginPath(scene, p, pixel, k, dom, scale, r, path, color)) {
            return true;
        }
    }
    return false;
}

#endif
// Initial candidates of p, each path from the domain of its own seed
public func restir_initial<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) {
        scene.storeReservoirInitial(p, emptyReservoir(), dom.hit);
        return;
    }
    let pixel: uint = global_invocation_id.x + scene.renderSize().x * global_invocation_id.y;
    let pixel_seed: uint = stream(hash(scene.frame()), pixel);
    var initial: Selection = emptySelection();
    initial.random_state = stream(pixel_seed, STREAM_SELECT);
    initial.sums = !scene.restirUsed();
    initial.clamps = float2(scene.clampDirect(), scene.clampIndirect()) / float(scene.samples());
    // Seed of a selection of nothing, the first path's
    initial.r.seed = stream(pixel_seed, 0u);
    // The pixel's own hit where the selection holds no path
    var hit: Hit = dom.hit;
    let scale: float = 1.0f / float(scene.samples());
    // The colour of the paths that miss, summed here and added with the rest once
    var seen: float3 = float3(0.0f);
    for (var i: uint = 0u; i < scene.samples(); i++) {
        var r: Reservoir = emptyReservoir();
        let k: uint = scene.frame() * scene.samples() + i;
        r.seed = noiseOrigin(global_invocation_id.xy, k);
        r.path = insertBits(insertBits(0u, 1u, PATH_STRATIFIED, 1u), wavelengthStratum(pixel, k),
            PATH_STRATUM, 7u);
        var path: Domain = dom;
        if (!seedDomain(scene, p, r.seed, path)) {
            seen += scene.missed(p, path, scale);
            continue;
        }
        passWalk(scene, path, r, false, scale, initial);
        // Hit of the path the selection holds
        if (initial.r.seed == r.seed) {
            hit = path.hit;
        }
    }
    // The camera medium's glow at the paths' share, the walks having summed it unscaled
    seen += initial.glow / float(scene.samples());
    scene.addColor(p, float4(select(seen, seen + initial.color, initial.sums), 1.0f));
#ifdef FK_REGEN
    scene.storeReservoirInitial(p, finalize(initial, 1.0f), hit);
}

// The initial pass of a regenerating launch, as restir_initial's at one path per pixel: p's path is item pixel's, its
// walk storing each path's colour and taking the next item where one ends; summing, the selection's random state,
// unused, holds the item walked. An item outside the image stores none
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
    initial.clamps = float2(scene.clampDirect(), scene.clampIndirect()) / float(scene.samples());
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
    if (begun || nextPath(scene, initial, scale, seen, r, path)) {
        __target_switch {
        case cuda: case cpp: scene.walkRegenCallable(path, r, scale, initial); break;
        default: walkPaths<S, true>(scene, path, r, false, scale, initial);
        }
    }
#endif
    scene.storeReservoirInitial(p, finalize(initial, 1.0f), hit);
}

// Temporal reuse with the shifts of the temporal round
public func restir_temporal<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) {
        scene.storeReservoirTemporal(p, emptyReservoir(), dom.hit);
        return;
    }
    var r: Reservoir = scene.loadReservoirInitial(p);
    // Neighbour of r's sample: its own pixel in an unchanged view, the count pass's on a queued round, else found here
    let queued: bool = scene.temporalQueued();
    var q: int2;
    if (scene.sceneUnchanged() || !queued) q = sampleNeighbor(scene, p, r.seed);
    else q = storedNeighbor(scene, p);
    if (q.x >= 0) {
        let temporal: Reservoir = scene.loadReservoirPrevious(q);
        // Temporal confidence cap (Sec. 5), optionally lowered where the previous frame duplicated samples, biased
        var c_t: float = min(temporal.c, RESTIR_CAP);
        if (scene.restirDecorrelation() == 1u) {
            let duplicated: float = asfloat(scene.duplication(q).x);
            c_t = min(temporal.c, interpolate(RESTIR_CAP, RESTIR_CAP_MIN, pow(duplicated, RESTIR_DUPLICATION_ALPHA)));
        }
        // Both samples keep their domains in an unchanged view; else the shifts the round ran, zero where none ran,
        // from its queue's slots or made here
        let unchanged: bool = scene.sceneUnchanged();
        var to_current: float4 = float4(temporal.f, 1.0f);
        if (!unchanged && queued) {
            to_current = asfloat(scene.temporalShift(p, 0u));
        } else if (!unchanged && !queued) {
            // WGSL always queues temporal shifts; leaving the dead call out keeps walk out of restir_temporal's pipeline
            __target_switch {
            case wgsl: break;
            default:
                let shifted: Shift = temporalShiftAt(scene, p, q, 0u);
                to_current = float4(shifted.f, shifted.jac);
            }
        }
        var own: Domain = {};
        let previous_identity: bool = unchanged || (!scene.previousScenes() && r.w > 0.0f
            && scene.storedDomainInitial(p, r.seed, own) && sameDomain(scene.previousDomain(q, r.seed), own));
        var to_previous: float4 = float4(r.f, 1.0f);
        if (!previous_identity && queued) {
            to_previous = asfloat(scene.temporalShift(p, 1u));
        } else if (!previous_identity && !queued) {
            __target_switch {
            case wgsl: break;
            default:
                let shifted: Shift = temporalShiftAt(scene, p, q, 1u);
                to_previous = float4(shifted.f, shifted.jac);
            }
        }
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
#endif

#ifdef FK_RESTIR_PASSES
// The temporal round of the shift queue
public func restir_temporal_count<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    // The neighbour once per pixel and frame, which the round's later passes load; none to store unchanged, nor on
    // wgsl, whose passes find it again
    let p: int2 = int2(global_invocation_id.xy);
    __target_switch {
    case wgsl: break;
    default:
        if (!scene.sceneUnchanged() && all(p < int2(scene.renderSize()))) {
            scene.storeTemporalNeighbor(p, sampleNeighbor(scene, p, scene.loadReservoirInitial(p).seed));
        }
    }
    countShifts(scene, temporalBins(scene, int2(global_invocation_id.xy)), local_invocation_index);
}

public func restir_temporal_prepass<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    let p: int2 = int2(global_invocation_id.xy);
    let bins: uint[3] = temporalBins(scene, p);
    for (var t: uint = 0u; t < 2u; t++) {
        if (bins[t] == SHIFT_BINS) {
            scene.storeTemporalShift(p, t, uint4(0u));
        }
    }
    queueShifts(scene, p, bins, global_invocation_id, local_invocation_index);
}

public func restir_temporal_shift<S: IScene>(scene: S, workgroup_id: uint3, local_invocation_index: uint) {
    let job: uint = queuedShift(scene, workgroup_id, local_invocation_index);
    if (job != UINT_MAX) {
        let p: int2 = int2(uint2(job, job >> 14u) & uint2(16383u));
        // No shift where the target is missing; job 1 shifts into the previous frame's scene
        let shifted: Shift = temporalShiftAt(scene, p, storedNeighbor(scene, p), job >> 28u);
        scene.storeTemporalShift(p, job >> 28u, uint4(asuint(shifted.f), asuint(shifted.jac)));
    }
}

// The spatial round of the shift queue, every pixel's sample to its partners of all reuse textures
public func restir_count<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    countShifts(scene, spatialBins(scene, int2(global_invocation_id.xy)), local_invocation_index);
}

public func restir_prepass<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    let p: int2 = int2(global_invocation_id.xy);
    let bins: uint[3] = spatialBins(scene, p);
    for (var t: uint = 0u; t < 3u; t++) {
        if (bins[t] == SHIFT_BINS) {
            scene.storeShiftData(p, t, uint4(0u));
        }
    }
    queueShifts(scene, p, bins, global_invocation_id, local_invocation_index);
}

public func restir_shift<S: IScene>(scene: S, workgroup_id: uint3, local_invocation_index: uint) {
    let job: uint = queuedShift(scene, workgroup_id, local_invocation_index);
    if (job != UINT_MAX) {
        let p: int2 = int2(uint2(job, job >> 14u) & uint2(16383u));
        var shift_job: ShiftJob = emptyShiftJob();
#ifdef FK_FCPT_WALK
        // No shift where the partner's domain is missing
        var shifted: Shift = Shift(float3(0.0f), 0.0f);
        if (spatialJob(scene, p, job >> 28u, shift_job, true)) {
            shifted = passShift(scene, shift_job.dom, shift_job.r);
        }
#else
        spatialJob(scene, p, job >> 28u, shift_job);
        let shifted: Shift = shift(scene, shift_job.dom, shift_job.r);
#endif
        scene.storeShiftData(p, job >> 28u, uint4(asuint(shifted.f), asuint(shifted.jac)));
    }
}
#endif

#ifdef FK_RESTIR_PASSES
// Paired spatial reuse with pairwise MIS (Sec. 3) and shading with vector-valued weights (Sec. 6.3)
public func restir_spatial<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) {
        scene.storeReservoirPrevious(p, emptyReservoir(), dom.hit);
#ifndef FK_FCPT_WALK
        let screen_space: float2 = float2(global_invocation_id.xy) / float2(scene.renderSize().xy) * float2(2.0f, -2.0f) + float2(-1.0f, 1.0f);
        // If there is no triangle render ambient color
        scene.storeColor(p, 0u, float4(environment(scene, normalize(mul(float3(screen_space, 1.0f), scene.invViewMatrix()))), 1.0f));
        if (scene.isTemporal() == 1u) {
            scene.storeColor(p, 1u, float4(0.0f));
        }
#endif
        return;
    }
    let r: Reservoir = scene.loadReservoirTemporal(p);
    var count: float = 0.0f;
    var c_sum: float = r.c;
    // Each neighbour's partner and whether it has a domain, once for both loops; partner() takes t < 3
    var partners: int2[3];
    var c_n: float[3];
    var domains: uint = 0u;
    for (var t: uint = 0u; t < scene.restirNeighbours(); t++) {
        let q: int2 = partner(scene, p, t);
        partners[t] = q;
        var neighbor: Domain = {};
        if (scene.currentDomain(q, neighbor)) {
            domains |= 1u << t;
            count += 1.0f;
            c_n[t] = asfloat(scene.reservoirTemporal(q, 0u).w);
            c_sum += c_n[t];
        }
    }
    // Confidence of the current pixel is split evenly across the pairs
    let c_pair: float = r.c / max(count, 1.0f);
    let p_c: float = resamplingTarget(r.f);
    var canonical_mis: float = select(0.0f, 1.0f, count == 0.0f);
    var sel: Selection = emptySelection();
    sel.random_state = stream(stream(hash(scene.frame()), global_invocation_id.x + scene.renderSize().x * global_invocation_id.y), STREAM_SELECT + 2u);
    sel.clamps = float2(scene.clampDirect(), scene.clampIndirect());
    for (var t: uint = 0u; t < scene.restirNeighbours(); t++) {
        let q: int2 = partners[t];
        if ((domains >> t & 1u) != 0u) {
            let share: float = (c_n[t] + c_pair) / c_sum;  // Pair's share of all confidence (Sec. 3.2)
            if (p_c > 0.0f) {
                let to_there: float4 = asfloat(scene.shiftData(p, t));
                // Pairwise MIS weight of the canonical sample, g_there its target shifted to the neighbor
                canonical_mis += share * c_pair * p_c / (c_pair * p_c + c_n[t] * resamplingTarget(to_there.xyz));
            }
            let to_here: float4 = asfloat(scene.shiftData(q, t));
            if (any(to_here.xyz != float3(0.0f)) && c_n[t] > 0.0f) {
                let neighbor: Reservoir = scene.loadReservoirTemporal(q);
                // Pairwise MIS weight of the neighbor's sample, g_here its target shifted to the current pixel
                let p_n: float = resamplingTarget(neighbor.f);
                offerShifted(sel, neighbor, Shift(to_here.xyz, to_here.w),
                    share * c_n[t] * p_n / (c_n[t] * p_n + c_pair * resamplingTarget(to_here.xyz)));
            }
        }
    }
    offerShifted(sel, r, Shift(r.f, 1.0f), canonical_mis);
    scene.storeReservoirPrevious(p, finalize(sel, c_sum), dom.hit);
    scene.storePreviousLayer(p, 5u, uint4(asuint(dom.hit.uv), 0u, 0u));
#ifdef FK_FCPT_WALK
    // Unclamped, the primary hit's emission added by the walk
    scene.addColor(p, float4(sel.color, 0.0f));
#else
    let primary: Surface = scene.surfaceAt(dom.hit, dom.x1, sel.random_state);
    let emission: float3 = select(primary.material.emissive * max(sign(dot(normalize(dom.x0 - dom.x1), primary.smooth_n)), 0.0f), float3(0.0f), primary.skip);
    // Clamp color to 16 bit float
    let final_color: float3 = clamp(sel.color + emission, float3(-65519.0f), float3(65519.0f));
    scene.storeColor(p, 0u, float4(final_color, 1.0f));
    if (scene.isTemporal() == 1u) {
        scene.storeColor(p, 1u, float4(dom.x1, float(dom.hit.instance_index)));
    }
#endif
}
#endif

#ifdef FK_RESTIR_PASSES
groupshared uint duplication_seeds[576];

// Seed of last frame's reservoir at q, 0 for none or outside the image
uint previousSeed<S: IScene>(S scene, int2 q) {
    var seed: uint = 0u;
    if (all(q >= int2(0)) && all(q < int2(scene.renderSize()))) {
        let l0: uint4 = scene.reservoirPrevious(q, 0u);
        seed = select(0u, l0.x, asfloat(l0.z) > 0.0f);
    }
    return seed;
}

// Fraction of the 17 x 17 neighborhood sharing each pixel's sample (Sec. 5)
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
// The regenerating walk and initial pass where FK_REGEN asks for them, alone where FK_REGEN_ALONE does: a consumer's
// module of its own, which leaves every other module's code where it was
#ifndef FK_REGEN_ALONE
[CudaDeviceExport] public func walk_hook(dom: Domain, r: Reservoir, replay: bool, scale: float, inout sel: Selection) -> Shift {
    HookScene scene;
    return walk(scene, dom, r, replay, scale, sel);
}
#endif
#ifdef FK_REGEN
[CudaDeviceExport] public func walk_regen_hook(dom: Domain, r: Reservoir, scale: float, inout sel: Selection) -> Shift {
    HookScene scene;
    return walkPaths<HookScene, true>(scene, dom, r, false, scale, sel);
}
[CudaDeviceExport] public func restir_initial_regen_hook(global_invocation_id: uint3) {
    HookScene scene;
    restir_initial_regen(scene, global_invocation_id);
}
#endif
#if defined(FK_RESTIR_PASSES) && !defined(FK_REGEN_ALONE)
[CudaDeviceExport] public func restir_initial_hook(global_invocation_id: uint3) { HookScene scene; restir_initial(scene, global_invocation_id); }
[CudaDeviceExport] public func restir_temporal_hook(global_invocation_id: uint3) { HookScene scene; restir_temporal(scene, global_invocation_id); }
[CudaDeviceExport] public func restir_temporal_shift_hook(workgroup_id: uint3, local_invocation_index: uint) {
    HookScene scene;
    restir_temporal_shift(scene, workgroup_id, local_invocation_index);
}
[CudaDeviceExport] public func restir_shift_hook(workgroup_id: uint3, local_invocation_index: uint) {
    HookScene scene;
    restir_shift(scene, workgroup_id, local_invocation_index);
}
[CudaDeviceExport] public func restir_spatial_hook(global_invocation_id: uint3) {
    HookScene scene;
    restir_spatial(scene, global_invocation_id);
}
#endif
#endif
// The passes sharing a workgroup's memory; on cuda beside raygens (FK_RAYGEN_PASSES) none, a consumer's own kernels
// of 8 x 8 threads (FK_PASS_KERNELS) the spatial round's and the duplication map, its temporal round unqueued
#if defined(FK_RESTIR_PASSES) && !defined(FK_RAYGEN_PASSES)
#ifndef FK_PASS_KERNELS
[CudaDeviceExport] public func restir_temporal_count_hook(global_invocation_id: uint3, local_invocation_index: uint) {
    HookScene scene;
    restir_temporal_count(scene, global_invocation_id, local_invocation_index);
}
[CudaDeviceExport] public func restir_temporal_prepass_hook(global_invocation_id: uint3, local_invocation_index: uint) {
    HookScene scene;
    restir_temporal_prepass(scene, global_invocation_id, local_invocation_index);
}
#endif
[CudaDeviceExport] public func restir_count_hook(global_invocation_id: uint3, local_invocation_index: uint) {
    HookScene scene;
    restir_count(scene, global_invocation_id, local_invocation_index);
}
[CudaDeviceExport] public func restir_prepass_hook(global_invocation_id: uint3, local_invocation_index: uint) {
    HookScene scene;
    restir_prepass(scene, global_invocation_id, local_invocation_index);
}
[CudaDeviceExport] public func restir_duplicates_hook(global_invocation_id: uint3, local_invocation_id: uint3, local_invocation_index: uint) {
    HookScene scene;
    restir_duplicates(scene, global_invocation_id, local_invocation_id, local_invocation_index);
}
#endif
#endif
