implementing pathtracer;

// FK's select(f, t, cond) for the types bsdf.slang and noise.slang give it none, within the walk alone
[ForceInline] int3 select(int3 f, int3 t, bool3 cond) { return select(cond, t, f); }
[ForceInline] bool select(bool f, bool t, bool cond) { return select<bool>(cond, t, f); }


// A struct a function only reads, on CUDA by its address: by value every call copied it into a local of its own, which stays in the
// caller's frame whether or not a scene ever takes that call
#ifdef FK_HELD
#define HELD __constref
#define HELD_SURF __constref
#ifdef FK_BDPT
#define HELD_WGSL_SURF __constref
#else
#define HELD_WGSL_SURF
#endif
#else
#define HELD
#ifndef FK_BDPT
#define HELD_SURF inout
#ifndef FK_NOISE_LINKED
#define HELD_WGSL_SURF inout
#else
#define HELD_WGSL_SURF
#endif
#else
#define HELD_SURF
#define HELD_WGSL_SURF
#endif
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
// Of a stored path 2 bits past dispersive glass: 1 of one wavelength at x_k, 2 of none there, 3 of one past x_k alone
public static const uint PATH_SPECTRAL = 23u;
// Of a sample's part of one wavelength (DISPERSION_EVERY), which no reservoir holds: its n 1, else DISPERSION_EVERY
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
// The asymmetry that marks a medium of subsurface scattering, isotropic to phaseHG and samplePhase, 2^-11. Its steps and
// the turns at its own face are no bounce to any limit, as light that entered is one event; ended past SUBSURFACE_MOST
public static const float PHASE_SUBSURFACE = 0.00048828125f;
static const uint SUBSURFACE_MOST = 1u << 20u;
// Approximation: its mean free path l doubles every so many vertices until the next face, so that a body of size / l = N
// takes some SUBSURFACE_DOUBLING * log2(N / 64) steps, not N^2. Light k steps on keeps a^k at albedo a, r^2 = 2 k l^2 away
// => at 2 l it is there after k / 4 steps, and a^k = (a^4)^(k / 4): the albedo becomes a^4
static const uint SUBSURFACE_DOUBLING = 4096u;
static const uint MANIFOLD_MAX_ITER = 20u;
// Of a chain through thin glass, whose light its first steps find: beside no limit panes have 1.2 to 3 times the
// variance, and a jellyfish's bell and glass shards, which find little, take a fifth and four fifths of the steps
static const uint MANIFOLD_THIN_ITER = 6u;
// Past M = MANIFOLD_SURE_TRIALS: P(R_t) = M (M - 1) / (t (t - 1)), at most 2 M trials expected
static const uint MANIFOLD_SURE_TRIALS = 1024u;
// Trials past the first of a solve whose light a path may meet: it finds the solution of chance p a trial again within
// them, or a path does: sum_{t=0..T} p (1 - p)^t + (1 - p)^(T + 1) = 1 (manifoldAgain). Few, as one launch
// waits for a whole path of solves; where solutions are rarer more would bring more noise than paths alone
static const uint MANIFOLD_TRIALS = 8u;
// |det dC/dA| down to which a solution counts, SMS's and a path's alike: at a fold its light has no bound
static const float MANIFOLD_FOLD = 1e-20f;
// Each find knows its place up to w_i = MANIFOLD_NOISE r_i (k |dp_i/dC| / path_i + 1) by C's rounding e and p_i's own, and
// the step left; path_i = sum_{j<=i} |p_j - p_j-1|, r_i = |p_i| + |dp/du| + |dp/dv| >= |corners|. The same solution: one sign
// of det J and |p_i - p_i*| < 2 (w_i + w_i*). Taken where w changes det J, by its change over the last step, by at most
// MANIFOLD_APART = 1 / 2 of it: at a fold s away, C = (t^2 - s^2) / 2, J = s, w = e / s, that is s^2 / 2 >= e, where C goes
// farther past 0 than it rounds: there is a solution, and the next one of its sign lies beyond the fold and its partner,
// 2 s = 4 w off or more. Any other place may have none; trials and solver refuse it alike, and paths bring it whole
static const float MANIFOLD_NOISE = 2.3841858e-7f;
static const float MANIFOLD_APART = 0.5f;
// The step left changes det J, the light's inverse, by no more than this share; one that leads out of its facet is taken
// first, as the next one has a det J of its own. Or C falls no further
static const float MANIFOLD_SETTLED = 9.765625e-4f;
static const float MANIFOLD_ULPS = 9.5367432e-7f;
// 2^-20, a ray's ends off a face (offFace)
static const float FACE_ROUNDING = 9.5367432e-7f;
// Pivot stepped while |det| > MANIFOLD_CONDITION |col_1| |col_2|
static const float MANIFOLD_CONDITION = 1e-6f;
// Sun spheres of at least this radius are sampled over their visible cone as distant lights (matching BDPT_SUN)
static const float MANIFOLD_SUN = 1.0e4f;
// BSDF slot masks: diffuse {3, 4} beside 0, which is a metal's glossy, transmission {1}, reflection {2}, coat {5}
static const uint4 MANIFOLD_SLOTS = uint4(24u, 2u, 4u, 32u);
// SMS at an unmixed x: its diffuse slots, else roughness >= MANIFOLD_ROUGH
static const float MANIFOLD_ROUGH = 0.1f;
// Least probability SMS runs at a vertex, the rest of it by the path's throughput
static const float MANIFOLD_SHARE = 0.25f;
static const float MANIFOLD_EPS = 1e-5f;
// Of manifold_state: the ray was aimed at the sun, and refracted alone since (samplePhaseAimed, sampleAimLobe)
static const uint AIMED = 32u;
// Casters per chain: k <= MANIFOLD_CHAIN
static const uint MANIFOLD_CHAIN = 6u;

// No lobe: camera rays
public static const uint LOBE_NONE = 3u;
// The kind of a ray no bounce sent off, the camera's, beside bounceKind's
public static const uint KIND_CAMERA = 30u;
// No path's ray, but one that needs meet what shadow rays pass otherwise than paths alone (shadowless)
public static const uint KIND_PASSING = 36u;
// Bit 31 tags a homogeneous medium key carried for shadow rays alone, never tracked as varying
public static const uint FILL_HOMOG = 0x80000000u;

// Dispersion apart: a path keeps its three colors, F, through glass of its d line's index, and the light's parting is
// added on the same random numbers s, P_l the path at wavelength l's indices and P_d the one at the d line's, F(l) the
// light at l of three colors (upsample). Tints and media are the scene's colors on every path, l chooses indices alone:
// F(s) = F(P_d) + n ((w(l) / p(l)) F(P_l)(l) - (w(l) / p(l)) F(P_d)(l)), n = DISPERSION_EVERY at every nth sample of a
// pixel, else 0; what P_d takes off is told by its sum, P_l alone is one path more, at l from the camera on, so that what
// both gather before the glass is the same. E_l[w / p F(P_d)(l)] = F(P_d): unbiased for any n(s) not of l. The difference
// is small where the colors leave the glass side by side, as through a wall; where they part by more than
// DISPERSION_APART, the angle between the d and the F line, P_d ends there and n = 1, so that nothing but P_l lights what
// lies past.
// A host may keep a second sum (partsApart): the parting, P_l less P_d, of n = 1 at turns of its own choosing goes there and
// the sample's three colours, F(P_d), whole to the first, the picture being sum / N + parting / K for K turns in N samples.
// Its mean is E[F(P_d)] + E[P_l - P_d] for every N and K >= 1, as the turns hang on no light, where n = 4 at every fourth
// sample of a pixel is right over four samples alone. Light whose path ends at n = 1 anyway stays in the first.
// A path that meets the glass after x_k takes w(l) / p(l) F(P_l)(l) there for all its light, without parts: as unbiased, for
// which way it goes hangs on what they share, and one path, not up to three. Past a scattering in a volume or a diffuse
// bounce P_d never ends for its colors' parting: what they light there is blurred, and P_l alone left red, green and blue
// specks all over a dark sea floor lit through bottles.
// Regenerating, a host may foresee from a pixel's earlier samples (foresees) that P_d would end there: the path then takes l
// at its first dispersive facet, before any diffuse or volume bounce, and walks as P_l alone, no path thrown away. As
// unbiased where that hangs on earlier samples only and holds for a turn and all the samples it stands for, turns weighing
// as many as they stand for: such a turn's parting is 0, its samples' light whole, and any mix of the two kinds is right.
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
// Maximum separation along a ray between a volume boundary and a surface sharing its plane
static const float COPLANAR_EPS = 1e-4f;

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
    // The mesh's smooth normal before a bump or normal map, on geometry_n's side: 0 without one; and the height at which
    // the view meets its groove (reliefMet), 0 without, below 0 where the ray drawn there is known to leave it at once
    __extern_cpp public float3 relief_n = float3(0.0f);
    __extern_cpp public float groove = 0.0f;
}

[ForceInline] func nonWgsl<T>(value: T, none: T) -> T { __target_switch { case wgsl: return none; default: return value; } }
[ForceInline] func reliefVal3(value: float3) -> float3 { __target_switch { case wgsl: return select(float3(0.0f), value, reliefFeature()); default: return value; } }
[ForceInline] func reliefVal1(value: float) -> float { __target_switch { case wgsl: return select(0.0f, value, reliefFeature()); default: return value; } }
#define SURFACE_FIELD(T, field, F, none) [ForceInline] func F(HELD surface: Surface) -> T { return nonWgsl(surface.field, none); }
SURFACE_FIELD(float, coverage, surfaceCoverage, 1.0f)
SURFACE_FIELD(bool, encloses, surfaceEncloses, false)
SURFACE_FIELD(Medium, volume, surfaceVolume, Medium())
SURFACE_FIELD(uint, fills, surfaceFills, UINT_MAX)
SURFACE_FIELD(float3, hair, surfaceHair, float3(0.0f))
SURFACE_FIELD(uint, closure_offset, surfaceClosureOffset, 0u)
SURFACE_FIELD(uint, closure_count, surfaceClosureRaw, 0u)
[ForceInline] func surfaceClosureCount(HELD surface: Surface) -> uint { return nonWgsl(surface.closure_count & ~CLOSURE_FLIP, 0u); }
[ForceInline] func surfaceFlipped(HELD surface: Surface) -> bool { return nonWgsl((surface.closure_count & CLOSURE_FLIP) != 0u, false); }
[ForceInline] func surfaceRelief(HELD surface: Surface) -> float3 { return reliefVal3(surface.relief_n); }
[ForceInline] func surfaceGroove(HELD surface: Surface) -> float { return reliefVal1(surface.groove); }
#ifndef FK_HELD
#define surfaceCoverage(s) nonWgsl((s).coverage, 1.0f)
#define surfaceEncloses(s) nonWgsl((s).encloses, false)
#define surfaceVolume(s) nonWgsl((s).volume, Medium())
#define surfaceFills(s) nonWgsl((s).fills, UINT_MAX)
#define surfaceHair(s) nonWgsl((s).hair, float3(0.0f))
#define surfaceClosureOffset(s) nonWgsl((s).closure_offset, 0u)
#define surfaceClosureRaw(s) nonWgsl((s).closure_count, 0u)
#define surfaceClosureCount(s) nonWgsl((s).closure_count & ~CLOSURE_FLIP, 0u)
#define surfaceFlipped(s) nonWgsl(((s).closure_count & CLOSURE_FLIP) != 0u, false)
#define surfaceRelief(s) reliefVal3((s).relief_n)
#define surfaceGroove(s) reliefVal1((s).groove)
#endif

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
// The ray went past a lamp since
public static const uint VERTEX_LAMPS = 32u;
// The ray passed a surface straight since, where shadow rays may pass one by (shadowlessUsed)
static const uint VERTEX_PASSED = 64u;
static const uint VERTEX_CLEAR = 128u;
// Beside the kinds hidden from a light sample: what the base's glass sends through a coat to the far side
static const uint HIDDEN_CLEAR = 1u << 16u;
// What stands before a light that shadow rays pass by: a bit for each kind of rays, by bounce / 6, whose paths meet it, to
// which the light sample then brings the light alone, or a glowing face of the light's own object, past which paths alone do
static const uint MET_KINDS = 15u;
static const uint MET_GLOW = 16u;
// Where objects are hidden from kinds of rays (veiledUsed): the kind of the ray that left the vertex, past this bit, and
// the lobe and the depth of the vertex's shadow rays, past these; origin and offset kept past a delta lobe too
static const uint VERTEX_KIND = 8u;
static const uint VERTEX_LOBE = 13u;
static const uint VERTEX_DEPTH = 17u;
__extern_cpp public struct NEEVertex {
    __extern_cpp public uint flags;
    __extern_cpp public float pdf;
    __extern_cpp public float3 origin;
    __extern_cpp public float3 smooth_n;
    // Its shadow rays start at origin + offset * smooth_n, offset negative through a translucent face
    __extern_cpp public float offset;
    public func has(flag: uint) -> bool { return (flags & flag) != 0u; }
    public func kind() -> uint { return select(extractBits(flags, VERTEX_KIND, 5u), KIND_CAMERA, has(VERTEX_VIEWED)); }
}

__extern_cpp public struct SkySample {
    __extern_cpp public float3 dir;
    __extern_cpp public float3 radiance;
    __extern_cpp public float3 color;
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

// Whether a surface or any active closure in a mix disperses light by wavelength
[ForceInline] func surfaceDispersive(HELD_SURF surface: Surface) -> bool {
    if (fullTarget() && surfaceClosureCount(surface) >= 2u) {
        let offset: uint = surfaceClosureOffset(surface);
        let count: uint = surfaceClosureCount(surface);
        var result: bool = false;
        for (var k: uint = 0u; k < count && !result; k++) {
            result = closureWeight(offset, k) > 0.0f && dispersive(closureMaterial(offset, k));
        }
        return result;
    }
    return dispersive(surface.material);
}

// A ray's lobe as a renderer reads it: LOBE_METAL and LOBE_TOON_GLOSSY a reflection
[ForceInline] func lobeRead(lobe: uint) -> uint {
    return select(lobe, LOBE_REFLECT, lobe == LOBE_METAL || lobe == LOBE_TOON_GLOSSY);
}
// Lobe the ray arriving at vertex b left by, LOBE_NONE for camera rays
func arrivalLobe(b: uint, prev_lobe: uint) -> uint {
    return select(LOBE_NONE, lobeRead(prev_lobe), b > 0u);
}
// The path tracer's limits of bounces by kind, the transparent's T - 1 (T = 0 as 1): it scatters at a vertex as the
// kinds of the lobes sampled at the vertices before it allow, the last scattering vertex, next to the light, by every
// lobe. A path's kinds labelling its vertices but the last scattering one, and its transparent passes on every edge but
// the last, the light's, are within the limits for every strategy sampling it or for none
[ForceInline] func bounceLimitsOf<S: IScene>(scene: S) -> uint {
    let limits: uint = scene.bounceLimits();
    return limits - select(0u, 1u << BOUNCE_TRANSPARENT, extractBits(limits, BOUNCE_TRANSPARENT, 5u) > 0u);
}
[ForceInline] func isWideLobe(lobe: uint) -> bool {
    return lobe == LOBE_DIFFUSE || lobe == LOBE_DIFFUSE_TRANSMISSION || lobe == LOBE_SHEEN_VELVET
        || lobe == LOBE_TOON || lobe == LOBE_TOON_GLOSSY || lobe == LOBE_METAL;
}
[ForceInline] func isMixed(HELD surface: Surface) -> bool { return fullTarget() && surfaceClosureCount(surface) >= 2u; }
[ForceInline] func isHairy<S: IScene>(scene: S, HELD surface: Surface) -> bool {
    return scene.hairUsed() && dot(surfaceHair(surface), surfaceHair(surface)) > 0.0f;
}
#ifndef FK_HELD
#define isMixed(s) (fullTarget() && surfaceClosureCount(s) >= 2u)
#define isHairy(scene, s) ((scene).hairUsed() && dot(surfaceHair(s), surfaceHair(s)) > 0.0f)
#endif

[ForceInline] func fillVarying(slot: uint) -> bool { return (slot & FILL_HOMOG) == 0u; }
[ForceInline] func anyFillVarying(filling: uint2) -> bool { return fillVarying(filling.x) || fillVarying(filling.y); }
[ForceInline] func fillingTracked<S: IScene>(scene: S) -> bool { return scene.varyingUsed() || scene.shadowlessUsed(); }

// A volume alone's face: the second slot alone, leaving into the volume alone around it
func mediumSides<S: IScene>(scene: S, HELD surface: Surface, n: float3, medium: Medium, filling: uint2, dir: float3,
    hit: Hit) -> MediumSides {
    var sides: MediumSides = MediumSides(medium, medium, uint4(filling, filling));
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
            if (fillingTracked(scene)) sides.fillings.z = scene.outsideFills(hit);
        }
    }
    return sides;
}
// The medium past a face the ray leaves along out_dir, arriving along in_dir: the side mediumSides gives it, as the path
// tracer switches media
[ForceInline] func crossMediumFace<S: IScene>(scene: S, HELD surface: Surface, raw_gn: float3, hit: Hit,
    in_dir: float3, front: bool, inout medium: Medium, inout filling: uint2) {
    if (!surfaceEncloses(surface)) return;
    let sides: MediumSides = mediumSides(scene, surface, raw_gn, medium, filling, in_dir, hit);
    if (front) { medium = sides.front; filling = sides.fillings.zw; }
    else { medium = sides.behind; filling = sides.fillings.xy; }
    if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
}

// Whether a surface bounds glass absorbing by its material: closed (encloses), as a pane built as one plane has no way through it
[ForceInline] func absorbsAt<S: IScene>(scene: S, transmission: float, encloses: bool) -> bool {
    return absorptiveUsed() && !scene.mediaUsed() && transmission > 0.0f && encloses;
}
[ForceInline] func absorbs<S: IScene>(scene: S, HELD surface: Surface) -> bool {
    return absorbsAt(scene, surface.material.transmission, surface.encloses);
}
#ifndef FK_HELD
#define absorbs(scene, s) absorbsAt(scene, (s).material.transmission, (s).encloses)
#endif
// Its extinction: beerLambert's sigma_a = -ln(absorption)
func glassExtinction(HELD material: Material) -> float3 {
    return - log(max(material.absorption, float3(BIAS)));
}

func shadowContext<S: IScene>(scene: S, HELD surface: Surface, turned: bool, extinction: float3, filling: uint2, dir: float3, depth: uint, lobe: uint, length: float, width: float, HELD own: Hit, fiber: bool) -> ShadowContext {
    var context: ShadowContext = ShadowContext(extinction, extinction, uint4(filling, filling), surface.geometry_n, depth, lobe, true, length, width, own, fiber);
    if (surfaceEncloses(surface)) {
        let sides: MediumSides = mediumSides(scene, surface, select(surface.geometry_n, - surface.geometry_n, turned),
            Medium(float3(0.0f), extinction, 0.0f), filling, dir, own);
        context.extinction_behind = select(sides.behind.extinction, sides.front.extinction, turned);
        context.extinction_front = select(sides.front.extinction, sides.behind.extinction, turned);
        context.fillings = select(turned, sides.fillings.zwxy, sides.fillings);
    }
    if (absorbs(scene, surface)) {
        context.extinction_behind = glassExtinction(surface.material);
        if (dot(dir, surface.geometry_n) > 0.0f) context.extinction_front = float3(0.0f);
    }
    return context;
}

// When a ray crossed a coplanar volume face right before this surface, shadow rays leaving back to the incoming
// side start in the medium before that crossing, while rays leaving to the far side keep the crossed medium
[ForceInline] func shadowCoplanar(inout context: ShadowContext, in_dir: float3, extinction: float3, filling: uint2) {
    if (dot(context.side, in_dir) < 0.0f) {
        context.extinction_front = extinction;
        context.fillings.zw = filling;
    } else {
        context.extinction_behind = extinction;
        context.fillings.xy = filling;
    }
}

// When a non-straight ray transmits across a non-enclosing surface before a coplanar volume boundary, probe
// perpendicular across the plane and cross enclosing faces within COPLANAR_EPS before the outgoing lift skips them
[ForceInline] func crossCoplanar<S: IScene>(scene: S, p: float3, raw_gn: float3, in_dir: float3, hit: Hit,
    inout medium: Medium, inout filling: uint2) -> bool {
    let step_dir: float3 = select(-raw_gn, raw_gn, dot(in_dir, raw_gn) > 0.0f);
    var probe: Ray = Ray(p - 0.5f * COPLANAR_EPS * step_dir, step_dir);
    var left: Hit = hit;
    var rem: float = COPLANAR_EPS;
    var crossed: bool = false;
    for (var i: uint = 0u; i < 4u && rem > 0.0f; i++) {
        let bh: Hit = scene.traverseInstanceBVH(probe, false, rem, false, left, false, KIND_CAMERA, 0.0f);
        if (bh.instance_index == UINT_MAX) break;
        let d: float = max(bh.distance, 0.0f);
        let from_p: float3 = probe.origin;
        probe.origin += d * step_dir;
        rem -= d;
        left = bh;
        if (bh.instance_index == hit.instance_index && bh.triangle_index == hit.triangle_index) continue;
        let bs: Surface = scene.surfaceAtPath(bh, from_p, 0u, 0.0f, 1u, LOBE_NONE, step_dir, float2(-1.0f));
        if (surfaceEncloses(bs) && abs(dot(bs.geometry_n, raw_gn)) > 0.999f) {
            crossMediumFace(scene, bs, bs.geometry_n, bh, step_dir, dot(step_dir, bs.geometry_n) > 0.0f, medium, filling);
            crossed = true;
        }
    }
    return crossed;
}

// Saved medium state across a straight-passed volume boundary for coplanar surfaces
struct CoplanarMedium {
    float3 n;
    Medium before;
    uint2 filling;
};
[ForceInline] func isCoplanar(c: CoplanarMedium, dist: float, raw_gn: float3) -> bool {
    return any(c.n != float3(0.0f)) && dist <= COPLANAR_EPS && abs(dot(raw_gn, c.n)) > 0.999f;
}
[ForceInline] func coplanarRecord(inout c: CoplanarMedium, coplanar: bool, medium: Medium, filling: uint2, raw_gn: float3) {
    if (!coplanar) { c.before = medium; c.filling = filling; }
    c.n = raw_gn;
}
[ForceInline] func coplanarResolve<S: IScene>(scene: S, inout c: CoplanarMedium, coplanar: bool, encloses: bool,
    p: float3, raw_gn: float3, in_dir: float3, out_dir: float3, hit: Hit, inout medium: Medium, inout filling: uint2) {
    let reflects: bool = dot(out_dir, raw_gn) * dot(in_dir, raw_gn) < 0.0f;
    if (coplanar && reflects) { medium = c.before; filling = c.filling; }
    else if (!coplanar && !encloses && !reflects) crossCoplanar(scene, p, raw_gn, in_dir, hit, medium, filling);
    c.n = float3(0.0f);
}
[ForceInline] func coplanarShadow<S: IScene>(scene: S, inout context: ShadowContext, c: CoplanarMedium, coplanar: bool,
    probe_far: bool, p: float3, raw_gn: float3, in_dir: float3, hit: Hit, medium: Medium, filling: uint2) {
    if (coplanar) shadowCoplanar(context, in_dir, c.before.extinction, c.filling);
    else if (probe_far) {
        var far_m: Medium = medium; var far_f: uint2 = filling;
        if (crossCoplanar(scene, p, raw_gn, in_dir, hit, far_m, far_f))
            shadowCoplanar(context, -in_dir, far_m.extinction, far_f);
    }
}

// T(d) = exp(-extinction * d), free flight by channel c of probability 1 / 3, PDF_c(t) = scatter_c * exp(-scatter_c * t)
// PDF(t) = sum_c scatter_c * exp(-scatter_c * t) / 3, P(t > d) = sum_c exp(-scatter_c * d) / 3
// Unscattered: T(d) / P(t > d) = 3 * exp(-extinction * d) / sum_c exp(-scatter_c * d)
// Scattered at d: scatter * T(d) / PDF(d) = 3 * scatter * exp(-extinction * d) / sum_c scatter_c * exp(-scatter_c * d)
// shares: 3 * P(c) of the channel c the flight is drawn by
func flightWeight(scatter: float3, extinction: float3, distance: float, scatters: bool, shares: float3 = float3(1.0f))
    -> float3 {
    let survived: float3 = shares * exp(- scatter * distance);
    let passed: float3 = 3.0f * exp(- extinction * distance);
    return select(passed / (survived.x + survived.y + survived.z), scatter * passed / dot(scatter, survived), scatters);
}
// Unscattered so far of a flight, or of a shadow ray, whose P(t > d) = 1
func flightThrough(scatter: float3, extinction: float3, distance: float, passing: bool) -> float3 {
    return flightWeight(select(scatter, float3(0.0f), passing), extinction, distance, false);
}
// Free flight over the ray's segment to distance in the medium and its slots: the distance of the collision sampled,
// past distance where none; the throughput's weight to it, emission met; a varying medium's local coefficients at it
[ForceInline] func freeFlight<S: IScene, let WEIGH: bool = true>(scene: S, ray: Ray, hit: Hit, inout medium: Medium,
    filling: uint2, flight: float, tracking: uint, along: MediumRay, out weight: float3, out glowed: float3,
    out scatter_g: float) -> float {
    weight = float3(1.0f); glowed = float3(0.0f); scatter_g = medium.g;
    if (hit.instance_index == UINT_MAX || !(hit.distance > 0.0f)) return POW32;
    if (scene.varyingUsed() && anyFillVarying(filling)) {
        let g_around: float = medium.g;
        var state: uint = tracking;
        let collision: float = track(scene, medium, filling, ray.origin, ray.unit_direction, hit.distance, state, weight, glowed, along);
        scatter_g = medium.g;
        medium.g = g_around;
        return collision;
    }
    var collision: float = POW32;
    if (any(medium.scatter > 0.0f)) collision = scatterDistance(medium.scatter, flight);
    if (WEIGH) weight = flightWeight(medium.scatter, medium.extinction, min(collision, hit.distance), collision < hit.distance);
    return collision;
}
// z = 1 - 2 * u uniform in [-1, 1], phi = 2 * PI * v
// => uniform on the sphere, PDF = 1 / (4 * PI)
[ForceInline] func uniformSphere(uv: float2) -> float3 {
    let z: float = 1.0f - 2.0f * uv.x;
    let r: float = sqrt(max(1.0f - z * z, 0.0f));
    let angle: float = 2.0f * PI * uv.y;
    return float3(r * cos(angle), r * sin(angle), z);
}
func isotropic(random_state: uint) -> float3 { return uniformSphere(drawPair(random_state, NOISE_PHASE_1)); }
// Pure Henyey-Greenstein phase function, mu = cos(theta), |g| < 1
func phaseHGBare(g: float, mu: float) -> float {
    if (abs(g) < 1e-3f) return 0.25f * INV_PI;
    let x: float = 1.0f + g * g - 2.0f * g * mu;
    return (1.0f - g * g) * 0.25f * INV_PI / (x * sqrt(x));
}
func sampleHGCos(g: float, u: float) -> float {
    if (abs(g) < 1e-3f) return 1.0f - 2.0f * u;
    let s: float = (1.0f - g * g) / (1.0f - g + 2.0f * g * u);
    return clamp((1.0f + g * g - s * s) / (2.0f * g), -1.0f, 1.0f);
}
// Draine phase function (alpha = 0 -> HG, g = 0 & alpha = 1 -> Rayleigh)
func phaseDraine(g: float, alpha: float, mu: float) -> float {
    if (alpha < 1e-3f) return phaseHGBare(g, mu);
    let g2: float = g * g; let x: float = max(1.0f + g2 - 2.0f * g * mu, 1e-12f);
    return (1.0f - g2) * (1.0f + alpha * mu * mu) * 0.25f * INV_PI
        / ((1.0f + alpha * (1.0f + 2.0f * g2) / 3.0f) * x * sqrt(x));
}
func sampleDraineCos(g: float, alpha: float, u: float) -> float {
    if (alpha < 1e-3f) return sampleHGCos(g, u);
    // t of Henyey-Greenstein's CDF where Draine's is u, by Newton's steps between bounds: dF / dt = p / p_HG. F in
    // closed form of a = sqrt(x(-1)), b = sqrt(x(mu)), x = 1 + g^2 - 2 g mu and e = (b - 1) / g, free of
    // cancellation at any g
    let norm: float = 1.0f + alpha * (1.0f + 2.0f * g * g) / 3.0f; let a: float = 1.0f + g;
    var low: float = 0.0f; var high: float = 1.0f; var t: float = u; var mu: float = 0.0f;
    for (var i: int = 0; i < 16; i++) {
        mu = select(sampleHGCos(g, t), 2.0f * t - 1.0f, abs(g) < 1e-3f);
        let b: float = sqrt(max(1.0f + g * g - 2.0f * g * mu, 1e-12f));
        let e: float = (g - 2.0f * mu) / (b + 1.0f); let d: float = g * (1.0f - e) - 1.0f - e;
        let past: float = (1.0f - g * g) * (mu + 1.0f) * (1.0f / (a * b) + 0.25f * alpha * (d * d / (a * b)
            + (1.0f - e) * (1.0f - e) / 3.0f)) / ((a + b) * norm) - u;
        if (past > 0.0f) high = t;
        else low = t;
        var next: float = t - past * norm / (1.0f + alpha * mu * mu);
        if (!(next >= low && next <= high)) next = 0.5f * (low + high);
        if (abs(next - t) < 1e-6f) break;
        t = next;
    }
    return mu;
}
// Approximate Mie (HG + Draine fit for water droplets of diameter d in um): (g_hg, g_d, alpha, w)
func mieParams(d: float) -> float4 {
    var r: float4;
    if (d <= 0.1f) r = float4(13.8f * d * d, 1.1456f * d * sin(9.29044f * d), 250.0f,
        0.252977f - 312.983f * pow(max(d, 0.0f), 4.3f));
    else if (d < 1.5f) {
        let l: float = log(d);
        let c: float = 1.19692f * cos((l - 0.238604f) * (l + 1.00667f) / (0.507522f - 0.15677f * l))
            + 1.37932f * l + 0.0625835f;
        r = float4(0.862f - 0.143f * l * l, 0.379685f * cos(c) + 0.344213f, 250.0f,
            0.146209f * cos(3.38707f * l + 2.11193f) + 0.316072f + 0.0778917f * l);
    } else if (d < 5.0f) {
        let l: float = log(d); let ll: float = log(l);
        r = float4(0.0604931f * ll + 0.940256f, 0.500411f - 0.081287f / (-2.0f * l + tan(l) + 1.27551f),
            7.30354f * l + 6.31675f, 0.026914f * (l - cos(5.68947f * (ll - 0.0292149f))) + 0.3764f);
    } else r = float4(exp(-0.0990567f / (d - 1.67154f)), exp(-2.20679f / (d + 3.91029f) - 0.428934f),
        exp(3.62489f - 8.29288f / (d + 5.52825f)), exp(-0.599085f / (d - 0.641583f) - 0.665888f));
    return float4(clamp(r.x, -0.999f, 0.999f), clamp(r.y, -0.999f, 0.999f), max(r.z, 0.0f), clamp(r.w, 0.0f, 1.0f));
}
// Packed 2-param phase decode: Draine 0x5xxxxxxx (g, alpha) and Fournier-Forand 0x6xxxxxxx (IOR, v, c3)
func draineParams(bits: uint) -> float2 {
    let t: float = float(bits & 16383u) / 16380.0f;
    return float2((float((bits >> 14u) & 16383u) / 8190.0f - 1.0f) * 0.999f, t / max(1.0f - t, 1e-4f));
}
func ffCoeffs(bits: uint) -> float3 {
    let b: float = float((bits >> 14u) & 16383u) / 16380.0f * 0.499f;
    let t: float = float(bits & 16383u) / 16380.0f;
    let n: float = max(1.001f, 1.0f + 0.5f * t / max(1.0f - t, 1e-4f));
    let d90: float = 2.0f / (3.0f * (n - 1.0f) * (n - 1.0f)); let d180: float = 2.0f * d90;
    let v: float = select(-log(max(2.0f * b * (d90 - 1.0f) + 1.0f, 1e-30f)) / log(d90), -2.0f * b, abs(d90 - 1.0f) < 1e-4f);
    return float3(n, v, select((pow(d180, -v) - 1.0f) / (d180 - 1.0f), -v, abs(d180 - 1.0f) < 1e-4f));
}
func ffEval(mu: float, c: float3, out cdf: float) -> float {
    let sh2: float = 0.5f * (1.0f - mu); let delta: float = 4.0f * sh2 / (3.0f * (c.x - 1.0f) * (c.x - 1.0f));
    let pdv: float = pow(max(delta, 1e-30f), c.y); let md: float = 1.0f - delta; let mp: float = 1.0f - pdv;
    var pf: float;
    if (abs(md) < 1e-2f) {
        cdf = 1.0f + c.y * (1.0f - sh2) * (1.0f - 0.5f * (c.y + 1.0f) * md);
        pf = c.y * ((c.y - 1.0f) - (c.y + 1.0f) / sh2) * (0.125f * INV_PI)
            + c.y * (c.y + 1.0f) * md * (2.0f * (c.y - 1.0f) - (2.0f * c.y + 1.0f) / sh2) * (INV_PI / 24.0f);
    } else {
        cdf = (1.0f - pdv * delta - mp * sh2) / (md * pdv);
        pf = (c.y * md - mp + (delta * mp - c.y * md) / sh2) * (0.25f * INV_PI) / (md * md * pdv);
    }
    cdf += c.z * 0.125f * mu * (1.0f - mu * mu);
    return pf + c.z * (0.0625f * INV_PI) * (3.0f * mu * mu - 1.0f);
}
func sampleFFCos(u: float, c: float3) -> float {
    var mu: float = 0.64278761f;
    for (var i: int = 0; i < 20; i++) {
        var cdf: float = 0.0f; let pf: float = ffEval(mu, c, cdf);
        var next: float = mu + 0.5f * INV_PI * (cdf - u) / max(pf, 1e-30f);
        if (next >= 1.0f) next = max(0.5f * (mu + 1.0f), 0.99f);
        if (next <= -1.0f) next = max(next, -0.999999f);
        if (abs(mu - next) < 1e-6f || next == 1.0f) return next;
        mu = next;
    }
    return mu;
}
// Volume phase: |g| < 1.5 HG, 2 Rayleigh, <= -2 Mie (d = -g - 2), 0x5xxxxxxx Draine, 0x6xxxxxxx Fournier-Forand
func phaseHG(g: float, mu: float) -> float {
    if (abs(g) < 1.5f) return phaseHGBare(g, mu);
    if (g == 2.0f) return 0.1875f * INV_PI * (1.0f + mu * mu);
    if (g <= -2.0f) { let m: float4 = mieParams(-g - 2.0f); return (1.0f - m.w) * phaseHGBare(m.x, mu) + m.w * phaseDraine(m.y, m.z, mu); }
    let bits: uint = asuint(g);
    if ((bits >> 28u) == 5u) { let d: float2 = draineParams(bits); return phaseDraine(d.x, d.y, mu); }
    if (abs(mu) >= 1.0f) return 0.0f;
    var unused: float; return max(ffEval(mu, ffCoeffs(bits), unused), 0.0f);
}
// Sample volume phase function around dir, PDF = p(mu)
func samplePhase(g: float, dir: float3, random_state: uint, out pdf: float) -> float3 {
    if (abs(g) < 1e-3f) { pdf = 0.25f * INV_PI; return isotropic(random_state); }
    let uv: float2 = drawPair(random_state, NOISE_PHASE_1); var mu: float;
    if (abs(g) < 1.5f) mu = sampleHGCos(g, uv.x);
    else if (g == 2.0f) {
        let b: float = 2.0f - 4.0f * uv.x; let s: float = pow(b + sqrt(b * b + 1.0f), 1.0f / 3.0f);
        mu = clamp(1.0f / s - s, -1.0f, 1.0f);
    }
    else if (g <= -2.0f) {
        let m: float4 = mieParams(-g - 2.0f);
        if (uv.x < m.w) mu = sampleDraineCos(m.y, m.z, uv.x / max(m.w, 1e-30f));
        else mu = sampleHGCos(m.x, (uv.x - m.w) / max(1.0f - m.w, 1e-30f));
    } else {
        let bits: uint = asuint(g);
        if ((bits >> 28u) == 5u) { let d: float2 = draineParams(bits); mu = sampleDraineCos(d.x, d.y, uv.x); }
        else mu = sampleFFCos(uv.x, ffCoeffs(bits));
    }
    let r: float = sqrt(max(1.0f - mu * mu, 0.0f)); let angle: float = 2.0f * PI * uv.y;
    pdf = phaseHG(g, mu);
    return normalize(tangentToWorld(float3(r * cos(angle), mu, r * sin(angle)), dir));
}
#endif

[CudaDeviceExport] public func safeDivide(a: float3, b: float3) -> float3 {
    return select(a / b, float3(0.0f), b == float3(0.0f));
}

[CudaDeviceExport] public func resamplingTarget(f: float3) -> float { return rgb_to_greyscale(abs(f)); }
// Light added unresampled, none where it is no finite number, as offer turns it away
func finite(f: float3) -> float3 { return select(float3(0.0f), f, resamplingTarget(f) < 3.0e38f); }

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
    if (cos_theta_p <= 0.0f) return 0.0f;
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
    if (shares.x == 0.0f && shares.y == 0.0f) return 2u;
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
    if (sin2 >= 1.0f) return 0.25f / PI;
    // 1 - cos_theta_max = sin^2 / (1 + cos_theta_max) => PDF = (1 + cos_theta_max) / (2 * PI * sin^2)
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
    if (!(radius > 0.0f)) return POW32;
    let L: float3 = center - ray.origin;
    let tca: float = dot(L, ray.unit_direction);
    let perp: float3 = L - tca * ray.unit_direction;
    let d2: float = dot(perp, perp);
    if (d2 > radius * radius) return POW32;
    let thc: float = sqrt(radius * radius - d2);
    let t0: float = tca - thc; let t1: float = tca + thc;
    if (t0 > BIAS && t0 < max_len) return t0;
    if (t1 > BIAS && t1 < max_len) return t1;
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
// (u, v) in [-1, 1]^2, or its ellipse, u^2 + v^2 <= 1; a soft lamp's (a 0, a.w > 0) its disk facing the point gone
// before the ray's origin, where it was last bent, an ellipse; else its sphere
[CudaDeviceExport] public func rayLight(light: Light, a_row: float4, b_row: float4, ray: Ray, max_len: float,
    gone: float = 0.0f) -> float {
    let a: float3 = a_row.xyz; let b: float3 = b_row.xyz;
    let to_light: float3 = light.position - ray.origin;
    let soft: bool = !(dot(a, a) > 0.0f) && a_row.w > 0.0f && light.variance > 0.0f;
    if (!(dot(a, a) > 0.0f) && !soft) return raySphere(light.position, light.variance, ray, max_len);
    var n: float3 = to_light + gone * ray.unit_direction;
    if (!soft) n = cross(a, b);
    let facing: float = dot(ray.unit_direction, n);
    if (!(facing > 0.0f)) return POW32;
    let inv_facing: float = 1.0f / facing;
    let t: float = dot(to_light, n) * inv_facing;
    if (!(t > BIAS && t < max_len)) return POW32;
    if (soft) {
        let p: float3 = ray.origin + t * ray.unit_direction - light.position;
        return select(POW32, t, dot(p, p) <= light.variance * light.variance);
    }
    let q: float3 = cross(to_light, ray.unit_direction);
    let uv: float2 = float2(dot(q, b), -dot(q, a)) * inv_facing;
    return select(POW32, t, select(abs(uv.x) <= 1.0f && abs(uv.y) <= 1.0f, dot(uv, uv) <= 1.0f, a_row.w > 0.0f));
}

// Uncovered: straight through at IOR 1, no closure or hair of its own, emission and absorption kept
func uncovered(inout surface: Surface, u: float) {
    if (!fullTarget() || u < surfaceCoverage(surface)) {
        return;
    }
    var material: Material = {};
    material.albedo = float3(1.0f);
    material.emissive = surface.material.emissive;
    material.transmission = 1.0f;
    material.ior = 1.0f;
    material.absorption = surface.material.absorption;
    surface.material = material;
    __target_switch {
    case wgsl: break;
    default:
        surface.closure_count = 0u;
        surface.hair = float3(0.0f);
    }
}

// Opaque surfaces face the ray with both normals. A smooth normal painted into an opaque face, n.g < 0, and away from the
// ray becomes its opposite, by which the BSDF shades there, so that lights are sampled by it too; the lift offset * n
// leaves the face on the side the ray comes from: offset * n.g > 0
func facingRay(inout surface: Surface, dir: float3) {
    let facing: float = facingSign(surface.material.transmission, surface.geometry_n, dir);
    var flip: float = facing;
    surface.smooth_n *= facing;
    surface.geometry_n *= facing;
    if (!(surface.material.transmission > 0.0f) && dot(surface.smooth_n, surface.geometry_n) < 0.0f) {
        let away: bool = dot(surface.smooth_n, dir) > 0.0f;
        surface.smooth_n = select(surface.smooth_n, - surface.smooth_n, away);
        if (away) flip = -flip;
        surface.geometry_offset = select(- abs(surface.geometry_offset), abs(surface.geometry_offset), away);
    }
    surface.material.anisotropic_rotation *= flip;
    if (fullTarget() && flip < 0.0f) surface.closure_count ^= CLOSURE_FLIP;
}

// A bump stands for the relief it paints. Its normal n over the mesh's g is one side of a groove whose other one has
// n' = G - n, G = 2 (n.g) g = 2 (n'.g) g: half n, half n', each over 2 (n.g), give g, so that the relief's mean is the mesh.
// A view v sees of the side m the share x_m = (m.v) / ((m.g) (g.v)) = 2 (m.v) / (G.v), x_n + x_n' = 2: a texel shows n by
// the chance min(1, x_n), else n', whose neighbours, of n' by the same chance, show the rest.
// Heights s go from 0 at the bottom to 1 on top; the view sees s even in [1 - min(1, 2 / x_m), 1]: from x_m = 2 on the other
// side faces away and hides what lies below.
// Off side m at s toward d the ray meets the other side at height s' = s (m.d) / -(m'.d) where m'.d < 0: it leaves
// where s' > 1, else it goes on from there as from a next surface (reliefOn), so that white returns 1.
// s' <= 1 <=> s (m.d) <= (m.d) - (G.d) <=> G.d <= (1 - s) (m.d) where m.d > 0, else m'.d < 0 <=> G.d < m.d (reliefStops)
static const uint STREAM_RELIEF = 704u;
// Past so many bounces in a groove roulette ends the ray by the share it still carries; so many a white one of slope 300 needs,
// past which it leaves straight
static const uint RELIEF_BOUNCES = 32u;
static const uint RELIEF_MOST = 1024u;

// Past glass or a translucent face the same groove from within: m, G and s to -m, -G and 1 - s (reliefPast).
// Whether a surface faced is a groove to a ray along dir, glass from either side where clear, but for one that bends
// nothing, and translucent surfaces; a strand of hair has none; shown x_n
[ForceInline] func reliefShown(HELD_SURF surface: Surface, dir: float3, out G: float3, out shown: float, clear: bool = false) -> bool {
    let g: float3 = surfaceRelief(surface);
    G = float3(0.0f);
    shown = 0.0f;
    var ok: bool = false;
    if (any(g != float3(0.0f))) {
        let glass: bool = surface.material.transmission > 0.0f;
        G = 2.0f * dot(surface.smooth_n, g) * g;
        if (glass && dot(G, dir) > 0.0f) G = -G;
        let up: float = - dot(G, dir);
        shown = - 2.0f * dot(surface.smooth_n, dir) / up * select(1.0f, sign(dot(surface.smooth_n, G)), glass);
        ok = up > 0.0f && !((glass && !(clear && surface.material.ior != 1.0f))
            || isPortal(surface.material)
            || (dot(surface.material.coat_normal, surface.material.coat_normal) > 0.0f && !(coatUsed() && surface.material.coat > 0.0f))
            || dot(surfaceHair(surface), surfaceHair(surface)) > 0.0f);
    }
    return ok;
}
// The other side's normal, out of glass as smooth_n
[ForceInline] func reliefOther(n: float3, G: float3) -> float3 { return select(-G, G, dot(G, n) > 0.0f) - n; }
// The side and the height the view meets, by a number of the vertex's own; relief_n is G from here on, toward the view,
// while glass' smooth_n points out as ever; await: before light samples, relief_n the normal they set out along
[ForceInline] func reliefMet(inout surface: Surface, dir: float3, clear: bool = false, await: bool = false, symmetric: bool = false) -> float3 {
    var lit_n: float3 = surface.smooth_n;
    var G: float3;
    var shown: float;
    if (reliefShown(surface, dir, G, shown, clear)) {
        // Its rays lift along the mesh's normal, not the bump's, which facingRay may have found behind the face
        if (!(surface.material.transmission > 0.0f)) surface.geometry_offset = select(- abs(surface.geometry_offset),
            abs(surface.geometry_offset), dot(G, surface.geometry_n) > 0.0f);
        let g: float3 = surfaceRelief(surface);
        lit_n = select(-g, g, dot(g, surface.smooth_n) > 0.0f);
        if (await) {
            surface.relief_n = lit_n;
            surface.groove = 1.0f;
        } else {
            let random_side: Random = pcg(stream(surface.random_state, STREAM_RELIEF));
            let skip_other: bool = coatCovers(surface.material, surface.random_state)
                && dot(surface.material.coat_normal, surface.material.coat_normal) > 0.0f
                && !(surface.material.transmission > 0.0f && !isThin(surface.material) && dot(dir, surface.geometry_n) > 0.0f);
            let other: bool = random_side.value >= select(shown, 0.5f * shown, symmetric) && !skip_other;
            if (other) surface.smooth_n = reliefOther(surface.smooth_n, G);
            surface.relief_n = G;
            let seen_side: float = select(shown, 2.0f - shown, other);
            surface.groove = select(1.0f, 1.0f - pcg(random_side.state).value * min(1.0f, 2.0f / max(seen_side, LEAST_NORMAL)),
                seen_side > 0.0f);
        }
    } else if (await) surface.relief_n = surface.smooth_n;
    return lit_n;
}
// The mesh's normal where a groove was met, glass' pointing out as its smooth_n
[ForceInline] func reliefNormalAt(smooth_n: float3, relief_n: float3) -> float3 {
    let G: float3 = normalize(relief_n);
    return select(-G, G, dot(G, smooth_n) > 0.0f);
}
// The normal rays set out along: a groove's sides', what stands above the mesh
[ForceInline] func liftNormalAt<S: IScene>(scene: S, smooth_n: float3, relief_n: float3, groove: float) -> float3 {
    var n: float3 = smooth_n;
    if (scene.reliefUsed() && groove != 0.0f) n = reliefNormalAt(smooth_n, relief_n);
    return n;
}

// How far up the other side a ray along d meets it, 0 where it leaves
func reliefAhead(m: float3, G: float3, height: float, d: float3) -> float {
    let toward: float = dot(m, d) - dot(G, d);
    let ahead: float = height * max(dot(m, d), 0.0f) / max(toward, LEAST_NORMAL);
    return select(0.0f, max(ahead, LEAST_NORMAL), toward > 0.0f && ahead <= 1.0f);
}
// Whether it meets it at all, past glass or a translucent face from within
[ForceInline] func reliefStopsAt(smooth_n: float3, relief_n: float3, groove: float, passes: bool, d: float3) -> bool {
    var stops: bool = false;
    if (groove != 0.0f) {
        var along: float = dot(smooth_n, d);
        var over: float = dot(relief_n, d);
        var above: float = 1.0f - abs(groove);
        if (passes) {
            if (dot(smooth_n, relief_n) < 0.0f) along = -along;
            if (along < 0.0f) { along = -along; over = -over; above = 1.0f - above; }
        }
        stops = over <= min(above * along, along);
    }
    return stops;
}
// The chance that a groove shows a view along dir smooth_n, its other side where turned, and lets it leave from
// there along d: of above = 1 - s even in [0, min(1, 2 / x)], x smooth_n's share, what reliefStopsAt passes; without one 1, the other side 0
func reliefLeaving(HELD_SURF surface: Surface, dir: float3, d: float3, turned: bool) -> float {
    var G: float3; var shown: float;
    if (!reliefShown(surface, dir, G, shown, true)) return select(1.0f, 0.0f, turned);
    let along: float = dot(surface.smooth_n, d) * select(1.0f, -1.0f, dot(surface.smooth_n, G) < 0.0f);
    let ratio: float = dot(G, d) / select(along, LEAST_NORMAL, along == 0.0f); let part: float = max(1.0f, 0.5f * shown);
    return clamp(select(shown, shown - 1.0f, turned), 0.0f, 1.0f) * select(1.0f - clamp((1.0f - ratio) * part, 0.0f, 1.0f),
        clamp(ratio * part, 0.0f, 1.0f), along >= 0.0f);
}
// Intersect affine groove height h = A h_0 + B with hitting (leave=false) or leaving (leave=true) the opposite wall
[ForceInline] func reliefBound(m: float3, G: float3, d: float3, leave: bool, inout lo: float, inout hi: float, inout A: float, inout B: float) -> bool {
    let md: float = dot(m, d); let toward: float = md - dot(G, d);
    var ok: bool = leave;
    if (toward > 0.0f) {
        if (md > 0.0f) {
            let alpha: float = md / toward; let bound: float = 1.0f / alpha; ok = true;
            if (A != 0.0f) {
                let cut: float = (bound - B) / A;
                if ((A > 0.0f) == leave) lo = max(lo, cut); else hi = min(hi, cut);
            } else ok = (B > bound) == leave;
            if (!leave) { A *= alpha; B *= alpha; }
            ok = ok && lo < hi;
        } else { A = 0.0f; B = 0.0f; ok = !leave; }
    }
    return ok;
}
[ForceInline] func reliefBounceF(HELD mat: Material, d: float3, m: float3, eta: float2) -> float3 {
    return lobeWeights(d, -d, m, facetsAt(d, m, m, mat), m, anisotropicFrame(mat, m), sheenProfile(-d, m, mat), mat, eta.x, eta.y).F;
}
// Exact groove probability and Fresnel product for a smooth multi-bounce sequence (pre_R reflections, optional T, post_R reflections)
[noinline] func reliefGrooveWeight(HELD_SURF surface: Surface, dir: float3, wo: float3, turned: bool, bounces: uint, refr: bool, ior: float) -> float3 {
    var G: float3; var shown: float;
    var ok: bool = reliefShown(surface, dir, G, shown, true);
    let p_side: float = clamp(select(shown, shown - 1.0f, turned), 0.0f, 1.0f); ok = ok && p_side > 0.0f;
    let part: float = max(1.0f, 0.5f * shown); var lo: float = 1.0f - 1.0f / part; var hi: float = 1.0f; var A: float = 1.0f; var B: float = 0.0f;
    let started_in: bool = surface.material.transmission > 0.0f && dot(surface.smooth_n, G) < 0.0f;
    var m: float3 = select(surface.smooth_n, -surface.smooth_n, started_in);
    let eta_in: float2 = select(float2(1.0f, ior), float2(ior, 1.0f), started_in);
    let pre_R: uint = bounces & 3u; let post_R: uint = (bounces >> 2u) & 3u; var d: float3 = dir; var F_prod: float3 = float3(1.0f);
    for (var k: uint = 0u; k < pre_R && ok; k++) {
        let cos_i: float = -dot(m, d); ok = cos_i > 0.0f;
        if (ok) { F_prod *= reliefBounceF(surface.material, d, m, eta_in); d += 2.0f * cos_i * m; ok = reliefBound(m, G, d, false, lo, hi, A, B); m = G - m; }
    }
    if (ok && refr) {
        m = -m; G = -G; A = -A; B = 1.0f - B; d = wo; var mw: float3 = select(m, G - m, (post_R & 1u) != 0u);
        for (var k: uint = 0u; k < post_R; k++) { d -= 2.0f * dot(d, mw) * mw; mw = G - mw; }
        ok = dot(m, d) > 0.0f;
        for (var k: uint = 0u; k < post_R && ok; k++) {
            ok = reliefBound(m, G, d, false, lo, hi, A, B); m = G - m;
            let cos_r: float = -dot(m, d); ok = ok && cos_r > 0.0f;
            if (ok) { F_prod *= reliefBounceF(surface.material, d, m, eta_in.yx); d += 2.0f * cos_r * m; }
        }
    } else if (ok) d = wo;
    ok = ok && reliefBound(m, G, d, true, lo, hi, A, B);
    return select(float3(0.0f), F_prod * (p_side * (hi - lo) * part), ok);
}
[ForceInline] func reliefTurned(n: float3, g: float3) -> float3 { return 2.0f * dot(n, g) * g - n; }
[ForceInline] func reliefNormal(HELD surface: Surface) -> float3 { return reliefNormalAt(surface.smooth_n, surfaceRelief(surface)); }
[ForceInline] func liftNormal<S: IScene>(scene: S, HELD surface: Surface) -> float3 {
    return liftNormalAt(scene, surface.smooth_n, surfaceRelief(surface), surfaceGroove(surface));
}
[ForceInline] func reliefStops(HELD surface: Surface, d: float3) -> bool {
    return reliefStopsAt(surface.smooth_n, surfaceRelief(surface), surfaceGroove(surface),
        surface.material.transmission > 0.0f || isTranslucent(surface.material), d);
}
#ifndef FK_HELD
#define reliefNormal(s) reliefNormalAt((s).smooth_n, surfaceRelief(s))
#define liftNormal(scene, s) liftNormalAt(scene, (s).smooth_n, surfaceRelief(s), surfaceGroove(s))
#define reliefStops(s, d) reliefStopsAt((s).smooth_n, surfaceRelief(s), surfaceGroove(s), \
    (s).material.transmission > 0.0f || isTranslucent((s).material), d)
#endif

func wrongSide(is_inside: bool, refracted: bool, dir: float3, geometry_n: float3) -> bool {
    return (is_inside == refracted) != (dot(dir, geometry_n) > 0.0f);
}

// The zero Surface
[ForceInline] func emptySurface() -> Surface {
    __target_switch { case wgsl: __intrinsic_asm "Surface()"; default: return Surface(); }
}
#define SCENE_DECL(T, N, P, ...) public T N P;
#ifdef FK_BDPT
#define WGSL_SPHERE "uniforms_float.scene_sphere"
#else
#define WGSL_SPHERE "vec4<f32>(0.0)"
#endif
#define SCENE_LIST_1(X, XB) \
    /* The ray goes on past left, a triangle or a lamp, which it doesn't meet again: a lamp met twice shines twice; */ \
    /* gone, its way so far since it was last bent (rayLight) */ \
    X(Hit, traverseInstanceBVH, \
        (Ray ray, bool consider_point_lights, float max_len, bool surface, Hit left, bool viewed, uint kind, \
        float gone), "traverseInstanceBVH($0, $1, $2, $4)", "fcptTraverseInstanceBVH($0, $1, $2, $3, $4, $5, $6, $7)") \
    /* Whether some object is hidden from a kind of ray (bounceKind's), which traverseInstanceBVH then passes; what such */ \
    /* objects, their media too, let through of a vertex's shadow ray, of its lobe and depth, up to l; and a light */ \
    /* sample's ray to the sky for a lobe: past what is hidden from its kind, for a diffuse one from shadow rays; */ \
    /* full BDPT does not support veiledUsed (hosts fall back to the unidirectional path tracer) */ \
    XB(bool, veiledUsed, (), false, "fcptVeiledUsed()") \
    /* Whether any surface has a bump or a normal map (Surface's relief_n) */ \
    XB(bool, reliefUsed, (), reliefFeature(), "fcptReliefUsed()") \
    X(float3, veilTransmittance, (Ray ray, float l, uint kind, uint lobe, uint depth, Hit light, uint random_state), \
        "vec3<f32>(1.0)", "fcptVeilTransmittance($0, $1, $2, $3, $4, $5, $6)") \
    /* Whether a ray starts within a body, a medium's or a transmitting one, hidden from its kind: it is outside it */ \
    X(bool, insideVeiled, (Ray ray, uint kind), "false", "fcptInsideVeiled($0, $1)") \
    X(float3, lobeTransmittance, (Ray ray, float3 extinction, uint2 filling, uint random_state, uint depth, uint lobe, \
        uint sampled, uint kind, bool surface, float length, float width), "vec3<f32>(1.0)", \
        "fcptLobeTransmittance($0, $1, $2, $3, $4, $5, $6, $7, $8, $9, $10)") \
    /* The kinds of rays a light is hidden from itself, bit k that of bounceKind 6 k */ \
    X(uint, lightHidden, (Hit light), "0u", "fcptLightHidden($0)") \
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
    /* At a path's hit; origin the hit's point, where passesSeen the last bounce's or the camera's, its ray's length off */ \
    X(Surface, surfaceAtPath, (Hit hit, float3 origin, uint init_random_state, float width, uint depth, uint lobe, \
        float3 dir, float2 raster), "surfaceAt($0, $1, $2)", "fcptSurfaceAtPath($0, $1, $2, $3, $4, $5, $6, $7)") \
    X(float, majorant, (uint filling), "0.0f", "fcptMajorant($0)") \
    XB(bool, varyingUsed, (), false, "fcptVaryingUsed()") \
    XB(bool, subsurfaceUsed, (), false, "fcptSubsurfaceUsed()") \
    XB(bool, hairUsed, (), false, "fcptHairUsed()") \
    XB(bool, dispersionUsed, (), dispersiveUsed(), "fcptDispersionUsed()") \
    /* Whether a scattering vertex samples a mapped sky: where every such shadow ray is stopped, as in fog under water, a */ \
    /* host may deny it, and phase rays alone bring that sky; a wrong no loses what is clear to shadow rays alone */ \
    XB(bool, fogSkyUsed, (), true, "fcptFogSkyUsed()") \
    XB(bool, lampsUsed, (), lampsFeature(), "fcptLampsUsed()") \
    /* Whether vertices of fog and of opaque surfaces aim some of their rays at the sun, as glass whose caustics are left */ \
    /* to paths refracts it: the share of them; and from a point the direction, a function of the point alone, and the */ \
    /* squared half-width of the lobe about it, 0 for none (samplePhaseAimed, aimLobe) */ \
    XB(bool, aimUsed, (), false, "fcptAimUsed()") \
    X(float, aimShare, (), "0.0", "fcptAimShare()") \
    X(float4, aim, (float3 origin), "vec4<f32>(0.0)", "fcptAim($0)") \
    XB(bool, cameraMediaUsed, (), true, "fcptCameraMediaUsed()") \
    XB(bool, mediaUsed, (), false, "fcptMediaUsed()") \
    XB(bool, shadowFirst, (), false, "fcptShadowFirst()") \
    /* Whether shadow rays pass some object by that paths meet; and MET_* of the surface hit before a light, none the sky */ \
    XB(bool, shadowlessUsed, (), false, "fcptShadowlessUsed()") \
    X(uint, shadowless, (Hit hit, Hit light), "0u", "fcptShadowless($0, $1)") \
    /* KIND_PASSING, or KIND_CAMERA before a light that casts no shadow, whose rays pass everything */ \
    X(uint, passingKind, (Hit light), "30u", "fcptPassingKind($0)") \
    XB(bool, worldReadsPath, (), false, "fcptWorldReadsPath()") \
    XB(bool, passesSeen, (), false, "fcptPassesSeen()") \
    /* Whether a surface may pass a shadow ray otherwise than a path's ray, as one reading Is Shadow Ray does */ \
    XB(bool, shadowsApart, (), false, "fcptShadowsApart()") \
    /* Whether an escape's lobe is flagged (LOBE_ESCAPE), for a renderer's denoising guides; */ \
    /* constant where it compiles */ \
    XB(bool, flagsEscapes, (), false, "fcptFlagsEscapes()") \
    /* Whether a renderer sums apart the emission its camera sees, as Blender's Emission pass: viewedLight is handed that */ \
    /* of a surface or lamp a ray still the camera's (VERTEX_VIEWED) meets, in its share of the pixel's sum, by no replay; */ \
    /* item is a regenerating launch's (takeItem), else UINT_MAX, the launch's own pixel, a wave's its path */ \
    XB(bool, passUsed, (), false, "fcptPassUsed()") \
    X(void, viewedLight, (uint item, float3 light), "", "fcptViewedLight($0, $1)") \
    /* Whether the sky past what a camera's ray passed straight is clear, as on a transparent film, which counts the */ \
    /* share of the path it is, 0 where the path is replayed */ \
    XB(bool, clears, (float share), false, "fcptClears($0)") \
    XB(bool, manifoldUsed, (), false, "fcptManifoldUsed()") \
    /* A surface as SMS's walks read it: without a path's side effects (denoising guides, closure slots) */ \
    /* as a ray arriving along dir over length sees it, 0 where its constants alone are read */ \
    X(Surface, manifoldSurfaceAt, (Hit hit, float3 origin, uint init_random_state, float3 dir, float length), "Surface()", \
        "fcptSurfaceAt($0, $1, $2, $3, $4)") \
    X(float3x3, worldNormals, (uint instance_index, uint triangle_index), "mat3x3<f32>()", \
        "fcptWorldNormals($0, $1)") \
    /* Whether a caster's shading normal may be mapped or bumped, constant where it compiles; and such a normal, shaded */ \
    /* as a path arriving along a segment of the length sees it: of unit length, then its derivatives along the hit's uv */ \
    /* and the length, all zero where it is the mesh's, w not read. Without the rounding of a bump's height differences: */ \
    /* walks to one solution must end at one point. The very normal the surface hooks shade with, or light is lost */ \
    XB(bool, manifoldNormalUsed, (), false, "fcptManifoldNormalUsed()") \
    X(float4x4, manifoldNormal, (Hit hit, float length), "mat4x4<f32>()", "fcptManifoldNormal($0, $1)") \
    /* Casters must be non-thin, uncoated, and either smooth or isotropic (manifoldEligible); ineligible hits are skipped */ \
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
    /* Whether SMS finds the light at the end of a path through casters again (manifoldAgain), its one compiled copy: */ \
    /* light the point met, or toward the sky its direction, lit then none */ \
    X(bool, manifoldRefound, (ManifoldTrail trail, float3 light, Hit lit, uint seed), "false", \
        "fcptManifoldRefound($0, $1, $2, $3)") \
    /* The medium a ray leaving a volume through the face of hit enters, and its key where it varies, else UINT_MAX */ \
    X(Medium, outsideMedium, (Hit hit), "Medium()", "fcptOutsideMedium($0)") \
    X(uint, outsideFills, (Hit hit), "0xFFFFFFFFu", "fcptOutsideFills($0)") \
    /* Of a volume alone's face, the volume alone a ray leaving it enters, else UINT_MAX */ \
    X(uint, outsideAlone, (Hit hit), "0xFFFFFFFFu", "fcptOutsideAlone($0)") \
    /* Medium the camera is in, its varying material key and its volume alone's, each else UINT_MAX */ \
    X(Medium, cameraMedium, (float3 direction, float distance, out uint2 filling), "Medium()", \
        "fcptCameraMedium($0, $1, $2)") \
    X(Medium, mediumAt, (uint filling, float3 p, float3 dir, MediumRay ray, out float3 glow), "Medium()", \
        "fcptMediumAt($0, $1, $2, $3, $4)") \
    X(void, scattered, (float3 scatter, float3 extinction), "", "fcptScattered($0, $1)") \
    /* A varying medium's point p in units of its majorant cells, w their count per axis, 0 for none; a cell's */ \
    /* bound, ever above the extinction within it and positive where it may glow (0 implies zero extinction and */ \
    /* glow), its index x fastest */ \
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
    /* The sphere bounding the scene's surfaces, radius 0 where the host tells none */ \
    X(float4, sceneSphere, (), WGSL_SPHERE, "fcptSceneSphere()") \
    X(uint, triangleOffset, (uint instance_index), "(instance_uint[$0 * INSTANCE_UINT_SIZE] / TRIANGLE_SIZE)", \
        "fcptTriangleOffset($0)") \
    X(float3, calculatePointLightContrib, (uint index, float3 dir, uint depth, uint lobe, float length, float3 point), \
        "calculatePointLightContrib($0)", "fcptCalculatePointLightContrib($0, $1, $2, $3, $4, $5)") \
    X(float3, env_map_sample, (float3 dir, uint depth, uint lobe), "env_map_sample($0)", \
        "fcptEnvMapSample($0, $1, $2)") \
    X(bool, zUp, (), "(false)", "(true)", __target_intrinsic(cpp, "(true)")) \
    X(bool, twoSided, (), "(false)", "(true)", __target_intrinsic(cpp, "(true)")) \
    X(float4, environmentCdf, (uint2 cell), "textureLoad(environment_cdf, $0, 0)", "fcptEnvironmentCdf($0)") \
    X(uint2, environmentCdfSize, (), "textureDimensions(environment_cdf)", "fcptEnvironmentCdfSize()") \
    X(uint2, environmentMapSize, (), "uniforms_uint.environment_map_size", "fcptEnvironmentMapSize()") \
    X(float3, ambient, (), "uniforms_float.ambient", "fcptAmbient()") \
    X(uint, maxBounces, (), "uniforms_uint.max_bounces", "fcptMaxBounces()")
#define SCENE_PASSES(X, XC, XB) \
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
    XC(Domain, centerDomain, (int2 p, bool previous), "fcptCenterDomain($0, $1)") \
    XC(void, storeTemporalNeighbor, (int2 p, int2 q), "fcptStoreTemporalNeighbor($0, $1)") \
    XC(int2, loadTemporalNeighbor, (int2 p), "fcptLoadTemporalNeighbor($0)") \
    XC(void, storeTemporalRadiance, (int2 p, float3 radiance), "fcptStoreTemporalRadiance($0, $1)") \
    XC(float3, loadTemporalRadiance, (int2 p), "fcptLoadTemporalRadiance($0)") \
    XB(bool, temporalQueued, (), true, "fcptTemporalQueued()") \
    XC(Shift, shiftPrevious, (Domain dom, Reservoir r), "fcptShiftPrevious($0, $1)") \
    XC(Shift, walkCallable, (Domain dom, Reservoir r, bool replay, float scale, inout Selection sel), \
        "fcptWalk($0, $1, $2, $3, $4)") \
    X(float2, pixelOf, (float3 position, bool previous), "pixelOf($0, $1)", "fcptPixelOf($0, $1)") \
    X(bool, restirUsed, (), "(RESTIR_USED)", "fcptRestirUsed()") \
    X(float3, missed, (int2 p, Domain dom, float scale), "missed($0, $1, $2)", "fcptMissed($0, $1, $2)") \
    X(void, addColor, (int2 p, float4 color), "addColor($0, $1)", "fcptAddColor($0, $1)") \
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
#define SCENE_WAVE(XC) \
    XC(void, waveSave, (uint path, WaveState s, uint key), "fcptWaveSave($0, $1, $2)") \
    XC(void, waveLoad, (uint path, out WaveState s), "fcptWaveLoad($0, $1)") \
    XC(void, waveTrailSave, (uint path, ManifoldTrail trail), "fcptWaveTrailSave($0, $1)") \
    XC(void, waveTrailLoad, (uint path, out ManifoldTrail trail), "fcptWaveTrailLoad($0, $1)") \
    XC(void, waveSaveRestir, (uint path, WaveRestir s), "fcptWaveSaveRestir($0, $1)") \
    XC(void, waveLoadRestir, (uint path, out WaveRestir s), "fcptWaveLoadRestir($0, $1)") \
    XC(uint, waveKey, (Hit hit), "fcptWaveKey($0)")
#ifdef FK_BDPT
// The bidirectional walk's camera and film: light tracing's splat, the camera seen from a point, its ray densities,
// half the extent of the box bounding the scene, about its sphere's centre, a light subpath from the sky or the sun
// starts on, and the starts' lights: the sun lamp (UINT_MAX none), the shares of light subpaths starting from the sky
// and from the sun (asuint), whether the scene has volumes (bit 0) and, past it, the light subpaths per sample asked
// (0: one per pixel); the light slot the rest start from by u, by power past the sun and soft lamps, and its share of
// them; the bounces a lamp's light takes at most, straight passes uncounted, UINT_MAX without a limit; the most bounces
// a light subpath makes
#define SCENE_BDPT(X) \
    X(void, splat, (float2 raster, float3 value), "splat($0, $1)", "fcptSplat($0, $1)") \
    /* A flat lamp's share of its half-sphere's cosines, sin^2 of the angle about its normal it shines within */ \
    X(float, lightSpread, (uint index), "1.0", "fcptLightSpread($0)") \
    /* Into the host's second sum, light's parting (partsApart) */ \
    X(void, splatParting, (float2 raster, float3 value), "_ = $1", "fcptSplatParting($0, $1)") \
    X(CameraSample, sampleCamera, (float3 p, float2 u), "sampleCamera($0, $1)", "fcptSampleCamera($0, $1)") \
    X(CameraPdf, cameraPdf, (float3 x0, float3 dir), "cameraPdf($0, $1)", "fcptCameraPdf($0, $1)") \
    X(float3, sceneExtent, (), "uniforms_float.scene_extent", "fcptSceneExtent()") \
    X(uint4, bdptLights, (), "uniforms_uint.bdpt_lights", "fcptBdptLights()") \
    X(uint, bdptPick, (float u), "bdptPick($0)", "fcptBdptPick($0)") \
    X(float, bdptShare, (uint j), "bdptShare($0)", "fcptBdptShare($0)") \
    X(uint, lampLimit, (uint index), "lampLimit($0)", "fcptLampLimit($0)") \
    X(uint, lightBounces, (), "uniforms_uint.light_bounces", "fcptLightBounces()")
#endif
// The sum of light's parting past dispersive glass (DISPERSION_EVERY), a host's own beside its picture's: whether it keeps
// one; sample k's number among a pixel's turns, the same in every pixel, UINT_MAX where k is none; what a turn adds,
// its weight in w, and a regenerating launch's by its item, 0 where that is none
#define SCENE_REGEN(X, XC, XB) \
    XB(bool, regenerates, (), return false, false, "fcptRegenerates()") \
    X(uint, takeItem, (), return UINT_MAX, "0xFFFFFFFFu", "fcptTakeItem()") \
    X(void, storePathColor, (uint item, float4 color), , "_ = $1", "fcptStorePathColor($0, $1)") \
    /* The sum of light's parting past dispersive glass (DISPERSION_EVERY), a host's own beside its picture's: whether it keeps */ \
    /* one; sample k's number among a pixel's turns, the same in every pixel, UINT_MAX where k is none; what a turn adds, */ \
    /* its weight in w, and a regenerating launch's by its item, 0 where that is none */ \
    XB(bool, partsApart, (), return false, false, "fcptPartsApart()") \
    X(uint, partingTurn, (uint k), return UINT_MAX, "0xFFFFFFFFu", "fcptPartingTurn($0)") \
    X(void, addParting, (int2 p, float4 parting), , "_ = $1", "fcptAddParting($0, $1)") \
    X(void, storeParting, (uint item, float4 parting), , "_ = $1", "fcptStoreParting($0, $1)") \
    XC(Shift, walkRegenCallable, (Domain dom, Reservoir r, float scale, inout Selection sel), return Shift(float3(0.0f), 0.0f), "fcptWalkRegen($0, $1, $2, $3)")
#define SCENE_DEF(T, N, P, D, ...) public T N P { D; }
#define SCENE_OVR_HOOK(T, N, P, D, W, C) SCENE_HOOK(T, N, P, W, C, override)
#define SCENE_OVR_CUDA(T, N, P, D, C) SCENE_CUDA(T, N, P, C, override)
#define SCENE_OVR_BOOL(T, N, P, D, W, C) SCENE_BOOL(T, N, P, W, C, override)
public interface IScene {
    SCENE_LIST_1(SCENE_DECL, SCENE_DECL)
    public uint bounceLimits();
    // Hair's baked far field: throughput, PDF and a sampled direction; none where FK_HAIR leaves hair out
#ifdef FK_HAIR
    public SampleBSDF connectHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, float3 out_dir) {
        return connectBakedHair(this, hair, albedo, tint, in_dir, out_dir);
    }
    public SampleBSDF sampleHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, uint random_state) {
        return sampleBakedHair(this, hair, albedo, tint, in_dir, random_state);
    }
#else
    public SampleBSDF connectHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, float3 out_dir) { return SampleBSDF(); }
    public SampleBSDF sampleHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, uint random_state) { return SampleBSDF(); }
#endif
    // Of a regenerating launch: whether item's pixel's paths part too wide past dispersive glass, by its samples of earlier
    // launches; what a path of it tells: that it met such glass, then that it parted too wide
    public bool foresees(uint item) { return false; }
    public void foretell(uint item, bool wide) {}
    public float clearRoughness() { return -1.0f; }
    // Optional exact analytic free-flight (or survival weight replay to stop_t when replay_through); false leaves state
    public bool analyticFlight(uint filling, bool is_alone, float3 origin, float3 direction, float distance,
        float stop_t, bool replay_through, inout uint state, inout float along, inout float3 weight,
        inout Medium medium) {
        return false;
    }
    // Optional in-place pass for a varying volume-only face (coverage 0, non-zero majorant): fills key, alone slot, face normal
    public bool volumePass(Hit hit, out float3 face_n, out uint fills, out bool alone) {
        face_n = float3(0.0f);
        fills = UINT_MAX;
        alone = false;
        return false;
    }
#ifdef FK_RESTIR_PASSES
    SCENE_PASSES(SCENE_DECL, SCENE_DECL, SCENE_DECL)
    SCENE_REGEN(SCENE_DEF, SCENE_DEF, SCENE_DEF)
#ifdef FK_WAVE
    SCENE_WAVE(SCENE_DECL)
#endif
#ifdef FK_BDPT
    SCENE_BDPT(SCENE_DECL)
#endif
#endif
}

#define SCENE_HOOK(T, N, P, W, C, ...) __target_intrinsic(wgsl, W) __target_intrinsic(cuda, C) __VA_ARGS__ public T N P;
#define SCENE_CUDA(T, N, P, C, ...) __target_intrinsic(cuda, C) __VA_ARGS__ public T N P;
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
    [ForceInline] override public float clearRoughness() {
        __target_switch {
        case cuda: __intrinsic_asm "fcptClearRoughness()";
        case cpp:
            __requirePrelude("static float fkClearRoughness = -1.0f;\n");
            __intrinsic_asm "(fkClearRoughness)";
        default: return -1.0f;
        }
    }
#ifdef FK_CPU
    // The CPU tests' own hair: declared without a body, its intrinsic making Slang call the tests' C++ symbol
    __target_intrinsic(wgsl, "SampleBSDF()")
    override public SampleBSDF connectHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, float3 out_dir);
    __target_intrinsic(wgsl, "SampleBSDF()")
    override public SampleBSDF sampleHair(float3 hair, float3 albedo, float3 tint, float3 in_dir, uint random_state);
    __target_intrinsic(wgsl, "false")
    override public bool analyticFlight(uint filling, bool is_alone, float3 origin, float3 direction, float distance,
        float stop_t, bool replay_through, inout uint state, inout float along, inout float3 weight,
        inout Medium medium);
    __target_intrinsic(wgsl, "false")
    override public bool volumePass(Hit hit, out float3 face_n, out uint fills, out bool alone);
#else
    [ForceInline] override public bool analyticFlight(uint filling, bool is_alone, float3 origin, float3 direction,
        float distance, float stop_t, bool replay_through, inout uint state, inout float along, inout float3 weight,
        inout Medium medium) {
        __target_switch {
        case cuda: __intrinsic_asm "fcptAnalyticFlight($0, $1, $2, $3, $4, $5, $6, $7, $8, $9, $10)";
        default: return false;
        }
    }
    [ForceInline] override public bool volumePass(Hit hit, out float3 face_n, out uint fills, out bool alone) {
        __target_switch {
        case cuda: __intrinsic_asm "fcptVolumePass($0, $1, $2, $3)";
        default: face_n = float3(0.0f); fills = UINT_MAX; alone = false; return false;
        }
    }
#endif
#ifdef FK_RESTIR_PASSES
    SCENE_PASSES(SCENE_HOOK, SCENE_CUDA, SCENE_BOOL)
    SCENE_REGEN(SCENE_OVR_HOOK, SCENE_OVR_CUDA, SCENE_OVR_BOOL)
    SCENE_BOOL(bool, foresees, (uint item), false, "fcptForesees($0)", override)
    SCENE_HOOK(void, foretell, (uint item, bool wide), "", "fcptForetell($0, $1)", override)
#ifdef FK_WAVE
    SCENE_WAVE(SCENE_CUDA)
#endif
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
// Where along d from c, in cells, a ray enters and leaves its cells' [0, w]^3, both alike where it misses them
float2 cellsSpan(float4 c, float3 d) {
    const float3 v = select(float3(1e-30f), d, d != 0), lo = -c.xyz / v, hi = (c.w - c.xyz) / v;
    const float enter = max(0.0f, max(min(lo.x, hi.x), max(min(lo.y, hi.y), min(lo.z, hi.z))));
    return float2(enter, max(enter, min(max(lo.x, hi.x), min(max(lo.y, hi.y), max(lo.z, hi.z)))));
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
// Dual-grid DDA tracking when both x and y vary and y has a grid the ray hits: walks both grids to the earlier cell or
// box boundary, carrying optical depth across bound changes, and skips a slot's mediumAt when its local bound is <= 0
float trackDual<S: IScene>(S scene, inout Medium medium, uint2 materials, float3 origin, float3 direction,
    float distance, inout uint state, inout float3 weight, inout float3 glowed, MediumRay ray, bool passing,
    bool absorbing, float stored, float added, float2 gx, int nx, int3 cx, int3 sx, float3 dx, float3 nx_t,
    float4 cy, float3 ey, float enter, float leave) {
    int3 cell_x = cx;
    float3 next_x = nx_t;
    const float3 dy = ey - cy.xyz;
    const bool3 my = abs(dy) > 1e-30f;
    const float3 vy = select(float3(1.0f), dy, my);
    const float3 delta_y = select(float3(1e30f), abs(1.0f / vy), my);
    const int3 step_y = select(int3(0), int3(sign(dy)), my);
    const int ny = int(cy.w);
    int3 cell_y = clamp(int3(floor(cy.xyz + dy * enter)), int3(0), int3(ny - 1));
    float3 next_y = select(float3(1e30f), (float3(cell_y) + float3(dy > 0.0f) - cy.xyz) / vy, my);
    float along = 0.0f;
    for (float depth = -log(1.0f - random(state));;) {
        const bool within_x = along >= gx.x && all(uint3(cell_x) < uint(nx));
        const bool adds = along >= enter && along < leave;
        const bool within_y = adds && all(uint3(cell_y) < uint(ny));
        const float first_x = min(next_x.x, min(next_x.y, next_x.z));
        const float first_y = min(next_y.x, min(next_y.y, next_y.z));
        float bx = abs(stored), by = 0.0f;
        if (within_x) bx = scene.majorantCell(materials.x, uint((cell_x.z * nx + cell_x.y) * nx + cell_x.x));
        if (within_y) by = scene.majorantCell(materials.y, uint((cell_y.z * ny + cell_y.y) * ny + cell_y.x));
        else if (adds) by = added;
        const float bound = bx + by;
        float end = select(select(1e30f, leave, along < leave), enter, along < enter);
        if (within_x) end = min(end, first_x);
        else if (nx > 0 && along < gx.x) end = min(end, gx.x);
        if (within_y) end = min(end, first_y);
        if (end < 1e30f && !(bound * (max(end, along) - along) > depth)) {
            depth -= bound * (max(end, along) - along);
            along = max(end, along);
            if (!(along < distance)) return along;
            if (within_x && end == first_x) {
                cell_x += select(int3(0), sx, next_x == first_x);
                next_x += select(float3(0.0f), dx, next_x == first_x);
            }
            if (within_y && end == first_y) {
                cell_y += select(int3(0), step_y, next_y == first_y);
                next_y += select(float3(0.0f), delta_y, next_y == first_y);
            }
            continue;
        }
        if (!(bound > 0.0f)) return distance;
        along += depth / bound;
        if (!(along < distance)) return along;
        float3 glow = float3(0.0f, 0.0f, 0.0f), lone = float3(0.0f, 0.0f, 0.0f);
        Medium at = {}, part = {};
        if (bx > 0.0f) at = scene.mediumAt(materials.x, origin + direction * along, direction, ray, glow);
        if (adds && by > 0.0f) part = scene.mediumAt(materials.y, origin + direction * along, direction, ray, lone);
        const float own = (at.scatter.x + at.scatter.y + at.scatter.z) / 3.0f,
            theirs = (part.scatter.x + part.scatter.y + part.scatter.z) / 3.0f;
        glowed = glowed + weight * (glow + lone) / bound;
        const float mean = select(own + theirs, 0.0f, passing);
        if (random(state) * bound < mean) {
            const bool chosen = random(state) * mean < theirs || !(own > 0.0f);
            weight = weight * select(at.scatter, part.scatter, chosen) / select(own, theirs, chosen);
            medium = Medium(at.scatter, at.extinction, select(at.g, part.g, chosen));
            return along;
        }
        weight = weight * (float3(1.0f, 1.0f, 1.0f) * bound - (at.extinction + part.extinction)
            + select(float3(0.0f, 0.0f, 0.0f), at.scatter + part.scatter, absorbing)) / (bound - mean);
        if (passing && all(weight == float3(0.0f, 0.0f, 0.0f))) return distance;
        depth = -log(1.0f - random(state));
    }
}
float3 analyticThrough<S: IScene>(S scene, uint filling, bool is_alone, float3 origin, float3 direction,
    float distance, float stop_t, uint state_a0, inout Medium m_at) {
    uint sa = state_a0;
    float dt = stop_t;
    float3 wt = float3(1.0f, 1.0f, 1.0f);
    scene.analyticFlight(filling, is_alone, origin, direction, distance, stop_t, true, sa, dt, wt, m_at);
    return wt;
}
float track<S: IScene>(S scene, inout Medium medium, uint2 materials, float3 origin, float3 direction, float distance,
    inout uint state, inout float3 weight, inout float3 glowed, MediumRay ray, bool passing = false,
    bool absorbing = false) {
    uint material = select(UINT_MAX, materials.x, fillVarying(materials.x));
    bool alone = fillVarying(materials.y);
    const bool apart = material == UINT_MAX;  // The medium around constant
    float limit = distance, stored = 0;
    if (apart && !passing && any(medium.scatter > 0))
        limit = min(distance, scatterDistance(medium.scatter, 3 * random(state)));
    const float3 lost = medium.extinction - select(float3(0, 0, 0), medium.scatter, absorbing);
    // Analytic free-flight and min-distance competition: skip DDA/null steps on analytic media and dual-grid overlap
    bool ax = false, ay = false;
    uint state_a0 = 0u;
    float ta = distance;
    float3 wa = float3(1.0f, 1.0f, 1.0f);
    Medium ma = medium;
    if (!passing && !absorbing) {
        if (material != UINT_MAX) {
            state_a0 = state;
            ax = scene.analyticFlight(material, false, origin, direction, distance, distance, false, state, ta, wa, ma);
        }
        if (ax) {
            if (!alone) {
                weight = weight * wa;
                if (ta < distance) medium = ma;
                return ta;
            }
            const float clip_y = min(distance, ta);
            float ty = clip_y;
            float3 wy = float3(1.0f, 1.0f, 1.0f);
            Medium my = medium;
            if (scene.analyticFlight(materials.y, true, origin, direction, clip_y, clip_y, false, state, ty, wy, my)) {
                if (ty < clip_y) {
                    Medium mx_at = medium;
                    weight = weight * wy * analyticThrough(scene, material, false, origin, direction, distance, ty, state_a0, mx_at);
                    medium = Medium(mx_at.scatter, mx_at.extinction, my.g);
                    return ty;
                }
                weight = weight * wa * wy;
                if (ta < distance) medium = ma;
                return ta;
            }
            limit = clip_y;
            material = UINT_MAX;
        } else if (alone) {
            const float span_y = select(distance, limit, apart);
            state_a0 = state;
            ta = span_y;
            ay = scene.analyticFlight(materials.y, true, origin, direction, span_y, span_y, false, state, ta, wa, ma);
            if (ay) {
                if (apart) {
                    if (ta < limit) {
                        weight = weight * wa * flightThrough(medium.scatter, lost, ta, false);
                        medium.g = ma.g;
                        return ta;
                    }
                    if (limit < distance) weight = weight * wa * flightWeight(medium.scatter, lost, limit, true);
                    else weight = weight * wa * flightThrough(medium.scatter, lost, distance, false);
                    return limit;
                }
                limit = min(distance, ta);
                alone = false;
            }
        }
        if ((ax || ay) && !(limit > 0.0f)) {
            weight = weight * wa;
            if (ta < distance) {
                if (ay) {
                    float3 ignore_glow;
                    const Medium mx = scene.mediumAt(material, origin + direction * ta, direction, ray, ignore_glow);
                    medium = Medium(mx.scatter, mx.extinction, ma.g);
                } else medium = ma;
            }
            return ta;
        }
    }
    if (material != UINT_MAX) stored = scene.majorant(material);
    float added = 0;  // The volume alone's majorant, added to the bound of each cell; stored negative, a constant one's
    if (alone) added = scene.majorant(materials.y);
    const bool varies = added > 0;  // A varying volume alone, which its own cells bound
    added = abs(added);
    const float majorant = abs(stored) + added;
    // majorant = extinction, every collision real: weight *= at.scatter / majorant, glowed += weight * glow / majorant
    // passing => weight *= exp(-majorant * distance)
    if (stored < 0 && !alone && !absorbing && !ay) {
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
    // whole's before and past them; a free flight's optical depth carried across cells
    // In a medium of no key, a varying volume alone's cells; a constant one keeps its whole majorant, which each of its
    // cells would equal
    const uint keyed = select(select(UINT_MAX, materials.y, varies), material, material != UINT_MAX);
    float4 c = float4(0, 0, 0, 0), e = c;  // Of no key either (none alone in a medium of none), no cells asked
    if (keyed != UINT_MAX) {
        c = scene.majorantCells(keyed, origin);
        e = scene.majorantCells(keyed, origin + direction);
    }
    const float3 d = e.xyz - c.xyz;
    const bool3 move = abs(d) > 1e-30f;
    const float3 v = select(float3(1.0f), d, move), delta = select(float3(1e30f), abs(1.0f / v), move);
    const int3 step = select(int3(0), int3(sign(d)), move);
    const float2 grid = cellsSpan(c, d);
    const int n = int(select(0.0f, c.w, grid.y > grid.x));  // No cells for a ray that misses them
    int3 cell = clamp(int3(floor(c.xyz + d * grid.x)), int3(0), int3(n - 1));
    float3 next = select(float3(1e30f), (float3(cell) + float3(d > 0.0f) - c.xyz) / v, move);
    // A varying volume alone adds only inside its own box, its cells' [0, w]: a face of it a ray misses (one within
    // MARGIN of a vertex) leaves its slot set past the box, where it adds nothing
    float enter = 0, leave = 1e30f;
    if (alone) {
        float2 box = grid;  // Its cells the ones walked, asked already
        if (keyed != materials.y) {
            c = scene.majorantCells(materials.y, origin);
            e = scene.majorantCells(materials.y, origin + direction);
            box = cellsSpan(c, e.xyz - c.xyz);
        }
        if (c.w > 0) enter = box.x, leave = box.y;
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
    if (material != UINT_MAX && varies && c.w > 0 && leave > enter && enter < distance)
        return trackDual(scene, medium, materials, origin, direction, distance, state, weight, glowed, ray, passing,
            absorbing, stored, added, grid, n, cell, step, delta, next, c, e.xyz, enter, leave);
    float cell_bound = 0.0f;
    bool cell_loaded = false;
    float along = 0;
    for (float depth = -log(1 - random(state));;) {
        const bool within = along >= grid.x && all(uint3(cell) < uint(n));  // A cell below 0 wraps past n
        const bool adds = along >= enter && along < leave;
        const float first = min(next.x, min(next.y, next.z));
        // Each cell's bound, and the whole's past them, with the volume alone's majorant added inside its box
        float bound = abs(stored);
        if (within) {
            if (!cell_loaded) {
                cell_bound = scene.majorantCell(keyed, uint((cell.z * n + cell.y) * n + cell.x));
                cell_loaded = true;
            }
            bound = cell_bound;
        }
        if (adds && !(within && (apart || ax))) bound += added;
        float end = select(select(1e30f, leave, along < leave), enter, along < enter);  // Where the bound changes
        if (within) end = min(end, first);
        else if (along < grid.x) end = min(end, grid.x);
        if (end < 1e30f && !(bound * (max(end, along) - along) > depth)) {  // Through the cell or box, no collision
            depth -= bound * (max(end, along) - along), along = max(end, along);
            if (!(along < limit)) break;
            if (within && end == first) {
                cell += select(int3(0), step, next == first), next += select(float3(0), delta, next == first);
                cell_loaded = false;
            }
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
        else if ((ax || ay) && any(glow != float3(0.0f))) {
            Medium m_at = medium;
            glow = glow * analyticThrough(scene, select(materials.y, materials.x, ax), !ax, origin, direction,
                distance, along, state_a0, m_at);
        }
        glowed = glowed + glow;
        const float mean = select(own + theirs, 0.0f, passing);
        if (random(state) * bound < mean) {
            const bool chosen = random(state) * mean < theirs;  // The volume alone's scattering
            weight = weight * select(at.scatter - part.scatter, part.scatter, chosen) / select(own, theirs, chosen);
            if (ax) {
                Medium mx_at = medium;
                weight = weight * analyticThrough(scene, materials.x, false, origin, direction, distance, along,
                    state_a0, mx_at);
                medium = Medium(mx_at.scatter, mx_at.extinction, part.g);
                return along;
            }
            if (ay) {
                Medium my_at = medium;
                weight = weight * analyticThrough(scene, materials.y, true, origin, direction, distance, along,
                    state_a0, my_at);
                medium = at;
                return along;
            }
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
    if (ax || ay) {
        weight = weight * wa;
        if (ta < distance) {
            if (ay) {
                float3 ignore_glow;
                const Medium mx = scene.mediumAt(material, origin + direction * ta, direction, ray, ignore_glow);
                medium = Medium(mx.scatter, mx.extinction, ma.g);
            } else medium = ma;
        }
        return ta;
    }
    if (!apart) return along;
    if (limit < distance) weight = weight * flightWeight(medium.scatter, lost, limit, true);
    else weight = weight * flightThrough(medium.scatter, lost, distance, passing);
    return limit;
}
// T = exp(-extinction * (to - from)), absorbing alone exp(-(extinction - scatter) * (to - from))
// Varying: ratio tracking; without glow, two overlapping varying media factor as T(x + y) = T_x * T_y
public float3 passing<S: IScene>(S scene, Medium medium, uint2 material, float3 origin, float3 direction, float from,
    float to, inout uint state, MediumRay ray, bool absorbing = false) {
    float3 glowed = float3(0, 0, 0);
    if (scene.mediaUsed() && scene.varyingUsed() && fillVarying(material.x) && fillVarying(material.y)) {
        float3 passed = float3(1.0f, 1.0f, 1.0f);
        const float3 start = origin + direction * from;
        const float span = to - from;
        track(scene, medium, uint2(material.x, UINT_MAX), start, direction, span, state, passed, glowed, ray, true,
            absorbing);
        if (all(passed == float3(0.0f, 0.0f, 0.0f))) return passed;
        Medium clear = Medium(float3(0.0f), float3(0.0f), 0.0f);
        track(scene, clear, uint2(UINT_MAX, material.y), start, direction, span, state, passed, glowed, ray, true,
            absorbing);
        return passed;
    }
    return passing(scene, medium, material, origin, direction, from, to, state, ray, absorbing, glowed);
}
public float3 passing<S: IScene>(S scene, Medium medium, uint2 material, float3 origin, float3 direction, float from,
    float to, inout uint state, MediumRay ray, bool absorbing, inout float3 glowed) {
    if (!scene.mediaUsed() || !scene.varyingUsed() || !anyFillVarying(material))
        return exp(select(medium.extinction * (from - to), (medium.scatter - medium.extinction) * (to - from),
            absorbing));
    float3 passed = float3(1, 1, 1);
    track(scene, medium, material, origin + direction * from, direction, to - from, state, passed, glowed, ray, true,
        absorbing);
    return passed;
}

[ForceInline] func largest(v: float3) -> float { return max(max(abs(v.x), abs(v.y)), abs(v.z)); }
func largest(corners: float3x3) -> float {
    return max(max(largest(corners[0]), largest(corners[1])), largest(corners[2]));
}
// A ray's end p on a face, off it along n: a hit errs off its triangle by its corners' coordinates' and the ray's length's
// rounding, whose largest and sum with it size is, so that a ray that ends or starts 2^-20 of that off the face, 16 u of
// float's rounding u = 2^-24, doesn't meet it nor one it lies in, and meets every other one between
[ForceInline] func offFace(p: float3, n: float3, size: float) -> float3 {
    return p + FACE_ROUNDING * size * n;
}
// The largest coordinate a surface of the scene can have, 0 where the host doesn't tell
func sceneSize<S: IScene>(scene: S) -> float {
    let sphere: float4 = scene.sceneSphere();
    return select(0.0f, largest(sphere.xyz) + sphere.w, sphere.w > 0.0f);
}

// Shadow test from origin lifted along lift_n over light_dir to its end, off any face there (light, the hit it ends on,
// skipped): the light sample's, and bidirectional tracing's connections'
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
        transmitted = scene.shadowTransmittanceIn(light_ray, length(light_dir),
            select(context.extinction_behind, context.extinction_front, front),
            select(context.fillings.xy, context.fillings.zw, front), random_state, context.depth, context.lobe,
            context.surface && !context.fiber, context.length, context.width, left, light);
    }
    return transmitted;
}

// A leaf's triangle, rectangle or ellipse about t[0], half axes t[1] - t[0] and t[2] - t[0]; a soft lamp's (shape 3)
// its disk facing p, sampled and weighed as an ellipse: emitting its radiance toward p, the pdf alone carrying the
// disk's cosine, as Cycles' (Ng = -D)
[ForceInline] func leafTriangle<S: IScene>(scene: S, leaf: uint4, lamp: bool) -> uint {
    if (lamp) return UINT_MAX;
    return scene.triangleOffset(leaf.y) + leaf.z;
}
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

// MET_* of a light, noHit() for the sky, along ray at a length past which it lies: of every surface between, met one by one
// as a path passes them, but lamps; SMS's casters too, as it brings their bent light alone. A light sample's weight against a path that
// can't bring its light would be light lost, the more the brighter other lights are, by which the tree picks it; and light
// twice, were it whole where the path keeps its share: so both ask here
[noinline] func metBy<S: IScene>(scene: S, ray: Ray, length: float, surface: bool, own: Hit, light: Hit) -> uint {
    var met: uint = 0u;
    var from: Ray = ray;
    var rest: float = length;
    var off: bool = surface;
    var left: Hit = own;
    let kind: uint = scene.passingKind(light);
    // Only a surface that glows can be the light's own object: before a lamp or the sky, which a lamp without shadows
    // reaches through all that lies between, nothing past the first that every kind meets changes the answer
    let most: uint = select(MET_KINDS, MET_GLOW, light.instance_index != UINT_MAX && light.is_point_light == 0u);
    while (met < most) {
        let hit: Hit = scene.traverseInstanceBVH(from, false, rest, off, left, false, kind, 0.0f);
        if (hit.instance_index == UINT_MAX || !(hit.distance < rest)) {
            break;
        }
        if (hit.is_point_light == 0u) met |= scene.shadowless(hit, light);
        from.origin += hit.distance * from.unit_direction;
        rest -= hit.distance;
        off = true;
        left = hit;
    }
    return met;
}
// metBy of the sky toward dir from a surface
func skyPast<S: IScene>(scene: S, origin: float3, HELD surface: Surface, is_inside: bool, dir: float3) -> uint {
    let inside: bool = is_inside != wrongSide(is_inside, false, dir, surface.geometry_n);
    return metBy(scene, Ray(origin + surface.geometry_offset * select(1.0f, -1.0f, inside) * liftNormal(scene, surface), dir),
        POW32, true, noHit(), noHit());
}
// Whether paths of a kind of rays bring a light too, by metBy
[ForceInline] func metAlso(met: uint, kind: uint) -> bool {
    return (met & ~(HIDDEN_CLEAR >> 4u)) < MET_GLOW && ((met >> (kind / 6u)) & 1u) == 0u;
}

[ForceInline] func descendLightTree<S: IScene, let IGNORE_CONE: bool = false>(scene: S, origin: float3, normal: float3,
    inout pick: float, out probability: float) -> uint4 {
    probability = 1.0f;
    var n: uint = 0u;
    var leaf: uint4 = scene.lightNode(0u);
    while (leaf.x == 0u) {
        let second: uint = scene.lightSecond(n);
        var b0: LightBounds = scene.lightBounds(n + 1u);
        var b1: LightBounds = scene.lightBounds(second);
        if (IGNORE_CONE) { b0.cos_theta_o = -1.0f; b1.cos_theta_o = -1.0f; }
        let child: uint = pickChild(b0, b1, origin, normal, pick, probability);
        // Left by its one end, not returned from: a GPU's threads, which leave after different steps, run on together
        if (child > 1u) { probability = 0.0f; break; }
        n = select(n + 1u, second, child == 1u);
        leaf = scene.lightNode(n);
    }
    var root: LightBounds = scene.lightBounds(0u);
    if (IGNORE_CONE) root.cos_theta_o = -1.0f;
    if (probability > 0.0f && n == 0u && !(importance(root, origin, normal) > 0.0f)) probability = 0.0f;
    return leaf;
}

// Light sampling: a light picked by the light tree, P(light) the product of child shares down to it
// Triangle, a lamp's rectangle, ellipse or soft disk (leaf.w 1, 2, 3) about t[0]: uniform point,
// PDF = solidAngle(P(light))
// Sphere: uniform in its cone, PDF = P(light) * sphereDensity
// alone: weighed against paths alone, not bidirectional tracing's strategies
// radiance = L * T / PDF; sided: light all around, origin lifted to the light's side of the face
[noinline] public func sampleLightTree<S: IScene>(scene: S, origin: float3, smooth_n: float3, geometry_n: float3, geometry_offset: float, sided: bool, init_random_state: uint
    , HELD context: ShadowContext, alone: bool = true
    ) -> TreeSample {
    let random_pick: Random = draw(init_random_state, NOISE_LIGHT_PICK);
    // The point's draws, a sphere's or a triangle's, past the descent
    var sample: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f);
    let normal: float3 = select(smooth_n, float3(0.0f), sided);
    var lift_n: float3 = smooth_n;
    var start: float3 = origin + geometry_offset * lift_n;
    var pick: float = random_pick.value;
    var probability: float;
    let leaf: uint4 = descendLightTree(scene, origin, normal, pick, probability);
    if (probability == 0.0f) return sample;
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    var shadow: float3;
    var emitter: Hit = noHit();
    var emitter_point: float3 = float3(0.0f);
    var delta_denom: float = 0.0f;
    let soft_delta: bool = lamp && shape == 3u && !(scene.light(leaf.y).variance > 0.0f);
    if (lamp && (shape == 0u || soft_delta)) {
        let light: Light = scene.light(leaf.y);
        // A sphere, which the face's plane may cut, drawn from the unlifted point and lifted to the side drawn
        if (sided) {
            lift_n = smooth_n * sign(dot(geometry_n, light.position - origin));
            start = origin + select(geometry_offset, 0.0f, light.variance > 0.0f) * lift_n;
        }
        if (light.variance == 0.0f) {
            // Delta light at the center: radiance / PDF = I / (d^2 * P(light)), density 0 (no competing path)
            let to_light: float3 = light.position - start;
            let d2: float = dot(to_light, to_light);
            if (!(d2 > 0.0f)) return sample;
            sample.dir = to_light * rsqrt(d2);
            shadow = sample.dir * shadowLength(to_light);
            if (fullTarget()) {
                emitter = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);
                emitter_point = light.position;
                delta_denom = d2 * probability;
            } else {
                sample.radiance = light.color * light.intensity / (d2 * probability);
            }
        } else {
            let random_uv: float2 = drawPair(init_random_state, NOISE_LIGHT_U);
            sample.dir = sampleSphere(light.position, light.variance, start, random_uv.x, random_uv.y);
            sample.density = probability * sphereDensity(light.position, light.variance, start);
            shadow = sample.dir * raySphere(light.position, light.variance, Ray(start, sample.dir), POW32);
            emitter = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);
            emitter_point = start + shadow;
            // Into the lamp, which blocks nothing, by the rounding: a wall touching it lies before the end
            shadow *= 1.0f + FACE_ROUNDING;
            if (sided) lift_n = smooth_n * sign(dot(geometry_n, sample.dir));
        }
    } else {
        let triangle_index: uint = leafTriangle(scene, leaf, lamp);
        let t: float3x3 = lightShape(scene, leaf, triangle_index, shape, start);
        // Uniform point on the triangle: (1 - sqrt(u), sqrt(u) * (1 - v), sqrt(u) * v); about t[0] on a rectangle at
        // (2 * u - 1, 2 * v - 1), on an ellipse at sqrt(u) (cos, sin)(2 * PI * v)
        let random_uv: float2 = drawPair(init_random_state, NOISE_LIGHT_U);
        var uv: float2;
        let point: float3 = shapePoint(t, shape, random_uv, uv);
        let normal: float3 = cross(t[1] - t[0], t[2] - t[0]);
        if (lamp && !(dot(normal, point - origin) > 0.0f)) return sample;
        if (sided) {
            lift_n = smooth_n * sign(dot(geometry_n, point - origin));
            start = origin + geometry_offset * lift_n;
        } else if (!(dot(smooth_n, point - origin) > 0.0f)) return sample;
        emitter = Hit(uv, leaf.y, triangle_index, uint(lamp), 0.0f);
        emitter_point = point;
        sample.dir = normalize(point - start);
        sample.density = solidAngle(probability, normal * areaOver(shape), point - start);
        // A flat lamp may lie on a wall, whose hits err by its size, at most the scene's; where that isn't told, short of
        // it by a margin
        let size: float = select(largest(t), sceneSize(scene), lamp);
        if (size > 0.0f) shadow = offFace(point, normalize(normal) * sign(dot(normal, start - point)),
            size + length(point - start)) - start;
        else shadow = sample.dir * shadowLength(point - start);
    }
    let transmitted: float3 = lightTransmittance(scene, origin, lift_n, geometry_offset, shadow, context,
        init_random_state, emitter);
    if (emitter.instance_index != UINT_MAX && (!scene.shadowFirst() || !all(transmitted == float3(0.0f)))) {
        let surface: Surface = scene.lightSurfaceAt(emitter, emitter_point, init_random_state, sample.dir,
            context.depth, length(emitter_point - origin));
        let denom: float = select(sample.density, delta_denom, delta_denom > 0.0f);
        sample.radiance = select(emitted(scene, surface.material.emissive, sample.dir, surface.smooth_n), float3(0.0f), surface.skip) / denom;
    }
    sample.radiance = select(sample.radiance * transmitted, float3(0.0f), all(transmitted == float3(0.0f)));
    var met: uint = 0u;
    if (scene.shadowlessUsed() && alone && sample.density > 0.0f && any(sample.radiance != float3(0.0f))) {
        var from: Hit = noHit();
        if (context.fiber) from = context.own;
        met = metBy(scene, Ray(origin + geometry_offset * lift_n, normalize(shadow)), shadowLength(shadow),
            context.surface && !context.fiber, from, emitter);
        if (met >= MET_GLOW) sample.radiance = float3(0.0f);
        // No path competes with it, as with a delta light's
        if (met != 0u && !scene.veiledUsed()) sample.density = 0.0f;
    }
    // The kinds of rays the light is hidden from in its density's last four bits, a millionth of it, and before them those
    // that don't compete with it, all less than 2^-15 of it: lightVeils takes them out again
    if (scene.veiledUsed()) {
        var own: Hit = emitter;
        if (lamp) own = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);  // One without size has no hit
        sample.density = asfloat((asuint(sample.density) & ~select(MET_KINDS, 255u, scene.shadowlessUsed())) | scene.lightHidden(own)
            | ((met & MET_KINDS) << 4u));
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

[ForceInline] func descendLightTrail<S: IScene, let PROB: bool>(scene: S, slot: uint, origin: float3, smooth_n: float3,
    out probability: float, out held: bool, out n: uint) -> uint4 {
    let trail_texel: uint4 = scene.lightTrail(slot);
    var trail: uint2 = trail_texel.xy;
    probability = 1.0f;
    n = 0u;
    var leaf: uint4 = scene.lightNode(0u);
    while (leaf.x == 0u) {
        let second: uint = scene.lightSecond(n);
        if (PROB) probability *= childShare(scene.lightBounds(n + 1u), scene.lightBounds(second), origin, smooth_n, trail.x & 1u);
        n = select(n + 1u, second, (trail.x & 1u) == 1u);
        trail = uint2((trail.x >> 1u) | (trail.y << 31u), trail.y >> 1u);
        leaf = scene.lightNode(n);
    }
    held = scene.slotLeaf(n, slot, trail_texel);
    return leaf;
}

// PDF = solidAngle(P(light)) or P(light) * sphereDensity, P(light) the product of child shares down the trail
// of slot j; with no smooth_n, all around
public func lightPdf<S: IScene, let REGEN: bool>(scene: S, origin: float3, smooth_n: float3, start: float3, j: uint,
    light_point: float3) -> float {
    if (j == UINT_MAX) {
        return 0.0f;
    }
    var probability: float; var held: bool; var n: uint;
    let leaf: uint4 = descendLightTrail<S, true>(scene, j, origin, smooth_n, probability, held, n);
    if (!held || !(importance(scene.lightBounds(n), origin, smooth_n) > 0.0f) || (dot(smooth_n, smooth_n) > 0.0f && !(dot(smooth_n, light_point - origin) > 0.0f))) {
        return 0.0f;
    }
    let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
    let shape: uint = select(0u, leaf.w, scene.lampsUsed());
    if (lamp && (shape == 0u || shape == 3u)) {
        let light: Light = scene.light(leaf.y);
        if (!(light.variance > 0.0f)) return probability;
        if (shape == 0u) return probability * sphereDensity(light.position, light.variance, start);
    }
    let t: float3x3 = lightShape(scene, leaf, leafTriangle(scene, leaf, lamp), shape, start);
    return solidAngle(probability, cross(t[1] - t[0], t[2] - t[0]) * areaOver(shape), light_point - start);
}

// The leaf where the trail of a light's slot ends, w a lamp's shape: 0 ball, 1 rectangle, 2 ellipse, 3 soft; held where it is
// the light's, as light sampling draws it
func lightLeaf<S: IScene>(scene: S, slot: uint, out held: bool) -> uint4 {
    var unused_prob: float; var unused_n: uint;
    return descendLightTrail<S, false>(scene, slot, float3(0.0f), float3(0.0f), unused_prob, held, unused_n);
}

// Whether a lamp met at p, past others on the ray from a vertex at from, is a ball met where the ray entered it already:
// 2 h before p, h = dot(p - center, dir), nearer than the vertex; a flat or soft lamp is met once
func lampLeft<S: IScene>(scene: S, HELD hit: Hit, p: float3, dir: float3, from: float3) -> bool {
    let h: float = dot(p - scene.light(hit.instance_index).position, dir);
    var j: uint = 0u;
    if (flatLampsFeature()) j = scene.lightSlot(hit);
    if (!(h > 0.0f && 2.0f * h < distance(p, from)) || j == UINT_MAX) {
        return false;
    }
    if (!flatLampsFeature()) return true;
    var held: bool;
    return lightLeaf(scene, j, held).w == 0u;
}

// throughput * PDF_hair = f * cos, radiance = L / PDF_light
// w_light = PDF_light^2 / (PDF_light^2 + PDF_hair^2) = 1 / (1 + PDF_hair^2 / PDF_light^2)
// Delta lights or no competing sample: w_light = 1
func hairLight<S: IScene>(scene: S, HELD surface: Surface, in_dir: float3, HELD light: TreeSample, competing: bool) -> float3 {
    let l: SampleBSDF = scene.connectHair(surfaceHair(surface), surface.material.albedo, surface.material.specular_tint, in_dir, light.dir);
    return l.throughput * l.pdf / select(1.0f, 1.0f + l.pdf * l.pdf / (light.density * light.density), competing && light.density > 0.0f) * light.radiance;
}

// A mix's lobes toward dir, out of line
[noinline] func mixLobes(in_dir: float3, dir: float3, smooth_n: float3, offset: uint, count: uint, wavelength: float,
    refracted: bool, random_state: uint, out terms: float3[6], out pdfs: float[6], out density: float, out rough: bool) {
    closuresLobes(in_dir, dir, smooth_n, offset, count, wavelength, refracted, random_state, terms, pdfs, density, rough);
}
[noinline] func mixLobesClear(in_dir: float3, dir: float3, smooth_n: float3, offset: uint, count: uint,
    wavelength: float, refracted: bool, random_state: uint, out terms: float3[6], out pdfs: float[6],
    out density: float, out rough: bool, clear_r: float) {
    closuresLobes(in_dir, dir, smooth_n, offset, count, wavelength, refracted, random_state, terms, pdfs, density,
        rough, clear_r);
}

// What rough glass's facets bounce on toward a light sample of PDF density, over it, weighed as glassToward does
// glassToward of a surface, or of a mix's rough glass closures by their weights. Of closure k, picked with the share s = w_k / W, a
// sampled ray has the density s * p, so its light sample is weighed by density / s against p
// => w_k * p / (1 + (s * p / density)^2) a lamp's, w_k * p / (density + s * p) = W * p / (density / s + p) a sky's
func facetsToward(in_dir: float3, dir: float3, HELD_SURF surface: Surface, wavelength: float, eta: float2, refracted: bool,
    HELD facets: Facets, density: float, competing: bool, sky: bool, clear_r: float = -1.0f) -> float3 {
    let mixed: bool = isMixed(surface);
    let offset: uint = surfaceClosureOffset(surface);
    let count: uint = select(1u, surfaceClosureCount(surface), mixed);
    var total: float = 1.0f;
    if (mixed) {
        total = 0.0f;
        for (var k: uint = 0u; k < count; k++) total += closureWeight(offset, k);
    }
    // One glassToward for a surface of its own and the closures of a mix, whose locals OptiX would keep for each apart
    var f: float3 = float3(0.0f);
    for (var k: uint = 0u; k < count; k++) {
        var material: Material = surface.material;
        var at: float2 = eta;
        var weight: float = 1.0f;
        if (mixed) {
            material = closureAt(offset, k, surfaceFlipped(surface));
            at = wavelengthEta(material, dot(surface.smooth_n, negate(in_dir)), wavelength);
            weight = closureWeight(offset, k);
        }
        if (!(weight > 0.0f) || !bouncesOn(material, at.x, at.y) || clearGlass(material, refracted, clear_r)
            || (mixed && coatCovers(material, surface.random_state))) continue;
        // Few facets of a smooth face stop a ray: asked by their share, at its inverse weight, not at every light sample
        let chance: float = bouncesAsked(material, at.x, at.y, dot(surface.smooth_n, in_dir));
        if (chance < 1.0f && !(pcg(stream(surface.random_state, STREAM_ASKED + k)).value < chance)) continue;
        var drawn: Facets = facets;
        if (mixed) drawn = pathFacets(in_dir, surface.smooth_n, material, surface.random_state, wavelength);
        f += select(weight, total, sky) / chance * glassToward(in_dir, dir, surface.smooth_n, material, at.x, at.y, refracted,
            drawn, surface.random_state, density * total / weight, competing, sky);
    }
    return f;
}

[ForceInline] func misDiv(pdf: float, density: float, competing: bool, sky: bool) -> float {
    let ratio: float = select(0.0f, pdf / density, competing && density != 0.0f);
    return select(1.0f + ratio * ratio, select(0.0f, pdf, competing) + density, sky);
}
[ForceInline] func grooveRoulette(inout throughput: float3, state: uint, cap: float) -> bool {
    let stays: float = min(max(throughput.x, max(throughput.y, throughput.z)), cap);
    if (!(pcg(stream(state, STREAM_RELIEF + 2u)).value < stays)) {
        throughput = float3(0.0f);
        return false;
    }
    throughput /= stays;
    return true;
}

// Takes a ray off the side m, met at the height, to the groove's other side, or false where it leaves,
// glass' lobe then by the side it ends on; at its bounce turn roulette, or RELIEF_MOST, may end it
[ForceInline] func reliefNext(glass: bool, inout m: float3, inout G: float3, inout height: float, inout state: uint,
    inout ray: SampleBSDF, inout crossed: bool, turn: uint) -> bool {
    if (glass && ray.refracted) {
        m = -m;
        G = negate(G);  // A call, which a consumer whose scene has no relief gives its constant
        height = 1.0f - height;
        crossed = !crossed;
    }
    let ahead: float = reliefAhead(m, G, height, ray.unit_direction);
    if (turn == RELIEF_MOST && ahead > 0.0f) {
        ray.unit_direction = normalize(G);
        ray.pdf = 0.0f;  // No light sample competes with it
    }
    if (turn == RELIEF_MOST || !(ahead > 0.0f)) {
        ray.pdf = - abs(ray.pdf);
        if (glass) {
            ray.refracted = crossed;
            let gloss: bool = ray.lobe == LOBE_REFRACT || ray.lobe == LOBE_REFLECT;
            if (gloss || ray.lobe == LOBE_DIFFUSE || ray.lobe == LOBE_DIFFUSE_TRANSMISSION || crossed)
                ray.lobe = select(select(LOBE_DIFFUSE, LOBE_DIFFUSE_TRANSMISSION, crossed), select(LOBE_REFLECT, LOBE_REFRACT, crossed), gloss);
        }
        return false;
    }
    height = ahead;
    m = G - m;
    state = pcg(state).state;
    return turn < RELIEF_BOUNCES || grooveRoulette(ray.throughput, state, 1.0f);
}
[ForceInline] func reliefNext(inout m: float3, inout G: float3, inout height: float, inout state: uint,
    inout ray: SampleBSDF, turn: uint) -> bool {
    var crossed: bool = false;
    return reliefNext(false, m, G, height, state, ray, crossed, turn);
}

#ifdef FK_BDPT
#define BDPT_ONLY(...) __VA_ARGS__
#define BDPT_COMMA(...) , __VA_ARGS__
#else
#define BDPT_ONLY(...)
#define BDPT_COMMA(...)
#endif
// What a side m sends of light arriving along in_dir toward a light sample, met there along l and its flux by over of toward's,
// accumulated into lit by bounce kind (rows 0 diffuse, 1 glossy, 2 transmission)
[ForceInline] func reliefSeen(in_dir: float3, l: float3, m: float3, material: Material, eta: float2, beyond: bool, past: bool,
    facets: Facets, state: uint, throughput: float3, over: float, hidden: uint, toward: Toward, inout lit: float3x3 BDPT_COMMA(slot_mask: uint = 63u)) {
    let density: float = toward.density / over;
    let w: float3 = throughput * select(over, 1.0f, toward.sky);
    var terms: float3[6];
    var pdfs: float[6];
    BSDF(in_dir, l, m, material, eta.x, eta.y, beyond, facets, state, terms, pdfs);
    let metal: bool = diffuseLobe(material) == LOBE_METAL;
    let glossy_toon: bool = toonLobe(material) == LOBE_TOON_GLOSSY;
    let bent: uint = select(BOUNCE_GLOSSY, BOUNCE_TRANSMISSION, past);
    let clear: bool = past && (hidden & HIDDEN_CLEAR) != 0u;
    if (!clear && bouncesOn(material, eta.x, eta.y) && ((hidden >> (bent / 6u)) & 1u) == 0u
        BDPT_ONLY(&& (slot_mask & 6u) != 0u)) {
        let g_lit: float3 = w * glassToward(in_dir, l, m, material, eta.x, eta.y, beyond, facets, state, density,
            toward.competing && metAlso(hidden >> 4u, bent), toward.sky);
        if (past) lit[2] += g_lit;
        else lit[1] += g_lit;
    }
    for (var k: uint = 0u; k < 6u; k++) {
        let kind: uint = select(bent, BOUNCE_DIFFUSE, !past && (k == 3u || (k == 4u && !glossy_toon) || (k == 0u && !metal)));
        if (!(pdfs[k] > 0.0f) || (clear && (k == 1u || k == 2u)) || ((hidden >> (kind / 6u)) & 1u) != 0u
            BDPT_ONLY(|| ((slot_mask >> k) & 1u) == 0u)) continue;
        let add: float3 = w * terms[k] * (pdfs[k] / misDiv(pdfs[k], density, toward.competing && metAlso(hidden >> 4u, kind), toward.sky));
        if (kind == BOUNCE_DIFFUSE) lit[0] += add;
        else if (kind == BOUNCE_GLOSSY) lit[1] += add;
        else lit[2] += add;
    }
}

// A ray off a groove that its other side stops, bounced on until it leaves, and what each bounce sends toward light samples
// by the way; its pdf as bounceOn's, 0 of a last lobe without spread
[noinline] func reliefOn(HELD_WGSL_SURF surface: Surface, first: SampleBSDF, wavelength: float, inout to: Toward[2],
    hidden: uint2) -> SampleBSDF {
    var G: float3 = surfaceRelief(surface);
    let mixed: bool = isMixed(surface);
    let passes: bool = surface.material.transmission > 0.0f || isTranslucent(surface.material);
    var ray: SampleBSDF = first;
    var m: float3 = surface.smooth_n;
    // Which side of the face m starts on, glass' indices by it; crossed: the ray's not the view's
    let started_in: bool = surface.material.transmission > 0.0f && dot(m, G) < 0.0f;
    let init_side: float = select(1.0f, -1.0f, passes && dot(m, G) < 0.0f);
    var crossed: bool = false;
    if (init_side < 0.0f) m = -m;
    var height: float = surfaceGroove(surface);
    var state: uint = stream(surface.random_state, STREAM_RELIEF + 1u);
    for (var i: uint = 0u; i <= RELIEF_MOST; i++) {
        if (!reliefNext(passes, m, G, height, state, ray, crossed, i)) return ray;
        let out_side: float = select(init_side, -init_side, crossed);
        var material: Material = surface.material;
        material.anisotropic_rotation *= out_side;
        var facets: Facets;
        var throughput: float3 = ray.throughput;
        if (mixed) {
            let raw: uint = surfaceClosureRaw(surface);
            let picked: ClosurePick = closuresPick(ray.unit_direction, m, surfaceClosureOffset(surface),
                select(raw, raw ^ CLOSURE_FLIP, out_side < 0.0f), wavelength, state);
            material = picked.material;
            facets = picked.facets;
            throughput *= picked.total;
        } else facets = pathFacets(ray.unit_direction, m, material, state, wavelength);
        let eta: float2 = wavelengthEta(material, - out_side * dot(m, ray.unit_direction), wavelength);
        [ForceUnroll] for (var k: uint = 0u; k < 2u; k++) {
            let beyond: bool = passes && dot(m, to[k].l) < 0.0f;
            let side: float = select(1.0f, -1.0f, beyond);
            if (to[k].density > 0.0f && !wrongSide(started_in, crossed != beyond, to[k].l, surface.geometry_n)
                && !(reliefAhead(side * m, side * G, select(height, 1.0f - height, beyond), to[k].l) > 0.0f)) {
                var s: float3x3 = {};
                reliefSeen(ray.unit_direction, to[k].l, m, material, eta, beyond, crossed != beyond, facets, state, throughput, 1.0f, select(hidden.x, hidden.y, k == 1u), to[k], s);
                to[k].lit += s[0] + s[1] + s[2];
            }
        }
        ray = sampleBSDF(ray.unit_direction, m, material, eta.x, eta.y, facets, state, float2(0.0f));
        ray.throughput *= throughput;
        if (all(ray.throughput == float3(0.0f))) return ray;
    }
    return ray;
}
[ForceInline] func reliefOn(HELD_WGSL_SURF surface: Surface, first: SampleBSDF, wavelength: float, inout toward: Toward,
    hidden: uint) -> SampleBSDF {
    var to: Toward[2] = { toward, Toward(float3(0.0f), 0.0f, false, false, float3(0.0f)) };
    let ray: SampleBSDF = reliefOn(surface, first, wavelength, to, uint2(hidden, 0u));
    toward = to[0];
    return ray;
}

// The side of a groove that light along d meets, and how high: painted texel's first, else any one's; advances state,
// returns true if the opposite wall was drawn
[ForceInline] func reliefPick(d: float3, inout state: uint, painted: bool, inout m: float3, G: float3, out height: float) -> bool {
    let side: Random = pcg(state);
    let up: Random = pcg(side.state);
    var shown: float = 2.0f * dot(m, d) / dot(G, d);
    let other: bool = side.value >= select(0.5f * shown, min(shown, 1.0f), painted);
    if (other) {
        m = G - m;
        shown = 2.0f - shown;
    }
    height = 1.0f - up.value * min(1.0f, 2.0f / max(shown, LEAST_NORMAL));
    state = pcg(up.state).state;
    return other;
}
// Flux within a coat along y over that outside along l: |g.l| / (n^2 |g.y|)
[ForceInline] func coatFlux(over: float3, ior: float, y: float3, l: float3) -> float {
    return abs(dot(over, l) / (ior * ior * dot(over, y)));
}
// Light at a coat's surface along d, from outside or within, until it leaves on either side: bumped coat as a glass groove;
// on_other is true when the ray exits from the opposite groove wall
[ForceInline] func coatThrough(d: float3, outside: bool, sure: bool, painted: bool, c: float3, over: float3, alpha: float, ior: float,
    random_state: uint, throughput: float3, hidden: uint2, to: Toward[2], out lit: float3[2], out on_other: bool,
    kind: uint BDPT_COMMA(out bounced: bool, mode: uint = 0u)) -> SampleBSDF {
    lit = {};
    on_other = false;
    BDPT_ONLY(bounced = false;)
    if (ior == 1.0f) return SampleBSDF(d, float3(1.0f), random_state, true, LOBE_COAT, 0.0f);
    let level: bool = dot(over, over) >= 4.0f * (1.0f - BIAS);
    var ray: SampleBSDF = SampleBSDF(d, float3(1.0f), random_state, true, LOBE_COAT, 0.0f);
    var m: float3 = select(-c, c, outside);
    var G: float3 = select(-over, over, outside);
    var height: float = 1.0f;
    var state: uint = random_state;
    if (!level) on_other = reliefPick(d, state, painted, m, G, height);
    var crossed: bool = false;
    for (var i: uint = 0u; i <= RELIEF_MOST; i++) {
        let from: bool = outside != crossed;
        let w: float3 = negate(ray.unit_direction);
        if (from BDPT_ONLY(&& (mode == 0u || select(i > 0u, i == 0u, mode == 1u)))) {
            for (var k: uint = 0u; k < 2u; k++) {
                let h: uint = select(hidden.x, hidden.y, k == 1u);
                if (!(to[k].density > 0.0f) || reliefAhead(m, G, height, to[k].l) > 0.0f || ((h >> (kind / 6u)) & 1u) != 0u) continue;
                let f: float = coatMirror(w, to[k].l, m, alpha, ior);
                lit[k] += throughput * (f / misDiv(f, to[k].density, to[k].competing && metAlso(h >> 4u, kind), to[k].sky));
            }
        }
        let r1: Random = pcg(stream(state, STREAM_COAT + 1u));
        let r2: Random = pcg(r1.state);
        var share: float;
        var smooth: bool;
        ray.unit_direction = coatMeets(w, m, alpha, select(ior, 1.0f, from), select(1.0f, ior, from), float2(r1.value, r2.value),
            select(pcg(r2.state).value, 0.0f, sure && level), share, ray.refracted, smooth);
        if (sure && level) ray.throughput = float3(share);
        ray.pdf = select(0.0f, coatMirror(w, ray.unit_direction, m, alpha, ior), from && !ray.refracted && !smooth);
        ray.lobe = LOBE_COAT;
        if (!reliefNext(true, m, G, height, state, ray, crossed, i)) break;
        BDPT_ONLY(bounced = true;)
        on_other = !on_other;
    }
    ray.refracted = crossed;
    return ray;
}
[ForceInline] func coatCross(d: float3, outside: bool, sure: bool, c: float3, over: float3, alpha: float, ior: float,
    random_state: uint, hidden: uint2, out on_other: bool BDPT_COMMA(out bounced: bool)) -> SampleBSDF {
    let none: Toward[2] = {};
    var drop: float3[2];
    return coatThrough(d, outside, sure, false, c, over, alpha, ior, random_state, float3(0.0f), hidden, none, drop, on_other, BOUNCE_GLOSSY BDPT_COMMA(bounced));
}
[ForceInline] func sheenWeights(w: float3, m_s: float3, HELD material: Material, out pass: float3, out p: float) -> Weights {
    let sp: SheenProfile = sheenProfile(w, m_s, material);
    p = sheenPick(material.sheen, sp.albedo, pass);
    var sw: Weights = {};
    sw.sheen = max(material.sheen, float3(0.0f)) * sp.most;
    sw.p_sheen_velvet = max(p, LEAST_NORMAL);
    return sw;
}
// Sheen over a ray leaving a coat: true if scattered back down into it
[ForceInline] func sheenBack(inout ray: SampleBSDF, m_s: float3, material: Material, state: uint) -> bool {
    var pass: float3; var p: float;
    let sw: Weights = sheenWeights(ray.unit_direction, m_s, material, pass, p);
    if (pcg(stream(state, STREAM_COAT + 8u)).value < p) {
        let back: SampleBSDF = sheenVelvetSample(ray.unit_direction, m_s, dot(m_s, ray.unit_direction), material, sw, stream(state, STREAM_COAT + 9u));
        ray.unit_direction = negate(back.unit_direction);
        ray.throughput *= back.throughput;
        return true;
    }
    ray.throughput *= pass / max(1.0f - p, LEAST_NORMAL);
    return false;
}
[ForceInline] func coatMirrorPdf(in_dir: float3, out_dir: float3, smooth_n: float3, HELD material: Material) -> float {
    let w: float3 = negate(in_dir);
    return coatMirror(w, out_dir, facing(smooth_n, w), material.coat_roughness * material.coat_roughness, max(material.coat_ior, 1.0f));
}
// Drawn-crossing walk between air (n=1), optional sheen, coat dielectric (n=ior, tint^(1/(2 |n_t.d|)) per crossing), and bare base:
// m, G, g, over, c always face air; flux ratio |over.l| / (n^2 |over.y|) converts base exit density to air solid angle, preserving
// reciprocity and energy across coat/base bounces and grooves; lit[k] holds NEE/sky by bounce kind (rows 0 diffuse, 1 glossy, 2 trans)
[noinline] func coatOn(HELD_WGSL_SURF surface: Surface, material: Material, in_dir: float3, wavelength: float,
    hidden: uint2, to: Toward[2], out lit: float3x3[2], out flags: uint, symmetric: bool = false BDPT_COMMA(mode: uint = 0u)) -> SampleBSDF {
    lit = {};
    flags = 0u;
    var bare: Material = material;
    bare.coat = 0.0f;
    bare.sheen = float3(0.0f);
    let glass: bool = bare.transmission > 0.0f;
    let thin: bool = isThin(bare);
    let leaf: bool = isTranslucent(bare);
    let both: bool = (glass && thin) || (!glass && leaf);
    let ior: float = max(material.coat_ior, 1.0f);
    let alpha_c: float = material.coat_roughness * material.coat_roughness;
    let sheened: bool = sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f;
    let grooved: bool = surfaceGroove(surface) > 0.0f;
    let own: bool = dot(material.coat_normal, material.coat_normal) > 0.0f;
    let started_in: bool = glass && !thin && dot(in_dir, surface.geometry_n) > 0.0f;
    var G: float3 = select(float3(0.0f), surfaceRelief(surface), grooved);
    var height: float = select(1.0f, surfaceGroove(surface), grooved);
    if (grooved && started_in) {
        G = -G;
        height = 1.0f - height;
    }
    var m: float3 = surface.smooth_n;
    if (!grooved) {
        m = facing(m, select(negate(in_dir), in_dir, started_in));
        G = 2.0f * m;
    } else if (dot(m, G) < 0.0f) m = -m;
    var m_sign: float = select(1.0f, -1.0f, dot(m, surface.smooth_n) < 0.0f);
    var g: float3 = normalize(G);
    var n_c: float3 = facing(normalize(select(m, material.coat_normal, own)), g);
    var state: uint = stream(surface.random_state, STREAM_COAT + 2u);
    var ray: SampleBSDF = SampleBSDF(in_dir, float3(1.0f), state, false, LOBE_COAT, 0.0f);
    var within: bool = started_in;
    var in_glass: bool = started_in;
    var above_sheen: bool = sheened && !started_in;
    var first_delta: bool = false;
    var flipped: bool = false;
    var back: bool = false;
    var own_out: uint = 0u;
#ifdef FK_BDPT
    var multi: bool = false;
    var sharp_slots: uint = 0u;
    if (ior > 1.0f && alpha_c > 0.0f) {
        let aspect: float = select(1.0f, sqrt(max(1.0f - 0.9f * abs(bare.anisotropy), 1e-6f)), anisotropyUsed());
        if (bare.roughness > 0.0f && bare.roughness * bare.roughness * aspect < alpha_c) sharp_slots |= 6u;
#ifdef FK_TOON
        if (bare.toon.x < 0.0f) sharp_slots |= 16u;
#endif
    }
#endif
    var is_bounced: bool = true;
    var exited: bool = false;
    for (var i: uint = 0u; i <= RELIEF_MOST; i++) {
        BDPT_ONLY(if (i > 0u) multi = true;)
        var c: float3 = select(m, n_c, own);
        var over: float3 = select(2.0f * m, 2.0f * dot(n_c, g) * g, own);
        var m_s: float3 = select(m, g, own);
        state = pcg(state).state;
        var bounce_out: bool = false;
        if (!within) {
            if (above_sheen) {
                above_sheen = false;
                let w: float3 = negate(ray.unit_direction);
                var s_pass: float3; var p_s: float;
                let sw: Weights = sheenWeights(w, m_s, material, s_pass, p_s);
                let s_kind: uint = select(BOUNCE_DIFFUSE, BOUNCE_TRANSMISSION, back);
                BDPT_ONLY(if (mode == 0u || select(multi, !multi, mode == 1u)))
                for (var k: uint = 0u; k < 2u; k++) {
                    let h: uint = select(hidden.x, hidden.y, k == 1u);
                    if (!(to[k].density > 0.0f) || (!own && reliefAhead(m, G, height, to[k].l) > 0.0f) || ((h >> (s_kind / 6u)) & 1u) != 0u) continue;
                    let m_l: float = dot(m_s, to[k].l);
                    let m_w: float = dot(m_s, w);
                    if (!(m_l > 0.0f && m_w > 0.0f)) continue;
                    let pdf_s: float = sheenVelvetPDF(m_l, m_w, sw);
                    if (pdf_s > 0.0f) {
                        let s_lit: float3 = ray.throughput * sheenVelvetBSDF(to[k].l, w, normalize(to[k].l + w), m_s, material, sw)
                            * (pdf_s / misDiv(pdf_s, to[k].density, to[k].competing && metAlso(h >> 4u, s_kind), to[k].sky));
                        if (back) lit[k][2] += s_lit; else lit[k][0] += s_lit;
                    }
                }
                if (pcg(stream(state, STREAM_COAT + 7u)).value < p_s) {
                    BDPT_ONLY(if (mode == 1u) return ray;)
                    first_delta = false;
                    let hit_s: SampleBSDF = sheenVelvetSample(w, m_s, dot(m_s, w), material, sw, state);
                    ray.unit_direction = hit_s.unit_direction;
                    ray.throughput *= hit_s.throughput;
                    ray.lobe = LOBE_SHEEN_VELVET;
                    ray.pdf = hit_s.pdf;
                    bounce_out = true;
                } else ray.throughput *= s_pass / max(1.0f - p_s, LEAST_NORMAL);
            }
            if (!bounce_out) {
                var to_c: Toward[2] = to;
                [ForceUnroll] for (var k: uint = 0u; k < 2u; k++) if (!own && reliefAhead(m, G, height, to_c[k].l) > 0.0f) to_c[k].density = 0.0f;
                var c_lit: float3[2];
                var met_other: bool;
                BDPT_ONLY(var met_bounced: bool;)
                let met: SampleBSDF = coatThrough(ray.unit_direction, true, false, !symmetric && i == 0u, c, over, alpha_c, ior, stream(state, STREAM_COAT + 4u), ray.throughput, hidden, to_c, c_lit, met_other, select(BOUNCE_GLOSSY, BOUNCE_TRANSMISSION, back) BDPT_COMMA(met_bounced, select(0u, mode, !multi)));
                BDPT_ONLY(if (met_bounced) multi = true;)
                if (own) own_out = select(0u, 4u, met_other);
                [ForceUnroll] for (var k: uint = 0u; k < 2u; k++) {
                    if (sheened) c_lit[k] *= sheenPass(max(dot(m_s, to[k].l), 0.0f), sheenRow(material), material);
                    if (back) lit[k][2] += c_lit[k]; else lit[k][1] += c_lit[k];
                }
                ray.unit_direction = met.unit_direction;
                ray.lobe = LOBE_COAT;
                within = met.refracted;
                if (!within) {
                    BDPT_ONLY(if (mode == 1u) return ray;)
                    ray.pdf = abs(met.pdf);
                    if (i == 0u) first_delta = !(ray.pdf > 0.0f);
                    if (sheened && sheenBack(ray, m_s, material, state)) { first_delta = false; continue; }
                    is_bounced = own || sheened || i > 0u || (alpha_c > 0.0f && !(ray.pdf > 0.0f));
                    bounce_out = true;
                }
            }
            if (!bounce_out) {
                ray.throughput *= coatTint(material, dot(m_s, ray.unit_direction));
                if (own && grooved) reliefPick(ray.unit_direction, state, !symmetric && i == 0u, m, G, height);
            }
        }
        if (!bounce_out) {
            // The bare base, met from within the coat or from inside glass
            let along: float3 = ray.unit_direction;
            let m_base: float3 = select(m, -m, in_glass);
            bare.anisotropic_rotation = material.anisotropic_rotation * select(m_sign, -m_sign, in_glass);
            let n_g: float = wavelengthIor(bare, wavelength);
            let eta: float2 = select(wavelengthEta(bare, - dot(m_base, along), wavelength), select(float2(ior, n_g), float2(n_g, ior), in_glass), glass && !thin);
            let facets: Facets = pathFacets(along, m_base, bare, state, wavelength);
            let carried: float3 = ray.throughput;
            for (var k: uint = 0u; k < 2u; k++) {
                if (!(to[k].density > 0.0f)) continue;
                let air_light: bool = dot(over, to[k].l) > 0.0f;
                let beyond: bool = air_light == in_glass;
                let past: bool = (started_in != back) != !air_light;
                let h_k: uint = select(hidden.x, hidden.y, k == 1u);
                if (air_light || both) {
                    let s: float = select(1.0f, -1.0f, !air_light);
                    let m_l: float3 = s * m; let G_l: float3 = s * G; let h_l: float = select(height, 1.0f - height, !air_light);
                    let c_l: float3 = s * c; let over_l: float3 = s * over; let m_s_l: float3 = s * m_s;
                    if (!own && reliefAhead(m_l, G_l, h_l, to[k].l) > 0.0f) continue;
                    var drop_other: bool;
                    BDPT_ONLY(var way_bounced: bool;)
                    let way: SampleBSDF = coatCross(negate(to[k].l), true, true, c_l, over_l, alpha_c, ior, stream(state, STREAM_COAT + 3u), hidden, drop_other BDPT_COMMA(way_bounced));
#ifdef FK_BDPT
                    let slots: uint = select(select(63u, select(sharp_slots, 63u, multi || way_bounced), mode == 2u), select(63u & ~sharp_slots, 0u, multi || way_bounced), mode == 1u);
                    if (slots == 0u) continue;
#endif
                    let y: float3 = negate(way.unit_direction);
                    if (!way.refracted || !(dot(m_l, y) > 0.0f) || (own && grooved && reliefAhead(m_l, G_l, h_l, y) > 0.0f)) continue;
                    var w_nee: float3 = carried * coatTint(material, dot(m_s_l, y)) * way.throughput;
                    if (sheened) w_nee *= sheenPass(max(dot(m_s_l, to[k].l), 0.0f), sheenRow(material), material);
                    reliefSeen(along, y, m_base, bare, eta, beyond, past, facets, state, w_nee, coatFlux(over_l, ior, y, to[k].l), h_k, to[k], lit[k] BDPT_COMMA(slots));
                } else if (glass || leaf) {
#ifdef FK_BDPT
                    let slots: uint = select(select(63u, select(sharp_slots, 63u, multi), mode == 2u), select(63u & ~sharp_slots, 0u, multi), mode == 1u);
                    if (slots == 0u) continue;
#endif
                    if (grooved && reliefAhead(-m, -G, 1.0f - height, to[k].l) > 0.0f) continue;
                    reliefSeen(along, to[k].l, m_base, bare, eta, beyond, past, facets, state, carried, 1.0f, h_k, to[k], lit[k] BDPT_COMMA(slots));
                }
            }
            BDPT_ONLY(if (mode == 1u) return ray;)
            ray = sampleBSDF(along, m_base, bare, eta.x, eta.y, facets, state, float2(0.0f));
            ray.throughput *= carried;
            if (i == 0u) first_delta = !(abs(ray.pdf) > 0.0f);
            if (all(ray.throughput == float3(0.0f))) return ray;
#ifdef FK_BDPT
            if (abs(ray.pdf) > 0.0f && ((sharp_slots >> lobeSlot(ray.lobe)) & 1u) != 0u) multi = true;
#endif
            if ((glass || leaf) && (in_glass != ray.refracted)) {
                if (both) {
                    // Thin / translucent: coat mirrored on both faces, cross into the opposite face's coat
                    back = !back;
                    m = -m; G = -G; g = -g; n_c = -n_c; c = -c; over = -over; m_s = -m_s;
                    m_sign = -m_sign;
                    height = 1.0f - height;
                } else {
                    // Leaving toward the back / glass interior
                    if (grooved) {
                        m = -m; G = -G; height = 1.0f - height;
                        if (reliefNext(m, G, height, state, ray, i)) {
                            m = -m; G = -G; height = 1.0f - height;
                            in_glass = true;
                            flipped = !flipped;
                            continue;
                        }
                    }
                    back = true;
                    exited = true;
                    break;
                }
            }
            in_glass = false;
            if (own && grooved) {
                if (reliefNext(m, G, height, state, ray, i)) continue;
                if (all(ray.throughput == float3(0.0f))) return ray;
            }
            ray.throughput *= coatTint(material, dot(m_s, ray.unit_direction));
            var up_other: bool;
            BDPT_ONLY(var up_bounced: bool;)
            let up: SampleBSDF = coatCross(ray.unit_direction, false, false, c, over, alpha_c, ior, stream(state, STREAM_COAT + 5u), hidden, up_other BDPT_COMMA(up_bounced));
            BDPT_ONLY(if (up_bounced) multi = true;)
            if (own) own_out = select(0u, 4u, up_other);
            let along_up: float3 = ray.unit_direction;
            ray.unit_direction = up.unit_direction;
            within = !up.refracted;
            if (within) {
                ray.throughput *= coatTint(material, dot(m_s, ray.unit_direction));
                if (i >= RELIEF_BOUNCES && !grooveRoulette(ray.throughput, state, 0.90f)) return ray;
                if (own && grooved) reliefPick(ray.unit_direction, state, false, m, G, height);
                continue;
            }
            ray.pdf = abs(ray.pdf) * coatFlux(over, ior, along_up, ray.unit_direction);
            if (sheened && sheenBack(ray, m_s, material, state)) { first_delta = false; continue; }
        }
        if (own || !reliefNext(m, G, height, state, ray, i)) { exited = true; break; }
        is_bounced = true;
        flipped = !flipped;
        above_sheen = sheened;
    }
    if (!exited) { ray.unit_direction = g; ray.pdf = 0.0f; BDPT_ONLY(multi = true;) }
    else ray.pdf = select(abs(ray.pdf), - abs(ray.pdf), is_bounced);
    flags = select(0u, 1u, is_bounced) | select(0u, 2u, first_delta) | select(select(0u, 4u, flipped), own_out, own) BDPT_ONLY(| select(0u, 8u, multi));
    ray.refracted = started_in != back;
    if (both) ray.lobe = select(
        select(select(ray.lobe, LOBE_REFLECT, ray.lobe == LOBE_REFRACT), LOBE_DIFFUSE,
            ray.lobe == LOBE_DIFFUSE_TRANSMISSION),
        select(LOBE_DIFFUSE_TRANSMISSION, LOBE_REFRACT, glass && ray.lobe != LOBE_DIFFUSE), back);
    else if (exited && (ray.lobe == LOBE_REFRACT || ray.lobe == LOBE_REFLECT)) ray.lobe = select(LOBE_REFLECT, LOBE_REFRACT, ray.refracted);
    return ray;
}

// What a groove's further bounces send toward a light sample, over its density, as facetsToward of rough glass: by the
// numbers the ray leaves with
[noinline] func reliefToward(in_dir: float3, l: float3, HELD_WGSL_SURF surface: Surface, wavelength: float, eta: float2, facets: Facets,
    density: float, competing: bool, sky: bool, hidden: uint = 0u) -> float3 {
    let passes: bool = surface.material.transmission > 0.0f || isTranslucent(surface.material);
    if (!(surfaceGroove(surface) > 0.0f) || !(passes || dot(surfaceRelief(surface), l) > 0.0f))
        return float3(0.0f);
    var toward: Toward = Toward(l, density, competing, sky, float3(0.0f));
    var mat: Material = surface.material; var at_eta: float2 = eta; var at_facets: Facets = facets; var total: float = 1.0f;
    if (isMixed(surface)) {
        let picked: ClosurePick = closuresPick(in_dir, surface.smooth_n, surfaceClosureOffset(surface),
            surfaceClosureRaw(surface), wavelength, surface.random_state);
        mat = picked.material; at_facets = picked.facets; at_eta = picked.eta; total = picked.total;
        if (coatCovers(mat, surface.random_state)) return float3(0.0f);
    }
    var first: SampleBSDF = sampleBSDF(in_dir, surface.smooth_n, mat, at_eta.x, at_eta.y, at_facets,
        surface.random_state, float2(0.0f));
    first.throughput *= total;
    if (any(first.throughput != float3(0.0f)) && reliefStops(surface, first.unit_direction))
        reliefOn(surface, first, wavelength, toward, hidden);
    return toward.lit;
}

// A light sample by the surface's lobes, those that don't reach it left out, each weighed against its density where
// competing, not for a delta light's
// radiance = L / PDF_light
// Per lobe: w_power = PDF_light^2 / (PDF_light^2 + PDF_lobe^2) = 1 / (1 + (PDF_lobe / PDF_light)^2)
#ifdef FK_CPU // Kept for the closures' test, as the walk asks towardLobes
[CudaDeviceExport] public
#endif
func lightSeen(in_dir: float3, HELD light: TreeSample, HELD_SURF surface: Surface, wavelength: float, eta: float2, competing: bool,
    HELD facets: Facets, skip_slot: uint) -> float3 {
    var terms: float3[6];
    var pdfs: float[6];
    return towardLobes(false, false, false, false, in_dir, light.dir, surface, wavelength, eta,
        dot(surface.geometry_n, - in_dir) * dot(surface.geometry_n, light.dir) <= 0.0f, facets, light.density,
        competing, skip_slot, 0u, terms, pdfs) * light.radiance;
}
// The kinds of rays a sampled light is hidden from, where the scene hides any (veiledUsed), and from bit 4 on metBy's, out
// of its density
[ForceInline] func lightVeils<S: IScene>(scene: S, inout light: TreeSample) -> uint {
    let mask: uint = select(MET_KINDS, 255u, scene.shadowlessUsed());
    let hidden: uint = asuint(light.density) & mask;
    light.density = asfloat(asuint(light.density) & ~mask);
    return hidden;
}
// The surface's lobes toward dir, a light sample's of PDF density as lightSeen weighs them or, sky, the sky's as skySeen does;
// one place for both, as OptiX keeps the memory of the lobes for each. relief: a bump's groove may stop it; bounces: with its
// further ones, by the kind of the lobe each leaves by where something asks for it, apart. hidden as lightVeils tells it;
// terms and pdfs for skyShared
[ForceInline] func towardLobes(sky: bool, relief: bool, bounces: bool, apart: bool, in_dir: float3, dir: float3,
    HELD_SURF surface: Surface, wavelength: float, eta: float2, refracted: bool, HELD facets: Facets, density: float, competing: bool,
    skip_slot: uint, hidden: uint, out terms: float3[6], out pdfs: float[6], clear_r: float = -1.0f) -> float3 {
    var f: float3 = float3(0.0f);
    let mixed: bool = fullTarget() && surfaceClosureCount(surface) >= 2u;
    var toon_mat: bool = false;
#ifdef FK_TOON
    toon_mat = isToon(surface.material);
#endif
    let opaque_behind: bool = !mixed && !refracted && !(dot(facing(surface.smooth_n, negate(in_dir)), dir) > 0.0f)
        && !bouncesOn(surface.material, eta.x, eta.y)
        && !(translucencyUsed() && rgb_to_greyscale(surface.material.translucent) > 0.0f) && !toon_mat;
    let stops: bool = relief && (reliefStops(surface, dir) || opaque_behind);
    if (stops) {
        terms = {};
        pdfs = {};
    } else {
        var mix_density: float = 0.0f;
        var rough: bool;
        if (mixed) {
            if (clear_r >= 0.0f)
                mixLobesClear(in_dir, dir, surface.smooth_n, surfaceClosureOffset(surface), surfaceClosureRaw(surface),
                    wavelength, refracted, surface.random_state, terms, pdfs, mix_density, rough, clear_r);
            else
                mixLobes(in_dir, dir, surface.smooth_n, surfaceClosureOffset(surface), surfaceClosureRaw(surface),
                    wavelength, refracted, surface.random_state, terms, pdfs, mix_density, rough);
        } else {
            let clear_hit: bool = clearGlass(surface.material, refracted, clear_r);
            rough = !clear_hit && bouncesOn(surface.material, eta.x, eta.y);
            BSDF(in_dir, dir, surface.smooth_n, surface.material, eta.x, eta.y, refracted, facets,
                surface.random_state, terms, pdfs);
            if (clear_hit) pdfs[1] = 0.0f;
            [ForceUnroll] for (var i: uint = 0u; i < 6u; i++) if (i == skip_slot) pdfs[i] = 0.0f;
        }
        for (var i: uint = 0u; i < 6u; i++) {
            if (pdfs[i] > 0.0f) {
                if (!mixed) terms[i] *= pdfs[i];
                let mis_i: float = select(pdfs[i], mix_density, mixed);
                var rival: bool = competing;
                var hide: bool = false;
                if (fullTarget() && hidden != 0u) {
                    // A metal's slot 0 and glossy toon's slot 4 are glossy
                    let i_lobe: uint = select(select(slotLobe(i), toonLobe(surface.material), i == 4u && !mixed),
                        diffuseLobe(surface.material), i == 0u && !refracted && !mixed);
                    let kind: uint = bounceKind(i_lobe, i == 0u && refracted);
                    rival = competing && metAlso(hidden >> 4u, kind);
                    hide = ((hidden >> (kind / 6u)) & 1u) != 0u;
                }
                if (hide) terms[i] = float3(0.0f);
                terms[i] /= misDiv(mis_i, density, rival, sky);
                f += terms[i];
            }
        }
        // As leaving by the glossy or the transmitted lobe
        let side: uint = select(BOUNCE_GLOSSY, BOUNCE_TRANSMISSION, refracted);
        if (roughGlassUsed() && rough && ((hidden >> (side / 6u)) & 1u) == 0u) {
            let more: float3 = facetsToward(in_dir, dir, surface, wavelength, eta, refracted, facets,
                select(1.0f, density, sky || density > 0.0f),
                competing && (sky || density != 0.0f) && metAlso(hidden >> 4u, side), sky, clear_r);
            addLobe(more, select(2u, 1u, refracted), f, terms, pdfs);
        }
    }
    let passes: bool = surface.material.transmission > 0.0f || isTranslucent(surface.material);
    if (relief && bounces && surfaceGroove(surface) > 0.0f
        && (passes || dot(surfaceRelief(surface), dir) > 0.0f)) {
        for (var kind: uint = 0u; kind < select(1u, select(2u, 3u, passes), apart); kind++) {
            let more: float3 = reliefToward(in_dir, dir, surface, wavelength, eta, facets, select(1.0f, density, sky || density > 0.0f),
                competing && (sky || density > 0.0f), sky, select(0u, 7u & ~(1u << kind), apart) | hidden);
            addLobe(more, select(2u * kind, select(0u, 1u, surface.material.transmission > 0.0f), kind == 2u), f, terms, pdfs);
        }
    }
    return f;
}
// By fixed indices, as a GPU keeps an array addressed by a computed one in memory, not in registers
[ForceInline] func addLobe(more: float3, slot: uint, inout f: float3, inout terms: float3[6], inout pdfs: float[6]) {
    [ForceUnroll] for (var i: uint = 0u; i < 6u; i++) if (i == slot) {
        terms[i] = select(float3(0.0f), terms[i], pdfs[i] > 0.0f) + more;
        pdfs[i] = max(pdfs[i], LEAST_NORMAL);
    }
    f += more;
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

// What of the sky's light toward dir reaches each lobe, by the switch its rays obey: a diffuse one's by the shadow
// rays', a glossy or transmitted one's by its own, as the ray it would send there
[noinline] func skyPassed<S: IScene>(scene: S, origin: float3, HELD_SURF surface: Surface, is_inside: bool, dir: float3,
    HELD context: ShadowContext, random_state: uint, inout terms: float3[6], pdfs: float[6], slot0: uint) {
    let far: bool = wrongSide(is_inside, false, dir, surface.geometry_n);
    let ray: Ray = Ray(origin + surface.geometry_offset * select(1.0f, -1.0f, is_inside != far) * liftNormal(scene, surface),
        dir);
    let front: bool = dot(context.side, dir) > 0.0f;
    // Out of subsurface scattering, by the switch of diffuse light (crossMedium)
    let skin: bool = is_inside && surfaceEncloses(surface) && withinSubsurface(scene, surfaceVolume(surface).g);
    var passed: float3[4] = {float3(1.0f), float3(1.0f), float3(1.0f), float3(1.0f)};
    var kinds: uint[6];
    var lobes: uint[3];
    var due: uint = 0u;
    let is_mixed: bool = fullTarget() && surfaceClosureCount(surface) >= 2u;
    for (var i: uint = 0u; i < 6u; i++) {
        kinds[i] = 3u;
        if (pdfs[i] > 0.0f && any(terms[i] != float3(0.0f))) {
            // A metal's slot 0 and glossy toon's slot 4 are glossy; translucent transmission past the face is diffuse transmission
            let base_lobe: uint = select(slotLobe(i), toonLobe(surface.material), i == 4u && !is_mixed);
            let lobe: uint = select(base_lobe, select(slot0, LOBE_DIFFUSE_TRANSMISSION, far), i == 0u);
            // A diffuse lobe reaches past the face by its translucent share alone
            kinds[i] = select(bounceKind(lobe, i == 0u && far), BOUNCE_DIFFUSE, skin) / 6u;
            if (((due >> kinds[i]) & 1u) == 0u) lobes[kinds[i]] = lobe;
            due |= 1u << kinds[i];
        }
    }
    // Over the kinds due alone, so that the rays stand once in the program: OptiX copies what traces into every call,
    // and a loop of a fixed count is unrolled into as many
    while (due != 0u) {
        let which: uint = select(select(2u, 1u, (due & 2u) != 0u), 0u, (due & 1u) != 0u);
        let kind: uint = which * 6u;
        // A diffuse lobe's by the shadow rays' switch, what the vertex lies in too
        let outside: bool = kind != BOUNCE_DIFFUSE && scene.insideVeiled(ray, kind);
        passed[which] = scene.lobeTransmittance(ray,
            select(select(context.extinction_behind, context.extinction_front, front), float3(0.0f), outside),
            select(select(context.fillings.xy, context.fillings.zw, front), uint2(UINT_MAX), outside), random_state,
            context.depth, context.lobe, lobeRead(lobes[which]), kind, context.surface && !context.fiber,
            context.length, context.width);
        due &= due - 1u;
    }
    for (var i: uint = 0u; i < 6u; i++) terms[i] *= passed[kinds[i]];
}

[noinline] func skyRadiance<S: IScene>(scene: S, origin: float3, HELD_SURF surface: Surface, is_inside: bool, dir: float3
    , HELD context: ShadowContext, random_state: uint
    ) -> float3 {
    let inside: bool = is_inside != wrongSide(is_inside, false, dir, surface.geometry_n);
    let ray: Ray = Ray(origin + surface.geometry_offset * select(1.0f, -1.0f, inside) * liftNormal(scene, surface), dir);
    let front: bool = dot(context.side, dir) > 0.0f;
    var transmitted: float3 = float3(1.0f);  // Within each lobe's term where kinds of rays differ (skyPassed)
    if (!scene.veiledUsed()) {
        transmitted = scene.shadowTransmittanceIn(ray, POW32,
            select(context.extinction_behind, context.extinction_front, front),
            select(context.fillings.xy, context.fillings.zw, front), random_state, context.depth, context.lobe,
            context.surface && !context.fiber, context.length, context.width, noHit(), noHit());
    }
    // The world shaded only where its light gets through
    if (scene.worldReadsPath() || all(transmitted == float3(0.0f))) {
        return transmitted;
    }
    return scene.env_map_sample(dir, 0u, LOBE_NONE) * transmitted;
}

// The sky toward dir, sampled with PDF pdf, by the surface's lobes, each weighed against the BSDF sampled escape:
// w_balance = pdf / (pdf + PDF_lobe)
// => throughput * PDF_lobe / pdf * w_balance = throughput * PDF_lobe / (PDF_lobe + pdf); w_balance = 1 where no escape
// competes (the last vertex, whose BSDF ray is not traced)
func skySeen<S: IScene>(scene: S, in_dir: float3, dir: float3, HELD_SURF surface: Surface, wavelength: float, eta: float2,
    is_inside: bool, HELD facets: Facets, pdf: float, competing: bool, depth: uint, skip_slot: uint, met: uint = 0u,
    clear_r: float = -1.0f) -> float3 {
    var terms: float3[6];
    var pdfs: float[6];
    let f: float3 = towardLobes(true, scene.reliefUsed(), scene.reliefUsed(), scene.worldReadsPath(), in_dir, dir,
        surface, wavelength, eta, wrongSide(is_inside, false, dir, surface.geometry_n), facets, pdf, competing, skip_slot,
        met << 4u, terms, pdfs, clear_r);
    return skyShared(scene, false, float3(0.0f), f, dir, surface, is_inside, depth, ShadowContext(float3(0.0f),
        float3(0.0f), uint4(0u), float3(0.0f), 0u, 0u, false, 0.0f, 0.0f, noHit(), false), 0u, terms, pdfs,
        select(diffuseLobe(surface.material), LOBE_DIFFUSE, fullTarget() && surfaceClosureCount(surface) >= 2u));
}
// What of them reaches the sky, f their sum
[ForceInline] func skyShared<S: IScene>(scene: S, past: bool, origin: float3, sum: float3, dir: float3, HELD_SURF surface: Surface, is_inside: bool,
    depth: uint, HELD context: ShadowContext, random_state: uint, inout terms: float3[6], inout pdfs: float[6], slot0: uint) -> float3 {
    var f: float3 = sum;
    if (past) { // Last, of all a lobe brings
        skyPassed(scene, origin, surface, is_inside, dir, context, random_state, terms, pdfs, slot0);
        f = float3(0.0f);
        for (var i: uint = 0u; i < 6u; i++) if (pdfs[i] > 0.0f) f += terms[i];
    }
    // Where the world reads Light Path, the world as each lobe's ray sees it, before the shadow ray
    if (scene.worldReadsPath() && !all(f == float3(0.0f))) {
        let far: bool = wrongSide(is_inside, false, dir, surface.geometry_n);
        if (!far && slot0 == LOBE_METAL) {
            terms[2] = select(float3(0.0f), terms[2], pdfs[2] > 0.0f) + select(float3(0.0f), terms[0], pdfs[0] > 0.0f);
            pdfs[2] += pdfs[0];
            pdfs[0] = 0.0f;
        }
        if (!far && !(fullTarget() && surfaceClosureCount(surface) >= 2u) && toonLobe(surface.material) == LOBE_TOON_GLOSSY) {
            terms[2] = select(float3(0.0f), terms[2], pdfs[2] > 0.0f) + select(float3(0.0f), terms[4], pdfs[4] > 0.0f);
            pdfs[2] += pdfs[4];
            pdfs[4] = 0.0f;
        }
        f = skyColor(scene, dir, terms, pdfs, depth, far);
    }
    return f;
}

// A direction by the environment's CDF: its row by the marginal, its column by the row's, uniform in the cell
[ForceInline] func skyDirectionFrom<S: IScene>(scene: S, random_cell: float2, random_uv: float2) -> float3 {
    let size: uint2 = scene.environmentCdfSize() - uint2(1u, 0u);
    let row: uint = searchCDF(scene, uint2(size.x, 0u), uint2(0u, 1u), size.y, random_cell.x);
    let column: uint = searchCDF(scene, uint2(0u, row), uint2(1u, 0u), size.x, random_cell.y);
    let angles: float2 = (float2(float(column), float(row)) + random_uv) / float2(size) * float2(2.0f * PI, PI);
    return skyFrame(scene, float3(sin(angles.y) * cos(angles.x), cos(angles.y), sin(angles.y) * sin(angles.x)));
}
[ForceInline] func skyDirection<S: IScene>(scene: S, init_random_state: uint) -> float3 {
    return skyDirectionFrom(scene, drawPair(init_random_state, NOISE_SKY_ROW), drawPair(init_random_state, NOISE_SKY_U));
}

// The lobe of a BSDF slot
[ForceInline] func slotLobe(i: uint) -> uint {
    return select(select(select(i, LOBE_COAT, i == 5u), LOBE_TOON, i == 4u), LOBE_SHEEN_VELVET, i == 3u);
}

// skySeen's sum with the world toward dir as the ray leaving by each lobe at depth sees it; a call of its own on every
// target, so the sky sample's own code stays main's
[noinline] func skyColor<S: IScene>(scene: S, dir: float3, terms: float3[6], pdfs: float[6], depth: uint, far: bool) -> float3 {
    var color: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) if (pdfs[i] > 0.0f && any(terms[i] != float3(0.0f)))
        color += terms[i] * scene.env_map_sample(dir, depth, select(slotLobe(i), LOBE_DIFFUSE_TRANSMISSION, i == 0u && far));
    return color;
}

// The phase function toward the sky's sample dir over its density, times its weight against the phase ray, as skyLobes'
func skyPhase<S: IScene>(scene: S, g: float, in_dir: float3, dir: float3, competing: bool, aim: float4) -> float {
    let phase: float = phaseHG(g, dot(in_dir, dir));
    let pdf: float = environmentPdf(scene, dir);
    return select(0.0f, phase / (select(0.0f, aimedPdf(scene, aim, phase, dir), competing) + pdf), pdf > 0.0f);
}

// w = PDF_lobe / (PDF_lobe + PDF_env), 1 for delta lobes and without environment sampling
func escapeWeight<S: IScene>(scene: S, pdf: float, dir: float3) -> float {
    if (pdf <= 0.0f || !environmentMapped(scene)) return 1.0f;
    return pdf / (pdf + environmentPdf(scene, dir));
}

// What a ray brings of a light behind objects hidden from its kind, as far as the light samples of the vertex it left
// would: T, what those objects let through of a shadow ray, of a lamp or a glowing face; of the sky, light noHit(), for
// diffuse rays and a medium's, a glossy or transmitted one's going by its own switch. So neither a lamp's size nor a
// roughness, which share a light out between samples and rays, changes how much of it comes
func veiled<S: IScene>(scene: S, HELD vertex: NEEVertex, dir: float3, length: float, HELD light: Hit, sky: bool, random_state: uint)
    -> float3 {
    let kind: uint = vertex.kind();
    if (kind == KIND_CAMERA || (sky && (kind == BOUNCE_GLOSSY || kind == BOUNCE_TRANSMISSION))) return float3(1.0f);
    return scene.veilTransmittance(Ray(vertex.origin + vertex.offset * vertex.smooth_n, dir), length, kind,
        extractBits(vertex.flags, VERTEX_LOBE, 4u), extractBits(vertex.flags, VERTEX_DEPTH, 5u)
            | ((vertex.flags >> (VERTEX_DEPTH + 5u)) << 16u), light, random_state);
}
// A vertex's kind, lobe and depth as its flags hold them, of the depth its bounces and its passes (seenDepth) 5 bits each
[ForceInline] func vertexTold(kind: uint, lobe: uint, depth: uint) -> uint {
    return (kind << VERTEX_KIND) | (lobe << VERTEX_LOBE) | ((depth & 31u) << VERTEX_DEPTH)
        | ((depth >> 16u) << (VERTEX_DEPTH + 5u));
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

// Whether the sky an escape toward dir meets after vertex b is lit, or a camera ray's clear, whose share is still to tell
[noinline] func skyLit<S: IScene>(scene: S, dir: float3, b: uint, lobe: uint, clear: bool = false) -> bool {
    return ((lobe == LOBE_NONE || clear) && scene.clears(0.0f)) || any(environment(scene, dir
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

// The depth hooks are asked with at vertex b: b, or where the scene reads a ray's length or depth (passesSeen), as Cycles
// tells them, its bounces in the low 16 bits and its transparent passes above, either to be added to
// Less the vertices subsurface scattering spares, one more than b from a camera within it on
[ForceInline] func seenDepth<S: IScene>(scene: S, b: uint, spared: uint, counts: uint) -> uint {
    let depth: uint = b - min(b, spared);
    return select(depth, depth + 65535u * extractBits(counts, BOUNCE_TRANSPARENT, 5u), scene.passesSeen());
}

// Kind of a sampled lobe's bounce: diffuse, sheen and diffuse toon reflection, transmission through the surface, else glossy
[CudaDeviceExport] public func bounceKind(lobe: uint, through: bool) -> uint {
    let spread_out: bool = lobe == LOBE_DIFFUSE || lobe == LOBE_SHEEN_VELVET || lobe == LOBE_TOON;
    let kind: uint = select(BOUNCE_GLOSSY, BOUNCE_DIFFUSE, spread_out);
    return select(kind, BOUNCE_TRANSMISSION, lobe == LOBE_REFRACT || lobe == LOBE_DIFFUSE_TRANSMISSION || through);
}

// Free flight by the scattering of channel c = floor(u), u in [0, 3): t = -ln(1 - (u - c)) / scatter_c
[ForceInline] func scatterDistance(scatter: float3, u: float) -> float {
    let c: uint = min(uint(u), 2u);
    return - log(1.0f - (u - float(c))) / select(select(scatter.x, scatter.y, c == 1u), scatter.z, c == 2u);
}

// Compact walk/Jacobian step: 100 B (shading vectors recomputed once on converged hits in manifoldShade)
struct ManifoldStep {
    float2 C, dC_du, dC_dv;
    float d1, area;
    float3 p, dp_du, dp_dv;
    float4 b_prev, b_next;
}
struct ManifoldShade { float3 n_s, n_g, n_i, v_p, wo_p, h; float2 eta; float3 smooth_n; bool same_geom; } // smooth_n: n_s without its bump

[ForceInline] func reliefReflectDeriv(inout u: float3, inout du: float3, inout dv: float3, inout dl: float3,
    m: float3, dm_du: float3, dm_dv: float3, dm_dl: float3) {
    let ud: float = dot(u, m);
    du -= 2.0f * ((dot(du, m) + dot(u, dm_du)) * m + ud * dm_du);
    dv -= 2.0f * ((dot(dv, m) + dot(u, dm_dv)) * m + ud * dm_dv);
    dl -= 2.0f * ((dot(dl, m) + dot(u, dm_dl)) * m + ud * dm_dl);
    u -= 2.0f * ud * m;
}

// ref_t in {ref, ref.yxz}: min max_j |ref_t . n_j| over the triangle's vertex normals, constant per triangle
func manifoldFrameRef(ref: float3, vn: float3x3) -> float3 {
    let a: float3 = abs(float3(dot(ref, normalize(vn[0])), dot(ref, normalize(vn[1])), dot(ref, normalize(vn[2]))));
    let b: float3 = abs(float3(dot(ref.yxz, normalize(vn[0])), dot(ref.yxz, normalize(vn[1])), dot(ref.yxz, normalize(vn[2]))));
    return select(ref, ref.yxz, max(a.x, max(a.y, a.z)) > max(b.x, max(b.y, b.z)));
}

// Derivative of a normalized vector u = raw * inv_l with respect to a surface parameter
func unitDeriv(u: float3, d_raw: float3, inv_l: float) -> float3 {
    return inv_l * (d_raw - u * dot(u, d_raw));
}
[ForceInline] func manifoldDeriv(n_s: float3, n_i: float3, side: float, inv_nl: float, dn_raw: float3, r_dot_n: float,
    ref_t: float3, s: float3, t: float3, inv_sl: float, h: float3, dh: float3) -> float2 {
    let dni: float3 = unitDeriv(n_s, dn_raw, inv_nl) * side;
    let ds: float3 = unitDeriv(s, -dni * r_dot_n - n_i * dot(ref_t, dni), inv_sl);
    let dt: float3 = cross(dni, s) + cross(n_i, ds);
    return float2(dot(ds, h) + dot(s, dh), dot(dt, h) + dot(t, dh));
}

// Half-vector constraint C(p) = (s.h - m.x, t.h - m.y), 2x2 diagonal Jacobian and off-diagonal chain blocks
func manifoldEval<S: IScene>(scene: S, x: float3, hit: ManifoldPoint, tri: float3x3, L_vec: float3, is_distant: bool,
    refracting: bool, ior: float, ref: float3, m_local: float2, has_prev: bool, pdu: float3, pdv: float3,
    has_next: bool, ndu: float3, ndv: float3, turned: bool, bounces: uint, out r: ManifoldStep, out facing: bool) -> bool {
    r = {}; facing = false;
    let vn: float3x3 = scene.worldNormals(hit.instance_index, hit.triangle_index);
    r.dp_du = tri[1]; r.dp_dv = tri[2];
    let ng_raw: float3 = cross(r.dp_du, r.dp_dv);
    let area2: float = dot(ng_raw, ng_raw);
    if (!(area2 > 1e-20f)) return false;
    let area_scale: float = sqrt(area2);
    r.p = tri[0] + hit.uv.x * r.dp_du + hit.uv.y * r.dp_dv;
    var dn_raw_du: float3 = vn[1] - vn[0]; var dn_raw_dv: float3 = vn[2] - vn[0]; var dn_dl: float3 = float3(0.0f);
    let n_raw: float3 = vn[0] + hit.uv.x * dn_raw_du + hit.uv.y * dn_raw_dv;
    let n_len2: float = dot(n_raw, n_raw);
    if (!(n_len2 > 1e-12f)) return false;
    var inv_nl: float = rsqrt(n_len2); var n_s: float3 = n_raw * inv_nl;
    let to_x: float3 = x - r.p; let d1_2: float = dot(to_x, to_x);
    if (!(d1_2 > 1e-12f)) return false;
    r.d1 = sqrt(d1_2); let inv_d1: float = 1.0f / r.d1; var v_p: float3 = to_x * inv_d1; let v_orig: float3 = v_p;
    var n1: float3 = n_s; var dn1_du: float3 = float3(0.0f); var dn1_dv: float3 = float3(0.0f); var dn1_dl: float3 = float3(0.0f);
    var b_seq: uint = 0u;
    if (scene.manifoldNormalUsed()) {
        // Shaded at the length d1 = |x - p|, d d1 / du = -v_p . dp/du
        let mapped: float4x4 = scene.manifoldNormal(Hit(hit.uv, hit.instance_index, hit.triangle_index, 0u, 0.0f), r.d1);
        if (dot(mapped[0].xyz, mapped[0].xyz) > 0.0f) {
            b_seq = bounces;
            let g: float3 = n_s; let n_p: float3 = mapped[0].xyz; let m_dl: float3 = mapped[3].xyz;
            let m_du: float3 = mapped[1].xyz - m_dl * dot(v_p, r.dp_du); let m_dv: float3 = mapped[2].xyz - m_dl * dot(v_p, r.dp_dv);
            if (turned || bounces != 0u) {
                let dg_du: float3 = unitDeriv(g, dn_raw_du, inv_nl); let dg_dv: float3 = unitDeriv(g, dn_raw_dv, inv_nl);
                let dt_du: float3 = reliefTurned(m_du, g) + 2.0f * (dot(n_p, dg_du) * g + dot(n_p, g) * dg_du);
                let dt_dv: float3 = reliefTurned(m_dv, g) + 2.0f * (dot(n_p, dg_dv) * g + dot(n_p, g) * dg_dv);
                let n_t: float3 = reliefTurned(n_p, g); let dt_dl: float3 = reliefTurned(m_dl, g);
                n_s = select(n_p, n_t, turned); dn_raw_du = select(m_du, dt_du, turned); dn_raw_dv = select(m_dv, dt_dv, turned); dn_dl = select(m_dl, dt_dl, turned);
                n1 = select(n_t, n_p, turned); dn1_du = select(dt_du, m_du, turned); dn1_dv = select(dt_dv, m_dv, turned); dn1_dl = select(dt_dl, m_dl, turned);
            } else { n_s = n_p; dn_raw_du = m_du; dn_raw_dv = m_dv; dn_dl = m_dl; }
            inv_nl = 1.0f;
        }
    }
    let pre_R: uint = b_seq & 3u; let post_R: uint = (b_seq >> 2u) & 3u;
    let n0: float3 = n_s; let dn0_du: float3 = dn_raw_du; let dn0_dv: float3 = dn_raw_dv; let dn0_dl: float3 = dn_dl;
    var dv_du: float3 = unitDeriv(v_p, -r.dp_du, inv_d1); var dv_dv: float3 = unitDeriv(v_p, -r.dp_dv, inv_d1); var dv_dl: float3 = float3(0.0f);
    var wo_p: float3; var d2: float = 0.0f; var dwo_du: float3 = float3(0.0f); var dwo_dv: float3 = float3(0.0f); var dwo_dl: float3 = float3(0.0f);
    if (is_distant) {
        wo_p = L_vec;
    } else {
        let to_l: float3 = L_vec - r.p; let d2_2: float = dot(to_l, to_l);
        if (!(d2_2 > 1e-12f)) return false;
        d2 = sqrt(d2_2); let inv_d2: float = 1.0f / d2; wo_p = to_l * inv_d2;
        dwo_du = unitDeriv(wo_p, -r.dp_du, inv_d2); dwo_dv = unitDeriv(wo_p, -r.dp_dv, inv_d2);
    }
    let wo_orig: float3 = wo_p;
    if (b_seq != 0u) {
        for (var k: uint = 0u; k < pre_R; k++) reliefReflectDeriv(v_p, dv_du, dv_dv, dv_dl, select(n0, n1, (k & 1u) != 0u),
            select(dn0_du, dn1_du, (k & 1u) != 0u), select(dn0_dv, dn1_dv, (k & 1u) != 0u), select(dn0_dl, dn1_dl, (k & 1u) != 0u));
        for (var k: uint = pre_R + post_R; k > pre_R; k--) reliefReflectDeriv(wo_p, dwo_du, dwo_dv, dwo_dl, select(n0, n1, (k & 1u) != 0u),
            select(dn0_du, dn1_du, (k & 1u) != 0u), select(dn0_dv, dn1_dv, (k & 1u) != 0u), select(dn0_dl, dn1_dl, (k & 1u) != 0u));
        if ((pre_R & 1u) != 0u) { n_s = n1; dn_raw_du = dn1_du; dn_raw_dv = dn1_dv; dn_dl = dn1_dl; }
    }
    let n_dot_v: float = dot(n_s, v_p); let side: float = select(-1.0f, 1.0f, n_dot_v >= 0.0f);
    let n_i: float3 = n_s * side;
    let eta: float2 = float2(select(1.0f, ior, n_dot_v < 0.0f), select(ior, 1.0f, n_dot_v < 0.0f));
    let sgn: float = select(-1.0f, 1.0f, eta.x > eta.y);
    let h_raw: float3 = select(v_p + wo_p, sgn * (eta.x * v_p + eta.y * wo_p), refracting);
    let dh_raw_du: float3 = select(dv_du + dwo_du, sgn * (eta.x * dv_du + eta.y * dwo_du), refracting);
    let dh_raw_dv: float3 = select(dv_dv + dwo_dv, sgn * (eta.x * dv_dv + eta.y * dwo_dv), refracting);
    let h_len2: float = dot(h_raw, h_raw);
    if (!(h_len2 > 1e-12f)) return false;
    let inv_hl: float = rsqrt(h_len2); let h: float3 = h_raw * inv_hl;
    let dh_du: float3 = unitDeriv(h, dh_raw_du, inv_hl); let dh_dv: float3 = unitDeriv(h, dh_raw_dv, inv_hl);
    let ref_t: float3 = manifoldFrameRef(ref, vn);
    let r_dot_n: float = dot(ref_t, n_i); let s_raw: float3 = ref_t - n_i * r_dot_n;
    let s_len2: float = dot(s_raw, s_raw);
    if (!(s_len2 > 1e-8f)) return false;
    let inv_sl: float = rsqrt(s_len2); let s: float3 = s_raw * inv_sl; let t: float3 = cross(n_i, s);
    r.C = float2(dot(s, h) - m_local.x, dot(t, h) - m_local.y);
    r.dC_du = manifoldDeriv(n_s, n_i, side, inv_nl, dn_raw_du, r_dot_n, ref_t, s, t, inv_sl, h, dh_du);
    r.dC_dv = manifoldDeriv(n_s, n_i, side, inv_nl, dn_raw_dv, r_dot_n, ref_t, s, t, inv_sl, h, dh_dv);
    r.area = select(area_scale, -area_scale, dot(ng_raw, n_i) < 0.0f); // Its sign frees det J's from the facet's winding
    facing = dot(n_i, h) > 0.0f;
    let det_uv: float = r.dC_du.x * r.dC_dv.y - r.dC_dv.x * r.dC_du.y;
    if (!(has_prev || has_next) && det_uv == 0.0f) return false;
    // d(s.h)/dx = c_v / d1 (a - v (v.a)), a = (s - h (h.s)) / |h_raw|, c_v = select(1, sgn eta.x, refracting);
    // d/dL alike by wo, d2, eta.y; dC_i / d(u, v)_j = (gs, gt) . (dp_j/du, dp_j/dv): b_prev (j = i - 1), b_next (j = i + 1)
    let a_s: float3 = unitDeriv(h, s, inv_hl); let a_t: float3 = unitDeriv(h, t, inv_hl);
    if (has_prev) {
        var a_sv: float3 = a_s; var a_tv: float3 = a_t;
        for (var k: uint = pre_R; k > 0u; k--) { let m: float3 = select(n0, n1, ((k - 1u) & 1u) != 0u); a_sv -= 2.0f * dot(a_sv, m) * m; a_tv -= 2.0f * dot(a_tv, m) * m; }
        let c_v: float = select(1.0f, sgn * eta.x, refracting) * inv_d1;
        var gx_s: float3 = unitDeriv(v_orig, a_sv, c_v); var gx_t: float3 = unitDeriv(v_orig, a_tv, c_v);
        if (scene.manifoldNormalUsed()) {
            // And by the normal's length d1, d d1 / dx = v_orig
            let dh_dl: float3 = select(float3(0.0f), unitDeriv(h, select(dv_dl + dwo_dl,
                sgn * (eta.x * dv_dl + eta.y * dwo_dl), refracting), inv_hl), b_seq != 0u);
            let dC_dl: float2 = manifoldDeriv(n_s, n_i, side, inv_nl, dn_dl, r_dot_n, ref_t, s, t, inv_sl, h, dh_dl);
            gx_s += dC_dl.x * v_orig; gx_t += dC_dl.y * v_orig;
        }
        r.b_prev = float4(dot(gx_s, pdu), dot(gx_s, pdv), dot(gx_t, pdu), dot(gx_t, pdv));
    }
    if (has_next) {
        var a_sw: float3 = a_s; var a_tw: float3 = a_t;
        for (var k: uint = pre_R + 1u; k <= pre_R + post_R; k++) { let m: float3 = select(n0, n1, (k & 1u) != 0u); a_sw -= 2.0f * dot(a_sw, m) * m; a_tw -= 2.0f * dot(a_tw, m) * m; }
        let c_w: float = select(1.0f, sgn * eta.y, refracting) / d2;
        let gl_s: float3 = unitDeriv(wo_orig, a_sw, c_w); let gl_t: float3 = unitDeriv(wo_orig, a_tw, c_w);
        r.b_next = float4(dot(gl_s, ndu), dot(gl_s, ndv), dot(gl_t, ndu), dot(gl_t, ndv));
    }
    return true;
}

// Whether SMS may treat a surface's material as a manifold caster: thin-walled sheets do not refract via Snell's law,
// anisotropic rough facets do not match manifoldContinue's isotropic D, and coated casters require coatOn's walk
[ForceInline] func manifoldEligible(HELD material: Material) -> bool {
    return !isThin(material) && !(coatUsed() && material.coat > 0.0f)
        && !(anisotropyUsed() && material.anisotropy != 0.0f && material.roughness > 0.0f);
}

// Trace past every surface a path may cross straight to reach a manifold caster
// own: the caster it leaves from, never met again, else noHit(); lamp hit: passed, light (the sampled one): noHit();
// a face of light's mesh that glows: noHit() with chance 1 / 2, else on, as a chain may end on it and, where it is
// glass or covers partly, pass it; kind: ray kind for veiled scenes (KIND_CAMERA when !veiledUsed)
[ForceInline] func manifoldTrace<S: IScene>(scene: S, origin: float3, dir: float3, max_d: float, surface: bool, own: Hit,
    light: Hit, inout rng: uint, kind: uint) -> Hit {
    var pos: float3 = origin; var rem: float = max_d; var surf: bool = surface; var left: Hit = own;
    for (var hop: uint = 0u; hop < 32u; hop++) { // Past all LAST_VERTEX lets a path cross
        let h: Hit = scene.traverseInstanceBVH(Ray(pos, dir), true, rem, surf, left, false, kind,
            select(0.0f, distance(origin, pos), scene.lampsUsed()));
        if (h.instance_index == UINT_MAX || (h.is_point_light != 0u && light.is_point_light != 0u
            && h.instance_index == light.instance_index)) return noHit();
        if (h.is_point_light == 0u && light.is_point_light == 0u && h.instance_index == light.instance_index
            && scene.lightSlot(h) != UINT_MAX && random(rng) < 0.5f) return noHit();
        let hp: float3 = pos + dir * h.distance;
        if (h.is_point_light == 0u) {
            // Its coverage may read the length
            let s: Surface = scene.manifoldSurfaceAt(h, hp, 0u, dir,
                select(h.distance, distance(origin, hp), scene.passesSeen()));
            if (!s.skip && scene.isManifoldCaster(h) && manifoldEligible(s.material)) return h;
            if (!(s.skip || s.alone || surfaceCoverage(s) < 1.0f || s.material.transmission > 0.0f)) return noHit();
        }
        rem -= h.distance; if (!(rem > 0.0f)) return noHit();
        pos = hp; surf = h.is_point_light == 0u; left = h;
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

// Where a path's ray set out from x for casters, lifted off its face, and those it met; kind: is_surface, 4 k
public struct ManifoldPoint { public float2 uv; public uint instance_index, triangle_index; }
public struct ManifoldTrail {
    public float3 x; public uint kind; public float wavelength; public ManifoldPoint at[MANIFOLD_CHAIN];
}

// x -> hits[0..k-1] -> L; m_i (xy; z = sqrt(1 - |xy|^2)), ior_i(λ), alpha_i, dist_i (exact Hit.distance for host skip),
// flags (bit i: refracting, i+8: outward < 0, i+16: manifoldTurned, in a trail's kind too)
struct ManifoldChain {
    ManifoldPoint hits[MANIFOLD_CHAIN];
    float2 m[MANIFOLD_CHAIN]; float ior[MANIFOLD_CHAIN]; float alpha[MANIFOLD_CHAIN]; float dist[MANIFOLD_CHAIN];
    uint material[MANIFOLD_CHAIN];
    uint flags, k, bounces; float wavelength; float3 spectral_weight;
}
func manifoldHit(HELD c: ManifoldChain, i: uint) -> Hit {
    let pt: ManifoldPoint = c.hits[i];
    return Hit(pt.uv, pt.instance_index, pt.triangle_index, 0u, c.dist[i]);
}
func manifoldSetHit(inout c: ManifoldChain, i: uint, h: Hit) {
    c.hits[i] = ManifoldPoint(h.uv, h.instance_index, h.triangle_index); c.dist[i] = h.distance;
}
func manifoldRefracts(HELD c: ManifoldChain, i: uint) -> bool { return ((c.flags >> i) & 1u) != 0u; }
func manifoldOutward(HELD c: ManifoldChain, i: uint) -> float { return select(1.0f, -1.0f, ((c.flags >> (i + 8u)) & 1u) != 0u); }

// Whether SMS solves caster i by the side of its groove that its bump doesn't paint
static const uint MANIFOLD_TURNED = 0x3F0000u;
[ForceInline] func manifoldGrooved<S: IScene>(scene: S) -> bool { return scene.reliefUsed() && scene.manifoldNormalUsed(); }
func manifoldTurned<S: IScene>(scene: S, HELD c: ManifoldChain, i: uint) -> bool { return manifoldGrooved(scene) && ((c.flags >> (i + 16u)) & 1u) != 0u; }
func manifoldBounces<S: IScene>(scene: S, HELD c: ManifoldChain, i: uint) -> uint { return select(0u, (c.bounces >> (4u * i)) & 15u, manifoldGrooved(scene)); }

// The kind of the ray that leaves caster i - 1, or x, whose lobes the solver sums and takes for diffuse ones
func manifoldKind(HELD c: ManifoldChain, i: uint, x_is_surface: bool) -> uint {
    if (i == 0u) return select(BOUNCE_VOLUME, BOUNCE_DIFFUSE, x_is_surface);
    return select(BOUNCE_GLOSSY, BOUNCE_TRANSMISSION, manifoldRefracts(c, i - 1u));
}

func manifoldPoint<S: IScene>(scene: S, hit: ManifoldPoint) -> float3 {
    let tri: float3x3 = scene.worldTriangle(hit.instance_index, hit.triangle_index);
    return tri[0] + hit.uv.x * (tri[1] - tri[0]) + hit.uv.y * (tri[2] - tri[0]);
}

// A facet's corner from x and its edges: p_i from x round with the way to them, not with x's from the world's origin
func manifoldTriangle<S: IScene>(scene: S, x: float3, hit: ManifoldPoint) -> float3x3 {
    let tri: float3x3 = scene.worldTriangle(hit.instance_index, hit.triangle_index);
    return float3x3(tri[0] - x, tri[1] - tri[0], tri[2] - tri[0]);
}
// C_i(p_i-1, p_i, p_i+1), p_-1 = x, p_k = L, the steps' p_i from x; err2 = sum |C_i|^2, facing: every h on its n_i's side
[noinline] func manifoldChainEval<S: IScene>(scene: S, x: float3, L_vec: float3, is_distant: bool, ref: float3, HELD c: ManifoldChain,
    inout steps: ManifoldStep[MANIFOLD_CHAIN], out err2: float, out facing: bool) -> bool {
    err2 = 0.0f; facing = true;
    var tri: float3x3 = manifoldTriangle(scene, x, c.hits[0]);
    for (var i: uint = 0u; i < c.k; i++) {
        let last: bool = i + 1u == c.k;
        var prev: float3 = float3(0.0f); var pdu: float3 = float3(0.0f); var pdv: float3 = float3(0.0f);
        if (i > 0u) { prev = steps[i - 1u].p; pdu = steps[i - 1u].dp_du; pdv = steps[i - 1u].dp_dv; }
        var next: float3 = select(L_vec - x, L_vec, is_distant); var ndu: float3 = float3(0.0f); var ndv: float3 = float3(0.0f);
        var next_tri: float3x3 = {};
        if (!last) {
            let nh: ManifoldPoint = c.hits[i + 1u];
            next_tri = manifoldTriangle(scene, x, nh);
            ndu = next_tri[1]; ndv = next_tri[2];
            next = next_tri[0] + nh.uv.x * ndu + nh.uv.y * ndv;
        }
        var st: ManifoldStep; var face: bool;
        if (!manifoldEval(scene, prev, c.hits[i], tri, next, is_distant && last, manifoldRefracts(c, i), c.ior[i],
            ref, c.m[i], i > 0u, pdu, pdv, !last, ndu, ndv, manifoldTurned(scene, c, i), manifoldBounces(scene, c, i), st, face)) return false;
        err2 += dot(st.C, st.C); facing = facing && face;
        steps[i] = st; tri = next_tri;
    }
    return true;
}

func manifoldSway(X: float4, HELD st: ManifoldStep) -> float {
    return length(float2(length(X.x * st.dp_du + X.z * st.dp_dv), length(X.y * st.dp_du + X.w * st.dp_dv)));
}
// J duv = -C, J block-tridiagonal (C_i in p_i-1, p_i, p_i+1), by block LU; det dC/dA prod d1_i^2 =
// prod det pivot_i d1_i^2 / area_i (dimensionless solid-angle Jacobian, free of float32 overflow/underflow)
// sway_i: |dp_i| by an error of 1 in the last C, whose pivot is what a fold takes to 0; the other rows' errors go through it.
// Where swayed it is left in C_i.y, as C is spent here. Out of line: taken into manifoldAgain its arrays stay on a thread's
// stack below every trial, 144 bytes
[noinline] func manifoldChainStep(k: uint, inout steps: ManifoldStep[MANIFOLD_CHAIN], out duv: float2[MANIFOLD_CHAIN],
    out solvable: bool, swayed: bool) -> float {
    duv = {}; solvable = true;
    var pivots: float4[MANIFOLD_CHAIN] = {}; var rhs: float2[MANIFOLD_CHAIN] = {};
    var det: float = 1.0f;
    for (var i: uint = 0u; i < k; i++) {
        var pivot: float4 = float4(steps[i].dC_du.x, steps[i].dC_dv.x, steps[i].dC_du.y, steps[i].dC_dv.y);
        var r: float2 = -steps[i].C; steps[i].C = float2(0.0f);
        if (i > 0u) {
            let ratio: float4 = m2Mul(steps[i].b_prev, m2Inverse(pivots[i - 1u]));
            pivot -= m2Mul(ratio, steps[i - 1u].b_next);
            r -= m2Apply(ratio, rhs[i - 1u]);
        }
        let d: float = m2Det(pivot);
        if (d == 0.0f) { solvable = false; return 0.0f; }
        if (k > 1u) solvable = solvable && abs(d) > MANIFOLD_CONDITION * length(pivot.xz) * length(pivot.yw);
        pivots[i] = pivot; rhs[i] = r;
        det *= (d * steps[i].d1 / steps[i].area) * steps[i].d1;
    }
    if (!solvable) return det;
    var X: float4 = float4(0.0f);
    for (var j: uint = k; j > 0u; j--) {
        var r: float2 = rhs[j - 1u];
        let inverse: float4 = m2Inverse(pivots[j - 1u]);
        if (j < k) r -= m2Apply(steps[j - 1u].b_next, duv[j]);
        duv[j - 1u] = m2Apply(inverse, r);
        if (swayed) {
            if (j < k) X = m2Mul(inverse, m2Mul(steps[j - 1u].b_next, X)); else X = inverse;
            steps[j - 1u].C.y = manifoldSway(X, steps[j - 1u]);
        }
    }
    return det;
}

// w_i above but for the step left, dist the chain's way to p_i
func manifoldDoubt(k: uint, HELD st: ManifoldStep, dist: float, sway: float) -> float {
    return MANIFOLD_NOISE * manifoldRadius(st) * (float(k) * sway / dist + 1.0f);
}

// Newton manifold walk across a curved triangle mesh with backtracking and BVH reprojection across triangle edges; a find's
// C_i.x holds how far from p_i its place may be, w_i and the step left
// k > 1: p_i' off its triangle => trace p_i-1' -> p_i' (p_-1' = x), same instance
[noinline] func manifoldWalk<S: IScene>(scene: S, x: float3, x_is_surface: bool, L_vec: float3,
    is_distant: bool, ref: float3, inout c: ManifoldChain, out det_area: float,
    inout star: float3[MANIFOLD_CHAIN], inout doubt: float[MANIFOLD_CHAIN], out d0: float) -> bool {
    det_area = 0.0f; d0 = 0.0f;
    var steps: ManifoldStep[MANIFOLD_CHAIN];
    var err2: float; var facing: bool;
    if (!manifoldChainEval(scene, x, L_vec, is_distant, ref, c, steps, err2, facing)) return false;
    var unused: uint = 0u; var beta: float = 1.0f; var moved: bool = true; var duv: float2[MANIFOLD_CHAIN] = {};
    // Of c's step, kept while beta alone changes: p_i from x, its displacement and in w the scale capping |step_i| to d_i
    var from: float3[MANIFOLD_CHAIN] = {}; var step: float4[MANIFOLD_CHAIN] = {};
    var saved: ManifoldPoint[MANIFOLD_CHAIN]; var saved_dist: float[MANIFOLD_CHAIN];
    var tol2: float = 0.0f; var thin: bool = false; var settled: bool = false; var chain_scale: float = 1.0f;
    var still: bool = false; var floored: bool = false; // Whether c's step is within w, and the last one was and left C as it was
    var asked: bool = false; // Whether a step left was small enough, and taken only as it leads out of its facet
    for (var iter: uint = 0u; iter <= MANIFOLD_MAX_ITER; iter++) {
        var solvable: bool = true;
        if (moved) {
            tol2 = 0.0f; thin = false; chain_scale = 1.0f;
            for (var i: uint = 0u; i < c.k; i++) {
                let tol: float = MANIFOLD_EPS + MANIFOLD_ULPS * manifoldRadius(steps[i]) / steps[i].d1; tol2 += tol * tol;
            }
            // Only where C is within its tolerance can a walk end, and only there w and the sway are asked for
            let near: bool = err2 < tol2;
            let before: float = det_area; det_area = manifoldChainStep(c.k, steps, duv, solvable, near);
            // The step left and w in units of the last step, which changed det J by the share change
            var left: float = 0.0f; var blur: float = 0.0f; still = true; var within: bool = true;
            let min_d1: float = 0.25f * steps[0].d1;
            var dist: float = 0.0f;
            for (var i: uint = 0u; i < c.k; i++) {
                dist += steps[i].d1;
                let last: float = length(steps[i].p - from[i]); from[i] = steps[i].p;
                let along: float3 = duv[i].x * steps[i].dp_du + duv[i].y * steps[i].dp_dv; let step_len: float = length(along);
                step[i] = float4(along, select(1.0f, steps[i].d1 / step_len, step_len > steps[i].d1));
                chain_scale = min(chain_scale, select(1.0f, dist / step_len, step_len > dist));
                if (near) {
                    let w: float = manifoldDoubt(c.k, steps[i], dist, steps[i].C.y); let unit: float = max(last, MANIFOLD_SETTLED * w);
                    left = max(left, step_len / unit); blur = max(blur, w / unit); still = still && step_len <= w;
                    steps[i].C.x = w + step_len; let ahead: float2 = c.hits[i].uv + duv[i];
                    within = within && ahead.x >= 0.0f && ahead.y >= 0.0f && ahead.x + ahead.y <= 1.0f;
                }
                if (i > 0u && steps[i].d1 < min_d1) thin = true;
            }
            let change: float = abs(det_area - before) / min(abs(det_area), abs(before));
            settled = near && solvable && change * (left + blur) <= MANIFOLD_APART && (floored || ((within || asked) && change * left <= MANIFOLD_SETTLED));
            asked = asked || (solvable && near && change * left <= MANIFOLD_SETTLED);
        }
        if (err2 < tol2 && facing && settled) {
            for (var i: uint = 0u; i < c.k; i++) { star[i] = steps[i].p; doubt[i] = steps[i].C.x; }
            d0 = steps[0].d1;
            return true;
        }
        if (iter == MANIFOLD_MAX_ITER || (thin && iter >= MANIFOLD_THIN_ITER + uint(asked)) || !solvable) return false;
        for (var i: uint = 0u; i < c.k; i++) { saved[i] = c.hits[i]; saved_dist[i] = c.dist[i]; }
        var projected: bool = true;
        var origin: float3 = x; var surface: bool = x_is_surface; var own: Hit = noHit();
        for (var i: uint = 0u; i < c.k && projected; i++) {
            let scale: float = beta * select(step[i].w, chain_scale, thin);
            let next_uv: float2 = saved[i].uv + duv[i] * scale;
            if (next_uv.x >= 0.0f && next_uv.y >= 0.0f && next_uv.x + next_uv.y <= 1.0f) c.hits[i].uv = next_uv;
            else {
                let to_t: float3 = x + from[i] + step[i].xyz * scale - origin;
                let tl2: float = dot(to_t, to_t);
                projected = tl2 > 1e-12f;
                if (projected) {
                    let proj: Hit = manifoldTrace(scene, origin, to_t * rsqrt(tl2), POW32, surface, own, noHit(),
                        unused, select(KIND_CAMERA, manifoldKind(c, i, x_is_surface), scene.veiledUsed()));
                    projected = proj.instance_index == saved[i].instance_index;
                    if (projected) manifoldSetHit(c, i, proj);
                }
            }
            if (i + 1u < c.k) { origin = manifoldPoint(scene, c.hits[i]); surface = true; own = manifoldHit(c, i); }
        }
        var next_err2: float; var next_facing: bool;
        moved = projected && manifoldChainEval(scene, x, L_vec, is_distant, ref, c, steps, next_err2, next_facing);
        floored = moved && still && next_err2 >= err2 && next_err2 < tol2; moved = moved && (floored || next_err2 < err2 || (asked && next_err2 < tol2));
        if (moved) { err2 = next_err2; facing = next_facing; beta = min(1.0f, 2.0f * beta); }
        else {
            for (var i: uint = 0u; i < c.k; i++) { c.hits[i] = saved[i]; c.dist[i] = saved_dist[i]; }
            beta *= 0.5f; if (beta < 1e-3f) return false;
        }
    }
    return false;
}

// |p| + |dp/du| + |dp/dv|: float32 rounding scale at p
func manifoldRadius(HELD st: ManifoldStep) -> float {
    return length(st.p) + length(st.dp_du) + length(st.dp_dv);
}

[ForceInline] func manifoldNormalAt<S: IScene>(scene: S, vn: float3x3, hit: Hit, d1: float, out smooth_n: float3,
    turned: bool = false) -> float3 {
    smooth_n = normalize(vn[0] + hit.uv.x * (vn[1] - vn[0]) + hit.uv.y * (vn[2] - vn[0]));
    var n_s: float3 = smooth_n;
    if (scene.manifoldNormalUsed()) {
        let mapped: float3 = scene.manifoldNormal(hit, d1)[0].xyz;
        n_s = select(n_s, mapped, dot(mapped, mapped) > 0.0f);
        if (turned) n_s = reliefTurned(n_s, smooth_n);
    }
    return n_s;
}
// Recompute shading geometry on one converged hit in registers (never stored in ManifoldStep[])
func manifoldShade<S: IScene>(scene: S, prev: float3, hit: Hit, next: float3, is_distant: bool, refracting: bool,
    ior: float, outward: float, turned: bool, bounces: uint) -> ManifoldShade {
    let tri: float3x3 = scene.worldTriangle(hit.instance_index, hit.triangle_index);
    let vn: float3x3 = scene.worldNormals(hit.instance_index, hit.triangle_index);
    let p: float3 = tri[0] + hit.uv.x * (tri[1] - tri[0]) + hit.uv.y * (tri[2] - tri[0]);
    let n_g: float3 = normalize(cross(tri[1] - tri[0], tri[2] - tri[0])) * outward;
    let to_x: float3 = prev - p; let d1: float = length(to_x); var v_p: float3 = to_x / d1;
    var smooth_n: float3;
    let n0: float3 = manifoldNormalAt(scene, vn, hit, d1, smooth_n, turned);
    var n_s: float3 = n0;
    var wo_p: float3 = select(normalize(next - p), next, is_distant);
    let same_geom: bool = dot(n_g, v_p) * dot(n_g, wo_p) > 0.0f;
    if (bounces != 0u) {
        let n1: float3 = reliefTurned(n0, smooth_n);
        let pre_R: uint = bounces & 3u; let post_R: uint = (bounces >> 2u) & 3u;
        for (var k: uint = 0u; k < pre_R; k++) { let m: float3 = select(n0, n1, (k & 1u) != 0u); v_p -= 2.0f * dot(v_p, m) * m; }
        for (var k: uint = pre_R + post_R; k > pre_R; k--) { let m: float3 = select(n0, n1, (k & 1u) != 0u); wo_p -= 2.0f * dot(wo_p, m) * m; }
        if ((pre_R & 1u) != 0u) n_s = n1;
    }
    let n_dot_v: float = dot(n_s, v_p);
    let n_i: float3 = select(-n_s, n_s, n_dot_v >= 0.0f);
    let eta: float2 = float2(select(1.0f, ior, n_dot_v < 0.0f), select(ior, 1.0f, n_dot_v < 0.0f));
    let sgn: float = select(-1.0f, 1.0f, eta.x > eta.y);
    let h: float3 = normalize(select(v_p + wo_p, sgn * (eta.x * v_p + eta.y * wo_p), refracting));
    return ManifoldShade(n_s, n_g, n_i, v_p, wo_p, h, eta, smooth_n, same_geom);
}

// BSDF * |cos| / D(h) at caster vertex p*, matching bsdf.slang for smooth and rough refraction/reflection
func manifoldBSDFWeight(HELD st: ManifoldShade, HELD mat: Material, refracting: bool, random_state: uint) -> float3 {
    let n_i_dot_v: float = dot(st.n_i, st.v_p); let v_dot_h: float = dot(st.v_p, st.h);
    let n_i_dot_l: float = dot(st.n_i, st.wo_p); let l_dot_h: float = dot(st.wo_p, st.h);
    if (!(n_i_dot_v > 0.0f) || !(v_dot_h > 0.0f)) return float3(0.0f);
    let same_geom: bool = st.same_geom;
    if (refracting && (same_geom || !(n_i_dot_l < 0.0f) || !(l_dot_h < 0.0f))) return float3(0.0f);
    if (!refracting && (!same_geom || !(n_i_dot_l > 0.0f))) return float3(0.0f);
    if (refracting && st.eta.x * st.eta.x * (1.0f - v_dot_h * v_dot_h) >= st.eta.y * st.eta.y) return float3(0.0f);
    let alpha: float = mat.roughness * mat.roughness; let frame: AnisotropicFrame = anisotropicFrame(mat, st.n_s);
    let sp: SheenProfile = sheenProfile(st.v_p, st.n_i, mat);
    let w: Weights = lobeWeights(-st.v_p, st.v_p, st.n_i, facetsAt(-st.v_p, st.n_i, st.h, mat), st.h, frame,
        sp, mat, st.eta.x, st.eta.y);
    let g1_v: float = maskingG1(st.v_p, st.n_i, 1.0f, alpha, frame);
    var g1_l: float = maskingG1(st.wo_p, st.n_i, select(1.0f, -1.0f, refracting), alpha, frame);
    var carried: float3 = float3(1.0f);
    // The first bounce off rough glass, as BSDF() holds it
    if (bouncesOn(mat, st.eta.x, st.eta.y)) g1_l = glassLeaving(w, random_state, st.v_p, st.wo_p, st.n_i,
        alpha, frame, refracting, carried);
    if (refracting) {
        let denom: float = st.eta.x * v_dot_h + st.eta.y * l_dot_h;
        let jac_ho: float = st.eta.y * st.eta.y * abs(l_dot_h) / max(denom * denom, LEAST_NORMAL);
        var f_m: float3 = w.refract_weight * sqrt(mat.albedo) * (g1_v * g1_l * v_dot_h / n_i_dot_v * jac_ho);
        if (sp.on && bouncesOn(mat, st.eta.x, st.eta.y) && !isThin(mat) && st.eta.y == 1.0f && st.eta.x != 1.0f)
            f_m *= sheenExitAtten(max(dot(negate(st.n_i), st.wo_p), 0.0f), sp.row.velvet, sp.row.j, float2(sp.row.t, sp.row.most), mat.sheen).xyz;
        return f_m;
    }
    return w.F * carried * (g1_v * g1_l / (4.0f * n_i_dot_v));
}

[ForceInline] func lightHeld<S: IScene>(scene: S, hit: Hit) -> bool {
    let slot: uint = scene.lightSlot(hit); var held: bool = false;
    if (slot != UINT_MAX && scene.lightBounds(0u).phi > 0.0f) lightLeaf(scene, slot, held);
    return held;
}

public struct ManifoldVertex {
    public float3 x, in_dir; public bool is_surface, is_inside, mixed; public float g_in, wavelength;
    public Surface surface; public Material material; public float2 eta; public Facets facets;
    public ShadowContext context; public uint b;
    // Bounce limits
    public uint last_b, counts, limits;
#ifdef FK_BDPT // Whether smooth casters alone are its, and its light in the scene's three colours whatever the wavelength:
    // bidirectional tracing's, which weighs a wavelength itself and leaves a rough caster to its paths
    public bool sharp;
#endif
}

// Evaluate vertex F_x(wi_x) (phaseHG at volume scatter or BSDF * cos at surface) and segment-1 ray origin/medium
func manifoldVertexWeight(HELD v: ManifoldVertex, wi_x: float3, out passes: bool, out ext_1: float3,
    out fill_1: uint2, slots: uint) -> float3 {
    if (!v.is_surface) {
        passes = false; ext_1 = v.context.extinction_front; fill_1 = v.context.fillings.zw;
        return float3(phaseHG(v.g_in, dot(v.in_dir, wi_x)));
    }
    let front: bool = dot(v.context.side, wi_x) > 0.0f;
    ext_1 = select(v.context.extinction_behind, v.context.extinction_front, front);
    fill_1 = select(front, v.context.fillings.zw, v.context.fillings.xy);
    passes = wrongSide(v.is_inside, false, wi_x, v.surface.geometry_n);
    if (fullTarget() && v.mixed) {
        var density_x: float; var terms: float3[6]; var lobes: float[6]; var rough: bool;
        mixLobes(v.in_dir, wi_x, v.surface.smooth_n, surfaceClosureOffset(v.surface), surfaceClosureRaw(v.surface),
            v.wavelength, passes, v.surface.random_state, terms, lobes, density_x, rough);
        var f_mixed: float3 = float3(0.0f);
        for (var i: uint = 0u; i < 6u; i++) { if ((slots >> i & 1u) != 0u) f_mixed += terms[i]; }
        return f_mixed;
    }
    if (coatCovers(v.material, v.surface.random_state)) {
        if ((slots & MANIFOLD_SLOTS.w) == 0u || passes || (v.is_inside && !isThin(v.material))
            || dot(v.material.coat_normal, v.material.coat_normal) > 0.0f
            || (sheenUsed() && rgb_to_greyscale(v.material.sheen) > 0.0f)) return float3(0.0f);
        return float3(coatMirrorPdf(v.in_dir, wi_x, v.surface.smooth_n, v.material));
    }
    var throughputs: float3[6]; var pdfs: float[6];
    BSDF(v.in_dir, wi_x, v.surface.smooth_n, v.material, v.eta.x, v.eta.y, passes, v.facets, v.surface.random_state,
        throughputs, pdfs);
    var f_x: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) { if (pdfs[i] > 0.0f && (slots >> i & 1u) != 0u) f_x += throughputs[i] * pdfs[i]; }
    return f_x;
}

// Caster i of a chain met at hit from prev: its material's constants, λ ~ p(λ) where draws at an RGB path's dispersive one
func manifoldCaster<S: IScene>(scene: S, hit: Hit, i: uint, prev: float3, draws: bool, inout c: ManifoldChain, inout rng: uint) -> bool {
    c.material[i] = scene.manifoldMaterial(hit);
    let p: float3 = manifoldPoint(scene, ManifoldPoint(hit.uv, hit.instance_index, hit.triangle_index));
    let surf: Surface = scene.manifoldSurfaceAt(hit, p, rng, normalize(p - prev), 0.0f);
    if (surf.skip || !manifoldEligible(surf.material)) return false;
    if (draws && c.wavelength == 0.0f && scene.dispersionUsed() && dispersive(surf.material)) {
        let drawn: float2 = sampleWavelength(random(rng));
        c.wavelength = drawn.x; c.spectral_weight = wavelengthWeights(drawn.x) / drawn.y;
    }
    let refr: bool = surf.material.transmission > 0.0f && surf.material.ior != 1.0f;
    c.ior[i] = wavelengthIor(surf.material, c.wavelength);
    c.alpha[i] = surf.material.roughness * surf.material.roughness;
    let tri: float3x3 = scene.worldTriangle(hit.instance_index, hit.triangle_index);
    let inv: bool = dot(surf.geometry_n, cross(tri[1] - tri[0], tri[2] - tri[0])) < 0.0f;
    let mask: uint = (1u << i) | (1u << (i + 8u));
    c.flags = (c.flags & ~mask) | select(0u, 1u << i, refr) | select(0u, 1u << (i + 8u), inv);
    return true;
}

// Seed: wo_i = refract(v_i, m_i), reflect(v_i, m_i) where not refracting, traced to p_i+1 while a caster, TIR => k = i + 1,
// k <= most; first: m_i ~ D, ior_i(λ), alpha_i, lobe_i, λ ~ p(λ) at an RGB path's dispersive caster;
// trial: same k, same instances and materials
[noinline] func manifoldContinue<S: IScene>(scene: S, x: float3, ref: float3, light: Hit, first: bool, most: uint,
    inout c: ManifoldChain, inout rng: uint) -> bool {
    var hit: Hit = manifoldHit(c, 0u); var prev: float3 = x; var in_dir: float3 = float3(0.0f);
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
            if (!manifoldCaster(scene, hit, i, prev, true, c, rng)) return false;
            // Local microfacet normal offset m from isotropic GGX NDF D(m) * m.z (delta (0, 0, 1) when smooth)
            var m_loc: float2 = float2(0.0f);
            let u1: float = random(rng); let u2: float = random(rng);
            if (c.alpha[i] > 0.0f) {
                let cos_t: float = rsqrt(1.0f + c.alpha[i] * c.alpha[i] * u1 / max(1.0f - u1, 1e-7f));
                let sin_t: float = sqrt(max(1.0f - cos_t * cos_t, 0.0f));
                m_loc = float2(sin_t * cos(2.0f * PI * u2), sin_t * sin(2.0f * PI * u2));
            }
            c.m[i] = m_loc;
        }
        manifoldSetHit(c, i, hit);
        // wo by the offset normal m in manifoldEval's frame at p: h(v, wo) = m
        let p: float3 = manifoldPoint(scene, c.hits[i]);
        let vn: float3x3 = scene.worldNormals(hit.instance_index, hit.triangle_index);
        var drop_n: float3;
        let n_s: float3 = manifoldNormalAt(scene, vn, hit, length(prev - p), drop_n);
        let v_p: float3 = select(-in_dir, normalize(prev - p), i == 0u); let n_dot_v: float = dot(n_s, v_p);
        let n_i: float3 = select(-n_s, n_s, n_dot_v >= 0.0f);
        let ref_t: float3 = manifoldFrameRef(ref, vn);
        let s: float3 = normalize(ref_t - n_i * dot(ref_t, n_i));
        let m_z: float = sqrt(max(1.0f - dot(c.m[i], c.m[i]), 0.0f));
        let m: float3 = c.m[i].x * s + c.m[i].y * cross(n_i, s) + m_z * n_i;
        let cos_i: float = dot(v_p, m);
        if (!(cos_i > 0.0f)) return false;
        let refr: bool = manifoldRefracts(c, i);
        let ratio: float = select(1.0f / c.ior[i], c.ior[i], n_dot_v < 0.0f);
        let sin2_t: float = ratio * ratio * (1.0f - cos_i * cos_i);
        let wo: float3 = select(2.0f * cos_i * m - v_p, (ratio * cos_i - sqrt(max(1.0f - sin2_t, 0.0f))) * m
            - ratio * v_p, refr);
        prev = p; hit = noHit();
        if (!(refr && sin2_t >= 1.0f)) {
            in_dir = normalize(wo);
            hit = manifoldTrace(scene, p, in_dir, POW32, true, manifoldHit(c, i), light, rng,
                select(KIND_CAMERA, manifoldKind(c, i + 1u, true), scene.veiledUsed()));
        }
    }
    if (first && hit.instance_index == UINT_MAX) c.k = most;
    return hit.instance_index == UINT_MAX && c.k == most;
}

// live: b + k <= last_b, counts past x's kind and c_1..c_k-1 within limits
func manifoldLive(HELD v: ManifoldVertex, HELD c: ManifoldChain, kind: uint) -> bool {
    var counts: uint = taken(v.counts, kind);
    for (var i: uint = 0u; i + 1u < c.k; i++) counts = taken(counts, select(BOUNCE_GLOSSY, BOUNCE_TRANSMISSION, manifoldRefracts(c, i)));
    return v.b + c.k <= v.last_b && withinLimits(counts, v.limits);
}

// What the trials of one solve share, x where its rays set out
struct ManifoldAim { float3 x; bool is_surface; float3 axis, ref; float3 L_vec; bool is_distant; Hit L_hit; uint most; }
func manifoldAim(x: float3, is_surface: bool, L_vec: float3, is_distant: bool, L_hit: Hit) -> ManifoldAim {
    let axis: float3 = select(normalize(L_vec - x), L_vec, is_distant);
    let ref: float3 = select(float3(1.0f, 0.0f, 0.0f), float3(0.0f, 1.0f, 0.0f), abs(axis.x) > 0.7f);
    // Sky past two or more casters: the path tracer's; distant sun lamps solve full chains
    return ManifoldAim(x, is_surface, axis, ref, L_vec, is_distant, L_hit,
        select(MANIFOLD_CHAIN, 1u, is_distant && L_hit.instance_index == UINT_MAX));
}
func manifoldSeed<S: IScene>(scene: S, HELD solve: ManifoldAim, inout rng: uint) -> Hit {
    return scene.sampleManifoldCaster(solve.x, solve.axis, float3(random(rng), random(rng), random(rng)));
}

// Whether a fresh trial of c's casters and facets ends at the solution star again
[noinline] func manifoldFinds<S: IScene>(scene: S, HELD solve: ManifoldAim, HELD c: ManifoldChain, HELD star: float3[MANIFOLD_CHAIN],
    HELD star_doubt: float[MANIFOLD_CHAIN], star_det: float, inout rng: uint) -> bool {
    var trial: ManifoldChain = c; var det_area: float = 0.0f;
    var found_p: float3[MANIFOLD_CHAIN] = {}; var found_doubt: float[MANIFOLD_CHAIN] = {}; var found_d0: float = 0.0f;
    manifoldSetHit(trial, 0u, manifoldSeed(scene, solve, rng));
    var found: bool = trial.hits[0].instance_index == c.hits[0].instance_index
        && manifoldContinue(scene, solve.x, solve.ref, solve.L_hit, false, solve.most, trial, rng)
        && manifoldWalk(scene, solve.x, solve.is_surface, solve.L_vec, solve.is_distant, solve.ref, trial, det_area,
            found_p, found_doubt, found_d0);
    found = found && (det_area > 0.0f) == (star_det > 0.0f);
    for (var i: uint = 0u; i < c.k && found; i++) {
        let diff: float3 = found_p[i] - star[i]; let radius: float = 2.0f * (found_doubt[i] + star_doubt[i]);
        found = dot(diff, diff) < radius * radius;
    }
    return found;
}

// Unbiased SMS solver connecting vertex v through a refractive/reflective caster, or a chain of them, to light L
// p(p*) = p D(m) |det dC/dA|, p the share of seeds whose walk reaches p*; K the first fresh trial that re-finds it,
// M = MANIFOLD_SURE_TRIALS, R_t = R_t-1 [u_t mod t >= 2] past M, u_t uniform in 0..floor(2^32 / t) t - 1:
// E[R_t] = prod_{s=M+1..t} (s - 2) / s = M (M - 1) / (t (t - 1)), w_t = 1 / E[R_t], 1 up to M
// E[N] = 1 + sum_{t>=1} P(K > t) E[R_t] w_t = sum_{t>=0} (1 - p)^t = 1 / p
// E[trials] <= 1 + M + sum_{t>M} E[R_t-1] = 2 M + 1 whatever p, by R_t of 1 / t^2, not 1 / t; t meets 2^32 at P < 6e-14
// => contrib N; by T = MANIFOLD_TRIALS alone where a path meets the light too: E[N_T] = (1 - (1 - p)^(T + 1)) / p
// A one-sided light shines from its back -L_n; a sphere of radius L_r from within as well, as the path tracer sees it:
// p = L - d wo inside it iff |p - c|^2 = L_r^2 + 2 L_r d L_n.wo + d^2 < L_r^2 <=> d < -2 L_r L_n.wo
[noinline] func manifoldSolve<S: IScene>(scene: S, HELD v: ManifoldVertex, L_vec: float3, is_distant: bool, L_rad: float3,
    L_n: float3, L_hit: Hit, L_one_sided: bool, L_r: float, inout rng: uint, throughput: float3,
    spectral_weight: float3, L_soft: bool, L_hidden: uint) -> float3 {
    // x lifted to the side the light leaves by, as a path's ray sets out there: behind x's face 1 / 2 where it may pass it
    let sided: bool = v.is_surface && (v.mixed || v.material.transmission > 0.0f || isTranslucent(v.material));
    let behind: bool = sided && random(rng) < 0.5f;
    let x: float3 = v.x + select(0.0f, v.surface.geometry_offset, v.is_surface)
        * select(1.0f, -1.0f, v.is_inside != behind) * liftNormal(scene, v.surface);
    let solve: ManifoldAim = manifoldAim(x, v.is_surface, L_vec, is_distant, L_hit);
    let seen_b: uint = v.context.depth;
    var sky_rad: float3 = L_rad;
    var c: ManifoldChain = {};
    // A flat path's chains part their light, as its three-coloured one's do
    c.wavelength = v.wavelength; c.spectral_weight = spectral_weight;
    let seed_hit: Hit = manifoldSeed(scene, solve, rng);
    if (seed_hit.instance_index == UINT_MAX) return float3(0.0f);
    manifoldSetHit(c, 0u, seed_hit);
    let walked: bool = manifoldContinue(scene, x, solve.ref, L_hit, true, solve.most, c, rng);
#ifdef FK_BDPT
    for (var i: uint = 0u; i < c.k && v.sharp; i++) { if (c.alpha[i] > 0.0f) return float3(0.0f); }
#endif
    let kinds: uint3 = uint3(uint(manifoldLive(v, c, BOUNCE_DIFFUSE)), uint(manifoldLive(v, c, BOUNCE_TRANSMISSION)),
        uint(manifoldLive(v, c, BOUNCE_GLOSSY)));
    // A mixed x's closures summed per slot: its slots by kind alone
    let rough: uint = uint(v.mixed || v.material.roughness >= MANIFOLD_ROUGH);
    let slots: uint = select(kinds.x, kinds.z, !v.mixed && diffuseLobe(v.material) == LOBE_METAL)
        | kinds.x * (MANIFOLD_SLOTS.x - 16u) | select(kinds.x, kinds.z, !v.mixed && toonLobe(v.material) == LOBE_TOON_GLOSSY) * 16u
        | kinds.y * rough * MANIFOLD_SLOTS.y | kinds.z * rough * MANIFOLD_SLOTS.z
        | kinds.z * uint(v.mixed || v.material.coat_roughness >= MANIFOLD_ROUGH) * MANIFOLD_SLOTS.w;
    if (!(walked && ((v.is_surface && slots != 0u) || (!v.is_surface && manifoldLive(v, c, BOUNCE_VOLUME)))))
        return float3(0.0f);
    if (is_distant && L_hit.instance_index == UINT_MAX) {
        let lobe_0: uint = select(LOBE_REFLECT, LOBE_REFRACT, manifoldRefracts(c, c.k - 1u));
        sky_rad = scene.env_map_sample(L_vec, seen_b + c.k,
            lobe_0 | select(scene.flagsEscapes(), LOBE_ESCAPE, 0u)) * L_rad;
        if (all(sky_rad == float3(0.0f))) return float3(0.0f);
    }
    // A light no path meets, a lamp of no size, is SMS's whole, trials without a bound; under a mapped normal, roulette
    // starts at MANIFOLD_TRIALS so E[trials] <= 2 M + 1 stays small while keeping E[N] = 1 / p exact
    let delta_L: bool = !is_distant && all(L_n == float3(0.0f));
    let unmet: bool = delta_L;
    var bumped: uint = 0u;
    var p_none: float = 1.0f;
    var seed_prev: float3 = x;
    for (var i: uint = 0u; i < c.k && (unmet || manifoldGrooved(scene)) && scene.manifoldNormalUsed(); i++) {
        let hit_i: Hit = manifoldHit(c, i);
        let p_i: float3 = manifoldPoint(scene, c.hits[i]);
        let to_prev: float3 = seed_prev - p_i; let d1_i: float = max(length(to_prev), LEAST_NORMAL);
        let mapped_n: float3 = scene.manifoldNormal(hit_i, d1_i)[0].xyz;
        if (dot(mapped_n, mapped_n) > 0.0f) {
            bumped |= 1u << i;
            if (manifoldGrooved(scene)) {
                let vn: float3x3 = scene.worldNormals(hit_i.instance_index, hit_i.triangle_index);
                let g_raw: float3 = vn[0] + hit_i.uv.x * (vn[1] - vn[0]) + hit_i.uv.y * (vn[2] - vn[0]);
                let g_i: float3 = g_raw * rsqrt(max(dot(g_raw, g_raw), LEAST_NORMAL));
                let v_i: float3 = to_prev / d1_i; let cos_g: float = dot(g_i, v_i); let denom: float = dot(mapped_n, g_i) * cos_g;
                let shown: float = select(1.0f, dot(mapped_n, v_i) / denom, abs(denom) > LEAST_NORMAL);
                let p_local: float = clamp(1.0f - shown, 0.0f, 1.0f);
                let tan_a: float = sqrt(max(1.0f - cos_g * cos_g, 0.0f)) / max(abs(cos_g), 0.1f);
                p_none *= 1.0f - clamp(max(p_local, 0.2f * tan_a), 0.15f, 0.85f);
            }
        }
        seed_prev = p_i;
    }
    let mapped: bool = bumped != 0u;
    // Single-pass unbiased side-set sampling: painted (0) with 1 - p_turn, else one of the 2^n - 1 turned sets
    var side_w: float = 1.0f;
    if (manifoldGrooved(scene) && bumped != 0u) {
        let sets: uint = (1u << countbits(bumped)) - 1u;
        let p_turn: float = clamp(1.0f - p_none, 0.20f, 0.80f);
        if (random(rng) < p_turn) {
            var turned: uint = 1u + min(uint(random(rng) * float(sets)), sets - 1u);
            for (var i: uint = 0u; i < c.k; i++) {
                if (((bumped >> i) & 1u) != 0u) { c.flags |= (turned & 1u) << (i + 16u); turned >>= 1u; }
            }
            side_w = float(sets) / p_turn;
        } else side_w = 1.0f / (1.0f - p_turn);
        // For lights no path meets, unbiasedly sample multi-bounce groove sequences on smooth bumped casters
        if (unmet && c.alpha[c.k - 1u] <= 0.01f) {
            for (var i: uint = 0u; i < c.k; i++) {
                if (((bumped >> i) & 1u) != 0u && c.alpha[i] <= 0.01f) {
                    let p_multi: float = clamp(0.45f * p_turn, 0.15f, 0.45f);
                    if (random(rng) < p_multi) {
                        let refr_i: bool = manifoldRefracts(c, i); let u_m: float = random(rng);
                        let mode_i: uint = select(select(2u, 1u, u_m < 0.80f), select(select(5u, 1u, u_m < 0.90f), 4u, u_m < 0.45f), refr_i);
                        let p_mode: float = select(select(0.20f, 0.80f, u_m < 0.80f), select(0.10f, 0.45f, u_m < 0.90f), refr_i);
                        c.bounces |= mode_i << (4u * i);
                        side_w /= p_multi * p_mode;
                    } else side_w /= 1.0f - p_multi;
                }
            }
        }
    }
    var star_det: float = 0.0f; var star: float3[MANIFOLD_CHAIN] = {}; var doubt: float[MANIFOLD_CHAIN] = {};
    var d0: float = 0.0f;
    if (!manifoldWalk(scene, x, v.is_surface, L_vec, is_distant, solve.ref, c, star_det, star, doubt, d0)
        || !(abs(star_det) > MANIFOLD_FOLD)) return float3(0.0f);
    let det_area: float = abs(star_det);
    for (var i: uint = 0u; i < c.k; i++) {
        if (scene.manifoldMaterial(manifoldHit(c, i)) != c.material[i]) return float3(0.0f);
    }
    // Random states apart from the trials': T correlated with N biases E[T N]
    var shading: uint = hash(rng ^ 0x68e31da4u);
    var passes: bool; var ext_1: float3; var fill_1: uint2;
    let wi_0: float3 = star[0] / d0;
    let f_x: float3 = manifoldVertexWeight(v, wi_0, passes, ext_1, fill_1, slots);
    if (passes != behind || all(f_x == float3(0.0f)) || (scene.reliefUsed() && reliefStops(v.surface, wi_0)))
        return float3(0.0f);
    let last_p: float3 = x + star[c.k - 1u]; let to_last: float3 = L_vec - last_p;
    let last_d2: float = select(length(to_last), 0.0f, is_distant);
    let last_wo_p: float3 = select(to_last / max(last_d2, LEAST_NORMAL), L_vec, is_distant);
    if (((L_hidden >> (manifoldKind(c, c.k, true) / 6u)) & 1u) != 0u) return float3(0.0f);
    var L_term: float3 = sky_rad;
    var sun_dist: float = POW32;
    if (delta_L && L_hit.instance_index == UINT_MAX) {
        if (!(last_d2 > 0.0f)) return float3(0.0f);
        L_term = L_rad / (last_d2 * last_d2);
    } else if (L_hit.instance_index != UINT_MAX) {
        var L_pt: float3 = L_vec; var L_dist: float = last_d2; var L_scale: float = 1.0f;
        if (is_distant) {
            let light: Light = scene.light(L_hit.instance_index);
            sun_dist = raySphere(light.position, light.variance, Ray(last_p, last_wo_p), POW32);
            if (!(sun_dist < POW32)) return float3(0.0f);
            L_pt = last_p + last_wo_p * sun_dist; L_dist = sun_dist;
        } else if (delta_L) {
            if (!(last_d2 > 0.0f)) return float3(0.0f);
            L_scale = 1.0f / (last_d2 * last_d2);
        } else {
            let facing: float = dot(L_n, last_wo_p);
            if (L_one_sided && !(facing > 0.0f || last_d2 < -2.0f * L_r * facing)) return float3(0.0f);
            L_scale = abs(facing) / (last_d2 * last_d2);
        }
        let surf_L: Surface = scene.lightSurfaceAt(L_hit, L_pt, hash(rng ^ 0x165667b1u), last_wo_p, seen_b + c.k, L_dist);
        L_term = select(emitted(scene, surf_L.material.emissive, last_wo_p, surf_L.smooth_n), float3(0.0f), surf_L.skip)
            * L_rad * L_scale;
    }
    if (all(L_term == float3(0.0f))) return float3(0.0f);
    var f: float3 = throughput * f_x * (select(1.0f, 2.0f, sided) * side_w);
    var p_start: float3 = x; var left: Hit = noHit(); var lobe_p: uint = v.context.lobe;
    var surface: bool = v.is_surface; var seg1_len: float = v.context.length;
    for (var i: uint = 0u; i < c.k; i++) {
        let hit_star: Hit = manifoldHit(c, i);
        let refr: bool = manifoldRefracts(c, i);
        let prev_p: float3 = x + select(float3(0.0f), star[max(i, 1u) - 1u], i > 0u); let p: float3 = x + star[i];
        let next_p: float3 = select(x + star[min(i + 1u, c.k - 1u)], L_vec, i + 1u == c.k);
        let b_i: uint = manifoldBounces(scene, c, i);
        let dist_last: bool = is_distant && i + 1u == c.k;
        let sh: ManifoldShade = manifoldShade(scene, prev_p, hit_star, next_p, dist_last,
            refr, c.ior[i], manifoldOutward(c, i), manifoldTurned(scene, c, i), b_i);
        shading = hash(shading);
        let wi_x: float3 = select(-sh.v_p, normalize(p - prev_p), b_i != 0u);
        let wo_orig: float3 = select(sh.wo_p, select(normalize(next_p - p), next_p, dist_last), b_i != 0u);
        let seg1: float3 = p - p_start;
        var surf_p: Surface = scene.manifoldSurfaceAt(hit_star, p, shading, wi_x, length(seg1));
        let ior_p: float = wavelengthIor(surf_p.material, c.wavelength);
        if (surf_p.skip || !manifoldEligible(surf_p.material)
            || (surf_p.material.transmission > 0.0f && surf_p.material.ior != 1.0f) != refr
            || ior_p != c.ior[i] || surf_p.material.roughness * surf_p.material.roughness != c.alpha[i]) return float3(0.0f);
        var leave: float3 = float3(1.0f);
        if (manifoldGrooved(scene)) {
            // What bounces from side to side is the paths' for finite lights, and sampled groove chains for unmet ones
            facingRay(surf_p, wi_x); surf_p.relief_n = sh.smooth_n; let turned: bool = manifoldTurned(scene, c, i);
            if (turned) surf_p.smooth_n = reliefTurned(surf_p.smooth_n, sh.smooth_n);
            if (b_i == 0u) leave = float3(reliefLeaving(surf_p, wi_x, wo_orig, turned));
            else leave = reliefGrooveWeight(surf_p, wi_x, wo_orig, turned, b_i, refr, c.ior[i]);
            if (all(leave == float3(0.0f))) return float3(0.0f);
        }
        let w_p: float3 = manifoldBSDFWeight(sh, surf_p.material, refr, shading) * (surfaceCoverage(surf_p) * leave);
        if (all(w_p == float3(0.0f))) return float3(0.0f);
        let t1: float3 = scene.manifoldSegment(Ray(p_start, seg1 / max(length(seg1), LEAST_NORMAL)), shadowLength(seg1),
            ext_1, fill_1, hash(shading ^ 0x5bd1e995u), seen_b + i, lobe_p, surface, seg1_len,
            v.context.width, left, noHit());
        if (all(t1 == float3(0.0f))) return float3(0.0f);
        seg1_len = length(seg1);
        if (surf_p.material.transmission > 0.0f && dot(wi_x, sh.n_g) > 0.0f) f *= beerLambert(seg1_len, surf_p.material.absorption);
        let g_gen: float = abs(dot(sh.n_g, wi_x)) / select(1.0f, det_area, i == 0u);
        f *= t1 * w_p * g_gen;
        let faced_n: float3 = select(sh.n_g, -sh.n_g, facingSign(surf_p.material.transmission, sh.n_g, wi_x) < 0.0f);
        var m_p: Medium = Medium(float3(0.0f), ext_1, 0.0f);
        crossMediumFace(scene, surf_p, faced_n, hit_star, wi_x,
            (dot(wo_orig, sh.n_g) > 0.0f) == (dot(sh.n_g, faced_n) > 0.0f), m_p, fill_1);
        ext_1 = m_p.extinction;
        // On the side of the face that wo_p leaves by, also where the shaded normal points through it
        let along: bool = (dot(sh.n_g, wo_orig) > 0.0f) == (dot(sh.n_g, sh.n_s) > 0.0f);
        p_start = p + abs(surf_p.geometry_offset) * select(-sh.n_s, sh.n_s, along);
        left = hit_star; lobe_p = select(LOBE_REFLECT, LOBE_REFRACT, refr); surface = true;
    }
    let seg2_len: float = select(shadowLength(L_vec - p_start),
        select(POW32, shadowLength(last_wo_p * sun_dist), L_hit.instance_index != UINT_MAX), is_distant);
    var disk: float = POW32;
    if (L_soft) disk = rayLight(scene.light(L_hit.instance_index), float4(0.0f, 0.0f, 0.0f, 1.0f), float4(0.0f),
        Ray(p_start, last_wo_p), POW32);
    if (L_soft && !(disk < POW32)) return float3(0.0f);
    // Toward y from its lifted start: along wo_p it would meet the light's own face short of y
    let aim: float3 = select(normalize(L_vec - p_start), last_wo_p, is_distant || L_soft);
    // What a path's ray meets blocks it, an object hidden from shadow rays too
    let t2: float3 = scene.manifoldSegment(Ray(p_start, aim), select(seg2_len, shadowLength(last_wo_p * disk),
        L_soft), ext_1, fill_1, hash(shading ^ 0x27d4eb2fu),
        seen_b + c.k, lobe_p, true, seg1_len, v.context.width, left, L_hit);
    if (all(t2 == float3(0.0f))) return float3(0.0f);
#ifdef FK_BDPT
    let contrib: float3 = pathColor(f * t2 * L_term, c.spectral_weight, select(c.wavelength, 0.0f, v.sharp));
#else
    let contrib: float3 = pathColor(f * t2 * L_term, c.spectral_weight, c.wavelength);
#endif
    let mag: float = resamplingTarget(contrib);
    if (!(mag > 0.0f && mag < 3.0e38f)) return float3(0.0f);
    let sure: uint = select(MANIFOLD_SURE_TRIALS, select(MANIFOLD_TRIALS, 128u, c.bounces != 0u), mapped);
    var counted: uint = 0u;
    for (var t: uint = 1u; unmet || t <= MANIFOLD_TRIALS; t++) {
        if (manifoldFinds(scene, solve, c, star, doubt, star_det, rng)) break;
        if (t > sure) {
            rng = hash(rng);
            while (rng > 0xFFFFFFFFu - (0u - t) % t) rng = hash(rng);
            if (rng % t < 2u) break;
        }
        counted = t;
    }
    // sum_{s=1..n} w_s = min(n, M) + max(n (n^2 - 1) - M (M^2 - 1), 0) / (3 M (M - 1)), as sum_{s=1..n} s (s - 1) =
    // n (n^2 - 1) / 3
    let m: float = float(sure); let n: float = float(counted);
    return contrib * (1.0f + min(n, m) + max(n * (n * n - 1.0f) - m * (m * m - 1.0f), 0.0f) / (3.0f * m * (m - 1.0f)));
}

// Whether SMS finds the light that a path met through casters again within MANIFOLD_TRIALS + 1 trials: P = 1 - (1 - p)^(T + 1),
// the share of it manifoldSolve brings, so that a path not found again brings the rest. Its own points are the solution, of
// the facets m_i = C_i about n_i it met, a smooth face's too, C_i 0 but for the lifts and rounding of its rays
[noinline] public func manifoldAgain<S: IScene>(scene: S, HELD trail: ManifoldTrail, light: float3, lit: Hit, seed: uint) -> bool {
    var rng: uint = seed; var L_vec: float3 = light; var is_distant: bool = lit.instance_index == UINT_MAX;
    let is_surface: bool = (trail.kind & 1u) != 0u;
    var c: ManifoldChain = {}; c.wavelength = trail.wavelength;
    var from: float3 = trail.x;
    c.k = trail.kind >> 2u;
    if (manifoldGrooved(scene)) { c.flags = trail.kind & MANIFOLD_TURNED; c.k &= 7u; }
    for (var i: uint = 0u; i < c.k; i++) {
        c.hits[i] = trail.at[i]; c.dist[i] = 0.0f;
        if (!manifoldCaster(scene, manifoldHit(c, i), i, from, false, c, rng)) return false;
        c.m[i] = float2(0.0f); from = manifoldPoint(scene, c.hits[i]);
    }
    // A huge sun sphere is solved by direction in its cone from x; a soft lamp's disk is met, its sphere sampled
    var held: bool;
    if (scene.lampsUsed() && lit.is_point_light == 1u && !is_distant) {
        let shape: uint = select(0u, lightLeaf(scene, scene.lightSlot(lit), held).w, flatLampsFeature());
        let lamp: Light = scene.light(lit.instance_index);
        if (shape == 0u && lamp.variance >= MANIFOLD_SUN) {
            L_vec = normalize(light - from);
            if (!(raySphere(lamp.position, lamp.variance, Ray(trail.x, L_vec), POW32) < POW32)) return false;
            is_distant = true;
        } else if (shape == 3u) {
            let way: float3 = normalize(light - from);
            let near: float3 = from + dot(lamp.position - from, way) * way - lamp.position; let d2: float = dot(near, near);
            let r2: float = lamp.variance * lamp.variance; let within: bool = dot(from - lamp.position, from - lamp.position) < r2;
            L_vec = lamp.position + select(near * (lamp.variance * rsqrt(max(d2, LEAST_NORMAL))),
                near + select(-1.0f, 1.0f, within) * sqrt(max(r2 - d2, 0.0f)) * way, d2 < r2);
        }
    }
    let solve: ManifoldAim = manifoldAim(trail.x, is_surface, L_vec, is_distant, lit);
    var steps: ManifoldStep[MANIFOLD_CHAIN]; var err2: float; var facing: bool;
    var duv: float2[MANIFOLD_CHAIN]; var doubt: float[MANIFOLD_CHAIN]; var solvable: bool;
    if (!manifoldChainEval(scene, solve.x, L_vec, is_distant, solve.ref, c, steps, err2, facing) || !facing) return false;
    for (var i: uint = 0u; i < c.k; i++) c.m[i] = steps[i].C;
    let star_det: float = manifoldChainStep(c.k, steps, duv, solvable, true);
    if (!(abs(star_det) > MANIFOLD_FOLD)) return false;
    var star: float3[MANIFOLD_CHAIN]; var dist: float = 0.0f;
    for (var i: uint = 0u; i < c.k; i++) {
        star[i] = steps[i].p; dist += steps[i].d1; doubt[i] = manifoldDoubt(c.k, steps[i], dist, steps[i].C.y);
    }
    // MANIFOLD_TRIALS, as no chain is longer, but no constant: by one NVIDIA's compiler writes all nine out, whose
    // frames OptiX keeps each, 40 KB of a thread's stack
    let trials: uint = select(MANIFOLD_TRIALS, 0u, c.k > MANIFOLD_CHAIN);
    for (var t: uint = 0u; t <= trials; t++) {
        if (manifoldFinds(scene, solve, c, star, doubt, star_det, rng)) return true;
    }
    return false;
}

// Sample one light-tree emitter and one HDRI sky direction, connecting each via unbiased SMS
[noinline] public func manifoldSample<S: IScene>(scene: S, HELD v: ManifoldVertex, rng_seed: uint, throughput: float3,
    spectral_weight: float3) -> float3 {
    var rng: uint = rng_seed; var sum: float3 = float3(0.0f);
    // Run with q = clamp(|throughput|, MANIFOLD_SHARE, 1), weight 1 / q
    let q: float = clamp(rgb_to_greyscale(abs(throughput)), MANIFOLD_SHARE, 1.0f);
    if (!(random(rng) < q)) return float3(0.0f);
    for (var pass: uint = 0u; pass < 2u; pass++) {
        var L_vec: float3 = float3(0.0f); var L_rad: float3 = float3(0.0f); var L_n: float3 = float3(0.0f);
        var L_hit: Hit = noHit(); var is_distant: bool = false; var one_sided: bool = false; var ok: bool = false;
        var soft: bool = false; var radius: float = 0.0f;
        var hidden: uint = 0u;  // From the ray of its last caster, by its kind
        if (pass == 0u && scene.lightBounds(0u).phi > 0.0f) {
            var pick: float = random(rng); var prob: float;
            // cos_theta_o = -1: no cone culling, casters bend light from any side
            let leaf: uint4 = descendLightTree<S, true>(scene, v.x, float3(0.0f), pick, prob);
            if (prob > 0.0f) {
                let lamp: bool = scene.lampsUsed() && leaf.x == 2u;
                let shape: uint = select(0u, leaf.w, scene.lampsUsed());
                let tri_idx: uint = leafTriangle(scene, leaf, lamp);
                if (scene.veiledUsed()) hidden = scene.lightHidden(Hit(float2(0.0f), leaf.y, select(tri_idx, 0u, lamp), uint(lamp), 0.0f));
                // Soft lamp (3): y ~ its sphere, kept iff rayLight(p_k, wo_k) meets its disk
                if (lamp && (shape == 0u || shape == 3u)) {
                    let light: Light = scene.light(leaf.y);
                    soft = shape == 3u && light.variance > 0.0f;
                    if (light.variance == 0.0f) {
                        L_vec = light.position;
                        if (fullTarget()) { L_rad = float3(1.0f / prob); L_hit = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f); }
                        else L_rad = light.color * light.intensity / prob;
                        ok = true;
                    } else if (shape == 0u && light.variance >= MANIFOLD_SUN) {
                        let u1: float = random(rng);
                        L_vec = sampleSphere(light.position, light.variance, v.x, u1, random(rng));
                        let pdf: float = prob * sphereDensity(light.position, light.variance, v.x);
                        if (pdf > 0.0f) {
                            is_distant = true; L_rad = float3(1.0f / pdf);
                            L_hit = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f); ok = true;
                        }
                    } else {
                        let u1: float = random(rng); let sn: float3 = uniformSphere(float2(u1, random(rng)));
                        L_vec = light.position + light.variance * sn; L_n = -sn; one_sided = true; ok = true;
                        radius = light.variance; L_rad = float3(4.0f * PI * radius * radius / prob);
                        L_hit = Hit(float2(0.0f), leaf.y, 0u, 1u, 0.0f);
                    }
                } else {
                    let t: float3x3 = lightShape(scene, leaf, tri_idx, shape, v.x);
                    let u1: float = random(rng);
                    var uv: float2;
                    L_vec = shapePoint(t, shape, float2(u1, random(rng)), uv);
                    let nm: float3 = cross(t[1] - t[0], t[2] - t[0]); let nlen: float = length(nm);
                    if (nlen > 0.0f) {
                        L_rad = float3(0.5f * nlen * areaOver(shape) / prob); L_n = nm / nlen;
                        L_hit = Hit(uv, leaf.y, tri_idx, uint(lamp), 0.0f); one_sided = lamp; ok = true;
                    }
                }
            }
        } else if (pass == 1u && environmentMapped(scene) && (v.is_surface || scene.fogSkyUsed())) {
            let u0: float = random(rng); let u1: float = random(rng);
            let dir: float3 = skyDirectionFrom(scene, float2(u0, u1), float2(random(rng), random(rng)));
            let pdf: float = environmentPdf(scene, dir);
            if (pdf > 0.0f) { L_vec = dir; is_distant = true; L_rad = float3(1.0f / pdf); ok = true; }
        }
        if (ok) sum += manifoldSolve(scene, v, L_vec, is_distant, L_rad, L_n, L_hit, one_sided, radius, rng,
            throughput, spectral_weight, soft, hidden);
    }
    return sum / q;
}

// Within a medium of subsurface scattering, whose rays meet its own face whatever kinds of rays its object is hidden from
[ForceInline] func withinSubsurface<S: IScene>(scene: S, g: float) -> bool {
    return scene.subsurfaceUsed() && g == PHASE_SUBSURFACE;
}

// A scattering vertex's rays, a share q of them aimed: light that glass bends reaches a point from within few directions, a
// sun's from a disc of 1e-5 of the sphere, which phase rays meet by chance alone, a rare sample of a great weight
// s = |dir - aim|^2 = 2 (1 - cos), dw = PI ds, s in [0, 4]
// PDF_lobe = 1 / (PI K (a^2 + s)^2), K = integral_0^4 ds / (a^2 + s)^2 = 1 / a^2 - 1 / (a^2 + 4)
// => half within sqrt(s) = a, a tail over the whole sphere
// PDF = (1 - q) p(mu) + q PDF_lobe
[ForceInline] func aimPdf(aim: float4, dir: float3) -> float {
    let off: float3 = dir - aim.xyz; let past: float = aim.w + dot(off, off);
    return INV_PI / ((1.0f / aim.w - 1.0f / (aim.w + 4.0f)) * past * past);
}
// CDF(s) = (1 / a^2 - 1 / (a^2 + s)) / K = u => s = 1 / (1 / a^2 - u K) - a^2
func sampleAim(aim: float4, uv: float2) -> float3 {
    let s: float = clamp(1.0f / (1.0f / aim.w - uv.x * (1.0f / aim.w - 1.0f / (aim.w + 4.0f))) - aim.w, 0.0f, 4.0f);
    let r: float = sqrt(s * (1.0f - 0.25f * s)); let angle: float = 2.0f * PI * uv.y;
    return normalize(tangentToWorld(float3(r * cos(angle), 1.0f - 0.5f * s, r * sin(angle)), aim.xyz));
}
[ForceInline] func aimedPdf<S: IScene>(scene: S, aim: float4, phase: float, dir: float3) -> float {
    var pdf: float = phase;
    if (scene.aimUsed() && aim.w > 0.0f) pdf = phase + scene.aimShare() * (aimPdf(aim, dir) - phase);
    return pdf;
}
[ForceInline] func samplePhaseAimed<S: IScene>(scene: S, g: float, in_dir: float3, aim: float4, address: uint, out pdf: float,
    out aimed: bool) -> float3 {
    aimed = scene.aimUsed() && aim.w > 0.0f && draw(address, NOISE_AIM).value < scene.aimShare();
    var dir: float3;
    if (aimed) { dir = sampleAim(aim, drawPair(address, NOISE_PHASE_1)); pdf = phaseHG(g, dot(in_dir, dir)); }
    else dir = samplePhase(g, in_dir, address, pdf);
    pdf = aimedPdf(scene, aim, pdf, dir);
    return dir;
}
// The slot of BSDF() a lobe is
[ForceInline] func lobeSlot(lobe: uint) -> uint {
    return select(lobe - select(0u, 1u, lobe == LOBE_SHEEN_VELVET) - select(0u, 2u, lobe == LOBE_TOON),
        select(0u, 4u, lobe == LOBE_TOON_GLOSSY),
        lobe == LOBE_DIFFUSE_TRANSMISSION || lobe == LOBE_METAL || lobe == LOBE_TOON_GLOSSY);
}
// An opaque surface's rays aimed alike. Along dir its lobes have f_i = throughput_i PDF_i, an aimed ray is of lobe i by the
// chance S_i = f_i / sum f
// => PDF_i' = (1 - q) PDF_i + q S_i PDF_lobe, throughput_i' PDF_i' = f_i
// A lobe without extent, or whose facets or groove the ray bounced on (alone), no aimed ray takes: S_i = 0, and what stands
// for its last bounce's PDF, below 0, stays
func aimLobe<S: IScene>(scene: S, aim: float4, HELD throughputs: float3[6], HELD pdfs: float[6], alone: bool,
    inout lobe: SampleBSDF) {
    var all: float = 0.0f; var own: float = 0.0f; let slot: uint = lobeSlot(lobe.lobe);
    for (var i: uint = 0u; i < 6u; i++) {
        let f: float = select(0.0f, rgb_to_greyscale(throughputs[i]) * pdfs[i], i != 1u && pdfs[i] > 0.0f);
        all += f;
        if (i == slot) own = f;
    }
    let q: float = scene.aimShare();
    var more: float = 1.0f - q;
    if (lobe.pdf > 0.0f && own > 0.0f && !alone) more += q * own / all * aimPdf(aim, lobe.unit_direction) / lobe.pdf;
    lobe.throughput /= more;
    if (lobe.pdf > 0.0f) lobe.pdf *= more;
}
// An aimed ray of an opaque surface, u uniform in [0, 1) picking its lobe, without throughput where no lobe sends any
func sampleAimLobe(toward: float3, metal: uint, toon: uint, HELD throughputs: float3[6], HELD pdfs: float[6], random_state: uint, u: float)
    -> SampleBSDF {
    var all: float = 0.0f;
    for (var i: uint = 0u; i < 6u; i++) all += select(0.0f, rgb_to_greyscale(throughputs[i]) * pdfs[i], i != 1u && pdfs[i] > 0.0f);
    var past: float = 0.0f; var slot: uint = 6u;
    for (var i: uint = 0u; i < 6u; i++) {
        let f: float = select(0.0f, rgb_to_greyscale(throughputs[i]) * pdfs[i], i != 1u && pdfs[i] > 0.0f);
        if (f > 0.0f && past <= u * all) slot = i;
        past += f;
    }
    if (slot == 6u) return SampleBSDF(toward, float3(0.0f), random_state, false, LOBE_DIFFUSE, 0.0f);
    return SampleBSDF(toward, throughputs[slot], random_state, false,
        select(select(slotLobe(slot), toon, slot == 4u), metal, slot == 0u), pdfs[slot]);
}
[ForceInline] func aimSurfaceLobe<S: IScene>(scene: S, HELD_SURF surface: Surface, HELD material: Material,
    in_dir: float3, eta: float2, HELD facets: Facets, aim: float4, address: uint, relief: bool,
    inout grooved: bool, inout lobe: SampleBSDF, out aimed_here: bool, out unaimed: float) -> bool {
    let u: float = draw(address, NOISE_AIM).value / scene.aimShare();
    var toward: float3 = lobe.unit_direction;
    if (u < 1.0f) toward = sampleAim(aim, drawPair(address, NOISE_PHASE_1));
    var throughputs: float3[6]; var pdfs: float[6];
    BSDF(in_dir, toward, surface.smooth_n, material, eta.x, eta.y, false, facets, surface.random_state,
        throughputs, pdfs);
    aimed_here = false;
    if (u < 1.0f) {
        lobe = sampleAimLobe(toward, diffuseLobe(material), toonLobe(material), throughputs, pdfs, surface.random_state, u);
        if (relief && reliefStops(surface, toward)) lobe.throughput = float3(0.0f);
        aimed_here = any(lobe.throughput > float3(0.0f)); grooved = false;
    }
    unaimed = lobe.pdf;
    aimLobe(scene, aim, throughputs, pdfs, grooved, lobe);
    return u < 1.0f;
}

// Subsurface scattering's flights are drawn by each channel in proportion to what it carries, P(c) = T_c / sum T
// => sum T stays constant over a step where white, which grew by up to 3 with equal shares
// => shares = 3 * P(c) = 3 * T_c / sum T
[ForceInline] func flightShares(subsurface: bool, throughput: float3) -> float3 {
    let carried: float3 = abs(throughput);
    let sum: float = carried.x + carried.y + carried.z;
    return select(float3(1.0f), carried * (3.0f / sum), subsurface && sum > 0.0f);
}

[ForceInline] func offerManifold<S: IScene, let RESAMPLE: bool>(scene: S, inout sel: Selection, chain_found: bool,
    HELD chain: Reservoir, footprint: bool, b: uint, counts: uint, chain_throughput: float3, HELD mv: ManifoldVertex,
    seed: uint, throughput: float3, scale: float, density: float, spectral_weight: float3) {
    let mf: float3 = scene.manifoldCallable(mv, seed, throughput, spectral_weight);
    if (any(mf != float3(0.0f))) {
        if (RESAMPLE && !sel.sums) sel.glow += finite(mf / density);
        else offerLit<S, RESAMPLE>(scene, sel, chain_found, chain, chain, footprint, b, counts, chain_throughput,
            float3(0.0f), float3(0.0f), mf, END_NEE, scale, density, float3(1.0f), 0.0f);
    }
}

[noinline] func manifoldOfferMedium<S: IScene, let RESAMPLE: bool>(scene: S, inout sel: Selection, chain_found: bool,
    HELD chain: Reservoir, b: uint, counts: uint, last_b: uint, limits: uint, chain_throughput: float3,
    x: float3, in_dir: float3, g_in: float, wavelength: float, HELD ctx: ShadowContext, seed: uint,
    throughput: float3, scale: float, density: float, spectral_weight: float3) {
    var mv: ManifoldVertex = {};
    mv.x = x; mv.in_dir = in_dir; mv.g_in = g_in; mv.wavelength = wavelength;
    mv.b = b; mv.last_b = last_b; mv.counts = counts; mv.limits = limits; mv.context = ctx;
    offerManifold<S, RESAMPLE>(scene, sel, chain_found, chain, false, b, counts, chain_throughput, mv,
        seed, throughput, scale, density, spectral_weight);
}

[noinline] func manifoldOfferSurface<S: IScene, let RESAMPLE: bool>(scene: S, inout sel: Selection, chain_found: bool,
    HELD chain: Reservoir, footprint: bool, b: uint, counts: uint, last_b: uint, limits: uint,
    chain_throughput: float3, x: float3, in_dir: float3, is_inside: bool, mixed: bool, wavelength: float,
    HELD_SURF surface: Surface, HELD material: Material, eta: float2, HELD facets: Facets, HELD ctx: ShadowContext,
    seed: uint, throughput: float3, scale: float, density: float, spectral_weight: float3) {
    var mv: ManifoldVertex = {};
    mv.x = x; mv.in_dir = in_dir; mv.is_surface = true; mv.is_inside = is_inside;
    mv.mixed = mixed; mv.wavelength = wavelength; mv.surface = surface; mv.material = material;
    mv.eta = eta; mv.facets = facets; mv.context = ctx; mv.b = b; mv.last_b = last_b;
    mv.counts = counts; mv.limits = limits;
    offerManifold<S, RESAMPLE>(scene, sel, chain_found, chain, footprint, b, counts, chain_throughput, mv,
        seed, throughput, scale, density, spectral_weight);
}

[ForceInline] func reconnectPath(path: uint, b: uint, prev: Vertex, spectral: uint) -> uint {
    return insertBits(insertBits(insertBits(insertBits(insertBits(path, b, PATH_K, 5u), RC_SURFACE, PATH_RC, 2u),
        prev.lobe, PATH_LOBE_PREV, 3u), select(0u, 1u, prev.inside), PATH_INSIDE, 1u), spectral, PATH_SPECTRAL, 2u);
}

[ForceInline] func spectralMismatch<S: IScene>(scene: S, r: Reservoir, wavelength: float) -> bool {
    return scene.dispersionUsed() && (extractBits(r.path, PATH_SPECTRAL, 1u) == 1u) != (wavelength > 0.0f);
}
[ForceInline] func crossMedium<S: IScene, let RESAMPLE: bool>(scene: S, HELD r: Reservoir, replay: bool, stop: uint, rc: uint, scale: float,
    HELD chain: Reservoir, chain_throughput: float3, is_inside: bool, inout filling: uint2, inout b: uint, inout ray: Ray,
    inout hit: Hit, inout throughput: float3, inout density: float, inout weight: float3, inout glowed: float3,
    inout scatter_in: float3, inout extinction_in: float3, inout g_in: float, inout width: float, inout spread: float,
    inout prev: Vertex, inout nee_vertex: NEEVertex, inout sel: Selection, wavelength: float,
    spectral_weight: float3, inout last_b: uint, limits: uint, inout counts: uint, inout manifold_state: uint,
    inout trail: ManifoldTrail, inout spared: uint, out ended: Shift) -> bool {
    ended = Shift(float3(0.0f), 0.0f);
    let x_varying: bool = scene.varyingUsed() && fillVarying(filling.x);
    let y_varying: bool = scene.varyingUsed() && fillVarying(filling.y);
    let varying: bool = x_varying || y_varying;
    let subsurface: bool = withinSubsurface(scene, g_in);
    // What subsurface scattering sends out is diffuse light by its kind, as the diffuse surface it stands for
    let kind: uint = select(BOUNCE_VOLUME, BOUNCE_DIFFUSE, subsurface);
    var collides: bool = any(scatter_in > 0.0f) && !x_varying;
    if (x_varying) collides = abs(scene.majorant(filling.x)) > 0.0f;
    if (y_varying) collides = collides || abs(scene.majorant(filling.y)) > 0.0f;
    if (replay && b == stop && (rc == RC_SURFACE || rc == RC_ENV) && collides) return true;
    if (collides) prev.pdf = 0.0f;
    // Tracking weight and emission up to the next collision
    weight = float3(1.0f);
    glowed = float3(0.0f);
    if (!(hit.distance > 0.0f)) return false;
    let g_around: float = g_in;  // A volume alone scattering by its own g leaves the medium's around it as it is
    while (hit.instance_index != UINT_MAX) {
        let shares: float3 = flightShares(subsurface, throughput);
        var u: float = 0.0f;
        if (!varying && collides) {
            // c = floor(3 u), PDF_c(t) = scatter_c * exp(-scatter_c * t)
            // CDF_c(t) = 1 - exp(-scatter_c * t) = 3 u - c
            // => t = -ln(1 - (3 u - c)) / scatter_c
            u = 3.0f * draw(noiseAddress(r.seed, b), NOISE_FLIGHT).value;
            if (subsurface) {
                // c = 0 in [0, shares.x), 1 in the next shares.y, 2 in the last shares.z, u - c uniform in each
                let past: float = u - shares.x;
                u = select(select(2.0f + (past - shares.y) / shares.z, 1.0f + past / shares.y, past < shares.y),
                    u / shares.x, past < 0.0f);
            }
        }
        var medium: Medium = Medium(scatter_in, extinction_in, g_around);
        var scatter_g: float;
        let along: float = freeFlight<S, false>(scene, ray, hit, medium, filling, u,
            stream(r.seed, select(b + STREAM_MEDIUM, STREAM_CAMERA, b == UINT_MAX)),
            MediumRay(prev.lobe == LOBE_NONE, lobeRead(prev.lobe),
            select(select(b, 0u, b == UINT_MAX), seenDepth(scene, b + 1u, spared, counts), scene.passesSeen()),
            select(hit.distance, hit.distance + distance(nee_vertex.origin, ray.origin), scene.passesSeen()),
            0.0f), weight, glowed, scatter_g);
        if (varying) { scatter_in = medium.scatter; extinction_in = medium.extinction; g_in = scatter_g; }
        if (!(along < hit.distance)) break;
        scene.scattered(scatter_in, extinction_in);
        if (varying && !replay && b + 1u <= last_b)
            sel.glow += finite(pathColor(throughput * glowed, spectral_weight, wavelength) / density);
        glowed = float3(0.0f);
        b++;
        if (subsurface) {
            last_b++; spared++;
            if (spared > SUBSURFACE_MOST) return true;
        }
        if (b > last_b || !withinLimits(counts, limits)) return true;
#ifndef FK_WAVE
        if (replay && scale > 0.0f && rc == RC_SURFACE && b > extractBits(r.path, PATH_END, 5u)) return true;
#endif
        ray.origin += along * ray.unit_direction;
        let seen_length: float = select(along, distance(nee_vertex.origin, ray.origin), scene.passesSeen());
        throughput *= select(flightWeight(scatter_in, extinction_in, along, true, shares), weight, varying);
        weight = float3(1.0f);
        if (fullTarget()) { width += spread * along; spread += PI; }
        var aim: float4 = float4(0.0f);
        if (scene.aimUsed() && !subsurface) aim = scene.aim(ray.origin);
        // Light sampled at a scattering vertex generating, or replaying at the stop or suffix end a path its light sample ends
#ifdef FK_WAVE
        let suffix_end: bool = false;
#else
        let end_type: uint = extractBits(r.path, PATH_TYPE, 3u);
        let suffix_end: bool = replay && scale > 0.0f && rc == RC_SURFACE && b > extractBits(r.path, PATH_K, 5u)
            && b == extractBits(r.path, PATH_END, 5u) && (end_type == END_NEE || end_type == END_SKY);
#endif
        let sampled: bool = !replay || ((b == stop || suffix_end) && extractBits(r.path, PATH_TYPE, 3u) == END_NEE);
        var light: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f);
        var f: float3 = float3(0.0f);
        let ctx: ShadowContext = ShadowContext(extinction_in, extinction_in, uint4(filling, filling), ray.unit_direction,
            seenDepth(scene, b, spared, counts), arrivalLobe(b, prev.lobe), false, seen_length, width, noHit(), false);
        if (sampled) {
            light = sampleLightTree(scene, ray.origin, float3(0.0f), float3(0.0f), 0.0f, true, noiseAddress(r.seed, b), ctx);
            var hidden: uint = 0u;
            if (scene.veiledUsed()) hidden = lightVeils(scene, light);
            if (((hidden >> (kind / 6u)) & 1u) != 0u) light.radiance = float3(0.0f);
            if (!metAlso(hidden >> 4u, kind)) light.density = 0.0f;
            // radiance = L * T / PDF_light
            // f = throughput * p(mu) * radiance * w_light, w_light = powerHeuristic(PDF_light, p(mu))
            // Delta lights and the last bounce: no competing phase sample, w_light = 1
            let phase: float = phaseHG(g_in, dot(ray.unit_direction, light.dir));
            let competing: float = select(0.0f, aimedPdf(scene, aim, phase, light.dir), b < last_b && light.density > 0.0f);
            f = throughput * light.radiance * (phase * powerHeuristic(light.density, competing));
        }
        // The sky sampled too, or replaying a path that sample ends, by its CDF as at a surface, through what is clear
        // to shadow rays: sky_f = throughput * T * L * p(mu) / (PDF_env + p(mu)), what escapeWeight leaves it
        var sky_f: float3 = float3(0.0f);
        if (scene.fogSkyUsed() && environmentMapped(scene)
            && (!replay || ((b == stop || suffix_end) && extractBits(r.path, PATH_TYPE, 3u) == END_SKY))) {
            let address: uint = noiseAddress(r.seed, b);
            let dir: float3 = skyDirection(scene, address);
            let transmitted: float3 = scene.shadowTransmittanceIn(Ray(ray.origin, dir), POW32, extinction_in, filling, address,
                seenDepth(scene, b, spared, counts), arrivalLobe(b, prev.lobe), false,
                seen_length, width, noHit(), noHit());
            if (any(transmitted != float3(0.0f))) {
                let scattered: float = skyPhase(scene, g_in, ray.unit_direction, dir, b < last_b && !(scene.shadowlessUsed()
                    && !metAlso(metBy(scene, Ray(ray.origin, dir), POW32, false, noHit(), noHit()), kind)), aim);
                if (scattered > 0.0f) sky_f = throughput * (scattered * transmitted
                    * scene.env_map_sample(dir, seenDepth(scene, b, spared, counts), LOBE_DIFFUSE));
            }
            if (replay) f = sky_f;
        }
        if (replay && (b == stop || suffix_end)) {
            if (suffix_end) {
                if (spectralMismatch(scene, r, wavelength)) return true;
                sel.r.radiance = safeDivide(f, chain_throughput);
            }
            f = pathColor(f, spectral_weight, wavelength);
            if (suffix_end && resamplingTarget(f) > 0.0f) ended = Shift(f / r.jac, density / r.jac);
            else if (b == stop && rc == RC_LIGHT && resamplingTarget(f) > 0.0f) ended = Shift(f, 1.0f);
            return true;
        }
        let manifolds: bool = !subsurface && b < last_b && withinLimits(taken(counts, BOUNCE_VOLUME), limits);
        if (scene.manifoldUsed()) {
            manifold_state = select(0u, select(17u, 1u, scene.fogSkyUsed()), manifolds);
            if (!replay) { trail = {}; trail.x = ray.origin; trail.kind = 0u; }
        }
        if (!replay) {
            let has_rc: bool = extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE;
            offerLit<S, RESAMPLE>(scene, sel, has_rc, chain, chain, false, b, counts,
                chain_throughput, float3(0.0f), float3(0.0f), f, END_NEE, scale, density, spectral_weight, wavelength);
            if (scene.fogSkyUsed() && any(sky_f != float3(0.0f)))
                offerLit<S, RESAMPLE>(scene, sel, has_rc, chain, chain, false, b, counts, chain_throughput,
                    float3(0.0f), float3(0.0f), sky_f, END_SKY, scale, density, spectral_weight, wavelength);
            if (scene.manifoldUsed() && manifolds) {
                manifoldOfferMedium<S, RESAMPLE>(scene, sel, has_rc, chain, b, counts, last_b, limits,
                    chain_throughput, ray.origin, ray.unit_direction, g_in, wavelength, ctx,
                    stream(r.seed, b + STREAM_MANIFOLD), throughput, scale, density, spectral_weight);
            }
            let survival_probability: float = survivalProbability(abs(throughput), density);
            if (survival_probability < 1.0f && survival_probability <= draw(noiseAddress(r.seed, b), NOISE_RR).value) return true;
            density *= survival_probability;
        }
        // The last vertex's light samples take all light but a sky they don't sample, which its phase ray brings where it is lit
        var phase_pdf: float = 0.0f;
        var aimed: bool = false;
        let arriving: float3 = ray.unit_direction;
        ray.unit_direction = samplePhaseAimed(scene, g_in, arriving, aim, noiseAddress(r.seed, b), phase_pdf, aimed);
        if (scene.aimUsed()) {
            if (aim.w > 0.0f) throughput *= phaseHG(g_in, dot(arriving, ray.unit_direction)) / phase_pdf;
            manifold_state = (manifold_state & ~AIMED) | select(0u, AIMED, aimed);
        }
        if (!subsurface) counts = taken(counts, BOUNCE_VOLUME);
        if (subsurface && b % SUBSURFACE_DOUBLING == SUBSURFACE_DOUBLING - 1u) {
            let albedo: float3 = safeDivide(scatter_in, extinction_in);
            scatter_in *= 0.5f * albedo * albedo * albedo;
            extinction_in *= 0.5f;
        }
        nee_vertex = NEEVertex(VERTEX_LIT | VERTEX_AROUND | select(0u, VERTEX_SKY, scene.fogSkyUsed())
            | select(0u, VERTEX_LAST, b >= last_b), phase_pdf, ray.origin, float3(0.0f), 0.0f);
        if (scene.veiledUsed()) {
            nee_vertex.flags |= vertexTold(kind, arrivalLobe(b, prev.lobe), seenDepth(scene, b, spared, counts));
            if (!subsurface && scene.insideVeiled(ray, BOUNCE_VOLUME)) {
                scatter_in = float3(0.0f); extinction_in = float3(0.0f); filling = uint2(UINT_MAX);
            }
        }
        // Scattering vertex: never reconnected, its sky weighed by nee_vertex alone
        prev = Vertex(LOBE_DIFFUSE, 0.0f, 1.0f, is_inside);
        if (b >= last_b && ((scene.fogSkyUsed() && environmentMapped(scene))
            || !skyLit(scene, ray.unit_direction, seenDepth(scene, b, spared, counts), prev.lobe))) return true;
        hit = scene.traverseInstanceBVH(ray, true, POW32, false, noHit(), false,
            select(BOUNCE_VOLUME, KIND_CAMERA, subsurface), 0.0f);
    }
    g_in = g_around;
    return false;
}

// A candidate ending at b offered, or without resampling its weight summed alone, rejected as offer rejects it
// Ends past the vertices a reservoir holds, which subsurface scattering alone reaches, are added unresampled
[ForceInline] func offerEnd<S: IScene, let RESAMPLE: bool>(scene: S, inout sel: Selection, candidate: Reservoir,
    end_type: uint, b: uint, f: float3, scale: float, density: float) {
    let weight: float3 = f * scale / density;
    if (RESAMPLE && scene.subsurfaceUsed() && !sel.sums
        && b > LAST_VERTEX + select(0u, 1u, end_type == END_EMIT || end_type == END_POINT)) {
        let w: float = resamplingTarget(weight);
        if (w > 0.0f && w < 3.0e38f) sel.glow += f / density;
    } else if (RESAMPLE) {
        offer(sel, withEnd(candidate, end_type, b, f), weight);
    } else {
        let w: float = resamplingTarget(weight);
        if (w > 0.0f && w < 3.0e38f) sel.color += weight;
    }
}
// f of the scene's three colours, which a reservoir's radiance past x_k holds: another T_k' turns it into w up(T_k' S L, λ)
[ForceInline] func offerLit<S: IScene, let RESAMPLE: bool>(scene: S, inout sel: Selection, chain_found: bool, chain: Reservoir,
    here: Reservoir, footprint: bool, b: uint, counts: uint, chain_throughput: float3, dir: float3,
    radiance: float3, f: float3, end_type: uint, scale: float, density: float, spectral_weight: float3,
    wavelength: float) {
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
    offerEnd<S, RESAMPLE>(scene, sel, candidate, end_type, b, pathColor(f, spectral_weight, wavelength), scale, density);
}

[ForceInline] func hasPreviousScenes<S: IScene>(scene: S) -> bool {
#ifdef FK_RESTIR_PASSES
    return scene.previousScenes();
#else
    return false;
#endif
}

// Twice a triangle's world-space area for cross-frame reconnection Jacobians (dA = 2 A du dv)
[ForceInline] func triangleScale<S: IScene>(scene: S, hit: Hit, hair: bool) -> float {
    if (!hasPreviousScenes(scene) || hair) return 1.0f;
    let tri: float3x3 = scene.worldTriangle(hit.instance_index, hit.triangle_index);
    return length(cross(tri[1] - tri[0], tri[2] - tri[0]));
}

[ForceInline] func toHit<S: IScene>(scene: S, hit: Hit, replay: bool, filling: uint2, scatter_in: float3,
    extinction_in: float3, g_in: float, weight: float3, glowed: float3, spread: float, density: float, spectral_weight: float3,
    wavelength: float, inout ray: Ray, inout throughput: float3, inout width: float, inout sel: Selection) {
    // Project ray origin to hit point
    ray.origin += hit.distance * ray.unit_direction;
    if (scene.mediaUsed()) {
        // Medium transmittance to the hit, and a varying medium's emission
        if (scene.varyingUsed() && anyFillVarying(filling)) {
            if (!replay) {
                sel.glow += finite(pathColor(throughput * glowed, spectral_weight, wavelength) / density);
            }
            throughput *= weight;
        } else if (any(extinction_in > float3(0.0f))) {
            throughput *= flightWeight(scatter_in, extinction_in, max(hit.distance, 0.0f), false,
                flightShares(withinSubsurface(scene, g_in), throughput));
        }
    } else if (absorptiveUsed()) {
        throughput *= exp(- extinction_in * hit.distance);
    }
    if (fullTarget()) {
        if (scene.mediaUsed()) width += spread * max(hit.distance, 0.0f);
        else width += spread * hit.distance;
    }
}

// Hands a renderer's pass the emission met by a ray still the camera's: once a sample, by its first part alone, as past
// dispersive glass, where its next parts differ, no ray is (nextPart). Called where passUsed says so, its light made
// there alone, so that programs without a pass are what they were
[ForceInline] func view<S: IScene, let REGEN: bool>(scene: S, r: Reservoir, nee_vertex: NEEVertex, sel: Selection,
    light: float3) {
    let w: float = rgb_to_greyscale(light);
    if (nee_vertex.has(VERTEX_VIEWED) && w > 0.0f && w < 3.0e38f
        && !(scene.dispersionUsed() && extractBits(r.path, PATH_STRATIFIED, 1u) == 1u)) {
        scene.viewedLight(select(UINT_MAX, sel.random_state, REGEN), light);
    }
}

// What a clear path lets through, the mean of its colors, as Cycles' film
[ForceInline] public func clearShare(through: float3) -> float { return (through.x + through.y + through.z) / 3.0f; }

// The sky an escape along ray after vertex b brings, not yet weighed against its light sampling
[ForceInline] func skyMet<S: IScene>(scene: S, r: Reservoir, b: uint, ray: Ray, throughput: float3, prev: Vertex, nee_vertex: NEEVertex,
    counts: uint, spared: uint) -> float3 {
    var met: float3 = throughput * environment(scene, ray.unit_direction
        , seenDepth(scene, b, spared, counts), lobeRead(prev.lobe) | select(0u, LOBE_ESCAPE, scene.flagsEscapes())
        );
    if (scene.veiledUsed() && any(met != float3(0.0f)))
        met *= veiled(scene, nee_vertex, ray.unit_direction, POW32, noHit(), true, noiseAddress(r.seed, b));
    return met;
}

// An escape along ray, which ends the walk: its environment weighed against the sky's light sampling, returned
// replaying, else offered into sel
func escape<S: IScene, let RESAMPLE: bool>(scene: S, HELD r: Reservoir, replay: bool, stop: uint, rc: uint, end: uint, end_type: uint,
    scale: float, HELD chain: Reservoir, chain_throughput: float3, b: uint, HELD ray: Ray, throughput: float3,
    density: float, HELD prev: Vertex, HELD nee_vertex: NEEVertex, spectral_weight: float3, wavelength: float,
    counts: uint, spared: uint, inout sel: Selection) -> Shift {
    let fail: Shift = Shift(float3(0.0f), 0.0f);
    // Told once a sample, by its first part, as in view(): past a mix's clear closure the part of one wavelength is still the
    // camera's too
    if ((prev.lobe == LOBE_NONE || (scene.clearRoughness() >= 0.0f && nee_vertex.has(VERTEX_CLEAR)))
        && scene.clears(select(clearShare(pathColor(throughput, spectral_weight, wavelength)) * scale / density, 0.0f,
        replay || (scene.dispersionUsed() && extractBits(r.path, PATH_STRATIFIED, 1u) == 1u
        && extractBits(r.path, PATH_PARTED, 1u) == 0u)))) {
        return fail;
    }
    // BSDF sampled escapes share the environment with its next event estimation
    var weight: float = escapeWeight(scene, select(0.0f, nee_vertex.pdf, nee_vertex.has(VERTEX_SKY)), ray.unit_direction);
    // Past what shadow rays pass by, the sky is its light sample's alone
    if (scene.shadowlessUsed() && nee_vertex.has(VERTEX_PASSED) && weight < 1.0f && !metAlso(metBy(scene, Ray(nee_vertex.origin
        + nee_vertex.offset * nee_vertex.smooth_n, ray.unit_direction), POW32, any(nee_vertex.smooth_n != float3(0.0f)), noHit(),
        noHit()), nee_vertex.kind())) weight = 0.0f;
    let met: float3 = skyMet(scene, r, b, ray, throughput, prev, nee_vertex, counts, spared);
    let f: float3 = pathColor(met, spectral_weight, wavelength);
    if (replay) {
        if (b == stop && rc == RC_ENV) {
            return Shift(f * weight / r.jac, density / r.jac);
        }
#ifndef FK_WAVE
        if (scale > 0.0f && rc == RC_SURFACE && end_type == END_ENV && b == end) {
            if (spectralMismatch(scene, r, wavelength)) return fail;
            sel.r.radiance = safeDivide(met * select(weight, 1.0f, extractBits(r.path, PATH_K, 5u) == b),
                chain_throughput);
            return Shift(f * weight / r.jac, density / r.jac);
        }
#endif
        if (rc == RC_NONE && end_type == END_ENV && b <= LAST_VERTEX && !(prev.pdf > 0.0f)) {
            return Shift(f * weight, 1.0f);
        }
        return fail;
    }
    var candidate: Reservoir = chain;
    if (RESAMPLE && extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE) {
        // Escaping right after x_k, the shift evaluates the weight with the new incoming direction
        candidate.radiance = safeDivide(met * select(weight, 1.0f, extractBits(chain.path, PATH_K, 5u) == b), chain_throughput);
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

#define PATH_LOCALS(X) X(Ray, ray) X(Hit, hit) X(float, spread) X(float, width) \
    X(float3, scatter_in) X(float3, extinction_in) X(float, g_in) X(uint2, filling) X(float3, throughput) \
    X(float, density) X(float, wavelength) X(float3, spectral_weight) X(NEEVertex, nee_vertex) X(Vertex, prev) \
    X(bool, is_inside)
#ifdef FK_WAVE
#define WAVE_FIELD(T, n) T n;
public struct WaveState {
    float2 raster;  // First, its 8-byte alignment leaving no tail padding: room for a second media slot in 256 bytes
    PATH_LOCALS(WAVE_FIELD)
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
public struct WaveWalk { WaveState s; WaveRestir x; uint stop; bool resume; bool suspended; };
#endif
[ForceInline] func pathStart<S: IScene>(scene: S, dom: Domain, r: Reservoir, replay: bool, out ray: Ray, out hit: Hit,
    out spread: float, out width: float, out scatter_in: float3, out extinction_in: float3,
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
    // A sample's part of one wavelength takes it from the camera on
    if (scene.dispersionUsed() && !replay && extractBits(r.path, PATH_STRATIFIED, 1u) == 1u)
        takeWavelength(r, wavelength, spectral_weight);
    // Light sampling at the vertex the ray left, none at the camera
    nee_vertex = NEEVertex(VERTEX_VIEWED | select(0u, VERTEX_CLEAR, scene.clearRoughness() >= 0.0f),
        0.0f, dom.x0, float3(0.0f), 0.0f);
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
func partingPast(parting: float3, d: float3, dir: float3, refracted: bool, eta: float2, HELD material: Material) -> float3 {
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
[ForceInline] func stepParting(inout parting: float3, wide: bool, in_dir: float3, out_dir: float3, refracted: bool,
    is_inside: bool, eta: float2, HELD material: Material) -> bool {
    if (wide) parting = float3(LEAST_NORMAL);
    else parting = partingPast(parting, in_dir, out_dir, refracted, eta, material);
    // Along a facet's normal, or mirrored by it, exactly 0, which stands for no glass met
    if (!any(parting != float3(0.0f))) parting = float3(LEAST_NORMAL);
    return refracted && is_inside && dot(parting, parting) > DISPERSION_APART * DISPERSION_APART;
}

// The λ a path takes past dispersive glass, from its seed and its sample's stratum, which every replay draws again:
// f_c = integral w_c(λ) f(λ) dλ ≈ w_c(λ) / p(λ) * f(λ), u = (stratum + jitter) / 128, jitter uniform: u is uniform, its
// strata spread over the pixel's samples => (λ, p(λ))
func pathWavelength(r: Reservoir) -> float2 {
    return sampleWavelength((float(extractBits(r.path, PATH_STRATUM, 7u))
        + pcg(stream(r.seed, STREAM_WAVELENGTH)).value) / 128.0f);
}
[ForceInline] func takeWavelength(r: Reservoir, out wavelength: float, out spectral_weight: float3) {
    let drawn: float2 = pathWavelength(r);
    wavelength = drawn.x;
    spectral_weight = wavelengthWeights(drawn.x) / drawn.y;
}

// Walk a path from dom. Generating, every path is resampled into sel with its reconnection vertex (Sec. 6.1).
// Replaying, the hybrid shift maps r into dom (Sec. 2.3) and returns f * |J| (Eq. 2), 0 outside its image.
[ForceInline] public func walk<S: IScene, let RESAMPLE: bool = true, let REGEN: bool = false>(scene: S, dom: Domain,
    r: Reservoir, replay: bool, scale: float, inout sel: Selection) -> Shift {
#ifdef FK_WAVE
    var wave: WaveWalk; wave.stop = UINT_MAX; wave.resume = false; wave.suspended = false;
    return walkPaths<S, REGEN, RESAMPLE>(scene, dom, r, replay, scale, sel, wave, 0u);
#else
    return walkPaths<S, REGEN, RESAMPLE>(scene, dom, r, replay, scale, sel);
#endif
}

// Crosses a segment's medium (if any), handles sky escape, or advances to the next hit.
// Shared between camera and bounce segments when camera media are used so crossMedium inlines once.
[ForceInline] func finishSegmentStep<S: IScene, let RESAMPLE: bool>(scene: S, HELD r: Reservoir, replay: bool,
    stop: uint, rc: uint, end: uint, end_type: uint, scale: float, HELD chain: Reservoir,
    chain_throughput: float3, is_inside: bool, from_camera: bool, straight: bool, reservoirs: bool,
    inout filling: uint2, inout b: uint, inout ray: Ray, inout hit: Hit, inout throughput: float3,
    inout density: float, inout weight: float3, inout glowed: float3, inout scatter_in: float3,
    inout extinction_in: float3, inout g_in: float, inout width: float, inout spread: float,
    inout prev: Vertex, inout nee_vertex: NEEVertex, inout sel: Selection, wavelength: float,
    spectral_weight: float3, limits: uint, inout counts: uint, inout manifold_state: uint,
    inout trail: ManifoldTrail, inout spared: uint, inout crossed_n: float3, out ended: Shift) -> bool {
    ended = Shift(float3(0.0f), 0.0f);
    var seg_last: uint = lastVertex(scene, counts, reservoirs) + spared;
    if (!from_camera && scene.mediaUsed() && (hit.instance_index == UINT_MAX || hit.distance > COPLANAR_EPS)) {
        crossed_n = float3(0.0f);
    }
    let varying_fill: bool = scene.varyingUsed() && anyFillVarying(filling);
    let in_medium: bool = select(
        scene.mediaUsed() && (any(scatter_in > float3(0.0f)) || varying_fill),
        scene.cameraMediaUsed() && (any(extinction_in != float3(0.0f)) || varying_fill),
        from_camera);
    if (in_medium) {
        let b_before: uint = b;
        if (crossMedium<S, RESAMPLE>(scene, r, replay, stop, rc, scale, chain, chain_throughput, is_inside,
            filling, b, ray, hit, throughput, density, weight, glowed, scatter_in, extinction_in, g_in,
            width, spread, prev, nee_vertex, sel, wavelength, spectral_weight, seg_last, limits, counts,
            manifold_state, trail, spared, ended)) {
            return true;
        }
        if (!from_camera && b != b_before) crossed_n = float3(0.0f);
    }
    if (hit.instance_index == UINT_MAX && (!from_camera || scene.cameraMediaUsed())) {
        var dark: bool = false;
        let m_esc: uint = manifold_state & 15u;
        if (!from_camera && scene.manifoldUsed() && environmentMapped(scene) && m_esc >= 2u
            && (manifold_state & 16u) == 0u) {
            // Past one caster SMS's where a trial finds it again, else this path's at full weight, unresampled;
            // past more a last vertex's light sample took it
            dark = select(!replay && nee_vertex.has(VERTEX_LAST), replay, m_esc == 2u);
            if (m_esc == 2u && !replay) {
                let sky: float3 = skyMet(scene, r, b, ray, throughput, prev, nee_vertex, counts, spared);
                trail.kind = (trail.kind & select(3u, MANIFOLD_TURNED | 3u, manifoldGrooved(scene))) | 4u; trail.wavelength = wavelength;
                // A direction the sky's distribution holds no density of SMS never draws: a world by kinds of
                // rays may light one for these alone
                dark = all(sky == float3(0.0f)) || (environmentPdf(scene, ray.unit_direction) > 0.0f
                    && scene.manifoldRefound(trail, ray.unit_direction, noHit(),
                        hash(stream(r.seed, b + STREAM_MANIFOLD))));
                nee_vertex.flags &= ~VERTEX_SKY;
                if (RESAMPLE && !sel.sums && !dark) {
                    sel.glow += finite(pathColor(sky, spectral_weight, wavelength) / density);
                    dark = true;
                }
            }
        }
        if ((from_camera || b <= seg_last || straight) && !dark) {
            ended = escape<S, RESAMPLE>(scene, r, replay, stop, rc, end, end_type, scale, chain,
                chain_throughput, b, ray, throughput, density, prev, nee_vertex, spectral_weight,
                wavelength, counts, spared, sel);
        }
        return true;
    }
    toHit(scene, hit, replay, filling, scatter_in, extinction_in, g_in, weight,
        select(glowed, float3(0.0f), !from_camera && b >= seg_last), spread, density, spectral_weight,
        wavelength, ray, throughput, width, sel);
    return false;
}
[ForceInline] func finishSegment<S: IScene, let RESAMPLE: bool>(scene: S, HELD r: Reservoir, replay: bool,
    stop: uint, rc: uint, end: uint, end_type: uint, scale: float, HELD chain: Reservoir,
    chain_throughput: float3, inout is_inside: bool, from_camera: bool, straight: bool, reservoirs: bool,
    inout filling: uint2, inout b: uint, inout ray: Ray, inout hit: Hit, inout throughput: float3,
    inout density: float, inout weight: float3, inout glowed: float3, inout scatter_in: float3,
    inout extinction_in: float3, inout g_in: float, inout width: float, inout spread: float,
    inout prev: Vertex, inout nee_vertex: NEEVertex, inout sel: Selection, wavelength: float,
    spectral_weight: float3, limits: uint, inout counts: uint, inout manifold_state: uint,
    inout trail: ManifoldTrail, inout spared: uint, inout cop: CoplanarMedium, out ended: Shift) -> bool {
    var seg_from_camera: bool = from_camera;
    var seg_straight: bool = straight;
    for (;;) {
        if (finishSegmentStep<S, RESAMPLE>(scene, r, replay, stop, rc, end, end_type, scale, chain,
            chain_throughput, is_inside, seg_from_camera, seg_straight, reservoirs, filling, b, ray, hit,
            throughput, density, weight, glowed, scatter_in, extinction_in, g_in, width, spread, prev,
            nee_vertex, sel, wavelength, spectral_weight, limits, counts, manifold_state, trail, spared,
            cop.n, ended)) return true;
        if ((!RESAMPLE || sel.sums) && !replay && !scene.veiledUsed() && scene.mediaUsed() && scene.varyingUsed()
            && !withinSubsurface(scene, g_in) && hit.instance_index != UINT_MAX
            && !(scene.lampsUsed() && hit.is_point_light == 1u)) {
            var face_n: float3;
            var face_fills: uint;
            var face_alone: bool;
            if (scene.volumePass(hit, face_n, face_fills, face_alone)) {
                b++;
                let last_b: uint = lastVertex(scene, counts, reservoirs) + spared;
                let live: bool = b <= last_b && withinLimits(counts, limits);
                let passing: bool = !live && b < LAST_VERTEX + spared
                    && extractBits(counts, BOUNCE_TRANSPARENT, 5u) <= extractBits(limits, BOUNCE_TRANSPARENT, 5u);
                if (!(live || passing)) return true;
                let leaving: bool = dot(ray.unit_direction, face_n) > 0.0f;
                prev = Vertex(prev.lobe, 0.0f, abs(dot(face_n, ray.unit_direction)), leaving);
                is_inside = !leaving;
                coplanarRecord(cop, isCoplanar(cop, hit.distance, face_n),
                    Medium(scatter_in, extinction_in, g_in), filling, face_n);
                if (face_alone) {
                    if (leaving) filling.y = scene.outsideAlone(hit);
                    else filling.y = face_fills;
                } else {
                    if (leaving) {
                        let out_m: Medium = scene.outsideMedium(hit);
                        scatter_in = out_m.scatter; extinction_in = out_m.extinction; g_in = out_m.g;
                        filling.x = select(UINT_MAX, scene.outsideFills(hit), fillingTracked(scene));
                    } else {
                        scatter_in = float3(0.0f); extinction_in = float3(0.0f); g_in = 0.0f;
                        filling.x = face_fills;
                    }
                }
                if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
                if (scene.shadowlessUsed()) nee_vertex.flags |= VERTEX_PASSED;
                counts = counted(counts, BOUNCE_TRANSPARENT);
                var survival_probability: float = survivalProbability(abs(throughput), density);
                if (scene.aimUsed() && (manifold_state & AIMED) != 0u) survival_probability = 1.0f;
                if (survival_probability < 1.0f && survival_probability <= draw(noiseAddress(r.seed, b), NOISE_RR).value) {
                    return true;
                }
                density *= survival_probability;
                hit = scene.traverseInstanceBVH(ray, true, POW32, true, hit, nee_vertex.has(VERTEX_VIEWED),
                    nee_vertex.kind(), select(0.0f, distance(nee_vertex.origin
                        + nee_vertex.offset * nee_vertex.smooth_n, ray.origin), scene.lampsUsed()));
                seg_from_camera = false;
                seg_straight = true;
                continue;
            }
        }
        return false;
    }
}

// A path's end in walkPaths: its shift returned, or where the walk regenerates the next path begun at the loop's head
#define END_PATH(S) { if (!REGEN || replay) return S; path_done = true; continue; }
#define END_WALK(S) { if (scene.dispersionUsed() && !replay) END_PATH(fail); END_PATH(S); }
func walkPaths<S: IScene, let REGEN: bool, let RESAMPLE: bool = true, let REPLAY: bool = RESAMPLE>(scene: S,
    first: Domain, first_r: Reservoir, replay: bool, scale: float, inout sel: Selection
#ifdef FK_WAVE
    , inout wave: WaveWalk, wave_path: uint
#endif
    ) -> Shift {
    let replay: bool = REPLAY && replay;
#ifdef FK_WAVE
    let full_suffix: bool = false;
#else
    let full_suffix: bool = replay && scale > 0.0f;
#endif
    var dom: Domain = first;
    var r: Reservoir = first_r;
    // Of a path not replayed its jac: 0, 1 once it met dispersive glass and drew no wavelength, 2 where its colours parted
    var fail: Shift = Shift(float3(0.0f), 0.0f);
    let end: uint = extractBits(r.path, PATH_END, 5u);
    let k: uint = extractBits(r.path, PATH_K, 5u);
    let rc: uint = extractBits(r.path, PATH_RC, 2u);
    let end_type: uint = extractBits(r.path, PATH_TYPE, 3u);
    // Replaying stops sampling at x_k-1 for reconnections and at the path end otherwise
    let stop: uint = select(k - 1u, select(end, UINT_MAX, end_type == END_ENV), rc == RC_NONE);
    let rc_hit: Hit = reservoirHit(r);
    // Whether the path is as long as a reservoir's: a resampled one, and the part of one past dispersive glass, which sums
#ifdef FK_RESTIR_PASSES
    let reservoirs: bool = (RESAMPLE && !sel.sums) || (scene.dispersionUsed() && scene.restirUsed());
#else
    let reservoirs: bool = RESAMPLE && !sel.sums;
#endif
#define PATH_VAR(T, n) var n: T;
    PATH_LOCALS(PATH_VAR)
    // Varying medium's tracking weight and emission up to the hit
    var weight: float3 = float3(0.0f);
    var glowed: float3 = float3(0.0f);
    var turned: bool = false;
    // The F line's direction less the d line's along P_d, not 0 once it met dispersive glass
    var parting: float3 = float3(0.0f);
    var threshold: float = 0.0f;
    var reconnection: float3 = float3(0.0f);
    var chain: Reservoir = emptyReservoir();
    var chain_throughput: float3 = float3(0.0f);
    var cop: CoplanarMedium = {};
    var camera_b: uint = UINT_MAX;
    // Bounces by kind against Cycles' limits, past which a vertex meets emission alone, as one past T transparent
    // passes, T = 0 as 1
    var counts: uint = 0u;
    var manifold_state: uint = 0u;
    var trail: ManifoldTrail = {}; // Of a chain manifold_state counts
    let limits: uint = bounceLimitsOf(scene);
    // The camera's segment through its medium is still to cross, at each path's start
    var camera_pending: bool = fullTarget();
    var raster: float2 = dom.raster;
    var path_done: bool = false;
    // The vertices subsurface scattering spares the bounces
    var spared: uint = 0u;
#ifdef FK_WAVE
    if (wave.resume) {
#define WAVE_LOAD(T, n) n = wave.s.n;
        PATH_LOCALS(WAVE_LOAD)
        if (RESAMPLE) {
            chain = waveReservoir(wave.x.chain, r.seed);
            chain_throughput = wave.x.chain_throughput;
            threshold = wave.x.threshold;
        }
        // Constant where the scene has no volume or dispersion, a resumed path's too
        if (!scene.mediaUsed()) { scatter_in = float3(0.0f); extinction_in = float3(0.0f); g_in = 0.0f; }
        if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
        if (!scene.dispersionUsed()) { wavelength = 0.0f; spectral_weight = float3(1.0f); }
        else if (wavelength == 0.0f) { parting = spectral_weight; fail.jac = select(0.0f, 1.0f, any(parting != float3(0.0f))); }
        counts = wave.s.counts;
        camera_pending = false;
        if (scene.manifoldUsed() || scene.aimUsed()) manifold_state = wave.s.manifold_state;
        if (scene.manifoldUsed()) scene.waveTrailLoad(wave_path, trail);
        camera_b = wave.s.camera_b;
        raster = wave.s.raster;
        if (scene.subsurfaceUsed()) {
            spared = wave.s.manifold_state >> 8u;
            manifold_state &= 255u;
        }
    } else
#endif
    {
        pathStart(scene, dom, r, replay, ray, hit, spread, width, scatter_in, extinction_in, g_in, filling,
            throughput, density, is_inside, wavelength, spectral_weight, nee_vertex, threshold, prev, chain,
            chain_throughput);
    }
    var seg_pending: bool = camera_pending;
    var seg_straight: bool = false;
    let unified_seg: bool = scene.cameraMediaUsed();
#ifdef FK_WAVE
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
            pathStart(scene, dom, r, replay, ray, hit, spread, width, scatter_in, extinction_in, g_in, filling,
                throughput, density, is_inside, wavelength, spectral_weight, nee_vertex, threshold, prev,
                chain, chain_throughput);
            camera_pending = fullTarget();
            seg_pending = camera_pending;
            seg_straight = false;
            raster = dom.raster;
            b = 0u;
            counts = 0u;
            manifold_state = 0u;
            spared = 0u;
            cop.n = float3(0.0f);
            path_done = false;
#else
            break;
#endif
        }
        if (unified_seg) {
            if (seg_pending) {
                let from_camera: bool = camera_pending;
                camera_pending = false;
                seg_pending = false;
                if (from_camera) {
                    if (scene.passesSeen()) nee_vertex.origin = ray.origin;
                    b = UINT_MAX;
                    let camera: Medium = scene.cameraMedium(ray.unit_direction, hit.distance, filling);
                    scatter_in = camera.scatter; extinction_in = camera.extinction; g_in = camera.g;
                    if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
                } else {
                    b--;
                }
                var ended: Shift = {};
                if (finishSegment<S, RESAMPLE>(scene, r, replay, stop, rc, end, end_type, scale, chain,
                    chain_throughput, is_inside, from_camera, seg_straight, reservoirs, filling, b, ray, hit,
                    throughput, density, weight, glowed, scatter_in, extinction_in, g_in, width, spread, prev,
                    nee_vertex, sel, wavelength, spectral_weight, limits, counts, manifold_state, trail, spared,
                    cop, ended)) {
                    END_WALK(ended);
                }
                if (from_camera) camera_b = b;
                b++;
            }
        } else if (camera_pending) {
            camera_pending = false;
            if (scene.passesSeen()) nee_vertex.origin = ray.origin;
            b = UINT_MAX;
            if (!fillingTracked(scene)) filling = uint2(UINT_MAX);
            toHit(scene, hit, replay, filling, scatter_in, extinction_in, g_in, weight, glowed, spread, density,
                spectral_weight, wavelength, ray, throughput, width, sel);
            camera_b = b;
            b++;
        }
#ifdef FK_WAVE
        if (b >= wave.stop && !(scene.mediaUsed() && any(cop.n != float3(0.0f)))) {
            // No wavelength, no weight of it: in its place what the path knows of its parting
            if (scene.dispersionUsed() && wavelength == 0.0f) spectral_weight = parting;
#define WAVE_SAVE(T, n) wave.s.n = n;
            PATH_LOCALS(WAVE_SAVE)
            if (RESAMPLE) {
                wave.x.chain = waveSample(chain);
                wave.x.chain_throughput = chain_throughput;
                wave.x.threshold = threshold;
            }
            wave.s.camera_b = camera_b; wave.s.raster = raster; wave.s.b = b;
            wave.s.manifold_state = manifold_state | spared << 8u; wave.s.counts = counts;
            if (scene.manifoldUsed()) scene.waveTrailSave(wave_path, trail);
            // Read for reconnections alone: without resampling none kept across the walk to be stored
            if (!RESAMPLE) { wave.s.prev = Vertex(prev.lobe, 0.0f, 0.0f, false); wave.s.camera_b = 0u; }
            wave.suspended = true;
            return fail;
        }
#endif
        let at_raster: float2 = raster; raster = float2(-1.0f);
        let point_light_lighting: bool = scene.lampsUsed() && hit.is_point_light == 1u;
        if (replay && b == end && !withinSubsurface(scene, g_in)
            && end > lastVertex(scene, counts, reservoirs) + spared
            + select(0u, 1u, end_type == END_EMIT || end_type == END_POINT || end_type == END_ENV)) {
            return fail;
        }
        if (full_suffix && rc == RC_SURFACE && b > end) return fail;
        // A reconnection ray meeting another surface first is not in the image of the shift
        if (replay && rc == RC_SURFACE && b == k
            && (hit.instance_index != rc_hit.instance_index || hit.triangle_index != rc_hit.triangle_index)) {
            return fail;
        }
        var surface: Surface = emptySurface();
        // Smooth normal the surface emits along, before it faces the ray
        var front_n: float3 = float3(0.0f);
        // The normal its light samples' rays set out along, a groove's sides the mesh's
        var lit_n: float3 = float3(0.0f);
        var scatter: bool = false;
        var straight: bool = false;
        var portal: bool = false;
        var unsampled: bool = false;  // Its ray one that no light sample stands for
        var geometry_density: float = 0.0f;
        let seen_b: uint = seenDepth(scene, b, spared, counts);
        var seen_length: float = select(hit.distance, distance(nee_vertex.origin, ray.origin), scene.passesSeen());
        if (scene.mediaUsed() && !scene.passesSeen()) seen_length = max(hit.distance, 0.0f);
        var inner: bool = false;  // The face of subsurface scattering, met from within
        var caster_hit: bool = false;
        var groove_turned: bool = false;
        if (!point_light_lighting) {
            surface = scene.surfaceAtPath(hit, select(ray.origin, nee_vertex.origin, scene.passesSeen()),
                noiseAddress(r.seed, b), width, seen_b, arrivalLobe(b, prev.lobe), ray.unit_direction, at_raster);
            if (fullTarget() && surfaceCoverage(surface) < 1.0f) {
                uncovered(surface, draw(noiseAddress(r.seed, b), NOISE_COVERAGE).value);
            }
            front_n = surface.smooth_n;
            if (scene.mediaUsed()) {
                turned = facingSign(surface.material.transmission, surface.geometry_n, ray.unit_direction) < 0.0f;
            }
            is_inside = surface.material.transmission > 0.0f && dot(ray.unit_direction, surface.geometry_n) > 0.0f;
            inner = withinSubsurface(scene, g_in) && is_inside && surfaceEncloses(surface);
            if (inner) spared++;
            facingRay(surface, ray.unit_direction);
            scatter = !surface.skip;
            lit_n = surface.smooth_n;
            caster_hit = scene.manifoldUsed() && scene.isManifoldCaster(hit) && manifoldEligible(surface.material);
            if (scene.reliefUsed() && scatter) {
                let painted_n: float3 = lit_n;
                lit_n = reliefMet(surface, ray.unit_direction, manifoldGrooved(scene) || !caster_hit);
                groove_turned = manifoldGrooved(scene) && any(surface.smooth_n != painted_n);
            }
            // The way through closed glass the path entered is absorbed already, unlike through glass it starts in or a pane's
            if (is_inside && (!absorptiveUsed() || scene.mediaUsed() || all(extinction_in == float3(0.0f)))) {
                if (scene.mediaUsed()) throughput *= beerLambert(max(hit.distance, 0.0f), surface.material.absorption);
                else throughput *= beerLambert(hit.distance, surface.material.absorption);
            }
            // PDF_area = PDF_solid_angle * |cos_theta| / distance^2
            // => PDF_area / PDF_solid_angle = |dot(geometry_n, direction)| / distance^2
            geometry_density = abs(dot(surface.geometry_n, ray.unit_direction)) / (hit.distance * hit.distance);
            if (b == camera_b + 1u) {
                // Primary ray footprint (Eq. 5) of the camera's hit
                threshold = RESTIR_FOOTPRINT / geometry_density;
            }
        }
        // Formed again past the hit's shading and past the trace, not kept across them
        var last_b: uint = lastVertex(scene, counts, reservoirs) + spared;
        let footprint: bool = scatter && prev.pdf > 0.0f && prev.pdf * geometry_density * threshold <= 1.0f
            && !caster_hit;
        let n_dot_v: float = dot(lit_n, - ray.unit_direction);
        // First dispersive hit: P_d keeps the d line's indices, but where the path scattered widely before: λ drawn there
        if (scene.dispersionUsed() && wavelength == 0.0f && scatter && surfaceDispersive(surface)) {
            let past_k: bool = select(RESAMPLE && extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE,
                rc == RC_SURFACE && b > k, replay);
            var alone: bool = !any(parting != float3(0.0f)) && past_k;
            if (REGEN && !replay && !any(parting != float3(0.0f))
                && (counts & (31u << BOUNCE_VOLUME | 31u << BOUNCE_DIFFUSE)) == 0u) {
                scene.foretell(sel.random_state, false);
                alone = scene.foresees(sel.random_state);
                // Its parting followed beside it, so that it tells of it as P_d does
                if (alone) parting = float3(LEAST_NORMAL);
            }
            if (alone) {
                takeWavelength(r, wavelength, spectral_weight);
                if (RESAMPLE && past_k) chain.path = insertBits(chain.path, 3u, PATH_SPECTRAL, 2u);
            } else {
                if (!any(parting != float3(0.0f))) parting = float3(LEAST_NORMAL);
                if (!replay) fail.jac = 1.0f;
            }
        }
        var material: Material = surface.material;
        let hair: bool = isHairy(scene, surface);
        // Light sampled all around: hair, translucent surfaces and transmitting surfaces
        let sided: bool = hair || isTranslucent(material) || material.transmission > 0.0f;
        // The vertex's eta and facets, drawn once for its light, its sky and its bounce; hair's facets for its sky
        // alone
        var eta: float2 = wavelengthEta(material, n_dot_v, wavelength); // A mix's: its picked closure's for its bounce
        let mixed: bool = isMixed(surface);
        // Within the bounces: light and a bounce; past them: emission and passes through IOR 1; past those: emission
        let live: bool = b <= last_b && withinLimits(counts, limits);
        let passing: bool = !live && b < LAST_VERTEX + spared
            && extractBits(counts, BOUNCE_TRANSPARENT, 5u) <= extractBits(limits, BOUNCE_TRANSPARENT, 5u)
            && (!scatter || (!hair && (mixed || (material.transmission > 0.0f && (material.ior == 1.0f || isPortal(material))))));
        var facets: Facets = Facets(float3(0.0f), float3(0.0f), float3(0.0f));
        var nee: bool = scatter && live;
        var around: bool = takesAround(material);
        if (nee && mixed) nee = closuresNEE(surfaceClosureOffset(surface), surfaceClosureCount(surface), wavelength,
            n_dot_v, around);
        else if (nee) nee = neeDecision(material, n_dot_v, eta.x, eta.y);
        let at_caster: bool = caster_hit && scatter;
        // manifold_state low nibble s > 0: chain left x s - 1 casters back; bit 4: volume x without fogSkyUsed
        let m_count: uint = manifold_state & 15u;
        let manifold_from_x: bool = at_caster && m_count >= 1u && m_count <= MANIFOLD_CHAIN;
        if (scene.manifoldUsed() && !replay && manifold_from_x)
            trail.at[m_count - 1u] = ManifoldPoint(hit.uv, hit.instance_index, hit.triangle_index);
        let caster_refracting: bool = material.transmission > 0.0f && material.ior != 1.0f;
        let skip_slot: uint = select(6u, select(2u, 1u, caster_refracting), manifold_from_x);
        // Sky light past one caster is SMS's when x samples sky; past two or more, the path tracer's
        let sky_skip: uint = select(6u, skip_slot, m_count == 1u && (manifold_state & 16u) == 0u);
        // Emission met, of the surface or a point light, weighted against light sampling at the vertex the ray left
        var emission: float3 = emitted(scene, material.emissive, ray.unit_direction, front_n);
        if (point_light_lighting) {
            emission = scene.calculatePointLightContrib(hit.instance_index, ray.unit_direction, seen_b,
                arrivalLobe(b, prev.lobe), seen_length, ray.origin);
            // A ball the ray leaves, met where it entered, no second time
            if (nee_vertex.has(VERTEX_LAMPS)
                && lampLeft(scene, hit, ray.origin, ray.unit_direction, nee_vertex.origin)) emission = float3(0.0f);
            nee_vertex.flags |= VERTEX_LAMPS;
        }
        // Its light past casters: SMS's where a trial finds it again, else this path's at full weight, unresampled
        var unfound: bool = false;
        if (scene.manifoldUsed() && m_count >= 2u && lightHeld(scene, hit)) {
            if (!replay && rgb_to_greyscale(emission) > 0.0f) {
                trail.kind = (trail.kind & select(3u, MANIFOLD_TURNED | 3u, manifoldGrooved(scene))) | ((m_count - 1u) << 2u); trail.wavelength = wavelength;
                unfound = !scene.manifoldRefound(trail, ray.origin, hit, hash(stream(r.seed, b + STREAM_MANIFOLD)));
            }
            if (!unfound) emission = float3(0.0f);
        }
        // A replay uses emission and light sampling from its stop on alone
        let used: bool = !replay || b >= stop;
        // Power heuristic of BSDF sampling at the vertex the ray left against light sampling of the point met; 0 past a
        // last vertex, whose light sample took all light at weight 1, its PDF 0
        if (used && !unfound && nee_vertex.has(VERTEX_LIT) && rgb_to_greyscale(emission) > 0.0f) {
            let start: float3 = nee_vertex.origin + nee_vertex.offset * nee_vertex.smooth_n;
            let light_pdf: float = lightPdf<S, REGEN>(scene, nee_vertex.origin,
                select(nee_vertex.smooth_n, float3(0.0f), nee_vertex.has(VERTEX_AROUND)), start, scene.lightSlot(hit), ray.origin);
            var share: float = select(powerHeuristic(nee_vertex.pdf, light_pdf), 0.0f,
                nee_vertex.has(VERTEX_LAST) || nee_vertex.pdf == 0.0f);
            // Past a surface shadow rays pass by, a light that light sampling picks is its sample's alone, past its own glow
            // the path's; one it never picks stays the path's
            if (scene.shadowlessUsed() && nee_vertex.has(VERTEX_PASSED) && !nee_vertex.has(VERTEX_LAST) && light_pdf > 0.0f) {
                let met: uint = metBy(scene, Ray(start, ray.unit_direction), shadowLength(ray.origin - start),
                    any(nee_vertex.smooth_n != float3(0.0f)), noHit(), hit);
                if (!metAlso(met, nee_vertex.kind())) share = select(0.0f, 1.0f, met >= MET_GLOW);
            }
            emission *= share;
        }
        if (scene.veiledUsed() && used && rgb_to_greyscale(emission) > 0.0f) {
            emission *= veiled(scene, nee_vertex, ray.unit_direction, length(ray.origin - nee_vertex.origin
                - nee_vertex.offset * nee_vertex.smooth_n), hit, false, noiseAddress(r.seed, b));
        }
        if (RESAMPLE && !sel.sums && unfound) {
            sel.glow += finite(pathColor(throughput * emission, spectral_weight, wavelength) / density);
            emission = float3(0.0f);
        }
        // Replaying the suffix after the reconnection vertex up to the emission it ends at
        if (replay && rc == RC_SURFACE && b > k && b == end && (end_type == END_EMIT || end_type == END_POINT)) {
            if (point_light_lighting != (end_type == END_POINT)) {
                return fail;
            }
            return Shift(pathColor(throughput * emission, spectral_weight, wavelength) / r.jac, density / r.jac);
        }
        // At x_k: 1 of one wavelength, 2 of none past dispersive glass, 0 before any
        let spectral: uint = select(select(0u, 2u, any(parting != float3(0.0f))), 1u, wavelength > 0.0f);
        let chain_found: bool = RESAMPLE && extractBits(chain.path, PATH_RC, 2u) == RC_SURFACE;
        let arrived: bool = replay && rc == RC_SURFACE && b == k;
        let suffix_end: bool = full_suffix && rc == RC_SURFACE && b > k && b == end && (end_type == END_NEE || end_type == END_SKY);
        // Light sampled once: for the replayed sample at the reconnection vertex, the forced reconnection, or the walk
        let forced: bool = b == stop && rc == RC_LIGHT && !footprint && end_type != END_SKY;
        let replayed: bool = select(forced || (suffix_end && end_type == END_NEE), k == end && end_type == END_NEE && footprint, arrived);
        let samples_light: bool = nee && select(scatter, replayed, replay);
        var light: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f);
        var lit: float3 = float3(0.0f);
        var context: ShadowContext = ShadowContext(float3(0.0f), float3(0.0f), uint4(0u), float3(0.0f), 0u, 0u, false,
            0.0f, 0.0f, noHit(), false);
        let coplanar: bool = scene.mediaUsed() && !point_light_lighting && scatter && !hair
            && isCoplanar(cop, hit.distance, surface.geometry_n);
        if (nee && used) {
            context = shadowContext(scene, surface, turned, extinction_in, filling, ray.unit_direction, seen_b,
                arrivalLobe(b, prev.lobe), seen_length, width, hit, hair);
            coplanarShadow(scene, context, cop, coplanar,
                scene.mediaUsed() && !point_light_lighting && scatter && !hair && !surfaceEncloses(surface) && (sided || mixed),
                ray.origin, select(surface.geometry_n, -surface.geometry_n, turned), ray.unit_direction, hit,
                Medium(scatter_in, extinction_in, g_in), filling);
        }
        // Then the sky's, sampled by its CDF: a walk's own; replaying, the stored direction at x_k or a forced reconnection to the
        // one drawn independently of the vertex (unit Jacobian). Both toward the lobes from one place (towardLobes)
        let skies: bool = nee && select(scatter && !hair && environmentMapped(scene), end_type == END_SKY && select((b == stop && !hair
            && rc == RC_LIGHT && !footprint) || (suffix_end && !hair), k == end && footprint, arrived), replay);
        var sky: SkySample = SkySample(float3(0.0f), float3(0.0f), float3(0.0f));
        let kinds: bool = scene.veiledUsed() || scene.worldReadsPath();
        var lamp_on: bool = false;
        var lamp_hidden: uint = 0u;
        var sky_on: bool = false;
        var sky_pdf: float = 0.0f;
        var sky_hidden: uint = 0u;
        if (samples_light) {
            light = sampleLightTree(scene, ray.origin, select(lit_n, float3(0.0f), hair), surface.geometry_n,
                surface.geometry_offset, sided, noiseAddress(r.seed, b), context);
            if (scene.veiledUsed()) lamp_hidden = lightVeils(scene, light);
            if (inner) lamp_hidden = (lamp_hidden & 17u) * 15u;
            lamp_on = any(light.radiance != float3(0.0f));
            if (hair && lamp_on) {
                lit = hairLight(scene, surface, ray.unit_direction, light, b < last_b && metAlso(lamp_hidden >> 4u, BOUNCE_GLOSSY));
                if ((lamp_hidden & 2u) != 0u) lit = float3(0.0f);
                lamp_on = false;
            }
        }
        if (skies) {
            sky.radiance = r.radiance;
            sky.dir = r.dir;
            if (!arrived || full_suffix) sky.dir = skyDirection(scene, noiseAddress(r.seed, b));
            sky_pdf = environmentPdf(scene, sky.dir);
            sky_on = (arrived && !full_suffix) || sky_pdf > 0.0f;
            // Whether it is seen before what shadow rays pass on the way, which most rays of a room never get to; where its
            // light may reach the surface: of a groove what lies over the mesh alone, as all else a side stops
            if ((!arrived || full_suffix) && sky_on) {
                sky_on = around || (dot(facing(lit_n, negate(ray.unit_direction)), sky.dir) > 0.0f
                    && ((scene.reliefUsed() && surfaceGroove(surface) != 0.0f)
                        || !wrongSide(is_inside, false, sky.dir, surface.geometry_n)));
                if (sky_on) sky.radiance = skyRadiance(scene, ray.origin, surface, is_inside, sky.dir, context,
                    noiseAddress(r.seed, b));
                sky_on = sky_on && any(sky.radiance != float3(0.0f));
            }
            if (sky_on && scene.shadowlessUsed() && b < last_b) sky_hidden = skyPast(scene, ray.origin, surface, is_inside, sky.dir) << 4u;
        }
        let sky_visible: bool = sky_on;
        var grooves: bool = scene.reliefUsed() && !hair && scatter && (live || passing)
            && surfaceGroove(surface) > 0.0f;
        // The facets' draw, the lobes toward both samples and the ray that leaves, each from one place for flat faces and
        // grooves. A ray the groove's other side stops comes again as from a next surface, of the side m = smooth_n, met at
        // the height surface.groove, until it leaves (reliefStops); its pdf as bounceOn's, 0 of a last lobe without spread
        let draws: bool = !hair && scatter && (live || passing);
        var leaves: bool = draws && !(arrived || (replay && b == stop) || suffix_end);
        var left: SampleBSDF = SampleBSDF();
        var closure_total: float = 1.0f;
        var grooved: bool = false;  // Whether a groove's sides sent it on
        var coated: bool = false;
        let keep_facets: bool = replay || scene.aimUsed() || scene.manifoldUsed();
        var at_facets: Facets = Facets(float3(0.0f), float3(0.0f), float3(0.0f));
        if (mixed && draws && (!suffix_end || ((coatUsed() || grooves) && (lamp_on || sky_on)))) {
            let picked: ClosurePick = closuresPick(ray.unit_direction, surface.smooth_n, surfaceClosureOffset(surface),
                surfaceClosureRaw(surface), wavelength, surface.random_state);
            closure_total = picked.total;
            if (closure_total > 0.0f) {
                material = picked.material;
                at_facets = picked.facets;
                if (keep_facets) facets = at_facets;
                eta = picked.eta;
            }
        }
        if (coatUsed() && draws && (leaves || lamp_on || sky_on)) {
            coated = (!mixed || closure_total > 0.0f) && coatCovers(material, surface.random_state);
            if (coated) {
                var coat_part: float = 1.0f;
                if (mixed) coat_part = closureShare(surfaceClosureOffset(surface), surfaceClosureCount(surface),
                    surface.random_state, closure_total);
                var coat_lit: float3x3[2] = {};
                var coat_flags: uint = 0u;
                let coat_to: Toward[2] = {
                    Toward(light.dir, select(0.0f, select(1.0f, light.density / coat_part, light.density > 0.0f), lamp_on), b < last_b && light.density > 0.0f, false, float3(0.0f)),
                    Toward(sky.dir, select(0.0f, sky_pdf / coat_part, sky_on), b < last_b, true, float3(0.0f))};
                let sky_clear: uint = select(0u, HIDDEN_CLEAR,
                    nee_vertex.has(VERTEX_CLEAR) && clearGlass(material, true, scene.clearRoughness()));
                left = coatOn(surface, material, ray.unit_direction, wavelength,
                    uint2(lamp_hidden, sky_hidden | sky_clear), coat_to, coat_lit, coat_flags);
                left.throughput *= closure_total;
                grooved = (coat_flags & 1u) != 0u;
                if (grooved) left.pdf *= coat_part;
                lit = (coat_lit[0][0] + coat_lit[0][1] + coat_lit[0][2]) * closure_total;
                let cs: float3x3 = coat_lit[1] * (closure_total / coat_part);
                var csum: float3 = cs[0] + cs[1] + cs[2];
                if (kinds && any(csum != float3(0.0f))) {
                    let slot0: uint = diffuseLobe(material);
                    let d0: bool = slot0 == LOBE_DIFFUSE;
                    let dt: bool = isTranslucent(material) && !(material.transmission > 0.0f)
                        && wrongSide(is_inside, false, sky.dir, surface.geometry_n);
                    var cterms: float3[6] = {select(float3(0.0f), cs[0], d0) + select(float3(0.0f), cs[2], dt), select(cs[2], float3(0.0f), dt),
                        cs[1], select(cs[0], float3(0.0f), d0), float3(0.0f), float3(0.0f)};
                    var cpdfs: float[6] = {float(any(cterms[0] != float3(0.0f))), float(any(cterms[1] != float3(0.0f))),
                        float(any(cs[1] != float3(0.0f))), float(!d0 && any(cs[0] != float3(0.0f))), 0.0f, 0.0f};
                    csum = skyShared(scene, scene.veiledUsed(), ray.origin, csum, sky.dir, surface, is_inside,
                        seen_b, context, noiseAddress(r.seed, b), cterms, cpdfs, slot0);
                }
                sky.color = csum;
                grooves = false;
                leaves = false;
                lamp_on = lamp_on && mixed;
            }
        }
        if (!(coatUsed() && coated && !mixed)) {
            if ((draws && !mixed) || (replay && hair && sky_on)) {
                at_facets = pathFacets(ray.unit_direction, surface.smooth_n, surface.material, surface.random_state, wavelength);
                if (keep_facets) facets = at_facets;
            }
            for (var place: uint = 0u; place < 2u; place++) {
                let upward: bool = place == 1u;
                if (!select(lamp_on, sky_on, upward)) continue;
                let dir: float3 = select(light.dir, sky.dir, upward);
                let refracted: bool = select(dot(surface.geometry_n, - ray.unit_direction) * dot(surface.geometry_n, dir) <= 0.0f,
                    wrongSide(is_inside, false, dir, surface.geometry_n), upward);
                let clear_r: float = select(-1.0f, scene.clearRoughness(), upward && nee_vertex.has(VERTEX_CLEAR));
                var terms: float3[6];
                var pdfs: float[6];
                let seen: float3 = towardLobes(upward, scene.reliefUsed(), upward && kinds, upward && kinds,
                    ray.unit_direction, dir, surface, wavelength, eta, refracted, at_facets,
                    select(light.density, sky_pdf, upward), b < last_b, select(skip_slot, sky_skip, upward),
                    select(lamp_hidden, sky_hidden, upward), terms, pdfs, clear_r);
                if (upward) sky.color += skyShared(scene, scene.veiledUsed(), ray.origin, seen, dir, surface, is_inside,
                    seen_b, context, noiseAddress(r.seed, b), terms, pdfs,
                    select(diffuseLobe(surface.material), LOBE_DIFFUSE, mixed));
                else lit += seen;
            }
            if ((leaves || (grooves && (lamp_on || sky_on))) && closure_total > 0.0f) {
                left = sampleBSDF(ray.unit_direction, surface.smooth_n, material, eta.x, eta.y, at_facets,
                    surface.random_state, float2(0.0f));
                left.throughput *= closure_total;
                if (scene.reliefUsed() && grooves && any(left.throughput != float3(0.0f)) && reliefStops(surface, left.unit_direction)) {
                    grooved = true;
                    // The world as each lobe's ray sees it takes the sky's further bounces by their kinds, all at once
                    var to: Toward[2] = {
                        Toward(light.dir, select(0.0f, select(1.0f, light.density, light.density > 0.0f), lamp_on), b < last_b && light.density > 0.0f, false, float3(0.0f)),
                        Toward(sky.dir, select(0.0f, sky_pdf, sky_on && !kinds), b < last_b, true, float3(0.0f))};
                    left = reliefOn(surface, left, wavelength, to, uint2(lamp_hidden, sky_hidden));
                    lit += to[0].lit;
                    sky.color += to[1].lit;
                }
            }
        }
        if (!hair) lit *= light.radiance;
        sky.color *= sky.radiance;
        var rc_area: float = 1.0f;
        if (hasPreviousScenes(scene) && (arrived || (RESAMPLE && !replay && !sel.sums && !chain_found && footprint))) {
            rc_area = triangleScale(scene, hit, hair);
        }
        // A replayed path ending at this vertex (emission, light sample, or sky sample)
        var replayed_end: bool = false;
        var replayed_f: float3 = float3(0.0f);
        if (arrived) {
            // The stored path takes over at the reconnection vertex
            if (!footprint) return fail;
            // The stored path goes on as it did only from the same spectral state at x_k
            if (scene.dispersionUsed() && extractBits(r.path, PATH_SPECTRAL, 2u) % 3u != spectral) return fail;
            if (hasPreviousScenes(scene)) {
                if (!(rc_area > 0.0f) || !(r.jac > 0.0f)) return fail;
                throughput *= rc_area; density *= rc_area;
            }
            throughput *= geometry_density; density *= geometry_density;
            if (k == end && end_type == END_EMIT) { replayed_end = true; replayed_f = emission; }
            // Light sampling at the reconnection vertex replays its random numbers, as the light may have moved
            else if (k == end && end_type == END_NEE) {
                if (!nee || !(rgb_to_greyscale(light.radiance) > 0.0f)) return fail;
                replayed_end = true; replayed_f = lit;
            } else if (k == end && end_type == END_SKY) {
                if (!nee || (full_suffix && !sky_visible) || (!full_suffix && scene.passesSeen() && extractBits(counts, BOUNCE_TRANSPARENT, 5u)
                    != extractBits(r.bounces, BOUNCE_TRANSPARENT, 5u))) return fail;
                replayed_end = true; replayed_f = sky.color;
            } else if (nee != (extractBits(r.path, PATH_NEE, 1u) == 1u)) return fail;
        } else if (suffix_end) {
            if (spectralMismatch(scene, r, wavelength)) return fail;
            if (!nee || !select(sky_visible, rgb_to_greyscale(light.radiance) > 0.0f, end_type == END_NEE)) return fail;
            replayed_end = true; replayed_f = select(sky.color, lit, end_type == END_NEE);
        } else if (replay && b == stop && (!scatter || (rc != RC_SURFACE && rc != RC_ENV))) {
            // Forced reconnection to the light vertex of next event estimation (Sec. 6.2.3), the point its replayed
            // random numbers pick again (unit Jacobian)
            if (rc == RC_LIGHT && nee && !footprint) {
                if (select(!(rgb_to_greyscale(light.radiance) > 0.0f), hair, end_type == END_SKY)) return fail;
                replayed_end = true; replayed_f = select(lit, sky.color, end_type == END_SKY);
            }
            // A point light met, or emission seen right after a vertex, against its next event estimation
            else if (rc == RC_NONE && ((end_type == END_POINT && point_light_lighting)
                || (end_type == END_EMIT && scatter && !footprint))) { replayed_end = true; replayed_f = emission; }
            else return fail;
        } else if (!replay && scatter) {
            var emit_c: float3 = float3(0.0f);
            if (any(emission != float3(0.0f))) emit_c = pathColor(throughput * emission, spectral_weight, wavelength);
            if (scene.passUsed()) view<S, REGEN>(scene, r, nee_vertex, sel, emit_c * scale / density);
            {
                // Reconnection at this vertex for paths ending here
                var here: Reservoir = chain;
                if (RESAMPLE && !sel.sums && !chain_found && footprint) {
                    here.path = reconnectPath(chain.path, b, prev, spectral);
                    here.jac = prev.pdf * geometry_density;
                    if (hasPreviousScenes(scene)) here.jac *= rc_area;
                    // The sky stored there came past shadows that may read the passes before it
                    if (scene.passesSeen()) here.bounces = counts & ~BOUNCE_GUARDS;
                    withReservoirHit(here, hit);
                }
                // Emission seen directly carries no randomness to resample, shading adds it
                if (b > 0u && any(emission != float3(0.0f))) offerEnd<S, RESAMPLE>(scene, sel, here, END_EMIT, b, emit_c, scale, density);
                else if (b == 0u) sel.glow += finite(emit_c);
                if (nee && any(lit != float3(0.0f)))
                    offerLit<S, RESAMPLE>(scene, sel, chain_found, chain, here, footprint, b, counts, chain_throughput,
                        light.dir, light.radiance, throughput * lit, END_NEE, scale, density, spectral_weight, wavelength);
                if (skies && any(sky.color != float3(0.0f)))
                    offerLit<S, RESAMPLE>(scene, sel, chain_found, chain, here, footprint, b, counts, chain_throughput,
                        sky.dir, sky.radiance, throughput * sky.color, END_SKY, scale, density, spectral_weight, wavelength);
            }
            if (scene.manifoldUsed() && nee && !hair && !at_caster && b < last_b) {
                manifoldOfferSurface<S, RESAMPLE>(scene, sel, chain_found, chain, footprint, b, counts, last_b,
                    limits, chain_throughput, ray.origin, ray.unit_direction, is_inside, mixed, wavelength,
                    surface, material, eta, facets, context, stream(r.seed, b + STREAM_MANIFOLD), throughput,
                    scale, density, spectral_weight);
            }
        }
        if (replay && replayed_end) {
            if (full_suffix && arrived && end_type == END_SKY) sel.r.radiance = sky.radiance;
            else if (suffix_end) sel.r.radiance = safeDivide(throughput * replayed_f, chain_throughput);
            let f: float3 = pathColor(throughput * replayed_f, spectral_weight, wavelength);
            if (arrived || suffix_end) return Shift(f / r.jac, density / r.jac);
            return Shift(f, 1.0f);
        }
        if (scatter && (live || passing)) {
            // Replaying, x_k-1 connects to the reconnection vertex and x_k leaves along the stored direction with the stored lobes
            let connect: bool = replay && b == stop;
            var lobe_index: uint = select(extractBits(r.path, PATH_LOBE_PREV, 3u), extractBits(r.path, PATH_LOBE, 3u), arrived);
            var dir: float3 = r.dir;
            var refracted: bool = lobe_index == LOBE_REFRACT || lobe_index == LOBE_DIFFUSE_TRANSMISSION;
            var wrong_side: bool = false;
            // The last bounce's pdf of a ray that rough glass's facets bounced on
            var bounced: float = 0.0f;
            // Sample leaving this vertex, without density when sampled to the wrong side of the face
            var lobe: SampleBSDF = SampleBSDF();
            // An opaque vertex's aim at the sun, and its lobe's PDF without: the light samples' rival as they weigh it
            var aim: float4 = float4(0.0f); var unaimed: float = 0.0f; var aimed_here: bool = false;
            if (scene.aimUsed() && nee && !mixed && !hair && material.transmission == 0.0f
                && !isTranslucent(material) && !coatCovers(material, surface.random_state)) {
                aim = scene.aim(ray.origin + surface.geometry_offset * select(1.0f, -1.0f, is_inside) * liftNormal(scene, surface));
                if (!(dot(aim.xyz, surface.smooth_n) * n_dot_v > 0.0f)) aim.w = 0.0f;
            }
            portal = !hair && isPortal(material);
            if (connect) {
                if (is_inside != (extractBits(r.path, PATH_INSIDE, 1u) == 1u)) return fail;
                if (rc == RC_SURFACE) reconnection = scene.hitPosition(rc_hit);
                if (rc == RC_SURFACE)
                    dir = normalize(reconnection - (ray.origin + surface.geometry_offset * select(1.0f, -1.0f, is_inside != refracted) * liftNormal(scene, surface)));
                // The path tracer samples again or mirrors directions sampled to the wrong side of the face, which no density reaches
                if (!hair && !portal && wrongSide(is_inside, refracted, dir, surface.geometry_n)) return fail;
            } else if (!arrived) {
                if (hair) lobe = scene.sampleHair(surfaceHair(surface), material.albedo,
                    material.specular_tint, ray.unit_direction, surface.random_state);
                else lobe = left;
                if (scene.aimUsed() && aim.w > 0.0f) {
                    aimSurfaceLobe(scene, surface, material, ray.unit_direction, eta, facets, aim,
                        noiseAddress(r.seed, b), scene.reliefUsed(), grooved, lobe, aimed_here, unaimed);
                }
                // No closure of any weight, or a hair sample of no density: the path ends
                if (!(select(closure_total, lobe.pdf, hair) > 0.0f)) END_PATH(fail);
                // Rays sampled to the wrong side of a leaning face are mirrored
                wrong_side = !hair && !portal && wrongSide(is_inside, lobe.refracted, lobe.unit_direction, surface.geometry_n);
                if (wrong_side) lobe.unit_direction -= 2.0f * dot(lobe.unit_direction, surface.geometry_n) * surface.geometry_n;
                lobe_index = lobe.lobe; dir = lobe.unit_direction; refracted = lobe.refracted;
                if (wrong_side) lobe.pdf = 0.0f;
                // Bounced on, a ray has no density for reuse, only its last bounce's against the light samples, in a mix's
                // closure times its share, as facetsToward weighs them; past a groove's sides each pick is theirs too
                if ((roughGlassUsed() || scene.reliefUsed() || coatUsed()) && lobe.pdf < 0.0f) {
                    bounced = -lobe.pdf;
                    if (mixed && !grooved) bounced *= closureShare(surfaceClosureOffset(surface), surfaceClosureCount(surface),
                        surface.random_state, closure_total);
                    lobe.pdf = 0.0f;
                }
            }
            // Connections evaluate the given direction
            if (connect || arrived) {
                if (!hair && (lobe_index == LOBE_DIFFUSE || lobe_index == LOBE_METAL))
                    lobe_index = diffuseLobe(material);
                if (!hair && (lobe_index == LOBE_TOON || lobe_index == LOBE_TOON_GLOSSY))
                    lobe_index = toonLobe(material);
                if (hair) {
                    lobe = scene.connectHair(surfaceHair(surface), material.albedo, material.specular_tint, ray.unit_direction,
                        dir);
                } else
                if (!mixed || closure_total > 0.0f) {
                    var throughputs: float3[6];
                    var pdfs: float[6];
                    let crossing: bool = refracted;
                    if (coatCovers(material, surface.random_state)) {
                        throughputs = {};
                        pdfs = {};
                        if (!crossing && !(is_inside && !isThin(material)) && !(dot(material.coat_normal, material.coat_normal) > 0.0f)
                            && !(sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f)) {
                            throughputs[5] = float3(1.0f);
                            pdfs[5] = coatMirrorPdf(ray.unit_direction, dir, surface.smooth_n, material);
                        }
                    } else BSDF(ray.unit_direction, dir, surface.smooth_n, material, eta.x, eta.y, crossing, facets,
                        surface.random_state, throughputs, pdfs);
                    let slot: uint = lobeSlot(lobe_index);
                    // Directions the lobe can't sample carry no throughput
                    var slot_throughput: float3 = float3(0.0f); var slot_pdf: float = 0.0f;
                    [ForceUnroll] for (var i: uint = 0u; i < 6u; i++) if (i == slot) { slot_throughput = throughputs[i]; slot_pdf = pdfs[i]; }
                    if (slot_pdf > 0.0f && !(scene.reliefUsed() && reliefStops(surface, dir))) {
                        lobe = SampleBSDF(dir, slot_throughput * closure_total, surface.random_state,
                            crossing, lobe_index, slot_pdf);
                        unaimed = lobe.pdf;
                        if (scene.aimUsed() && aim.w > 0.0f) aimLobe(scene, aim, throughputs, pdfs, false, lobe);
                    }
                }
            }
            // Delta lobes have no competing light sample, straight transmission keeps the preceding vertex's weights
            // Diffuse, sheen and toon lobes are never delta
            let spread_out: bool = isWideLobe(lobe_index);
            let roughness: float = select(material.roughness, material.coat_roughness, lobe_index == LOBE_COAT);
            // Off a groove's sides by the last of them alone
            let delta: bool = select(!hair && !spread_out && (roughness == 0.0f
                || (lobe_index == LOBE_REFRACT && eta.x == eta.y)), !(bounced > 0.0f), grooved);
            straight = !hair && !grooved && lobe_index == LOBE_REFRACT && material.ior == 1.0f;
            unsampled = delta || wrong_side;
            let unbent: bool = !hair && !grooved && !portal && lobe_index == LOBE_REFRACT && eta.x == eta.y;
            if (!live && !straight && !portal) END_PATH(fail);
            // Translucent surfaces are thin, as in the path tracer: through is across the face, from inside toward its
            // normal, behind against it from either side
            let thin: bool = isTranslucent(material) && (lobe_index == LOBE_DIFFUSE || lobe_index == LOBE_DIFFUSE_TRANSMISSION);
            let behind: bool = thin && dot(dir, surface.geometry_n) < 0.0f;
            let through: bool = thin && wrongSide(is_inside, false, dir, surface.geometry_n);
            // Inverse ray footprint criterion for the density of the direction leaving this vertex (Eq. 5)
            // None at a caster of a chain that SMS solves past it, whose side of a groove another view may not show
            let inverse_footprint: bool = lobe.pdf > 0.0f && !(manifoldGrooved(scene) && manifold_from_x
                && lobe_index == select(LOBE_REFLECT, LOBE_REFRACT, caster_refracting))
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
            if (scene.aimUsed() && aim.w > 0.0f && lobe.pdf > 0.0f) mis_pdf = unaimed;
            if ((roughGlassUsed() || scene.reliefUsed() || coatUsed()) && bounced > 0.0f) mis_pdf = bounced;
            if (mixed && !hair && mis_live) {
                if (coatCovers(material, surface.random_state)) {
                    mis_pdf = lobe.pdf * closureShare(surfaceClosureOffset(surface), surfaceClosureCount(surface),
                        surface.random_state, closure_total);
                } else {
                    let mis_refracted: bool = refracted || (isTranslucent(material) && lobe_index == LOBE_DIFFUSE
                        && dot(surface.smooth_n, dir) * n_dot_v < 0.0f);
                    mis_pdf = closuresDensity(ray.unit_direction, dir, surface.smooth_n, surfaceClosureOffset(surface),
                        surfaceClosureRaw(surface), wavelength, mis_refracted, surface.random_state);
                }
            }
            let clear_kept: bool = scene.clearRoughness() >= 0.0f && nee_vertex.has(VERTEX_CLEAR) && !hair
                && (straight || (lobe_index == LOBE_REFRACT && material.roughness <= scene.clearRoughness()));
            if (nee && !delta && !wrong_side) {
                nee_vertex = NEEVertex(VERTEX_LIT | select(0u, VERTEX_AROUND, sided) | select(0u, VERTEX_LAST, b >= last_b)
                    | select(VERTEX_SKY, 0u, hair) | select(0u, VERTEX_CLEAR, clear_kept), mis_pdf, ray.origin,
                    lit_n, select(surface.geometry_offset, - surface.geometry_offset, behind));
            } else if (wrong_side || !unbent) {
                nee_vertex.flags &= select(0u, VERTEX_VIEWED, unbent || portal) | select(0u, VERTEX_CLEAR, clear_kept)
                    | select(0u, ~((1u << VERTEX_KIND) - 1u), scene.veiledUsed());
                if (!straight && (scene.passesSeen() || scene.lampsUsed() || scene.veiledUsed())) {
                    nee_vertex.origin = ray.origin;
                }
            }
            if (arrived) {
                if (!inverse_footprint) return fail;
                if (!full_suffix && end_type != END_EMIT && end_type != END_POINT) {
                    // An escape right after x_k is weighted against next event estimation with its new incoming direction
                    var weight: float = 1.0f;
                    if (k == end && end_type == END_ENV && clear_kept && scene.clears(0.0f)) return fail;
                    if (k == end && end_type == END_ENV) weight = escapeWeight(scene, select(0.0f, mis_pdf, nee), r.dir);
                    if ((k < end || scene.passesSeen()) && !suffixWithin(counts, r.bounces, limits)) return fail;
                    var f: float3 = throughput * (lobe.throughput * lobe.pdf) * r.radiance * weight;
                    if (scene.dispersionUsed() && extractBits(r.path, PATH_SPECTRAL, 1u) == 1u) {
                        let drawn: float2 = pathWavelength(r);
                        f = pathColor(f, wavelengthWeights(drawn.x) / drawn.y, drawn.x);
                    }
                    return Shift(f / r.jac, density * lobe.pdf / r.jac);
                }
                // The weight of emission depends on the reconnected BSDF, the suffix replays instead of its radiance
                throughput *= lobe.pdf; density *= lobe.pdf;
            }
            // A replayed path meeting the criteria before x_k is not in the image of the shift
            if ((replay && b <= stop && footprint && inverse_footprint) || (connect && !rough)) return fail;
            if (connect) { throughput *= lobe.throughput * lobe.pdf; density = lobe.pdf; }
            else throughput *= max(lobe.throughput, float3(0.0f));
            let capture: bool = RESAMPLE && !replay && !sel.sums && !chain_found && footprint && inverse_footprint;
            if (capture) {
                chain.path = insertBits(insertBits(reconnectPath(chain.path, b, prev, spectral), lobe_index, PATH_LOBE, 3u),
                    select(0u, 1u, nee), PATH_NEE, 1u);
                chain.jac = prev.pdf * geometry_density * lobe.pdf;
                if (hasPreviousScenes(scene)) chain.jac *= rc_area;
                chain.dir = dir;
                withReservoirHit(chain, hit);
                chain.bounces = counts & ~BOUNCE_GUARDS;
            }
            if (capture || (full_suffix && arrived)) {
                // A colour the way here takes whole goes on at 2^-64 of the most, lost in every sum, so that a pixel whose own
                // way keeps it finds its radiance f / T past x_k
                throughput = max(throughput, float3(0x1p-64f * max(throughput.x, max(throughput.y, throughput.z))));
                chain_throughput = throughput;
            }
            let told: uint = arrivalLobe(b, prev.lobe);
            // Past a straight pass or portal the ray stays of the kind it arrived as
            prev = Vertex(select(lobe_index, prev.lobe, straight || portal), select(0.0f, lobe.pdf, rough), abs(dot(surface.geometry_n, dir)), is_inside);
            // P_d's parting past this facet, none past a lobe wide enough to reconnect at; where it leaves the glass too wide,
            // P_d ends
            if (scene.dispersionUsed() && any(parting != float3(0.0f)) && !straight && !portal) {
                let wide_part: bool = hair || rough || spread_out || bounced > 0.0f;
                var part_mat: Material = material;
                if (!wide_part && REGEN && wavelength > 0.0f)
                    // Beside a path at one wavelength that line's glass, F as far from it as from d
                    part_mat.ior = dispersedIor(material.ior, material.dispersion, wavelength);
                if (stepParting(parting, wide_part, ray.unit_direction, dir, refracted, is_inside, eta, part_mat)
                    && (counts & (31u << BOUNCE_VOLUME | 31u << BOUNCE_DIFFUSE)) == 0u) {
                    if (REGEN && !replay) scene.foretell(sel.random_state, true);
                    if (!REGEN || wavelength == 0.0f) {
                        if (!replay) fail.jac = 2.0f;
                        END_PATH(fail);
                    }
                    parting = float3(0.0f);
                }
            }
            // Its bounce by kind, a transparent pass's or portal's apart
            if (!straight && !portal && !inner) counts = taken(counts, bounceKind(lobe_index, through));
            // Omega = 1 / PDF ~= PI * theta^2 => spread += 2 * sqrt(1 / (PI * PDF)), at most PI; delta lobes keep it
            if (fullTarget()) spread += select(0.0f, min(2.0f * sqrt(1.0f / (PI * lobe.pdf)), PI), !delta);
            if (refracted && !through && !portal) is_inside = !is_inside;
            if (absorbs(scene, surface) && !portal) {
                // The glass's behind its face; before it, what the path came through, unknown where it came from behind
                if (dot(dir, surface.geometry_n) < 0.0f) extinction_in = glassExtinction(material);
                else if (dot(ray.unit_direction, surface.geometry_n) > 0.0f) extinction_in = float3(0.0f);
            }
            if (scene.mediaUsed()) {
                let faced_n: float3 = select(surface.geometry_n, - surface.geometry_n, turned);
                var cur_m: Medium = Medium(scatter_in, extinction_in, g_in);
                if (straight && surfaceEncloses(surface)) coplanarRecord(cop, coplanar, cur_m, filling, faced_n);
                crossMediumFace(scene, surface, faced_n, hit, ray.unit_direction,
                    (dot(select(dir, ray.unit_direction, portal), surface.geometry_n) > 0.0f) == (dot(surface.geometry_n, faced_n) > 0.0f), cur_m, filling);
                if (!straight && !portal) coplanarResolve(scene, cop, coplanar, surfaceEncloses(surface), ray.origin, faced_n,
                    ray.unit_direction, dir, hit, cur_m, filling);
                scatter_in = cur_m.scatter; extinction_in = cur_m.extinction; g_in = cur_m.g;
            }
            let lift_n: float3 = lit_n;
            ray.unit_direction = dir;
            if (portal) {
                let moved: float3 = material.coat_tint - ray.origin;
                if (dot(moved, moved) > 1e-9f) ray.origin = material.coat_tint;
                else ray.origin += abs(surface.geometry_offset) * select(-1.0f, 1.0f, dot(dir, surface.geometry_n) > 0.0f) * surface.geometry_n;
                // Its length, its lamps and what hides from it count from the target on
                nee_vertex.origin = ray.origin;
                nee_vertex.offset = 0.0f;
            } else ray.origin += select(surface.geometry_offset, 0.0f, straight) * select(1.0f, -1.0f, is_inside != through) * lift_n;
            if (scene.veiledUsed() && !straight && !unbent && !portal) {
                if (!nee_vertex.has(VERTEX_LIT)) { // No light sample's vertex, its rays start as the path's
                    nee_vertex.smooth_n = lift_n;
                    nee_vertex.offset = select(surface.geometry_offset, - surface.geometry_offset, is_inside != through);
                }
                nee_vertex.flags = (nee_vertex.flags & ((1u << VERTEX_KIND) - 1u) & ~VERTEX_VIEWED)
                    | vertexTold(select(bounceKind(lobe_index, through), BOUNCE_DIFFUSE, inner), told, seen_b);
                // A body it lies in or just entered isn't there for a ray it is hidden from
                if ((is_inside || any(extinction_in > float3(0.0f)) || any(filling != UINT_MAX))
                    && !withinSubsurface(scene, g_in) && scene.insideVeiled(ray, nee_vertex.kind())) {
                    is_inside = false;
                    scatter_in = float3(0.0f);
                    extinction_in = float3(0.0f);
                    filling = uint2(UINT_MAX);
                }
            }
            var aimed: uint = 0u;
            if (scene.aimUsed()) aimed = select(select(0u, manifold_state & AIMED, straight || lobe_index == LOBE_REFRACT), AIMED,
                aimed_here);
            if (scene.manifoldUsed() && portal) manifold_state = 0u;
            else if (scene.manifoldUsed() && !straight) {
                // A ray redrawn past the face, x's or a caster's, which no SMS solution takes, leaves its light the path tracer's
                if (manifold_from_x) {
                    manifold_state = select(0u, manifold_state + 1u, !wrong_side && lobe_index == select(LOBE_REFLECT, LOBE_REFRACT, caster_refracting));
                    if (!replay && groove_turned && manifold_state != 0u) trail.kind |= 1u << (m_count + 15u);
                }
                // mixed x: SMS over every non-delta closure lobe (manifoldVertexWeight)
                else manifold_state = select(0u, 1u, !wrong_side && nee && !hair && !at_caster && b < last_b
                    && ((mixed && !delta) || (!mixed && (spread_out || roughness >= MANIFOLD_ROUGH))));
                // With the count, not at each vertex: a straight pass keeps both, x's
                if (!replay && manifold_state == 1u) { trail = {}; trail.x = ray.origin; trail.kind = 1u; }
                // Nor does one take a ray that rough glass's facets bounced on
                if (((roughGlassUsed() || scene.reliefUsed() || coatUsed()) && bounced > 0.0f) || grooved || (mixed && !hair && coatCovers(material, surface.random_state))) manifold_state = 0u;
            }
            if (scene.aimUsed()) manifold_state = (manifold_state & ~AIMED) | aimed;
        } else {
            // Environment next event estimation never passes texels, escapes through them take the full weight; it passes
            // lamps, past which escapes keep theirs
            prev.pdf = 0.0f;
            if (!point_light_lighting && !(scene.shadowlessUsed() && scene.shadowless(hit, noHit()) != 0u))
                nee_vertex.flags &= ~VERTEX_SKY;
        }
        if (scene.shadowlessUsed() && (straight || !scatter) && !point_light_lighting) nee_vertex.flags |= VERTEX_PASSED;
        if ((!scatter || straight || portal) && !inner) {
            counts = counted(counts, BOUNCE_TRANSPARENT);
            last_b = lastVertex(scene, counts, reservoirs) + spared;
        }
        // A last vertex sampling light ends the walk, one without, or whose ray no light sample stands for (unsampled),
        // traces it for what it meets alone, past which a vertex or medium collision ends it; one whose light sample takes
        // no sky traces it where the sky is lit
        var last: bool = (live && b >= last_b && ((nee && !unsampled) || !scatter)) || (!live && !passing);
        let clear_last: bool = scene.clearRoughness() >= 0.0f && nee_vertex.has(VERTEX_CLEAR);
        if (live && last && scatter && (hair || clear_last || !environmentMapped(scene)))
            last = !skyLit(scene, ray.unit_direction, seenDepth(scene, b, spared, counts),
                lobeRead(prev.lobe), clear_last);
        // One of casters SMS solves past, whose light samples left their light out, traces it too
        if (scene.manifoldUsed() && !replay && live && (manifold_state & 15u) >= 2u) last = false;
        if (replay && last) {
            return fail;
        }
        if (!replay) {
            if (point_light_lighting && any(emission != float3(0.0f))) {
                let f: float3 = pathColor(throughput * emission, spectral_weight, wavelength);
                offerEnd<S, RESAMPLE>(scene, sel, chain, END_POINT, b, f, scale, density);
                if (scene.passUsed()) view<S, REGEN>(scene, r, nee_vertex, sel, f * scale / density);
            }
            var survival_probability: float = 1.0f;
            if (point_light_lighting || scatter) {
                survival_probability = survivalProbability(abs(throughput), density);
                // An aimed ray carries little until it meets the sun
                if (scene.aimUsed() && (manifold_state & AIMED) != 0u) survival_probability = 1.0f;
            }
            if (last || (survival_probability < 1.0f && survival_probability <= draw(noiseAddress(r.seed, b), NOISE_RR).value)) {
                if (!REGEN) break;
                path_done = true; continue;
            }
            density *= survival_probability;
        }
        if (!(straight || hair || point_light_lighting)) hit = noHit();
        // Past a lamp from no margin, as a wall may stand right behind it
        hit = scene.traverseInstanceBVH(ray, true, select(POW32, distance(reconnection, ray.origin) * 1.001f, replay && b == stop && rc == RC_SURFACE),
            !(hair || point_light_lighting), hit, nee_vertex.has(VERTEX_VIEWED),
            select(nee_vertex.kind(), KIND_CAMERA, withinSubsurface(scene, g_in)), select(0.0f, distance(nee_vertex.origin
                + nee_vertex.offset * nee_vertex.smooth_n, ray.origin), scene.lampsUsed())
            );
        // Reaching the reconnection vertex, it is shaded exactly where the stored path has it
        if (replay && b == stop && rc == RC_SURFACE && hit.instance_index == rc_hit.instance_index && hit.triangle_index == rc_hit.triangle_index) {
            hit.uv = rc_hit.uv;
            hit.distance = distance(reconnection, ray.origin);
        }
        last_b = lastVertex(scene, counts, reservoirs) + spared;
        // The connection to the environment direction has to escape the scene
        if (replay && b == stop && rc == RC_ENV && hit.instance_index != UINT_MAX) {
            return fail;
        }
        if (unified_seg) {
            seg_pending = true;
            seg_straight = straight || portal;
        } else {
            var ended: Shift = {};
            if (finishSegment<S, RESAMPLE>(scene, r, replay, stop, rc, end, end_type, scale, chain,
                chain_throughput, is_inside, false, straight || portal, reservoirs, filling, b, ray, hit,
                throughput, density, weight, glowed, scatter_in, extinction_in, g_in, width, spread, prev,
                nee_vertex, sel, wavelength, spectral_weight, limits, counts, manifold_state, trail, spared,
                cop, ended)) {
                END_WALK(ended);
            }
        }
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
    if (previousValid(scene, p) && sameDomain(centerOf(scene, p, true), dom)) return p;
    // A center past every surface sees infinity, where samples of the pixel may still hit: a point of its ray does where
    // rays are parallel, their cone's spread 0; a blind pixel, its spread below 0, or one of no ray finds none
    let missed: bool = dom.hit.instance_index == UINT_MAX;
    if (missed && (dom.spread < 0.0f || dom.hit.distance == 0.0f)) return int2(-1);
    let q: int2 = int2(floor(scene.pixelOf(select(dom.x1, dom.x0 + POW32 * (dom.x1 - dom.x0),
        missed && dom.spread > 0.0f), true)));
    if (!previousValid(scene, q)) return int2(-1);
    if (missed) return q;
    let previous: Domain = centerOf(scene, q, true);
    if (previous.hit.instance_index == dom.hit.instance_index && distance(previous.x1, dom.x1) <= dom.hit.distance * 8.0f / float(scene.renderSize().x)) return q;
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

// On SPIR-V once in a program: its optimizer copied the walk into each of the temporal pass' five calls, nearly half of
// all a renderer's program came to and of the memory that compiling it takes
#ifdef FK_NOISE_LINKED
[noinline]
#endif
func passWalk<S: IScene, let RESAMPLE: bool = true>(scene: S, dom: Domain, r: Reservoir, replay: bool, scale: float,
    inout sel: Selection) -> Shift {
    __target_switch {
    case cuda: case cpp: return scene.walkCallable(dom, r, replay, scale, sel);
    default: return walk<S, RESAMPLE>(scene, dom, r, replay, scale, sel);
    }
}
// Whether a camera ray that misses can take path, one of the sky behind clear glass alone; none on wgsl, where a pixel's
// samples hit or miss alike and the host draws a missed one's sky itself
func missTakes(path: uint) -> bool {
    __target_switch {
    case wgsl: return false;
    default: return extractBits(path, PATH_RC, 2u) == RC_NONE && extractBits(path, PATH_TYPE, 3u) == END_ENV;
    }
}
// Sky seen by a camera ray that misses, without side effects; blind rays and transparent film see none
func missedSky<S: IScene>(scene: S, dom: Domain) -> float3 {
#ifdef FK_PASS_KERNELS
    return float3(0.0f);
#else
    if (dom.spread < 0.0f || scene.clears(0.0f) || all(dom.x1 == dom.x0)) return float3(0.0f);
    return environment(scene, normalize(dom.x1 - dom.x0), UINT_MAX, LOBE_NONE);
#endif
}
func missShift<S: IScene>(scene: S, dom: Domain, r: Reservoir) -> Shift {
    if (r.w <= 0.0f || !missTakes(r.path)) return Shift(float3(0.0f), 0.0f);
    return Shift(missedSky(scene, dom), 1.0f);
}
func passShift<S: IScene>(scene: S, dom: Domain, r: Reservoir) -> Shift {
    var sel: Selection = emptySelection();
    if (r.w <= 0.0f) return Shift(float3(0.0f), 0.0f);
    if (dom.hit.instance_index == UINT_MAX) return missShift(scene, dom, r);
    return passWalk(scene, dom, r, true, 0.0f, sel);
}

public func sameDomain(a: Domain, b: Domain) -> bool {
    return all(a.x0 == b.x0) && a.hit.instance_index == b.hit.instance_index && a.hit.triangle_index == b.hit.triangle_index && all(a.hit.uv == b.hit.uv);
}

EMPTY(, ShiftJob, emptyShiftJob, "ShiftJob{}")

// Temporal round job t of p: previous sample into its current domain (t = 0), current into its previous (t = 1);
// none in an unchanged view, where both keep their domains, or off the image
public func temporalJob<S: IScene>(scene: S, p: int2, q: int2, t: uint, inout job: ShiftJob, target: bool) -> bool {
    if (t > 1u || any(p >= int2(scene.renderSize())) || scene.sceneUnchanged() || q.x < 0) return false;
    if (t == 0u) {
        if (!target) {
            let head: uint4 = scene.reservoirPrevious(q, 0u);
            job.r.path = head.y; job.r.w = asfloat(head.z);
            return job.r.w > 0.0f;
        }
        job.r = scene.loadReservoirPrevious(q);
        if (!(job.r.w > 0.0f)) return false;
        let hit: bool = scene.storedDomainInitial(p, job.r.seed, job.dom);
        return hit || (job.dom.hit.instance_index == UINT_MAX && missTakes(job.r.path));
    }
    job.r = scene.loadReservoirInitial(p);
    if (!target && scene.previousScenes()) return job.r.w > 0.0f;
    job.dom = scene.previousDomain(q, job.r.seed);
    var own: Domain = {};
    return job.r.w > 0.0f && (scene.previousScenes()
        || !(scene.storedDomainInitial(p, job.r.seed, own) && sameDomain(job.dom, own)));
}
func temporalShiftAt<S: IScene>(scene: S, p: int2, q: int2, t: uint, out radiance: float3) -> Shift {
    radiance = float3(0.0f);
    var job: ShiftJob = emptyShiftJob();
    if (!temporalJob(scene, p, q, t, job, true)) return Shift(float3(0.0f), 0.0f);
    // On wgsl job 1 too in this frame's scene, the one it keeps
    __target_switch {
    case wgsl: return passShift(scene, job.dom, job.r);
    default: if (t == 1u) return scene.shiftPrevious(job.dom, job.r);
        var sel: Selection = emptySelection();
        if (job.r.w <= 0.0f) return Shift(float3(0.0f), 0.0f);
        if (job.dom.hit.instance_index == UINT_MAX) return missShift(scene, job.dom, job.r);
        let shifted: Shift = passWalk(scene, job.dom, job.r, true, select(0.0f, 1.0f, scene.previousScenes()), sel);
        radiance = sel.r.radiance;
        return shifted;
    }
}

// Spatial round job t of p: its sample into the domain of q, partner(p, t)
public func spatialJob<S: IScene>(scene: S, p: int2, q: int2, t: uint, inout job: ShiftJob, target: bool) -> bool {
    if (t > 2u || any(p < int2(0)) || any(p >= int2(scene.renderSize()))) return false;
    let head: uint4 = scene.reservoirTemporal(p, 0u);
    if (!target) {
        job.r.path = head.y; job.r.w = asfloat(head.z);
        return job.r.w > 0.0f && all(q >= int2(0)) && all(q < int2(scene.renderSize()));
    }
    if (!(asfloat(head.z) > 0.0f)) return false;
    let rc: uint = extractBits(head.y, PATH_RC, 2u);
    let hit: bool = scene.storedDomainTemporal(q, head.x, job.dom);
    if (!hit && (job.dom.hit.instance_index != UINT_MAX || !missTakes(head.y))) return false;
    // Without a reconnection vertex or direction a replay reads the seed and the path alone
    if (rc == RC_SURFACE || rc == RC_ENV) job.r = scene.loadReservoirTemporal(p);
    else { job.r.seed = head.x; job.r.path = head.y; job.r.w = asfloat(head.z); }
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
        if (temporalJob(scene, p, q, t, job, false)) bins[t] = shiftBin(job.r);
    }
    return bins;
}

public func spatialBins<S: IScene>(scene: S, p: int2) -> uint[3] {
    var bins: uint[3] = { SHIFT_BINS, SHIFT_BINS, SHIFT_BINS };
    for (var t: uint = 0u; t < min(scene.restirNeighbours(), 3u); t++) {
        var job: ShiftJob = emptyShiftJob();
        // The job replayed in p's domain, its partner's sample, so that a group's jobs start at neighbouring pixels
        if (spatialJob(scene, partner(scene, p, t), p, t, job, false)) bins[t] = shiftBin(job.r);
    }
    return bins;
}

groupshared Atomic<uint> bin_jobs[SHIFT_BINS];
groupshared uint bin_offsets[SHIFT_BINS];

[ForceInline] func queuePrefix<S: IScene>(scene: S, end: uint) -> uint {
    var start: uint = 0u;
    for (var bin: uint = 0u; bin < end; bin++) start += scene.queueCountLoad(bin);
    return start;
}

public func queueShifts<S: IScene, let COUNT: bool>(scene: S, p: int2, bins: uint[3], global_invocation_id: uint3,
    local_invocation_index: uint) {
    __target_switch {
    case cpp:
        for (var t: uint = 0u; t < 3u; t++) if (bins[t] < SHIFT_BINS) {
            if (COUNT) scene.queueCountAdd(bins[t], 1u);
            else scene.queueJobStore(queuePrefix(scene, bins[t]) + scene.queueCursorAdd(bins[t], 1u),
                uint(p.x) | (uint(p.y) << 14u) | (t << 28u));
        }
    default:
        __target_switch {
        case spirv: case cuda:
            if (local_invocation_index < SHIFT_BINS) bin_jobs[local_invocation_index].store(0u);
            GroupMemoryBarrierWithGroupSync();
        default: break;
        }
        var slots: uint[3] = {};
        for (var t: uint = 0u; t < 3u; t++) if (bins[t] < SHIFT_BINS) {
            let slot: uint = bin_jobs[bins[t]].add(1u);
            if (!COUNT) slots[t] = slot;
        }
        GroupMemoryBarrierWithGroupSync();
        if (local_invocation_index < SHIFT_BINS) {
            let jobs: uint = bin_jobs[local_invocation_index].load();
            if (jobs > 0u) {
                if (COUNT) scene.queueCountAdd(local_invocation_index, jobs);
                else bin_offsets[local_invocation_index] = queuePrefix(scene, local_invocation_index)
                    + scene.queueCursorAdd(local_invocation_index, jobs);
            }
        }
        if (COUNT) return;
        GroupMemoryBarrierWithGroupSync();
        for (var t: uint = 0u; t < 3u; t++) if (bins[t] < SHIFT_BINS)
            scene.queueJobStore(bin_offsets[bins[t]] + slots[t], uint(p.x) | (uint(p.y) << 14u) | (t << 28u));
    }
    if (!COUNT && all(global_invocation_id.xy == uint2(0u))) {
        var groups: uint = 0u;
        for (var bin: uint = 0u; bin < SHIFT_BINS; bin++) groups += (scene.queueCountLoad(bin) + 63u) / 64u;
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
            if (index < jobs) return scene.queuedShifts(3u + 2u * SHIFT_BINS + start + index);
            return UINT_MAX;
        }
        group -= groups; start += jobs;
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

// Whether sample k is a turn of the host's second sum, whose weight it adds there, met glass or not
[ForceInline] func partingDue<S: IScene>(scene: S, k: uint) -> bool {
    return scene.dispersionUsed() && scene.partsApart() && scene.partingTurn(k) != UINT_MAX;
}

// What follows a sample's part: another, or none; with PART_TOLD light told apart, the whole of its three colours as the
// parting begins, for the picture's sum, and the parting once it ended, for the host's second one
static const uint PART_NEXT = 1u;
static const uint PART_TOLD = 2u;
// Sample k's part of one wavelength (DISPERSION_EVERY) once its path of three colours, P_d, ended as end tells: sel then
// holds F / n - w / p F(l) of that path's sum F, all that sel held, to which P_l adds its light, and n times it is the
// sample's; no PART_NEXT once it is whole. Of a resampled P_d the parting, no candidate as it may be negative, goes into its
// glow, its reservoir untouched. Told light is of one sample, unscaled
func nextPart<S: IScene>(scene: S, inout sel: Selection, inout r: Reservoir, end: float, pixel: uint, k: uint,
    resampled: bool, inout told: float3) -> uint {
    let samples: float = float(scene.samples());
    if (extractBits(r.path, PATH_STRATIFIED, 1u) == 0u) {
        let turn: uint = scene.partingTurn(k);
        let due: bool = select((hash(pixel) + k) % DISPERSION_EVERY == 0u, turn != UINT_MAX, scene.partsApart());
        if (!(end > 0.0f) || (end < 2.0f && !due)) {
            if (resampled) sel.color = float3(0.0f);
            return 0u;
        }
        let wide: bool = end == 2.0f;
        let apart: bool = scene.partsApart() && !wide;
        r.path = insertBits(insertBits(r.path, 1u, PATH_STRATIFIED, 1u), select(0u, 1u, wide), PATH_PARTED, 1u);
        // Every fourth sample's strata would leave gaps: a turn's by its number
        if (apart) r.path = insertBits(r.path, wavelengthStratum(pixel, turn), PATH_STRATUM, 7u);
        let drawn: float2 = pathWavelength(r);
        let weight: float3 = wavelengthWeights(drawn.x) / drawn.y;
        let share: float = select(select(1.0f / float(DISPERSION_EVERY), 1.0f, wide), 0.0f, apart);
        if (apart) told = select(sel.color * samples, float3(0.0f), resampled) + sel.glow;
        sel.color = sel.color * select(share, 0.0f, resampled) - pathColor(sel.color, weight, drawn.x);
        sel.glow = sel.glow * share - pathColor(sel.glow, weight, drawn.x);
        if (resampled) sel.sums = true;
        return select(PART_NEXT, PART_NEXT | PART_TOLD, apart);
    }
    let wide: bool = extractBits(r.path, PATH_PARTED, 1u) == 1u;
    if (scene.partsApart() && !wide) {
        told = sel.color * samples + sel.glow;
        sel.color = float3(0.0f);
        sel.glow = float3(0.0f);
        if (resampled) sel.sums = false;
        return PART_TOLD;
    }
    let n: float = select(float(DISPERSION_EVERY), 1.0f, wide);
    sel.color *= n;
    sel.glow *= n;
    if (resampled) {
        sel.glow += sel.color * samples;
        sel.color = float3(0.0f);
        sel.sums = false;
    }
    return 0u;
}

func nextPath<S: IScene>(scene: S, inout sel: Selection, scale: float, seen: float3, end: float, inout r: Reservoir,
    out path: Domain) -> bool {
    path = {};
    let size: uint2 = scene.renderSize();
    var color: float3 = seen;
    var w: float = 1.0f;
    // The same item again for the ended path's next part
    var told: float3 = float3(0.0f);
    var next: uint = 0u;
    if (scene.dispersionUsed()) next = nextPart(scene, sel, r, end, sel.random_state % (size.x * size.y),
        scene.frame() + sel.random_state / (size.x * size.y), false, told);
    if (next == (PART_NEXT | PART_TOLD)) {
        scene.storePathColor(sel.random_state, float4(color + told, w));
        color = float3(0.0f);
    } else if (next == PART_TOLD) {
        scene.storeParting(sel.random_state, float4(told, w));
        sel.random_state = scene.takeItem();
    }
    var again: bool = (next & PART_NEXT) != 0u;
    let part: uint = r.path;
    for (var first: bool = true;; first = false) {
        if (!again && !(first && next == PART_TOLD)) {
            color += sel.glow / float(scene.samples());
            scene.storePathColor(sel.random_state, float4(color + sel.color, w));
            sel.color = float3(0.0f);
            sel.glow = float3(0.0f);
            color = float3(0.0f);
            sel.random_state = scene.takeItem();
        }
        if (sel.random_state == UINT_MAX) return false;
        let pixel: uint = sel.random_state % (size.x * size.y);
        let p: int2 = int2(int(pixel % size.x), int(pixel / size.x));
        var dom: Domain = {};
        w = select(0.0f, 1.0f, scene.currentDomain(p, dom));
        // The item's sample k of the pixel, as restir_initial's of frame + sample at one path per pixel
        let k: uint = scene.frame() + sel.random_state / (size.x * size.y);
        if (scene.dispersionUsed() && scene.partsApart() && !again)
            scene.storeParting(sel.random_state, float4(float3(0.0f), select(0.0f, w, partingDue(scene, k))));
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
    // Past dispersive glass a sample's next part is one turn more of this loop, the samples' light before it apart
    var before: float3 = float3(0.0f); var glow: float3 = float3(0.0f); var again: bool = false;
    for (var i: uint = 0u; i < scene.samples(); i += select(1u, 0u, again)) {
        let k: uint = scene.frame() * scene.samples() + i;
        if (!again && partingDue(scene, k)) scene.addParting(p, float4(0.0f, 0.0f, 0.0f, 1.0f));
        if (!again) {
            var miss: float3 = float3(0.0f);
            if (!beginPath(scene, p, pixel, k, dom, scale, r, path, miss)) {
                let sky: Reservoir = withEnd(r, END_ENV, 0u, miss / scale);
                if (initial.sums || !missTakes(sky.path)) seen += miss;
                else {
                    offer(initial, sky, miss);
                    if (scene.dispersionUsed()) initial.color = float3(0.0f);
                    if (STORE && initial.r.seed == r.seed) hit = path.hit;
                }
                continue;
            }
        }
        let end: float = passWalk<S, STORE>(scene, path, r, false, scale, initial).jac;
        if (scene.dispersionUsed()) {
            var told: float3 = float3(0.0f);
            let next: uint = nextPart(scene, initial, r, end, pixel, k, scene.restirUsed(), told);
            again = (next & PART_NEXT) != 0u;
            if (next == PART_TOLD) scene.addParting(p, float4(told, 0.0f));
            else if (next != 0u && next != PART_NEXT) seen += told * scale;
            if (!again) { before += initial.color; glow += initial.glow; initial.color = float3(0.0f); initial.glow = float3(0.0f); }
        }
        if (STORE && initial.r.seed == r.seed) hit = path.hit;
    }
    if (scene.dispersionUsed()) { initial.color = before; initial.glow = glow; }
    seen += initial.glow / float(scene.samples());
    // p's layer: sel.color + seen + primary emission (none where sel.sums); not by initial under ReSTIR
    scene.addColor(p, float4(select(seen, seen + initial.color, initial.sums), 1.0f));
    if (STORE) scene.storeReservoirInitial(p, finalize(initial, 1.0f), hit);
}

// Its walks take on further items where the consumer regenerates, at one path per pixel alone; launched only then
public func restir_initial_regen<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    // A group's threads past the image's edge, whose pixel would be the next row's
    if (any(global_invocation_id.xy >= scene.renderSize())) return;
    var dom: Domain = {};
    let pixel: uint = global_invocation_id.x + scene.renderSize().x * global_invocation_id.y;
    let current: bool = scene.currentDomain(p, dom);
    if (scene.dispersionUsed() && scene.partsApart())
        scene.storeParting(pixel, float4(float3(0.0f), select(0.0f, 1.0f, current && partingDue(scene, scene.frame()))));
    if (!current) { scene.storePathColor(pixel, float4(0.0f)); return; }
    var initial: Selection = emptySelection();
    initial.random_state = pixel;
    initial.sums = true;
    let scale: float = 1.0f / float(scene.samples());
    var seen: float3 = float3(0.0f);
    var r: Reservoir;
    var path: Domain;
    if (beginPath(scene, p, pixel, scene.frame(), dom, scale, r, path, seen)
        || nextPath(scene, initial, scale, seen, 0.0f, r, path)) {
        __target_switch {
        case cuda: case cpp: scene.walkRegenCallable(path, r, scale, initial); break;
        default: walk<S, false, true>(scene, path, r, false, scale, initial);
        }
    }
}

func roundShift<S: IScene>(scene: S, p: int2, q: int2, t: uint, queued: bool, out radiance: float3) -> float4 {
    radiance = float3(0.0f);
    __target_switch {
    case wgsl: return asfloat(scene.temporalShift(p, t));
    default:
        if (queued) {
            if (t == 0u) radiance = scene.loadTemporalRadiance(p);
            return asfloat(scene.temporalShift(p, t));
        }
        let shifted: Shift = temporalShiftAt(scene, p, q, t, radiance);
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
        var radiance: float3 = temporal.radiance;
        if (!unchanged) to_current = roundShift(scene, p, q, 0u, queued, radiance);
        var own: Domain = {};
        let previous_identity: bool = unchanged || (!scene.previousScenes() && r.w > 0.0f
            && scene.storedDomainInitial(p, r.seed, own) && sameDomain(scene.previousDomain(q, r.seed), own));
        var to_previous: float4 = float4(r.f, 1.0f);
        var ignored: float3 = float3(0.0f);
        if (!previous_identity) to_previous = roundShift(scene, p, q, 1u, queued, ignored);
        let p_c: float = resamplingTarget(r.f);
        let p_t: float = resamplingTarget(temporal.f);
        var sel: Selection = emptySelection();
        sel.random_state = stream(stream(hash(scene.frame()), global_invocation_id.x + scene.renderSize().x * global_invocation_id.y), STREAM_SELECT + 1u);
        // Temporal MIS weights, p_t->c = g_previous the previous sample shifted here, p_c->t = g_current
        // m_c = c * p_c / (c * p_c + c_t * p_t->c)
        // m_t = c_t * p_t / (c_t * p_t + c * p_c->t)
        let weights: float2 = float2(r.c * p_c / (r.c * p_c + c_t * resamplingTarget(to_previous.xyz)), c_t * p_t / (c_t * p_t + r.c * resamplingTarget(to_current.xyz)));
        var temp_r: Reservoir = temporal;
        if (!unchanged && scene.previousScenes() && extractBits(temp_r.path, PATH_RC, 2u) == RC_SURFACE) {
            temp_r.radiance = radiance;
            let tk: uint = extractBits(temp_r.path, PATH_K, 5u);
            if (environmentMapped(scene) && tk == extractBits(temp_r.path, PATH_END, 5u)
                && extractBits(temp_r.path, PATH_TYPE, 3u) == END_SKY)
                temp_r.dir = skyDirection(scene, noiseAddress(temp_r.seed, tk));
        }
        offerShifted(sel, r, Shift(r.f, 1.0f), weights.x);
        offerShifted(sel, temp_r, Shift(to_current.xyz, to_current.w), weights.y);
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
        if (!scene.sceneUnchanged() && all(p < int2(scene.renderSize()))) scene.storeTemporalNeighbor(p, pixelNeighbor(scene, p));
    }
    queueShifts<S, true>(scene, p, temporalBins(scene, p), global_invocation_id, local_invocation_index);
}

public func restir_temporal_prepass<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    let p: int2 = int2(global_invocation_id.xy);
    let bins: uint[3] = temporalBins(scene, p);
    for (var t: uint = 0u; t < 2u; t++) if (bins[t] == SHIFT_BINS) scene.storeTemporalShift(p, t, uint4(0u));
    queueShifts<S, false>(scene, p, bins, global_invocation_id, local_invocation_index);
}

public func restir_temporal_shift<S: IScene>(scene: S, workgroup_id: uint3, local_invocation_index: uint) {
    let job: uint = queuedShift(scene, workgroup_id, local_invocation_index);
    if (job != UINT_MAX) {
        let p: int2 = int2(uint2(job, job >> 14u) & uint2(16383u));
        var radiance: float3 = float3(0.0f);
        let shifted: Shift = temporalShiftAt(scene, p, storedNeighbor(scene, p), job >> 28u, radiance);
        scene.storeTemporalShift(p, job >> 28u, uint4(asuint(shifted.f), asuint(shifted.jac)));
        __target_switch {
        case wgsl: break;
        default: if ((job >> 28u) == 0u && scene.previousScenes()) scene.storeTemporalRadiance(p, radiance);
        }
    }
}

public func restir_count<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    queueShifts<S, true>(scene, int2(global_invocation_id.xy), spatialBins(scene, int2(global_invocation_id.xy)), global_invocation_id, local_invocation_index);
}

public func restir_prepass<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_index: uint) {
    let p: int2 = int2(global_invocation_id.xy);
    let bins: uint[3] = spatialBins(scene, p);
    for (var t: uint = 0u; t < 3u; t++) if (bins[t] == SHIFT_BINS) {
        // Its partner's shift; off the image, where no pixel stands for it, p's own
        let q: int2 = partner(scene, p, t);
        let seen: bool = all(q >= int2(0)) && all(q < int2(scene.renderSize()));
        scene.storeShiftData(select(p, q, seen), t, uint4(0u));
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
        if (spatialJob(scene, p, q, job >> 28u, shift_job, true)) shifted = passShift(scene, shift_job.dom, shift_job.r);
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
    for (var t: uint = 0u; t < min(scene.restirNeighbours(), 3u); t++) {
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
    for (var t: uint = 0u; t < min(scene.restirNeighbours(), 3u); t++) {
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
    if (!(all(q >= int2(0)) && all(q < int2(scene.renderSize())))) return 0u;
    let l0: uint4 = scene.reservoirPrevious(q, 0u);
    return select(0u, l0.x, asfloat(l0.z) > 0.0f);
}

public func restir_duplicates<S: IScene>(scene: S, global_invocation_id: uint3, local_invocation_id: uint3, local_invocation_index: uint) {
    let p: int2 = int2(global_invocation_id.xy);
    var own: uint = 0u;
    var count: uint = 0u;
    __target_switch {
    case cpp:
        own = previousSeed(scene, p);
        for (var y: int = -8; y <= 8; y++) for (var x: int = -8; x <= 8; x++)
            count += select(0u, 1u, previousSeed(scene, p + int2(x, y)) == own);
    default:
        let corner: int2 = int2(global_invocation_id.xy - local_invocation_id.xy) - 8;
        for (var i: uint = local_invocation_index; i < 576u; i += 64u)
            duplication_seeds[i] = previousSeed(scene, corner + int2(int(i % 24u), int(i / 24u)));
        GroupMemoryBarrierWithGroupSync();
        own = duplication_seeds[(local_invocation_id.y + 8u) * 24u + local_invocation_id.x + 8u];
        if (own != 0u) for (var y: uint = 0u; y < 17u; y++) for (var x: uint = 0u; x < 17u; x++)
            count += select(0u, 1u, duplication_seeds[(local_invocation_id.y + y) * 24u + local_invocation_id.x + x] == own);
    }
    let score: float = select(0.0f, float(count - 1u) / 288.0f, own != 0u);
    scene.storeDuplication(p, uint4(asuint(score), 0u, 0u, 0u));
}
#endif

#ifdef FK_RESTIR
#ifndef FK_PASS_KERNELS
// A consumer's shadow ray through a varying medium's segment from to to, as the walk tracks it
HOOK_EXPORT(passing, (medium: Medium, material: uint2, origin: float3, direction: float3, from: float, to: float,
    inout state: uint, ray: MediumRay, absorbing: bool, inout glowed: float3), float3, medium, material, origin,
    direction, from, to, state, ray, absorbing, glowed)
// Transmittance only (no glow): factors two overlapping varying media as T_x * T_y
[CudaDeviceExport] public func passing_shadow_hook(medium: Medium, material: uint2, origin: float3, direction: float3,
    from: float, to: float, inout state: uint, ray: MediumRay, absorbing: bool) -> float3 {
    HookScene scene;
    return passing(scene, medium, material, origin, direction, from, to, state, ray, absorbing);
}
// SMS at vertex v, the scene's manifoldCallable on HookScene: CUDA's direct callable runs it;
// manifold_refound_hook: whether it finds a path's light again, its manifoldRefound alike
#define HOOK_CUDA_CPU(N, P, R, DEF, F, ...) [CudaDeviceExport] public func N P -> R { \
    __target_switch { case cuda: case cpp: HookScene scene; return F(scene, __VA_ARGS__); default: return DEF; } }
HOOK_CUDA_CPU(manifold_hook, (v: ManifoldVertex, seed: uint, throughput: float3, spectral_weight: float3), float3,
    float3(0.0f), manifoldSample, v, seed, throughput, spectral_weight)
HOOK_CUDA_CPU(manifold_refound_hook, (trail: ManifoldTrail, light: float3, lit: Hit, seed: uint), bool, false,
    manifoldAgain, trail, light, lit, seed)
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
    var wave: WaveWalk; wave.stop = UINT_MAX; wave.resume = false; wave.suspended = false;
    var seen: float3 = float3(0.0f);
    var run: bool = true;
    // Seeds the selection, and its reservoir where no path is selected
    let pixel_seed: uint = stream(hash(scene.frame()), path);
    if (resume) {
        scene.waveLoad(path, wave.s);
        sel.color = wave.s.color; sel.glow = wave.s.glow; r.seed = wave.s.seed; r.path = wave.s.rpath;
        if (scene.restirUsed()) {
            // A sample's part of one wavelength sums, beside the selection its path of three colours ended with (nextPart)
            sel.sums = scene.dispersionUsed() && extractBits(r.path, PATH_STRATIFIED, 1u) == 1u;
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
        if (partingDue(scene, scene.frame() * scene.samples())) scene.addParting(p, float4(0.0f, 0.0f, 0.0f, 1.0f));
        run = beginPath(scene, p, path, scene.frame() * scene.samples(), dom, scale, r, dom, seen);
        if (!run && !sel.sums) {
            offer(sel, withEnd(r, END_ENV, 0u, seen / scale), seen);
            seen = float3(0.0f);
        }
    }
    // Resumed, a vertex further each, a part begun at a later wave too; to its end in the last
    wave.stop = select(stop, select(wave.s.b + 1u, stop, stop == UINT_MAX), resume);
    wave.resume = resume;
    var next: uint = 0u;
    var told: float3 = float3(0.0f);
    while (run) {
        var ended: Shift;
        // By the hook alone, which a host may bind: through sel the compiler keeps both walks, where only one can run. The
        // later parts of a resampled sample past dispersive glass sum by the walk that resamples (sel.sums), as elsewhere
        if (!scene.restirUsed()) ended = walkPaths<S, false, false, false>(scene, dom, r, false, scale, sel, wave, path);
        else ended = walkPaths<S, false, true, false>(scene, dom, r, false, scale, sel, wave, path);
        if (wave.suspended) {
            // Of resampled paths nextPart alone reads the sum
            wave.s.color = select(float3(0.0f), sel.color, sel.sums || scene.dispersionUsed());
            wave.s.glow = sel.glow; wave.s.seed = r.seed; wave.s.rpath = r.path;
            if (scene.restirUsed()) {
                wave.x.sel_r = waveSample(sel.r); wave.x.sel_f = sel.r.f; wave.x.sel_radiance = sel.r.radiance;
                wave.x.sel_w_sum = sel.w_sum; wave.x.sel_random_state = sel.random_state;
                scene.waveSaveRestir(path, wave.x);
            }
            scene.waveSave(path, wave.s, scene.waveKey(wave.s.hit));
            return;
        }
        if (!scene.dispersionUsed()) break;
        next = nextPart(scene, sel, r, ended.jac, path, scene.frame() * scene.samples(), scene.restirUsed(), told);
        if ((next & PART_NEXT) == 0u) break;
        // Its three colours are the pixel's by now, not kept over the part's traces
        if (next != PART_NEXT) scene.addColor(p, float4(told * scale, 1.0f));
        // The next part of a sample past dispersive glass, suspended at its first vertex as a path is, so that it goes on
        // sorted among the others: walked to its end here, the threads beside it waited
        wave.stop = UINT_MAX; wave.resume = false; wave.suspended = false;
        if (stop != UINT_MAX) wave.stop = 1u;
        scene.currentDomain(p, dom);
        seedDomain(scene, p, r.seed, dom);
    }
    seen += sel.glow / float(scene.samples());
    if (next == PART_TOLD) scene.addParting(p, float4(told, 0.0f));
    else scene.addColor(p, float4(select(seen, seen + sel.color, sel.sums), 1.0f));
    // Its hit the path's own, none once resumed: CUDA, which alone has waves, stores none
    if (!sel.sums) scene.storeReservoirInitial(p, finalize(sel, 1.0f), dom.hit);
    scene.waveSave(path, wave.s, UINT_MAX);
}
HOOK_EXPORT(wave, (path: uint, resume: bool, stop: uint), void, path, resume, stop)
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
#if defined(FK_CPU) && defined(FK_HAIR)
[CudaDeviceExport] public func connectBakedHair_hook(h: float3, a: float3, t: float3, i: float3, o: float3) -> SampleBSDF { return connectBakedHair(HookScene(), h, a, t, i, o); }
[CudaDeviceExport] public func sampleBakedHair_hook(h: float3, a: float3, t: float3, i: float3, s: uint) -> SampleBSDF { return sampleBakedHair(HookScene(), h, a, t, i, s); }
#endif
#endif
