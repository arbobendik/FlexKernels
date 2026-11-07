implementing pathtracer;

#if FK_RESTIR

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
#if FK_RESTIR
public static const uint PATH_K = 5u;
public static const uint PATH_RC = 10u;
#endif
public static const uint PATH_TYPE = 12u;
#if FK_RESTIR
public static const uint PATH_LOBE_PREV = 15u;
public static const uint PATH_LOBE = 18u;
public static const uint PATH_NEE = 21u;
public static const uint PATH_INSIDE = 22u;

// Random streams besides the per vertex ones
public static const uint STREAM_NEE = 64u;
public static const uint STREAM_RR = 128u;
public static const uint STREAM_SELECT = 193u;
// 2^-20, a ray's ends off a face (offFace)
static const float FACE_ROUNDING = 9.5367432e-7f;
public static const uint STREAM_SKY = 256u;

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
}

// Bounds, normal cone (w, cos_theta_o) and power phi of a node's emitters
__target_intrinsic(cuda, "LightNode")
__extern_cpp public struct LightBounds {
    __extern_cpp public float3 low;
    __extern_cpp public float3 high;
    __extern_cpp public float3 w;
    __extern_cpp public float phi;
    __extern_cpp public float cos_theta_o;
};

#if FK_RESTIR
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
}

__extern_cpp public struct Vertex {
    __extern_cpp public bool rough;
    __extern_cpp public uint lobe;
    __extern_cpp public float pdf;
    __extern_cpp public float cos;
    __extern_cpp public bool inside;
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
}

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
    __extern_cpp public float3 color;
    __extern_cpp public uint random_state;
}
#endif


// A struct a function only reads, on CUDA by its address: by value every call copied it into a local of its own, which stays in the
// caller's frame whether or not a scene ever takes that call
#ifdef FK_HELD
#define HELD __constref
#else
#define HELD
#endif
#ifdef FK_RESTIR
#endif

[CudaDeviceExport] public func safeDivide(a: float3, b: float3) -> float3 {
    return select(a / b, float3(0.0f), b == float3(0.0f));
}

// Weighted reservoir sampling (Sec. 6.3): w_sum += w, candidate kept with probability w / w_sum
[CudaDeviceExport] public func offer(inout sel: Selection, candidate: Reservoir, weight: float3) {
    let w: float = rgb_to_greyscale(weight);
    // Reject 0, NaN and infinite weights
    if (!(w > 0.0f && w < 3.0e38f)) {
        return;
    }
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
    let p_hat: float = rgb_to_greyscale(r.f);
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
// importance = phi * cos(theta_p) / max(d^2, |diagonal| / 2) * cos(max(0, theta_i - theta_b)), 1 without normal
[CudaDeviceExport] public func importance(node: LightBounds, p: float3, normal: float3) -> float {
    let center: float3 = (node.low + node.high) * 0.5f;
    let diagonal: float3 = node.high - node.low;
    let wi: float3 = normalize(p - center);
    let d2: float = dot(p - center, p - center);
    let r2: float = dot(diagonal, diagonal) / 4.0f;
    let cos_theta_w: float = abs(dot(node.w, wi));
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
    return max(node.phi * cos_theta_p / max(d2, length(diagonal) / 2.0f)
        * select(cosSubClamped(sine(cos_theta_i), cos_theta_i, sin_theta_b, cos_theta_b), 1.0f, dot(normal, normal) == 0.0f), 0.0f);
}

// Uniform point on the triangle: PDF_area = probability / area, area = |normal| / 2
// PDF = PDF_area * |toward|^2 / |cos| , |cos| = |dot(normal, toward)| / (|normal| * |toward|)
// => PDF = 2 * probability * |toward|^3 / |dot(normal, toward)|
[CudaDeviceExport] public func solidAngle(probability: float, normal: float3, toward: float3) -> float {
    return 2.0f * probability * pow(length(toward), 3.0f) / abs(dot(normal, toward));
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

#if FK_RESTIR
// Ray sphere intersection test.
func raySphere(center: float3, radius: float, ray: Ray, max_len: float) -> float {
    let L: float3 = center - ray.origin;
    let tca: float = dot(L, ray.unit_direction);

    let d2: float = dot(L, L) - tca * tca;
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

// Whether the material is a thin surface transmitting diffusely
func isTranslucent(material: Material) -> bool {
    return rgb_to_greyscale(material.translucent) > 0.0f;
}

// Opaque surfaces face the ray with both normals
func facingRay(surface: Surface, dir: float3) -> Surface {
    let facing: float = facingSign(surface.material.transmission, surface.geometry_n, dir);
    var faced: Surface = surface;
    faced.smooth_n = surface.smooth_n * facing;
    faced.geometry_n = surface.geometry_n * facing;
    return faced;
}

func wrongSide(is_inside: bool, refracted: bool, dir: float3, geometry_n: float3) -> bool {
    return (is_inside == refracted) != (dot(dir, geometry_n) > 0.0f);
}
#endif

#if FK_RESTIR
// The zero Surface
[ForceInline] func emptySurface() -> Surface {
    __target_switch { case wgsl: __intrinsic_asm "Surface()"; default: return Surface(); }
}
#define SCENE_DECL(T, N, P, W, C) public T N P;
#define SCENE_LIST_1(X) \
    /* The ray goes on past left, a triangle or a lamp, which it doesn't meet again: a lamp met twice shines twice */ \
    X(Hit, traverseInstanceBVH, (Ray ray, bool consider_point_lights, float max_len), \
        "traverseInstanceBVH($0, $1, $2)", "fcptTraverseInstanceBVH($0, $1, $2)") \
    X(bool, shadowTraverseInstanceBVH, (Ray ray, float l, bool two_sided), "shadowTraverseInstanceBVH($0, $1, $2)", \
        "fcptShadowTraverseInstanceBVH($0, $1, $2)") \
    X(Surface, surfaceAt, (Hit hit, float3 origin, uint init_random_state), "surfaceAt($0, $1, $2)", \
        "fcptSurfaceAt($0, $1, $2)") \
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
    X(float3, calculatePointLightContrib, (uint index), "calculatePointLightContrib($0)", \
        "fcptCalculatePointLightContrib($0)") \
    X(float3, env_map_sample, (float3 dir), "env_map_sample($0)", "fcptEnvMapSample($0)") \
    X(float4, environmentCdf, (uint2 cell), "textureLoad(environment_cdf, $0, 0)", "fcptEnvironmentCdf($0)") \
    X(uint2, environmentCdfSize, (), "textureDimensions(environment_cdf)", "fcptEnvironmentCdfSize()") \
    X(uint2, environmentMapSize, (), "uniforms_uint.environment_map_size", "fcptEnvironmentMapSize()") \
    X(float3, ambient, (), "uniforms_float.ambient", "fcptAmbient()") \
    X(uint, maxBounces, (), "uniforms_uint.max_bounces", "fcptMaxBounces()")
public interface IScene {
    SCENE_LIST_1(SCENE_DECL)
}
#endif

#if FK_RESTIR
#define SCENE_HOOK(T, N, P, W, C) __target_intrinsic(wgsl, W) __target_intrinsic(cuda, C) public T N P;
public struct HookScene : IScene {
    SCENE_LIST_1(SCENE_HOOK)
}
#endif

#if FK_RESTIR
[ForceInline] uint select(uint f, uint t, bool cond) { return select(cond, t, f); }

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

// Shadow test toward a light sample, to its end, off any face there
func occluded<S: IScene>(scene: S, origin: float3, smooth_n: float3, geometry_offset: float, light_dir: float3) -> bool {
    let unit_light_dir: float3 = normalize(light_dir);
    // Compute quick exit criterion to potentially skip expensive shadow test
    if (dot(smooth_n, unit_light_dir) < 0.0f) {
        return true;
    }
    // Apply geometry offset
    let offset_target: float3 = origin + geometry_offset * smooth_n;
    let light_ray: Ray = Ray(offset_target, unit_light_dir);
    return scene.shadowTraverseInstanceBVH(light_ray, length(light_dir), true);
}

// Light sampling: a light picked by the light tree, P(light) the product of child shares down to it
// Triangle: uniform point, PDF = solidAngle(P(light))
// Sphere: uniform in its cone, PDF = P(light) * sphereDensity
// radiance = L * T / PDF; sided: light all around, origin lifted to the light's side of the face
func sampleLightTree<S: IScene>(scene: S, origin: float3, smooth_n: float3, geometry_n: float3, geometry_offset: float, sided: bool, init_random_state: uint) -> TreeSample {
    let random_pick: Random = pcg(init_random_state);
    let random_side: Random = pcg(random_pick.state);
    let random_along: Random = pcg(random_side.state);
    var sample: TreeSample = TreeSample(float3(0.0f), float3(0.0f), 0.0f, random_along.state);
    let normal: float3 = select(smooth_n, float3(0.0f), sided);
    var lift_n: float3 = smooth_n;
    var start: float3 = origin + geometry_offset * lift_n;
    var pick: float = random_pick.value;
    var probability: float = 1.0f;
    var n: uint = 0u;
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
    let leaf: uint4 = scene.lightNode(n);
    var shadow: float3;
    if (leaf.x == 2u) {
        let light: Light = scene.light(leaf.y);
        // A sphere, which the face's plane may cut, drawn from the unlifted point and lifted to the side drawn
        if (sided) {
            lift_n = smooth_n * sign(dot(geometry_n, light.position - origin));
            start = origin + select(geometry_offset, 0.0f, light.variance > 0.0f) * lift_n;
        }
        if (light.variance == 0.0f) {
            // Delta light at the center: radiance / PDF = I / (d^2 * P(light))
            sample.dir = normalize(light.position - start);
            shadow = sample.dir * shadowLength(light.position - start);
            sample.radiance = light.color * light.intensity / (dot(light.position - start, light.position - start) * probability);
        } else {
            sample.dir = sampleSphere(light.position, light.variance, start, random_side.value, random_along.value);
            sample.density = probability * sphereDensity(light.position, light.variance, start);
            sample.radiance = pointLightRadiance(light.color, light.intensity, light.variance) / sample.density;
            shadow = sample.dir * raySphere(light.position, light.variance, Ray(start, sample.dir), POW32);
            // Into the lamp, which blocks nothing, by the rounding: a wall touching it lies before the end
            shadow *= 1.0f + FACE_ROUNDING;
            if (sided) lift_n = smooth_n * sign(dot(geometry_n, sample.dir));
        }
    } else {
        let triangle_index: uint = scene.triangleOffset(leaf.y) + leaf.z;
        let t: float3x3 = scene.worldTriangle(leaf.y, triangle_index);
        // Uniform point on the triangle: (1 - sqrt(u), sqrt(u) * (1 - v), sqrt(u) * v)
        let side: float = sqrt(random_side.value);
        let uv: float2 = float2(side * (1.0f - random_along.value), side * random_along.value);
        let point: float3 = mul(float3(1.0f - side, uv), t);
        if (sided) {
            lift_n = smooth_n * sign(dot(geometry_n, point - origin));
            start = origin + geometry_offset * lift_n;
        } else if (!(dot(smooth_n, point - origin) > 0.0f)) {
            return sample;
        }
        let surface: Surface = scene.surfaceAt(Hit(uv, leaf.y, triangle_index, 0u, 0.0f), point, random_along.state);
        sample.random_state = surface.random_state;
        sample.dir = normalize(point - start);
        sample.density = solidAngle(probability, cross(t[1] - t[0], t[2] - t[0]), point - start);
        sample.radiance = select(surface.material.emissive * max(sign(dot(- sample.dir, surface.smooth_n)), 0.0f), float3(0.0f), surface.skip) / sample.density;
        let face: float3 = cross(t[1] - t[0], t[2] - t[0]);
        shadow = offFace(point, normalize(face) * sign(dot(face, start - point)), largest(t) + length(point - start)) - start;
    }
    if (occluded(scene, origin, lift_n, geometry_offset, shadow)) {
        sample.radiance = float3(0.0f);
    }
    return sample;
}

// PDF = solidAngle(P(light)) or P(light) * sphereDensity, P(light) the product of child shares down the trail
// of slot j; with no smooth_n, all around
func lightPdf<S: IScene>(scene: S, origin: float3, smooth_n: float3, start: float3, j: uint, light_point: float3) -> float {
    let trail_texel: uint4 = scene.lightTrail(j);
    var trail: uint2 = trail_texel.xy;
    var probability: float = 1.0f;
    var n: uint = 0u;
    while (scene.lightNode(n).x == 0u) {
        let second: uint = scene.lightSecond(n);
        probability *= childShare(scene.lightBounds(n + 1u), scene.lightBounds(second), origin, smooth_n, trail.x & 1u);
        n = select(n + 1u, second, (trail.x & 1u) == 1u);
        trail = uint2((trail.x >> 1u) | (trail.y << 31u), trail.y >> 1u);
    }
    if (!scene.slotLeaf(n, j, trail_texel) || !(importance(scene.lightBounds(n), origin, smooth_n) > 0.0f) || (dot(smooth_n, smooth_n) > 0.0f && !(dot(smooth_n, light_point - origin) > 0.0f))) {
        return 0.0f;
    }
    let leaf: uint4 = scene.lightNode(n);
    if (leaf.x == 2u) {
        let light: Light = scene.light(leaf.y);
        return probability * sphereDensity(light.position, light.variance, start);
    }
    let t: float3x3 = scene.worldTriangle(leaf.y, scene.triangleOffset(leaf.y) + leaf.z);
    return solidAngle(probability, cross(t[1] - t[0], t[2] - t[0]), light_point - start);
}

// radiance = L / PDF_light
// Per lobe: w_power = PDF_light^2 / (PDF_light^2 + PDF_lobe^2)
// => throughput * PDF_lobe / PDF_light * w_power = throughput * PDF_lobe / (PDF_light * (1 + (PDF_lobe / PDF_light)^2))
// Delta lights or no competing BSDF sample: w_power = 1
func lightBSDF(in_dir: float3, light: TreeSample, smooth_n: float3, geometry_n: float3, material: Material, eta_i: float, eta_o: float, competing: bool, random_state: uint) -> float3 {
    let refracted: bool = dot(geometry_n, - in_dir) * dot(geometry_n, light.dir) <= 0.0f;
    var throughputs: float3[4];
    var pdfs: float[4];
    let f: float3 = BSDF(in_dir, light.dir, smooth_n, material, eta_i, eta_o, refracted, random_state, throughputs,
        pdfs);
    if (!competing || light.density == 0.0f) {
        return f * light.radiance;
    }
    var weighted: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 4u; i++) {
        if (pdfs[i] > 0.0f) {
            let ratio: float = pdfs[i] / light.density;
            weighted += throughputs[i] * pdfs[i] / (light.density * (1.0f + ratio * ratio));
        }
    }
    return weighted * light.radiance * light.density;
}

// Power heuristic of BSDF sampling at the vertex the ray left against light sampling of the point met
func emissionWeight<S: IScene>(scene: S, vertex: NEEVertex, hit: Hit, light_point: float3) -> float {
    if (vertex.none) {
        return 1.0f;
    }
    return powerHeuristic(vertex.pdf, lightPdf(scene, vertex.origin, vertex.smooth_n, vertex.start, scene.lightSlot(hit), light_point));
}
#endif

#if FK_RESTIR
func environmentMapped<S: IScene>(scene: S) -> bool {
    return scene.environmentMapSize().x > 1u && scene.environmentMapSize().y > 1u;
}

// p = p(row) * p(column | row), PDF_st = p * size.x * size.y
// dw = 2 * PI^2 * sin(theta) ds dt, sin(theta) = length(dir.xz)
// => PDF = p * size.x * size.y / (2 * PI^2 * sin(theta))
func environmentPdf<S: IScene>(scene: S, dir: float3) -> float {
    let size: uint2 = scene.environmentCdfSize() - uint2(1u, 0u);
    // Same coordinates as env_map_sample
    let st: float2 = float2(atan2(- dir.z, - dir.x) / (2.0f * PI) + 0.5f, acos(clamp(dir.y, -1.0f, 1.0f)) / PI);
    let cell: uint2 = min(uint2(st * float2(size)), size - 1u);
    let p: float = scene.environmentCdf(cell).y * scene.environmentCdf(uint2(size.x, cell.y)).y;
    return p * float(size.x * size.y) / (2.0f * PI * PI * length(dir.xz));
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

func skyRadiance<S: IScene>(scene: S, origin: float3, HELD surface: Surface, is_inside: bool, dir: float3) -> float3 {
    let inside: bool = is_inside != wrongSide(is_inside, false, dir, surface.geometry_n);
    let ray: Ray = Ray(origin + surface.geometry_offset * select(surface.smooth_n, - surface.smooth_n, inside), dir);
    return select(scene.env_map_sample(dir), float3(0.0f), scene.shadowTraverseInstanceBVH(ray, POW32, true));
}

func sampleSky<S: IScene>(scene: S, HELD ray: Ray, HELD surface: Surface, eta: float2, is_inside: bool, init_random_state: uint, lobe_state: uint) -> SkySample {
    let size: uint2 = scene.environmentCdfSize() - uint2(1u, 0u);
    let random_0: Random = pcg(init_random_state);
    let random_1: Random = pcg(random_0.state);
    let random_2: Random = pcg(random_1.state);
    let random_3: Random = pcg(random_2.state);
    let row: uint = searchCDF(scene, uint2(size.x, 0u), uint2(0u, 1u), size.y, random_0.value);
    let column: uint = searchCDF(scene, uint2(0u, row), uint2(1u, 0u), size.x, random_1.value);
    let angles: float2 = (float2(float(column), float(row)) + float2(random_2.value, random_3.value)) / float2(size) * float2(2.0f * PI, PI);
    let dir: float3 = float3(sin(angles.y) * cos(angles.x), cos(angles.y), sin(angles.y) * sin(angles.x));
    let pdf: float = environmentPdf(scene, dir);
    let f: float3 = skyBSDF(ray.unit_direction, dir, surface, eta, is_inside, pdf, lobe_state);
    if (!(pdf > 0.0f) || all(f == float3(0.0f))) {
        return SkySample(dir, float3(0.0f), float3(0.0f), random_3.state);
    }
    let radiance: float3 = skyRadiance(scene, ray.origin, surface, is_inside, dir);
    return SkySample(dir, radiance, f * radiance, random_3.state);
}

// Per lobe against the BSDF sampled escape of PDF pdf: w_balance = pdf / (pdf + PDF_lobe)
// => throughput * PDF_lobe / pdf * w_balance = throughput * PDF_lobe / (PDF_lobe + pdf)
// Each lobe reached toward dir by its term in terms, their sum returned
func skyLobes(in_dir: float3, dir: float3, surface: Surface, eta: float2, is_inside: bool, pdf: float,
    random_state: uint, out terms: float3[4], out pdfs: float[4]) -> float3 {
    let refracted: bool = wrongSide(is_inside, false, dir, surface.geometry_n);
    BSDF(in_dir, dir, surface.smooth_n, surface.material, eta.x, eta.y, refracted, random_state, terms, pdfs);
    var f: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 4u; i++) {
        if (pdfs[i] > 0.0f) {
            terms[i] = terms[i] * pdfs[i] / (pdfs[i] + pdf);
            f += terms[i];
        }
    }
    return f;
}

// skyLobes' sum
func skyBSDF(in_dir: float3, dir: float3, surface: Surface, eta: float2, is_inside: bool, pdf: float, random_state: uint) -> float3 {
    var terms: float3[4];
    var pdfs: float[4];
    return skyLobes(in_dir, dir, surface, eta, is_inside, pdf, random_state, terms, pdfs);
}

// w = PDF_lobe / (PDF_lobe + PDF_env), 1 for delta lobes and without environment sampling
func escapeWeight<S: IScene>(scene: S, pdf: float, dir: float3) -> float {
    if (pdf <= 0.0f || !environmentMapped(scene)) {
        return 1.0f;
    }
    return pdf / (pdf + environmentPdf(scene, dir));
}

func environment<S: IScene>(scene: S, dir: float3) -> float3 {
    if (all(scene.environmentMapSize() > 1u)) {
        return scene.env_map_sample(dir);
    }
    // If no environment map is present, use ambient color
    return scene.ambient();
}
#endif
