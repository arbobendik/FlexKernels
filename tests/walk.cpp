#include <stdio.h>
#include <math.h>
#include <string.h>
#include <tuple>
#include <vector>
#include <string>
#include <initializer_list>
#include <time.h>
#include <algorithm>
#include <random>
#include "pathtracer.cpp"
#include "terms.h"

using V = Vector<float, 3>;
static const V ZERO(0, 0, 0), ONE(1, 1, 1);
static float dotv(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static V scaled(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }
static V crossv(V a, V b) { return V(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x); }
static V normv(V a) { return scaled(a, 1.0f / sqrtf(dotv(a, a))); }
struct Tri { V p[3], n[3]; }; static const uint32_t MESH_INST = 1000u;
static std::vector<Tri> mesh; static V mesh_lo, mesh_hi; static Material mesh_mat; static Medium mesh_vol;
static bool mesh_encloses = false, manifold_on = false, subsurface = false, host_skip = false;
static long host_skip_checks = 0, host_skip_drops = 0;
static bool mesh_mirrored = false;  // The mesh's faces against its corners' order, as an object's mirrored by its transform
static bool mesh_halved = false;  // The mesh of IOR 1.2 where its first corner lies at x < 0, a material of its own
static bool mesh_tinted = false;  // The mesh coloured by exp(-length) of the ray arriving, by half of that from behind
static uint32_t mesh_light = 0xFFFFFFFFu;  // The mesh's triangle glowing by 5, the light tree's one light
static bool tree_empty = false;  // Or in no leaf of the tree, which draws none
static int kind_glowing = -1;  // The sphere that glows by the ray meeting it: 1 a camera's, 0.5 a diffuse, else 0
struct Shape { V center; float radius; bool inward; Material material; float coverage; bool encloses;
    Medium volume; bool hidden = false; bool hair = false; float tilt = 0; V axis = V(0, 0, 1); float cap = -2;
    bool unshadowed = false; float opens = 0;  // Hidden from shadow rays alone; clear to rays longer than opens
    uint32_t veiled = 0; uint32_t fills = 0xFFFFFFFFu; bool alone = false; };  // Hidden from diffuse (bit 0), glossy, transmitted and a medium's rays
static float covers(const Shape& s, float length) { return s.opens > 0 ? !(length > s.opens) : s.coverage; }
static std::vector<Shape> scene;
static const Hit NO_HIT = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, 0};
static Medium camera_fog = {ZERO, ZERO};
// The fog's emission per unit length
static V fog_glow = ZERO;
static float handed_distance;
static V segment_start;
static bool checking = false;
// Transparent passes told from bounces: the depth hooks then hand them in the bits from 16 on. A camera's rays past one
// see half of what glows and of what a lamp lights and, where the world is not asked per lobe, what the sky's shadow rays
// let through halved; asked at a camera ray's hit, the walk hands surfaceAtPath the camera as its origin
static bool passes_seen = false, passes_halve = false,
    lobes_alike = false;  // A world asked per lobe the same to each
static bool volpass_mode = false, volpass_fast = false;
static int volpass_surface_calls = 0;
static int camera_hits = 0, camera_misfits = 0;
static float halved(uint32_t depth) { return passes_halve && depth >> 16 ? 0.5f : 1.0f; }
V HookScene_hitPosition_0(Hit hit);
static int segments = 0, misfits = 0;
// The mesh's geometry offset, and SMS's shadow rays that leave it, those not ending at the lamp's point apart
static float mesh_lift = 0, shape_lift = 1e-4f;
static int aimed = 0, strayed = 0;
// Within SMS, its rays off a surface that met the mesh's face they start on again, past any start at 0
static bool chained = false;
static long own_faces = 0;
static Material lambert(float albedo, float emits) {
    return Material{scaled(ONE, albedo), scaled(ONE, emits), 1, 0, 0, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
static Material dielectric(float ior) {
    return Material{ONE, ZERO, 0, 0, 1, ior, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}

// Closures as Cycles mixes them: the first sphere a mix of closure_count of these, weighted, where closure_count >= 2
static Material closure_mats[2]; static float closure_weights[2]; static uint32_t closure_count = 0;
static Material closureMaterial(uint32_t offset, uint32_t k) { return closure_mats[offset + k]; }
static float closureWeight(uint32_t offset, uint32_t k) { return closure_weights[offset + k]; }

static Hit last_shaded = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, 0};
static int skips = 0, skip_misfits = 0, own_skips = 0;
static V last_point;
static float last_ior = 1;
// Rays leaving the face last shaded, not along it, and those starting on its side away from their direction
static bool sides_checked = false;
static int sides = 0, side_misfits = 0;
// A lamp of this radius and radiance no light sample picks, which rays pass, shadow rays without meeting it
static float lamp_radius = 0, lamp_glow = 0;
static const V LAMP(3, 0, 0);
static V lamp_pos = LAMP;
static bool lamp_soft = false;  // Or a soft one, a disk facing where the ray was last bent
static uint32_t lamp_veiled = 0;  // The kinds of rays it is hidden from
static bool lamp_sampled = false;  // Light samples pick it
// Every ray but the camera's goes past all to the sky: one meeting with a surface
static bool met_once = false;
// Objects hidden from kinds of rays; within a hook's shadow ray, a kind's, or past all but those hidden from it
static bool veils = false, veils_alone = false; static uint32_t shadow_kind = 30;
bool fcptVeiledUsed() { return veils; }
static float bumps = 0;  // The angle a normal map leans every normal by, to +x or away from it by chance
static bool flattened = false;  // As before the groove: walk-cpu bumps before
static bool map_grooved = false;  // Whether a mesh's mapped normal paints a relief, too
bool fcptReliefUsed() { return (bumps != 0 || map_grooved) && !flattened; }
// Shapes that shadow rays pass by: a light past one is its light sample's alone to the kinds of rays that meet it, past its
// own glow the paths'; and all to a lamp casting none
static bool shadowless = false, lamp_unshadowed = false;
bool fcptShadowlessUsed() { return shadowless; }
uint32_t HookScene_passingKind_0(Hit) { return 30; }
uint32_t HookScene_shadowless_0(Hit hit, Hit light) {
    if (!shadowless || hit.instance_index == MESH_INST) return 0;
    const Shape& s = scene[hit.instance_index];
    if (!s.unshadowed && !(lamp_unshadowed && light.is_point_light)) return 0;
    return !light.is_point_light && light.instance_index == hit.instance_index && s.material.emissive.x > 0 ? 16 : 15 & ~s.veiled;
}
Hit HookScene_traverseInstanceBVH_0(Ray ray, bool lamps, float max_len, bool surface, Hit left, bool viewed,
    uint32_t kind = 30, float gone = 0) {
    if (met_once) return NO_HIT;
    const bool coplanar_probe = !lamps && !surface && max_len <= 1.01e-4f;
    if (sides_checked && !coplanar_probe && last_shaded.instance_index != 0xFFFFFFFFu) {
        const Shape& s = scene[last_shaded.instance_index];
        const V o = ray.origin - s.center;
        const float above = sqrtf(dotv(o, o)) - s.radius, cos_o = dotv(ray.unit_direction, o) / sqrtf(dotv(o, o));
        if (fabsf(above) > 1e-5f * s.radius && fabsf(above) < 1e-3f * s.radius && fabsf(cos_o) > 1e-3f)
            sides++, side_misfits += (above > 0) != (cos_o > 0);
    }
    if (!coplanar_probe && left.instance_index != 0xFFFFFFFFu && !left.is_point_light && !manifold_on)
        skips++, skip_misfits += left.instance_index != last_shaded.instance_index
            || left.distance != last_shaded.distance
            || ray.origin.x != last_point.x || ray.origin.y != last_point.y || ray.origin.z != last_point.z
            || last_ior != 1;
    own_skips += !coplanar_probe && left.instance_index != 0xFFFFFFFFu && !surface;
    Hit hit = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, max_len};
    const float near = surface ? 1e-4f : 0.0f;
    for (unsigned i = 0; i < scene.size(); i++) {
        if (viewed && scene[i].hidden) continue;
        if (kind < 24 && (scene[i].veiled >> kind / 6 & 1) != veils_alone) continue;
        // In double: |oc|^2 of a radius 1000 sphere loses a 1e-4 offset in float
        const double ox = double(ray.origin.x) - scene[i].center.x, oy = double(ray.origin.y) - scene[i].center.y,
            oz = double(ray.origin.z) - scene[i].center.z, r = scene[i].radius;
        const double b = ox * ray.unit_direction.x + oy * ray.unit_direction.y + oz * ray.unit_direction.z,
            c = (ox * ox + oy * oy + oz * oz) - r * r;
        if (b * b - c < 0) continue;
        const bool own = left.instance_index == i;
        const double s = sqrt(b * b - c);
        for (const float t : {float(-b - s), float(-b + s)}) {
            const V on = ray.origin + scaled(ray.unit_direction, t) - scene[i].center;
            if (!(t > near) || (own && !(t > 1e-4f * scene[i].radius))
                || dotv(on, scene[i].axis) < scene[i].cap * scene[i].radius) continue;
            // The point's polar and azimuthal angles about the center as its uv
            if (t < hit.distance) hit.instance_index = i, hit.distance = t,
                hit.uv = Vector<float, 2>(acosf(fmaxf(-1, fminf(1, on.z / scene[i].radius))), atan2f(on.y, on.x));
            break;
        }
    }
    if (lamps && lamp_radius > 0 && !(kind < 24 && lamp_veiled >> kind / 6 & 1) && !left.is_point_light) {  // The one lamp, left out where the ray goes on past it
        const V to = lamp_pos - ray.origin, faced = to + scaled(ray.unit_direction, gone);
        const float t = lamp_soft ? dotv(to, faced) / dotv(ray.unit_direction, faced)
            : raySphere_0(lamp_pos, lamp_radius, &ray, hit.distance);
        const V on = scaled(ray.unit_direction, t) - to;
        if (!lamp_soft || t > 0 && dotv(on, on) <= lamp_radius * lamp_radius)
        if (t < hit.distance) hit = {Vector<float, 2>(0, 0), 1000000u, 0, 1, t};
    }
    if (!mesh.empty()) {
        float tmin = near, tmax = hit.distance;
        for (int a = 0; a < 3; a++) {
            const float inv = 1.0f / ray.unit_direction[a], t0 = (mesh_lo[a] - ray.origin[a]) * inv, t1 = (mesh_hi[a] - ray.origin[a]) * inv;
            tmin = fmaxf(tmin, fminf(t0, t1)); tmax = fminf(tmax, fmaxf(t0, t1));
        }
        if (host_skip && surface && left.instance_index == MESH_INST) { host_skip_checks++; host_skip_drops += !(left.distance >= 1e-4f); }
        if (tmin <= tmax) for (uint32_t i = 0; i < mesh.size(); i++) {
            if (left.instance_index == MESH_INST && left.triangle_index == i && (!host_skip || !surface || left.distance >= 1e-4f)) continue;
            const Tri& tr = mesh[i]; const V e1 = tr.p[1] - tr.p[0], e2 = tr.p[2] - tr.p[0], h = crossv(ray.unit_direction, e2);
            const float det = dotv(e1, h); if (fabsf(det) < 1e-12f) continue;
            const float inv = 1.0f / det; const V s = ray.origin - tr.p[0]; const float u = inv * dotv(s, h);
            if (u < -1e-6f || u > 1.0f + 1e-6f) continue;
            const V q = crossv(s, e1); const float v = inv * dotv(ray.unit_direction, q);
            if (v < -1e-6f || u + v > 1.0f + 1e-6f) continue;
            const float t = inv * dotv(e2, q);
            own_faces += chained && surface && t > 0 && t < 1e-6f;
            if (t > near && t < hit.distance) hit = {Vector<float, 2>(fmaxf(0, u), fmaxf(0, v)), MESH_INST, i, 0, t};
        }
    }
    return hit;
}
// A mesh's normal mapped as a host maps it, the same to its paths and to SMS: tilted along x by map_amp sin(map_freq x),
// by map_tilt and by map_len per unit of the length of the segment arriving past 1, as a bump's step grows; none at
// map_amp 0
static float map_amp = 0, map_freq = 0, map_tilt = 0, map_len = 0; static bool map_flat = false;  // Flat where it would lean to +x
bool fcptManifoldNormalUsed() { return true; }
static V mappedRaw(V p, float length) {
    return V(-map_amp * (map_flat ? fmaxf(sinf(map_freq * p.x), 0) : sinf(map_freq * p.x)) - map_tilt - map_len * (length - 1), 0, 1);
}
Matrix<float, 4, 4> HookScene_manifoldNormal_0(Hit hit, float length) {
    if (map_amp == 0 || hit.instance_index != MESH_INST) return Matrix<float, 4, 4>(0.0f);
    const Tri& tr = mesh[hit.triangle_index];
    const V e1 = tr.p[1] - tr.p[0], e2 = tr.p[2] - tr.p[0], p = tr.p[0] + scaled(e1, hit.uv.x) + scaled(e2, hit.uv.y);
    const float inv = 1 / sqrtf(dotv(mappedRaw(p, length), mappedRaw(p, length)));
    const float face = e1.x * e2.y - e1.y * e2.x < 0 ? -1 : 1;  // On the side the triangle faces
    const V n = scaled(mappedRaw(p, length), face * inv);
    const auto d = [&](V raw) { return scaled(raw - scaled(n, dotv(n, raw)), face * inv); };  // Of the unit normal
    const V dx = d(V(map_flat && sinf(map_freq * p.x) <= 0 ? 0 : -map_amp * map_freq * cosf(map_freq * p.x), 0, 0)), dl = d(V(-map_len, 0, 0));
    return Matrix<float, 4, 4>(n.x, n.y, n.z, 0, dx.x * e1.x, dx.y * e1.x, dx.z * e1.x, 0, dx.x * e2.x,
        dx.y * e2.x, dx.z * e2.x, 0, dl.x, dl.y, dl.z, 0);
}
static V handed_direction;
static int shaded_misfits = 0;
static bool unit_normals = true, trace_lobes = false;
static uint32_t hit_lobes[3], sky_lobes, lamp_lobes;
Surface HookScene_surfaceAtPath_0(Hit hit, V origin, uint32_t state, float, uint32_t depth, uint32_t lobe, V dir,
    Vector<float, 2>) {
    if (hit.instance_index == MESH_INST) {
        const Tri& tr = mesh[hit.triangle_index];
        const V ng = scaled(normv(crossv(tr.p[1] - tr.p[0], tr.p[2] - tr.p[0])), mesh_mirrored ? -1 : 1);
        const Vector<float, 4> mapped = HookScene_manifoldNormal_0(hit, hit.distance).rows[0];
        const V even = normv(tr.n[0] + scaled(tr.n[1] - tr.n[0], hit.uv.x) + scaled(tr.n[2] - tr.n[0], hit.uv.y)), ns = map_amp != 0 ? V(mapped.x, mapped.y, mapped.z) : even;
        Surface surface = {ns, ng, mesh_lift, mesh_mat, false, state, 1.0f, mesh_encloses, mesh_vol, 0xFFFFFFFFu};
        if (map_grooved && !(ns.x == even.x && ns.y == even.y && ns.z == even.z)) surface.relief_n = even;  // As a host's, none where flat
        if (mesh_halved && tr.p[0].x < 0) surface.material.ior = 1.2f;
        if (mesh_tinted) surface.material.albedo = scaled(ONE, expf(-hit.distance) * (dotv(dir, ng) > 0 ? 0.5f : 1.0f));
        if (hit.triangle_index == mesh_light) surface.material.emissive = scaled(ONE, 5);
        return surface;
    }
    if (passes_seen) {
        const V off = origin - segment_start;
        if ((depth & 65535) == 0) camera_hits++, camera_misfits += dotv(off, off) > 1e-12f;
    }
    if (passes_seen || lobes_alike) origin = HookScene_hitPosition_0(hit);  // Alike in the row, whatever the walk hands
    last_shaded = hit, last_point = origin, last_ior = scene[hit.instance_index].material.ior;
    shaded_misfits += depth == 0 && camera_fog.extinction.x == 0
        && (dir.x != handed_direction.x || dir.y != handed_direction.y || dir.z != handed_direction.z);
    const Shape& s = scene[hit.instance_index];
    V n = scaled(origin - s.center, (s.inward ? -1 : 1) / s.radius);
    // Of unit length off the sphere too, as FK asks of its host: a longer one scales the directions sampled about it,
    // which the intersections take for unit, and paths drift off the spheres bounce by bounce; main's digests keep the
    // radius's
    if (unit_normals) n = scaled(n, 1 / sqrtf(dotv(n, n)));
    // Smooth normal tilted toward +x by tilt
    const V x = V(1, 0, 0) - scaled(n, n.x);
    const V smooth = s.tilt == 0 ? n : scaled(n, cosf(s.tilt)) + scaled(x, sinf(s.tilt) / sqrtf(dotv(x, x)));
    Surface surface = {smooth, n, shape_lift, s.material, false, state, covers(s, hit.distance), s.encloses, s.volume, s.fills};
    surface.alone = s.alone;
    if (volpass_mode && s.fills != 0xFFFFFFFFu && s.coverage == 0.0f) volpass_surface_calls++;
    if (bumps) {
        const float to = pcg(hash(state ^ 0x5bd1e995u)).value < 0.5f ? bumps : -bumps;
        const V aside = V(1, 0, 0) - scaled(smooth, smooth.x);
        surface.smooth_n = scaled(smooth, cosf(to)) + scaled(aside, sinf(to) / sqrtf(dotv(aside, aside))), surface.relief_n = smooth;
    }
    if (s.hair) surface.hair = V(0, 0, 1), surface.geometry_offset = 0;
    if (trace_lobes && depth == 1) hit_lobes[hit.instance_index < 3 ? hit.instance_index : 2] |= 1u << (lobe & 15u);
    if (int(hit.instance_index) == kind_glowing)
        surface.material.emissive = scaled(ONE, lobe == 3 ? 1 : lobe == 0 ? 0.5f : 0);
    if (passes_halve) surface.material.emissive = scaled(surface.material.emissive, halved(depth));
    if (hit.instance_index == 0) surface.closure_offset = 0, surface.closure_count = closure_count;
    return surface;
}
Surface sceneSurfaceAt(Hit hit, V origin, uint32_t state) {
    return HookScene_surfaceAtPath_0(hit, origin, state, 0, 1, 0, ZERO, Vector<float, 2>(-1, -1));
}
Surface HookScene_manifoldSurfaceAt_0(Hit hit, V origin, uint32_t state, V dir, float length) {
    hit.distance = length;
    return HookScene_surfaceAtPath_0(hit, origin, state, 0, 1, 0, dir, Vector<float, 2>(-1, -1));
}
// Hair as an isotropic fiber: f = albedo * tint / (4 * PI), PDF = 1 / (4 * PI)
static int hair_connects = 0, light_connects = 0;
static bool hair_sampling = false;
SampleBSDF HookScene_connectHair_0(V, V albedo, V tint, V in_dir, V out_dir) {
    hair_connects++, light_connects += !hair_sampling;
    return SampleBSDF{out_dir, V(albedo.x * tint.x, albedo.y * tint.y, albedo.z * tint.z), 0, false,
        dotv(out_dir, in_dir) > 0 ? 1u : 2u, 0.25f / 3.14159265f};
}
SampleBSDF HookScene_sampleHair_0(V hair, V albedo, V tint, V in_dir, uint32_t state) {
    const Random u = pcg(state), v = pcg(u.state);
    const float z = 1 - 2 * u.value, r = sqrtf(fmaxf(0, 1 - z * z)), phi = 6.2831853f * v.value;
    hair_sampling = true;
    SampleBSDF sampled = HookScene_connectHair_0(hair, albedo, tint, in_dir, V(r * cosf(phi), r * sinf(phi), z));
    hair_sampling = false;
    sampled.random_state = v.state;
    return sampled;
}
// Sun: irradiance 1 along -x, a delta light 1e4 along +x of intensity 1e8
static bool sun = false; static const V SUN(1e4f, 0, 0); static V sun_pos = SUN; static float sun_intensity = 1e8f;
static bool delta_custom = false;
static V delta_spot_axis(0, 0, -1), delta_custom_rgb(0, 0, 0);
static float delta_spot_cos = -1.0f;
static long delta_lsa_calls = 0, delta_lsa_bad = 0;
Surface HookScene_lightSurfaceAt_0(Hit hit, V point, uint32_t state, V dir, uint32_t, float length) {
    if (delta_custom) {
        delta_lsa_calls++;
        const float dlen = sqrtf(dotv(dir, dir)), poff = sqrtf(dotv(point - lamp_pos, point - lamp_pos));
        delta_lsa_bad += !hit.is_point_light || fabsf(dlen - 1.0f) > 1e-4f || !(length > 0)
            || (lamp_radius == 0 && poff > 1e-5f);
        Surface lamp = {};
        if (dotv(scaled(dir, -1), delta_spot_axis) >= delta_spot_cos) lamp.material.emissive = delta_custom_rgb;
        return lamp;
    }
    if (lamp_sampled) {
        Surface lamp = {};
        lamp.material.emissive = scaled(ONE, lamp_glow);
        return lamp;
    }
    if (hit.is_point_light) {
        Surface lamp = {};
        lamp.material.emissive = scaled(ONE, sun_intensity);
        return lamp;
    }
    return sceneSurfaceAt(hit, point, state);
}
static int light_reads = 0;
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) {
    if (mesh_light != 0xFFFFFFFFu) return Vector<uint32_t, 4>(1, MESH_INST, mesh_light, 0);
    return light_reads++, Vector<uint32_t, 4>(sun || lamp_sampled ? 2 : 1, lamp_sampled ? 1000000u : 0, 0, lamp_soft ? 3 : 0);
}
LightBounds HookScene_lightBounds_0(uint32_t) {
    if (mesh_light != 0xFFFFFFFFu) return LightBounds{mesh_lo, mesh_hi, V(0, 0, 1), tree_empty ? 0.0f : 1.0f, -1};
    return lamp_sampled ? LightBounds{lamp_pos, lamp_pos, V(1, 0, 0), 1, -1}
        : sun ? LightBounds{sun_pos, sun_pos, V(1, 0, 0), 1, -1} : LightBounds{ZERO, ZERO, V(0, 0, 1), 0, 1};
}
uint32_t HookScene_lightSlot_0(Hit hit) {
    return mesh_light == 0xFFFFFFFFu || (hit.instance_index == MESH_INST && hit.triangle_index == mesh_light) ? 0 : 0xFFFFFFFFu;
}
static bool slot_leaf = false;
bool HookScene_slotLeaf_0(uint32_t, uint32_t, Vector<uint32_t, 4>) { return !tree_empty && (slot_leaf || lamp_sampled || mesh_light != 0xFFFFFFFFu); }
Light HookScene_light_0(uint32_t) {
    if (delta_custom) return Light{lamp_pos, 0, ZERO, 0, lamp_radius};
    return lamp_sampled ? Light{lamp_pos, 0, ONE, 1, lamp_radius} : Light{sun_pos, 0, ONE, sun_intensity, 0};
}
static Matrix<float, 3, 3> triMat(const V v[3]) { return Matrix<float, 3, 3>(v[0].x, v[0].y, v[0].z, v[1].x, v[1].y, v[1].z, v[2].x, v[2].y, v[2].z); }
static bool previous_scenes = false;
bool fcptPreviousScenes() { return previous_scenes; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t inst, uint32_t tri) {
    if (inst == MESH_INST) return triMat(mesh[tri].p);
    static const V unit[3] = {ZERO, V(1, 0, 0), V(0, 1, 0)};
    return previous_scenes ? triMat(unit) : Matrix<float, 3, 3>(0.0f);
}
V HookScene_calculatePointLightContrib_0(uint32_t, V, uint32_t depth, uint32_t lobe, float, V) {
    if (trace_lobes && depth == 1) lamp_lobes |= 1u << (lobe & 15u);
    return scaled(ONE, lamp_glow);
}
V HookScene_hitPosition_0(Hit hit) {
    if (hit.instance_index == MESH_INST) {
        const Tri& tr = mesh[hit.triangle_index];
        return tr.p[0] + scaled(tr.p[1] - tr.p[0], hit.uv.x) + scaled(tr.p[2] - tr.p[0], hit.uv.y);
    }
    const Shape& s = scene[hit.instance_index];
    const V on(sinf(hit.uv.x) * cosf(hit.uv.y), sinf(hit.uv.x) * sinf(hit.uv.y), cosf(hit.uv.x));
    return s.center + scaled(on, s.radius);
}
// Deepening: a fog that absorbs alone, 0.05 (3 - z) up to z = 3, which a body's face is left into
static bool deepening = false;
static float deepened(float z) { return 0.05f * fmaxf(3 - z, 0); }
// Shadows as flex-cuda-pt casts them where set: one layer's face passes occluderTransmittance at its smooth normal
static bool occluder_rule = false;
// Shadows pass index-matched clear surfaces and the uncovered share of others, media by exp(-extinction * d)
// Or, where asked, single IOR 1 layers by the share their refraction passes straight
static bool refracted_share = false;
static V shadowThrough(Ray ray, float l, bool surface, Hit left = NO_HIT) {
    float share = 1;
    V passed = ONE;
    for (float along = 0;; surface = true, left = NO_HIT) {
        const Hit hit = HookScene_traverseInstanceBVH_0(ray, false, l - along, surface, left, false, shadow_kind);
        if (hit.instance_index == 0xFFFFFFFFu) return scaled(passed, share);
        if (hit.instance_index == MESH_INST) return ZERO;
        const Shape& s = scene[hit.instance_index];
        const Material& m = s.material;
        if (s.unshadowed && (shadow_kind == 30 || veils_alone)) { along += hit.distance, ray.origin = ray.origin + scaled(ray.unit_direction, hit.distance); continue; }
        // The normal HookScene_surfaceAtPath_0 shades it by
        const V o = ray.origin + scaled(ray.unit_direction, hit.distance) - s.center;
        const V n = scaled(o, (s.inward ? -1 : 1) / s.radius), x = V(1, 0, 0) - scaled(n, n.x);
        const V smooth = s.tilt == 0 ? n : scaled(n, cosf(s.tilt)) + scaled(x, sinf(s.tilt) / sqrtf(dotv(x, x)));
        if (occluder_rule) {
            const V t = occluderTransmittance(ray.unit_direction, smooth, m, s.coverage);
            passed = V(passed.x * t.x, passed.y * t.y, passed.z * t.z);
            if (!(passed.x + passed.y + passed.z > 0)) return ZERO;
        } else if (refracted_share && m.ior == 1) {
            // The share its refraction carries straight on, about the smooth normal as surfaceAtPath tilts it
            share *= normalWeights(ray.unit_direction, smooth, m, 1, 1).refract_weight.x;
        } else if (!(m.transmission == 1 && m.ior == 1))
            share *= 1 - covers(s, hit.distance);
        if (!(share > 0)) return ZERO;
        along += hit.distance, ray.origin = ray.origin + scaled(ray.unit_direction, hit.distance);
    }
}
V HookScene_veilTransmittance_0(Ray ray, float l, uint32_t kind, uint32_t, uint32_t, Hit, uint32_t) {
    shadow_kind = kind, veils_alone = true;
    const V through = shadowThrough(ray, l, true);
    shadow_kind = 30, veils_alone = false;
    return through;
}
uint32_t HookScene_lightHidden_0(Hit light) { return light.is_point_light ? lamp_veiled : 0; }
bool HookScene_insideVeiled_0(Ray ray, uint32_t kind) {
    for (const Shape& s : scene) {
        const V o = ray.origin - s.center;
        if ((s.veiled >> kind / 6 & 1) && (s.encloses || s.material.transmission > 0) && dotv(o, o) < s.radius * s.radius)
            return true;
    }
    return false;
}
static uint32_t veiled_lobes = 0;
V HookScene_lobeTransmittance_0(Ray ray, V, Vector<uint32_t, 2>, uint32_t, uint32_t, uint32_t, uint32_t lobe, uint32_t kind, bool,
    float, float) {
    veiled_lobes |= 1u << (lobe & 15u);
    shadow_kind = kind == 0 ? 30 : kind;  // A diffuse lobe's as shadow rays
    const V through = shadowThrough(ray, 4294967296.0f, true);
    shadow_kind = 30;
    return through;
}
// A world reading the ray's kind: half as bright to rays leaving by any lobe but the diffuse one
static bool lobe_world = false, lobe_rgb = false;
// A sky drawn from cell (1, 0) of its 4 x 2 alone, its draws' directions held to that cell, z up
static bool one_cell = false;
static int cell_draws = 0, cell_misses = 0;
V HookScene_shadowTransmittanceIn_0(Ray ray, float l, V extinction, Vector<uint32_t, 2> filling, uint32_t, uint32_t depth, uint32_t,
    bool surface, float length, float, Hit left, Hit light) {
    if (lamp_unshadowed && light.is_point_light) return ONE;
    const V from = ray.origin - segment_start;
    if (checking && !surface) segments++, misfits += fabsf(sqrtf(dotv(from, from)) - length) > 1e-6f;
    if (one_cell && !(l < 4294967296.0f)) {
        // s = atan2(-y, x) / (2 * PI) + 0.5 in [0.25, 0.5), t = acos(z) / PI < 0.5
        const float s = atan2f(-ray.unit_direction.y, ray.unit_direction.x) / 6.2831853f + 0.5f;
        cell_draws++, cell_misses += !(s >= 0.25f && s < 0.5f && acosf(ray.unit_direction.z) / 3.14159265f < 0.5f);
    }
    const Hit first = HookScene_traverseInstanceBVH_0(ray, false, l, surface, left, false);
    // A ray toward the sky past every surface leaves its medium at once, as the walk's escapes do
    const float inside = first.instance_index == 0xFFFFFFFFu && !(l < 4294967296.0f)
        ? (left.instance_index == MESH_INST ? 100.0f : 0.0f) : fminf(first.distance, l);
    const V through = scaled(shadowThrough(ray, l, surface, left), lobe_world && !(l < 4294967296.0f) ? 1 : halved(depth));
    // Up through the deepening fog by its integral, or by the extinction handed where no key of a varying one is
    if (deepening) return scaled(through, expf(-(filling.x == 0 ? 0.025f * (3 - ray.origin.z) * (3 - ray.origin.z)
        / ray.unit_direction.z : extinction.x * l)));
    // Fog that casts no shadow passes them whole, those that start within it too
    for (const Shape& s : scene) {
        const V o = ray.origin - s.center;
        if (veils && s.unshadowed && s.encloses && dotv(o, o) < s.radius * s.radius) return through;
    }
    return V(through.x * expf(-extinction.x * inside), through.y * expf(-extinction.y * inside),
        through.z * expf(-extinction.z * inside));
}
static uint32_t bounces = 64;
uint32_t HookScene_maxBounces_0() { return bounces; }
static float sky = 1;
static bool escapes_checked = false;
static int escapes = 0, escape_misfits = 0;
static V below(0, 0, 0);
bool fcptWorldReadsPath() { return lobe_world; }
bool fcptPassesSeen() { return passes_seen; }
bool fcptFlagsEscapes() { return true; }
// The emission the camera's own rays met, as a renderer's Emission pass is handed it, summed over the paths
static double light_seen[3] = {};  // In doubles: a float's sum of so many rounds them off
bool fcptPassUsed() { return true; }
// Whether the sky behind what a camera's ray passes straight is clear, and the share of the paths told it is
static bool film = false;
static double film_share = 0;
bool fcptClears(float share) { film_share += film ? share : 0; return film; }
void HookScene_viewedLight_0(uint32_t, V light) { for (int c = 0; c < 3; c++) light_seen[c] += light[c]; }
static V sun_tint = ONE; static float sun_rad = 0; static uint32_t sun_w = 16, sun_h = 8, sun_col = 4, sun_row = 1;
static float glass_sky = 0;  // Beside the sun, to transmitted rays alone, which the sky's distribution doesn't hold
static uint32_t sky_deepest = 0;  // The most bounces the sky was told of
V HookScene_env_map_sample_0(V dir, uint32_t depth, uint32_t lobe) {
    if (sun_rad > 0) {
        const float s = atan2f(-dir.y, dir.x) / 6.283185307f + 0.5f, t = acosf(fmaxf(-1.0f, fminf(1.0f, dir.z))) / 3.141592654f;
        const uint32_t c = uint32_t(fminf(fmaxf(s * sun_w, 0.0f), float(sun_w - 1u))), r = uint32_t(fminf(fmaxf(t * sun_h, 0.0f), float(sun_h - 1u)));
        return scaled(sun_tint, c == sun_col && r == sun_row ? sun_rad : (lobe & 7u) == 1u ? glass_sky : 0.0f);
    }
    lobe &= ~8u;  // An escape's flag, bsdf.slang's LOBE_ESCAPE
    if (trace_lobes && depth <= 1) sky_lobes |= 1u << (lobe & 15u);
    sky_deepest = std::max(sky_deepest, depth & 65535);
    if (escapes_checked) escapes += depth == 0 && lobe == 0, escape_misfits += depth != 0 || lobe != 0 && lobe != 3;
    if (lobe_rgb) return lobe == 7 ? V(10, 0, 0) : lobe == 1 ? V(0, 10, 0) : (lobe == 2 || lobe == 5) ? V(0, 0, 10)
        : lobe == 0 ? V(10, 10, 0) : ONE;
    return scaled(ONE, (dotv(below, below) > 0 && !(dotv(dir, below) < 0) ? 0 : sky) * (lobe_world && lobe != 0 && !lobes_alike ? 0.5f : 1)
        * halved(depth + 2));
}
V HookScene_ambient_0() { return ONE; }
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return sun_rad > 0 ? Vector<uint32_t, 2>(sun_w, sun_h) : Vector<uint32_t, 2>(4, 2); }
static bool cdf = true; static int cdf_reads = 0;
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() {
    return sun_rad > 0 ? Vector<uint32_t, 2>(cdf ? sun_w + 1u : 1u, cdf ? sun_h : 1u) : Vector<uint32_t, 2>(cdf ? 5 : 1, cdf ? 2 : 1);
}
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2> cell) {
    cdf_reads++;
    if (sun_rad > 0)
        return cell.x == sun_w ? Vector<float, 4>(cell.y >= sun_row ? 1.0f : 0.0f, cell.y == sun_row ? 1.0f : 0.0f, 0, 0)
            : Vector<float, 4>(cell.x >= sun_col ? 1.0f : 0.0f, cell.x == sun_col ? 1.0f : 0.0f, 0, 0);
    if (one_cell)
        return cell.x == 4 ? Vector<float, 4>(1, cell.y == 0, 0, 0) : Vector<float, 4>(cell.x >= 1, cell.x == 1, 0, 0);
    return cell.x == 4 ? Vector<float, 4>((cell.y + 1) / 2.0f, 0.5f, 0, 0)
        : Vector<float, 4>((cell.x + 1) / 4.0f, 0.25f, 0, 0);
}
static bool varying = false;
static bool beside = false;  // A volume alone in the camera's constant fog, as dense, of g 0.9999
Medium HookScene_cameraMedium_0(V direction, float distance, Vector<uint32_t, 2>* filling) {
    handed_direction = direction, handed_distance = distance;
    *filling = Vector<uint32_t, 2>(varying ? 0 : 0xFFFFFFFFu, beside ? 0 : 0xFFFFFFFFu);
    return camera_fog;
}
static int majorants_of_none = 0;
bool fcptVaryingUsed() { return true; }
bool fcptHairUsed() { return true; }
bool fcptLampsUsed() { return true; }
static bool media = true;  // Else glass absorbs by its material alone
bool fcptMediaUsed() { return media; }
static bool rough_glass = true;  // As a consumer without any may deny
bool fcptRoughGlassUsed() { return rough_glass; }
bool fcptDispersionUsed() { return true; }
static bool fog_sky = true;  // Whether fog samples a mapped sky
bool fcptFogSkyUsed() { return fog_sky; }
bool fcptManifoldUsed() { return manifold_on; }
bool fcptSubsurfaceUsed() { return subsurface; }
static bool aiming = false; static float aim_width = 0.0f; static V aim_dir = V(0, 0, 1);
bool fcptAimUsed() { return aiming; }
float HookScene_aimShare_0() { return aiming ? 0.5f : 0.0f; }
Vector<float, 4> HookScene_aim_0(V) {
    return aiming ? Vector<float, 4>(aim_dir.x, aim_dir.y, aim_dir.z, aim_width) : Vector<float, 4>(0, 0, 0, 0);
}
Matrix<float, 3, 3> HookScene_worldNormals_0(uint32_t inst, uint32_t tri) { return inst == MESH_INST ? triMat(mesh[tri].n) : Matrix<float, 3, 3>(0.0f); }
uint32_t HookScene_manifoldMaterial_0(Hit hit) { return mesh_halved && mesh[hit.triangle_index].p[0].x < 0; }
bool HookScene_isManifoldCaster_0(Hit hit) { return mesh.empty() ? hit.instance_index == 1 : hit.instance_index == MESH_INST; }
// FCPT's seeding (adapter.cuh's fcptSampleManifoldCaster): a direction from origin in a cone about axis, of cosine
// 0.94, 0.57 or -1 (the sphere) for u.x < 0.5, < 0.85, else; the first caster along it, past up to 31 clear surfaces.
// Seeds drawn, the reference and the trials one each, and the most of one path's; SMS paths lit
static long caster_draws = 0, caster_draws_max = 0, sms_lit = 0;
// Seeds thinned to one in so many, or all of a path's past its first lost
static float seed_thinning = 1;
static bool seeds_once = false, seeds_stopped = false;  // Or stopped by a half clear sheet
static int path_draws = 0;
// The most seeds of one solve and of one check of a path's light, the checks and those that kept it, and the trials and finds of the solves that
// lit, one of solve_cap seeds having found nothing again
static long solve_draws_max = 0, check_draws_max = 0, checks = 0, checks_kept = 0, solve_trials = 0, solve_finds = 0, solve_cap = 1L << 40;
static bool seeds_spread = false;  // Or anywhere on the mesh, which a cone would hardly meet
Hit HookScene_sampleManifoldCaster_0(V origin, V axis, V u) {
    caster_draws++, path_draws++;
    if (mesh.empty() || fmodf(4096 * u.z, 1) * seed_thinning >= 1 || (seeds_once && path_draws > 1)) return NO_HIT;
    if (seeds_spread) {
        const float r = sqrtf(u.y);
        return Hit{Vector<float, 2>(r * (1 - u.z), r * u.z), MESH_INST, std::min(uint32_t(u.x * mesh.size()), uint32_t(mesh.size() - 1)), 0, 1};
    }
    const V up = fabsf(axis.z) < 0.999f ? V(0, 0, 1) : V(1, 0, 0);
    const V t1 = normv(crossv(up, axis)), t2 = crossv(axis, t1);
    const float cos_max = u.x < 0.5f ? 0.94f : u.x < 0.85f ? 0.57f : -1.0f;
    const float cos_t = 1 - u.y * (1 - cos_max), sin_t = sqrtf(fmaxf(0, 1 - cos_t * cos_t)), phi = 6.2831853f * u.z;
    const V dir = scaled(t1, cosf(phi) * sin_t) + scaled(t2, sinf(phi) * sin_t) + scaled(axis, cos_t);
    V pos = origin;
    float total = 0;
    Hit left = NO_HIT;
    for (int hop = 0; hop < 32; hop++) {
        const Hit h = HookScene_traverseInstanceBVH_0(Ray{pos, dir}, false, 4294967296.0f, true, left, false);
        if (h.instance_index == 0xFFFFFFFFu) return NO_HIT;
        total += h.distance;
        if (h.instance_index == MESH_INST) return Hit{h.uv, MESH_INST, h.triangle_index, 0, total};
        const Shape& s = scene[h.instance_index];
        if (!((refracted_share && !seeds_stopped ? s.material.transmission > 0 : s.material.transmission == 1) && s.material.ior == 1)) return NO_HIT;
        pos = pos + scaled(dir, h.distance), left = h;
    }
    return NO_HIT;
}
static Medium world = {ZERO, ZERO};
static double sms_sum = 0, sms_sum2 = 0;  // Of its light
// SMS at a vertex: FK's own, as the host's direct callable runs it on CUDA
V HookScene_manifoldCallable_0(ManifoldVertex_0 v, uint32_t seed, V throughput, V spectral_weight) {
    if (mesh.empty()) return ZERO;
    chained = true;
    const long drawn = caster_draws;
    const V lit = manifold_hook(v, seed, throughput, spectral_weight);
    chained = false;
    solve_draws_max = std::max(solve_draws_max, caster_draws - drawn);
    // Of a solve that found light: its trials past the first, and whether one of them found it again, the last allowed apart,
    // which tells no more
    if (lit.x > 0) solve_trials += std::min(caster_draws - drawn - 1, solve_cap - 2), solve_finds += caster_draws - drawn < solve_cap;
    sms_sum += lit.x, sms_sum2 += double(lit.x) * lit.x;
    return lit;
}
bool HookScene_manifoldRefound_0(ManifoldTrail_0 trail, V light, Hit lit, uint32_t seed) {
    chained = true;
    const long drawn = caster_draws;
    const bool found = manifold_refound_hook(trail, light, lit, seed);
    chained = false;
    check_draws_max = std::max(check_draws_max, caster_draws - drawn), checks++, checks_kept += !found;
    return found;
}
// The last, to the light or the sky, as a shadow ray's, but blocked by what shadow rays alone pass
V HookScene_manifoldSegment_0(Ray ray, float l, V* ext, Vector<uint32_t, 2>* fill, uint32_t state, uint32_t depth, uint32_t lobe,
    bool surface, float length, float width, Hit left, Hit light) {
    if (mesh_lift > 0 && left.instance_index == MESH_INST && l < 4294967296.0f) {
        const V past = ray.origin + scaled(ray.unit_direction, l / (1 - 1e-4f)) - sun_pos;
        aimed++, strayed += dotv(past, past) > 1e-6f;
    }
    if (light.instance_index != 0xFFFFFFFFu || !(l < 4294967296.0f)) {
        Ray on = ray; Hit from = left; bool off = surface;
        for (float along = 0;; off = true, from = NO_HIT) {
            const Hit hit = HookScene_traverseInstanceBVH_0(on, false, l - along, off, from, false);
            if (hit.instance_index == 0xFFFFFFFFu || hit.instance_index == MESH_INST) break;
            if (scene[hit.instance_index].unshadowed) return ZERO;
            along += hit.distance, on.origin = on.origin + scaled(on.unit_direction, hit.distance);
        }
        return HookScene_shadowTransmittanceIn_0(ray, l, *ext, *fill, state, depth, lobe, surface, length, width, left, light);
    }
    V tr = ONE;
    for (float along = 0;; surface = true, left = NO_HIT) {
        const Hit hit = HookScene_traverseInstanceBVH_0(ray, false, l - along, surface, left, false);
        const float seg = hit.instance_index == 0xFFFFFFFFu ? l - along : hit.distance;
        tr = V(tr.x * expf(-ext->x * seg), tr.y * expf(-ext->y * seg), tr.z * expf(-ext->z * seg));
        if (hit.instance_index == 0xFFFFFFFFu) return tr;
        if (hit.instance_index == MESH_INST) return ZERO;
        const Shape& s = scene[hit.instance_index]; const Material& m = s.material;
        if (!(m.transmission == 1 && m.ior == 1)) { tr = scaled(tr, refracted_share && m.ior == 1 ? m.transmission : 1 - covers(s, hit.distance)); if (!(tr.x > 0 || tr.y > 0 || tr.z > 0)) return ZERO; }
        else if (s.encloses) {
            const V n = scaled(ray.origin + scaled(ray.unit_direction, hit.distance) - s.center, (s.inward ? -1 : 1) / s.radius);
            *ext = dotv(ray.unit_direction, n) > 0 ? world.extinction : s.volume.extinction; *fill = Vector<uint32_t, 2>(0xFFFFFFFFu, 0xFFFFFFFFu);
        }
        along += hit.distance, ray.origin = ray.origin + scaled(ray.unit_direction, hit.distance);
    }
}
// Asked of the face being left, the one shaded last
static int outside_asked = 0, outside_misfits = 0;
Medium HookScene_outsideMedium_0(Hit hit) {
    if (volpass_mode) return world;
    if (!manifold_on) outside_asked++, outside_misfits += hit.instance_index != last_shaded.instance_index;
    return deepening ? Medium{ZERO, scaled(ONE, deepened(last_point.z))} : world;
}
struct DualSlot { float majorant; int n; V origin, ux, uy, uz; float (*cell)(int, int, int); Medium (*at)(V, V*); };
struct DualFixture { DualSlot s[2]; long calls[2] = {}; };
static DualFixture* dual_grid = nullptr;
struct SFGrid {
    V lo = ZERO, hi = ONE, tint = ONE, glow = ZERO;
    float global_bound = 0, tight = 0.5f, albedo = 0.7f;
    int n = 0;
    std::vector<float> cells;
    float phase = 0.0f;
    float atBound(V p) const {
        if (n <= 0 || p.x < lo.x || p.y < lo.y || p.z < lo.z || p.x >= hi.x || p.y >= hi.y || p.z >= hi.z) return 0;
        auto idx = [&](float v, float a, float b) { return std::min(n - 1, std::max(0, int((v - a) / (b - a) * n))); };
        return cells[(idx(p.z, lo.z, hi.z) * n + idx(p.y, lo.y, hi.y)) * n + idx(p.x, lo.x, hi.x)];
    }
};
struct AFSpec {
    bool enabled = false, has_rad = false;
    V sigma_s = ZERO, sigma_t = ZERO, lo = ZERO, hi = ONE;
    float phase = 0, p0 = 0, p1 = 0, p2 = 0, p3 = 0, r0 = 0, r1 = 0;
    static float s5(float s) { return s * s * s * (s * (6 * s - 15) + 10); }
    static float i5(float s) { return s * s * s * s * (s * (s - 3) + 2.5f); }
    float ax(float u) const { return (u <= p0 || u >= p3) ? 0 : (u < p1 ? s5((u - p0) / (p1 - p0)) : (u > p2 ? 1 - s5((u - p2) / (p3 - p2)) : 1)); }
    float rad(float r) const { return (!has_rad || r <= r0) ? 1 : (r >= r1 ? 0 : 1 - s5((r - r0) / (r1 - r0))); }
    float eval(V p, bool clip_box) const {
        if (clip_box && (p.x < lo.x || p.x > hi.x || p.y < lo.y || p.y > hi.y || p.z < lo.z || p.z > hi.z)) return 0;
        return ax(p.z) * rad(hypotf(p.x, p.y));
    }
};
static bool sf_on = false, af_hook = false;
static SFGrid sf_g[2];
static AFSpec af_s[2];
static uint64_t sf_maj[2] = {}, sf_ask[2] = {}, sf_reads[2] = {}, af_calls[2] = {};
uint32_t HookScene_outsideAlone_0(Hit hit) {
    if (volpass_mode && hit.instance_index < scene.size() && scene[hit.instance_index].fills == 2u) return 1u;
    return 0xFFFFFFFFu;
}
bool HookScene_volumePass_0(Hit hit, V* face_n, uint32_t* fills, bool* alone) {
    *face_n = ZERO; *fills = 0xFFFFFFFFu; *alone = false;
    if (!volpass_fast || hit.instance_index >= scene.size()) return false;
    const Shape& s = scene[hit.instance_index];
    if (!s.encloses || s.coverage != 0.0f || s.fills == 0xFFFFFFFFu) return false;
    const V p = HookScene_hitPosition_0(hit);
    V n = scaled(p - s.center, (s.inward ? -1 : 1) / s.radius);
    if (unit_normals) n = scaled(n, 1 / sqrtf(dotv(n, n)));
    *face_n = n; *fills = s.fills; *alone = s.alone;
    return true;
}
static bool exact = false;  // The fog's extinction constant, as its majorant's sign tells
float HookScene_majorant_0(uint32_t filling) {
    if (dual_grid) return dual_grid->s[filling & 1u].majorant;
    majorants_of_none += filling == 0xFFFFFFFFu;
    if (sf_on && filling < 2) return sf_maj[filling]++, sf_g[filling].global_bound;
    if (volpass_mode) return filling == 0u ? 0.3f : filling == 1u ? 0.9f : 0.6f;
    return exact ? -camera_fog.extinction.x : camera_fog.extinction.x;
}
static int tracked = 0, tracked_misfits = 0;
// The camera's fog alike at every point; the camera's own segment the one its rays leave by no lobe
// Stepped: a white fog whose extinction 0.3 (1 + floor(z) + 2 floor(x)) steps from cell to cell of 2^3 unit cells, each
// bound 1.25 times its own extinction where celled
static bool stepped = false, celled = false;
uint32_t HookScene_outsideFills_0(Hit hit) {
    if (volpass_mode) return 0xFFFFFFFFu;
    return deepening ? 0 : 0xFFFFFFFFu;
}
Medium HookScene_mediumAt_0(uint32_t filling, V p, V, MediumRay ray, V* glow) {
    if (dual_grid) return dual_grid->calls[filling & 1u]++, dual_grid->s[filling & 1u].at(p, glow);
    if (sf_on && filling < 2) {
        sf_ask[filling]++;
        if (af_s[filling].enabled) {
            const float f = af_s[filling].eval(p, filling == 1);
            return *glow = ZERO, Medium{scaled(af_s[filling].sigma_s, f), scaled(af_s[filling].sigma_t, f), af_s[filling].phase};
        }
        const SFGrid& g = sf_g[filling];
        const float b = g.atBound(p);
        const V ext = scaled(g.tint, b * g.tight);
        return *glow = b > 0 ? g.glow : ZERO, Medium{scaled(ext, g.albedo), ext, g.phase};
    }
    if (volpass_mode) {
        const float s = filling == 0u ? 0.08f + 0.04f * sinf(p.x)
            : filling == 1u ? 0.30f + 0.15f * cosf(p.y) : 0.20f + 0.10f * sinf(p.z);
        *glow = filling == 0u ? V(0.01f, 0.005f, 0.002f) : ZERO;
        return Medium{V(s * 0.8f, s * 0.6f, s * 0.4f), V(s, s * 0.9f, s * 0.8f), filling == 1u ? 0.4f : 0.0f};
    }
    if (deepening) return *glow = ZERO, Medium{ZERO, scaled(ONE, deepened(p.z))};
    tracked++, tracked_misfits += ray.camera != (ray.lobe == 3u);
    const V step = scaled(ONE, 0.3f * (1 + floorf(p.z) + 2 * floorf(p.x)));
    return *glow = fog_glow, stepped ? Medium{step, step} : beside ? Medium{ONE, ONE, 0.9999f} : camera_fog;
}
// A scattering vertex's medium as the walk hands it on, checked in the homogeneous fog of albedo 1
static bool scatters_checked = false;
static int scatters = 0, scatter_misfits = 0;
void HookScene_scattered_0(V scatter, V extinction) {
    if (scatters_checked) scatters++, scatter_misfits += scatter.x != 2 || extinction.x != 2;
}
static unsigned keyless = 0;  // Cells asked of no key, which no medium has
Vector<float, 4> HookScene_majorantCells_0(uint32_t filling, V p) {
    if (dual_grid) {
        const DualSlot& g = dual_grid->s[filling & 1u]; const V q = p - g.origin;
        return Vector<float, 4>(dotv(q, g.ux), dotv(q, g.uy), dotv(q, g.uz), float(g.n));
    }
    keyless += filling == 0xFFFFFFFFu;
    if (sf_on && filling < 2) {
        const SFGrid& g = sf_g[filling];
        if (g.n <= 0) return Vector<float, 4>(0, 0, 0, 0);
        return Vector<float, 4>((p.x - g.lo.x) / (g.hi.x - g.lo.x) * g.n, (p.y - g.lo.y) / (g.hi.y - g.lo.y) * g.n,
            (p.z - g.lo.z) / (g.hi.z - g.lo.z) * g.n, float(g.n));
    }
    return Vector<float, 4>(p.x, p.y, p.z, celled ? 2 : 0);
}
float HookScene_majorantCell_0(uint32_t filling, uint32_t cell) {
    if (dual_grid) {
        const DualSlot& g = dual_grid->s[filling & 1u]; const uint32_t n = uint32_t(g.n);
        return g.cell(int(cell % n), int(cell / n % n), int(cell / (n * n)));
    }
    if (sf_on && filling < 2) return sf_reads[filling]++, sf_g[filling].cells[cell];
    return 1.25f * 0.3f * (1 + cell / 4 + 2 * (cell % 2));
}
static float afRand(uint32_t& s) {
    s = s * 747796405u + 2891336453u;
    uint32_t w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return float(((w >> 22u) ^ w) >> 8u) * (1.0f / 16777216.0f);
}
static bool afClip1(float u0, float du, float lo, float hi, float& t0, float& t1) {
    if (fabsf(du) < 1e-20f) return u0 >= lo && u0 <= hi && t1 > t0;
    float a = (lo - u0) / du, b = (hi - u0) / du;
    t0 = fmaxf(t0, fminf(a, b)); t1 = fminf(t1, fmaxf(a, b));
    return t1 > t0;
}
static bool afClipCyl(float px, float py, float dx, float dy, float R, float t0, float t1, float& ta, float& tb) {
    float A = dx * dx + dy * dy;
    if (A <= 1e-20f) { if (px * px + py * py > R * R) return false; ta = t0; tb = t1; return tb > ta; }
    float tc = -(px * dx + py * dy) / A, cx = px + tc * dx, cy = py + tc * dy, h2 = R * R - (cx * cx + cy * cy);
    if (h2 <= 0) return false;
    float dt = sqrtf(h2 / A); ta = fmaxf(t0, tc - dt); tb = fminf(t1, tc + dt); return tb > ta;
}
static V afWeight(V ss, V st, float tau, bool scat) {
    float m = fminf(ss.x, fminf(ss.y, ss.z));
    if (scat) { m = 1e30f; if (ss.x > 0) m = fminf(m, ss.x); if (ss.y > 0) m = fminf(m, ss.y); if (ss.z > 0) m = fminf(m, ss.z); }
    V sv(expf(-(ss.x - m) * tau), expf(-(ss.y - m) * tau), expf(-(ss.z - m) * tau));
    V ps(3 * expf(-(st.x - m) * tau), 3 * expf(-(st.y - m) * tau), 3 * expf(-(st.z - m) * tau));
    if (scat) { float d = ss.x * sv.x + ss.y * sv.y + ss.z * sv.z; return d > 0 ? V(ss.x * ps.x / d, ss.y * ps.y / d, ss.z * ps.z / d) : ZERO; }
    float s = sv.x + sv.y + sv.z; return s > 0 ? scaled(ps, 1.0f / s) : ZERO;
}
static bool afRamp(float u0, float du, float ta, float tb, float lo, float hi, bool flip, float rem, float& th, float& dt_out) {
    float dt = tb - ta, sa = fminf(fmaxf((u0 + du * ta - lo) / (hi - lo), 0.0f), 1.0f);
    float sb = fminf(fmaxf((u0 + du * tb - lo) / (hi - lo), 0.0f), 1.0f);
    if (flip) sa = 1 - sa, sb = 1 - sb;
    float ds = sb - sa;
    if (fabsf(ds) <= 1e-4f) { dt_out = AFSpec::s5(0.5f * (sa + sb)) * dt; if (rem < dt_out && dt_out > 0) { th = ta + dt * (rem / dt_out); return true; } return false; }
    float ia = AFSpec::i5(sa), ib = AFSpec::i5(sb); dt_out = fmaxf((ib - ia) * (dt / ds), 0.0f);
    if (!(rem < dt_out && dt_out > 0)) return false;
    float y = fminf(fmaxf(ia + rem * (ds / dt), fminf(ia, ib)), fmaxf(ia, ib)), a = fminf(sa, sb), b = fmaxf(sa, sb);
    float s = fminf(fmaxf(y < 0.2f ? sqrtf(sqrtf(0.4f * fmaxf(y, 0.0f))) : y + 0.5f, a), b);
    for (int i = 0; i < 6; i++) { float e = AFSpec::i5(s) - y; if (fabsf(e) <= 1e-7f) break; (e < 0 ? a : b) = s; float d = AFSpec::s5(s); float c = d > 1e-12f ? s - e / d : -1; s = (c >= a && c <= b) ? c : 0.5f * (a + b); }
    th = fminf(fmaxf(ta + ((s - sa) / ds) * dt, ta), tb); return true;
}
static bool afAxSample(const AFSpec& f, float u0, float du, float t0, float t1, float target, float& th, float& acc) {
    acc = 0;
    auto zone = [&](int z) -> bool {
        float ta = t0, tb = t1, dt = 0;
        if (z == 0 && f.p1 > f.p0 && afClip1(u0, du, f.p0, f.p1, ta, tb)) { if (afRamp(u0, du, ta, tb, f.p0, f.p1, false, target - acc, th, dt)) { acc = target; return true; } acc += dt; }
        if (z == 1 && f.p2 > f.p1 && afClip1(u0, du, f.p1, f.p2, ta, tb)) { dt = tb - ta; if (target - acc < dt) { th = ta + (target - acc); acc = target; return true; } acc += dt; }
        if (z == 2 && f.p3 > f.p2 && afClip1(u0, du, f.p2, f.p3, ta, tb)) { if (afRamp(u0, du, ta, tb, f.p2, f.p3, true, target - acc, th, dt)) { acc = target; return true; } acc += dt; }
        return false;
    };
    return du >= 0 ? (zone(0) || zone(1) || zone(2)) : (zone(2) || zone(1) || zone(0));
}
static bool afAnn(const AFSpec& f, V o, V d, float s0, float s1b, float ss, bool rep, uint32_t& st, float& th, V& w) {
    if (!(ss > s0)) return false;
    float A = d.x * d.x + d.y * d.y, tc = A > 1e-20f ? fminf(fmaxf(-(o.x * d.x + o.y * d.y) / A, s0), s1b) : s0;
    float rmin = hypotf(o.x + tc * d.x, o.y + tc * d.y), smax = fmaxf(f.sigma_t.x, fmaxf(f.sigma_t.y, f.sigma_t.z));
    float b = smax * fminf(1.0f, f.rad(fmaxf(rmin - 1e-4f, f.r0)) + 1e-5f) * (1.0f + 1e-5f), ms = (f.sigma_s.x + f.sigma_s.y + f.sigma_s.z) / 3;
    if (!(b > 0)) return false;
    for (float t = s0; ;) {
        t -= logf(fmaxf(1 - afRand(st), 1e-30f)) / b;
        if (!(t < ss)) break;
        float fv = f.ax(o.z + d.z * t) * f.rad(hypotf(o.x + d.x * t, o.y + d.y * t)), m = ms * fv, uc = afRand(st);
        if (!rep && uc * b < m) { w = V(w.x * f.sigma_s.x / ms, w.y * f.sigma_s.y / ms, w.z * f.sigma_s.z / ms); th = t; return true; }
        w = V(w.x * (b - f.sigma_t.x * fv) / (b - m), w.y * (b - f.sigma_t.y * fv) / (b - m), w.z * (b - f.sigma_t.z * fv) / (b - m));
    }
    return false;
}
bool HookScene_analyticFlight_0(uint32_t filling, bool is_alone, V o, V d, float dist, float stop_t, bool rep,
    uint32_t* st, float* along, V* w_out, Medium* m_out) {
    if (!sf_on || !af_hook || filling >= 2 || !af_s[filling].enabled) return false;
    af_calls[filling]++;
    const AFSpec& f = af_s[filling];
    *along = dist; *w_out = ONE;
    float t0 = 0, t1 = dist;
    if (is_alone && (!afClip1(o.x, d.x, f.lo.x, f.hi.x, t0, t1) || !afClip1(o.y, d.y, f.lo.y, f.hi.y, t0, t1) || !afClip1(o.z, d.z, f.lo.z, f.hi.z, t0, t1))) return true;
    if (!afClip1(o.z, d.z, f.p0, f.p3, t0, t1)) return true;
    auto setM = [&](float t) { float fv = f.eval(o + scaled(d, t), is_alone); *m_out = Medium{scaled(f.sigma_s, fv), scaled(f.sigma_t, fv), f.phase}; };
    auto core = [&](float a, float b, V& w) -> bool {
        float u3 = 3 * afRand(*st);
        if (rep) { float cb = fminf(b, stop_t), th = 0, tau = 0; if (cb > a) { afAxSample(f, o.z, d.z, a, cb, 1e38f, th, tau); V cw = afWeight(f.sigma_s, f.sigma_t, tau, false); w = V(w.x * cw.x, w.y * cw.y, w.z * cw.z); } return false; }
        int c = std::min(int(u3), 2); float sc = c == 0 ? f.sigma_s.x : (c == 1 ? f.sigma_s.y : f.sigma_s.z);
        float ts = sc > 0 ? -logf(fmaxf(1 - (u3 - c), 1e-30f)) / sc : 1e38f, th = dist, tau = 0;
        bool sc_hit = afAxSample(f, o.z, d.z, a, b, ts, th, tau);
        V cw = afWeight(f.sigma_s, f.sigma_t, tau, sc_hit); w = V(w.x * cw.x, w.y * cw.y, w.z * cw.z);
        if (sc_hit) { *along = th; *w_out = w; setM(th); return true; }
        return false;
    };
    V w = ONE; float th = dist;
    if (!f.has_rad) { if (!core(t0, t1, w)) { *w_out = w; if (rep) setM(stop_t); } return true; }
    float oa = t0, ob = t1, ia = oa, ib = oa;
    if (!afClipCyl(o.x, o.y, d.x, d.y, f.r1, t0, t1, oa, ob)) { if (rep) setM(stop_t); return true; }
    if (f.r0 > 0 && afClipCyl(o.x, o.y, d.x, d.y, f.r0, oa, ob, ia, ib)) {
        if (ia > oa && stop_t > oa && afAnn(f, o, d, oa, ia, fminf(ia, stop_t), rep, *st, th, w)) { *along = th; *w_out = w; setM(th); return true; }
        if (rep && !(stop_t > ia)) { *w_out = w; setM(stop_t); return true; }
        if (ib > ia && stop_t > ia && core(ia, ib, w)) return true;
        if (rep && !(stop_t > ib)) { *w_out = w; setM(stop_t); return true; }
        if (ob > ib && stop_t > ib && afAnn(f, o, d, ib, ob, fminf(ob, stop_t), rep, *st, th, w)) { *along = th; *w_out = w; setM(th); return true; }
    } else if (afAnn(f, o, d, oa, ob, fminf(ob, stop_t), rep, *st, th, w)) { *along = th; *w_out = w; setM(th); return true; }
    *w_out = w; if (rep) setM(stop_t); return true;
}

// The stratum of sample i's wavelength in its path, as beginPath sets it, without which all would draw in the first
static uint32_t stratumOf(uint32_t i) { return (i * 79u % 128) << 25; }
// Past dispersive glass what nextPart adds to the light of sample i's path of three colours, sel's, once that ended as end
// tells: n times its path of one wavelength less the first one's light at that wavelength, the glow apart
struct Parts { V color = ZERO, glow = ZERO; };
static Parts partsPast(const Domain& dom, Reservoir path, float end, int i, const Selection& sel) {
    if (!(end == 2 || (end == 1 && i / 128 % 4 == 0))) return {};
    path.path = 2u << 23 | stratumOf(i);
    Selection at = {};
    at.sums = true;
    walk_hook(dom, path, false, 1, &at);
    const Vector<float, 2> drawn = pathWavelength_0(&path);
    const V weight = scaled(wavelengthWeights(drawn.x), 1 / drawn.y);
    const float n = end == 2 ? 1 : 4;
    return {scaled(at.color - pathColor(sel.color, weight, drawn.x), n), scaled(at.glow - pathColor(sel.glow, weight, drawn.x), n)};
}

static bool summing = false, seen = false;
// The pixel by its resampled sample, f * W after finalize, in place of the offered sum
static bool resampled = false;
// Standard error of the last furnace's mean
static double furnace_se = 0, furnace_rgb[3], furnace_rgb_se[3];
// Each path's value of the next furnaces, where asked
static std::vector<double>* furnace_ys = nullptr;
// The largest standard error of a row, as a share of the value due or of its partner row's
static const double ROW_ERROR = 0.01;
// Of a row few paths add to: a lamp found by bounces alone, a ball behind a cutout
static const double SPARSE_ROW_ERROR = 0.02;
// Channel the furnace reads
static int furnace_channel = 0;
// The digest of the walk drawing by noise address, no tensor bound, for two diffuse spheres under a sky of 0.7
static const uint64_t UNMARKED_DIGEST = 0x9ea7bfa009738b90ull;
// The digest of main's replays of those paths onto hair, through glibc's acosf, asinf and atan2f, whose last bits
// changed by 2.43: 2.44's digest, else 2.39's (CI's Ubuntu 24.04); a further change of them needs a digest of its own
#if __GLIBC_PREREQ(2, 43)
static const uint64_t HAIR_SKY_DIGEST = 0xc8ea4c25994fb689ull;
#else
static const uint64_t HAIR_SKY_DIGEST = 0x460843c3404661dbull;
#endif
// FNV-1a over each path's colour, kept sample and stored radiance, bit for bit
static uint64_t digest = 0;
// The furnace's domains and kept paths, when kept
static std::vector<std::pair<Domain, Reservoir>>* keeping = nullptr;
static void digested(float x) {
    uint32_t bits;
    memcpy(&bits, &x, 4);
    digest = (digest ^ bits) * 1099511628211ull;
}
static int furnace_paths = 1 << 17;
static double furnace(const char* name, V camera, V aim, float angle, double truth, int& failed, float absorbs = 0,
    double error = ROW_ERROR) {
    const int N = furnace_paths;
    double sum[3] = {}, sum2[3] = {}, through = 0;
    for (int i = 0; i < N; i++) {
        Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
        const float z = 1 - u.value * (1 - cosf(angle)), r = sqrtf(fmaxf(0, 1 - z * z)), phi = 6.2831853f * v.value;
        const V w = scaled(aim - camera, 1 / sqrtf(dotv(aim - camera, aim - camera)));
        const V t = fabsf(w.x) < 0.9f ? V(1, 0, 0) : V(0, 1, 0), a = scaled(t - scaled(w, dotv(t, w)),
            1 / sqrtf(1 - dotv(t, w) * dotv(t, w)));
        const V b(w.y * a.z - w.z * a.y, w.z * a.x - w.x * a.z, w.x * a.y - w.y * a.x);
        const V dir = scaled(a, r * cosf(phi)) + scaled(b, r * sinf(phi)) + scaled(w, z);
        const Hit hit = HookScene_traverseInstanceBVH_0(Ray{camera, dir}, true, 1e30f, true, NO_HIT, true);
        Domain dom = {camera, camera + scaled(dir, hit.distance), hit};
        Reservoir path = {};
        path.seed = hash(3 * i + 2), path.path = stratumOf(i);
        Selection sel = {};
        sel.random_state = hash(3 * i + 3);
        sel.sums = summing;
        segment_start = camera;
        const float end = walk_hook(dom, path, false, 1, &sel).jac;
        misfits += dotv(handed_direction, dir) < 1 - 1e-6f
            || fabsf(handed_distance - hit.distance) > 1e-5f * hit.distance;
        const Parts parts = partsPast(dom, path, end, i, sel);
        const Reservoir kept = finalize(sel, 1);
        if (keeping) keeping->push_back({dom, kept});
        for (int k = 0; k < 3; k++) digested(sel.color[k]), digested(kept.f[k]), digested(sel.r.radiance[k]);
        digested(kept.w);
        through += exp(-absorbs * hit.distance);
        for (int k = 0; k < 3; k++) {
            const double y = parts.color[k] + parts.glow[k] + (resampled ? kept.f[k] * kept.w : sel.color[k])
                + (seen ? sel.glow[k] : 0);
            sum[k] += y, sum2[k] += y * y;
            if (furnace_ys && k == furnace_channel) furnace_ys->push_back(y);
        }
    }
    for (int k = 0; k < 3; k++)
        furnace_rgb[k] = sum[k] / N, furnace_rgb_se[k] = sqrt(fmax(sum2[k] / N - furnace_rgb[k] * furnace_rgb[k], 0) / N);
    const double mean = furnace_rgb[furnace_channel], se = furnace_se = furnace_rgb_se[furnace_channel];
    truth *= through / N;
    const bool ok = truth != truth || (fabs(mean - truth) < fmax(4 * se, 1e-4) && se <= fmax(error * truth, 1e-4));
    failed += !ok;
    printf("%-28s %.5f +- %.5f of %.5f%s\n", name, mean, se, truth, ok ? "" : "  FAILED");
    return mean;
}

// The kept escapes (type END_ENV, 3, at bit 12) of a furnace replayed onto their own domains: the same f where they
// shift
static void escapesReplayed(const char* name, const std::vector<std::pair<Domain, Reservoir>>& paths, int& failed) {
    int replayed = 0, unshifted = 0, bad = 0;
    for (const auto& [dom, r] : paths) {
        if ((r.path >> 12 & 7) != 3 || !(r.f[0] > 0)) continue;
        Selection sel = {};
        const Shift shift = walk_hook(dom, r, true, 1, &sel);
        if (!(shift.f[0] > 0)) unshifted++;
        else replayed++, bad += !(fabsf(shift.f[0] - r.f[0]) <= 1e-4f * r.f[0]);
    }
    failed += replayed == 0 || bad > 0;
    printf("%s, replayed: %d, %d differ, %d not shifted%s\n", name, replayed, bad, unshifted,
        replayed == 0 || bad > 0 ? "  FAILED" : "");
}

// The kept paths of a furnace, each replayed onto its own domain: those of another f; and those reconnected at a surface
static int misreplayed(const std::vector<std::pair<Domain, Reservoir>>& paths) {
    int bad = 0;
    for (const auto& [dom, r] : paths) {
        Selection sel = {};
        const Shift shift = walk_hook(dom, r, true, 1, &sel);
        bad += !(fabsf((shift.jac > 0 ? shift.f[0] / shift.jac : 0) - r.f[0]) <= 1e-4f * r.f[0]);
    }
    return bad;
}
static int reconnected(const std::vector<std::pair<Domain, Reservoir>>& paths) {
    int surfaces = 0;
    for (const auto& [dom, r] : paths) surfaces += (r.path >> 10 & 3) == 1;
    return surfaces;
}

// Path regeneration: restir_initial over an RW x RH image at one path per pixel, ReSTIR off, each pixel's samples in
// frames of their own against one launch whose walks take the further samples' work items; colours by item
static const unsigned RW = 6, RH = 4, RP = RW * RH, RS = 3, RF = 5;
static uint32_t regen_frame = 0, next_item = 0;
static bool regen = false, regen_restir = false;
static Vector<float, 4> item_colors[RP * RS];
static Reservoir item_reservoirs[RP * RS];
static int item_stores[RP * RS];
static const V regen_camera(0, 0, 3);
// Or an image of FILM^2 pixels that all look the same way, its light added up by channel, its resampled samples' too
static const unsigned FILM = 512;
static bool filming = false;
static unsigned film_samples = 1;
static V film_ray(0, 0, -1), film_light = ZERO;
Vector<uint32_t, 2> HookScene_renderSize_0() { return filming ? Vector<uint32_t, 2>(FILM, FILM) : Vector<uint32_t, 2>(RW, RH); }
uint32_t HookScene_frame_0() { return regen_frame; }
uint32_t HookScene_samples_0() { return film_samples; }
bool HookScene_restirUsed_0() { return regen_restir; }
bool fcptRegenerates() { return regen; }
uint32_t HookScene_takeItem_0() { return next_item < RP * RS ? next_item++ : 0xFFFFFFFFu; }
void HookScene_storePathColor_0(uint32_t item, Vector<float, 4> color) { item_colors[item] = color, item_stores[item]++; }
// Light's parting in a sum of the host's own, every fourth sample of the view that began at sample turns_from a turn
static bool parts_apart = false;
static uint32_t turns_from = 0;
static Vector<float, 4> item_partings[RP * RS];
static V film_parting = ZERO;
static float film_turns = 0;
bool fcptPartsApart() { return parts_apart; }
uint32_t HookScene_partingTurn_0(uint32_t k) { return (k - turns_from) % 4 ? 0xFFFFFFFFu : (k - turns_from) / 4; }
void HookScene_addParting_0(Vector<int32_t, 2> p, Vector<float, 4> parting) {
    if (filming) { film_parting = film_parting + V(parting.x, parting.y, parting.z), film_turns += parting.w; return; }
    auto& sum = item_partings[(regen_frame - RF) * RP + p.y * RW + p.x];
    sum = Vector<float, 4>(sum.x + parting.x, sum.y + parting.y, sum.z + parting.z, sum.w + parting.w);
}
void HookScene_storeParting_0(uint32_t item, Vector<float, 4> parting) { item_partings[item] = parting; }
bool fcptForesees(uint32_t) { return false; }
void HookScene_foretell_0(uint32_t, bool) {}
void HookScene_addColor_0(Vector<int32_t, 2> p, Vector<float, 4> color) {
    if (filming) { film_light = film_light + V(color.x, color.y, color.z); return; }
    const unsigned item = (regen_frame - RF) * RP + p.y * RW + p.x;
    item_colors[item] = color, item_stores[item]++;
}
void HookScene_storeReservoirInitial_0(Vector<int32_t, 2> p, Reservoir r, Hit) {
    if (filming) { if (r.w > 0) film_light = film_light + scaled(r.f, r.w); return; }
    const unsigned item = (regen_frame - RF) * RP + p.y * RW + p.x;
    item_reservoirs[item] = r;
}
// The last pixel is outside the image
bool HookScene_currentDomain_0(Vector<int32_t, 2> p, Domain* dom) {
    *dom = {};
    return filming || p.x != int(RW) - 1 || p.y != int(RH) - 1;
}
// The sample of seed at p: a ray through the pixel at a point of the seed, false where it misses
bool HookScene_storedDomainInitial_0(Vector<int32_t, 2> p, uint32_t seed, Domain* dom) {
    const Random u = pcg(seed), v = pcg(u.state);
    const V d((p.x + u.value) / RW - 0.5f, 0.5f - (p.y + v.value) / RH, -1);
    const V dir = filming ? film_ray : scaled(d, 1 / sqrtf(dotv(d, d)));
    const Hit hit = HookScene_traverseInstanceBVH_0(Ray{regen_camera, dir}, true, 1e30f, true, NO_HIT, true);
    *dom = {};
    dom->x0 = regen_camera, dom->x1 = regen_camera + scaled(dir, hit.distance), dom->hit = hit;
    // Its distance the camera's segment measures again
    dom->hit.distance = 0.5f * hit.distance;
    return hit.instance_index != 0xFFFFFFFFu;
}
V HookScene_missed_0(Vector<int32_t, 2> p, Domain, float scale) { return V(0.25f * p.x * scale, 0.5f * p.y * scale, scale); }
static int walk_calls = 0;
Shift HookScene_walkCallable_0(Domain dom, Reservoir r, bool replay, float scale, Selection* sel) {
    return walk_calls++, walk_hook(dom, r, replay, scale, sel);
}
Shift HookScene_walkRegenCallable_0(Domain dom, Reservoir r, float scale, Selection* sel) {
    return walk_calls++, walk_regen_hook(dom, r, scale, sel);
}
// Wavefront: a path kept at the walk loop's head between launches, by path, with its next hit's key
static WaveState_0 wave_states[RP];
static uint32_t wave_keys[RP];
void HookScene_waveSave_0(uint32_t path, WaveState_0 s, uint32_t key) {
    if (key != 0xFFFFFFFFu) wave_states[path] = s;
    wave_keys[path] = key;
}
void HookScene_waveLoad_0(uint32_t path, WaveState_0* s) { *s = wave_states[path]; }
static WaveRestir_0 wave_restirs[RP];
static ManifoldTrail_0 wave_trails[RP];
void HookScene_waveTrailSave_0(uint32_t path, ManifoldTrail_0 trail) { wave_trails[path] = trail; }
void HookScene_waveTrailLoad_0(uint32_t path, ManifoldTrail_0* trail) { *trail = wave_trails[path]; }
void HookScene_waveSaveRestir_0(uint32_t path, WaveRestir_0 s) { wave_restirs[path] = s; }
void HookScene_waveLoadRestir_0(uint32_t path, WaveRestir_0* s) { *s = wave_restirs[path]; }
uint32_t HookScene_waveKey_0(Hit hit) { return hit.instance_index == 0xFFFFFFFFu ? 1000u : hit.instance_index; }
// Each pixel's colour by restir_initial, then by the wave split at every loop head (stop 1, 2, ...: one launch per
// vertex, paths resumed in reverse order), compared bit for bit
static int waved(V center, const Medium& clear, const char* what, const std::vector<Shape>* shapes) {
    scene = {{center, 1, false, lambert(0.8f, 0), 1, false, clear},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, lambert(0.5f, 2), 1, false, clear}};
    if (shapes) scene = *shapes;
    bounces = 6;
    memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);
    memset(item_reservoirs, 0, sizeof item_reservoirs), memset(item_partings, 0, sizeof item_partings);
    for (regen_frame = RF; regen_frame < RF + RS; regen_frame++)
        for (unsigned i = 0; i < RP; i++) restir_initial_hook(Vector<uint32_t, 3>(i % RW, i / RW, 0));
    Vector<float, 4> own[RP * RS], own_partings[RP * RS];
    Reservoir own_r[RP * RS];
    memcpy(own, item_colors, sizeof own), memcpy(own_r, item_reservoirs, sizeof own_r);
    memcpy(own_partings, item_partings, sizeof own_partings), memset(item_partings, 0, sizeof item_partings);
    memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);
    memset(item_reservoirs, 0, sizeof item_reservoirs);
    int launches = 0, suspended = 0;
    for (regen_frame = RF; regen_frame < RF + RS; regen_frame++) {
        for (unsigned i = 0; i < RP; i++) wave_hook(i, false, 1), launches++;
        for (unsigned stop = 2; stop < 64; stop++) {
            bool any = false;
            for (unsigned j = RP; j-- > 0;) if (wave_keys[j] != 0xFFFFFFFFu) wave_hook(j, true, stop), any = true, suspended++;
            if (!any) break;
        }
    }
    int unequal = 0, stores = 0;
    for (unsigned i = 0; i < RP * RS; i++)
        unequal += memcmp(&own[i], &item_colors[i], sizeof own[i]) != 0
            || memcmp(&own_partings[i], &item_partings[i], sizeof own_partings[i]) != 0
            || (regen_restir && memcmp(&own_r[i], &item_reservoirs[i], sizeof own_r[i]) != 0), stores += item_stores[i] > 1;
    const bool ok = unequal == 0 && stores == 0 && suspended > 0;  // Paths resumed, else nothing was tested
    printf("wavefront%s: %d of %u pixels' colours unequal to restir_initial's, %d stored twice, %d resumptions%s\n", what,
        unequal, RP * RS, stores, suspended, ok ? "" : "  FAILED");
    return !ok;
}

// Each item's colour by its own frame's launch, then by one launch's regeneration, compared bit for bit
static int regenerated(V center, const Medium& clear, const char* what = "",
    const std::vector<Shape>* shapes = nullptr, unsigned most = 6) {
    scene = {{center, 1, false, lambert(0.8f, 0), 1, false, clear},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, lambert(0.5f, 2), 1, false, clear}};
    if (shapes) scene = *shapes;
    bounces = most, walk_calls = 0;
    memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);  // Of a row before
    memset(item_partings, 0, sizeof item_partings);
    for (regen_frame = RF; regen_frame < RF + RS; regen_frame++)
        for (unsigned i = 0; i < RP; i++) restir_initial_hook(Vector<uint32_t, 3>(i % RW, i / RW, 0));
    Vector<float, 4> own[RP * RS], own_partings[RP * RS];
    memcpy(own, item_colors, sizeof own), memcpy(own_partings, item_partings, sizeof own_partings);
    // A turn weighs 1 in every pixel within the image, where nothing parts as well; all were parted where none is asked
    float turns = 0;
    int partings = 0;
    for (const auto& parting : own_partings) turns += parting.w, partings += parting.x != 0;
    const int walked = walk_calls;
    int stores = 0, unequal = 0;
    for (unsigned i = 0; i < RP * RS; i++) stores += item_stores[i] > 1;
    memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);
    regen = true, regen_frame = RF, next_item = RP, walk_calls = 0;
    // In whole groups of 8 x 8 threads, some past the image's edges
    for (unsigned i = 0; i < 64; i++) restir_initial_regen_hook(Vector<uint32_t, 3>(i % 8, i / 8, 0));
    regen = false;
    for (unsigned i = 0; i < RP * RS; i++)
        unequal += memcmp(&own[i], &item_colors[i], sizeof own[i]) != 0
            || memcmp(&own_partings[i], &item_partings[i], sizeof own_partings[i]) != 0, stores += item_stores[i] != 1;
    const bool ok = turns == (parts_apart ? RP - 1 : 0) && (partings > 0) == parts_apart && unequal == 0 && stores == 0 && next_item == RP * RS && walk_calls < walked && walked > int(RP);
    printf("regenerated paths%s: %d of %u items unequal to their own launch's, %d not stored once, %d paths walked by"
        " %d walks%s\n", what, unequal, RP * RS, stores, walked, walk_calls, ok ? "" : "  FAILED");
    return !ok;
}

// What a ball of radius 1 returns of an even sky to furnace's rays from 3 away within 0.3 of its center, by a walk apart
// from FlexKernels: isotropic steps of mean length path, each keeping albedo, behind a smooth face of an IOR
static double simulated(double path, double albedo, double ior) {
    std::mt19937_64 generator(1);
    std::uniform_real_distribution<double> uniform(0, 1);
    const auto reflects = [&](double c, double n) {  // n = n_i / n_t
        const double t2 = 1 - n * n * (1 - c * c), t = sqrt(fmax(t2, 0));
        const double s = (n * c - t) / (n * c + t), p = (c - n * t) / (c + n * t);
        return t2 <= 0 || uniform(generator) < (s * s + p * p) / 2;
    };
    const int N = 1 << 18;
    double sum = 0;
    for (int i = 0; i < N; i++) {
        const double z = 1 - uniform(generator) * (1 - cos(0.3)), r = sqrt(1 - z * z), l = 3 * z - sqrt(1 - 9 * r * r);
        // In the plane of the ray and the center: the point met, the ray's cosine there, refracted about the normal
        double at[3] = {l * r, 0, 3 - l * z}, d[3] = {r, 0, -z}, kept = 1;
        const double c = -(at[0] * d[0] + at[2] * d[2]);
        bool within = !reflects(c, 1 / ior);
        const double bend = c / ior - sqrt(1 - (1 - c * c) / (ior * ior));
        for (int k = 0; k < 3; k++) d[k] = d[k] / ior + bend * at[k];
        while (within) {
            const double b = at[0] * d[0] + at[1] * d[1] + at[2] * d[2];
            const double out = -b + sqrt(fmax(b * b + 1 - at[0] * at[0] - at[1] * at[1] - at[2] * at[2], 0));
            const double step = fmin(out, -path * log(1 - uniform(generator)));
            for (int k = 0; k < 3; k++) at[k] += step * d[k];
            if (step < out) {
                const double up = 1 - 2 * uniform(generator), turn = 2 * M_PI * uniform(generator);
                d[0] = sqrt(1 - up * up) * cos(turn), d[1] = sqrt(1 - up * up) * sin(turn), d[2] = up, kept *= albedo;
                within = kept > 1e-5;
                if (!within) kept = 0;
            } else {
                const double facing = at[0] * d[0] + at[1] * d[1] + at[2] * d[2];
                within = reflects(facing, ior);
                for (int k = 0; within && k < 3; k++) d[k] -= 2 * facing * at[k];
            }
        }
        sum += kept;
    }
    return sum / N;
}
// Objects hidden from kinds of rays, met by the others alone: a lamp's light behind them by the shadow rays' switch, the
// sky's by it for diffuse rays and a medium's, else by their own, whichever samples bring it
static void hiddenKinds(int& failed) {
    const V camera(0, 0, 3);
    const Medium none = {ZERO, ZERO}, fog = {scaled(ONE, 2), scaled(ONE, 2)};
    double camera_passes = 0, glass[2];  // Of the fog's chords, over the cone furnace aims into
    for (int i = 0; i < 100000; i++) {
        const double z = 1 - (i + 0.5) / 100000 * (1 - cos(0.3)), chord = 1 - 9 * (1 - z * z);
        camera_passes += exp(-4 * sqrt(fmax(chord, 0))) / 100000;
    }
    veils = true;
    for (int way = 0; way < 6; way++) {  // Summed and resampled, the sky sampled and not, and the last vertex's
        resampled = way % 2, summing = !resampled, cdf = way / 2 != 1, bounces = way < 4 ? 64 : 0;
        printf("hidden from kinds of rays, %s, the sky %ssampled, %u bounces\n", resampled ? "resampled" : "summed",
            cdf ? "" : "un", bounces);
        // A black shell about a grey ball under a sky, by the kinds it is hidden from and whether it casts shadows
        const auto shelled = [&](const char* name, const Shape& ball, uint32_t veiled, bool unshadowed, double due,
            float coverage = 1) {
            scene = {ball, {ZERO, 5, false, lambert(0, 0), coverage, false, none}};
            scene[1].veiled = veiled, scene[1].unshadowed = unshadowed;
            return furnace(name, camera, ZERO, 0.3f, due, failed);
        };
        const Shape grey = {ZERO, 1, false, lambert(0.6f, 0), 1, false, none};
        shelled("  grey ball, all", grey, 1, true, 0.6);
        shelled("  grey ball, Shadow on", grey, 1, false, 0);
        shelled("  grey ball, a half clear shell", grey, 1, false, 0.3, 0.5f);
        shelled("  grey ball, hidden from glossy", grey, 2, false, 0);
        for (const float roughness : {0.0f, 0.05f, 0.5f}) {
            Shape metal = grey;
            metal.material = lambert(0.6f, 0), metal.material.metallic = 1, metal.material.roughness = roughness;
            printf("  roughness %.2f\n", roughness);
            const double bare = shelled("  metal, bare", metal, 15, true, NAN);
            failed += !(bare > 0.3);
            shelled("  metal, Shadow on", metal, 2, false, bare);
            shelled("  metal, a half clear shell", metal, 2, false, bare, 0.5f);
            shelled("  metal, hidden from diffuse", metal, 1, false, 0);
            shelled("  metal, seen, Shadow off", metal, 1, true, 0);
        }
        if (bounces) {
            // Fog in a clear ball: its light by the sky is its phase rays', by the shadow rays' switch
            Shape cloud = {ZERO, 1, false, dielectric(1), 1, true, fog};
            const double bare = shelled("  fog, bare", cloud, 15, true, NAN);
            failed += !(bare > 0.3);
            shelled("  fog, Shadow on, seen through", cloud, 12, false, 0);
            // Fog hidden from its own scattered rays, which leave it at once: what scatters meets the sky, what passes a
            // black shell. And dark glass hidden from the rays it reflects and transmits, as clear as without it
            scene = {cloud, {ZERO, 5, false, lambert(0, 0), 1, false, none}};
            scene[0].veiled = 8, scene[0].unshadowed = scene[1].unshadowed = true, scene[1].veiled = 8;
            furnace("  fog, once scattered", camera, ZERO, 0.3f, 1 - camera_passes, failed, 0, 0.02);
            for (const bool hidden : {false, true}) {
                scene = {{ZERO, 1, false, dielectric(1.5f), 1, true, {ZERO, scaled(ONE, 5)}}};
                scene[0].veiled = hidden ? 6 : 0;
                glass[hidden] = furnace(hidden ? "  dark glass, never inside" : "  dark glass", camera, ZERO, 0.3f, NAN, failed);
            }
            failed += !(glass[0] < 0.1 && glass[1] > 0.99);
            // Skin keeps its light whatever kinds it is hidden from but the camera's: within it the light meets its face
            subsurface = seen = true;
            for (const float ior : {1.4f, 1.0f}) for (const uint32_t veiled : {0u, 1u, 2u, 4u, 8u}) {
                const double skin = simulated(0.1, 0.95, ior);
                scene = {{ZERO, 1, false, dielectric(ior), 1, true, {scaled(ONE, 9.5f), scaled(ONE, 10), 0x1p-11f}}};
                scene[0].veiled = veiled;
                furnace(veiled == 0 ? "  skin" : veiled == 1 ? "  skin, hidden from diffuse" : veiled == 2
                    ? "  skin, hidden from glossy" : veiled == 4
                    ? "  skin, hidden from transmitted" : "  skin, hidden from scattered", camera, ZERO, 0.3f, skin, failed);
            }
            subsurface = seen = false;
            // A glowing shell is met by the kinds it isn't hidden from alone
            sky = 0;
            for (const uint32_t veiled : {1u, 2u}) {
                scene = {grey, {ZERO, 5, true, lambert(0, 1), 1, false, none}};
                scene[1].veiled = veiled, scene[1].unshadowed = true;
                furnace("  grey ball, a glowing shell", camera, ZERO, 0.3f, veiled == 1 ? 0 : 0.6, failed);
            }
            sky = 1;
        }
        // What a rough face's facets bounce on of the sampled sky stops at a wall as all else does: rough glass and brushed
        // metal under half a sky, the rest behind black, by the same light where a ball elsewhere is hidden from glossy rays
        if (cdf) for (const bool brushed : {false, true}) {
            Shape rough = grey, wall = {ZERO, 5, false, lambert(0, 0), 1, false, none}, elsewhere = grey;
            rough.material = Material{ONE, ZERO, 0.8f, brushed ? 1.0f : 0.0f, brushed ? 0.0f : 1.0f, 1.5f, ONE, ONE, 1, ZERO,
                ZERO, 0.5f, brushed ? 0.8f : 0.0f, 0, V(0, 0, 1)};
            wall.cap = 0, elsewhere.center = V(40, 0, 0);
            double seen_by[2];
            for (const bool hidden : {false, true}) {
                veils = hidden, elsewhere.veiled = 2 * hidden, scene = {rough, wall, elsewhere};
                seen_by[hidden] = furnace(brushed ? "  brushed metal, half a sky" : "  rough glass, half a sky", V(2.1f, 0, 2.1f),
                    ZERO, 0.3f, NAN, failed);
            }
            const bool ok = seen_by[0] > 1e-3 && fabs(seen_by[1] - seen_by[0]) < 2e-3 * seen_by[0];
            printf("  an object elsewhere hidden from glossy rays: %.5f, not hidden %.5f%s\n", seen_by[1], seen_by[0], ok ? "" : "  FAILED");
            failed += !ok;
        }
        // A grey room about a lamp within a black globe: by the shadow rays' switch however small the lamp
        sky = 0, lamp_sampled = true;
        for (const float radius : {4.0f, 0.2f, 0.02f}) for (const bool unshadowed : {true, false}) {
            lamp_radius = radius, lamp_glow = 25 / (radius * radius);  // The largest met by as many rays as sampled
            scene = {{LAMP, 5, true, lambert(0.6f, 0), 1, false, none}, {LAMP, 4.5f, false, lambert(0, 0), 1, false, none}};
            scene[1].veiled = 1, scene[1].unshadowed = unshadowed;
            printf("  radius %.2f\n", radius);
            furnace("  lamp in a globe", LAMP + V(0, 0, 4.8f), LAMP + V(0.1f, 0, 5.8f), 0.3f,
                !unshadowed ? 0 : bounces ? 1.5 : 0.6, failed);
        }
        // The lamp hidden itself from kinds of rays lights by the others alone, by its samples as by the rays that meet it:
        // a grey ball, a mirror and rough metal, fog, and skin, diffuse by its kind but for its face's reflection, left out
        // where it has one. The light of a lamp hidden from glossy rays is the open lamp's
        for (const float radius : {2.0f, 0.2f, 0.0f}) {  // Of no size, no ray meets it, nor does a mirror
            lamp_radius = radius, lamp_glow = radius > 0 ? 25 / (radius * radius) : 25.0f;
            printf("  radius %.2f\n", radius);
            for (int body = 0; body < (bounces > 0 ? 7 : 3); body++) {
                const char* names[] = {"  matte", "  mirror", "  rough metal", "  fog", "  skin", "  skin, smooth face",
                    "  skin, rough face"};
                const uint32_t sees[] = {1, 2, 2, 8, 1, 1, 1};
                Shape shape = {LAMP - V(0, 0, 3), 0.5f, false, body == 3 ? dielectric(1) : lambert(0.6f, 0), 1, body == 3, body == 3 ? fog : none};
                if (body == 1 && radius == 0 || body == 5 && radius < 2) continue;  // Few rays or none meet it
                subsurface = seen = body > 3;
                if (subsurface) shape.material = dielectric(body == 4 ? 1 : 1.4f), shape.encloses = true,
                    shape.volume = {scaled(ONE, 9.5f), scaled(ONE, 10), 0x1p-11f};
                if (body == 6) shape.material.roughness = 0.5f;
                if (body == 1 || body == 2) shape.material.metallic = 1, shape.material.roughness = body == 1 ? 0 : 0.5f;
                double open = NAN;
                for (const uint32_t veiled : {body > 4 ? 2u : 0u, 15u - sees[body], 15u}) {
                    lamp_veiled = veiled, scene = {shape};
                    printf("  %s, the lamp hidden from kinds %u\n", names[body], veiled);
                    const double lit = furnace(names[body], LAMP + V(0, 2.5f, -3), shape.center + V(0, 0, 0.41f), 0.03f,
                        veiled < 3 ? NAN : veiled == 15 ? 0 : open, failed, 0, 0.1);
                    if (veiled < 3 && !(lit > 1e-3)) printf("  dark  FAILED\n"), failed++;
                    if (veiled < 3) open = lit;
                }
            }
        }
        // Rough glass, what its facets bounce on too, met once: a lamp before it by its glossy rays alone, one within it by
        // those it transmits
        if (!bounces) for (const bool within : {false, true}) for (const float radius : {0.2f, 0.0f}) {
            lamp_radius = radius, lamp_glow = 25 / fmaxf(radius * radius, 1e-2f);
            Shape glass = {within ? LAMP : LAMP - V(0, 0, 3), within ? 1.0f : 0.5f, false, dielectric(1.5f), 1, false, none};
            glass.material.roughness = 0.8f;
            double open = NAN;
            for (const uint32_t veiled : {0u, within ? 2u : 4u, within ? 4u : 2u}) {
                lamp_veiled = veiled, scene = {glass};
                printf("  rough glass, a lamp of radius %.1f %s it, hidden from kinds %u\n", radius, within ? "within" : "before", veiled);
                const double lit = within ? furnace("  rough glass, lamp within", LAMP + V(0, 0, 3), LAMP, 0.1f,
                    !veiled ? NAN : veiled == 4 ? 0 : open, failed, 0, 0.1) : furnace("  rough glass, lamp before", LAMP + V(0, 2.5f, -3),
                    glass.center + V(0, 0, 0.41f), 0.03f, !veiled ? NAN : veiled == 2 ? 0 : open, failed, 0, 0.1);
                if (!veiled && !(lit > 1e-4)) printf("  dark  FAILED\n"), failed++;
                if (!veiled) open = lit;
            }
        }
        subsurface = seen = false, lamp_veiled = 0, sky = 1, lamp_sampled = false, lamp_radius = lamp_glow = 0;
    }
    veils = resampled = summing = false, cdf = true, bounces = 64;
}

// A ball of rough glass, or of brushed metal, as a mix of two shares of the same is that ball: under a small lamp of one
// light sample and of rays that may hit it, its light as bright and as calm, the errors of equal paths alike
static void sameMixed(int& failed) {
    sky = 0, cdf = false, lamp_sampled = true, bounces = 6, camera_fog = {ZERO, ZERO};
    fkClosureMaterial = closureMaterial, fkClosureWeight = closureWeight;
    Material brushed = lambert(1, 0);
    brushed.metallic = 1, brushed.anisotropy = 0.8f, brushed.tangent = V(0, 0, 1), brushed.roughness = 0.8f;
    Material glass = dielectric(1.5f);
    glass.roughness = 0.8f;
    for (const Material& m : {glass, brushed}) for (const float radius : {0.3f, 0.02f}) {
        lamp_radius = radius, lamp_glow = 1 / (radius * radius);
        scene = {{ZERO, 1, false, m, 1, false, {ZERO, ZERO}}};
        printf("rough %s, a lamp of radius %g\n", m.metallic > 0 ? "brushed metal" : "glass", radius);
        const double whole = furnace("  alone", V(1, 0, 3), ZERO, 0.3f, NAN, failed), se = furnace_se;
        closure_mats[0] = closure_mats[1] = m, closure_weights[0] = 0.7f, closure_weights[1] = 0.3f, closure_count = 2;
        const double mixed = furnace("  mixed with itself", V(1, 0, 3), ZERO, 0.3f, NAN, failed);
        closure_count = 0;
        const bool ok = whole > 0 && fabs(mixed - whole) < 4 * hypot(se, furnace_se) && furnace_se < 1.5 * se;
        failed += !ok;
        printf("  the mix's error %.2f times its own%s\n", furnace_se / se, ok ? "" : "  FAILED");
    }
    lamp_radius = lamp_glow = 0, lamp_sampled = false, cdf = true, sky = 1;
}

// Under a wide lamp overhead a ball of half matte, half rough metal is as bright by light samples and rays together as by rays
// alone, resampled too
static void metalMixed(int& failed) {
    Material metal = lambert(1, 0);
    metal.metallic = 1, metal.roughness = 0.7f;
    fkClosureMaterial = closureMaterial, fkClosureWeight = closureWeight, closure_count = 2;
    closure_mats[0] = lambert(1, 0), closure_mats[1] = metal, closure_weights[0] = closure_weights[1] = 0.5f;
    sky = 0, cdf = false, bounces = 6, camera_fog = {ZERO, ZERO}, lamp_radius = 1.5f, lamp_glow = 1, furnace_paths = 1 << 19;
    scene = {{ZERO, 1, false, metal, 1, false, {ZERO, ZERO}}};
    double lit[3], se[3];
    for (int way = 0; way < 3; way++) {
        lamp_sampled = way > 0, resampled = way > 1, summing = !resampled;
        lit[way] = furnace("matte and rough metal", V(1.4f, 0, 0), ZERO, 0.01f, NAN, failed), se[way] = furnace_se;
    }
    for (int way = 1; way < 3; way++) {
        const bool ok = fabs(lit[way] - lit[0]) < 4 * hypot(se[way], se[0]);
        failed += !ok;
        printf("  light samples and rays over rays alone%s: %.4f%s\n", way > 1 ? ", resampled" : "", lit[way] / lit[0], ok ? "" : "  FAILED");
    }
    resampled = summing = lamp_sampled = false, closure_count = 0, lamp_radius = lamp_glow = 0, cdf = true, sky = 1, furnace_paths = 1 << 17;
}

// FK #312: mixed closures containing dispersive glass must trigger spectral splitting in PT and ReSTIR even when
// the merged surface.material.dispersion is <= 0 (e.g. blended with a thin-walled -1 closure)
static void mixedDispersion(int& failed) {
    const Medium none = {ZERO, ZERO};
    const V saved_lamp = lamp_pos;
    fkClosureMaterial = closureMaterial, fkClosureWeight = closureWeight;
    sky = 0, cdf = false, bounces = 6, lamp_pos = V(-1.50f, 0, -4.0f), lamp_radius = 0.28f, lamp_glow = 50, lamp_sampled = false, furnace_paths = 1 << 15;
    for (const float rough : {0.0f, 0.25f}) {
        Material c_thin = dielectric(1.5f); c_thin.roughness = 0.25f, c_thin.dispersion = -1.0f;
        Material c_disp = dielectric(1.5f); c_disp.roughness = rough, c_disp.dispersion = 0.1f;
        Material blended = c_disp; blended.dispersion = -0.45f;
        closure_mats[0] = c_thin, closure_mats[1] = c_disp, closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
        double rgb[4][3], se[4][3];
        for (int mode = 0; mode < 4; mode++) {
            const bool is_ctrl = (mode & 1) == 0, is_restir = (mode & 2) != 0;
            resampled = is_restir, summing = !is_restir;
            scene = {{ZERO, 1, false, is_ctrl ? c_disp : blended, 1, true, none}};
            furnace("  ", V(0, 0, 3), V(0.55f, 0, 0), 0.02f, NAN, failed);
            for (int c = 0; c < 3; c++) rgb[mode][c] = furnace_rgb[c], se[mode][c] = furnace_rgb_se[c];
        }
        for (int is_restir : {0, 1}) {
            const int ctrl = is_restir * 2, got = ctrl + 1;
            const double br_ctrl = rgb[ctrl][2] - rgb[ctrl][0], br_got = rgb[got][2] - rgb[got][0];
            const double br_se = hypot(hypot(se[ctrl][2], se[ctrl][0]), hypot(se[got][2], se[got][0]));
            bool ok = br_ctrl > 0.015 && br_got > 0.015 && fabs(br_got - br_ctrl) < 4 * br_se + 0.005;
            for (int c = 0; c < 3; c++) ok = ok && fabs(rgb[got][c] - rgb[ctrl][c]) < 4 * hypot(se[got][c], se[ctrl][c]) + 0.01;
            failed += !ok;
            printf("mixed dispersion r=%g %s: B-R %.4f vs ctrl %.4f (RGB %.4f,%.4f,%.4f)%s\n", rough,
                is_restir ? "ReSTIR" : "PT", br_got, br_ctrl, rgb[got][0], rgb[got][1], rgb[got][2], ok ? "" : "  FAILED");
        }
    }
    lamp_pos = saved_lamp, resampled = summing = lamp_sampled = false, closure_count = 0, lamp_radius = lamp_glow = 0, cdf = true, sky = 1, furnace_paths = 1 << 17;
}

// Skin, fog of it, a body that only absorbs and glass of two tints, a white sky about them, seen through a ball of glass that
// parts light: as through one that parts none, for no tint and no medium is another past it, but for what the ball itself
// reflects, of its index at each wavelength, some 0.013 more of blue. A body that stops all light tells that share
static void behindParting(int& failed) {
    const Medium none = {ZERO, ZERO}, within[5] = {{ZERO, scaled(ONE, 1000)}, {V(18, 9, 9), V(20, 20, 50), 0x1p-11f},
        {V(3.6f, 1.8f, 1.8f), V(4, 4, 10)}, {ZERO, V(0.1f, 0.5f, 2)}, none};
    const char* names[5] = {"black", "skin", "fog", "absorbing", "tinted"};
    const uint32_t limits = fkBounceLimits;
    fkBounceLimits = 0x1F000000u | 12u << 18 | 12u << 12 | 4u << 6 | 4u, bounces = 12, sky = 1;
    cdf = subsurface = seen = summing = true, resampled = false;
    Material parting = dielectric(1.5f), tinted = dielectric(1.5f);
    tinted.albedo = V(0.75f, 0.4f, 0.05f);
    double more[3], more_se[3];
    for (int body = 0; body < 5; body++) {
        double plain[3], plain_se[3];
        for (const float spread : {0.0f, 0.1f}) {
            parting.dispersion = spread;
            scene = {{V(0, 0, 3), 0.8f, false, parting, 1, true, none},
                {ZERO, 1, false, body == 4 ? tinted : dielectric(1.4f), 1, body < 4, within[body]}};
            furnace(spread == 0 ? "through a ball of glass" : "  that parts light", V(0, 0, 6), V(0, 0, 3), 0.1f, NAN, failed);
            for (int k = 0; k < 3 && spread == 0; k++) plain[k] = furnace_rgb[k], plain_se[k] = furnace_rgb_se[k];
        }
        for (int k = 0; k < 3; k++) {
            const double got = furnace_rgb[k], error = hypot(plain_se[k], furnace_rgb_se[k]);
            if (body == 0) { more[k] = got - plain[k], more_se[k] = error; continue; }
            const double due = plain[k] + more[k];
            const bool same = fabs(got - due) < 0.015 * due + 3 * hypot(error, more_se[k]);
            failed += !same;
            printf("%s behind it, %c: %.4f +- %.4f of %.4f%s\n", names[body], "rgb"[k], got, furnace_rgb_se[k], due,
                same ? "" : "  FAILED");
        }
    }
    fkBounceLimits = limits, cdf = subsurface = seen = summing = false;
}

// Two saturated balls of glass that parts light in line before a lamp, met past fog or a diffuse wall: the three colours of
// a path from there on and their parts bring what every path's parts bring, summed and by the resampled sample, whose light
// past its reconnection is of one wavelength; parting next to none, what plain glass brings, path by path, but for as little
// as the parting itself. Then kept paths moved to a pixel that
// sees another colour first, a wall's or thin glass's: they bring there what its own path of the same seed does, whether
// it meets the glass before its reconnection, at it or past it
static void widelyScattered(int& failed) {
    const V camera(0, 0, 3);
    const Medium none = {ZERO, ZERO}, fog = {V(0.25f, 0.2f, 0.15f), V(0.25f, 0.2f, 0.15f)};
    Material wall = lambert(0.7f, 0), glass = dielectric(1.5f), cover = dielectric(1.4f);
    glass.albedo = V(0.8f, 0.2f, 0.1f), cover.albedo = V(1, 0.5f, 0.2f);
    const auto room = [&](float parting, float rough) {
        glass.dispersion = cover.dispersion = parting, glass.roughness = rough;
        scene = {{ZERO, 6, true, wall, 1, false, none}, {V(2.5f, 0, 0), 1, false, glass, 1, false, none},
            {V(4.6f, 0.3f, 0), 0.8f, false, cover, 1, false, none}, {V(4.6f, 0.3f, 0), 0.5f, false, lambert(0, 6), 1, false, none}};
    };
    const auto walked = [&](int i, V dir, bool chosen, Domain& dom, Reservoir& kept, V& color) {
        const Hit hit = HookScene_traverseInstanceBVH_0(Ray{camera, dir}, true, 1e30f, true, NO_HIT, true);
        dom = {camera, camera + scaled(dir, hit.distance), hit};
        Reservoir r = {};
        r.seed = hash(5 * i + 2), r.path = stratumOf(i);
        Selection sel = {};
        sel.random_state = hash(5 * i + 3), sel.sums = !chosen;
        const float end = walk_hook(dom, r, false, 1, &sel).jac;
        kept = finalize(sel, 1);
        color = sel.glow + (chosen ? kept.w > 0 ? scaled(kept.f, kept.w) : ZERO : sel.color);
        const Parts parts = partsPast(dom, r, end, i, sel);
        color = color + parts.color + parts.glow;
        return end;
    };
    const float before[] = {sky, sun_intensity};
    const V sun_before = sun_pos;
    bounces = 12, fkBounceLimits = 0x1F7DF7DFu, sky = 0.05f, sun = true, sun_pos = V(0, 5, 0), sun_intensity = 2, cdf = true;
    // The mean of 2^26 and 2^23 paths by 79fbc8db, whose every path past such glass has its parts. The kernels before it
    // multiplied the parts' tints at one wavelength, not in three colours as plain glass does, which brought less red here
    const double dues[2][3] = {{0.15208, 0.11030, 0.08689}, {0.17189, 0.12569, 0.09258}},
        errors[2][3] = {{0.00015, 0.00008, 0.00007}, {0.00037, 0.00022, 0.00016}};
    Domain dom;
    for (const int past_wall : {0, 1}) {
        camera_fog = past_wall ? none : fog;
        for (const char* way : {"summed", "resampled", "parting 1e-5 less plain"}) {
            const bool chosen = way[0] == 'r', least = way[0] == 'p';
            const int N = least ? 1 << 19 : 1 << 20;
            double sums[3] = {}, squares[3] = {};
            int with_parts = 0;
            for (int i = 0; i < N; i++) {
                const Random u = pcg(hash(5 * i + 1)), v = pcg(u.state);
                const V dir = normv(V((u.value - 0.5f) * 0.4f, (v.value - 0.5f) * 0.4f, -1));
                Reservoir kept;
                V y, plain = ZERO;
                room(least ? 1e-5f : 0.1f, 0);
                with_parts += walked(i, dir, chosen, dom, kept, y) > 0;
                if (least) room(0, 0), walked(i, dir, chosen, dom, kept, plain);
                for (int c = 0; c < 3; c++) sums[c] += double(y[c] - plain[c]) / N,
                    squares[c] += double(y[c] - plain[c]) * (y[c] - plain[c]) / N;
            }
            bool wrong = !with_parts;
            printf("glass past %s, %s:", past_wall ? "a wall" : "fog", way);
            for (int c = 0; c < 3; c++) {
                const double se = sqrt((squares[c] - sums[c] * sums[c]) / N), due = least ? 0 : dues[past_wall][c];
                wrong |= !(fabs(sums[c] - due) < 4 * hypot(se, least ? 1e-5 * dues[past_wall][c] : errors[past_wall][c])
                    && se < 0.02 * dues[past_wall][c]);
                printf(least ? " %.1e +- %.1e of %.0f," : " %.5f +- %.5f of %.5f,", sums[c], se, due);
            }
            failed += wrong;
            printf(" %d with parts%s\n", with_parts, wrong ? "  FAILED" : "");
        }
    }
    long alike[4] = {}, differ[4] = {}, lost = 0;
    camera_fog = none;
    for (const bool clear : {false, true}) {
        Material first = clear ? dielectric(1.5f) : lambert(1, 0);
        first.dispersion = clear ? 0.005f : 0;
        const auto view = [&](int k) {
            first.albedo = k ? V(0.2f, 0.5f, 0.8f) : V(0.8f, 0.4f, 0.2f);
            room(0.1f, 0.2f), scene.push_back({ZERO, 0.05f, false, first, 1, false, none});
        };
        for (int i = 0; i < 1 << 19; i++) {
            Reservoir kept[2];
            V color;
            for (const int k : {0, 1}) view(k), walked(i, normv(V(0.004f, 0.002f, -3)), true, dom, kept[k], color);
            const Reservoir &x = kept[0], &y = kept[1];
            if (!(x.w > 0 && y.w > 0 && x.path == y.path && x.jac == y.jac && x.dir[0] == y.dir[0])) continue;
            Selection none_kept = {};
            const Shift moved = walk_hook(dom, x, true, 1, &none_kept);
            alike[x.path >> 23 & 3]++, lost += !(moved.jac > 0);
            float off = 0;
            for (int c = 0; c < 3; c++) off = fmaxf(off, fabsf(moved.f[c] / moved.jac - y.f[c]));
            differ[x.path >> 23 & 3] += moved.jac > 0 && !(off <= 2e-3f * (fabsf(y.f[0]) + fabsf(y.f[1]) + fabsf(y.f[2])));
        }
    }
    // But few that meet the first ball again, whose colour was another; none of one wavelength before its reconnection
    bool wrong = lost > 0 || alike[1];
    for (const int k : {0, 2, 3}) wrong |= alike[k] < 1000 || differ[k] > 2e-4 * alike[k];
    failed += wrong;
    printf("moved to another first colour: %ld by no parting glass, %ld of one wavelength, %ld of none past such glass, %ld with it "
        "past the reconnection; %ld not moved, %ld %ld %ld %ld differ%s\n", alike[0], alike[1], alike[2], alike[3], lost,
        differ[0], differ[1], differ[2], differ[3], wrong ? "  FAILED" : "");
    sky = before[0], sun = false, sun_pos = sun_before, sun_intensity = before[1];
}

// A light past a shape that shadow rays pass by reaches a surface by its light samples alone, whole, however strong another
// light is, by which the tree picks it seldom and a path's weight took its place
static void pastShadowless(int& failed) {
    const Medium none = {ZERO, ZERO};
    camera_fog = none, sun = false, bounces = 64, fkBounceLimits = 0x1F7DF7DFu, shadowless = true;
    // A grey room about a lamp within a black globe: its wall lit alike all over, by the lamp, 1, and by itself but for the
    // globe's share r^2 / R^2, which its rays meet: a small lamp, and one so wide that a bounce would find it as often as its
    // sample, as one of little light beside others would
    struct Room { float wide, globe, lamp; };
    // And the globe one of the caustics' casters, whose bent light alone they bring
    for (const bool casts : {false, true}) for (const bool kept : {false, true}) for (const Room room : {Room{5, 0.21f, 0.2f}, Room{2.5f, 2.1f, 2}}) {
        manifold_on = casts, resampled = kept, summing = !kept, cdf = false;
        const float R = room.wide;
        scene = {{LAMP, R, true, lambert(0.6f, 0), 1, false, none}, {LAMP, room.globe, false, lambert(0, 0), 1, false, none}};
        scene[1].unshadowed = true, lamp_sampled = true, lamp_radius = room.lamp, lamp_glow = R * R / (room.lamp * room.lamp), sky = 0;
        char name[80];
        snprintf(name, sizeof name, "lamp of %.1f in a globe%s, %s", room.lamp, casts ? " that casts caustics" : "", kept ? "resampled" : "summed");
        furnace(name, LAMP + V(0, 0, 0.92f * R), LAMP + V(1, 0, 0.92f * R + 1), 0.3f, 0.6 / (1 - 0.6 * (1 - room.globe * room.globe / (R * R))), failed);
    }
    manifold_on = false;
    // The globe half clear, before a lamp that casts no shadow: whole by its samples, not once more by the paths let through. Or
    // black and hidden from diffuse rays, which reach the lamp as its samples do: each by its share
    for (const bool kept : {false, true}) for (const Room room : {Room{5, 0.21f, 0.2f}, Room{2.5f, 2.1f, 2}}) for (const bool hides : {false, true}) {
        resampled = kept, summing = !kept, cdf = false, veils = hides, lamp_unshadowed = !hides;
        const float R = room.wide, met = hides ? 0 : 0.75f * room.globe * room.globe / (R * R);
        scene = {{LAMP, R, true, lambert(0.6f, 0), 1, false, none}, {LAMP, room.globe, false, lambert(0, 0), hides ? 1 : 0.5f, false, none}};
        scene[1].unshadowed = hides, scene[1].veiled = hides;
        lamp_sampled = true, lamp_radius = room.lamp, lamp_glow = R * R / (room.lamp * room.lamp), sky = 0;
        char name[80];
        snprintf(name, sizeof name, "lamp of %.1f %s, %s", room.lamp, hides ? "past what diffuse rays pass" : "without shadow in half a globe",
            kept ? "resampled" : "summed");
        furnace(name, LAMP + V(0, 0, 0.92f * R), LAMP + V(1, 0, 0.92f * R + 1), 0.3f, 0.6 / (1 - 0.6 * (1 - met)), failed);
    }
    veils = lamp_unshadowed = false;
    for (const bool kept : {false, true}) {
        resampled = kept, summing = !kept, cdf = true;
        lamp_sampled = false, lamp_radius = lamp_glow = 0, sky = 1;
        // A grey ball under an even sky within a black shell of that kind
        scene = {{ZERO, 1, false, lambert(0.6f, 0), 1, false, none}, {ZERO, 5, false, lambert(0, 0), 1, false, none}};
        scene[1].unshadowed = true;
        furnace(kept ? "ball in a shell, resampled" : "ball in a shell, summed", V(0, 0, 3), ZERO, 0.3f, 0.6, failed);
        veils = true, scene[1].veiled = 1;
        furnace(kept ? "ball in a shell hidden from diffuse, resampled" : "ball in a shell hidden from diffuse, summed", V(0, 0, 3), ZERO,
            0.3f, 0.6, failed);
        veils = false, scene[1].veiled = 0;
        // The shell half clear: whole still, not once more by the paths it lets through
        scene[1].coverage = 0.5f;
        furnace(kept ? "ball in half a shell, resampled" : "ball in half a shell, summed", V(0, 0, 3), ZERO, 0.3f, 0.6, failed);
        // And before a sphere glowing by 1 that light sampling never picks: the paths' alone
        scene.push_back({ZERO, 8, true, lambert(0, 1), 1, false, none}), sky = 0;
        furnace(kept ? "glow past half a shell, resampled" : "glow past half a shell, summed", V(0, 0, 3), ZERO, 0.3f, 0.3, failed);
    }
    shadowless = resampled = summing = lamp_sampled = false, cdf = true, lamp_radius = lamp_glow = 0, sky = 1;
}

// A clear film behind a shell of glass that parts light, half covering or half a clear closure's: a quarter of the paths pass
// both its sides straight, each told once, not again by its part of one wavelength
static void clearFilm(int& failed) {
    const V camera(0, 0, 3);
    Material glass = dielectric(1.5f);
    glass.dispersion = 0.1f;
    fkClosureMaterial = closureMaterial, fkClosureWeight = closureWeight;
    closure_mats[0] = dielectric(1), closure_mats[1] = glass, closure_weights[0] = closure_weights[1] = 0.5f;
    film = true;
    for (const bool mixed : {false, true}) {
        scene = {{ZERO, 1, false, glass, mixed ? 1 : 0.5f, false, {ZERO, ZERO}}};
        closure_count = mixed ? 2 : 0, film_share = 0;
        const int N = 1 << 16;
        double again = 0;
        int parts = 0;
        for (int i = 0; i < N; i++) {
            const V dir = normv(V(0.05f, 0.1f, -3));
            const Hit hit = HookScene_traverseInstanceBVH_0(Ray{camera, dir}, true, 1e30f, true, NO_HIT, true);
            const Domain dom = {camera, camera + scaled(dir, hit.distance), hit};
            Reservoir path = {};
            path.seed = hash(3 * i + 1), path.path = stratumOf(i);
            Selection sel = {};
            sel.sums = true;
            const float end = walk_hook(dom, path, false, 1, &sel).jac;
            const double before = film_share;
            partsPast(dom, path, end, i, sel);
            again += film_share - before, parts += end > 0;
        }
        const double share = film_share / N;
        const bool wrong = !(fabs(share - 0.25) < 4 * sqrt(0.25 * 0.75 / N)) || again != 0 || parts == 0;
        failed += wrong;
        printf("clear film past a shell that parts light, half %s: %.4f of 0.25, %.4f of it by parts, %d of %d with parts%s\n",
            mixed ? "clear by a mix" : "covering", share, again / N, parts, N, wrong ? "  FAILED" : "");
    }
    film = false, closure_count = 0;
}

// The mean over an image is right at any count of samples, as each pixel takes its parts at samples of its own: N = 1, 2, 3,
// 5 and 7, by launches of one sample and by one of N, and frames 0 to 2 joined with 5 more counted on or from 0 again as
// another view's, against N = 4096. A ball bends the pixels' one ray, by its d line beside a lamp that 0.45 um meets, so
// that all the lamp's light comes by the parts, where the colours leave side by side and where they part
static void anyCount(int& failed) {
    const Medium none = {ZERO, ZERO};
    bounces = 6, sky = 0.05f, sun = false, cdf = true, camera_fog = none, fkBounceLimits = 0x1F7DF7DFu, filming = true;
    film_ray = V(0, 0, -1);
    int uncounted = 0;
    for (const float parting : {0.008f, 0.1f}) {
        Material glass = dielectric(1.5f);
        glass.dispersion = parting;
        const V ball(-0.8f, 0, 0);
        // Where a wavelength leaves the ball: in at n, out at the far face's
        const auto bent = [&](float wavelength, V& at) {
            const float n = dispersedIor(1.5f, parting, wavelength), h = 0.8f;
            const float in = asinf(h), within = asinf(h / n), turn = 2 * (in - within);
            const V dir(-sinf(turn), 0, -cosf(turn)), entry(0, 0, 0.6f);
            const V inner(-sinf(in - within), 0, -cosf(in - within));
            at = entry + scaled(inner, 2 * cosf(within));
            return dir;
        };
        V exit;
        const V blue = bent(0.45f, exit);
        scene = {{ball, 1, false, glass, 1, false, none}, {exit + scaled(blue, 50), 50 * 0.14f * parting, false, lambert(0, 20), 1,
            false, none}};
        // Launches of each samples from frame first on, those of a second view past the first, if any, by its own turns
        struct View { unsigned first, frames; };
        const auto render = [&](unsigned pixels, std::vector<View> views, unsigned each, double (&mean)[3], double (&se)[3]) {
            double sums[3] = {}, squares[3] = {};
            film_samples = each;
            for (unsigned i = 0; i < pixels; i++) {
                film_light = film_parting = ZERO, film_turns = 0;
                unsigned all = 0, turns = 0;
                for (const View view : views) {
                    for (regen_frame = view.first; regen_frame < view.first + view.frames; regen_frame++)
                        restir_initial_hook(Vector<uint32_t, 3>(i % FILM, i / FILM, 0));
                    all += view.frames, turns += (view.first + view.frames * each + 3) / 4 - (view.first + 3) / 4;
                }
                uncounted += film_turns != (parts_apart ? turns : 0);
                for (int c = 0; c < 3; c++) {
                    const double light = film_light[c] / all + (parts_apart ? film_parting[c] / film_turns : 0);
                    sums[c] += light, squares[c] += light * light;
                }
            }
            for (int c = 0; c < 3; c++) mean[c] = sums[c] / pixels, se[c] = sqrt((squares[c] / pixels - mean[c] * mean[c]) / pixels);
        };
        double due[3], due_se[3];
        regen_restir = false;
        parts_apart = false, turns_from = 0;
        render(512, {{0, 4096}}, 1, due, due_se);
        printf("ball of dispersion %.4f before a lamp, N = 4096: %.5f +- %.5f, %.5f +- %.5f, %.5f +- %.5f\n", parting, due[0],
            due_se[0], due[1], due_se[1], due[2], due_se[2]);
        const auto held = [&](const char* what, const double (&mean)[3], const double (&se)[3]) {
            bool wrong = false;
            printf("  %-34s", what);
            for (int c = 0; c < 3; c++) {
                const double error = hypot(se[c], due_se[c]);
                wrong |= !(fabs(mean[c] - due[c]) < 4 * error && error < 0.1 * fabs(due[2]));
                printf(" %.5f +- %.5f%s", mean[c], se[c], c < 2 ? "," : "");
            }
            failed += wrong;
            printf("%s\n", wrong ? "  FAILED" : "");
        };
        for (const bool apart : {false, true}) for (const bool restir : {false, true}) {
            regen_restir = restir, parts_apart = apart;
            const char* told = restir ? apart ? ", ReSTIR, apart" : ", ReSTIR" : apart ? ", apart" : "";
            double mean[3], se[3];
            char what[64];
            for (const unsigned n : {1u, 2u, 3u, 5u, 7u}) for (const bool together : {false, true}) {
                if (n == 1 && together) continue;
                render(FILM * FILM / 16, {{0, together ? 1 : n}}, together ? n : 1, mean, se);
                snprintf(what, sizeof what, "N = %u %s%s", n, together ? "in a launch" : "launches", told);
                held(what, mean, se);
            }
            for (const unsigned from : {3u, 0u}) {
                render(FILM * FILM / 16, {{0, 3}, {from, 5}}, 1, mean, se);
                snprintf(what, sizeof what, "3 frames and 5 from %u%s", from, told);
                held(what, mean, se);
            }
        }
    }
    parts_apart = false, failed += uncounted > 0;
    if (uncounted) printf("%d pixels' turns not all counted  FAILED\n", uncounted);
    filming = false, film_samples = 1, regen_restir = false, regen_frame = 0;
}

// ReSTIR's paths end by vertex 30, at 40 bounces allowed too, and with them the parts of those past dispersive glass: seen
// through a ball of it within a room of white glowing walls, each bounce of which adds as much, the light of 30 bounces
// with ReSTIR off, by launches and by waves
static void longPaths(int& failed) {
    const Medium none = {ZERO, ZERO};
    Material glass = dielectric(1.5f);
    glass.dispersion = 0.0143f;
    scene = {{ZERO, 1, false, glass, 1, false, none}, {ZERO, 4, true, lambert(1, 0.1f), 1, false, none}};
    sky = 0, sun = false, cdf = true, camera_fog = none, fkBounceLimits = 0x1F7DF7DFu, filming = true, film_samples = 1;
    film_ray = normv(V(0.05f, 0.03f, -1));
    double means[3][3] = {}, errors[3][3] = {};
    const char* names[] = {"ReSTIR off, 30 bounces", "ReSTIR on, 40, launches", "ReSTIR on, 40, waves"};
    for (int way = 0; way < 3; way++) {
        bounces = way ? 40 : 30, regen_restir = way > 0;
        const int FRAMES = 1 << 12;
        for (int n = 0; n < FRAMES * int(RP); n++) {
            const unsigned path = n % RP;
            regen_frame = n / RP, film_light = ZERO;
            if (way < 2) restir_initial_hook(Vector<uint32_t, 3>(path, 0, 0));
            else {
                wave_hook(path, false, 3);
                for (unsigned stop = 6; wave_keys[path] != 0xFFFFFFFFu; stop += 3) wave_hook(path, true, stop);
            }
            for (int c = 0; c < 3; c++) means[way][c] += film_light[c], errors[way][c] += double(film_light[c]) * film_light[c];
        }
        bool wrong = false;
        printf("%-26s", names[way]);
        for (int c = 0; c < 3; c++) {
            const double N = FRAMES * RP;
            means[way][c] /= N, errors[way][c] = sqrt((errors[way][c] / N - means[way][c] * means[way][c]) / N);
            wrong |= !(fabs(means[way][c] - means[0][c]) <= 4 * hypot(errors[way][c], errors[0][c])) || errors[way][c] > 0.02 * means[0][c];
            printf(" %.4f +- %.4f%s", means[way][c], errors[way][c], c < 2 ? "," : "");
        }
        failed += wrong;
        printf("%s\n", wrong ? "  FAILED" : "");
    }
    filming = regen_restir = false, regen_frame = 0;
}

// What a face of the material sends into all directions of a sun's light degrees over it, the share of what it receives:
// drawn by the cosine, glass from both sides
static double sendsOut(const Material& material, float degrees, double& error, int N) {
    const float up = degrees / 57.29578f;
    const V g(sinf(up), 0, cosf(up)), across(0, 1, 0), along(cosf(up), 0, -sinf(up));
    scene = {{scaled(g, -1000), 1000, false, material, 1, false, Medium{ZERO, ZERO}}};
    scene[0].axis = g, scene[0].cap = 0.999f;
    double sum = 0, squares = 0;
    const bool clear = material.transmission > 0, leaf = material.translucent.x + material.translucent.y + material.translucent.z > 0;
    for (int i = 0; i < N; i++) {
        Random u = pcg(hash(3 * i + 1)), v = pcg(u.state);
        const float s = sqrtf(1 - u.value), phi = 6.2831853f * v.value, side = (clear || leaf) && i % 2 ? -1 : 1;
        const V to = scaled(g, side * sqrtf(u.value)) + scaled(along, s * cosf(phi)) + scaled(across, s * sinf(phi));
        const V from = scaled(to, 2), dir = scaled(to, -1);
        const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dir}, true, 1e30f, true, NO_HIT, true);
        Domain dom = {from, from + scaled(dir, hit.distance), hit};
        Reservoir r = {};
        r.seed = hash(3 * i + 2);
        Selection sel = {};
        sel.sums = true;
        walk_hook(dom, r, false, 1, &sel);
        const double y = sel.color[0] * 3.14159265 / sin(up) * (clear ? side < 0 && material.dispersion >= 0 ? 2 * 1.5 * 1.5 : 2 : leaf ? 2 : 1);  // Within glass, no
            // thin sheet, radiance is n^2 of what the walk tells
        sum += y / N, squares += y * y / N;
    }
    error = sqrt(fmax(squares - sum * sum, 0) / N);
    return sum;
}

// What bumped rough glass, met once, sends back to a lamp on the view's side leaves it by glossy rays alone, also what crosses
// a side of its groove and comes back out through it: a lamp hidden from transmitted rays gives it all, one from glossy none
static void crossedKinds(int& failed) {
    veils = true, bumps = atanf(1), sky = 0, cdf = false, bounces = 0, lamp_radius = 1, lamp_glow = 5, lamp_sampled = true;
    Material glass = dielectric(1.5f);
    glass.roughness = 0.4f;
    scene = {{LAMP - V(0, 0, 3), 0.5f, false, glass, 1, false, Medium{ZERO, ZERO}}};
    for (const bool chosen : {false, true}) {
        resampled = chosen, summing = !resampled;
        double open = 0;
        for (const uint32_t veiled : {0u, 4u, 2u}) {
            lamp_veiled = veiled;
            const double lit = furnace("bumped rough glass before a lamp", LAMP + V(0, 2.5f, -3), scene[0].center + V(0, 0, 0.41f), 0.03f, NAN, failed);
            if (!veiled) open = lit;
            const bool ok = open > 0.01 && lit == (veiled == 2 ? 0 : open);
            failed += !ok;
            printf("  %s, the lamp hidden from kinds %u%s\n", resampled ? "resampled" : "summed", veiled, ok ? "" : ", not the glossy rays' alone  FAILED");
        }
    }
    Material leaf = lambert(0, 0); leaf.translucent = ONE;
    bumps = atanf(4.0f / 3.0f);
    scene = {{LAMP - V(0, 0, 3), 0.5f, false, leaf, 1, false, Medium{ZERO, ZERO}}};
    for (const bool chosen : {false, true}) {
        resampled = chosen, summing = !resampled;
        double open = 0;
        for (const uint32_t veiled : {0u, 4u, 1u}) {
            lamp_veiled = veiled;
            const double lit = furnace("bumped translucent before a lamp", LAMP + V(0, 2.5f, -3), scene[0].center + V(0, 0, 0.41f), 0.03f, NAN, failed);
            if (!veiled) open = lit;
            const bool ok = open > 0.01 && lit == (veiled == 1 ? 0 : open);
            failed += !ok;
            printf("  %s, the lamp hidden from kinds %u%s\n", resampled ? "resampled" : "summed", veiled, ok ? "" : ", not the diffuse rays' alone  FAILED");
        }
    }
    bounces = 1, resampled = false, summing = true, scene[0].veiled = 4u;
    for (const uint32_t veiled : {0u, 4u, 1u}) {
        lamp_veiled = veiled;
        double got[2], se[2];
        for (const bool drawn : {false, true}) {
            lamp_sampled = drawn;
            got[drawn] = furnace("  ", LAMP + V(0, 2.5f, -3), scene[0].center + V(0, 0, 0.41f), 0.03f, NAN, failed), se[drawn] = furnace_se;
        }
        const bool ok = (veiled == 1 ? got[0] == 0 && got[1] == 0 : got[0] > 0.01 && fabs(got[1] - got[0]) < 4 * hypot(se[1], se[0]) + 1e-4);
        failed += !ok;
        printf("bumped translucent 1-bounce lamp veiled %u: bsdf %.5f +- %.5f, nee %.5f +- %.5f%s\n",
            veiled, got[0], se[0], got[1], se[1], ok ? "" : "  FAILED");
    }
    bumps = 0, veils = resampled = summing = lamp_sampled = false, cdf = true, sky = 1, bounces = 64, lamp_veiled = 0, lamp_radius = lamp_glow = 0;
}

// White bumps absorb nothing: what they send into all directions of a sun's light is what the face receives of it, and
// under an even sky they are as bright as it is, whichever samples bring the light. Grey ones pay their albedo again for
// what meets the other side: due what real V grooves of matte walls return, traced wall to wall by furnace's own rays
static void bumped(int& failed) {
    summing = true, seen = false, sky = 0, sun = true, bounces = 1;
    for (const float slope : {0.14f, 0.3f, 1.0f}) for (const float degrees : {3.0f, 10.0f, 45.0f}) for (const float rough : {0.0f, 0.3f, 0.6f, -0.6f}) {
        if (slope == 1 && rough == 0) continue;
        const bool clear = rough < 0;
        Material white = lambert(1, 0);
        if (rough > 0) white.metallic = 1, white.roughness = rough;
        if (clear) white = dielectric(1.5f), white.roughness = -rough;
        double error;
        bumps = atanf(slope); const double sum = sendsOut(white, degrees, error, clear ? 1 << 19 : rough > 0 ? 1 << 18 : 1 << 17);
        const bool ok = fabs(sum - 1) < 4 * error + (rough != 0 ? 0.01 : 0.002);  // A flat metal's or glass' own share too
        failed += !ok;
        printf("white bumps of slope %.2f, %s %.1f, under a sun %g degrees high send out %.4f +- %.4f of 1%s\n", slope,
            clear ? "clear glass of roughness" : rough > 0 ? "metal of roughness" : "matte", fabsf(rough), degrees, sum, error,
            ok ? "" : "  FAILED");
    }
    // Bumped translucent surfaces enter the two-sided groove walk, conserving energy at low and high sun and under even sky
    for (const float bump_deg : {15.0f, 45.0f}) for (const float degrees : {5.0f, 45.0f}) for (int split = 0; split < 2; split++) {
        Material leaf = lambert(split ? 0.5f : 0.0f, 0);
        leaf.translucent = scaled(ONE, split ? 0.5f : 1.0f);
        double error;
        bumps = bump_deg * 3.14159265f / 180.0f;
        const double sum = sendsOut(leaf, degrees, error, 1 << 17);
        const bool ok = fabs(sum - 1) < 4 * error + 0.005;
        failed += !ok;
        printf("white %s bumps %.0f deg, sun %g deg send out %.4f +- %.4f of 1%s\n",
            split ? "half-translucent" : "translucent", bump_deg, degrees, sum, error, ok ? "" : "  FAILED");
    }
    sky = 1, sun = false, bounces = 64;
    for (int coated = 0; coated < 2; coated++) {
        Material leaf = lambert(coated ? 0.0f : 0.2f, 0);
        leaf.translucent = scaled(ONE, coated ? 1.0f : 0.5f);
        if (coated) leaf.coat = 1, leaf.coat_roughness = 0.2f, leaf.coat_ior = 1.5f, leaf.coat_tint = ONE;
        bumps = 0.5235988f;  // 30 degrees
        double base = 0, base_se = 0;
        for (int way = 0; way < 4; way++) {
            resampled = way % 2, summing = !resampled, cdf = way < 2;
            scene = {{ZERO, 1, false, leaf, 1, false, Medium{ZERO, ZERO}}};
            char name[96];
            snprintf(name, sizeof name, "bumped %stranslucent 30 deg, sky %ssampled%s", coated ? "coated white " : "grey ",
                cdf ? "" : "un", resampled ? ", resampled" : "");
            const double got = furnace(name, V(0, 0, 3), ZERO, 0.3f, coated ? 1.0 : NAN, failed);
            if (!coated) {
                if (way == 0) base = got, base_se = furnace_se;
                else {
                    const bool ok = fabs(got - base) < 4 * hypot(furnace_se, base_se) + 0.002;
                    failed += !ok;
                    if (!ok) printf("  off sky-sampled %.4f  FAILED\n", base);
                }
            }
        }
    }
    fkClosureMaterial = closureMaterial, fkClosureWeight = closureWeight;
    closure_mats[0] = closure_mats[1] = lambert(1, 0), closure_weights[0] = 0.7f, closure_weights[1] = 0.3f;
    // furnace sees the ball by the cone of its angle, 0.3 about the center: out to 62 degrees off the face
    for (const auto& [slope, grey] : {std::pair{0.14f, 0.49757}, std::pair{0.3f, 0.48919}, std::pair{1.0f, 0.41315}})
    for (const float albedo : {1.0f, 0.5f, 2.0f}) {
        closure_count = albedo > 1 ? 2 : 0;  // White mixed with itself
        const double due = albedo >= 1 ? 1 : grey;
        for (int way = 0; way < 4; way++) {
            resampled = way % 2, summing = !resampled, cdf = way < 2, bumps = atanf(slope);
            scene = {{ZERO, 1, false, lambert(fminf(albedo, 1), 0), 1, false, Medium{ZERO, ZERO}}};
            char name[96];
            snprintf(name, sizeof name, "bumps of slope %.2f, albedo %g%s, sky %ssampled%s", slope, fminf(albedo, 1),
                closure_count ? " mixed" : "", cdf ? "" : "un",
                resampled ? ", resampled" : "");
            furnace(name, V(0, 0, 3), ZERO, 0.3f, due, failed);
        }
    }
    // Clear glass, whose rays cross the groove from either side, takes nothing of an even sky, rough and smooth,
    // but what circles within the ball past a path's last vertex
    closure_count = 0;
    for (const float slope : {0.3f, 1.0f}) for (const float rough : {0.0f, 0.3f, 0.6f}) for (int way = 0; way < 4; way++) {
        resampled = way % 2, summing = !resampled, cdf = way < 2, bumps = atanf(slope);
        Material glass = dielectric(1.5f);
        glass.roughness = rough;
        scene = {{ZERO, 1, false, glass, 1, false, Medium{ZERO, ZERO}}};
        char name[96];
        snprintf(name, sizeof name, "bumps of slope %.2f, clear glass of roughness %.1f, sky %ssampled%s", slope, rough, cdf ? "" : "un",
            resampled ? ", resampled" : "");
        const double left = furnace(name, V(0, 0, 3), ZERO, 0.3f, NAN, failed);
        failed += !(fabs(left - 1) < 4 * furnace_se + 0.002);
        if (!(fabs(left - 1) < 4 * furnace_se + 0.002)) printf("  not all of it  FAILED\n");
    }
    // So do a smooth metal mixed with a rough one, a mix of two glasses, a thin sheet of rough glass and a brushed metal
    struct Mixed { const char* name; Material first, second; float share, slope; };  // first's share, 1 without a second
    Material mirror = lambert(1, 0), gloss_metal = mirror, thin = dielectric(1.5f), brushed = mirror, fine = dielectric(1.5f), coarse = fine;
    mirror.metallic = gloss_metal.metallic = brushed.metallic = 1, mirror.roughness = 0, gloss_metal.roughness = 0.5f;
    thin.roughness = brushed.roughness = 0.4f, thin.dispersion = -1, brushed.anisotropy = 0.8f, brushed.tangent = V(0, 0, 1);
    fine.roughness = 0.3f, coarse.roughness = 0.6f;
    Material stretched = brushed, half_leaf = lambert(0.5f, 0);
    stretched.roughness = 1, stretched.anisotropy = 0.9f, half_leaf.translucent = scaled(ONE, 0.5f);
    Material white_leaf = lambert(0, 0);
    white_leaf.translucent = ONE;
    const Mixed kinds[] = {{"mostly smooth metal mixed with rough", mirror, gloss_metal, 0.8f, 1.5f}, {"two glasses mixed", fine, coarse, 0.5f, 0.5f},
        {"thin rough glass", thin, thin, 1, 0.5f}, {"brushed metal", brushed, brushed, 1, 0.5f}, {"wide brushed metal", stretched, stretched, 1, 1.2f},
        {"leaf mixed with matte", white_leaf, lambert(1, 0), 0.5f, 1.43f}, {"leaf mixed with rough metal", white_leaf, gloss_metal, 0.5f, 1.43f},
        {"white in grooves 30 times as deep as wide", lambert(1, 0), lambert(1, 0), 1, 30}};
    for (const Mixed& kind : kinds) {
        closure_mats[0] = kind.first, closure_mats[1] = kind.second, closure_weights[0] = kind.share, closure_weights[1] = 1 - kind.share;
        closure_count = kind.share < 1 ? 2 : 0, bumps = atanf(kind.slope);
        const auto holds = [&](double got, double error, const char* what) {
            const bool ok = fabs(got - 1) < 4 * error + 0.01;
            failed += !ok;
            printf("bumped %s, %s: %.4f +- %.4f of 1%s\n", kind.name, what, got, error, ok ? "" : "  FAILED");
        };
        for (int way = 0; way < 4; way++) {
            resampled = way % 2, summing = !resampled, cdf = way < 2;
            scene = {{ZERO, 1, false, kind.first, 1, false, Medium{ZERO, ZERO}}};
            const double mean = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
            holds(mean, furnace_se, way == 0 ? "an even sky sampled" : way == 1 ? "resampled" : way == 2 ? "unsampled" : "unsampled, resampled");
        }
        resampled = false, summing = cdf = true, sky = 0, sun = true, bounces = 1;
        double error;
        const double sent = sendsOut(kind.first, 10, error, 1 << 19);
        if (kind.first.roughness > 0) holds(sent, error, "a sun 10 degrees high");  // A mirror meets no point sun
        sky = 1, sun = false, bounces = 64;
    }
    // A lamp lights a bump of mostly rough metal mixed with a smooth one alike whether light samples pick it or rays alone
    closure_mats[0] = gloss_metal, closure_mats[1] = mirror, closure_weights[0] = 0.9f, closure_weights[1] = 0.1f, closure_count = 2;
    sky = 0, cdf = false, bounces = 2, lamp_radius = 0.8f, lamp_glow = 5, bumps = atanf(1.5f);
    double lit[2], lit_se[2];
    scene = {{ZERO, 1, false, gloss_metal, 1, false, Medium{ZERO, ZERO}}};
    for (const bool drawn : {false, true}) lamp_sampled = drawn, lit[drawn] = furnace("  ", V(3, 3, 0), ZERO, 0.2f, NAN, failed), lit_se[drawn] = furnace_se;
    const bool same = lit[0] > 0 && fabs(lit[0] - lit[1]) < 4 * hypot(lit_se[0], lit_se[1]);
    failed += !same;
    printf("bumped mostly rough metal mixed with smooth, before a lamp: %.5f +- %.5f sampled, %.5f +- %.5f unsampled%s\n", lit[1], lit_se[1], lit[0],
        lit_se[0], same ? "" : "  FAILED");
    sky = 1, cdf = true, bounces = 64, lamp_radius = lamp_glow = 0, lamp_sampled = false;
    closure_count = 0;
    // A world by the ray's kind lights a bump alike through its sky samples and its escapes
    lobe_world = true;
    for (const Material& material : {gloss_metal, coarse, thin, half_leaf}) {
        double by[2], error[2];
        scene = {{ZERO, 1, false, material, 1, false, Medium{ZERO, ZERO}}};
        for (const bool drawn : {false, true}) cdf = drawn, by[drawn] = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed), error[drawn] = furnace_se;
        const bool ok = fabs(by[0] - by[1]) < 4 * hypot(error[0], error[1]) + 0.001;
        failed += !ok;
        printf("bumped %s, a world by the ray's kind: %.5f +- %.5f sampled, %.5f +- %.5f unsampled%s\n", material.metallic > 0 ? "metal"
            : material.translucent.x > 0 ? "translucent" : material.dispersion < 0 ? "thin glass" : "glass", by[1], error[1], by[0], error[0], ok ? "" : "  FAILED");
    }
    lobe_world = false, cdf = true;
    // Bumps that lean behind the face, whose mesh's smooth normal leans from it already: rays leave by the face's own side
    scene = {{ZERO, 1, false, gloss_metal, 1, false, Medium{ZERO, ZERO}}}, scene[0].tilt = bumps = 0.9f;
    sides_checked = true, sides = side_misfits = 0;
    furnace("bumps leaning behind the face", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    sides_checked = false, failed += sides == 0 || side_misfits > 0;
    printf("bumps leaning behind the face: %d rays, %d from its other side%s\n", sides, side_misfits, sides == 0 || side_misfits > 0 ? "  FAILED" : "");
    // Leaning smooth normal on a bumped white half-leaf: no wrong-side lift explosion and unit energy
    for (const auto& [lean, bump] : {std::pair{0.3f, 0.3f}, std::pair{0.9f, 0.9f}}) {
        scene = {{ZERO, 1, false, half_leaf, 1, false, Medium{ZERO, ZERO}}}, scene[0].tilt = lean, bumps = bump;
        sides_checked = true, sides = side_misfits = 0;
        const double got = furnace("leaning smooth normal leaf", V(0, 0, 3), ZERO, 0.3f, 1.0, failed);
        sides_checked = false;
        const bool side_ok = sides > 0 && side_misfits * 1000 < sides;
        failed += !side_ok;
        printf("leaning leaf (%.1f, %.1f): %.4f, %d/%d wrong side%s\n", lean, bump, got, side_misfits, sides, side_ok ? "" : "  FAILED");
    }
    // A flat face seen from 60 degrees off its normal alone, across the bumps, which lean along x, and along them
    closure_count = 0, resampled = false, summing = cdf = true;
    scene = {{V(0, 0, -1000), 1000, false, lambert(0.5f, 0), 1, false, Medium{ZERO, ZERO}}};
    for (const auto& [slope, across, along] : {std::tuple{0.3f, 0.48919, 0.48919}, std::tuple{1.0f, 0.42939, 0.41215}}) {
        bumps = atanf(slope);
        printf("bumps of slope %.2f, albedo 0.5, on a flat face\n", slope);
        furnace("  from 60 degrees across", V(2.598076f, 0, 1.5f), ZERO, 1e-3f, across, failed);
        furnace("  from 60 degrees along", V(0, 2.598076f, 1.5f), ZERO, 1e-3f, along, failed);
    }
    // A gloss's bumps send light on as glossy rays: a black shell hidden from those takes none of it, one that they alone
    // meet takes all
    closure_count = 0, veils = true, bumps = atanf(1);
    Material gloss = lambert(0, 0);
    gloss.roughness = 0.3f, gloss.ior = 10;
    for (int way = 0; way < 4; way++) {
        resampled = way % 2, summing = !resampled, cdf = way < 2;
        printf("bumps of a gloss, the sky %ssampled%s\n", cdf ? "" : "un", resampled ? ", resampled" : "");
        double bare = NAN;
        for (const uint32_t veiled : {15u, 2u, 1u}) {
            scene = {{ZERO, 1, false, gloss, 1, false, Medium{ZERO, ZERO}}, {ZERO, 5, false, lambert(0, 0), 1, false, Medium{ZERO, ZERO}}};
            scene[1].veiled = veiled, scene[1].unshadowed = true;
            const double mean = furnace(veiled == 15 ? "  bare" : veiled == 2 ? "  a shell hidden from glossy" : "  a shell hidden from diffuse",
                V(0, 0, 3), ZERO, 0.3f, veiled == 1 ? 0 : bare, failed);
            if (veiled == 15) bare = mean, failed += !(bare > 0.3);
        }
    }
    crossedKinds(failed);
    bumps = 0, veils = resampled = summing = false, cdf = true, seen = false;
}

// Coated surfaces drawn across the coat layer: energy conservation over all bases, path-length tinting, bent base angles,
// grazing leaning coats, bumped bases under leaning coats, tinted-groove reciprocity, mixed MIS and skyShared
static void coated(int& failed) {
    const auto mk = [](float cr, float metal, float r, float ior = 1.5f) {
        Material m = lambert(1, 0);
        m.metallic = metal, m.roughness = r, m.ior = ior;
        m.coat = 1, m.coat_roughness = cr, m.coat_ior = 1.5f, m.coat_tint = ONE;
        return m;
    };
    const auto checkCoat = [&](const char* name, Material m, int B, int C, bool inside, float up, int N, bool nee, double due, double tol) {
        const float P = 57.29578f;
        const V l(cosf(up / P), 0, sinf(up / P)), n(0, 0, 1);
        double s = 0, q = 0, fm = 0;
        uint32_t st = 99u + uint32_t(up * 10);
        auto u = [&] { const Random r = pcg(st); st = r.state; return r.value; };
        for (int i = 0; i < N; i++) {
            const float z = sqrtf(1 - u()), p = 6.2831853f * u(), y = sqrtf(1 - z * z);
            const V v(y * cosf(p), y * sinf(p), inside ? -z : z);
            const float b = B ? (u() < 0.5f ? B : -B) / P : 0, c = C ? (u() < 0.5f ? C : -C) / P : 0;
            Surface S = {V(sinf(b), 0, cosf(b)), n, 0, m, false, st = pcg(st).state, 1.0f, false, 0, 0xFFFFFFFFu};
            if (C) S.material.coat_normal = V(sinf(c), 0, cosf(c));
            if (B) S.relief_n = V(0, 0, (inside ? -2 : 2) * cosf(b)), S.groove = inside ? 0.5f : 1.0f;
            FixedArray<Toward_0, 2> to = {{{l, nee ? 1.0f : 0.0f, false, false, ZERO}, {l, 0, false, true, ZERO}}};
            FixedArray<Matrix<float, 3, 3>, 2> clit;
            Material mm = S.material; uint32_t cf = 0;
            const SampleBSDF o = coatOn_0(&S, &mm, scaled(v, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false);
            if (!std::isfinite(o.throughput.x) || !std::isfinite(o.unit_direction.x)) { failed++; printf("coated %s: NaN  FAILED\n", name); return; }
            const double val = nee ? (clit[0].rows[0].x + clit[0].rows[1].x + clit[0].rows[2].x) * M_PI / l.z : double(o.throughput.x);
            s += val, q += val * val, fm += o.throughput.x;
        }
        const double a = s / N, se = sqrt(fmax(0.0, q / N - a * a) / N);
        const bool ok = fabs(a - due) < 4 * se + tol;
        failed += !ok;
        printf("coated %s: %.5f +- %.5f of %.5f (furnace %.5f)%s\n", name, a, se, due, fm / N, ok ? "" : "  FAILED");
    };
    checkCoat("matte, bumps 15 lean 30 sun 5", mk(0.3f, 0, 1, 1), 15, 30, false, 5, 1 << 18, true, 1, 0.004);
    checkCoat("metal 0.3, bumps 15 lean 30 sun 5", mk(0.3f, 1, 0.3f), 15, 30, false, 5, 1 << 19, true, 1, 0.005);
    checkCoat("metal 0.3, bumps 15 lean 30 sun 45", mk(0.3f, 1, 0.3f), 15, 30, false, 45, 1 << 19, true, 1, 0.005);
    { Material m = mk(0.3f, 0, 0.3f, 1.5f); m.transmission = 1, m.specular_level = 1;
      checkCoat("glass 1.5/c1.5 out", m, 0, 0, false, 45, 1 << 17, false, 1, 1e-4);
      checkCoat("glass 1.5/c1.5 in", m, 0, 0, true, 45, 1 << 17, false, 1, 1e-4);
      m.coat_ior = 2.0f;
      checkCoat("glass 1.5/c2.0 out", m, 0, 0, false, 45, 1 << 17, false, 1, 1e-4);
      checkCoat("glass 1.5/c2.0 in", m, 0, 0, true, 45, 1 << 17, false, 1, 1e-4);
      checkCoat("glass 1.5/c2.0 in grooved shared", m, 15, 0, true, 45, 1 << 17, false, 1, 1e-3);
      checkCoat("glass 1.5/c2.0 in grooved own", m, 15, 20, true, 45, 1 << 17, false, 1, 1e-3);
      m.coat_ior = 1.5f, m.dispersion = -1;
      checkCoat("thin glass", m, 0, 0, false, 45, 1 << 17, false, 1, 1e-4); }
    { Material m = mk(0.3f, 0, 1, 1); m.albedo = scaled(ONE, 0.6f), m.translucent = scaled(ONE, 0.4f);
      checkCoat("leaf 0.6/0.4", m, 0, 0, false, 45, 1 << 17, false, 1, 1e-4); }
    { Material m = mk(0.3f, 1, 0.3f, 1.5f); m.anisotropy = 0.6f, m.tangent = V(1, 0, 0);
      checkCoat("brushed metal", m, 0, 0, false, 45, 1 << 17, false, 1, 1e-4); }
    { Material m = mk(0.3f, 0, 1, 1); m.sheen = ONE, m.sheen_roughness = 0.3f;
      checkCoat("sheen over coat", m, 0, 0, false, 45, 1 << 18, true, 1, 0.004); }
    for (const auto& [deg, due] : {std::pair{0.0f, 0.2082}, {60.0f, 0.2368}, {80.0f, 0.4836}}) {
        Material m = lambert(0.8f, 0); m.coat = 1, m.coat_roughness = 0, m.coat_ior = 1.5f, m.coat_tint = scaled(ONE, 0.5f);
        const float th = deg / 57.29578f; const V v(sinf(th), 0, cosf(th)), n(0, 0, 1);
        double sum = 0; uint32_t st = 7u;
        for (int i = 0; i < 1 << 17; i++) {
            Surface S = {n, n, 0, m, false, st = pcg(st).state, 1.0f, false, 0, 0xFFFFFFFFu};
            FixedArray<Toward_0, 2> to = {}; FixedArray<Matrix<float, 3, 3>, 2> clit; uint32_t cf = 0;
            sum += coatOn_0(&S, &m, scaled(v, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false).throughput.x / (1 << 17);
        }
        const bool ok = fabs(sum - due) < 0.005;
        failed += !ok;
        printf("coated matte tint 0.5 at %g deg: %.4f of %.4f%s\n", deg, sum, due, ok ? "" : "  FAILED");
    }
    // Coat IOR below 1.01 (1.0, 1.001, 1.005): no 1.01 clamp at grazing angles, tint alone at IOR 1, finite everywhere
    for (const float ior : {1.0f, 1.001f, 1.005f}) for (const float mu : {0.05f, 0.1f}) {
        Material m = lambert(0, 0); m.coat = 1, m.coat_roughness = 0, m.coat_ior = ior, m.coat_tint = ONE;
        const V v(sqrtf(1 - mu * mu), 0, mu), n(0, 0, 1);
        const double due = ior <= 1.0f ? 0.0 : double(fresnel(mu, 1.0f, ior));
        double sum = 0; uint32_t st = 41u; int bad = 0;
        for (int i = 0; i < 1 << 15; i++) {
            Surface S = {n, n, 0, m, false, st = pcg(st).state, 1.0f, false, 0, 0xFFFFFFFFu};
            FixedArray<Toward_0, 2> to = {}; FixedArray<Matrix<float, 3, 3>, 2> clit; uint32_t cf = 0;
            const SampleBSDF ray = coatOn_0(&S, &m, scaled(v, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false);
            bad += !std::isfinite(ray.throughput.x) || !std::isfinite(ray.pdf);
            sum += ray.throughput.x / (1 << 15);
        }
        const Weights nw = normalWeights(scaled(v, -1), n, m, 1, 1);
        const V ep = emissionPass(v, n, m);
        const bool ok = !bad && fabs(sum - due) < 0.008 && fabs(nw.coat.x - due) < 1e-4 && fabs(ep.x - (1.0 - due)) < 0.02;
        failed += !ok;
        printf("coat ior %.3f mu %.2f: coatOn %.4f, nw %.4f, ep %.4f of %.4f%s\n", ior, mu, sum, nw.coat.x, ep.x, due, ok ? "" : "  FAILED");
    }
    {   // Coat IOR 1.0 with tint 0.6 at cos=0.05 (smooth, rough, own normal) and cos=0 Fresnel guard
        const float f0 = fresnel(0.0f, 1.0f, 1.0f);
        const bool f0_ok = std::isfinite(f0) && f0 == 0.0f;
        failed += !f0_ok;
        printf("fresnel(0, 1, 1): %.4f of 0.0000%s\n", f0, f0_ok ? "" : "  FAILED");
        for (const int mode : {0, 1, 2}) {
            Material m = lambert(1, 0); m.coat = 1, m.coat_ior = 1.0f, m.coat_tint = scaled(ONE, 0.6f);
            m.coat_roughness = mode == 0 ? 0.0f : 0.25f;
            if (mode == 2) m.coat_normal = normv(V(-0.6f, 0, 0.8f));
            const float mu = 0.05f; const V v(sqrtf(1 - mu * mu), 0, mu), n(0, 0, 1);
            const double due = pow(0.6, 0.5 / mu) * pow(0.6, 0.5 / mu) / 3.141592653589793;
            double lit = 0; uint32_t st = 53u; int bad = 0;
            for (int i = 0; i < 1 << 14; i++) {
                Surface S = {n, n, 0, m, false, st = pcg(st).state, 1.0f, false, 0, 0xFFFFFFFFu};
                FixedArray<Toward_0, 2> to = {{{v, 1, false, false, ZERO}, {}}}; FixedArray<Matrix<float, 3, 3>, 2> clit; uint32_t cf = 0;
                const SampleBSDF ray = coatOn_0(&S, &m, scaled(v, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false);
                const float r = (clit[0].rows[0].x + clit[0].rows[1].x + clit[0].rows[2].x) / mu;
                bad += !std::isfinite(ray.throughput.x) || !std::isfinite(r) || (mode == 2 && ray.unit_direction.z <= 0);
                lit += r / (1 << 14);
            }
            const bool ok = !bad && fabs(lit - due) <= 1e-4 * due + 1e-7;
            failed += !ok;
            printf("coat ior 1.0 tint 0.6 mode %d: %.6e of %.6e (bad=%d)%s\n", mode, lit, due, bad, ok ? "" : "  FAILED");
        }
    }
    for (const auto& [name, alb, r, lean, view, due] : {
        std::tuple{"car paint", 0.5f, 0.1f, 0.0f, 0.0f, 0.5102},
        std::tuple{"lean -15 at 85 deg", 1.0f, 0.05f, -15.0f, 85.0f, 1.0000},
        std::tuple{"lean -5 at 89 deg", 1.0f, 0.05f, -5.0f, 89.0f, 1.0000}}) {
        Material m = lambert(alb, 0); m.metallic = 1, m.roughness = r, m.coat = 1, m.coat_roughness = 0.1f, m.coat_ior = 1.5f, m.coat_tint = ONE;
        const float th = view / 57.29578f, c = lean / 57.29578f; const V v(sinf(th), 0, cosf(th)), n(0, 0, 1);
        if (lean != 0) m.coat_normal = V(sinf(c), 0, cosf(c));
        double sum = 0; uint32_t st = 23u;
        for (int i = 0; i < 1 << 17; i++) {
            Surface S = {n, n, 0, m, false, st = pcg(st).state, 1.0f, false, 0, 0xFFFFFFFFu};
            FixedArray<Toward_0, 2> to = {}; FixedArray<Matrix<float, 3, 3>, 2> clit; uint32_t cf = 0;
            sum += coatOn_0(&S, &m, scaled(v, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false).throughput.x / (1 << 17);
        }
        const bool ok = fabs(sum - due) < 0.005;
        failed += !ok;
        printf("coated %s: %.4f of %.4f%s\n", name, sum, due, ok ? "" : "  FAILED");
    }
    {
        Material m = lambert(0.163f, 0); m.roughness = 0.438f, m.ior = 1.5f, m.specular_level = 0.5f;
        m.coat = 0.976f, m.coat_roughness = 0, m.coat_ior = 1.5f, m.coat_tint = scaled(ONE, 0.857f);
        const float cv = 0.381f, cl = 0.085f, sv = sqrtf(1 - cv * cv), sl = sqrtf(1 - cl * cl), phi = 172.0f / 57.29578f;
        const V v(sv, 0, cv), l(sl * cosf(phi), sl * sinf(phi), cl), n(0, 0, 1);
        double f_vl = 0, f_lv = 0; uint32_t st = 17u;
        for (int i = 0; i < 1 << 17; i++) {
            st = pcg(st).state;
            const bool cov = pcg(stream(st, 720u)).value < m.coat;
            Surface S = {n, n, 0, m, false, st, 1.0f, false, 0, 0xFFFFFFFFu};
            auto eval = [&](V a, V b) {
                if (cov) {
                    FixedArray<Toward_0, 2> to = {{{b, 1, false, false, ZERO}, {}}}; FixedArray<Matrix<float, 3, 3>, 2> clit; uint32_t cf = 0;
                    coatOn_0(&S, &m, scaled(a, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false);
                    return double(clit[0].rows[0].x + clit[0].rows[1].x + clit[0].rows[2].x) / b.z;
                }
                FixedArray<V, 6> th; FixedArray<float, 6> pdf; Material bare = m; bare.coat = 0;
                BSDF(scaled(a, -1), b, n, bare, 1, 1.5f, false, pathFacets(scaled(a, -1), n, bare, st, 0), st, &th, &pdf);
                double r = 0; for (int k = 0; k < 6; k++) if (pdf[k] > 0) r += th[k].x * pdf[k];
                return r / b.z;
            };
            f_vl += eval(v, l) / (1 << 17), f_lv += eval(l, v) / (1 << 17);
        }
        const bool ok = f_vl > 0.025 && f_vl < 0.045 && fabs(f_vl - f_lv) < 0.001;
        failed += !ok;
        printf("coated gloss bent angles: v->l %.5f, l->v %.5f%s\n", f_vl, f_lv, ok ? "" : "  FAILED");
    }
    {
        const float b15 = 15.0f / 57.29578f, c30 = 30.0f / 57.29578f;
        Material m = mk(0.3f, 1, 0.3f); m.coat_tint = V(0.8f, 0.6f, 0.4f);
        const V v = normv(V(-0.8f, 0.2f, 0.5f)), l = normv(V(0.9f, -0.1f, 0.2f)), n(0, 0, 1);
        const int NR = 1 << 19;
        double sv[3] = {}, qv[3] = {}, sl[3] = {}, ql[3] = {}; uint32_t st = 31u;
        for (int i = 0; i < NR; i++) {
            const Random rb = pcg(st), rc = pcg(rb.state); st = rc.state;
            const float b = rb.value < 0.5f ? b15 : -b15, c = rc.value < 0.5f ? c30 : -c30;
            Surface S = {V(sinf(b), 0, cosf(b)), n, 0, m, false, st = pcg(st).state, 1.0f, false, 0, 0xFFFFFFFFu};
            S.material.coat_normal = V(sinf(c), 0, cosf(c)), S.relief_n = V(0, 0, 2 * cosf(b)), S.groove = 1;
            Material mm = S.material;
            auto run = [&](V a, V d, double* s, double* q) {
                FixedArray<Toward_0, 2> to = {{{d, 1, false, false, ZERO}, {}}}; FixedArray<Matrix<float, 3, 3>, 2> clit; uint32_t cf = 0;
                coatOn_0(&S, &mm, scaled(a, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false);
                const V r = clit[0].rows[0] + clit[0].rows[1] + clit[0].rows[2];
                const double x[3] = {r.x / d.z, r.y / d.z, r.z / d.z};
                for (int k = 0; k < 3; k++) s[k] += x[k], q[k] += x[k] * x[k];
            };
            run(v, l, sv, qv); S.random_state = st = pcg(st).state; run(l, v, sl, ql);
        }
        for (int k = 0; k < 3; k++) {
            const double av = sv[k] / NR, al = sl[k] / NR, se = sqrt((qv[k] / NR - av * av + ql[k] / NR - al * al) / NR);
            const bool ok = fabs(av - al) < 4 * se;
            failed += !ok;
            printf("coated tinted groove reciprocity ch%d: %.5f vs %.5f (%.2f SE)%s\n", k, av, al, (av - al) / se, ok ? "" : "  FAILED");
        }
    }
    {   // Full walkPaths furnace on bumped coated glass (1.5/c2.0), bumped leaning coat, and shared-groove coat+sheen
        sky = 1, lamp_radius = lamp_glow = 0, lamp_sampled = false, closure_count = 0, bounces = 32, cdf = true, summing = true, resampled = false;
        bumps = 20.0f / 57.29578f;
        for (const int k : {0, 1, 2}) {
            Material m = k == 0 ? mk(0.3f, 0, 0.3f, 1.5f) : mk(0.3f, 0, 1, 1);
            if (k == 0) m.transmission = 1, m.specular_level = 1, m.coat_ior = 2.0f;
            else if (k == 1) m.coat_normal = V(0.5f, 0, 0.8660254f);
            else m.sheen = ONE, m.sheen_roughness = 0.3f;
            scene = {{ZERO, 1, false, m, 1, false, Medium{ZERO, ZERO}}};
            const char* label = k == 0 ? "bumped coated glass 1.5/c2" : k == 1 ? "bumped leaning coat" : "bumped coat+sheen";
            furnace(label, V(0, 0, 3), ZERO, 0.33f, 1, failed);
        }
        bumps = 0;
    }
    {   // Coated absorptive medium glass with relief active (bumps > 0): must match bumps = 0
        sky = 0, lamp_radius = lamp_glow = 0, lamp_sampled = false, closure_count = 0, bounces = 16, cdf = false, summing = true, resampled = false;
        Material m = mk(0.2f, 0, 0.2f, 1.5f); m.transmission = 1, m.specular_level = 1;
        scene = {{ZERO, 0.5f, false, m, 1, true, Medium{ZERO, scaled(ONE, 2.0f)}},
            {ZERO, 5, false, lambert(0, 1), 1, false, Medium{ZERO, ZERO}}};
        double got[2], gse[2];
        for (const int b : {0, 1}) bumps = b ? 0.001f : 0.0f, got[b] = furnace("  ", V(0, 0, 3), ZERO, 0.2f, NAN, failed), gse[b] = furnace_se;
        bumps = 0;
        const bool ok = got[0] > 0.1 && fabs(got[0] - got[1]) < 4 * hypot(gse[0], gse[1]) + 0.002;
        failed += !ok;
        printf("coated medium glass (bumps=0 vs 0.001): %.5f +- %.5f vs %.5f +- %.5f%s\n", got[0], gse[0], got[1], gse[1], ok ? "" : "  FAILED");
    }
    fkClosureMaterial = closureMaterial, fkClosureWeight = closureWeight;
    for (const int order : {0, 1}) {
        closure_mats[order] = lambert(0.8f, 0), closure_mats[1 - order] = mk(0.3f, 1, 0.3f);
        closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
        sky = 0, cdf = false, bounces = 4, lamp_radius = 0.8f, lamp_glow = 5, summing = true, resampled = false;
        scene = {{ZERO, 1, false, closure_mats[0], 1, false, Medium{ZERO, ZERO}}};
        double lit[2], lse[2];
        for (const bool drawn : {false, true}) lamp_sampled = drawn, lit[drawn] = furnace("  ", V(2, 2, 0), ZERO, 0.2f, NAN, failed), lse[drawn] = furnace_se;
        const bool mix_ok = lit[0] > 0 && fabs(lit[0] - lit[1]) < 4 * hypot(lse[0], lse[1]);
        failed += !mix_ok;
        printf("coated mix order %d MIS before a lamp: %.5f +- %.5f sampled, %.5f +- %.5f unsampled%s\n", order, lit[1], lse[1], lit[0], lse[0], mix_ok ? "" : "  FAILED");
    }
    // FK #291: 0.5 matte + 0.5 rough white metal (metallic 1, 0.99, 0.8, 0.5; coat 0, 0.5, 1) before a wide lamp
    {   struct MixCase { const char* name; float metal, coat; };
        const MixCase CASES[] = {
            {"mix matte+metal m=1.00 c=0.0", 1.0f, 0.0f},
            {"mix matte+metal m=0.99 c=0.0", 0.99f, 0.0f},
            {"mix matte+metal m=0.80 c=0.0", 0.8f, 0.0f},
            {"mix matte+metal m=0.50 c=0.0", 0.5f, 0.0f},
            {"mix matte+metal m=1.00 c=0.5", 1.0f, 0.5f},
            {"mix matte+metal m=1.00 c=1.0", 1.0f, 1.0f},
            {"mix matte+metal m=0.95 c=0.5", 0.95f, 0.5f},
        };
        const int saved_paths = furnace_paths;
        furnace_paths = 1 << 19;
        for (const MixCase& mc : CASES) {
            Material a = lambert(1, 0), b = lambert(1, 0);
            b.metallic = mc.metal, b.roughness = 0.7f;
            if (mc.coat > 0) a.coat = b.coat = mc.coat, a.coat_ior = b.coat_ior = 1.5f, a.coat_tint = b.coat_tint = ONE;
            sky = 0, cdf = false, bounces = 1, lamp_radius = 1.5f, lamp_glow = 5, summing = true, resampled = false;
            double solo[2], sse[2];
            closure_count = 0, lamp_sampled = true;
            for (int k = 0; k < 2; k++) {
                scene = {{ZERO, 1, false, k ? b : a, 1, false, Medium{ZERO, ZERO}}};
                solo[k] = furnace("  ", V(2.2f, 0.3f, 0), ZERO, 0.12f, NAN, failed), sse[k] = furnace_se;
            }
            const double due = 0.5 * (solo[0] + solo[1]), due_se = 0.5 * hypot(sse[0], sse[1]);
            closure_mats[0] = a, closure_mats[1] = b;
            closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
            scene = {{ZERO, 1, false, a, 1, false, Medium{ZERO, ZERO}}};
            const double got = furnace("  ", V(2.2f, 0.3f, 0), ZERO, 0.12f, NAN, failed), got_se = furnace_se;
            const double rel = (got - due) / fmax(due, 1e-6);
            const bool ok = due > 0 && fabs(got - due) <= 4 * hypot(got_se, due_se);
            failed += !ok;
            printf("%s: mix %.5f +- %.5f vs due %.5f +- %.5f (%+.2f%%)%s\n",
                mc.name, got, got_se, due, due_se, 100 * rel, ok ? "" : "  FAILED");
        }
        furnace_paths = saved_paths, closure_count = 0;
    }
    // Rough coat (r=1, ior=2) over black diffuse: residual macronormal mirror keeps pdf=0 so sky MIS matches unsampled
    {   sky = 1, lamp_radius = lamp_glow = 0, lamp_sampled = false, closure_count = 0, bounces = 1, summing = true, resampled = false;
        Material m = lambert(0, 0); m.coat = 1, m.coat_roughness = 1.0f, m.coat_ior = 2.0f, m.coat_tint = ONE;
        scene = {{ZERO, 1, false, m, 1, false, Medium{ZERO, ZERO}}};
        double got[2], gse[2];
        for (const bool drawn : {false, true}) cdf = drawn, got[drawn] = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed), gse[drawn] = furnace_se;
        const bool ok = got[0] > 0.05 && fabs(got[0] - got[1]) < 4 * hypot(gse[0], gse[1]) + 0.002;
        failed += !ok;
        printf("rough coat r=1 residual sky MIS: %.5f +- %.5f sampled, %.5f +- %.5f unsampled%s\n", got[1], gse[1], got[0], gse[0], ok ? "" : "  FAILED");
    }
    // ReSTIR self-replay on coated+sheen and coated glass: outer sheen & glass-interior exits marked bounced
    for (const int kind : {0, 1}) {
        sky = 1, lamp_radius = lamp_glow = 0, lamp_sampled = false, closure_count = 0, bounces = 16, cdf = true, summing = false, resampled = true;
        Material m = kind == 0 ? mk(0.3f, 0, 1, 1) : mk(0.3f, 0, 0.3f, 1.5f);
        if (kind == 0) m.sheen = ONE, m.sheen_roughness = 0.3f;
        else m.transmission = 1, m.specular_level = 1, m.coat_ior = 2.0f;
        scene = {{ZERO, 1, false, m, 1, false, Medium{ZERO, ZERO}}};
        std::vector<std::pair<Domain, Reservoir>> kept;
        keeping = &kept;
        const double mean = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
        keeping = nullptr;
        const int bad = misreplayed(kept);
        const bool ok = !kept.empty() && bad == 0 && fabs(mean - 1) < 0.02;
        failed += !ok;
        printf("coated ReSTIR replay (%s): mean=%.4f, %d/%zu differ%s\n", kind ? "glass 1.5/c2.0" : "sheen", mean, bad, kept.size(), ok ? "" : "  FAILED");
    }
    bounces = 4, summing = true, resampled = false;
    sky = 1, lamp_radius = lamp_glow = 0, lamp_sampled = false, closure_count = 0, lobe_world = true;
    scene = {{ZERO, 1, false, mk(0.3f, 0, 1, 1), 1, false, Medium{ZERO, ZERO}}};
    double by[2], bse[2];
    for (const bool drawn : {false, true}) cdf = drawn, by[drawn] = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed), bse[drawn] = furnace_se;
    const bool sky_ok = by[0] > 0 && fabs(by[0] - by[1]) < 4 * hypot(bse[0], bse[1]) + 0.001;
    failed += !sky_ok;
    printf("coated matte, a world by the ray's kind: %.5f +- %.5f sampled, %.5f +- %.5f unsampled%s\n", by[1], bse[1], by[0], bse[0], sky_ok ? "" : "  FAILED");
    lobe_world = false, veils = true, cdf = true;
    double v_got[2], v_se[2];
    for (const bool drawn : {false, true}) {
        cdf = drawn;
        scene = {{ZERO, 1, false, mk(0.3f, 1, 0.3f), 1, false, Medium{ZERO, ZERO}}, {ZERO, 5, false, lambert(0, 0), 1, false, Medium{ZERO, ZERO}}};
        scene[1].veiled = 2u, scene[1].unshadowed = true;
        v_got[drawn] = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed), v_se[drawn] = furnace_se;
    }
    const bool veil_ok = v_got[0] > 0.5 && fabs(v_got[0] - v_got[1]) < 4 * hypot(v_se[0], v_se[1]) + 0.002;
    failed += !veil_ok;
    printf("coated metal, shell hidden from glossy: %.5f +- %.5f sampled, %.5f +- %.5f unsampled%s\n", v_got[1], v_se[1], v_got[0], v_se[0], veil_ok ? "" : "  FAILED");
    // FK #311: per-closure coatCovers in facetsToward and reliefToward on mixed closures
    {   veils = false, lobe_world = false, bumps = 0, sky = 0, cdf = false, bounces = 1, lamp_radius = 0.5f, lamp_glow = 5, lamp_sampled = true, summing = true, resampled = false;
        Material blk_metal = lambert(0, 0); blk_metal.metallic = 1, blk_metal.specular_tint = ZERO, blk_metal.roughness = 0.6f, blk_metal.anisotropy = 0.5f, blk_metal.tangent = V(1, 0, 0);
        Material coated_blk = blk_metal; coated_blk.albedo = ONE, coated_blk.specular_tint = ONE, coated_blk.coat = 1, coated_blk.coat_roughness = 0, coated_blk.coat_ior = 1.5f, coated_blk.coat_tint = ZERO;
        closure_mats[0] = blk_metal, closure_mats[1] = coated_blk, closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
        scene = {{ZERO, 1, false, blk_metal, 1, false, Medium{ZERO, ZERO}}};
        const double leak = furnace("  ", V(2, 0, 2), ZERO, 0.05f, NAN, failed);
        const bool ok = leak < 1e-6;
        failed += !ok;
        printf("coated black brushed metal mix facetsToward leak: %.5f +- %.5f of 0.00000%s\n", leak, furnace_se, ok ? "" : "  FAILED");
    }
    {   bumps = 0.6f, lobe_world = true, sky = 1, bounces = 1, lamp_radius = lamp_glow = 0, lamp_sampled = false, summing = true, resampled = false;
        Material blk_diff = lambert(0, 0);
        Material coated_blk = lambert(1, 0); coated_blk.coat = 1, coated_blk.coat_roughness = 0, coated_blk.coat_ior = 1.01f, coated_blk.coat_tint = ZERO;
        closure_mats[0] = blk_diff, closure_mats[1] = coated_blk, closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
        scene = {{ZERO, 1, false, blk_diff, 1, false, Medium{ZERO, ZERO}}};
        double m_got[2], m_se[2];
        for (const bool drawn : {false, true}) cdf = drawn, m_got[drawn] = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed), m_se[drawn] = furnace_se;
        const bool ok = fabs(m_got[1] - m_got[0]) < 4 * hypot(m_se[1], m_se[0]) + 5e-4;
        failed += !ok;
        printf("bumped coated black diff mix reliefToward sky: %.5f +- %.5f sampled, %.5f +- %.5f unsampled%s\n", m_got[1], m_se[1], m_got[0], m_se[0], ok ? "" : "  FAILED");
        bumps = 0, lobe_world = false, closure_count = 0;
    }
    {   // FK #290: white plastic partly under a clear coat (72 lights: 0 over 1%; headline coat=0.85, cr=0.1, cos=0.05)
        int over1 = 0, total = 0, bad_n = 0; double worst = 0, head_d = 0, head_se = 0;
        for (const float cw : {0.5f, 0.85f, 1.0f}) for (const float cr : {0.0f, 0.1f, 0.3f})
        for (const float pr : {0.1f, 0.3f}) for (const float cl : {1.0f, 0.5f, 0.2f, 0.05f}) {
            Material m = mk(cr, 0, pr, 1.5f); m.coat = cw, m.specular_level = 0.5f;
            Material bare = m; bare.coat = 0;
            const V l(sqrtf(fmaxf(0.0f, 1.0f - cl * cl)), 0, cl), n(0, 0, 1);
            const int N = 1 << 15; double s = 0, q = 0; ++total;
            for (int i = 0; i < N; i++) {
                const uint32_t seed = hash(total * 65537u + i);
                double w = 0;
                if (pcg(seed).value < cw) {
                    Surface S = {n, n, 0, m, false, seed, 1.0f, false, 0, 0xFFFFFFFFu};
                    FixedArray<Toward_0, 2> to = {}; FixedArray<Matrix<float, 3, 3>, 2> clit; Material mm = m; uint32_t cf = 0;
                    w = coatOn_0(&S, &mm, scaled(l, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false).throughput.x;
                } else w = sampleBSDF(scaled(l, -1), n, bare, 1.0f, bare.ior, seed, Vector<float, 2>(0, 0)).throughput.x;
                if (!std::isfinite(w)) { bad_n++; break; }
                s += w, q += w * w;
            }
            const double a = s / N, se = sqrt(fmax(0.0, q / N - a * a) / N);
            if (fabs(a - 1) > worst) worst = fabs(a - 1);
            if (fabs(a - 1) > 0.01) over1++;
            if (fabs(a - 1) > 4 * se + 0.005) bad_n++;
            if (cw == 0.85f && cr == 0.1f && pr == 0.3f && cl == 0.05f) head_d = a, head_se = se;
        }
        // Headline NEE integral (lit) at coat=0.85, cr=0.1, pr=0.3, cos=0.05
        const double TAU = 6.283185307179586; const float cw = 0.85f, cr = 0.1f, pr = 0.3f, cl = 0.05f, a_c = cr * cr;
        Material m = mk(cr, 0, pr, 1.5f); m.coat = cw, m.specular_level = 0.5f; Material bare = m; bare.coat = 0;
        const V l(sqrtf(1.0f - cl * cl), 0, cl), n(0, 0, 1);
        const int L = 16, P = 2048; double ls = 0, lq = 0;
        for (int lat = 0; lat < L; lat++) {
            const Random u0 = pcg(hash(901u + lat)), v0 = pcg(u0.state); double sum = 0;
            for (int kind = 0; kind < 2; kind++) for (int i = 0; i < P; i++) {
                const double u = (i + u0.value) / P, phi = TAU * fmod(i * 0.6180339887498949 + v0.value, 1.0);
                V v(float(sqrt(1 - u * u * u * u) * cos(phi)), float(sqrt(1 - u * u * u * u) * sin(phi)), float(u * u));
                if (kind == 1) {
                    const double t = sqrt(u / (1 - u)), hx = a_c * t * cos(phi), hy = a_c * t * sin(phi), inv = 1 / sqrt(hx * hx + hy * hy + 1);
                    V h(float(hx * inv), float(hy * inv), float(inv));
                    if (dotv(l, h) < 0) h = scaled(h, -1);
                    v = scaled(h, 2 * dotv(l, h)) - l; v = scaled(v, 1 / sqrtf(dotv(v, v)));
                }
                if (v.z <= 0) continue;
                const V sm = l + v, h = scaled(sm, 1 / fmaxf(sqrtf(dotv(sm, sm)), 1e-20f));
                const double k = (double(h.x) * h.x + double(h.y) * h.y) / (double(a_c) * a_c) + double(h.z) * h.z;
                const double q = (1 / (2 * TAU * sqrt(double(v.z))) + (dotv(sm, l) > 0 ? 2 * fabs(h.z) / (TAU * a_c * a_c * k * k * 4 * dotv(l, h)) : 0)) * P;
                const uint32_t seed = hash((lat * P + i) * 4u + kind + 7777u);
                double f = 0;
                if (pcg(seed).value < cw) {
                    Surface S = {n, n, 0, m, false, seed, 1.0f, false, 0, 0xFFFFFFFFu};
                    FixedArray<Toward_0, 2> to = {{{l, 1.0f, false, false, ZERO}, {l, 0, false, true, ZERO}}};
                    FixedArray<Matrix<float, 3, 3>, 2> clit; Material mm = m; uint32_t cf = 0;
                    coatOn_0(&S, &mm, scaled(v, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false);
                    f = clit[0].rows[0].x + clit[0].rows[1].x + clit[0].rows[2].x;
                } else f = faceBSDF(scaled(v, -1), l, n, n, bare, 1.0f, bare.ior, seed).x;
                sum += f / cl * v.z / q;
            }
            ls += sum, lq += sum * sum;
        }
        const double lit = ls / L, lse = sqrt(fmax(0.0, lq / L - lit * lit) / L);
        const bool ok = over1 == 0 && bad_n == 0 && fabs(lit - 1) <= 0.01 && fabs(lit - 1) < 4 * lse + 0.005;
        failed += !ok;
        printf("coated white plastic (%d lights): %d over 1%%, worst %.4f, 0.85/0.1@0.05 drawn=%.5f +- %.5f lit=%.5f +- %.5f%s\n",
            total, over1, worst, head_d, head_se, lit, lse, ok ? "" : "  FAILED");
    }
    // Rough coat (r=0.3) under a glass sheet with SMS: must not double-count caustics
    {   const auto kept_sms = std::make_tuple(scene, mesh, mesh_lo, mesh_hi, mesh_mat, sky, sun_rad, cdf, sun, bounces, manifold_on, veils, summing, resampled);
        Material coat = lambert(0, 0); coat.coat = 1, coat.coat_roughness = 0.3f, coat.coat_ior = 1.5f, coat.coat_tint = ONE;
        const Medium none = {ZERO, ZERO};
        scene = {{V(0, 0, -100), 100, false, coat, 1, false, none}};
        const V up(0, 0, 1), a(-1, -1, 1), b(1, -1, 1), c(1, 1, 1), d(-1, 1, 1);
        mesh = {{{a, b, c}, {up, up, up}}, {{a, c, d}, {up, up, up}}}, mesh_lo = V(-1, -1, 0.999f), mesh_hi = V(1, 1, 1.001f), mesh_mat = dielectric(1.5f);
        bounces = 2, sky = 0, sun = false, cdf = true, veils = false, summing = true, resampled = false;
        sun_w = 16, sun_h = 8, sun_col = 4, sun_row = 0, sun_rad = 50.0f;
        auto runCoat = [](int N, double& se) {
            const V cam(0, 0, 0.5f), dir(0, 0, -1);
            const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, dir}, true, 1e30f, true, NO_HIT, true);
            Domain dom = {cam, cam + scaled(dir, h.distance), h};
            double sum = 0, sum2 = 0;
            for (int i = 0; i < N; i++) {
                Reservoir path = {}; path.seed = hash(uint32_t(3 * i + 101)), path.path = stratumOf(i);
                Selection sel = {}; sel.random_state = hash(uint32_t(3 * i + 103)); sel.sums = true;
                walk_hook(dom, path, false, 1, &sel);
                const double y = sel.color.x;
                sum += y, sum2 += y * y;
            }
            const double mean = sum / N; se = sqrt(fmax(sum2 / N - mean * mean, 0.0) / N); return mean;
        };
        double p_se = 0, s_se = 0;
        manifold_on = false; const double c_pt = runCoat(1 << 17, p_se);
        manifold_on = true; const double c_sms = runCoat(1 << 15, s_se);
        const double cz = fabs(c_sms - c_pt) / hypot(p_se, s_se);
        const bool cok = c_pt > 0 && cz <= 4.0;
        failed += !cok;
        printf("rough coat r=0.3 SMS: PT %.5f +- %.5f, SMS %.5f +- %.5f (ratio %.4f, z=%.2f)%s\n", c_pt, p_se, c_sms, s_se, c_sms / c_pt, cz, cok ? "" : "  FAILED");
        std::tie(scene, mesh, mesh_lo, mesh_hi, mesh_mat, sky, sun_rad, cdf, sun, bounces, manifold_on, veils, summing, resampled) = kept_sms;
    }
    // Rough coat (r=0.3) ReSTIR reconnections + pairwise shift beside sheen and own coat normal
    {   const Medium none = {ZERO, ZERO};
        Material plain = lambert(0, 0); plain.coat = 1, plain.coat_roughness = 0.3f, plain.coat_ior = 1.5f, plain.coat_tint = ONE;
        bounces = 2, sky = 1, cdf = false, veils = false, summing = false, resampled = true, sun = false, lamp_radius = lamp_glow = 0;
        for (const int mode : {0, 1}) {
            Material other = plain;
            if (mode == 0) other.sheen = ONE, other.sheen_roughness = 0.3f;
            else other.coat_normal = V(0.5f, 0, 0.8660254f);
            const auto view = [&](int k) { scene = {{V(0, 0, -3), 2.0f, false, k ? other : plain, 1, false, none}}; };
            std::vector<std::pair<Domain, Reservoir>> paths[2];
            for (const int k : {0, 1}) view(k), keeping = &paths[k], furnace("  ", ZERO, V(0, 0, -1), 0, NAN, failed);
            keeping = nullptr;
            int reconnected = 0;
            for (const auto& [dom, r] : paths[0]) reconnected += (r.path >> 10 & 3) != 0;
            for (const int k : {0, 1}) {
                int bad = 0; double off = 0, off2 = 0;
                const size_t n = paths[k].size();
                for (size_t i = 0; i < n; i++) {
                    const auto& [dom, r] = paths[k][i];
                    const auto& [odom, y] = paths[1 - k][i];
                    Selection sel = {};
                    view(1 - k); const float there = r.w > 0 ? walk_hook(odom, r, true, 1, &sel).f[0] : 0;
                    view(k); const float here = y.w > 0 ? walk_hook(dom, y, true, 1, &sel).f[0] : 0;
                    if (r.w > 0) bad += !(fabsf(walk_hook(dom, r, true, 1, &sel).f[0] - r.f[0]) <= 1e-3f * r.f[0]);
                    const double moved = (r.w > 0 ? r.w * r.f[0] * (r.f[0] / (r.f[0] + there) - 1) : 0)
                        + (here > 0 ? y.w * here * y.f[0] / (y.f[0] + here) : 0);
                    off += moved / n, off2 += moved * moved / n;
                }
                const double se = sqrt(fmax(off2 - off * off, 0.0) / n);
                const bool ok = reconnected > 0 && bad == 0 && fabs(off) < 4 * se + 1e-5;
                failed += !ok;
                printf("rough coat ReSTIR shift (%s, px %d): rc=%d, bad=%d, off %.5f +- %.5f%s\n",
                    mode ? "own normal" : "sheen", k, reconnected, bad, off, se, ok ? "" : "  FAILED");
            }
        }
    }
    veils = summing = resampled = false, cdf = true, bounces = 64;
    // Coated thin glass and coated translucent: coat on both faces -> Helmholtz reciprocity (cos 0.95 vs -0.15) and exact furnace
    for (const int kind : {0, 1}) {
        Material m = kind == 0 ? mk(0.2f, 0, 0.3f, 1.5f) : mk(0.1f, 0, 1, 1.5f);
        if (kind == 0) m.albedo = scaled(ONE, 0.3f), m.translucent = scaled(ONE, 0.7f), m.roughness = 0.5f, m.specular_level = 0;
        else m.albedo = ONE, m.transmission = 1, m.roughness = 0.3f, m.specular_level = 1, m.dispersion = -1;
        m.coat_tint = V(0.8f, 0.6f, 0.4f);
        const float cv = 0.95f, cl = -0.15f;
        const V v(sqrtf(1 - cv * cv), 0, cv), l(-sqrtf(1 - cl * cl), 0, cl), n(0, 0, 1);
        const int NR = 1 << 17;
        double sv[3] = {}, qv[3] = {}, sl[3] = {}, ql[3] = {}; uint32_t st = 41u + kind;
        for (int i = 0; i < NR; i++) {
            Surface S = {n, n, 0, m, false, st = pcg(st).state, 1.0f, false, 0, 0xFFFFFFFFu};
            auto run = [&](V a, V d, double* s, double* q) {
                FixedArray<Toward_0, 2> to = {{{d, 1, false, false, ZERO}, {}}}; FixedArray<Matrix<float, 3, 3>, 2> clit; uint32_t cf = 0;
                coatOn_0(&S, &m, scaled(a, -1), 0, Vector<uint32_t, 2>(0, 0), &to, &clit, &cf, false);
                const V r = clit[0].rows[0] + clit[0].rows[1] + clit[0].rows[2];
                const double inv = 1.0 / fabs(double(d.z)), x[3] = {r.x * inv, r.y * inv, r.z * inv};
                for (int c = 0; c < 3; c++) s[c] += x[c], q[c] += x[c] * x[c];
            };
            run(v, l, sv, qv); S.random_state = st = pcg(st).state; run(l, v, sl, ql);
        }
        for (int c = 0; c < 3; c++) {
            const double av = sv[c] / NR, al = sl[c] / NR, se = sqrt((qv[c] / NR - av * av + ql[c] / NR - al * al) / NR);
            const bool ok = av > 0 && al > 0 && fabs(av - al) < 4 * se + 1e-4;
            failed += !ok;
            printf("coated %s reciprocity ch%d: %.5f vs %.5f (ratio %.3f, %.2f SE)%s\n", kind ? "thin glass" : "translucent", c, av, al, al > 0 ? av / al : 0, se > 0 ? (av - al) / se : 0, ok ? "" : "  FAILED");
        }
    }
    {   // Full walkPaths furnace on coated translucent, coated thin glass (rough & smooth), and coated+sheened thin glass
        veils = false, sky = 1, lamp_radius = lamp_glow = 0, lamp_sampled = false, closure_count = 0, bounces = 64, cdf = true, summing = true, resampled = false;
        for (const int k : {0, 1, 2, 3}) {
            Material m = mk(k == 2 ? 0.0f : 0.2f, 0, 1, 1.5f); m.coat_ior = k == 3 ? 1.5f : 2.0f;
            if (k == 0) m.albedo = scaled(ONE, 0.4f), m.translucent = scaled(ONE, 0.6f), m.specular_level = 0;
            else m.albedo = ONE, m.transmission = 1, m.roughness = k == 2 ? 0.0f : 0.3f, m.specular_level = 1, m.dispersion = -1;
            if (k == 3) m.sheen = ONE, m.sheen_roughness = 0.3f;
            scene = {{ZERO, 1, false, m, 1, false, Medium{ZERO, ZERO}}};
            furnace(k == 0 ? "coated translucent furnace" : k == 1 ? "coated rough thin glass furnace" : k == 2 ? "coated smooth thin glass furnace" : "coated+sheen thin glass furnace", V(0, 0, 3), ZERO, 0.3f, 1, failed);
        }
    }
    {   // Opposite-face coat & sheen transmission NEE must use BOUNCE_TRANSMISSION for visibility and MIS competition
        Material m = mk(0.3f, 0, 1, 1.5f); m.albedo = ZERO, m.translucent = ONE, m.specular_level = 0, m.sheen = ONE, m.sheen_roughness = 0.3f;
        const float b = 25.0f / 57.29578f; const V v(0.5f, 0, 0.8660254f), l(0.5f, 0, -0.8660254f), n(0, 0, 1);
        double sum[4] = {}; const uint32_t masks[4] = {0u, 4u, 3u, 3u << 4}; // none, hide trans, hide diff+gloss, block diff+gloss MIS
        for (int i = 0; i < 8192; i++) for (int k = 0; k < 4; k++) {
            Surface S = {V(sinf(b), 0, cosf(b)), n, 0, m, false, hash(i + 1), 1.0f, false, 0, 0xFFFFFFFFu};
            S.relief_n = V(0, 0, 2 * cosf(b)), S.groove = 1.0f;
            FixedArray<Toward_0, 2> to = {{{l, 1.0f, true, false, ZERO}, {}}}; FixedArray<Matrix<float, 3, 3>, 2> clit; uint32_t cf = 0;
            coatOn_0(&S, &m, scaled(v, -1), 0, Vector<uint32_t, 2>(masks[k], 0), &to, &clit, &cf, false);
            sum[k] += clit[0].rows[2].x;
        }
        const bool ok = sum[0] > 1.0 && sum[1] == 0.0 && sum[2] == sum[0] && sum[3] == sum[0];
        failed += !ok;
        printf("coated back-face trans masks: open=%.4f hideT=%.4f hideDG=%.4f blockDG=%.4f%s\n", sum[0], sum[1], sum[2], sum[3], ok ? "" : "  FAILED");
    }
    // Coated IOR 1 transmitting pane with occluder_rule: exact furnace = 1.000 (full and partial coat) and tinted Beer-Lambert
    veils = false, occluder_rule = true, bounces = 64, summing = true, resampled = false, sky = 1, lamp_radius = lamp_glow = 0, lamp_sampled = false, closure_count = 0;
    for (const int k : {0, 1, 2}) {
        Material m = dielectric(1.0f);
        m.coat = k == 1 ? 0.5f : 1.0f, m.coat_roughness = k == 0 ? 0.0f : 0.2f, m.coat_ior = 1.5f;
        m.coat_tint = k == 2 ? scaled(ONE, 0.5f) : ONE;
        scene = {{ZERO, 0.5f, false, lambert(1, 0), 1, false, Medium{ZERO, ZERO}}, {ZERO, 1, false, m, 1, false, Medium{ZERO, ZERO}}};
        if (k < 2) {
            cdf = true;
            furnace(k == 0 ? "coated IOR 1 pane, occluders" : "half-coated IOR 1 pane, occluders", V(0, 0, 3), ZERO, 0.3f, 1, failed);
        } else {
            cdf = false;
            const double unsampled = furnace("tinted coated IOR 1 pane, unsampled", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
            cdf = true;
            furnace("tinted coated IOR 1 pane, occluders", V(0, 0, 3), ZERO, 0.3f, unsampled, failed);
        }
    }
    // FK #317: rough thin-walled glass at IOR 1.0 with occluder_rule: exact furnace = 1.000 and unsampled == occluders
    for (const float aniso : {0.0f, 0.8f}) {
        Material m = dielectric(1.0f);
        m.roughness = 0.5f, m.dispersion = -1.0f, m.anisotropy = aniso, m.tangent = V(1, 0, 0);
        scene = {{ZERO, 0.5f, false, lambert(1, 0), 1, false, Medium{ZERO, ZERO}}, {ZERO, 1, false, m, 1, false, Medium{ZERO, ZERO}}};
        cdf = true;
        furnace(aniso > 0 ? "thinBrushed IOR 1 furnace, occluders" : "thinRound IOR 1 furnace, occluders", V(0, 0, 3), ZERO, 0.3f, 1, failed);
        m.albedo = scaled(ONE, 0.49f);
        scene[1].material = m;
        cdf = false;
        const double unsampled = furnace(aniso > 0 ? "tinted thinBrushed IOR 1, unsampled" : "tinted thinRound IOR 1, unsampled", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
        cdf = true;
        furnace(aniso > 0 ? "tinted thinBrushed IOR 1, occluders" : "tinted thinRound IOR 1, occluders", V(0, 0, 3), ZERO, 0.3f, unsampled, failed);
    }
    occluder_rule = false;
    // FK #331: ReSTIR coated connect/arrived replay must suppress aim so aimLobe is not applied to LOBE_COAT
    for (const int k : {0, 1, 2}) {
        sky = 0, lamp_radius = lamp_glow = 0, lamp_sampled = false, closure_count = 0, bounces = 4, cdf = false, summing = false, resampled = true;
        aiming = true, aim_dir = normv(V(0.2f, 0.3f, -0.93f)), aim_width = k == 0 ? 1e-2f : 1e-4f;
        Material m = lambert(0.5f, 1.0f);
        if (k < 2) m.coat = 1, m.coat_roughness = 0.35f, m.coat_ior = 1.5f, m.coat_tint = ONE;
        else m.metallic = 1, m.roughness = 0.35f, m.specular_tint = ONE;
        scene = {{ZERO, 4, true, m, 1, false, Medium{ZERO, ZERO}}};
        std::vector<std::pair<Domain, Reservoir>> kept;
        keeping = &kept;
        furnace("  ", V(0, 0, -2), V(0, 0, 4), 0.2f, NAN, failed);
        keeping = nullptr;
        int rcS = 0, badJ = 0;
        float minJ = 1e30f, maxJ = 0;
        for (const auto& [dom, r] : kept) {
            if ((r.path >> 10 & 3) != 1) continue;
            rcS++;
            Selection sel = {};
            const Shift shift = walk_hook(dom, r, true, 1, &sel);
            const bool okJ = shift.jac > 0 && fabsf(shift.jac - 1.0f) <= 2e-3f && fabsf(shift.f[0] / shift.jac - r.f[0]) <= 2e-3f * r.f[0];
            badJ += !okJ;
            if (shift.jac > 0) minJ = fminf(minJ, shift.jac), maxJ = fmaxf(maxJ, shift.jac);
        }
        const bool ok = rcS > 0 && badJ == 0;
        failed += !ok;
        printf("coated ReSTIR aim (%s): rcS=%d badJ=%d J=[%.5f, %.5f]%s\n",
            k == 0 ? "coat a2=1e-2" : k == 1 ? "coat a2=1e-4" : "metal ctrl a2=1e-4", rcS, badJ, minJ, maxJ, ok ? "" : "  FAILED");
    }
    aiming = false, summing = true, resampled = false;
    {   // FK #329: mixed && coated sky NEE lobe routing & veiled visibility must inspect picked material
        const Medium none = {ZERO, ZERO};
        const int N = 1 << 15;
        Material trans = lambert(0, 0); trans.translucent = ONE;
        Material ctrans = trans; ctrans.coat = 1, ctrans.coat_roughness = 0.2f, ctrans.coat_ior = 1.5f, ctrans.coat_tint = ONE;
        Material clear = dielectric(1.0f);
        Material glass = dielectric(1.5f); glass.roughness = 0.2f;
        Material blended_t = ctrans; blended_t.transmission = 0.5f;
        Material diff = lambert(0.8f, 0);
        Material cdiff = diff; cdiff.coat = 1, cdiff.coat_roughness = 0.2f, cdiff.coat_ior = 1.5f, cdiff.coat_tint = ONE;
        Material metal = lambert(0.8f, 0); metal.metallic = 1, metal.roughness = 0.2f;
        auto check_rgb = [&](const char* name, Material outer, Material c0, Material c1, uint32_t cc) {
            closure_mats[0] = c0, closure_mats[1] = c1, closure_weights[0] = closure_weights[1] = 0.5f, closure_count = cc;
            scene = {{ZERO, 1, false, outer, 1, false, none}};
            const V from(0, 0, 3), dir(0, 0, -1);
            const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dir}, true, 1e30f, true, NO_HIT, true);
            const Domain dom = {from, from + scaled(dir, hit.distance), hit};
            lobe_world = lobe_rgb = met_once = true, veils = false, bounces = 2, sky = 1, summing = true, resampled = false;
            double m[2][3] = {}, se[2][3] = {};
            for (const bool drawn : {false, true}) {
                cdf = drawn; double s[3] = {}, s2[3] = {};
                for (int i = 0; i < N; i++) {
                    Reservoir r = {}; r.seed = hash(2 * i + 1); Selection sel = {}; sel.sums = true;
                    walk_hook(dom, r, false, 1, &sel);
                    for (int k = 0; k < 3; k++) s[k] += sel.color[k], s2[k] += double(sel.color[k]) * sel.color[k];
                }
                for (int k = 0; k < 3; k++) m[drawn][k] = s[k] / N, se[drawn][k] = sqrt(fmax(s2[k] / N - m[drawn][k] * m[drawn][k], 0) / N);
            }
            met_once = false;
            bool ok = true;
            for (int k = 0; k < 3; k++) ok = ok && fabs(m[1][k] - m[0][k]) < 4 * hypot(se[1][k], se[0][k]) + 0.02;
            failed += !ok;
            printf("mixed-coat NEE %s: no-nee (%.4f,%.4f,%.4f) nee (%.4f,%.4f,%.4f)%s\n",
                name, m[0][0], m[0][1], m[0][2], m[1][0], m[1][1], m[1][2], ok ? "" : "  FAILED");
        };
        check_rgb("2A ctrl unmixed", ctrans, ctrans, clear, 0);
        check_rgb("2B ctrl uncoated+clear", blended_t, trans, clear, 2);
        check_rgb("2C coated-trans+clear", blended_t, ctrans, clear, 2);
        check_rgb("2D coated-trans+glass", blended_t, ctrans, glass, 2);
        check_rgb("2F coated-diff+metal", metal, cdiff, metal, 2);
        // 2E: veiledUsed() on mix(coated-trans+clear) lobe & mix(diff+metal) veiled glossy shell
        lobe_world = lobe_rgb = false, veils = true, bounces = 2, sky = 1, summing = true, resampled = false;
        closure_mats[0] = ctrans, closure_mats[1] = clear, closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
        scene = {{ZERO, 1, false, blended_t, 1, false, none}, {ZERO, 5, false, lambert(0, 0), 1, false, none}};
        scene[1].veiled = 4u; cdf = true; veiled_lobes = 0;
        { const int saved = furnace_paths; furnace_paths = 1 << 12; furnace("  ", V(0, 0, 3), ZERO, 0.25f, NAN, failed); furnace_paths = saved; }
        const bool vl_ok = (veiled_lobes & (1u << 7)) != 0 && (veiled_lobes & (1u << 1)) == 0;
        failed += !vl_ok;
        printf("mixed-coat NEE 2E veiled lobes: 0x%x (want dt=0x80, no refr=0x2)%s\n", veiled_lobes, vl_ok ? "" : "  FAILED");
        closure_mats[0] = diff, closure_mats[1] = metal, closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
        scene = {{ZERO, 1, false, metal, 1, false, none}, {ZERO, 5, false, lambert(0, 0), 1, false, none}};
        scene[1].veiled = 2u;
        const int saved_paths = furnace_paths; furnace_paths = N;
        double vm[2], vse[2];
        for (const bool drawn : {false, true}) cdf = drawn, vm[drawn] = furnace("  ", V(0, 0, 3), ZERO, 0.25f, NAN, failed), vse[drawn] = furnace_se;
        const bool vok = fabs(vm[1] - vm[0]) < 4 * hypot(vse[1], vse[0]) + 0.005;
        failed += !vok;
        printf("mixed-coat NEE 2E veiled(glossy) mix(diff+metal): no-nee %.4f +- %.4f nee %.4f +- %.4f%s\n", vm[0], vse[0], vm[1], vse[1], vok ? "" : "  FAILED");
        veils = lobe_world = lobe_rgb = false, closure_count = 0, bounces = 64, furnace_paths = saved_paths;
    }
    {   // FCPT #423: RC_NONE END_ENV replay must follow delta bounces to escape so clear glass under white sky stays 1
        const Medium none = {ZERO, ZERO};
        const uint32_t saved_b = bounces;
        const int saved_p = furnace_paths;
        const V saved_below = below;
        bounces = 32, furnace_paths = 4096, sky = 1, cdf = false, summing = false, resampled = true, veils = false;
        for (const int mode : {0, 1}) {
            Material m = dielectric(1.45f);
            if (mode == 1) m.albedo = V(0.3f, 0.7f, 0.9f), below = V(0, 0, -1);
            else below = ZERO;
            scene = {{ZERO, 1, false, m, 1, true, none}};
            const V dirs[2] = {V(0, 0, -1), normv(V(0.25f, 0, -0.9682458f))};
            std::vector<std::pair<Domain, Reservoir>> paths[2];
            for (const int k : {0, 1}) {
                const V from(0, 0, 3);
                const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dirs[k]}, true, 1e30f, true, NO_HIT, true);
                if (hit.instance_index == 0xFFFFFFFFu) failed++;
                const Domain dom = {from, from + scaled(dirs[k], hit.distance), hit};
                for (int i = 0; i < furnace_paths; i++) {
                    Reservoir r = {}; r.seed = hash(17u * uint32_t(i) + 100003u * uint32_t(k) + 7u);
                    Selection sel = {}; sel.random_state = hash(r.seed + 1u);
                    walk_hook(dom, r, false, 1, &sel);
                    paths[k].push_back({dom, finalize(sel, 1.0f)});
                }
            }
            double max_dev = 0, off[3] = {}, off2[3] = {};
            int zero_shifts = 0;
            const size_t n = paths[0].size();
            for (size_t i = 0; i < n; i++) {
                const auto& [d0, r0] = paths[0][i]; const auto& [d1, r1] = paths[1][i];
                Selection s0 = {}, s1 = {};
                const Shift t01 = r0.w > 0 ? walk_hook(d1, r0, true, 0, &s0) : Shift{};
                const Shift t10 = r1.w > 0 ? walk_hook(d0, r1, true, 0, &s1) : Shift{};
                zero_shifts += (r0.w > 0 && t01.jac == 0) + (r1.w > 0 && t10.jac == 0);
                const float p0 = resamplingTarget(r0.f), p1 = resamplingTarget(r1.f);
                const float p01 = resamplingTarget(t01.f), p10 = resamplingTarget(t10.f);
                const float m0 = p0 > 0 ? p0 / (p0 + p01) : 0.0f;
                const float m1 = p1 > 0 ? p1 / (p1 + p10) : 0.0f;
                for (int c = 0; c < 3; c++) {
                    const double est = (r0.w > 0 ? double(m0) * r0.w * r0.f[c] : 0.0)
                        + (p10 > 0 ? double(m1) * r1.w * t10.f[c] : 0.0);
                    const double base = r0.w > 0 ? double(r0.w) * r0.f[c] : 0.0;
                    if (mode == 0) max_dev = fmax(max_dev, fabs(est - 1.0));
                    off[c] += (est - base) / n; off2[c] += (est - base) * (est - base) / n;
                }
            }
            bool ok = true;
            for (int c = 0; c < 3; c++) {
                const double se = sqrt(fmax(off2[c] - off[c] * off[c], 0.0) / n);
                ok = ok && fabs(off[c]) < 4 * se + 1e-5;
            }
            if (mode == 0) ok = ok && zero_shifts == 0 && max_dev < 1e-5;
            failed += !ok;
            printf("clear glass ReSTIR shift (%s): zero=%d max_dev=%.6f off=(%.5f,%.5f,%.5f)%s\n",
                mode == 0 ? "white sky" : "tinted+RR+half-sky", zero_shifts, max_dev, off[0], off[1], off[2], ok ? "" : "  FAILED");
        }
        below = saved_below, bounces = saved_b, furnace_paths = saved_p, summing = true, resampled = false;
    }
}

static void thinGlass(int& failed) {
    // 5l. Thin glass walls (2, 4, and 6 faces) separated by air gaps: flat analytic, ultra-thin det stability,
    // curved smooth, and rippled (mapped-normal) walls
    const Medium none = {ZERO, ZERO};
    auto buildWalls = [](int nw, int nx, int ny, float half, float thick, float gap, float curve, float offx = 0.0f) {
        mesh.clear(); mesh_lo = V(1e9f, 1e9f, 1e9f); mesh_hi = V(-1e9f, -1e9f, -1e9f);
        for (int w = 0; w < nw; w++) {
            const float z0 = 0.12f + w * (thick + gap);
            for (int side = 0; side < 2; side++) {
                const float zb = z0 + (side ? thick : 0.0f);
                auto vtx = [&](int ix, int iy, V& p, V& n) {
                    const float x = -half + 2.0f * half * ix / nx, y = -half + 2.0f * half * iy / ny;
                    p = V(offx + x, y, zb - curve * (x * x + y * y));
                    const float gx = -2.0f * curve * x, gy = -2.0f * curve * y;
                    n = side ? normv(V(-gx, -gy, 1.0f)) : normv(V(gx, gy, -1.0f));
                    for (int a = 0; a < 3; a++) mesh_lo[a] = fminf(mesh_lo[a], p[a] - 1e-4f), mesh_hi[a] = fmaxf(mesh_hi[a], p[a] + 1e-4f);
                };
                for (int iy = 0; iy < ny; iy++) for (int ix = 0; ix < nx; ix++) {
                    V p00, n00, p10, n10, p01, n01, p11, n11;
                    vtx(ix, iy, p00, n00); vtx(ix + 1, iy, p10, n10); vtx(ix, iy + 1, p01, n01); vtx(ix + 1, iy + 1, p11, n11);
                    if (side) mesh.push_back({{p00, p10, p11}, {n00, n10, n11}}), mesh.push_back({{p00, p11, p01}, {n00, n11, n01}});
                    else mesh.push_back({{p00, p11, p10}, {n00, n11, n10}}), mesh.push_back({{p00, p01, p11}, {n00, n01, n11}});
                }
            }
        }
    };
    auto runRay = [](V cam, V dir, int N, double& mean, double& se, double& sd, uint32_t off) {
        const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, dir}, true, 1e30f, true, NO_HIT, true);
        const Domain dom = {cam, cam + scaled(dir, h.distance), h};
        double sum = 0, sum2 = 0;
        for (int i = 0; i < N; i++) {
            const uint32_t k = uint32_t(i) + off;
            Reservoir path = {}; path.seed = hash(3 * k + 101), path.path = stratumOf(i);
            Selection sel = {}; sel.random_state = hash(3 * k + 103); sel.sums = true;
            const long drawn = caster_draws;
            const float end = walk_hook(dom, path, false, 1, &sel).jac;
            caster_draws_max = std::max(caster_draws_max, caster_draws - drawn);
            sms_lit += manifold_on && sel.color.x + sel.glow.x > 0;
            const double y = double(sel.color.x) + partsPast(dom, path, end, i, sel).color.x;
            sum += y, sum2 += y * y;
        }
        mean = sum / N;
        const double var = fmax(sum2 / N - mean * mean, 0.0);
        sd = sqrt(var), se = sqrt(var / N);
    };
    auto nowMs = []() {
        timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
        return ts.tv_sec * 1e3 + ts.tv_nsec * 1e-6;
    };
    const float gap = 0.08f, thin = 1.1e-3f;
    camera_fog = world = none; mesh_encloses = false; mesh_vol = none;
    mesh_mat = dielectric(1.5f); scene = {{V(0, 0, -0.01f), 0.01f, false, lambert(0.8f, 0), 1, false, none}};
    // (a) Flat thin glass walls: 2 m & 16 m wide, 0.25..5 mm, 2/4/6 faces, 100 m off origin (independent seeds, 16k/case)
    cdf = false, sun_rad = 0, sky = 0, sun = true, sun_intensity = 10.0f;
    map_amp = map_freq = 0;
    struct WallCase { int nw; float half, thick, offx; const char* tag; };
    uint32_t seed_off = 1u << 22;
    for (const WallCase wc : std::initializer_list<WallCase>{
            {1, 1.0f, 2.5e-4f, 0.0f, "flat 2m 0.25mm 2f"}, {2, 1.0f, 2.5e-4f, 0.0f, "flat 2m 0.25mm 4f"},
            {3, 1.0f, 2.5e-4f, 0.0f, "flat 2m 0.25mm 6f"}, {1, 1.0f, 5.0e-4f, 0.0f, "flat 2m 0.5mm 2f"},
            {2, 1.0f, 5.0e-4f, 0.0f, "flat 2m 0.5mm 4f"}, {1, 1.0f, thin, 0.0f, "flat 2m 1.1mm 2f"},
            {2, 1.0f, thin, 0.0f, "flat 2m 1.1mm 4f"}, {3, 1.0f, thin, 0.0f, "flat 2m 1.1mm 6f"},
            {1, 1.0f, 5.0e-3f, 0.0f, "flat 2m 5mm 2f"}, {3, 1.0f, 5.0e-3f, 0.0f, "flat 2m 5mm 6f"},
            {1, 8.0f, 4.0e-3f, 0.0f, "flat 16m 4mm 2f"}, {3, 8.0f, 4.0e-3f, 0.0f, "flat 16m 4mm 6f"},
            {3, 1.0f, 2.5e-4f, 100.0f, "flat 100m 2m 0.25mm 6f"}}) {
        buildWalls(wc.nw, 3, 3, wc.half, wc.thick, gap, 0.0f, wc.offx);
        scene = {{V(wc.offx, 0, -0.01f), 0.01f, false, lambert(0.8f, 0), 1, false, none}};
        sun_pos = V(wc.offx, 0, 0.7f);
        bounces = uint32_t(2 * wc.nw), caster_draws = caster_draws_max = sms_lit = 0;
        const double deff = (0.7 - wc.nw * wc.thick) + wc.nw * wc.thick / 1.5;
        const double truth = (0.8 / 3.141592653589793) * pow(0.96, 2 * wc.nw) * 10.0 / (deff * deff);
        double m, se, sd;
        const double t0 = nowMs();
        manifold_on = true; runRay(V(wc.offx, 0, 0.05f), V(0, 0, -1), 1 << 14, m, se, sd, seed_off);
        seed_off += 1000003u;
        const double ms = nowMs() - t0;
        const bool ok = fabs(m - truth) <= fmax(3.5 * se, 2e-3 * truth) && sms_lit > 10000 && caster_draws_max < 64;
        failed += !ok;
        printf("manifold thin glass %s: analytic %.5f, SMS %.5f +- %.5f, lit %ld, draws %.2f/p (max %ld), %.1f ms%s\n",
            wc.tag, truth, m, se, sms_lit, double(caster_draws) / (1 << 14), caster_draws_max, ms, ok ? "" : "  FAILED");
    }
    // Extreme lever-arm thin glass: point 5 mm from 1 mm pane, 2nd/3rd panes 5 m on, 16 m wide (bounds step on every face)
    // Whose solves need more steps than thin chains are given: one path in eight is lit, where main lights next to none
    for (const int nw : {2, 3}) {
        mesh.clear(); mesh_lo = V(1e9f, 1e9f, 1e9f); mesh_hi = V(-1e9f, -1e9f, -1e9f);
        auto addPane = [](float z0, float th, float half) {
            for (int side = 0; side < 2; side++) {
                const float z = side ? z0 + th : z0;
                const V n = side ? V(0, 0, 1) : V(0, 0, -1);
                const V p00(-half, -half, z), p10(half, -half, z), p01(-half, half, z), p11(half, half, z);
                if (side) mesh.push_back({{p00, p10, p11}, {n, n, n}}), mesh.push_back({{p00, p11, p01}, {n, n, n}});
                else mesh.push_back({{p00, p11, p10}, {n, n, n}}), mesh.push_back({{p00, p01, p11}, {n, n, n}});
                for (const V p : {p00, p10, p01, p11}) for (int a = 0; a < 3; a++)
                    mesh_lo[a] = fminf(mesh_lo[a], p[a] - 1e-4f), mesh_hi[a] = fmaxf(mesh_hi[a], p[a] + 1e-4f);
            }
        };
        addPane(0.005f, 0.001f, 8.0f); addPane(5.006f, 0.001f, 8.0f); if (nw == 3) addPane(5.106f, 0.001f, 8.0f);
        const float zL = nw == 2 ? 5.5f : 5.6f;
        scene = {{V(0.1f, 0, -0.01f), 0.01f, false, lambert(0.8f, 0), 1, false, none}};
        sun_pos = V(0.1f, 0, zL); bounces = uint32_t(2 * nw); caster_draws = caster_draws_max = sms_lit = 0;
        const double deff = (zL - nw * 0.001) + nw * 0.001 / 1.5;
        const double truth = (0.8 / 3.141592653589793) * pow(0.96, 2 * nw) * 10.0 / (deff * deff);
        double m, se, sd; const double t0 = nowMs();
        manifold_on = true; runRay(V(0.1f, 0, 0.004f), V(0, 0, -1), 1 << 14, m, se, sd, seed_off); seed_off += 1000003u;
        const double ms = nowMs() - t0;
        const bool ok = fabs(m - truth) <= fmax(3.5 * se, 2e-3 * truth) && sms_lit > 1000 && caster_draws_max < 64;
        failed += !ok;
        printf("manifold thin glass lever 5mm->5m 16m %df: analytic %.5f, SMS %.5f +- %.5f, lit %ld, draws %.2f/p (max %ld), %.1f ms%s\n",
            2 * nw, truth, m, se, sms_lit, double(caster_draws) / (1 << 14), caster_draws_max, ms, ok ? "" : "  FAILED");
    }
    // Wide-floor room case: SMS matches analytic caustic + non-SMS reflection off glass underside from outer floor
    scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
    sun_pos = V(0, 0, 0.7f);
    {
        buildWalls(1, 3, 3, 0.40f, thin, gap, 0.0f);
        bounces = 2;
        const double deff = (0.7 - thin) + thin / 1.5;
        const double caustic = (0.8 / 3.141592653589793) * 0.96 * 0.96 * 10.0 / (deff * deff);
        double ind_m, ind_se, ind_sd, m, se, sd;
        manifold_on = false; runRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 15, ind_m, ind_se, ind_sd, seed_off);
        caster_draws = caster_draws_max = sms_lit = 0;
        manifold_on = true; runRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 14, m, se, sd, seed_off + 1000003u);
        const double truth = caustic + ind_m;
        const bool ok = fabs(m - truth) <= 3.5 * hypot(se, ind_se) && sms_lit > 10000 && caster_draws_max < 64;
        failed += !ok;
        printf("manifold thin glass wide-floor 1.1mm 2f: truth %.5f (caustic %.5f + ind %.5f), SMS %.5f +- %.5f%s\n",
            truth, caustic, ind_m, m, se, ok ? "" : "  FAILED");
    }
    // (b) Curved smooth & (c) rippled thin glass walls (2, 4, 6 faces): sphere lamp, PT vs SMS
    sun = false, lamp_pos = V(0.03f, 0.01f, 0.7f), lamp_radius = 0.10f, lamp_glow = 20.0f, lamp_sampled = true;
    for (const bool rippled : {false, true}) {
        map_amp = rippled ? 0.06f : 0.0f; map_freq = rippled ? 60.0f : 0.0f;
        for (const int nw : {1, 2, 3}) {
            buildWalls(nw, rippled ? 4 : 8, 4, 0.12f, thin, gap, rippled ? 0.0f : 2.5f);
            bounces = uint32_t(2 * nw + 1);
            double pm, pse, psd, sm, sse, ssd;
            manifold_on = false; runRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 16, pm, pse, psd, 1u << 23);
            caster_draws = caster_draws_max = sms_lit = 0;
            const double t0 = nowMs();
            manifold_on = true; runRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 13, sm, sse, ssd, 1u << 24);
            const double ms = nowMs() - t0;
            const double z = fabs(sm - pm) / sqrt(sse * sse + pse * pse);
            const bool ok = pm > 0.05 && z <= 3.0 && sms_lit > 1000;
            failed += !ok;
            printf("manifold thin glass %s %df: PT %.5f +- %.5f, SMS %.5f +- %.5f (z=%.2f), lit %ld, draws %.2f/p, %.1f ms%s\n",
                rippled ? "rippled" : "curved", 2 * nw, pm, pse, sm, sse, z, sms_lit,
                double(caster_draws) / (1 << 13), ms, ok ? "" : "  FAILED");
        }
    }
    // Host-matching left.distance >= MARGIN (1e-4) skip check: caster hits met from >= 1e-4 must preserve distance
    {
        host_skip = true, host_skip_checks = host_skip_drops = 0, map_amp = map_freq = 0;
        buildWalls(2, 4, 4, 0.12f, thin, gap, 0.0f); bounces = 5;
        double sm, sse, ssd; manifold_on = true;
        runRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 12, sm, sse, ssd, 1u << 25);
        const bool ok = host_skip_checks > 1000 && host_skip_drops == 0;
        failed += !ok;
        printf("manifold host left.distance >= 1e-4 skip: %ld drops / %ld checks%s\n", host_skip_drops, host_skip_checks, ok ? "" : "  FAILED");
        host_skip = false;
    }
    // FK #319: SMS must exclude thin-walled, anisotropic rough, and coated casters consistently (zero SMS bias, PT == SMS)
    {
        sun = false, lamp_pos = V(0.10f, 0.0f, 0.7f), lamp_radius = 0.12f, lamp_glow = 20.0f, lamp_sampled = true;
        map_amp = map_freq = 0, bounces = 5;
        struct GuardCase { const char* name; float disp, rough, aniso, coat; };
        const GuardCase CASES[] = {
            {"thin-walled glass", -1.0f, 0.0f, 0.0f, 0.0f},
            {"anisotropic rough glass", 0.0f, 0.2f, 0.9f, 0.0f},
            {"coated glass", 0.0f, 0.0f, 0.0f, 1.0f},
        };
        for (const GuardCase& gc : CASES) {
            buildWalls(1, 6, 4, 0.25f, 0.01f, 0.0f, gc.disp < 0 ? 1.5f : 0.0f);
            if (gc.disp < 0) mesh.resize(mesh.size() / 2); // Single-sheet thin caster
            mesh_mat = dielectric(1.5f);
            mesh_mat.dispersion = gc.disp, mesh_mat.roughness = gc.rough, mesh_mat.anisotropy = gc.aniso, mesh_mat.tangent = V(1, 0, 0);
            mesh_mat.coat = gc.coat, mesh_mat.coat_roughness = 0.1f, mesh_mat.coat_ior = 1.5f, mesh_mat.coat_tint = V(0.2f, 0.2f, 0.2f);
            double pm, pse, psd, sm, sse, ssd;
            manifold_on = false; runRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 14, pm, pse, psd, 1u << 26);
            caster_draws = caster_draws_max = sms_lit = 0;
            manifold_on = true; runRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 14, sm, sse, ssd, 1u << 26);
            const double z = fabs(sm - pm) / fmax(hypot(sse, pse), 1e-12);
            const bool ok = pm > 0.05 && sm == pm;
            failed += !ok;
            printf("manifold guard %s: PT %.5f +- %.5f, SMS %.5f +- %.5f (z=%.2f)%s\n",
                gc.name, pm, pse, sm, sse, z, ok ? "" : "  FAILED");
        }
        mesh_mat = dielectric(1.5f);
    }
    lamp_pos = LAMP, lamp_radius = lamp_glow = 0, lamp_sampled = false, map_amp = map_freq = 0;
    sun_pos = SUN, sun_intensity = 1e8f, sun_rad = 50, cdf = true, bounces = 8;
    scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
}
// A lamp of no size by SMS alone. A map's waves far off, whose solutions lie nearer to each other than 1e-4 of the way: over a
// whole wave the floor has the light it has of the flat face. And a ball, one of three ways 16 um from a facet's edge, past
// which det J jumps by 0.59: the three's light in 64 bits
static void pointCaustics(int& failed) {
    const auto kept = std::make_tuple(scene, mesh, mesh_lo, mesh_hi, mesh_mat, mesh_vol, mesh_encloses, camera_fog, world, sky, sun_rad, cdf, sun, sun_pos, sun_intensity, bounces, manifold_on, seeds_spread, map_amp, map_freq);
    const Medium none = {ZERO, ZERO}; camera_fog = world = mesh_vol = none, mesh_encloses = false, scene = {{V(0, 0, -100), 100, false, lambert(1, 0), 1, false, none}};
    sky = sun_rad = 0, cdf = false, sun = manifold_on = true, sun_intensity = 1; // No light but the lamp's
    const auto lit = [](int N, float wide, V at, double& error) {
        double sum = 0, sum2 = 0;
        for (int i = 0; i < N; i++) {
            const V cam = at + V(wide * ((i + 0.5f) / N - 0.5f), 0, 0), down(0, 0, -1); const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, down}, true, 1e30f, true, NO_HIT, true);
            Reservoir path = {}; path.seed = hash(uint32_t(3 * i + 101)), path.path = stratumOf(i); Selection sel = {}; sel.random_state = hash(uint32_t(3 * i + 103)), sel.sums = true;
            walk_hook({cam, cam + scaled(down, h.distance), h}, path, false, 1, &sel); const double y = sel.color.x + sel.glow.x; sum += y, sum2 += y * y;
        }
        error = sqrt(fmax(sum2 / N - sum * sum / N / N, 0) / N); return sum / N;
    };
    const auto told = [&](const char* name, double got, double error, double due) {
        const bool ok = error < 0.025 * due && fabs(got - due) < 3 * error; failed += !ok;
        printf("manifold point light, %s: SMS %.5f +- %.5f of %.5f%s\n", name, got, error, due, ok ? "" : "  FAILED");
    };
    const float length = 0.05f, high = 19.1f; const V up(0, 0, 1), a(-0.185f, -0.205f, high), b(0.215f, 0.195f, high), c(b.x, a.y, high), d(a.x, b.y, high);
    mesh = {{{a, c, b}, {up, up, up}}, {{a, b, d}, {up, up, up}}}, mesh_lo = a - V(0, 0, 1e-4f), mesh_hi = b + V(0, 0, 1e-4f), mesh_mat = dielectric(1.33f);
    bounces = 1, seeds_spread = true, sun_pos = V(0, 0, 11 * high), map_freq = 6.2831853f / length; double error, flat = lit(64, 0, V(0, 0, 0.1f), error);
    map_amp = 0.005f; const double waved = lit(1 << 17, length * (1 + 1 / 13.3f), V(0, 0, 0.1f), error); told("waves", waved / flat, error / flat, 1);
    map_amp = map_freq = 0, seeds_spread = false, bounces = 2, mesh_mat = dielectric(1.45f), sun_pos = V(0.508660853f, 0.278891921f, 1.78789151f), mesh.clear(), mesh_lo = V(-0.5f, -0.5f, 0.2f), mesh_hi = V(0.5f, 0.5f, 1.2f);
    const auto at = [](int it, int ip) { const float t = 3.14159265f * it / 32, q = 6.2831853f * ip / 64; return V(sinf(t) * cosf(q), sinf(t) * sinf(q), cosf(t)); };
    const auto face = [](V a, V b, V d) { const V m(0, 0, 0.7f); mesh.push_back({{m + scaled(a, 0.5f), m + scaled(b, 0.5f), m + scaled(d, 0.5f)}, {a, b, d}}); };
    for (int it = 0; it < 32; it++) for (int ip = 0; ip < 64; ip++) {
        if (it > 0) face(at(it, ip), at(it + 1, ip), at(it, ip + 1)); if (it < 31) face(at(it, ip + 1), at(it + 1, ip), at(it + 1, ip + 1));
    }
    const V spot(-0.156303674f, -0.233138531f, 0.1f); scene[0].center = V(spot.x, spot.y, -100);
    const double ball = lit(1 << 15, 0, spot, error); told("a facet's edge", ball, error, 0.013405258 + 5.5022523 + 5.6023544);
    std::tie(scene, mesh, mesh_lo, mesh_hi, mesh_mat, mesh_vol, mesh_encloses, camera_fog, world, sky, sun_rad, cdf, sun, sun_pos, sun_intensity, bounces, manifold_on, seeds_spread, map_amp, map_freq) = kept;
}

// FK #302: cross-frame ReSTIR reconnection on triangles whose world-space area changes between frames (uniform and
// non-uniform scale), against moved/rotated controls, multi-bounce suffixes (k < end), and 2-frame chained shifts
static void scaledReconnection(int& failed) {
    const auto kept = std::make_tuple(scene, mesh, mesh_lo, mesh_hi, mesh_mat, camera_fog, world, sky, cdf, sun,
        sun_pos, sun_intensity, bounces, previous_scenes, summing, keeping, varying, seen);
    const Medium none = {ZERO, ZERO};
    camera_fog = world = none, varying = seen = false;
    previous_scenes = true, sky = 0, cdf = false, sun = true, sun_pos = V(-4, 0, 6), sun_intensity = 80, summing = false;
    mesh_mat = lambert(0.8f, 0);
    const auto setWall = [&](float sx, float sy, float dz, float angle, bool extra_wall) {
        mesh.clear();
        const float ca = cosf(angle), sa = sinf(angle);
        const auto put = [&](float ly, float lz) {
            const float y = ly * sx, z = lz * sy;
            return V(1.5f, y * ca - z * sa, 2.5f + dz + y * sa + z * ca);
        };
        const V n(-1, 0, 0), a = put(-1, -1), b = put(1, -1), c = put(1, 1), d = put(-1, 1);
        mesh.push_back({{a, b, c}, {n, n, n}});
        mesh.push_back({{a, c, d}, {n, n, n}});
        if (extra_wall) {
            // Tilted triangle in the same mesh with a different area ratio under non-uniform scaling
            const V p0(-0.5f, 1.5f, 1.0f), p1(1.3f, 1.5f, 1.0f), p2(-0.5f, 1.5f, 1.0f + 1.5f * sy), wn(0, -1, 0);
            mesh.push_back({{p0, p1, p2}, {wn, wn, wn}});
        }
        mesh_lo = V(1e9f, 1e9f, 1e9f), mesh_hi = V(-1e9f, -1e9f, -1e9f);
        for (const Tri& tr : mesh) for (int k = 0; k < 3; k++) for (int j = 0; j < 3; j++)
            mesh_lo[j] = fminf(mesh_lo[j], tr.p[k][j]), mesh_hi[j] = fmaxf(mesh_hi[j], tr.p[k][j]);
    };
    const auto testShift = [&](const char* label, float sx0, float sy0, float dz0, float a0,
        float sx1, float sy1, float dz1, float a1, int nb, bool extra) {
        scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
        if (nb > 2) scene.push_back({V(0, -102, 0), 100, false, lambert(0, 2), 1, false, none});
        bounces = nb;
        const int N = 1 << 15;
        std::vector<std::pair<Domain, Reservoir>> p0, p1;
        setWall(sx0, sy0, dz0, a0, extra); keeping = &p0;
        for (int i = 0; i < N; i++) {
            const V from(0, 0, 1), dir(0, 0, -1);
            const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dir}, true, 1e30f, true, NO_HIT, true);
            Reservoir path = {}; path.seed = hash(17u * i + 1u);
            Selection sel = {}; sel.random_state = hash(17u * i + 3u);
            walk_hook(Domain{from, from + scaled(dir, hit.distance), hit}, path, false, 1, &sel);
            p0.push_back({Domain{from, from + scaled(dir, hit.distance), hit}, finalize(sel, 1)});
        }
        setWall(sx1, sy1, dz1, a1, extra); keeping = &p1;
        for (int i = 0; i < N; i++) {
            const V from(0, 0, 1), dir(0, 0, -1);
            const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dir}, true, 1e30f, true, NO_HIT, true);
            Reservoir path = {}; path.seed = hash(17u * i + 2u);
            Selection sel = {}; sel.random_state = hash(17u * i + 4u);
            walk_hook(Domain{from, from + scaled(dir, hit.distance), hit}, path, false, 1, &sel);
            p1.push_back({Domain{from, from + scaled(dir, hit.distance), hit}, finalize(sel, 1)});
        }
        keeping = nullptr;
        // Direct shifted mean of RC_SURFACE paths on MESH_INST vs true target mean, and pairwise temporal MIS bias
        double ref_sum = 0, ref_sq = 0, sh_sum = 0, sh_sq = 0, off = 0, off2 = 0;
        int rc_mesh = 0;
        for (int i = 0; i < N; i++) {
            const auto& [d0, r0] = p0[i];
            const auto& [d1, r1] = p1[i];
            Selection sel = {};
            setWall(sx1, sy1, dz1, a1, extra);
            const Shift s01 = r0.w > 0 ? walk_hook(d1, r0, true, 1, &sel) : Shift{ZERO, 0};
            setWall(sx0, sy0, dz0, a0, extra);
            const Shift s10 = r1.w > 0 ? walk_hook(d0, r1, true, 1, &sel) : Shift{ZERO, 0};
            const bool is_mesh0 = r0.w > 0 && (r0.path >> 10 & 3) == 1 && r0.rc[0] == MESH_INST;
            const bool is_mesh1 = r1.w > 0 && (r1.path >> 10 & 3) == 1 && r1.rc[0] == MESH_INST;
            rc_mesh += is_mesh0;
            const double v_ref = is_mesh1 ? double(r1.w) * r1.f[0] : 0;
            const double v_sh = is_mesh0 ? double(r0.w) * s01.f[0] : 0;
            ref_sum += v_ref / N, ref_sq += v_ref * v_ref / N;
            sh_sum += v_sh / N, sh_sq += v_sh * v_sh / N;
            const double m_self = r1.w > 0 ? double(r1.w) * r1.f[0] * (r1.f[0] / (r1.f[0] + s10.f[0]) - 1) : 0;
            const double m_prev = s01.f[0] > 0 ? double(r0.w) * s01.f[0] * r0.f[0] / (r0.f[0] + s01.f[0]) : 0;
            const double moved = m_self + m_prev;
            off += moved / N, off2 += moved * moved / N;
        }
        const double ref_se = sqrt(fmax(ref_sq - ref_sum * ref_sum, 0) / N);
        const double sh_se = sqrt(fmax(sh_sq - sh_sum * sh_sum, 0) / N);
        const double se = sqrt(fmax(off2 - off * off, 0) / N);
        const double ratio = ref_sum > 0 ? sh_sum / ref_sum : 0;
        const double ratio_se = ref_sum > 0 ? hypot(sh_se, ratio * ref_se) / ref_sum : 1;
        const bool ok = rc_mesh > 500 && fabs(ratio - 1) <= 4 * ratio_se + 0.02 && fabs(off) <= 4 * se;
        failed += !ok;
        printf("scaled reconnection %s: shifted/ref %.4f +- %.4f (rc=%d), MIS off %.5f +- %.5f%s\n",
            label, ratio, ratio_se, rc_mesh, off, se, ok ? "" : "  FAILED");
    };
    testShift("static", 1, 1, 0, 0, 1, 1, 0, 0, 2, false);
    testShift("moved +0.5", 1, 1, 0, 0, 1, 1, 0.5f, 0, 2, false);
    testShift("rotated 30deg", 1, 1, 0, 0, 1, 1, 0, 0.5236f, 2, false);
    testShift("scale 2->1", 2, 2, 0, 0, 1, 1, 0, 0, 2, false);
    testShift("scale 1->2", 1, 1, 0, 0, 2, 2, 0, 0, 2, false);
    testShift("aniso (2,1)->(1,3)", 2, 1, 0, 0, 1, 3, 0, 0, 2, true);
    testShift("suffix k<end scale 2->1", 2, 2, 0, 0, 1, 1, 0, 0, 3, true);
    // Chained 2-frame shift (scale 1 -> 2 -> 0.5): candidate.jac updated by offerShifted must stay exact
    {
        scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
        bounces = 2;
        const int N = 1 << 15;
        double sh_sum = 0, sh_sq = 0, ref_sum = 0, ref_sq = 0;
        int rc_mesh = 0;
        for (int i = 0; i < N; i++) {
            const V from(0, 0, 1), dir(0, 0, -1);
            const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dir}, true, 1e30f, true, NO_HIT, true);
            const Domain dom{from, from + scaled(dir, hit.distance), hit};
            setWall(1, 1, 0, 0, false);
            Reservoir p0 = {}; p0.seed = hash(29u * i + 1u); Selection sel0 = {}; sel0.random_state = hash(29u * i + 3u);
            walk_hook(dom, p0, false, 1, &sel0); Reservoir r0 = finalize(sel0, 1);
            setWall(2, 2, 0, 0, false);
            Selection sel1 = {};
            const Shift s01 = r0.w > 0 ? walk_hook(dom, r0, true, 1, &sel1) : Shift{ZERO, 0};
            Reservoir r1 = r0;
            if (s01.jac > 0) r1.f = scaled(s01.f, 1 / s01.jac), r1.jac = r0.jac * s01.jac, r1.w = r0.w * s01.jac;
            else r1.w = 0;
            setWall(0.5f, 0.5f, 0, 0, false);
            Selection sel2 = {};
            const Shift s12 = r1.w > 0 ? walk_hook(dom, r1, true, 1, &sel2) : Shift{ZERO, 0};
            Reservoir p2 = {}; p2.seed = hash(29u * i + 2u); Selection selr = {}; selr.random_state = hash(29u * i + 4u);
            walk_hook(dom, p2, false, 1, &selr); Reservoir r2 = finalize(selr, 1);
            const bool m0 = r0.w > 0 && (r0.path >> 10 & 3) == 1 && r0.rc[0] == MESH_INST;
            const bool m2 = r2.w > 0 && (r2.path >> 10 & 3) == 1 && r2.rc[0] == MESH_INST;
            rc_mesh += m0;
            const double vs = m0 ? double(r1.w) * s12.f[0] : 0, vr = m2 ? double(r2.w) * r2.f[0] : 0;
            sh_sum += vs / N, sh_sq += vs * vs / N, ref_sum += vr / N, ref_sq += vr * vr / N;
        }
        const double sh_se = sqrt(fmax(sh_sq - sh_sum * sh_sum, 0) / N), ref_se = sqrt(fmax(ref_sq - ref_sum * ref_sum, 0) / N);
        const double ratio = ref_sum > 0 ? sh_sum / ref_sum : 0, rse = ref_sum > 0 ? hypot(sh_se, ratio * ref_se) / ref_sum : 1;
        const bool ok = rc_mesh > 500 && fabs(ratio - 1) <= 4 * rse + 0.02;
        failed += !ok;
        printf("scaled reconnection chained 1->2->0.5: shifted/ref %.4f +- %.4f (rc=%d)%s\n", ratio, rse, rc_mesh, ok ? "" : "  FAILED");
    }
    std::tie(scene, mesh, mesh_lo, mesh_hi, mesh_mat, camera_fog, world, sky, cdf, sun,
        sun_pos, sun_intensity, bounces, previous_scenes, summing, keeping, varying, seen) = kept;
}

// Translucent diffuse reflection vs diffuse transmission report distinct lobes (0 vs 7) across surfaceAtPath,
// env_map_sample (escape and sky NEE), calculatePointLightContrib, and ReSTIR replay
static void deltaPointLamp(int& failed) {
    // FCPT #418 Option A: exact delta point/spot when variance == 0, calling lightSurfaceAt even with zeroed FKLight,
    // razor 1-pixel shadow edge, invisible in camera/mirrors, SMS caustic with lightSurfaceAt, radius > 0 unchanged
    const Medium none = {ZERO, ZERO};
    const auto kept = std::make_tuple(scene, mesh, mesh_lo, mesh_hi, mesh_mat, camera_fog, world, sky, cdf, sun,
        lamp_pos, lamp_radius, lamp_glow, lamp_sampled, lamp_soft, bounces, manifold_on, summing, resampled);
    camera_fog = world = none; sky = 0; cdf = sun = lamp_soft = manifold_on = resampled = false;
    summing = lamp_sampled = delta_custom = true; bounces = 1;
    auto addQuad = [](V p00, V p10, V p11, V p01, V n) {
        mesh.push_back({{p00, p10, p11}, {n, n, n}}); mesh.push_back({{p00, p11, p01}, {n, n, n}});
        for (const V p : {p00, p10, p11, p01}) for (int a = 0; a < 3; a++)
            mesh_lo[a] = fminf(mesh_lo[a], p[a] - 1e-4f), mesh_hi[a] = fmaxf(mesh_hi[a], p[a] + 1e-4f);
    };
    auto evalRay = [](V cam, V dir, int N, V& mean) {
        const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, dir}, true, 1e30f, true, NO_HIT, true);
        const Domain dom = {cam, cam + scaled(dir, h.distance), h};
        double s[3] = {};
        for (int i = 0; i < N; i++) {
            Reservoir path = {}; path.seed = hash(7 * uint32_t(i) + 19), path.path = stratumOf(i);
            Selection sel = {}; sel.random_state = hash(7 * uint32_t(i) + 23); sel.sums = true;
            walk_hook(dom, path, false, 1, &sel);
            for (int c = 0; c < 3; c++) s[c] += sel.color[c];
        }
        mean = V(float(s[0] / N), float(s[1] / N), float(s[2] / N));
    };
    // 1. Sharp shadow edge: floor z=0, knife-edge occluder at z=1 covering x>=0, delta lamp at (0,0,2) with zeroed FKLight
    scene = {}; mesh.clear(); mesh_lo = V(1e9f, 1e9f, 1e9f); mesh_hi = V(-1e9f, -1e9f, -1e9f);
    mesh_mat = lambert(0.8f, 0);
    addQuad(V(-2, -2, 0), V(2, -2, 0), V(2, 2, 0), V(-2, 2, 0), V(0, 0, 1));
    addQuad(V(0, -2, 1), V(2, -2, 1), V(2, 2, 1), V(0, 2, 1), V(0, 0, 1));
    lamp_pos = V(0, 0, 2); lamp_radius = 0; delta_spot_axis = V(0, 0, -1); delta_spot_cos = -1.0f;
    delta_custom_rgb = V(12.0f, 6.0f, 3.0f); delta_lsa_calls = delta_lsa_bad = 0;
    V lit_c, shd_c;
    evalRay(V(-1e-3f, 0, 0.5f), V(0, 0, -1), 32, lit_c);
    evalRay(V(1e-3f, 0, 0.5f), V(0, 0, -1), 32, shd_c);
    const float d2 = 4.0f + 1e-6f, cos_l = 2.0f / sqrtf(d2), f_ref = (0.8f / 3.14159265f) * cos_l / d2;
    const bool sharp_ok = delta_lsa_calls > 0 && delta_lsa_bad == 0
        && fabsf(lit_c.x - 12.0f * f_ref) < 2e-3f && fabsf(lit_c.y - 6.0f * f_ref) < 2e-3f
        && fabsf(lit_c.z - 3.0f * f_ref) < 2e-3f && shd_c.x == 0.0f && shd_c.y == 0.0f && shd_c.z == 0.0f;
    failed += !sharp_ok;
    printf("delta point sharp edge + lightSurfaceAt: lit=(%.4f,%.4f,%.4f) ref=(%.4f,%.4f,%.4f) shd=%.5f calls=%ld bad=%ld%s\n",
        lit_c.x, lit_c.y, lit_c.z, 12 * f_ref, 6 * f_ref, 3 * f_ref, shd_c.x, delta_lsa_calls, delta_lsa_bad, sharp_ok ? "" : "  FAILED");
    // 2. Spot cone via lightSurfaceAt at radius=0 (inside cone lit, outside cone 0)
    mesh.clear(); mesh_lo = V(1e9f, 1e9f, 1e9f); mesh_hi = V(-1e9f, -1e9f, -1e9f);
    addQuad(V(-4, -4, 0), V(4, -4, 0), V(4, 4, 0), V(-4, 4, 0), V(0, 0, 1));
    delta_spot_cos = 0.85f; delta_lsa_calls = delta_lsa_bad = 0;
    V in_c, out_c;
    evalRay(V(0.5f, 0, 0.5f), V(0, 0, -1), 16, in_c);   // cos = 2/sqrt(4.25) = 0.970 >= 0.85
    evalRay(V(1.6f, 0, 0.5f), V(0, 0, -1), 16, out_c);  // cos = 2/sqrt(6.56) = 0.781 < 0.85
    const float in_ref = (0.8f / 3.14159265f) * (2.0f / sqrtf(4.25f)) / 4.25f;
    const bool spot_ok = delta_lsa_calls > 0 && delta_lsa_bad == 0
        && fabsf(in_c.x - 12.0f * in_ref) < 2e-3f && out_c.x == 0.0f && out_c.y == 0.0f && out_c.z == 0.0f;
    failed += !spot_ok;
    printf("delta spot cone lightSurfaceAt: in=%.4f ref=%.4f out=%.5f%s\n", in_c.x, 12 * in_ref, out_c.x, spot_ok ? "" : "  FAILED");
    // 3. Zero-radius invisible to exact dead-center rayLight; positive radius still hits
    const Light dl = {V(0, 0, 2), 0, ZERO, 0, 0}, fl = {V(0, 0, 2), 0, ZERO, 0, 0.05f};
    const Ray aim_c = {V(0, 0, 0), V(0, 0, 1)};
    const float t_delta = rayLight(dl, Vector<float, 4>(0, 0, 0, 0), Vector<float, 4>(0, 0, 0, 0), aim_c, 1e9f, 0);
    const float t_finite = rayLight(fl, Vector<float, 4>(0, 0, 0, 0), Vector<float, 4>(0, 0, 0, 0), aim_c, 1e9f, 0);
    const bool ray_ok = t_delta >= 1e9f && fabsf(t_finite - 1.95f) < 1e-4f;
    failed += !ray_ok;
    printf("rayLight delta miss vs finite hit: t_delta=%g t_finite=%.4f%s\n", t_delta, t_finite, ray_ok ? "" : "  FAILED");
    // 4. SMS caustic through flat glass slab from delta spot lamp with zeroed FKLight (inside vs outside cone)
    mesh.clear(); mesh_lo = V(1e9f, 1e9f, 1e9f); mesh_hi = V(-1e9f, -1e9f, -1e9f);
    mesh_mat = dielectric(1.5f); scene = {{V(0, 0, -0.01f), 0.01f, false, lambert(0.8f, 0), 1, false, none}};
    addQuad(V(-1, -1, 0.12f), V(1, -1, 0.12f), V(1, 1, 0.12f), V(-1, 1, 0.12f), V(0, 0, -1));
    addQuad(V(-1, -1, 0.125f), V(-1, 1, 0.125f), V(1, 1, 0.125f), V(1, -1, 0.125f), V(0, 0, 1));
    lamp_pos = V(0, 0, 0.7f); lamp_radius = 0; bounces = 2; manifold_on = true;
    delta_spot_axis = V(0, 0, -1); delta_spot_cos = 0.9f; delta_custom_rgb = V(10.0f, 5.0f, 2.5f);
    delta_lsa_calls = delta_lsa_bad = 0;
    V sms_in, sms_out;
    evalRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 12, sms_in);
    delta_spot_axis = V(1, 0, 0); // Aim cone away from floor: SMS must get 0 via lightSurfaceAt
    evalRay(V(0, 0, 0.05f), V(0, 0, -1), 1 << 10, sms_out);
    const double deff = (0.7 - 0.005) + 0.005 / 1.5, sms_ref = (0.8 / 3.141592653589793) * 0.96 * 0.96 * 10.0 / (deff * deff);
    const bool sms_ok = delta_lsa_calls > 0 && delta_lsa_bad == 0 && fabsf(sms_in.x - float(sms_ref)) < 0.05f * sms_ref
        && fabsf(sms_in.y - 0.5f * float(sms_ref)) < 0.05f * sms_ref && sms_out.x == 0.0f;
    failed += !sms_ok;
    printf("delta spot SMS lightSurfaceAt: in=(%.4f,%.4f) ref=%.4f out=%.5f bad=%ld%s\n",
        sms_in.x, sms_in.y, sms_ref, sms_out.x, delta_lsa_bad, sms_ok ? "" : "  FAILED");
    delta_custom = false;
    std::tie(scene, mesh, mesh_lo, mesh_hi, mesh_mat, camera_fog, world, sky, cdf, sun,
        lamp_pos, lamp_radius, lamp_glow, lamp_sampled, lamp_soft, bounces, manifold_on, summing, resampled) = kept;
}

static void translucentLobes(int& failed) {
    Material leaf = lambert(0.5f, 0);
    leaf.translucent = scaled(ONE, 0.5f);
    const Medium none = {ZERO, ZERO};
    bounces = 1, sky = 1, cdf = false, lobe_world = true, summing = true, resampled = false, trace_lobes = true;
    hit_lobes[0] = hit_lobes[1] = hit_lobes[2] = sky_lobes = lamp_lobes = 0;
    scene = {{ZERO, 1, false, leaf, 1, false, none}, {ZERO, 3, true, lambert(0, 1), 1, false, none},
        {ZERO, 0.4f, false, lambert(0, 1), 1, false, none}};
    furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    const bool hit_ok = hit_lobes[1] == (1u << 0) && hit_lobes[2] == (1u << 7);
    bounces = 2, scene = {{ZERO, 1, false, leaf, 1, false, none}};
    double by[2], err[2];
    uint32_t sky_got[2] = {};
    for (const bool drawn : {false, true}) {
        cdf = drawn, sky_lobes = 0;
        by[drawn] = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed), err[drawn] = furnace_se;
        sky_got[drawn] = sky_lobes;
    }
    const bool sky_ok = sky_got[0] == ((1u << 0) | (1u << 7)) && sky_got[1] == ((1u << 0) | (1u << 7))
        && fabs(by[0] - by[1]) < 4 * hypot(err[0], err[1]) + 0.002;
    bounces = 1, sky = 0, cdf = false, lamp_radius = 0.4f, lamp_glow = 1;
    uint32_t lamp_got[2] = {};
    for (int side = 0; side < 2; side++) {
        lamp_pos = side ? ZERO : V(1.6f, 0, 1.6f), lamp_lobes = 0;
        furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
        lamp_got[side] = lamp_lobes;
    }
    const bool lamp_ok = lamp_got[0] == (1u << 0) && lamp_got[1] == (1u << 7);
    bounces = 2, sky = 1, cdf = true, lamp_radius = lamp_glow = 0, trace_lobes = false, summing = false, resampled = true;
    std::vector<std::pair<Domain, Reservoir>> kept;
    keeping = &kept;
    const double mean_r = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    keeping = nullptr;
    int dt_paths = 0, bad_r = 0;
    for (const auto& [d, r] : kept) {
        dt_paths += (r.path >> 15 & 7) == 7;
        Selection sel = {};
        const Shift sh = walk_hook(d, r, true, 1, &sel);
        bad_r += !(fabsf((sh.jac > 0 ? sh.f[0] / sh.jac : 0) - r.f[0]) <= 1e-3f * r.f[0] + 1e-6f);
    }
    const bool rep_ok = !kept.empty() && dt_paths > 0 && bad_r == 0 && fabs(mean_r - by[1]) < 0.05;
    // Coated translucent leaf with tilted smooth normal: world reading Light Path alike to every lobe must match unlabelled
    Material coated_leaf = leaf;
    coated_leaf.coat = 1, coated_leaf.coat_ior = 1.5f, coated_leaf.coat_roughness = 0.2f, coated_leaf.coat_tint = ONE;
    bounces = 2, sky = 1, cdf = true, summing = true, resampled = false;
    double cl[2][2] = {};
    for (int sh = 0; sh < 2; sh++) {
        coated_leaf.sheen = sh ? ONE : ZERO, coated_leaf.sheen_roughness = 0.3f;
        scene = {{ZERO, 1, false, coated_leaf, 1, false, none}}, scene[0].tilt = 0.6f;
        for (int lw = 0; lw < 2; lw++) {
            lobe_world = lw != 0, lobes_alike = lw != 0;
            cl[sh][lw] = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
        }
    }
    const bool coat_ok = fabs(cl[0][0] - cl[0][1]) < 1e-4 && fabs(cl[1][0] - cl[1][1]) < 1e-4;
    const bool ok = hit_ok && sky_ok && lamp_ok && rep_ok && coat_ok;
    failed += !ok;
    printf("translucent diffuse-transmission lobe: surface 0x%x/0x%x, sky 0x%x/0x%x (%.4f vs %.4f), "
        "lamp 0x%x/0x%x, replay %d/%zu dt (%d bad), coated tilt %.5f/%.5f sheen %.5f/%.5f%s\n",
        hit_lobes[1], hit_lobes[2], sky_got[0], sky_got[1], by[0], by[1], lamp_got[0], lamp_got[1],
        dt_paths, kept.size(), bad_r, cl[0][0], cl[0][1], cl[1][0], cl[1][1], ok ? "" : "  FAILED");
    lobe_world = lobes_alike = false, resampled = false, summing = false, bounces = 64;
}

// FK #336: Glossy Toon (toon.x < 0) must classify as BOUNCE_GLOSSY (LOBE_REFLECT to Light Path), Diffuse Toon as BOUNCE_DIFFUSE
static void glossyToonLobes(int& failed) {
    const uint32_t saved_limits = fkBounceLimits;
    Material gt = lambert(1, 0), dt = lambert(1, 0);
    gt.toon = V(-1.0f, -0.5f, -0.1f), dt.toon = V(1.0f, 0.5f, 0.1f);
    const V in_d(0, 0, -1), n(0, 0, 1);
    const Facets fg = pathFacets(in_d, n, gt, 123u, 0.0f), fd = pathFacets(in_d, n, dt, 123u, 0.0f);
    const SampleBSDF sg = sampleBSDF(in_d, n, gt, 1.0f, 1.5f, fg, 123u, Vector<float, 2>(0, 0));
    const SampleBSDF sd = sampleBSDF(in_d, n, dt, 1.0f, 1.5f, fd, 123u, Vector<float, 2>(0, 0));
    const bool bk_ok = bounceKind(sg.lobe, false) == 6u && bounceKind(sd.lobe, false) == 0u;
    const Medium none = {ZERO, ZERO};
    bounces = 1, sky = 0, cdf = false, lobe_world = true, summing = true, resampled = false, trace_lobes = true;
    const Shape shell = {ZERO, 3, true, lambert(0, 1), 1, false, none};
    uint32_t h_gt = 0, h_dt = 0;
    hit_lobes[0] = hit_lobes[1] = hit_lobes[2] = 0;
    scene = {{ZERO, 1, false, gt, 1, false, none}, shell};
    furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    h_gt = hit_lobes[1];
    hit_lobes[0] = hit_lobes[1] = hit_lobes[2] = 0;
    scene = {{ZERO, 1, false, dt, 1, false, none}, shell};
    furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    h_dt = hit_lobes[1];
    const bool hit_ok = h_gt == (1u << 2) && h_dt == (1u << 6);
    bounces = 2, sky = 1;
    uint32_t sky_gt[2] = {}, sky_dt[2] = {};
    double gby[2] = {}, gerr[2] = {};
    scene = {{ZERO, 1, false, gt, 1, false, none}};
    for (const bool drawn : {false, true}) {
        cdf = drawn, sky_lobes = 0;
        gby[drawn] = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed), gerr[drawn] = furnace_se;
        sky_gt[drawn] = sky_lobes;
    }
    scene = {{ZERO, 1, false, dt, 1, false, none}};
    for (const bool drawn : {false, true}) {
        cdf = drawn, sky_lobes = 0;
        furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
        sky_dt[drawn] = sky_lobes;
    }
    const bool sky_ok = sky_gt[0] == (1u << 2) && sky_gt[1] == (1u << 2)
        && sky_dt[0] == (1u << 6) && sky_dt[1] == (1u << 6)
        && fabs(gby[0] - gby[1]) < 4 * hypot(gerr[0], gerr[1]) + 0.002;
    // Bounce limits inside emitting toon shell: glossy limit controls gt, diffuse limit controls dt
    bounces = 3, sky = 0, cdf = false, lobe_world = false;
    Material gt_e = gt, dt_e = dt; gt_e.emissive = ONE, dt_e.emissive = ONE;
    const Shape s_gt = {ZERO, 4, true, gt_e, 1, false, none}, s_dt = {ZERO, 4, true, dt_e, 1, false, none};
    fkBounceLimits = 0x1F7DF080u;  // diffuse=0, glossy=2
    scene = {s_gt}; const double g_d0 = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    scene = {s_dt}; const double d_d0 = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    fkBounceLimits = 0x1F7DF002u;  // diffuse=2, glossy=0
    scene = {s_gt}; const double g_g0 = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    scene = {s_dt}; const double d_g0 = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    const bool lim_ok = g_d0 > g_g0 + 0.05 && d_g0 > d_d0 + 0.05;
    // ReSTIR replay preserves glossy toon lobe
    fkBounceLimits = saved_limits, bounces = 2, sky = 1, cdf = true, lobe_world = true, trace_lobes = false, summing = false, resampled = true;
    scene = {{ZERO, 1, false, gt, 1, false, none}};
    std::vector<std::pair<Domain, Reservoir>> kept;
    keeping = &kept;
    const double mean_r = furnace("  ", V(0, 0, 3), ZERO, 0.3f, NAN, failed);
    keeping = nullptr;
    int bad_r = 0;
    for (const auto& [d, r] : kept) {
        Selection sel = {};
        const Shift sh = walk_hook(d, r, true, 1, &sel);
        bad_r += !(fabsf((sh.jac > 0 ? sh.f[0] / sh.jac : 0) - r.f[0]) <= 1e-3f * r.f[0] + 1e-6f);
    }
    const bool rep_ok = !kept.empty() && bad_r == 0 && fabs(mean_r - gby[1]) < 0.05;
    const bool ok = bk_ok && hit_ok && sky_ok && lim_ok && rep_ok;
    failed += !ok;
    printf("glossy toon bounce: kind=%u/%u hit=0x%x/0x%x sky_g=0x%x/0x%x sky_d=0x%x/0x%x lim=%.3f/%.3f/%.3f/%.3f rep=%d/%zu%s\n",
        bounceKind(sg.lobe, false), bounceKind(sd.lobe, false), h_gt, h_dt, sky_gt[0], sky_gt[1], sky_dt[0], sky_dt[1],
        g_d0, d_d0, g_g0, d_g0, bad_r, kept.size(), ok ? "" : "  FAILED");
    lobe_world = lobes_alike = false, resampled = false, summing = false, bounces = 64, fkBounceLimits = saved_limits;
}

// Normal-mapped glass with High Fidelity Caustics on vs off: furnace through 20-deg waves at 60 deg (exact 1.0),
// rough waves under a small sun, smooth waves flat in places, mirror's back guard, and a 2-face wavy glass slab
static void mappedGlass(int& failed) {
    const Medium none = {ZERO, ZERO};
    auto buildSheet = [](int nx, int ny, float x0, float x1, float y0, float y1, float z0) {
        mesh.clear(); mesh_lo = V(x0 - 1e-4f, y0 - 1e-4f, z0 - 1e-4f); mesh_hi = V(x1 + 1e-4f, y1 + 1e-4f, z0 + 1e-4f);
        const V up(0, 0, 1);
        for (int iy = 0; iy < ny; iy++) for (int ix = 0; ix < nx; ix++) {
            const float xa = x0 + (x1 - x0) * ix / nx, xb = x0 + (x1 - x0) * (ix + 1) / nx;
            const float ya = y0 + (y1 - y0) * iy / ny, yb = y0 + (y1 - y0) * (iy + 1) / ny;
            mesh.push_back({{V(xa, ya, z0), V(xb, ya, z0), V(xb, yb, z0)}, {up, up, up}});
            mesh.push_back({{V(xa, ya, z0), V(xb, yb, z0), V(xa, yb, z0)}, {up, up, up}});
        }
    };
    auto runRay = [](V cam, V dir, int N, double& mean, double& se, uint32_t off) {
        const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, dir}, true, 1e30f, true, NO_HIT, true);
        const Domain dom = {cam, cam + scaled(dir, h.distance), h};
        double sum = 0, sum2 = 0;
        for (int i = 0; i < N; i++) {
            const uint32_t k = uint32_t(i) + off;
            Reservoir path = {}; path.seed = hash(3 * k + 101), path.path = stratumOf(i);
            Selection sel = {}; sel.random_state = hash(3 * k + 103); sel.sums = true;
            walk_hook(dom, path, false, 1, &sel);
            const double v = sel.color.x + sel.glow.x;
            sum += v, sum2 += v * v;
        }
        mean = sum / N; se = sqrt(fmax(sum2 / N - mean * mean, 0) / N);
    };
    camera_fog = world = mesh_vol = none, mesh_encloses = false, bounces = 8, map_grooved = true;
    // 1. White furnace and upper-hemisphere sky seen through clear normal-mapped glass (IOR 1.5, waves 20 deg) at 60 deg
    buildSheet(96, 1, -2.0f, 2.0f, -2.0f, 2.0f, 0.5f);
    scene.clear(), mesh_mat = dielectric(1.5f), sky = 1, sun_rad = 0, cdf = false, sun = false;
    map_amp = tanf(20.0f * 3.14159265f / 180.0f), map_freq = 8.0f, map_flat = false, map_tilt = 0, map_len = 0;
    for (const bool upper : {false, true}) {
        below = upper ? V(0, 0, -1) : ZERO;
        const V dir = normv(V(sinf(60.0f * 3.14159265f / 180.0f), 0, cosf(60.0f * 3.14159265f / 180.0f)));
        double off_m = 0, off_s2 = 0, on_m = 0, on_s2 = 0;
        const int N = 1 << 14;
        for (int i = 0; i < N; i++) {
            const float x = -0.39f + 0.78f * (i + 0.5f) / N;
            const V cam = V(x, 0, 0.5f) - scaled(dir, 0.5f);
            const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, dir}, true, 1e30f, true, NO_HIT, true);
            const Domain dom = {cam, cam + scaled(dir, h.distance), h};
            for (const bool on : {false, true}) {
                manifold_on = on;
                Reservoir path = {}; path.seed = hash(3u * uint32_t(i) + (on ? 201u : 101u)), path.path = stratumOf(i);
                Selection sel = {}; sel.random_state = hash(3u * uint32_t(i) + (on ? 203u : 103u)); sel.sums = true;
                walk_hook(dom, path, false, 1, &sel);
                const double v = sel.color.x + sel.glow.x;
                if (on) on_m += v, on_s2 += v * v; else off_m += v, off_s2 += v * v;
            }
        }
        off_m /= N; on_m /= N;
        const double off_se = sqrt(fmax(off_s2 / N - off_m * off_m, 0) / N), on_se = sqrt(fmax(on_s2 / N - on_m * on_m, 0) / N);
        const double z = fabs(on_m - off_m) / fmax(hypot(on_se, off_se), 1e-12);
        const bool ok = upper ? (off_m > 0 && z <= 3.5) : (fabs(off_m - 1.0) <= 3 * off_se + 0.005 && fabs(on_m - 1.0) <= 3 * on_se + 0.005);
        failed += !ok;
        printf("mapped glass %s 60 deg: PT %.5f +- %.5f, SMS %.5f +- %.5f%s%s\n", upper ? "seen through" : "furnace",
            off_m, off_se, on_m, on_se, upper ? "" : " of 1.00000", ok ? "" : "  FAILED");
    }
    below = ZERO;
    // 2-4. Floor under mapped glass: rough waves, smooth flat-in-places waves (0.151 due), and mirror's back guard
    buildSheet(96, 1, -2.0f, 2.0f, -2.0f, 2.0f, 1.0f);
    scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
    sky = 0, cdf = true, sun_rad = 50, sun_w = 16, sun_h = 8, sun_row = 0, sun_col = 4, bounces = 1;
    auto cmp = [&](const char* name, V cam, V dir, double due, int n_sms = 1 << 16) {
        double pm, pse, sm, sse;
        manifold_on = false; runRay(cam, dir, 1 << 17, pm, pse, 0);
        manifold_on = true; runRay(cam, dir, n_sms, sm, sse, 1u << 20);
        const double ref = due > 0 ? due : pm, ref_se = due > 0 ? 0.001 : pse;
        const double z = fabs(sm - ref) / fmax(hypot(sse, ref_se), 1e-12);
        const bool ok = pm > 0 && z <= 3.5;
        failed += !ok;
        printf("mapped glass %s: PT %.5f +- %.5f, SMS %.5f +- %.5f (z=%.2f)%s\n", name, pm, pse, sm, sse, z, ok ? "" : "  FAILED");
    };
    mesh_mat = dielectric(1.5f), mesh_mat.roughness = 0.05f, map_amp = 0.5f, map_freq = 8.0f, map_flat = false;
    cmp("rough waves", V(0, 0, 0.5f), V(0, 0, -1), 0);
    mesh_mat.roughness = 0, map_flat = true;
    cmp("flat in places", V(-0.05f, 0, 0.5f), V(0, 0, -1), 0.151);
    map_flat = false, mesh_mat = lambert(1, 0), mesh_mat.metallic = 1, mesh_mat.roughness = 0.1f, map_amp = 1e-6f, map_tilt = -0.3f;
    cdf = false, sun_rad = 0, lamp_sampled = true, lamp_pos = V(-1.84f, 0, 0.7f), lamp_radius = 0.1f, lamp_glow = 100;
    cmp("mirror back guard", V(0, 0, 0.3f), V(0, 0, -1), 0);
    // 5. Two-face wavy glass slab (2m wide, z=0.3..0.5, 20-deg 2cm waves) under angled distant sun
    mesh.clear(); mesh_lo = V(-1.0001f, -1.0001f, 0.2999f); mesh_hi = V(1.0001f, 1.0001f, 0.5001f);
    const V up(0, 0, 1), dn(0, 0, -1);
    mesh.push_back({{V(-1, -1, 0.5f), V(1, -1, 0.5f), V(1, 1, 0.5f)}, {up, up, up}});
    mesh.push_back({{V(-1, -1, 0.5f), V(1, 1, 0.5f), V(-1, 1, 0.5f)}, {up, up, up}});
    mesh.push_back({{V(-1, -1, 0.3f), V(1, 1, 0.3f), V(1, -1, 0.3f)}, {dn, dn, dn}});
    mesh.push_back({{V(-1, -1, 0.3f), V(-1, 1, 0.3f), V(1, 1, 0.3f)}, {dn, dn, dn}});
    mesh_mat = dielectric(1.5f), mesh_encloses = true, bounces = 8, map_tilt = 0;
    map_amp = tanf(20.0f * 3.14159265f / 180.0f), map_freq = 2.0f * 3.14159265f / 0.02f;
    lamp_pos = V(4e5f, 0, 5e5f), lamp_radius = 2e4f, lamp_glow = 50;
    cmp("wavy slab 39 deg", V(0, 0, 0.1f), V(0, 0, -1), 0, 1 << 15);
    map_grooved = map_flat = lamp_sampled = manifold_on = mesh_encloses = false, map_amp = map_freq = map_tilt = lamp_radius = lamp_glow = 0;
    lamp_pos = LAMP, cdf = true, sun_rad = 0, sky = 1, bounces = 8;
}

static void dualGridMedia(int& failed) {
    auto refInt = [](const DualFixture& f, V o, V dir, float d, double T[3], double G[3], double S[3]) {
        const int K = 16000;
        const double dt = double(d) / K;
        double tau[3] = {};
        for (int c = 0; c < 3; c++) G[c] = S[c] = 0;
        auto inBox = [](const DualSlot& g, V p) {
            if (g.n <= 0) return true;
            const V q = p - g.origin;
            const float a = dotv(q, g.ux), b = dotv(q, g.uy), c = dotv(q, g.uz);
            return a >= 0 && a < g.n && b >= 0 && b < g.n && c >= 0 && c < g.n;
        };
        for (int k = 0; k < K; k++) {
            const V p = o + scaled(dir, float((k + 0.5) * dt));
            V gx = ZERO, gy = ZERO;
            const Medium mx = f.s[0].at(p, &gx);
            const Medium my = inBox(f.s[1], p) ? f.s[1].at(p, &gy) : Medium{ZERO, ZERO, 0};
            for (int c = 0; c < 3; c++) {
                const double e = double(mx.extinction[c]) + my.extinction[c], sc = double(mx.scatter[c]) + my.scatter[c];
                const double tr = exp(-tau[c] - 0.5 * e * dt);
                G[c] += tr * (double(gx[c]) + gy[c]) * dt, S[c] += tr * sc * dt, tau[c] += e * dt;
            }
        }
        for (int c = 0; c < 3; c++) T[c] = exp(-tau[c]);
    };
    auto run = [](DualFixture& f, V o, V dir, float d, unsigned N, double pass[3], double var[3], double pglow[3],
        double scat[3], double dglow[3], long pcalls[2], float* g_seen = nullptr) {
        dual_grid = &f; f.calls[0] = f.calls[1] = 0;
        double s2[3] = {};
        for (int c = 0; c < 3; c++) pass[c] = pglow[c] = 0;
        const Vector<uint32_t, 2> keys(0u, 1u);
        for (unsigned i = 0; i < N; i++) {
            uint32_t st = hash(i + 1u); V g = ZERO;
            const V tr = passing_hook(Medium{ZERO, ZERO}, keys, o, dir, 0, d, &st, MediumRay{false, 0, 0, d, 0}, false, &g);
            for (int c = 0; c < 3; c++) pass[c] += double(tr[c]) / N, s2[c] += double(tr[c]) * tr[c] / N, pglow[c] += double(g[c]) / N;
        }
        pcalls[0] = f.calls[0], pcalls[1] = f.calls[1];
        for (int c = 0; c < 3; c++) var[c] = fmax(s2[c] - pass[c] * pass[c], 0.0);
        if (scat) {
            for (int c = 0; c < 3; c++) scat[c] = dglow[c] = 0;
            for (unsigned i = 0; i < N; i++) {
                uint32_t st = hash(i + N + 1u); V w = ONE, g = ZERO; Medium at = {}; MediumRay ray = {false, 0, 0, d, 0};
                const float t = track_0(&at, keys, o, dir, d, &st, &w, &g, &ray, false, false);
                if (g_seen && t < d) *g_seen = at.g;
                for (int c = 0; c < 3; c++) { if (t < d) scat[c] += double(w[c]) / N; dglow[c] += double(g[c]) / N; }
            }
        }
        dual_grid = nullptr;
    };
    auto maxErr3 = [](const double a[3], const double b[3]) {
        return fmax(fabs(a[0] - b[0]), fmax(fabs(a[1] - b[1]), fabs(a[2] - b[2])));
    };
    const unsigned N = 1u << 16;
    // 1. Dense-core localized y (16^3 on [1,7]^3, mostly empty/halo) inside outer x (4^3 on [0,8]^3)
    auto coreAt = [](V p, V* g) -> Medium {
        const int ix = int(floorf((p.x - 1) * (16.0f / 6))), iy = int(floorf((p.y - 1) * (16.0f / 6))),
            iz = int(floorf((p.z - 1) * (16.0f / 6)));
        if (iz == 8 && ix >= 7 && ix <= 8 && iy >= 7 && iy <= 8) return *g = V(0.8f, 0.4f, 0.2f), Medium{V(2.4f, 1.2f, 0.45f), V(3.0f, 1.8f, 0.9f), 0.7f};
        if (iz >= 5 && iz <= 10) return *g = V(0.02f, 0.01f, 0.005f), Medium{V(0.04f, 0.02f, 0.01f), V(0.05f, 0.03f, 0.015f), 0.4f};
        return *g = ZERO, Medium{ZERO, ZERO, 0};
    };
    const DualSlot bgX = {0.04f, 4, ZERO, V(0.5f, 0, 0), V(0, 0.5f, 0), V(0, 0, 0.5f),
        [](int, int, int) { return 0.04f; },
        [](V, V* g) { *g = V(0.05f, 0.02f, 0.01f); return Medium{V(0.02f, 0.01f, 0.005f), V(0.03f, 0.02f, 0.01f), 0.2f}; }};
    DualFixture fWhole = {{bgX, {3.0f, 1, V(1, 1, 1), V(1.0f / 6, 0, 0), V(0, 1.0f / 6, 0), V(0, 0, 1.0f / 6),
        [](int, int, int) { return 3.0f; }, coreAt}}};
    DualFixture fDual = {{bgX, {3.0f, 16, V(1, 1, 1), V(16.0f / 6, 0, 0), V(0, 16.0f / 6, 0), V(0, 0, 16.0f / 6),
        [](int ix, int iy, int iz) { return (iz == 8 && ix >= 7 && ix <= 8 && iy >= 7 && iy <= 8) ? 3.0f : (iz >= 5 && iz <= 10) ? 0.06f : 0.0f; }, coreAt}}};
    double refT[3], refG[3], refS[3], pW[3], vW[3], gW[3], sW[3], dgW[3], pD[3], vD[3], gD[3], sD[3], dgD[3], pE[3], vE[3], gE[3];
    long cW[2], cD[2], cEmpty[2];
    refInt(fDual, V(3.8f, 3.8f, 0), V(0, 0, 1), 8, refT, refG, refS);
    run(fWhole, V(3.8f, 3.8f, 0), V(0, 0, 1), 8, N, pW, vW, gW, sW, dgW, cW);
    run(fDual, V(3.8f, 3.8f, 0), V(0, 0, 1), 8, N, pD, vD, gD, sD, dgD, cD);
    run(fDual, V(2.0f, 2.0f, 1.0f), V(0, 0, 1), 1.5f, 4096, pE, vE, gE, nullptr, nullptr, cEmpty);
    const double candR = double(cW[0]) / fmax(double(cD[0]), 1.0),
        callR = double(cW[0] + cW[1]) / fmax(double(cD[0] + cD[1]), 1.0),
        effR = ((vW[0] + vW[1] + vW[2]) * double(cW[0] + cW[1])) / fmax((vD[0] + vD[1] + vD[2]) * double(cD[0] + cD[1]), 1e-12);
    const double eT = maxErr3(pD, refT), eG = fmax(maxErr3(gD, refG), maxErr3(dgD, refG)), eS = maxErr3(sD, refS);
    const bool bad1 = eT > 0.008 || eG > 0.02 || eS > 0.01 || candR < 8.0 || callR < 10.0 || effR < 6.0 || cEmpty[1] != 0 || cEmpty[0] == 0;
    failed += bad1;
    printf("dual-grid dense core: err T=%.4f G=%.4f S=%.4f, cand %.2fx (%.2f->%.2f/ray), calls %.2fx, equal-error %.2fx, empty y=%ld x=%ld%s\n",
        eT, eG, eS, candR, double(cW[0]) / N, double(cD[0]) / N, callR, effR, cEmpty[1], cEmpty[0], bad1 ? "  FAILED" : "");
    // 2. Staggered shifted + rotated x (4^3) and axis-aligned y (3^3), origin inside both, exiting into x fallback
    DualFixture fStag = {{
        {0.8f, 4, V(-1, -1, -1), V(0.8f, 0.6f, 0), V(-0.6f, 0.8f, 0), V(0, 0, 1),
            [](int ix, int iy, int iz) { return 0.12f * (1 + ix + (iy & 1) + (iz & 1)); },
            [](V p, V* g) -> Medium {
                const V q = p - V(-1, -1, -1); const float a = dotv(q, V(0.8f, 0.6f, 0)), b = dotv(q, V(-0.6f, 0.8f, 0)), c = q.z;
                if (a >= 0 && a < 4 && b >= 0 && b < 4 && c >= 0 && c < 4) {
                    const float s = 0.1f * (1 + int(floorf(a)) + (int(floorf(b)) & 1) + (int(floorf(c)) & 1));
                    return *g = V(0.1f, 0.05f, 0.02f), Medium{V(0.7f * s, 0.5f * s, 0.3f * s), V(s, 0.7f * s, 0.4f * s), 0.3f};
                }
                return *g = V(0.05f, 0.05f, 0.05f), Medium{V(0.3f, 0.2f, 0.1f), V(0.5f, 0.35f, 0.2f), 0.1f};
            }},
        {0.9f, 3, V(-0.3f, -0.2f, 0.1f), V(1, 0, 0), V(0, 1, 0), V(0, 0, 1),
            [](int ix, int iy, int iz) { return (ix == 0 && iy == 0 && iz == 0) ? 0.0f : 0.22f * (1 + ix + (iz & 1)); },
            [](V p, V* g) -> Medium {
                const int ix = int(floorf(p.x + 0.3f)), iy = int(floorf(p.y + 0.2f)), iz = int(floorf(p.z - 0.1f));
                if (ix == 0 && iy == 0 && iz == 0) return *g = ZERO, Medium{ZERO, ZERO, 0};
                const float s = 0.18f * (1 + ix + (iz & 1));
                return *g = V(0.2f, 0.1f, 0.05f), Medium{V(0.6f * s, 0.4f * s, 0.2f * s), V(s, 0.8f * s, 0.5f * s), 0.6f};
            }}}};
    refInt(fStag, V(0.2f, 0.3f, 0.4f), V(0.48f, 0.36f, 0.8f), 3.5f, refT, refG, refS);
    run(fStag, V(0.2f, 0.3f, 0.4f), V(0.48f, 0.36f, 0.8f), 3.5f, N, pD, vD, gD, sD, dgD, cD);
    const bool bad2 = maxErr3(pD, refT) > 0.008 || maxErr3(gD, refG) > 0.015 || maxErr3(sD, refS) > 0.01 || maxErr3(dgD, refG) > 0.015;
    failed += bad2;
    printf("dual-grid staggered/rotated: err T=%.4f G=%.4f S=%.4f%s\n", maxErr3(pD, refT), maxErr3(gD, refG), maxErr3(sD, refS), bad2 ? "  FAILED" : "");
    // 3. Tied/axis-aligned planes (+z, -z from upper face, -z from interior tied plane) with zero dx, dy
    DualFixture fTied = {{
        {0.8f, 4, ZERO, V(1, 0, 0), V(0, 1, 0), V(0, 0, 1),
            [](int, int, int iz) { return 0.15f * (iz + 1); },
            [](V p, V* g) { const float s = 0.12f * (std::clamp(int(floorf(p.z)), 0, 3) + 1); *g = V(0.1f, 0.2f, 0.3f); return Medium{V(s, 0.7f * s, 0.4f * s), V(s, 0.8f * s, 0.5f * s), 0.2f}; }},
        {0.9f, 4, ZERO, V(1, 0, 0), V(0, 1, 0), V(0, 0, 1),
            [](int, int, int iz) { return iz == 1 ? 0.0f : 0.2f * (4 - iz); },
            [](V p, V* g) { const int iz = std::clamp(int(floorf(p.z)), 0, 3); if (iz == 1) return *g = ZERO, Medium{ZERO, ZERO, 0}; const float s = 0.16f * (4 - iz); *g = V(0.3f, 0.1f, 0.05f); return Medium{V(0.5f * s, s, 0.6f * s), V(0.8f * s, s, 0.7f * s), 0.5f}; }}}};
    const struct { V o, d; float len; } tiedRays[3] = {{V(0.5f, 0.5f, 0), V(0, 0, 1), 4}, {V(0.5f, 0.5f, 4), V(0, 0, -1), 4}, {V(0.5f, 0.5f, 2), V(0, 0, -1), 2}};
    double tiedErr = 0;
    for (const auto& r : tiedRays) {
        refInt(fTied, r.o, r.d, r.len, refT, refG, refS);
        run(fTied, r.o, r.d, r.len, N, pD, vD, gD, sD, dgD, cD);
        tiedErr = fmax(tiedErr, fmax(maxErr3(pD, refT), fmax(maxErr3(sD, refS), 0.5 * maxErr3(gD, refG))));
    }
    failed += tiedErr > 0.008;
    printf("dual-grid tied/axis-aligned: worst err %.4f%s\n", tiedErr, tiedErr > 0.008 ? "  FAILED" : "");
    // 4. Outside-box gap: x on [0,2]^3 (fallback 0.9 outside), gap [2,3], y on [3,5]^3 (empty iz=1)
    static long gap_oob_y = 0;
    DualFixture fGap = {{
        {0.9f, 2, ZERO, V(1, 0, 0), V(0, 1, 0), V(0, 0, 1), [](int, int, int) { return 0.25f; },
            [](V p, V* g) { const bool in = p.z >= 0 && p.z < 2; const float s = in ? 0.2f : 0.7f; *g = V(0.1f, 0.05f, 0.02f); return Medium{V(s, 0.6f * s, 0.3f * s), V(s, 0.7f * s, 0.4f * s), 0}; }},
        {0.6f, 2, V(0, 0, 3), V(1, 0, 0), V(0, 1, 0), V(0, 0, 1), [](int, int, int iz) { return iz == 0 ? 0.6f : 0.0f; },
            [](V p, V* g) { if (!(p.z >= 3.0f && p.z <= 4.0f)) gap_oob_y++; if (p.z >= 4.0f) return *g = ZERO, Medium{ZERO, ZERO, 0}; *g = V(0.2f, 0.1f, 0.05f); return Medium{V(0.4f, 0.3f, 0.2f), V(0.5f, 0.4f, 0.3f), 0.5f}; }}}};
    refInt(fGap, V(0.5f, 0.5f, -1), V(0, 0, 1), 7, refT, refG, refS);
    gap_oob_y = 0;
    run(fGap, V(0.5f, 0.5f, -1), V(0, 0, 1), 7, N, pD, vD, gD, sD, dgD, cD);
    const bool bad4 = maxErr3(pD, refT) > 0.008 || maxErr3(gD, refG) > 0.015 || maxErr3(sD, refS) > 0.01 || gap_oob_y != 0;
    failed += bad4;
    printf("dual-grid outside-box gap: err T=%.4f G=%.4f S=%.4f, oob y=%ld%s\n", maxErr3(pD, refT), maxErr3(gD, refG), maxErr3(sD, refS), gap_oob_y, bad4 ? "  FAILED" : "");
    // 5. Glow-only y cell (ext=0, glow=(2,1,0.5), floor bound=0.5) inside empty x cell (bx=0); plus empty-x scatter g
    DualFixture fGlow = {{
        {0.5f, 2, ZERO, V(1, 0, 0), V(0, 1, 0), V(0, 0, 1), [](int, int, int) { return 0.0f; }, [](V, V* g) { *g = ZERO; return Medium{ZERO, ZERO, 0}; }},
        {0.5f, 2, ZERO, V(1, 0, 0), V(0, 1, 0), V(0, 0, 1), [](int, int, int) { return 0.5f; }, [](V, V* g) { *g = V(2.0f, 1.0f, 0.5f); return Medium{ZERO, ZERO, 0}; }}}};
    run(fGlow, V(0.5f, 0.5f, 0), V(0, 0, 1), 2, N, pD, vD, gD, nullptr, nullptr, cD);
    const double glowT[3] = {1, 1, 1}, glowG[3] = {4, 2, 1};
    fGlow.s[1].at = [](V, V* g) { *g = ZERO; return Medium{V(0.5f, 0.5f, 0.5f), V(0.5f, 0.5f, 0.5f), 0.75f}; };
    float gSeen = -1; long cScat[2];
    run(fGlow, V(0.5f, 0.5f, 0), V(0, 0, 1), 2, 4096, pW, vW, gW, sD, dgD, cScat, &gSeen);
    const bool bad5 = maxErr3(pD, glowT) > 1e-6 || maxErr3(gD, glowG) > 0.04 || cD[0] != 0 || cD[1] == 0 || cScat[0] != 0 || fabsf(gSeen - 0.75f) > 1e-6f;
    failed += bad5;
    printf("dual-grid glow-only & empty-x: err T=%.1e G=%.4f, x calls=%ld, g=%.2f%s\n", maxErr3(pD, glowT), maxErr3(gD, glowG), cD[0], gSeen, bad5 ? "  FAILED" : "");
    // 6. Constant-alone y control (majorant < 0) in varying gridded x, and exact-gray x (majorant < 0, n=0) with gridded y
    DualFixture fConst = {{bgX, {-0.5f, 2, V(1, 1, 1), V(1, 0, 0), V(0, 1, 0), V(0, 0, 1),
        [](int, int, int) { return 0.5f; }, [](V, V* g) { *g = ZERO; return Medium{ZERO, V(0.5f, 0.25f, 0.1f), 0}; }}}};
    refInt(fConst, V(1.5f, 1.5f, 0), V(0, 0, 1), 4, refT, refG, refS);
    run(fConst, V(1.5f, 1.5f, 0), V(0, 0, 1), 4, N, pD, vD, gD, nullptr, nullptr, cD);
    DualFixture fGray = {{
        {-0.3f, 0, ZERO, ZERO, ZERO, ZERO, nullptr, [](V, V* g) { *g = ZERO; return Medium{V(0.3f, 0.3f, 0.3f), V(0.3f, 0.3f, 0.3f), 0}; }},
        {0.6f, 4, V(1, 1, 1), V(2, 0, 0), V(0, 2, 0), V(0, 0, 2),
            [](int, int, int iz) { return iz < 2 ? 0.0f : 0.6f; },
            [](V p, V* g) { *g = ZERO; return p.z < 2.0f ? Medium{ZERO, ZERO, 0} : Medium{V(0.4f, 0.2f, 0.05f), V(0.6f, 0.3f, 0.1f), 0.3f}; }}}};
    refInt(fGray, V(1.5f, 1.5f, 0), V(0, 0, 1), 4, refT, refG, refS);
    run(fGray, V(1.5f, 1.5f, 0), V(0, 0, 1), 4, N, pW, vW, gW, nullptr, nullptr, cW);
    run(fGray, V(1.5f, 1.5f, 1.0f), V(0, 0, 1), 0.9f, 4096, gW, vW, dgW, nullptr, nullptr, cEmpty);
    double refC[3]; refInt(fConst, V(1.5f, 1.5f, 0), V(0, 0, 1), 4, refC, refG, refS);
    const bool bad6 = maxErr3(pD, refC) > 0.006 || cD[1] != long(N) || maxErr3(pW, refT) > 0.008 || cEmpty[1] != 0;
    failed += bad6;
    printf("dual-grid constant-alone/exact-gray: const err=%.4f (y calls=%ld/%u), gray err=%.4f (empty y=%ld)%s\n",
        maxErr3(pD, refC), cD[1], N, maxErr3(pW, refT), cEmpty[1], bad6 ? "  FAILED" : "");
}

// Factored shadow transmittance T_x * T_y on Rover-like overlapping varying media, glowing/absorbing/early-out/replay
// controls, and same-cell bound caching
static void shadowFactored(int& failed) {
    const Medium clear = {ZERO, ZERO, 0.0f};
    const Vector<uint32_t, 2> both(0, 1), only_x(0, 0xFFFFFFFFu);
    auto zeroCounters = []() { sf_maj[0] = sf_maj[1] = sf_ask[0] = sf_ask[1] = sf_reads[0] = sf_reads[1] = 0; };
    auto setUniform = [](SFGrid& g, V lo, V hi, int n, float b, float tight, float albedo, V tint, V glow) {
        g = {lo, hi, tint, glow, b, tight, albedo, n, std::vector<float>(size_t(n * n * n), b)};
    };
    sf_on = true;
    // 1. Rover-like overlap: DesertAir (0.0003-0.0024) + SandstormVDB (0.010-0.055 bulk, peak 0.496, 26% empty)
    sf_g[0] = {ZERO, V(200, 200, 200), V(1.0f, 0.896f, 0.867f), ZERO, 0.0024f, 0.5f, 0.85f, 8, std::vector<float>(512)};
    for (int i = 0; i < 512; i++) sf_g[0].cells[i] = 0.0003f + 0.0021f * float((i * 23 + 5) % 17) / 16.0f;
    sf_g[1] = {V(80, 80, 80), V(120, 120, 120), V(1.0f, 0.82f, 0.65f), ZERO, 0.496f, 0.5f, 0.7f, 8, std::vector<float>(512)};
    for (int i = 0; i < 512; i++) {
        if ((i * 37 + 11) % 100 < 26) sf_g[1].cells[i] = 0.0f;
        else if (i == 0 || i == 511) sf_g[1].cells[i] = 0.496f;
        else sf_g[1].cells[i] = 0.010f + 0.045f * float((i * 29 + 3) % 17) / 16.0f;
    }
    const V ro(10, 17, 13), rd = normv(V(1.0f, 0.92f, 0.86f));
    const float dist = 200.0f;
    const MediumRay mray = {false, 0, 0, dist, 0};
    double tau[3] = {};
    const int STEPS = 60000;
    for (int k = 0; k < STEPS; k++) {
        const V p = ro + scaled(rd, float((k + 0.5) * dist / STEPS));
        const float bx = sf_g[0].atBound(p), by = sf_g[1].atBound(p);
        for (int c = 0; c < 3; c++)
            tau[c] += (double(bx) * sf_g[0].tight * sf_g[0].tint[c] + double(by) * sf_g[1].tight * sf_g[1].tint[c])
                * (double(dist) / STEPS);
    }
    const double ref[3] = {exp(-tau[0]), exp(-tau[1]), exp(-tau[2])};
    const unsigned N = 1u << 15;
    struct Stat { double mean[3] = {}, var = 0, ax = 0, ay = 0, rx = 0, ry = 0, ops = 0; } st[2];
    for (int mode = 0; mode < 2; mode++) {
        zeroCounters();
        double sum[3] = {}, sum2 = 0;
        for (unsigned i = 0; i < N; i++) {
            uint32_t s = hash(i + 1u); V g = ZERO;
            const V t = mode == 0 ? passing_hook(clear, both, ro, rd, 0, dist, &s, mray, false, &g)
                : passing_shadow_hook(clear, both, ro, rd, 0, dist, &s, mray, false);
            for (int c = 0; c < 3; c++) sum[c] += t[c];
            sum2 += double(t.x) * t.x;
        }
        for (int c = 0; c < 3; c++) st[mode].mean[c] = sum[c] / N;
        st[mode].var = std::max(0.0, sum2 / N - st[mode].mean[0] * st[mode].mean[0]);
        st[mode].ax = double(sf_ask[0]) / N, st[mode].ay = double(sf_ask[1]) / N;
        st[mode].rx = double(sf_reads[0]) / N, st[mode].ry = double(sf_reads[1]) / N;
        st[mode].ops = 88.0 * st[mode].ax + 265.0 * st[mode].ay;
    }
    const double rv0 = st[0].var / (ref[0] * ref[0]), rv1 = st[1].var / (ref[0] * ref[0]);
    const double eff = (st[0].ops * rv0) / std::max(1e-12, st[1].ops * rv1);
    bool rover_bad = st[1].ax > 0.25 * st[0].ax || (st[1].ax + st[1].ay) > 0.65 * (st[0].ax + st[0].ay) || eff < 1.2;
    for (int c = 0; c < 3; c++)
        rover_bad |= fabs(st[0].mean[c] - ref[c]) > 0.006 || fabs(st[1].mean[c] - ref[c]) > 0.006;
    failed += rover_bad;
    printf("shadow factored Rover: ref=(%.4f,%.4f,%.4f) joint=(%.4f,%.4f,%.4f) rv=%.4f ask=(%.2f,%.2f) ops=%.0f; "
        "fact=(%.4f,%.4f,%.4f) rv=%.4f ask=(%.2f,%.2f) reads=(%.1f,%.1f) ops=%.0f eq-err=%.2fx%s\n",
        ref[0], ref[1], ref[2], st[0].mean[0], st[0].mean[1], st[0].mean[2], rv0, st[0].ax, st[0].ay, st[0].ops,
        st[1].mean[0], st[1].mean[1], st[1].mean[2], rv1, st[1].ax, st[1].ay, st[1].rx, st[1].ry, st[1].ops, eff,
        rover_bad ? "  FAILED" : "");
    // 2. Seeded replay identity on Rover fixture
    bool replay_bad = false;
    for (unsigned i = 0; i < 64; i++) {
        uint32_t s0 = hash(i + 9001u), s1 = s0;
        const V t0 = passing_shadow_hook(clear, both, ro, rd, 0, dist, &s0, mray, false);
        const V t1 = passing_shadow_hook(clear, both, ro, rd, 0, dist, &s1, mray, false);
        replay_bad |= t0.x != t1.x || t0.y != t1.y || t0.z != t1.z || s0 != s1;
    }
    failed += replay_bad;
    printf("shadow factored replay: %s\n", replay_bad ? "FAILED" : "bit-identical");
    // 3. Glowing & absorbing dual-varying controls: passing_hook keeps exact glow; passing_shadow_hook keeps exact T
    setUniform(sf_g[0], ZERO, V(2, 2, 2), 2, 0.4f, 0.5f, 0.6f, V(1.0f, 0.8f, 0.6f), V(0.5f, 0.3f, 0.1f));
    setUniform(sf_g[1], ZERO, V(2, 2, 2), 2, 1.2f, 0.5f, 0.7f, V(1.0f, 0.7f, 0.5f), V(0.9f, 0.6f, 0.2f));
    const V gro(0.1f, 0.2f, 0.0f), grd(0.48f, 0.36f, 0.8f);
    const float gd = 2.0f;
    const MediumRay gray = {false, 0, 0, gd, 0};
    double gt_j[3] = {}, gg_j[3] = {}, gt_f[3] = {}, gt_a[3] = {};
    zeroCounters();
    for (unsigned i = 0; i < N; i++) {
        uint32_t s = hash(i + 100u); V g = ZERO;
        const V t = passing_hook(clear, both, gro, grd, 0, gd, &s, gray, false, &g);
        for (int c = 0; c < 3; c++) gt_j[c] += t[c] / N, gg_j[c] += g[c] / N;
    }
    const uint64_t glow_calls_j = sf_ask[0] + sf_ask[1];
    zeroCounters();
    for (unsigned i = 0; i < N; i++) {
        uint32_t s = hash(i + 100u);
        const V t = passing_shadow_hook(clear, both, gro, grd, 0, gd, &s, gray, false);
        for (int c = 0; c < 3; c++) gt_f[c] += t[c] / N;
    }
    const uint64_t glow_calls_f = sf_ask[0] + sf_ask[1];
    for (unsigned i = 0; i < N / 2; i++) {
        uint32_t s = hash(i + 200u);
        const V t = passing_shadow_hook(clear, both, gro, grd, 0, gd, &s, gray, true);
        for (int c = 0; c < 3; c++) gt_a[c] += t[c] / (N / 2);
    }
    bool ctrl_bad = glow_calls_f >= glow_calls_j * 7 / 10;
    for (int c = 0; c < 3; c++) {
        const double ex = sf_g[0].global_bound * sf_g[0].tight * sf_g[0].tint[c];
        const double ey = sf_g[1].global_bound * sf_g[1].tight * sf_g[1].tint[c];
        const double te = exp(-(ex + ey) * gd), ge = (sf_g[0].glow[c] + sf_g[1].glow[c]) * (1.0 - te) / (ex + ey);
        const double ta = exp(-(ex * (1.0 - sf_g[0].albedo) + ey * (1.0 - sf_g[1].albedo)) * gd);
        ctrl_bad |= fabs(gt_j[c] - te) > 0.006 || fabs(gg_j[c] - ge) > 0.015 || fabs(gt_f[c] - te) > 0.006
            || fabs(gt_a[c] - ta) > 0.006;
    }
    failed += ctrl_bad;
    printf("shadow factored glow+abs controls: calls %llu vs %llu, glow_r=%.4f T_r=%.4f T_abs_r=%.4f%s\n",
        (unsigned long long)glow_calls_f, (unsigned long long)glow_calls_j, gg_j[0], gt_f[0], gt_a[0],
        ctrl_bad ? "  FAILED" : "");
    // 4. T_x == 0 early-out: skips tracking y and even majorant(y)
    setUniform(sf_g[0], ZERO, V(4, 4, 4), 2, 0.8f, 1.0f, 0.0f, ONE, ZERO);
    setUniform(sf_g[1], ZERO, V(4, 4, 4), 2, 0.5f, 0.5f, 0.0f, ONE, ZERO);
    unsigned zeros = 0, leaked_y = 0;
    for (unsigned i = 0; i < 1024; i++) {
        zeroCounters(); uint32_t s = hash(i + 500u);
        const V t = passing_shadow_hook(clear, both, V(0.5f, 0.5f, 0.0f), V(0, 0, 1), 0, 4.0f, &s, {false, 0, 0, 4.0f, 0}, false);
        if (t.x == 0.0f && t.y == 0.0f && t.z == 0.0f && sf_ask[0] > 0) zeros++, leaked_y += sf_ask[1] > 0 || sf_maj[1] > 0;
    }
    const bool eo_bad = zeros < 200 || leaked_y > 0;
    failed += eo_bad;
    printf("shadow factored T_x==0 early-out: %u zeros, %u leaked y%s\n", zeros, leaked_y, eo_bad ? "  FAILED" : "");
    // 5. Rank 4 same-cell bound cache: 1 majorantCell read per visited cell despite many null steps
    setUniform(sf_g[0], ZERO, V(2, 2, 2), 1, 8.0f, 0.0625f, 0.5f, ONE, ZERO);
    uint64_t ca[2] = {}, cr[2] = {};
    for (int k = 0; k < 2; k++) {
        zeroCounters();
        for (unsigned i = 0; i < 256; i++) {
            uint32_t s = hash(i + 700u); Medium m = clear; V w = ONE, g = ZERO; MediumRay r = {false, 0, 0, 1.5f, 0};
            if (k == 0) passing_shadow_hook(clear, only_x, V(0.5f, 0.5f, 0.0f), V(0, 0, 1), 0, 1.5f, &s, r, false);
            else track_0(&m, only_x, V(0.5f, 0.5f, 0.0f), V(0, 0, 1), 1.5f, &s, &w, &g, &r, false, false);
        }
        ca[k] = sf_ask[0], cr[k] = sf_reads[0];
    }
    const bool cache_bad = ca[0] < 5 * 256 || cr[0] != 256 || ca[1] < 2 * 256 || cr[1] != 256;
    failed += cache_bad;
    printf("same-cell bound cache: passing reads=%llu (asks=%llu), track reads=%llu (asks=%llu) of 256 cells%s\n",
        (unsigned long long)cr[0], (unsigned long long)ca[0], (unsigned long long)cr[1], (unsigned long long)ca[1],
        cache_bad ? "  FAILED" : "");
    sf_on = false;
}

// Exact analytic inverse-CDF free-flight and min-distance overlap competition vs brute-force DDA delta tracking
static void analyticFlightTest(int& failed) {
    const Medium clear = {ZERO, ZERO, 0.0f};
    const Vector<uint32_t, 2> both(0, 1), only_x(0, 0xFFFFFFFFu), only_y(0xFFFFFFFFu, 1);
    auto makeGrid = [](SFGrid& g, V lo, V hi, int n, float b, float tight, float alb, V tint, V glow, float ph) {
        g = {lo, hi, tint, glow, b, tight, alb, n, std::vector<float>(size_t(n * n * n), b), ph};
    };
    auto runCase = [&](const char* name, Medium base, Vector<uint32_t, 2> mats, V ro, V rd, float dist,
        unsigned N, bool zero_x, bool zero_y) {
        struct Acc { double m[18] = {}, m2[18] = {}; uint64_t a0 = 0, a1 = 0; } st[2];
        MediumRay mray = {false, 0, 0, dist, 0};
        for (int k = 0; k < 2; k++) {
            af_hook = (k == 1); sf_ask[0] = sf_ask[1] = af_calls[0] = af_calls[1] = 0;
            for (unsigned i = 0; i < N; i++) {
                uint32_t s = hash(i + 10007u); Medium med = base; V w = ONE, g = ZERO;
                const float t = track_0(&med, mats, ro, rd, dist, &s, &w, &g, &mray, false, false);
                const bool sc = t < dist;
                double v[18] = {sc ? 0.0 : w.x, sc ? 0.0 : w.y, sc ? 0.0 : w.z, sc ? w.x : 0.0, sc ? w.y : 0.0,
                    sc ? w.z : 0.0, sc ? w.x * t : 0.0, sc ? w.x * t * t : 0.0, sc ? w.x * med.g : 0.0, g.x, g.y, g.z,
                    sc ? w.x * med.scatter.x : 0.0, sc ? w.y * med.scatter.y : 0.0, sc ? w.z * med.scatter.z : 0.0,
                    sc ? w.x * med.extinction.x : 0.0, sc ? w.y * med.extinction.y : 0.0, sc ? w.z * med.extinction.z : 0.0};
                for (int j = 0; j < 18; j++) st[k].m[j] += v[j], st[k].m2[j] += v[j] * v[j];
            }
            for (int j = 0; j < 18; j++) st[k].m[j] /= N, st[k].m2[j] = std::max(0.0, st[k].m2[j] / N - st[k].m[j] * st[k].m[j]);
            st[k].a0 = sf_ask[0], st[k].a1 = sf_ask[1];
        }
        double max_z = 0; int max_j = -1;
        for (int j = 0; j < 18; j++) {
            double se = sqrt((st[0].m2[j] + st[1].m2[j]) / N), diff = fabs(st[0].m[j] - st[1].m[j]);
            double z = se > 1e-12 ? diff / se : (diff > 1e-5 ? 99 : 0);
            if (z > max_z) max_z = z, max_j = j;
        }
        bool bad = max_z > 3.5 || (zero_x && st[1].a0 != 0) || (zero_y && st[1].a1 != 0) || (af_calls[0] + af_calls[1] == 0);
        failed += bad;
        printf("analytic flight %-18s: T=(%.4f,%.4f) S=(%.4f,%.4f) E[t]=(%.3f,%.3f) max_z=%.2f(j=%d) asks=(%llu,%llu)->(%llu,%llu)%s\n",
            name, st[0].m[0], st[1].m[0], st[0].m[3], st[1].m[3], st[0].m[6], st[1].m[6], max_z, max_j,
            (unsigned long long)st[0].a0, (unsigned long long)st[0].a1,
            (unsigned long long)st[1].a0, (unsigned long long)st[1].a1, bad ? "  FAILED" : "");
    };
    sf_on = true;
    af_s[0] = {true, false, V(0.055f, 0.041f, 0.025f), V(0.060f, 0.054f, 0.052f), V(-20,-20,-5), V(20,20,25), 0.65f, -2, 2, 8, 18, 6, 12};
    af_s[1] = {};
    makeGrid(sf_g[0], V(-20,-20,-5), V(20,20,25), 4, 0.060f, 1, 1, ONE, ZERO, 0.65f);
    const V ro(-14, 2, -3), rd = normv(V(1.0f, 0.1f, 0.7f));
    const unsigned N = 1u << 18;
    runCase("1d_standalone", clear, only_x, ro, rd, 32.0f, N, true, false);
    af_s[0].has_rad = true;
    runCase("cyl_annulus_core", clear, only_x, ro, rd, 32.0f, N, true, false);
    makeGrid(sf_g[1], V(-12,-8,-4), V(12,10,20), 4, 0.12f, 0.5f, 0.75f, V(1.0f, 0.85f, 0.65f), ZERO, 0.72f);
    runCase("rover_overlap", clear, both, ro, rd, 32.0f, N, true, false);
    sf_g[1].glow = V(0.4f, 0.25f, 0.1f);
    runCase("overlap_glow", clear, both, ro, rd, 32.0f, N, true, false);
    sf_g[1].glow = ZERO;
    af_s[1] = af_s[0]; af_s[1].phase = 0.72f; af_s[1].lo = V(-12,-8,-4); af_s[1].hi = V(12,10,20); af_s[0].enabled = false;
    makeGrid(sf_g[0], V(-20,-20,-5), V(20,20,25), 4, 0.10f, 0.5f, 0.75f, V(1.0f, 0.82f, 0.68f), V(0.2f, 0.1f, 0.05f), 0.35f);
    makeGrid(sf_g[1], V(-12,-8,-4), V(12,10,20), 4, 0.060f, 1, 1, ONE, ZERO, 0.72f);
    runCase("varX_anaY_glow", clear, both, ro, rd, 32.0f, N, false, true);
    runCase("constX_anaY", {V(0.025f, 0.020f, 0.015f), V(0.032f, 0.028f, 0.025f), 0.3f}, only_y, ro, rd, 32.0f, N, false, true);
    af_s[0].enabled = true;
    makeGrid(sf_g[0], V(-20,-20,-5), V(20,20,25), 4, 0.060f, 1, 1, ONE, ZERO, 0.65f);
    runCase("dual_analytic", clear, both, ro, rd, 32.0f, N, true, true);
    bool rep_bad = false; af_hook = true; MediumRay rr = {false, 0, 0, 32.0f, 0};
    for (unsigned i = 0; i < 64; i++) {
        uint32_t s0 = hash(i + 4242u), s1 = s0; Medium m0 = clear, m1 = clear; V w0 = ONE, w1 = ONE, g0 = ZERO, g1 = ZERO;
        float t0 = track_0(&m0, both, ro, rd, 32.0f, &s0, &w0, &g0, &rr, false, false);
        float t1 = track_0(&m1, both, ro, rd, 32.0f, &s1, &w1, &g1, &rr, false, false);
        rep_bad |= t0 != t1 || w0.x != w1.x || w0.y != w1.y || w0.z != w1.z || m0.g != m1.g || s0 != s1;
    }
    failed += rep_bad; printf("analytic flight replay: %s\n", rep_bad ? "FAILED" : "bit-identical");
    af_s[0] = af_s[1] = {}; af_hook = sf_on = false;
}

static void volumePassFaces(int& failed) {
    const Medium none = {ZERO, ZERO};
    const auto saved = std::make_tuple(varying, beside, sky, bounces, fkBounceLimits, passes_seen, passes_halve,
        subsurface, regen_restir, camera_fog, world);
    auto run = [&](bool use_wave, int& vol_shades, int& vol_susp, int& total_susp, Vector<float, 4> out[RP * RS]) {
        volpass_surface_calls = vol_susp = total_susp = 0;
        memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);
        for (regen_frame = RF; regen_frame < RF + RS; regen_frame++) {
            if (!use_wave) {
                for (unsigned i = 0; i < RP; i++) restir_initial_hook(Vector<uint32_t, 3>(i % RW, i / RW, 0));
            } else {
                for (unsigned i = 0; i < RP; i++) wave_hook(i, false, 1);
                for (unsigned stop = 2; stop < 64; stop++) {
                    bool any = false;
                    for (unsigned j = RP; j-- > 0;) if (wave_keys[j] != 0xFFFFFFFFu) {
                        if (wave_keys[j] < scene.size() && scene[wave_keys[j]].fills != 0xFFFFFFFFu
                            && scene[wave_keys[j]].coverage == 0.0f) vol_susp++;
                        wave_hook(j, true, stop), any = true, total_susp++;
                    }
                    if (!any) break;
                }
            }
        }
        vol_shades = volpass_surface_calls;
        memcpy(out, item_colors, sizeof item_colors);
    };
    auto check = [&](const char* name, bool require_zero_vol, bool check_wave) {
        Vector<float, 4> ref[RP * RS], got[RP * RS];
        int rs0 = 0, rv0 = 0, rt0 = 0, gs0 = 0, gv0 = 0, gt0 = 0;
        volpass_fast = false; run(false, rs0, rv0, rt0, ref);
        volpass_fast = true;  run(false, gs0, gv0, gt0, got);
        int diff = 0;
        float max_rel = 0.0f;
        for (unsigned i = 0; i < RP * RS; i++) {
            for (int c = 0; c < 3; c++) {
                const float r = fabsf(ref[i][c] - got[i][c]) / fmaxf(1.0f, fmaxf(fabsf(ref[i][c]), fabsf(got[i][c])));
                if (r > max_rel) max_rel = r;
                if (!(r <= 1e-5f)) diff++;
            }
        }
        int wdiff = 0, wbit = 0, wrs = 0, wrv = 0, wrt = 0, wgs = 0, wgv = 0, wgt = 0;
        if (check_wave) {
            Vector<float, 4> wref[RP * RS], wgot[RP * RS];
            volpass_fast = false; run(true, wrs, wrv, wrt, wref);
            volpass_fast = true;  run(true, wgs, wgv, wgt, wgot);
            for (unsigned i = 0; i < RP * RS; i++) {
                wbit += memcmp(&got[i], &wgot[i], sizeof got[i]) != 0;
                for (int c = 0; c < 3; c++) {
                    const float r = fabsf(wref[i][c] - wgot[i][c]) / fmaxf(1.0f, fmaxf(fabsf(wref[i][c]), fabsf(wgot[i][c])));
                    if (!(r <= 1e-5f)) wdiff++;
                }
            }
        }
        const bool ok = diff == 0 && wdiff == 0 && wbit == 0 && (!require_zero_vol || (rs0 > 0 && gs0 == 0 && (!check_wave || (wrv > 0 && wgv == 0))));
        failed += !ok;
        printf("volpass %s: max_rel=%.2e wbit=%d shades %d->%d wave_vol_susp %d->%d (total %d->%d)%s\n",
            name, max_rel, wbit, rs0, gs0, wrv, wgv, wrt, wgt, ok ? "" : "  FAILED");
    };
    volpass_mode = true, varying = true, beside = false, sky = 1, bounces = 8, regen_restir = false;
    camera_fog = none, world = none, passes_seen = passes_halve = subsurface = false;
    const Material vol_mat = lambert(0, 0);
    // 1. Nested varying VOLUME_ONLY (outer + inner alone + nested alone) + diffuse ball
    scene = {
        {ZERO, 6.0f, false, vol_mat, 0.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 0u, false},
        {ZERO, 2.2f, false, vol_mat, 0.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 1u, true},
        {V(0, 0, 0.3f), 1.1f, false, vol_mat, 0.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 2u, true},
        {V(0, 0, -0.5f), 0.7f, false, lambert(0.7f, 0.2f), 1.0f, false, none},
    };
    check("nested+surface", true, true);
    // 2. Sky-only through nested volumes: zero total wave suspensions
    scene.pop_back();
    check("nested sky-only", true, true);
    // 3. Constant volume (majorant=0 -> fills=NONE) + surface+volume (!VOLUME_ONLY)
    scene = {
        {ZERO, 6.0f, false, vol_mat, 0.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 0u, false},
        {ZERO, 2.2f, false, vol_mat, 0.0f, true, {V(0.15f, 0.1f, 0.05f), V(0.2f, 0.15f, 0.1f), 0.0f}},
        {V(0, 0, 0.2f), 1.0f, false, dielectric(1.4f), 1.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 1u, true},
    };
    check("const+surfvol", true, true);
    // 4. Coincident face (VOLUME_ONLY sphere coplanar with diffuse/glossy sphere within COPLANAR_EPS)
    Material glossy = lambert(0.8f, 0); glossy.roughness = 0.2f;
    scene = {
        {ZERO, 6.0f, false, vol_mat, 0.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 0u, false},
        {ZERO, 2.0f, false, vol_mat, 0.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 1u, true},
        {ZERO, 2.0f - 1e-6f, false, glossy, 1.0f, false, none},
    };
    check("coincident", true, true);
    // 5. Transparent bounce limits 0, 1, and 8
    scene = {
        {ZERO, 6.0f, false, vol_mat, 0.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 0u, false},
        {ZERO, 2.2f, false, vol_mat, 0.0f, true, none, false, false, 0, V(0, 0, 1), -2, false, 0, 0, 1u, true},
        {V(0, 0, -0.5f), 0.7f, false, lambert(0.7f, 0.3f), 1.0f, false, none},
    };
    for (const uint32_t tlim : {0u, 1u, 8u}) {
        fkBounceLimits = (0x1F7DF7DFu & ~(31u << 24)) | (tlim << 24);
        char label[32]; snprintf(label, sizeof label, "trans_limit=%u", tlim);
        check(label, true, true);
    }
    fkBounceLimits = 0x1F7DF7DFu;
    // 6. Transparent Depth (RAY_LENGTH / passesSeen)
    passes_seen = passes_halve = true;
    check("passes_seen", true, true);
    passes_seen = passes_halve = false;
    // 7. Subsurface scattering inside camera medium: falls back cleanly, bit-equal
    subsurface = true, varying = false, camera_fog = {scaled(ONE, 1.5f), scaled(ONE, 2.0f), 0x1p-11f};
    check("subsurface", false, false);
    volpass_mode = volpass_fast = false;
    std::tie(varying, beside, sky, bounces, fkBounceLimits, passes_seen, passes_halve,
        subsurface, regen_restir, camera_fog, world) = saved;
}

int main(int argc, char** argv) {
    int failed = 0;
    if (argc > 1 && !strcmp(argv[1], "media")) return dualGridMedia(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "analyticflight")) return analyticFlightTest(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "shadowfactor")) return shadowFactored(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "volpass")) return volumePassFaces(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "toon")) return glossyToonLobes(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "scaled")) return scaledReconnection(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "thinglass")) return thinGlass(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "point")) return pointCaustics(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "mapped")) return mappedGlass(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "mixed")) return sameMixed(failed), metalMixed(failed), mixedDispersion(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "bumps")) return flattened = argc > 2, bumped(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "coated")) return coated(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "crossed")) return crossedKinds(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "hidden")) return hiddenKinds(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "behind")) return behindParting(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "counts")) return anyCount(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "long")) return longPaths(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "past")) return widelyScattered(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "film")) return clearFilm(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "shades")) return pastShadowless(failed), failed;
    if (argc > 1 && !strcmp(argv[1], "translucent")) return translucentLobes(failed), failed;
    const V camera(0, 0, 3), center(0, 0, 0);
    const Medium none = {ZERO, ZERO}, fog = {scaled(ONE, 2), scaled(ONE, 2)};
    scene = {{center, 1, false, lambert(1, 0), 1, false, none}};
    escapes_checked = true;
    furnace("white sphere", camera, center, 0.3f, 1, failed);
    escapes_checked = false;
    // Sky without a luminance distribution: escapes alone bring it all
    cdf = false, cdf_reads = 0;
    furnace("white sphere, sky unsampled", camera, center, 0.3f, 1, failed);
    failed += cdf_reads > 0;
    printf("sky unsampled: %d reads of its distribution%s\n", cdf_reads, cdf_reads > 0 ? "  FAILED" : "");
    cdf = true;
    // The sampled sky past a lamp, which its light samples pass as its escapes do: none of it twice, by a black one 1, by
    // a bright one the sum of each alone
    lamp_radius = 1.9f;
    furnace("white sphere by a black lamp", camera, center, 0.3f, 1, failed);
    lamp_glow = 2, sky = 0;
    const double lamp_alone = furnace("white sphere, a lamp alone", camera, center, 0.3f, NAN, failed);
    sky = 1;
    furnace("white sphere, sky and lamp", camera, center, 0.3f, 1 + lamp_alone, failed);
    lamp_radius = lamp_glow = 0;
    // A mirror at the last bounce samples no light, its BSDF ray brings an inward emitting shell's 1
    const Material mirror = {ONE, ZERO, 0, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    bounces = 0, sky = 0, cdf_reads = light_reads = 0;
    scene = {{center, 1, false, mirror, 1, false, none}, {center, 4, true, lambert(0, 1), 1, false, none}};
    furnace("mirror at the last bounce", camera, center, 0.3f, 1, failed);
    failed += cdf_reads + light_reads > 0;
    printf("mirror at the last bounce: %d sky, %d light samples%s\n", cdf_reads, light_reads,
        cdf_reads + light_reads > 0 ? "  FAILED" : "");
    {
        // Emission met past the last vertex, replayed onto its own domain by its reconnection: the same f, behind a
        // mirror at the last bounce, and reconnected at a rough bounce's next vertex (RC_SURFACE): a pane nearly all
        // clear, too little diffuse to sample light, at the last bounce
        const Shape shell = {center, 4, true, lambert(0, 1), 1, false, none};
        int past[4] = {}, bad = 0;
        for (const uint32_t n : {0u, 1u}) {
            std::vector<std::pair<Domain, Reservoir>> paths;
            keeping = &paths, bounces = n;
            if (n == 0) scene = {{center, 1, false, mirror, 1, false, none}, shell};
            else scene = {{center, 1, false, lambert(0.5f, 0), 1, false, none},
                {V(1.2f, 0, 1.2f), 0.5f, false, Material{ONE, ZERO, 0, 0, 0.97f, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f,
                0, 0, ZERO}, 1, false, none}, shell};
            furnace(n == 0 ? "  emission past a mirror" : "  emission past a pane, rough before", camera, center,
                0.3f, NAN, failed);
            keeping = nullptr;
            for (const auto& [dom, r] : paths) {
                // Its type END_EMIT (1) at bit 12, its end past the last bounce
                if ((r.path >> 12 & 7) != 1 || (r.path & 31) != n + 1 || !(r.f[0] > 0)) continue;
                Selection sel = {};
                const Shift shift = walk_hook(dom, r, true, 1, &sel);
                past[r.path >> 10 & 3]++, bad += !(fabsf(shift.f[0] - r.f[0]) <= 1e-4f * r.f[0]);
            }
        }
        failed += past[0] == 0 || past[1] == 0 || bad > 0;
        printf("emission past the last bounce, replayed: %d unreconnected, %d at a surface, %d differ%s\n", past[0],
            past[1], bad, past[0] == 0 || past[1] == 0 || bad > 0 ? "  FAILED" : "");
    }
    // The sky lights the last vertex as emission does, sampled at it and met past it where it samples no light, as
    // Cycles' direct light at its Max Bounces
    bounces = 0, sky = 1, scene = {{center, 1, false, lambert(1, 0), 1, false, none}};
    {
        // Its sky samples replayed onto their own domains: the same f
        std::vector<std::pair<Domain, Reservoir>> paths;
        keeping = &paths;
        furnace("white sphere at the last bounce", camera, center, 0.3f, 1, failed);
        keeping = nullptr;
        int replayed = 0, bad = 0;
        for (const auto& [dom, r] : paths) {
            // Its type END_SKY (4) at bit 12, its end the last bounce
            if ((r.path >> 12 & 7) != 4 || (r.path & 31) != 0 || !(r.f[0] > 0)) continue;
            Selection sel = {};
            const Shift shift = walk_hook(dom, r, true, 1, &sel);
            replayed++, bad += !(fabsf(shift.f[0] - r.f[0]) <= 1e-4f * r.f[0]);
        }
        failed += replayed == 0 || bad > 0;
        printf("sky at the last bounce, replayed: %d, %d differ%s\n", replayed, bad,
            replayed == 0 || bad > 0 ? "  FAILED" : "");
    }
    scene[0].material = mirror;
    furnace("mirror at the last bounce, sky", camera, center, 0.3f, 1, failed);
    // White that samples the sky at its last bounce, but for a part no light sample reaches: a smooth gloss or coat over it,
    // rays past the face where its normals lean; each path replayed onto its own domain, those of that part as escapes
    for (const int part : {0, 1, 2}) {
        const char* const NAMES[] = {"smooth gloss at the last bounce, sky", "smooth coat at the last bounce, sky",
            "leaning normals at the last bounce, sky"};
        std::vector<std::pair<Domain, Reservoir>> parted;
        Material m = lambert(1, 0);
        if (part == 0) m.roughness = 0, m.ior = 1.5f, m.specular_level = 1;
        if (part == 1) m.coat = 1, m.coat_roughness = 0, m.coat_ior = 1.5f, m.coat_tint = ONE;
        scene[0].material = m, scene[0].tilt = part == 2 ? 0.9f : 0, keeping = &parted;
        furnace(NAMES[part], camera, center, 0.3f, 1, failed);
        keeping = nullptr;
        escapesReplayed(NAMES[part], parted, failed);
        const int bad = misreplayed(parted);
        failed += bad > 0;
        printf("%s, all replayed: %d of %zu differ%s\n", NAMES[part], bad, parted.size(), bad > 0 ? "  FAILED" : "");
    }
    scene[0].tilt = 0;
    // A last vertex sampling no sky, under an unmapped sky or of hair, takes it by its BSDF ray: hair's isotropic
    // fiber sends half its rays into its own sphere
    std::vector<std::pair<Domain, Reservoir>> skyward;
    scene[0].material = lambert(1, 0), cdf = false, keeping = &skyward;
    furnace("white sphere at the last bounce, sky unsampled", camera, center, 0.3f, 1, failed);
    keeping = nullptr;
    escapesReplayed("sky unsampled past the last bounce", skyward, failed);
    cdf = true, scene[0].hair = true;
    furnace("white hair at the last bounce", camera, center, 0.3f, 0.5, failed);
    scene[0].hair = false;
    bounces = 64, scene[0].material = lambert(1, 0);
    {
        // A clear shell is a transparent pass, which counts no bounce: one bounce lights the sphere behind it, and
        // each kept path replays onto its own domain to its own f
        std::vector<std::pair<Domain, Reservoir>> paths;
        keeping = &paths;
        bounces = 1;
        scene.push_back({center, 2, false, dielectric(1), 1, false, none});
        furnace("white sphere behind a clear shell", camera, center, 0.3f, 1, failed);
        keeping = nullptr;
        int bad = misreplayed(paths);
        failed += bad > 0;
        printf("clear shell, replayed: %d of %zu differ%s\n", bad, paths.size(), bad > 0 ? "  FAILED" : "");
        // A hole in a covering shell passes alike
        scene.back() = {center, 2, false, lambert(1, 0), 0, false, none};
        furnace("white sphere behind a hole", camera, center, 0.3f, 1, failed);
        // Passes push the bounces to vertex 30 alone, where K = b + 1 fills PATH_K: past 30 shells around the camera
        // the sphere is the last vertex, which samples the sky as a last vertex does (as without the passes pushing them)
        scene.pop_back();
        for (int i = 0; i < 30; i++) {
            scene.push_back({camera, 0.1f + 0.01f * i, false, dielectric(1), 1, false, none});
        }
        furnace("white sphere past 30 clear shells", camera, center, 0.3f, 1, failed);
        // Summed with 64 bounces as well, a path ends past 30 passes, its transparent count of 5 bits, as FCPT sends
        // every limit at most 30: the sphere past the 30 shells is lit, past 31 dark
        bounces = 64;
        summing = true;
        const double lit = furnace("  64 bounces, summed", camera, center, 0.3f, NAN, failed);
        failed += !(lit > 0.9);
        scene.push_back({camera, 0.4f, false, dielectric(1), 1, false, none});
        furnace("  past 31 shells", camera, center, 0.3f, 0, failed);
        summing = false;
        scene.resize(1);
        // Reconnections past a pass, its count stored with the suffix: in a shell of albedo 0.5 emitting 1 seen through
        // a clear shell around the camera, each kept path replaying onto its own domain to its own f
        bounces = 8;
        paths.clear();
        keeping = &paths;
        scene = {{center, 4, true, lambert(0.5f, 1), 1, false, none},
            {camera, 0.5f, false, dielectric(1), 1, false, none}};
        furnace("emitting shell past a clear one", camera, center, 0.3f, 2 - pow(0.5, 9), failed);
        keeping = nullptr;
        const int surfaces = reconnected(paths);
        bad = misreplayed(paths);
        failed += surfaces == 0 || bad > 0;
        printf("emitting shell past a clear one: %d reconnections at a surface, %d replays differ%s\n", surfaces, bad,
            surfaces == 0 || bad > 0 ? "  FAILED" : "");
        scene = {{center, 1, false, lambert(1, 0), 1, false, none}};
        bounces = 64;
    }
    {
        // Cycles' limits by kind: inside a shell of albedo 0.5 emitting 1, d diffuse bounces bring 1 - 0.5^(d + 1), and
        // each kept path replays onto its own domain to its own f; a glossy limit stops no diffuse bounce
        std::vector<std::pair<Domain, Reservoir>> paths;
        keeping = &paths;
        scene = {{center, 4, true, lambert(0.5f, 1), 1, false, none}};
        fkBounceLimits = 0x1F7DF7C1u;
        furnace("diffuse limit 1", camera, center, 0.3f, 0.75, failed);
        keeping = nullptr;
        const int bad = misreplayed(paths);
        const int surfaces = reconnected(paths);
        failed += bad > 0 || surfaces == 0;
        printf("diffuse limit 1, replayed: %d of %zu differ, %d reconnected at a surface%s\n", bad, paths.size(),
            surfaces, bad > 0 || surfaces == 0 ? "  FAILED" : "");
        // A stored suffix past a prefix of other bounces: paths through a clear sphere around the camera in a bowl
        // open to the sky, replayed with the sphere glass, refract where they passed and lose the bounce the pass
        // left: under 3 bounces none meeting the sky from vertex 3 is in the image of the shift
        paths.clear();
        keeping = &paths;
        const V inside(0, -3, 1);
        scene = {{center, 5, true, lambert(0.5f, 0), 1, false, none},
            {inside, 0.5f, false, dielectric(1), 1, false, none}};
        scene[0].axis = V(0, 0, -1);
        scene[0].cap = -0.5f;
        bounces = 3;
        fkBounceLimits = 0x1F7DF7DFu;
        furnace("bowl past a clear sphere", inside, center, 0.5f, NAN, failed);
        keeping = nullptr;
        scene[1].material = dielectric(1.5f);
        int past = 0, shifted = 0;
        for (const auto& [dom, r] : paths) {
            const uint32_t type = r.path >> 12 & 7;
            if ((r.path >> 10 & 3) != 1 || (r.path & 31) != 3 || (type != 3 && type != 4)) continue;
            Selection sel = {};
            past++;
            shifted += walk_hook(dom, r, true, 1, &sel).f[0] > 0;
        }
        failed += past == 0 || shifted > 0;
        printf("  replayed through glass: %d of %d ending past the bounces shifted%s\n", shifted, past,
            past == 0 || shifted > 0 ? "  FAILED" : "");
        // A stored suffix a diffuse bounces longer, a = 0, 1, 2: its shift onto its own domain, past k diffuse
        // bounces in the bowl, reconnects exactly while k + its diffuse bounces + a are within diffuse limit 2
        paths.clear();
        keeping = &paths;
        scene.pop_back();
        fkBounceLimits = 0x1F7DF7C2u;
        bounces = 64;
        furnace("bowl, diffuse limit 2", inside, center, 0.5f, NAN, failed);
        keeping = nullptr;
        int longer = 0, misshifted = 0;
        for (const auto& [dom, r] : paths) {
            const uint32_t type = r.path >> 12 & 7, k = r.path >> 5 & 31;
            if ((r.path >> 10 & 3) != 1 || (r.path & 31) <= k || (type != 3 && type != 4)) continue;
            for (uint32_t a = 0; a < 3; a++) {
                Reservoir suffix = r;
                suffix.bounces += a;
                Selection sel = {};
                longer++;
                misshifted += (walk_hook(dom, suffix, true, 1, &sel).f[0] > 0) != (k + (r.bounces & 31) + a <= 2);
            }
        }
        failed += longer == 0 || misshifted > 0;
        printf("  suffixes longer: %d of %d shifted otherwise%s\n", misshifted, longer,
            longer == 0 || misshifted > 0 ? "  FAILED" : "");
        bounces = 64;
        scene = {{center, 4, true, lambert(0.5f, 1), 1, false, none}};
        fkBounceLimits = 0x1F7DF01Fu;
        furnace("glossy limit 0", camera, center, 0.3f, 1, failed);
        // Past a kind's limit a ray passes transparent surfaces still: diffuse limit 0 lights a white sphere in a clear
        // shell by an emitting one
        sky = 0;
        fkBounceLimits = 0x1F7DF7C0u;
        scene = {{center, 1, false, lambert(1, 0), 1, false, none},
            {center, 2, false, dielectric(1), 1, false, none},
            {center, 4, true, lambert(0, 1), 1, false, none}};
        furnace("diffuse limit 0, past a clear shell", camera, center, 0.3f, 1, failed);
        // A metal has no diffuse lobe: a limit of diffuse bounces takes nothing of what bounces about in a bowl of it
        scene = {{center, 5, true, {ONE, ZERO, 1, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO}, 1, false, none},
            {center, 8, true, lambert(0, 1), 1, false, none}};
        scene[0].axis = V(0, 0, -1), scene[0].cap = -0.5f;
        const double limited = furnace("bowl of metal, diffuse limit 0", inside, center, 0.5f, NAN, failed);
        fkBounceLimits = 0x1F7DF7DFu;
        const double whole = furnace("  as without a limit", inside, center, 0.5f, NAN, failed);
        failed += limited != whole;
        if (limited != whole) printf("  FAILED: the limit takes %.5f\n", whole - limited);
        // Translucency is transmission: a translucent sphere's two passes light it under transmission limit 1 alone
        scene = {{center, 1, false, Material{ZERO, ZERO, 1, 0, 0, 1, ONE, ONE, 1, ONE, ZERO, 0.5f, 0, 0, ZERO}, 1, false, none},
            {center, 4, true, lambert(0, 1), 1, false, none}};
        fkBounceLimits = 0x1F7C17C0u;
        furnace("translucent, transmission limit 1", camera, center, 0.3f, 1, failed);
        fkBounceLimits = 0x1F7C07DFu;
        furnace("translucent, transmission limit 0", camera, center, 0.3f, 0, failed);
        // Past T transparent passes the next surface ends the path, T = 0 as 1: an emitter past clear shells
        scene = {{center, 1, false, lambert(0, 1), 1, false, none},
            {center, 1.5f, false, dielectric(1), 1, false, none}};
        fkBounceLimits = 0x007DF7DFu;
        furnace("1 clear shell, transparent limit 0", camera, center, 0.3f, 1, failed);
        scene.push_back({center, 2, false, dielectric(1), 1, false, none});
        for (const uint32_t t : {0u, 1u, 2u}) {
            fkBounceLimits = 0x007DF7DFu | t << 24;
            furnace("2 clear shells, transparent limit 0, 1, 2", camera, center, 0.3f, double(t == 2), failed);
        }
        // A mirror shell of albedo 0.5 emitting 1: glossy limit 2 as 2 bounces, a limit above them as none
        scene = {{center, 4, true, Material{scaled(ONE, 0.5f), ONE, 0, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0,
            ZERO}, 1, false, none}};
        fkBounceLimits = 0x1F7DF7DFu;
        bounces = 2;
        const double two = furnace("mirror shell, 2 bounces", camera, center, 0.3f, NAN, failed);
        fkBounceLimits = 0x1F7DF15Fu;
        furnace("  glossy limit 5", camera, center, 0.3f, two, failed);
        bounces = 64;
        fkBounceLimits = 0x1F7DF09Fu;
        furnace("  glossy limit 2, 64 bounces", camera, center, 0.3f, two, failed);
        // Volume limits 0 and 1: single, and single and double scattering of the sun in fog
        sun = true;
        camera_fog = {scaled(ONE, 0.2f), scaled(ONE, 0.2f)};
        scene = {{center, 1, false, dielectric(1), 1, true, camera_fog}};
        fkBounceLimits = 0x1F01F7DFu;
        furnace("sun in fog 0.2, volume limit 0", center, V(0, 0, -1), 0, 0.0123111280712487, failed);
        fkBounceLimits = 0x1F05F7DFu;
        furnace("sun in fog 0.2, volume limit 1", center, V(0, 0, -1), 0, 0.014264, failed);
        // White fog under an even sky, which its vertices sample too: 1, and those samples replayed on their own domains
        sun = false, sky = 1, bounces = 16, fkBounceLimits = 0x1F7DF7DFu;
        std::vector<std::pair<Domain, Reservoir>> foggy;
        keeping = &foggy;
        furnace("white fog under the sky", center, V(0, 0, -1), 0, 1, failed);
        keeping = nullptr;
        int again = 0, off = 0;
        for (const auto& [dom, r] : foggy) {
            if ((r.path >> 12 & 7) != 4 || !(r.f[0] > 0)) continue;  // Its type END_SKY
            Selection sel = {};
            again++, off += !(fabsf(walk_hook(dom, r, true, 1, &sel).f[0] - r.f[0]) <= 1e-4f * r.f[0]);
        }
        failed += again == 0 || off > 0;
        printf("sky sampled in fog, replayed: %d, %d differ%s\n", again, off, again == 0 || off > 0 ? "  FAILED" : "");
        // Without its sample phase rays alone bring the sky, 1 as well; under glass, which stops every sample, the same light
        // to the digit, by a sky of one bright texel too
        fog_sky = false;
        furnace("white fog, its sky unsampled", center, V(0, 0, -1), 0, 1, failed);
        const auto glassy = scene;
        scene[0].material = dielectric(1.5f);
        for (const float texel : {0.0f, 50.0f}) {
            double seen_by[2];
            sun_rad = texel;
            for (const bool sampled : {true, false}) {
                fog_sky = sampled;
                seen_by[sampled] = furnace(sampled ? "fog in glass, sky sampled" : "fog in glass, unsampled", center, V(0, 0, -1), 0, NAN, failed);
            }
            const bool bad = !(seen_by[0] == seen_by[1] && seen_by[0] > 0);
            failed += bad;
            printf("fog in glass under a mapped sky: %.9g unsampled, %.9g sampled%s\n", seen_by[0], seen_by[1], bad ? "  FAILED" : "");
        }
        fog_sky = true, sun_rad = 0, scene = glassy;
        // Kinds as Cycles counts them, by lobe and passing through: diffuse, glossy, transmission
        const uint32_t table[][3] = {{0, 0, 0}, {0, 1, 12}, {1, 0, 12}, {2, 0, 6}, {4, 0, 0}, {5, 0, 6}, {6, 0, 0}};
        int wrong = 0;
        for (const auto& row : table) {
            wrong += bounceKind(row[0], row[1]) != row[2];
        }
        // Counts against limits field by field as the scalar comparison, the others all 0 or 31, counts held at 31
        for (uint32_t kind = 0; kind <= 24; kind += 6) {
            for (const uint32_t other : {0u, 31u}) {
                const uint32_t rest = other * 0x1041041u & ~(31u << kind);
                for (uint32_t c = 0; c < 32; c++) {
                    for (uint32_t l = 0; l < 32; l++) {
                        wrong += withinLimits(rest | c << kind, rest | l << kind) != (c <= l);
                    }
                    wrong += counted(rest | c << kind, kind) != (rest | std::min(c + 1, 31u) << kind);
                    wrong += withinLimits(c << kind | 1u << (kind + 6) % 30, 31u << kind);
                }
            }
        }
        // A suffix's bounces by kind past its reconnection vertex's, the last taken apart past an escape, and the
        // transparent passes before it; within the limits past a prefix of as many transparent passes alone
        const uint32_t prefix = 1 | 2u << 24, marked = 3 | 1u << 6 | 2u << 24 | 32u << 6;
        wrong += suffixBounces(marked, prefix, true) != (2 | 2u << 24);
        wrong += suffixBounces(marked, prefix, false) != (2 | 1u << 6 | 2u << 24);
        wrong += !suffixWithin(prefix, 1 | 2u << 24, 0x1F7DF7C2u) || suffixWithin(prefix, 2 | 2u << 24, 0x1F7DF7C2u);
        wrong += suffixWithin(prefix, 1 | 1u << 24, 0x1F7DF7C2u);
        failed += wrong > 0;
        printf("bounce kinds and limits: %d wrong%s\n", wrong, wrong > 0 ? "  FAILED" : "");
        sun = false;
        camera_fog = none;
        sky = 1;
        fkBounceLimits = 0x1F7DF7DFu;
        scene = {{center, 1, false, lambert(1, 0), 1, false, none}};
    }
    {
        // A world reading the ray's kind lights a glossy sphere alike through its sky samples and its escapes
        lobe_world = true;
        scene[0].material = Material{ONE, ZERO, 0.4f, 0, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
        const double sampled = furnace("glossy sphere, world by ray kind, sky sampled", camera, center, 0.3f, NAN, failed),
            sampled_se = furnace_se;
        cdf = false;
        const double escaped = furnace("  sky unsampled", camera, center, 0.3f, NAN, failed);
        const bool alike = fabs(sampled - escaped) < 4 * hypot(sampled_se, furnace_se)
            && fmax(sampled_se, furnace_se) <= ROW_ERROR * escaped;
        failed += !alike;
        printf("world by ray kind: sampled and escaped %s%s\n", alike ? "agree" : "differ", alike ? "" : "  FAILED");
        // A world reading no Light Path keeps main's walk bit for bit, its stored sky radiance the world times the
        // transmittance: two diffuse spheres side by side under a sky of 0.7, sampled
        cdf = true, lobe_world = false, sky = 0.7f, digest = 1469598103934665603ull, unit_normals = false;
        scene[0].material = lambert(0.8f, 0);
        scene.push_back({V(1.5f, 0, 0), 0.6f, false, lambert(0.8f, 0), 1, false, none});
        furnace("two diffuse spheres, sky 0.7", camera, center, 0.3f, NAN, failed);
        scene.pop_back();
        const bool kept_main = digest == UNMARKED_DIGEST;
        failed += !kept_main;
        printf("world reading no Light Path: walk %s main's (digest %016llx)%s\n", kept_main ? "equals" : "differs from",
            (unsigned long long)digest, kept_main ? "" : "  FAILED");
        sky = 1, scene[0].material = lambert(1, 0);
    }
    {
        // Paths ending at the sky from a glossy sphere, replayed with it as hair under a world reading the ray's kind
        // and one reading none: its sky lobes by the facets main draws there
        lobe_world = true;
        scene.push_back({V(1.5f, 0, 0), 0.6f, false, Material{ONE, ZERO, 0.4f, 0, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO,
            0.5f, 0, 0, ZERO}, 1, false, none});
        std::vector<std::pair<Domain, Reservoir>> paths;
        keeping = &paths;
        furnace("  paths for hair at the sky", camera, center, 0.3f, NAN, failed);
        keeping = nullptr, scene[1].hair = true, digest = 1469598103934665603ull;
        int replayed = 0;
        for (const bool world : {true, false}) for (const auto& [dom, r] : paths) {
            lobe_world = world;
            // Its type END_SKY (4) at bit 12, its reconnection RC_SURFACE (1) at bit 10, on the glossy sphere
            if ((r.path >> 12 & 7) != 4 || (r.path >> 10 & 3) != 1 || r.rc.x != 1) continue;
            Selection sel = {};
            const Shift shift = walk_hook(dom, r, true, 1, &sel);
            for (int k = 0; k < 3; k++) digested(shift.f[k]);
            digested(shift.jac), replayed++;
        }
        scene.pop_back(), lobe_world = false, light_connects = 0;
        const bool kept_main = replayed > 0 && digest == HAIR_SKY_DIGEST;
        failed += !kept_main;
        printf("hair at the sky, replayed: %d paths %s main's (digest %016llx)%s\n", replayed,
            kept_main ? "equal" : "differ from", (unsigned long long)digest, kept_main ? "" : "  FAILED");
        unit_normals = true;
    }
    summing = true;
    furnace("white sphere, ReSTIR off", camera, center, 0.3f, 1, failed);
    {
        // A closed furnace past 10 bounces: inside a shell of albedo 0.9 emitting 1, 30 bounces sum 0.9 + ... + 0.9^30,
        // of which normals of other than unit length lose a share bounce by bounce, the paths drifting off the shell
        const std::vector<Shape> kept_scene = scene;
        const float kept_sky = sky;
        const uint32_t kept_bounces = bounces;
        bounces = 30, sky = 0, scene = {{center, 4, true, lambert(0.9f, 1), 1, false, none}};
        const double truth = 9 * (1 - pow(0.9, 30)), closed = furnace("closed furnace, 30 bounces", center,
            V(center.x + 1, center.y, center.z), 0.3f, NAN, failed);
        const bool sums = fabs(closed - truth) < 4 * furnace_se;
        failed += !sums;
        printf("  of %.5f%s\n", truth, sums ? "" : "  FAILED");
        scene = kept_scene, sky = kept_sky, bounces = kept_bounces;
    }
    {
        // White metal absorbs nothing: 1. Coloured by a walk from facet to facet of GGX's Smith surface, Schlick's Fresnel
        // at each meeting (Heitz et al. 2016), over the camera's cone, apart from this code, to 0.0002
        const float ROUGHNESS[3] = {0.25f, 0.5f, 1};
        const float COLOR[3] = {0.9f, 0.5f, 0.2f};
        const double REST = 0.0172;  // Of the fit of a round metal's loss, tests/albedo.cpp's METAL_REST, white's from below
        int off = 0;
        const double DUE[3][4] = {{1, 0.9002, 0.5021, 0.2044}, {1, 0.8918, 0.4796, 0.1903}, {1, 0.8146, 0.3083, 0.0945}};
        for (int k = 0; k < 3; k++) for (int c = 0; c < 4; c++) {
            const V albedo = c == 0 ? ONE : V(COLOR[0], COLOR[1], COLOR[2]);
            scene[0].material = Material{albedo, ZERO, ROUGHNESS[k], 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0,
                ZERO};
            furnace_channel = c == 0 ? 0 : c - 1;
            char name[64];
            snprintf(name, sizeof name, "  metal %s r%g channel %d", c == 0 ? "white" : "coloured", ROUGHNESS[k],
                furnace_channel);
            const double mean = furnace(name, camera, center, 0.3f, NAN, failed);
            off += !(fabs(mean - DUE[k][c]) <= REST + 4 * furnace_se && (c > 0 || mean <= 1 + 4 * furnace_se));
        }
        furnace_channel = 0, scene[0].material = lambert(1, 0);
        failed += off > 0;
        printf("metal rebounces: %d of 12 rows off what is due%s\n", off, off > 0 ? "  FAILED" : "");
    }
    // A white sheen over it drawn as its own lobe, reconnected and replayed by ReSTIR
    scene[0].material.sheen = ONE, scene[0].material.sheen_roughness = 0.5f;
    furnace("white sheen, ReSTIR off", camera, center, 0.3f, 1, failed);
    summing = false;
    furnace("white sheen", camera, center, 0.3f, 1, failed);
    // Shadows by flex-cuda-pt's rule, the sky sampled: a white diffuse half over clear IOR 1, 1, and a white sheen over
    // clear IOR 1, which passes straight only what the sheen leaves: as with the sky unsampled
    occluder_rule = true;
    scene[0].material = Material{ONE, ZERO, 0.5f, 0, 0.5f, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    furnace("half clear IOR 1, occluders", camera, center, 0.3f, 1, failed);
    scene[0].material = Material{ONE, ZERO, 0.5f, 0, 1, 1, ONE, ONE, 1, ZERO, ONE, 0.5f, 0, 0, ZERO};
    cdf = false;
    const double unsampled = furnace("sheen over clear IOR 1", camera, center, 0.3f, NAN, failed);
    cdf = true;
    furnace("  sky sampled, occluders", camera, center, 0.3f, unsampled, failed);
    occluder_rule = false;
    scene[0].material = lambert(1, 0);
    scene[0].coverage = 0.3f;
    furnace("white sphere covered at 0.3", camera, center, 0.3f, 1, failed);
    scene[0].material = lambert(0, 0);
    furnace("black sphere covered at 0.3", camera, center, 0.3f, 0.49, failed);
    // Its closures mixed, or hair, as black: what is uncovered passes them too
    fkClosureMaterial = closureMaterial, fkClosureWeight = closureWeight;
    closure_mats[0] = closure_mats[1] = lambert(0, 0), closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
    furnace("black mix covered at 0.3", camera, center, 0.3f, 0.49, failed);
    closure_count = 0, scene[0].hair = true;
    furnace("black hair covered at 0.3", camera, center, 0.3f, 0.49, failed);
    {
        // A rough 2.0 coat over 1.5 glass returns all it receives once the light it traps inside has the bounces to
        // leave
        Material lobe = dielectric(1.5f);
        lobe.coat = 1, lobe.coat_roughness = 0.3f, lobe.coat_ior = 2.0f, lobe.coat_tint = ONE;
        scene = {{center, 1, false, lobe, 1, false, none}};
        bounces = 1024;
        summing = true;
        furnace("rough coat 2.0 over glass 1.5", camera, center, 0.3f, 1, failed);
        summing = false;
        bounces = 64;
    }
    {
        // A rough face of metal, glass and plastic met once under an even sky, all that leaves it either way: Principled
        // blends the three linearly, so it returns their shares of what each returns alone, and white metal set to
        // transmit, still opaque, no more than the 1 it is lit by
        const int N = 1 << 15;
        const auto once = [&](float metal, float clear, float rough, float mu, float ior = 1.5f, float through = 0,
            float tilt = 0) {
            scene = {{ZERO, 1, false, Material{ONE, ZERO, rough, metal, clear, ior, ONE, ONE, 1,
                scaled(ONE, through), ZERO, 0.5f, 0, 0, ZERO}, 1, false, none}};
            scene[0].tilt = tilt;
            const V dir(sqrtf(1 - mu * mu), 0, -mu), from = V(0, 0, 1) + scaled(dir, -2);
            const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dir}, true, 1e30f, true, NO_HIT, true);
            const Domain dom = {from, from + scaled(dir, hit.distance), hit};
            met_once = true;
            double sum = 0;
            for (int i = 0; i < N; i++) {
                Reservoir r = {};
                r.seed = hash(2 * i + 1);
                Selection sel = {};
                sel.sums = true;
                walk_hook(dom, r, false, 1, &sel);
                sum += sel.color[0];
            }
            met_once = false;
            return sum / N;
        };
        const uint32_t before = bounces;
        bounces = 1, summing = true;
        for (const float rough : {0.62f, 1.0f}) {
            const double metal = once(1, 0, rough, 0.5f), glass = once(0, 1, rough, 0.5f), plastic = once(0, 0, rough, 0.5f),
                both = once(1, 1, rough, 0.5f), half = once(0.5f, 1, rough, 0.5f) - (metal + glass) / 2,
                third = once(0.5f, 0.5f, rough, 0.5f) - (metal / 2 + (glass + plastic) / 4);
            const bool ok = both < 1.015 && both == metal && fabs(glass - 1) < 0.01 && fabs(half) < 0.01 && fabs(third) < 0.01;
            failed += !ok;
            printf("rough %.2f met once: white glass %.4f of 1, metal that transmits %.4f, opaque %.4f; half metal, half glass off"
                " their blend by %+.4f, with plastic %+.4f%s\n", rough, glass, both, metal, half, third, ok ? "" : "  FAILED");
        }
        // A little metal in glass, whose light meets the facets again most often: by random numbers of its own
        const double little = once(0.2f, 1, 1, 0.95f) - (0.2 * once(1, 0, 1, 0.95f) + 0.8 * once(0, 1, 1, 0.95f));
        failed += fabs(little) >= 0.01;
        printf("rough 1.00 met once head-on: a fifth metal, the rest glass off their blend by %+.4f%s\n", little,
            fabs(little) < 0.01 ? "" : "  FAILED");
        // A white translucent face, 0.3 of it clear at IOR 1, sends on 2 * 0.7 + 0.3 under a normal however tilted, its
        // diffuse rays through the face to the wrong side mirrored whole, not weighed as refractions
        const double across = once(0, 0.3f, 1, 0.95f, 1, 1, 1.2566371f);
        failed += fabs(across - 1.7) >= 0.01;
        printf("translucent, 0.3 clear, normal tilted by 72 degrees, met once: %.4f of 1.7%s\n", across,
            fabs(across - 1.7) < 0.01 ? "" : "  FAILED");
        // Where no surface is said to be rough and clear, rough metal and smooth glass under a tilted normal stay the same,
        // rough glass doesn't
        const auto tilted = [&](float clear, float rough) { return once(1 - clear, clear, rough, 0.5f, 1.5f, 0, 1.2566371f); };
        const double metal = tilted(0, 1), smooth = tilted(1, 0), frosted = tilted(1, 1);
        rough_glass = false;
        const bool right = tilted(0, 1) == metal && tilted(1, 0) == smooth && tilted(1, 1) != frosted;
        failed += !right, rough_glass = true;
        printf("met once, no surface said to be rough and clear: %s\n", right ? "only rough glass differs" : "FAILED");
        bounces = before, summing = false;
    }
    // Each wavelength's weights integrate to white: a dispersive glass in the white sky keeps 1 in red, the channel
    // with the most negative weight
    Material dispersive = dielectric(1.5f);
    dispersive.dispersion = 0.2f;
    scene = {{center, 1, false, dispersive, 1, false, none}};
    furnace("dispersive glass", camera, center, 0.3f, 1, failed);
    summing = true;
    furnace("dispersive glass, ReSTIR off", camera, center, 0.3f, 1, failed);
    summing = false;
    // Rough over a red ball, offers of different colours along a path: the resampled f * W against the summed offers
    scene[0].material.roughness = 0.3f;
    Material red = lambert(1, 0);
    red.albedo = V(0.8f, 0.2f, 0.05f);
    scene.push_back({center, 0.5f, false, red, 1, false, none});
    summing = true;
    const double summed = furnace("dispersive glass on red, summed", camera, center, 0.3f, NAN, failed);
    const double summed_se = furnace_se;
    summing = false, resampled = true;
    const double chosen = furnace("  resampled", camera, center, 0.3f, NAN, failed);
    resampled = false;
    const bool agree = fabs(chosen - summed) < 4 * sqrt(summed_se * summed_se + furnace_se * furnace_se)
        && fmax(summed_se, furnace_se) <= ROW_ERROR * summed;
    failed += !agree;
    printf("dispersive glass on red: resampled %.5f, summed %.5f%s\n", chosen, summed, agree ? "" : "  FAILED");
    {
        // A ball that returns no blue before a white wall, turned white before its paths replay: their light then white
        scene = {{center, 1, false, lambert(1, 0), 1, false, none}, {V(0, 0, 1008), 1000, false, lambert(1, 0), 1, false,
            none}};
        scene[0].material.albedo = V(0.8f, 0.2f, 0);
        std::vector<std::pair<Domain, Reservoir>> paths;
        keeping = &paths;
        furnace("ball of no blue by a wall", camera, center, 0.3f, NAN, failed);
        keeping = nullptr, scene[0].material.albedo = ONE;
        int replayed = 0, tinted = 0;
        for (const auto& [dom, r] : paths) {
            // RC_SURFACE, ending there: past it none meets the ball again, whose colour was another
            if ((r.path >> 10 & 3) != 1 || (r.path & 31) != (r.path >> 5 & 31)) continue;
            Selection sel = {};
            const Shift shift = walk_hook(dom, r, true, 1, &sel);
            if (shift.f[0] == 0) continue;
            replayed++, tinted += !(fabsf(shift.f[2] - shift.f[0]) < 1e-3f * shift.f[0]);
        }
        failed += replayed < 100 || tinted > 0;
        printf("no blue replayed on white: %d replayed, %d tinted%s\n", replayed, tinted,
            replayed < 100 || tinted > 0 ? "  FAILED" : "");
    }
    scene = {{center, 1, false, dielectric(1), 1, true, fog}};
    scatters_checked = true;
    furnace("medium of albedo 1", camera, center, 0.3f, 1, failed);
    scatters_checked = false;
    // A scattering vertex samples no sky: the last one's phase ray takes it, bounces 0 as volume limit 0
    bounces = 0, skyward.clear(), keeping = &skyward;
    const double once = furnace("  bounces 0", camera, center, 0.3f, NAN, failed);
    keeping = nullptr;
    escapesReplayed("  sky past the last scattering vertex", skyward, failed);
    bounces = 64, fkBounceLimits = 0x1F01F7DFu;
    furnace("  volume limit 0", camera, center, 0.3f, once, failed);
    fkBounceLimits = 0x1F7DF7DFu;
    scene[0].volume.g = 0.8f;
    furnace("medium of albedo 1 scattering forward", camera, center, 0.3f, 1, failed);
    scene = {{center, 1, false, dielectric(1), 1, false, none}, {center, 0.5f, false, lambert(1, 0), 1, false,
        none}};
    furnace("white sphere in a shell", camera, center, 0.15f, 1, failed);
    scene = {{center, 1, false, lambert(1, 0), 1, false, none}, {V(0, 0, 3.2f), 2, false, dielectric(1), 1,
        false, none}};
    furnace("white sphere beside a shell", V(2.2f, 0, 0.6f), V(0, 0, 0.6f), 0.1f, 1, failed);
    // Clear shell of radius 1 about the camera, absorbing outside medium, walls emitting 1 at radius 10: exp(-0.1 * 9)
    world = {ZERO, scaled(ONE, 0.1f)}, sky = 0;
    scene = {{center, 10, true, lambert(0, 1), 1, false, none},
        {center, 1, false, dielectric(1), 1, true, none}};
    furnace("walls past a shell, outside absorbing", center, V(0, 0, 1), 3.14159265f, exp(-0.9), failed);
    world = none, sky = 1;
    failed += outside_asked == 0 || outside_misfits > 0;
    printf("outside medium: %d asked, %d off the face left%s\n", outside_asked, outside_misfits,
        outside_asked == 0 || outside_misfits > 0 ? "  FAILED" : "");
    scene = {{center, 1, false, lambert(1, 0), 1, false, none}};
    camera_fog = {ZERO, scaled(ONE, 0.5f)};
    furnace("white sphere in an absorber", camera, center, 0.3f, 1, failed, 0.5f);
    camera_fog = none;
    scene = {{center, 1, true, lambert(0.5f, 1), 1, false, none}};
    furnace("inside walls of albedo 0.5", center, V(0, 0, 1), 3.14159265f, 1, failed);
    scene = {{center, 1, false, lambert(0.5f, 1), 1, false, none}};
    furnace("inside walls faced out", center, V(0, 0, 1), 3.14159265f, 1, failed);
    summing = true;
    furnace("inside walls faced out, ReSTIR off", center, V(0, 0, 1), 3.14159265f, 1, failed);
    summing = false;
    bounces = 0, sky = 0;
    for (const float sigma : {0.2f, 0.5f}) {
        // (sigma / 4 pi) int_0^1 exp(-sigma (s + sqrt(1 - s^2))) ds by Simpson's rule over s = sin t, and exp(-sigma)
        const double in_scattered = sigma == 0.2f ? 0.0123111280712487 : 0.0209620516427305;
        camera_fog = {scaled(ONE, sigma), scaled(ONE, sigma)};
        char name[64];
        for (int run = 0; run < 4; run++) {
            varying = run & 1, summing = run & 2;
            const char* kind = varying ? (summing ? "varying, ReSTIR off" : "varying") : (summing ? "ReSTIR off" : "");
            sun = true, seen = false;
            scene = {{center, 1, false, dielectric(1), 1, true, camera_fog}};
            snprintf(name, sizeof name, "sun in fog %.1f %s", sigma, kind);
            furnace(name, center, V(0, 0, -1), 0, in_scattered, failed);
            sun = false, seen = true;
            scene = {{center, 1, true, lambert(0, 1), 1, false, none}};
            snprintf(name, sizeof name, "walls in fog %.1f %s", sigma, kind);
            furnace(name, center, V(0, 0, -1), 0, exp(-double(sigma)), failed);
            // A lit sky past the walls: the last vertex's phase ray brings the sky alone
            sky = 1;
            furnace("  under a lit sky", center, V(0, 0, -1), 0, exp(-double(sigma)), failed);
            sky = 0;
        }
    }
    // Single and double scattering: 0.0123111 + 0.001953, the double by Monte Carlo
    bounces = 1, sun = true, seen = false, varying = summing = false;
    camera_fog = {scaled(ONE, 0.2f), scaled(ONE, 0.2f)};
    scene = {{center, 1, false, dielectric(1), 1, true, camera_fog}};
    furnace("sun in fog 0.2, bounces 1", center, V(0, 0, -1), 0, 0.014264, failed);
    // (s / 4 pi) int_0^T exp(-s (t + sqrt(1 - t^2) - x)) dt at the camera's x, by scipy's quad
    bounces = 0;
    camera_fog = {scaled(ONE, 10), scaled(ONE, 10)};
    scene = {{center, 1, false, dielectric(1), 1, true, camera_fog}};
    checking = true;
    furnace("sun in fog by its face", V(1 - 0.5e-4f, 0, 0), V(1 - 0.5e-4f, 0, -1), 0, 0.00757074921909657, failed);
    checking = false;
    // Black shell covered at 0.5 around an emitter of 1: 0.5 without a bounce too, its pass the last vertex's BSDF ray
    bounces = 0, sky = 0, sun = false, camera_fog = none;
    scene = {{center, 2, false, lambert(0, 0), 0.5f, false, none}, {center, 1, false, lambert(0, 1), 1, false,
        none}};
    furnace("emitter through a cutout, no bounce", V(0, 0, 5), center, 0.1f, 0.5, failed);
    bounces = 1, skips = 0;
    furnace("emitter through a cutout", V(0, 0, 5), center, 0.1f, 0.5, failed);
    failed += skips == 0 || skip_misfits > 0;
    printf("straight passes: %d skipped, %d misfits%s\n", skips, skip_misfits,
        skips == 0 || skip_misfits > 0 ? "  FAILED" : "");
    bounces = 64, sky = 1;
    // 0.25 E[0.5^(2 sqrt(1 - (5 sin t)^2))] over the camera's cone, by scipy's quad
    bounces = 64, sky = 1, sun = false, camera_fog = none;
    for (const bool inward : {false, true}) {
        const char* turn = inward ? ", turned in" : "";
        char name[64];
        Material ball = dielectric(1);
        ball.absorption = scaled(ONE, 0.5f);
        scene = {{center, 2, inward, lambert(0, 0), 0.5f, false, none}, {center, 1, false, lambert(1, 0), 1,
            false, none}};
        snprintf(name, sizeof name, "sphere in a cutout%s", turn);
        furnace(name, V(0, 0, 5), center, 0.1f, 0.25, failed);
        scene[1] = {center, 1, false, ball, 1, true, none};
        snprintf(name, sizeof name, "absorber in a cutout%s", turn);
        furnace(name, V(0, 0, 5), center, 0.1f, 0.0685110023574737, failed, 0, SPARSE_ROW_ERROR);
    }
    Material ball = dielectric(1);
    ball.absorption = scaled(ONE, 0.5f);
    scene = {{center, 1, false, ball, 0.5f, true, none}};
    furnace("cutout absorber", V(0, 0, 5), center, 0.1f, 4 * 0.0685110023574737, failed);
    // Inside smooth glass of absorption 0.5 without media, seen straight through 0.5 of it, 1 - F_0 = 0.96: an emitter of 1,
    // 0.96 * 0.5^0.5, and a white ball under a lamp of 1, 0.4 above it, the only light, 0.96 * 0.5^(0.5 + 0.4) / (PI * 0.4^2);
    // and through all of it, absorbed once and no more past it, the emitter 2 behind, 0.96^2 * 0.5^2. Glass not closed, of no
    // way through it, absorbs none of the first
    ball = dielectric(1.5f);
    ball.absorption = scaled(ONE, 0.5f);
    media = false, sky = 0;
    for (int restir = 0; restir < 2; restir++) {
        summing = !restir, bounces = 2;
        scene = {{center, 1, false, ball, 1, true, none}, {center - V(0, 0, 3.5f), 0.5f, false, lambert(0, 1), 1, false, none}};
        furnace(restir ? "emitter behind coloured glass" : "emitter behind coloured glass, ReSTIR off", center + V(0, 0, 4), center, 0,
            0.96 * 0.96 * 0.25, failed);
        bounces = 1, scene[1] = {center, 0.5f, false, lambert(0, 1), 1, false, none};
        furnace(restir ? "emitter in coloured glass" : "emitter in coloured glass, ReSTIR off", center + V(0, 0, 4), center, 0,
            0.96 * sqrt(0.5), failed);
        scene[0].encloses = false;
        furnace(restir ? "emitter in open coloured glass" : "emitter in open coloured glass, ReSTIR off", center + V(0, 0, 4), center, 0, 0.96, failed);
        scene[0].encloses = true;
        scene[1].material = lambert(1, 0);
        const V at = sun_pos;
        const float intensity = sun_intensity;
        sun = true, sun_pos = center + V(0, 0, 0.9f), sun_intensity = 1;
        furnace(restir ? "lamp in coloured glass" : "lamp in coloured glass, ReSTIR off", center + V(0, 0, 4), center, 0,
            0.96 * pow(0.5, 0.9) / (3.14159265 * 0.16), failed);
        sun = false, sun_pos = at, sun_intensity = intensity;
    }
    media = true, summing = false;
    // Emitter of 1 inside each, seen straight: 0 hidden; visible 1, 1, 1 and e^-0.6
    bounces = 4, sky = 0, sun = false, camera_fog = none;
    for (int restir = 0; restir < 2; restir++) {
        summing = !restir;
        for (int k = 0; k < 4; k++)
            for (int hide = 0; hide < 2; hide++) {
                const Shape front = k == 1 ? Shape{center, 2, false, lambert(0, 0), 0, false, none}
                    : Shape{center, k == 3 ? 1.6f : 2, false, dielectric(1), 1, k >= 2,
                        k == 3 ? Medium{ZERO, ONE} : none};
                scene = {front, {center, 1, false, lambert(0, 1), 1, false, none, hide == 1}};
                const char* kinds[] = {"glass", "cutout", "void box", "absorbing box"};
                char name[64];
                snprintf(name, sizeof name, "%s %s%s", hide ? "hidden" : "seen", kinds[k],
                    restir ? "" : ", ReSTIR off");
                furnace(name, V(0, 0, 5), center, 0, hide ? 0 : k == 3 ? exp(-0.6) : 1, failed);
            }
    }
    summing = false;
    const auto twins = [&](const char* name, V camera, V aim, float angle, unsigned emitter) {
        scene[emitter].hidden = false;
        const double seen = furnace("  seen", camera, aim, angle, NAN, failed);
        scene[emitter].hidden = true;
        const double hidden = furnace("  hidden", camera, aim, angle, NAN, failed);
        failed += hidden != seen || !(seen > 0);
        printf("%s: hidden %.5f, seen %.5f%s\n", name, hidden, seen, hidden != seen || !(seen > 0) ? "  FAILED" : "");
    };
    scene = {{center, 1, false, lambert(1, 0), 1, false, none}, {V(0, 2.2f, 0), 1, false, lambert(0, 1), 1,
        false, none}};
    twins("hidden emitter after a bounce", V(0, 0, 5), center, 0.1f, 1);
    camera_fog = {scaled(ONE, 0.3f), scaled(ONE, 0.3f)};
    scene = {{center, 10, true, lambert(0, 0), 1, false, none}, {V(0, 3, 0), 1, false, lambert(0, 1), 1,
        false, none}, {V(0, 3, 0), 1.5f, false, dielectric(1), 1, false, none}};
    twins("hidden emitter after fog", center, V(0, 0, 1), 0.1f, 1);
    camera_fog = none;
    scene = {{center, 2, false, dielectric(1.5f), 1, false, none}, {center, 1, false, lambert(0, 1), 1, false,
        none}};
    twins("hidden emitter through glass 1.5", V(0, 0, 5), center, 0.1f, 1);
    scene = {{center, 2, false, dielectric(1), 1, true, {scaled(ONE, 0.3f), scaled(ONE, 0.3f)}},
        {V(0, 3.5f, 0), 1, false, lambert(0, 1), 1, false, none}};
    twins("hidden emitter past fog in a clear shell", V(0, 0, 5), center, 0.1f, 1);
    // Light shell glowing L / 2 on each side: L = 1 from outside, 0.5 from inside
    bounces = 4, sky = 0, sun = false, camera_fog = none, seen = true;
    for (int restir = 0; restir < 2; restir++) {
        summing = !restir;
        Material glow = dielectric(1);
        glow.emissive = scaled(ONE, 0.5f);
        scene = {{center, 1, false, glow, 1, false, none}};
        furnace(restir ? "light shell from outside" : "light shell from outside, ReSTIR off", V(0, 0, 5), center, 0, 1,
            failed);
        furnace(restir ? "light shell from inside" : "light shell from inside, ReSTIR off", center, V(0, 0, 1), 0, 0.5,
            failed);
        // A renderer's Emission pass is handed all a picture has where nothing scatters the camera's rays, through clear
        // glowing shells and of a lamp, and none of what a white ball in a glowing shell scatters
        const auto heard = [&](const char* name, V from, V aim, double picture, double due) {
            std::fill(light_seen, light_seen + 3, 0.0);
            furnace(name, from, aim, 0, picture, failed);
            const double share = light_seen[0] / (1 << 17);
            const bool ok = fabs(share - due) < 1e-4 * due;
            failed += !ok;
            printf("  handed to the pass          %.5f of %.5f%s\n", share, due, ok ? "" : "  FAILED");
        };
        scene = {{center, 2, false, glow, 1, false, none}, {center, 1.5f, false, glow, 1, false, none},
            {center, 1, false, lambert(0, 3), 1, false, none}};
        heard("glow past two clear shells", V(0, 0, 5), center, 4, 4);
        scene = {{center, 2, false, glow, 1, false, none}, {center, 1, false, lambert(1, 0), 1, false, none}};
        heard("white ball in a glowing shell", V(0, 0, 5), center, NAN, 0.5);
        scene = {}, lamp_radius = 0.5f, lamp_glow = 2;
        heard("a lamp seen", LAMP + V(0, 0, 3), LAMP, 2, 2);
        lamp_radius = lamp_glow = 0;
    }
    summing = seen = false;
    // Light from below a face never reaches it: 0
    for (const float degrees : {0.0f, 15.0f, 30.0f, 50.0f, 60.0f, 75.0f}) {
        const float tilt = degrees / 57.29578f;
        const V g(-sinf(tilt / 2), 0, cosf(tilt / 2));
        char name[64];
        scene = {{scaled(g, -1000), 1000, false, lambert(1, 0), 1, false, none}};
        scene[0].tilt = tilt, scene[0].axis = g, scene[0].cap = 0.999f;
        bounces = 1, sky = 0, sun = true;
        snprintf(name, sizeof name, "sun in the wedge, %g deg", degrees);
        furnace(name, scaled(g, 5), ZERO, 0.01f, 0, failed);
        sun = false, sky = 1, bounces = 4, below = g;
        for (const bool sampled : {true, false}) {
            cdf = sampled;
            snprintf(name, sizeof name, "sky below the face, %g deg%s", degrees, sampled ? "" : ", unsampled");
            furnace(name, scaled(g, 5), ZERO, 0.01f, 0, failed);
        }
        below = ZERO, cdf = true, bounces = 64;
    }
    sky = 1;
    scene = {{center, 1, false, lambert(1, 0), 1, false, none}};
    scene[0].tilt = 1.2566371f;
    furnace("white sphere, smooth normals tilted 72 deg", camera, center, 0.3f, 1, failed);
    // Rough glass under smooth normals tilted 30 deg: rays sampled to the wrong side of the face leave it on the side
    // they head to
    sides_checked = true;
    scene = {{center, 1, false, Material{ONE, ZERO, 0.3f, 0, 1, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO}, 1,
        false, none}};
    scene[0].tilt = 0.5235988f;
    furnace("rough glass, smooth normals tilted 30 deg", camera, center, 0.3f, NAN, failed);
    sides_checked = false;
    failed += sides == 0 || side_misfits > 0;
    printf("rays leaving a face: %d, %d from its other side%s\n", sides, side_misfits,
        sides == 0 || side_misfits > 0 ? "  FAILED" : "");
    {
        // Sheen over clear IOR 1 under smooth normals tilted 30, 57 and 72 deg, its shadows passing what its refraction
        // carries straight: a sheen sample to the wrong side of the face samples again about it, and a refraction there
        // bends the path, which no light sample before it makes, so no light sample's weight darkens the sky past it:
        // sky sampled as unsampled, path by path
        Material sheened = {ONE, ZERO, 0.5f, 0, 1, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
        sheened.sheen = ONE;
        bounces = 64, sky = 1, sun = false, one_cell = false, refracted_share = true;
        double d = 0, d2 = 0;
        size_t n = 0;
        for (const float tilt : {0.5235988f, 1.0f, 1.2566371f}) {
            scene = {{center, 1, false, sheened, 1, false, none}};
            scene[0].tilt = tilt;
            std::vector<double> escaped, sampled;
            furnace_ys = &escaped, cdf = false;
            furnace("sheen over clear IOR 1, sky unsampled", camera, center, 0.3f, NAN, failed);
            furnace_ys = &sampled, cdf = true;
            furnace("  sky sampled", camera, center, 0.3f, NAN, failed);
            for (size_t i = 0; i < escaped.size(); i++)
                d += sampled[i] - escaped[i], d2 += (sampled[i] - escaped[i]) * (sampled[i] - escaped[i]);
            n += escaped.size();
        }
        furnace_ys = nullptr, refracted_share = false;
        d /= n;
        const double se = sqrt(fmax(d2 / n - d * d, 0) / n);
        const bool alike = fabs(d) < 4 * se;
        failed += !alike;
        printf("sheen over clear IOR 1, tilted: sampled - unsampled %.5f +- %.5f%s\n", d, se, alike ? "" : "  FAILED");
    }
    bounces = 64, sky = 1, sun = false, camera_fog = none, seen = false, own_skips = 0, hair_connects = 0, cdf = false;
    scene = {{center, 1, false, lambert(1, 0), 1, false, none}};
    scene[0].hair = true;
    furnace("white hair", camera, center, 0.3f, 1, failed);
    summing = true;
    furnace("white hair, ReSTIR off", camera, center, 0.3f, 1, failed);
    summing = false;
    failed += light_connects != 0;
    printf("hair under no light: %d light samples connected%s\n", light_connects,
        light_connects != 0 ? "  FAILED" : "");
    cdf = true;
    furnace("white hair, sky sampled", camera, center, 0.3f, 1, failed);
    cdf = false;
    failed += own_skips == 0 || hair_connects == 0;
    printf("hair: %d rays past their own segment, %d connections%s\n", own_skips, hair_connects,
        own_skips == 0 || hair_connects == 0 ? "  FAILED" : "");
    // Hair lit by the sun all around: f E = 1 / (4 * PI)
    bounces = 0, sky = 0, sun = true;
    for (const float tilt : {0.0f, -2.0f}) {
        const V p(0.70710678f, 0, 0.70710678f);
        scene = {{ZERO, 1, false, lambert(1, 0), 1, false, none}};
        scene[0].hair = true, scene[0].tilt = tilt;
        furnace(tilt == 0 ? "hair under the sun, its normal toward it" : "hair under the sun, its normal away",
            scaled(p, 5), p, 0.001f, 0.25 / 3.14159265, failed);
    }
    // Rough glass cap lit from behind: its BSDF straight through, its further bounces too, times 1e8 / d^2
    {
        Material glass = dielectric(1.5f);
        glass.roughness = 0.6f;
        scene = {{ZERO, 1, false, glass, 1, false, none}};
        scene[0].axis = V(-1, 0, 0), scene[0].cap = 0.95f;
        const V through(1, 0, 0), face(-1, 0, 0);
        const Vector<float, 2> eta = vertexEta(glass, 1);
        const double reach = 1e4 + 1 - 1e-4;
        double f = faceBSDF(through, through, face, face, glass, eta.x, eta.y, 0).x;
        for (uint32_t i = 0; i < 1u << 17; i++)  // and what its facets bounce on
            f += glassToward(through, through, face, glass, eta.x, eta.y, true, drawFacets(through, face, glass, hash(i)),
                hash(i), 1, false, false).x / (1 << 17);
        furnace("rough glass lit from behind", V(-5, 0, 0), V(-1, 0, 0), 0, f * 1e8 / (reach * reach), failed);
    }
    bounces = 64, sun = false;
    sky = 0;
    scene = {{center, 1, false, lambert(1, 0), 1, false, none}, {V(0, 0, -2.5f), 1, false, lambert(0, 1), 1,
        false, none}};
    scene[0].hair = true;
    twins("hidden emitter past hair", camera, center, 0.1f, 1);
    sky = 1, cdf = true;
    sun = slot_leaf = true;
    const float unslotted = lightPdf_0(ZERO, ZERO, ZERO, 0xFFFFFFFFu, SUN), slotted = lightPdf_0(ZERO, ZERO, ZERO, 0, SUN);
    sun = slot_leaf = false;
    failed += unslotted != 0 || !(slotted > 0);
    printf("light of no slot: density %g, the sun's %g%s\n", unslotted, slotted,
        unslotted != 0 || !(slotted > 0) ? "  FAILED" : "");
    // Sky sampled = sky unsampled, in fog filling a clear shell and in the absorber behind a translucent face
    bounces = 64, sky = 1, sun = false, seen = false, summing = false, cdf = true;
    const auto sky_twins = [&](const char* name, V camera, V aim) {
        const double sampled = furnace("  sky sampled", camera, aim, 0.3f, NAN, failed), sampled_se = furnace_se;
        cdf = false;
        const double escaped = furnace("  sky unsampled", camera, aim, 0.3f, NAN, failed);
        cdf = true;
        const bool off = !(fabs(sampled - escaped) < 4 * sqrt(sampled_se * sampled_se + furnace_se * furnace_se)
            && fmax(sampled_se, furnace_se) <= ROW_ERROR * escaped);
        failed += off;
        printf("%s: sampled %.5f, unsampled %.5f%s\n", name, sampled, escaped, off ? "  FAILED" : "");
    };
    for (const float sigma : {0.0f, 0.5f}) {
        const Medium absorber = {ZERO, scaled(ONE, sigma)};
        char name[64];
        camera_fog = absorber;
        scene = {{center, 1, false, lambert(1, 0), 1, false, none},
            {center, 3, false, dielectric(1), 1, true, absorber}};
        snprintf(name, sizeof name, "sky in fog %.1f", sigma);
        sky_twins(name, V(0, 0, 2), center);
        camera_fog = none;
        Material translucent = lambert(0.5f, 0);
        translucent.translucent = scaled(ONE, 0.5f);
        scene = {{center, 1, false, translucent, 0.5f, true, absorber}};
        snprintf(name, sizeof name, "sky into a translucent absorber %.1f", sigma);
        sky_twins(name, camera, center);
    }
    // White sphere under a sky of 1 drawn from one cell
    scene = {{center, 1, false, lambert(1, 0), 1, false, none}};
    one_cell = true;
    furnace("white sphere, sky of one cell", camera, center, 0.3f, 1, failed);
    one_cell = false;
    failed += cell_draws == 0 || cell_misses > 0;
    printf("sky of one cell: %d of %d draws off it%s\n", cell_misses, cell_draws,
        cell_draws == 0 || cell_misses > 0 ? "  FAILED" : "");
    failed += scatters == 0 || scatter_misfits > 0;
    printf("scattering media: %d misfits of %d%s\n", scatter_misfits, scatters,
        scatters == 0 || scatter_misfits > 0 ? "  FAILED" : "");
    failed += tracked_misfits > 0 || tracked == 0;
    printf("camera segments: %d misfits of %d tracked%s\n", tracked_misfits, tracked,
        tracked_misfits > 0 || tracked == 0 ? "  FAILED" : "");
    failed += shaded_misfits > 0;
    printf("shaded directions: %d misfits%s\n", shaded_misfits, shaded_misfits > 0 ? "  FAILED" : "");
    failed += escapes != 1 << 17 || escape_misfits > 0;
    printf("escape context: %d of %d escapes off the sphere's vertex, %d misfits%s\n", escapes, 1 << 17, escape_misfits,
        escapes != 1 << 17 || escape_misfits > 0 ? "  FAILED" : "");
    failed += misfits > 0 || segments == 0;
    printf("handed segments: %d misfits, %d medium vertices checked%s\n", misfits, segments,
        misfits > 0 || segments == 0 ? "  FAILED" : "");
    failed += majorants_of_none != 0;
    printf("majorants asked of no medium: %d%s\n", majorants_of_none, majorants_of_none != 0 ? "  FAILED" : "");
    failed += regenerated(center, none);
    // and with the camera in fog, homogeneous and tracked: every regenerated path starts in it, as its own launch does
    camera_fog = {scaled(ONE, 0.1f), scaled(ONE, 0.1f)};
    failed += regenerated(center, none, " with the camera in fog");
    varying = true;
    failed += regenerated(center, none, " with the camera in tracked fog");
    varying = false, camera_fog = none;
    const Material metal = {scaled(ONE, 0.9f), ZERO, 0.3f, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    const std::vector<Shape> mixed = {{center, 1, false, metal, 0.6f, false, none},
        {V(0, -0.2f, -1.5f), 1.2f, false, lambert(0.7f, 0), 1, false, none},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, lambert(0.5f, 2), 1, false, none},
        {center, 2, false, dielectric(1), 1, false, none}};
    failed += waved(center, none, " of metal, a glass shell and partial coverage", &mixed);
    // and in thin fog, the camera's segment and the walk's scattering vertices suspended between surfaces and resumed
    const Medium thin = {scaled(ONE, 0.1f), scaled(ONE, 0.1f)};
    const std::vector<Shape> thinned = {{center, 1, false, metal, 0.6f, false, thin},
        {V(0, -0.2f, -1.5f), 1.2f, false, lambert(0.7f, 0), 1, false, thin},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, lambert(0.5f, 2), 1, false, thin}};
    camera_fog = thin;
    failed += waved(center, thin, " in thin fog", &thinned);
    camera_fog = none;
    // and a fog ball the camera sees, a floor under it: paths suspended within and past its medium, resumed there
    const std::vector<Shape> fog_ball = {{center, 1, false, dielectric(1), 1, true, fog},
        {V(0, -0.2f, -1.5f), 1.2f, false, lambert(0.7f, 0), 1, false, none},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, lambert(0.5f, 2), 1, false, none}};
    failed += waved(center, none, " of a fog ball", &fog_ball);
    // and the same ball of white wax, within which a path crosses any number of loop heads, regenerated too
    std::vector<Shape> waxed = fog_ball;
    waxed[0].material = dielectric(1.4f), waxed[0].volume = {scaled(ONE, 10), scaled(ONE, 10), 0x1p-11f};
    fkBounceLimits = 0x1F000000u | 12u << 12 | 4u << 6 | 4u, subsurface = true;
    failed += regenerated(center, none, " of a wax ball", &waxed);
    failed += waved(center, none, " of a wax ball", &waxed);
    regen_restir = true;
    failed += waved(center, none, " with ReSTIR on of a wax ball", &waxed);
    regen_restir = false, subsurface = false, fkBounceLimits = 0x1F7DF7DFu;
    // Regenerated paths under Cycles' light paths: a rough metal sphere of partial coverage, its transparent passes
    // pushing the bounces back, inside a clear shell, before a white wall, under bounce limits by kind,
    // each item bit for bit its own launch's, each path's state begun anew where it regenerates
    const std::vector<Shape> lit = {{center, 1, false, metal, 0.6f, false, none},
        {V(0, -0.2f, -1.5f), 1.2f, false, lambert(0.7f, 0), 1, false, none},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, lambert(0.5f, 2), 1, false, none},
        {center, 2, false, dielectric(1), 1, false, none}};
    fkBounceLimits = (0x1F7DF7DFu & ~0xFFFu) | 2u | 3u << 6;
    failed += regenerated(center, none, " under light paths", &lit);
    // and suspended at every loop head and resumed, the bounces counted by kind carried across each suspension
    failed += waved(center, none, " under light paths", &lit);
    regen_restir = true;
    failed += waved(center, none, " with ReSTIR on under light paths", &lit);
    regen_restir = false;
    fkBounceLimits = 0x1F7DF7DFu;
    // and at 2 bounces alone, which the sphere's and the shell's transparent passes push back path by path
    failed += regenerated(center, none, " past transparent passes", &lit, 2);
    regen_restir = true;
    failed += waved(center, none, " with ReSTIR on", &mixed);
    regen_restir = false;
    // A sample past dispersive glass goes on by parts (DISPERSION_EVERY): the same ones by each of the three, a hollow
    // rough sphere whose wall the colours leave side by side, before a solid one they part in
    Material wall = dielectric(1.2f), prism = dielectric(1.5f);
    wall.dispersion = prism.dispersion = 0.1f, wall.roughness = prism.roughness = 0.1f;
    const std::vector<Shape> parted = {{center, 1, false, wall, 1, false, none}, {center, 0.95f, true, wall, 1, false, none},
        {V(0, -0.2f, -2.5f), 1.2f, false, prism, 1, false, none}, {V(0, 0, -6), 2.5f, false, lambert(0.7f, 0), 1, false, none},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, lambert(0.5f, 2), 1, false, none}};
    failed += regenerated(center, none, " past dispersive glass", &parted);
    parts_apart = true, turns_from = RF;
    failed += regenerated(center, none, " past dispersive glass, its parting apart", &parted);
    parts_apart = false;
    failed += waved(center, none, " past dispersive glass", &parted);
    regen_restir = true;
    failed += waved(center, none, " with ReSTIR on past dispersive glass", &parted);
    parts_apart = true, turns_from = RF;
    failed += waved(center, none, " with ReSTIR on past dispersive glass, its parting apart", &parted);
    regen_restir = false;
    failed += waved(center, none, " past dispersive glass, its parting apart", &parted);
    parts_apart = false, turns_from = 0;
    {
        // and in the mean what one path at each sample's wavelength brings, by channel, over grey surfaces
        double sums[2][3] = {}, squares[3] = {};
        int kinds[3] = {}, bad = 0;
        bounces = 12;
        const int N = 1 << 17;
        // Then along the axis of a smooth wall, which leaves the colors exactly side by side, into glass they part in
        for (const bool along : {false, true}) {
            scene = parted;
            if (along) scene[0].material.roughness = scene[1].material.roughness = 0, scene[2].center = V(0.6f, -0.5f, -2.5f);
            memset(sums, 0, sizeof sums), memset(squares, 0, sizeof squares), memset(kinds, 0, sizeof kinds);
            for (int i = 0; i < N; i++) {
                Domain dom;
                if (along) {
                    const Hit hit = HookScene_traverseInstanceBVH_0(Ray{camera, V(0, 0, -1)}, true, 1e30f, true, NO_HIT, true);
                    dom = {camera, camera + V(0, 0, -hit.distance), hit};
                } else HookScene_storedDomainInitial_0(Vector<int32_t, 2>(i % (RW - 1), i / RW % (RH - 1)), hash(2 * i), &dom);
                const auto part = [&](uint32_t bits, V& color) {
                    Reservoir r = {};
                    r.seed = hash(2 * i + 1), r.path = bits << 23 | stratumOf(i);
                    Selection sel = {};
                    sel.sums = true;
                    const float end = dom.hit.instance_index == 0xFFFFFFFFu ? 0 : walk_hook(dom, r, false, 1, &sel).jac;
                    color = sel.color + sel.glow;
                    return int(end);
                };
                V plain, at;
                const int end = part(0, plain);
                part(2, at);
                kinds[end]++;
                const float n = end == 2 ? 1 : end == 1 && i / 128 % 4 == 0 ? 4 : 0;
                Reservoir r = {};
                r.seed = hash(2 * i + 1), r.path = stratumOf(i);
                const Vector<float, 2> drawn = pathWavelength_0(&r);
                const V flat = pathColor(plain, scaled(wavelengthWeights(drawn.x), 1 / drawn.y), drawn.x);
                for (int c = 0; c < 3; c++) {
                    const double y = plain[c] + n * (at[c] - flat[c]);
                    sums[0][c] += y, sums[1][c] += at[c], squares[c] += (y - at[c]) * (y - at[c]);
                }
            }
            for (int c = 0; c < 3; c++) {
                const double off = (sums[0][c] - sums[1][c]) / N, se = sqrt(squares[c] / N - off * off) / sqrt(N);
                const bool ok = fabs(off) < 4 * se && se < 0.01 * sums[1][c] / N;
                bad += !ok;
                printf("dispersion apart%s, channel %d: %.5f, at each wavelength %.5f, off %.5f +- %.5f%s\n",
                    along ? " along a wall's normal" : "", c, sums[0][c] / N,
                    sums[1][c] / N, off, se, ok ? "" : "  FAILED");
            }
            bad += kinds[1] == 0 || kinds[2] == 0;
            printf("paths by no dispersive glass %d, side by side %d, parted %d%s\n", kinds[0], kinds[1], kinds[2],
                kinds[1] == 0 || kinds[2] == 0 ? "  FAILED" : "");
        }
        // Paths kept in three colors replayed onto their own domains: the same f, reconnected or not
        scene = parted;
        int replayed[4] = {}, differ = 0;
        for (int i = 0; i < 1 << 15; i++) {
            Domain dom;
            if (!HookScene_storedDomainInitial_0(Vector<int32_t, 2>(i % (RW - 1), i / RW % (RH - 1)), hash(2 * i), &dom)) continue;
            Reservoir r = {};
            r.seed = hash(2 * i + 1), r.path = stratumOf(i);
            Selection sel = {}, none_kept = {};
            sel.random_state = hash(3 * i + 7);
            if (!(walk_hook(dom, r, false, 1, &sel).jac > 0) || !(sel.w_sum > 0)) continue;
            const Reservoir kept = finalize(sel, 1);
            const Shift shift = walk_hook(dom, kept, true, 1, &none_kept);
            replayed[kept.path >> 10 & 3]++;
            for (int c = 0; c < 3; c++)
                if (!(shift.jac > 0 && fabsf(shift.f[c] / shift.jac - kept.f[c]) <= 1e-3f * fmaxf(kept.f[0] + kept.f[1] + kept.f[2], 1e-6f))) { differ++; break; }
        }
        bad += differ > 0 || replayed[0] == 0 || replayed[1] == 0 || replayed[3] == 0;
        printf("paths past dispersive glass replayed: %d without a reconnection, %d at a surface, %d at a light,"
            " %d at the sky, %d differ%s\n", replayed[0], replayed[1], replayed[2], replayed[3], differ, differ > 0 || replayed[0] == 0 || replayed[1] == 0 || replayed[3] == 0 ? "  FAILED" : "");
        failed += bad;
    }
    {
        // A ray passed straight stays of its kind: through a clear shell a camera's meets the wall as one, and a white
        // sphere's in the shell as diffuse
        const std::vector<Shape> veiled = {{center, 2, false, lambert(0, 0), 0, false, none},
            {center, 4, true, lambert(0, 0), 1, false, none}, {center, 1, false, lambert(1, 0), 1, false, none}};
        kind_glowing = 1;
        scene = {veiled[0], veiled[1]};
        furnace("wall past a clear shell", camera, center, 0.3f, 1, failed);
        scene = veiled;
        furnace("  lighting a white sphere", camera, center, 0.3f, 0.5f, failed);
        failed += regenerated(center, none, " past a clear shell", &veiled);
        failed += waved(center, none, " past a clear shell", &veiled);
        regen_restir = true;
        failed += waved(center, none, " with ReSTIR on past a clear shell", &veiled);
        regen_restir = false;
        // and in fog, which every segment tells of its ray
        camera_fog = {scaled(ONE, 0.1f), scaled(ONE, 0.1f)}, varying = true, tracked = tracked_misfits = 0;
        failed += regenerated(center, none, " past a clear shell in tracked fog", &veiled);
        failed += tracked_misfits > 0 || tracked == 0;
        printf("camera segments past a clear shell: %d misfits of %d tracked%s\n", tracked_misfits, tracked,
            tracked_misfits > 0 || tracked == 0 ? "  FAILED" : "");
        varying = false, camera_fog = none;
        kind_glowing = -1;
    }
    {
        // FlexKernels' ratio tracking through a fog of extinction 0.5 glowing 1 over d = 2, its majorant the
        // extinction, 2^18 seeds: it passes T = exp(-0.5 d) and gathers the glow g (1 - T) / sigma (the walk's furnaces
        // through fog above check its delta tracking)
        const float d = 2, sigma = 0.5f, T = expf(-sigma * d);
        camera_fog = {scaled(ONE, sigma), scaled(ONE, sigma)}, fog_glow = ONE;
        double passed = 0, glowed = 0;
        const unsigned N = 1u << 18;
        for (unsigned i = 0; i < N; i++) {
            uint32_t state = hash(i);
            V glow = ZERO;
            passed += passing_hook(camera_fog, Vector<uint32_t, 2>(0, 0xFFFFFFFFu), ZERO, V(0, 0, 1), 0, d, &state,
                MediumRay{false, 0, 0, d, 0}, false, &glow).x;
            glowed += glow.x;
        }
        const double pass = passed / N, glow = glowed / N;
        const bool off = fabs(pass - T) > 0.005 || fabs(glow - (1 - T) / sigma) > 0.01;
        failed += off;
        printf("tracking: passed %.4f of %.4f, glow %.4f of %.4f%s\n", pass, T, glow, (1 - T) / sigma,
            off ? "  FAILED" : "");
        // Half of it a volume alone (the second slot), half the constant medium around it: the same passing and glow
        const Medium around = {scaled(ONE, sigma / 2), scaled(ONE, sigma / 2)};
        camera_fog = around, passed = glowed = 0;
        for (unsigned i = 0; i < N; i++) {
            uint32_t state = hash(i);
            V glow = ZERO;
            passed += passing_hook(around, Vector<uint32_t, 2>(0xFFFFFFFFu, 0), ZERO, V(0, 0, 1), 0, d, &state,
                MediumRay{false, 0, 0, d, 0}, false, &glow).x;
            glowed += glow.x;
        }
        // Scattered, the medium it hands on is the one around alone, the volume alone summed again on the next segment
        Medium met = around;
        V weight = ONE, glowing = ZERO;
        uint32_t state = hash(N);
        MediumRay ray = {false, 0, 0, 1e6f};
        const float at = track_0(&met, Vector<uint32_t, 2>(0xFFFFFFFFu, 0), ZERO, V(0, 0, 1), 1e6f, &state, &weight,
            &glowing, &ray, false, false);
        const bool apart = fabs(passed / N - T) > 0.005 || fabs(glowed / N - (1 - T) / sigma) > 0.01 || !(at < 1e6f)
            || fabs(met.extinction.x - sigma / 2) > 1e-6f || keyless;
        failed += apart;
        printf("tracking two slots: passed %.4f of %.4f, glow %.4f of %.4f, handed on %.4f of %.4f, cells of no key %u"
            "%s\n", passed / N, T, glowed / N, (1 - T) / sigma, met.extinction.x, sigma / 2, keyless,
            apart ? "  FAILED" : "");
        // A volume alone of cells adds inside its box alone, [0, 2]^3: from its middle up through its top and 49 on,
        // its slot left set past the box (as a face missed leaves it), passing as through the 1 inside
        camera_fog = {ZERO, scaled(ONE, sigma)}, celled = true, passed = 0;
        for (unsigned i = 0; i < N; i++) {
            uint32_t state = hash(i);
            V glow = ZERO;
            passed += passing_hook(Medium{ZERO, ZERO}, Vector<uint32_t, 2>(0xFFFFFFFFu, 0), V(1, 1, 1), V(0, 0, 1), 0,
                50, &state, MediumRay{false, 0, 0, 50, 0}, false, &glow).x;
        }
        const bool spilled = fabs(passed / N - expf(-sigma)) > 0.005;
        failed += spilled, celled = false;
        printf("tracking a volume alone in its box: passed %.4f of %.4f%s\n", passed / N, expf(-sigma),
            spilled ? "  FAILED" : "");
        // A constant one passes by its exponential, no draw: colored, extinction (0.5, 0.25, 0.1), in a medium of
        // (0.1, 0.2, 0.3), from below its box, entered 1 on, left 3 on, 4 long; and gray in a constant one tracked
        const V colors(0.5f, 0.25f, 0.1f), outer(0.1f, 0.2f, 0.3f);
        celled = exact = true;
        double misfit = 0;
        for (unsigned i = 0; i < 4096; i++) {
            uint32_t state = hash(i);
            V glow = ZERO;
            camera_fog = {ZERO, colors};
            const V alone = passing_hook(Medium{ZERO, outer}, Vector<uint32_t, 2>(0xFFFFFFFFu, 0), V(1, 1, -1),
                V(0, 0, 1), 0, 4, &state, MediumRay{false, 0, 0, 4, 0}, false, &glow);
            camera_fog = {ZERO, scaled(ONE, sigma)};
            const V both = passing_hook(Medium{ZERO, ZERO}, Vector<uint32_t, 2>(0, 0), V(1, 1, -1), V(0, 0, 1), 0, 4,
                &state, MediumRay{false, 0, 0, 4, 0}, false, &glow);
            misfit = fmax(misfit, fmax(fabs(alone.x - expf(-1.4f)), fabs(alone.y - expf(-1.3f))));
            misfit = fmax(misfit, fmax(fabs(alone.z - expf(-1.4f)), fabs(both.x - expf(-6 * sigma))));
        }
        failed += misfit > 1e-6, celled = exact = false;
        printf("passing a constant volume alone: worst misfit %.1e%s\n", misfit, misfit > 1e-6 ? "  FAILED" : "");
        camera_fog = {ZERO, ZERO}, fog_glow = ZERO;
    }
    {
        // Ratio tracking through the stepped fog glowing 1, along (0.48, 0.36, 0.8) over d = 2.5 from 0, crossing z = 1
        // at 1.25 and x = 1 at 1 / 0.48: under its majorant cells and under one majorant 1.5 alike, it passes
        // T = exp(-tau) and gathers the glow, summed over the three spans of 0.3, 0.6 and 1.2; delta tracked, it
        // scatters within d by 1 - T
        const float spans[3][2] = {{1.25f, 0.3f}, {1 / 0.48f - 1.25f, 0.6f}, {2.5f - 1 / 0.48f, 1.2f}};
        double T = 1, light = 0;
        for (const auto& span : spans)
            light += T * (1 - exp(-span[0] * span[1])) / span[1], T *= exp(-span[0] * span[1]);
        camera_fog = {ZERO, scaled(ONE, 1.5f)}, fog_glow = ONE, stepped = true;
        double pass[2], glow[2], met[2];
        const Vector<uint32_t, 2> fog(0, 0xFFFFFFFFu);  // The fog's key, no volume alone
        for (int c = 0; c < 2; c++) {
            celled = c, pass[c] = glow[c] = met[c] = 0;
            for (unsigned i = 0; i < 1u << 18; i++) {
                uint32_t state = hash(i);
                V glowed = ZERO;
                pass[c] += passing_hook(camera_fog, fog, ZERO, V(0.48f, 0.36f, 0.8f), 0, 2.5f, &state,
                    MediumRay{false, 0, 0, 2.5f, 0}, false, &glowed).x / (1 << 18);
                glow[c] += glowed.x / (1 << 18);
                Medium at = camera_fog;
                V weight = ONE;
                MediumRay ray = {false, 0, 0, 2.5f};
                met[c] += (track_0(&at, fog, ZERO, V(0.48f, 0.36f, 0.8f), 2.5f, &state, &weight, &glowed, &ray, false,
                    false) < 2.5f) * weight.x / (1 << 18);
            }
        }
        const bool off = fabs(pass[1] - T) > 0.005 || fabs(pass[0] - T) > 0.005 || fabs(glow[1] - light) > 0.01
            || fabs(glow[0] - light) > 0.01 || fabs(met[1] - (1 - T)) > 0.005 || fabs(met[0] - (1 - T)) > 0.005;
        failed += off;
        printf("majorant cells: passed %.4f, one majorant %.4f, of %.4f; glow %.4f, %.4f of %.4f; scattered %.4f, "
            "%.4f of %.4f%s\n", pass[1], pass[0], T, glow[1], glow[0], light, met[1], met[0], 1 - T,
            off ? "  FAILED" : "");
        camera_fog = {ZERO, ZERO}, fog_glow = ZERO, stepped = celled = false;
    }
    {
        // The stepped fog a volume alone, glowing 1, in a constant medium around it of scatter s and extinction e, both
        // colored: along the same ray over d = 3, 0.5 past the fog's box [0, 2]^3, against midpoint sums of
        // T = exp(-e t - tau(t)): T(d) passed and as many flights through, T glow gathered in the box, T (s + the fog's)
        // scattered, T (s + the fog's) t their distances. Controls: the same sums with its absorption left out of T, and
        // with its scattering's color left out, must miss
        const V s = V(0.4f, 0.1f, 0.01f), e = V(0.45f, 0.2f, 0.05f), mean = scaled(ONE, (s.x + s.y + s.z) / 3);
        const V dir = V(0.48f, 0.36f, 0.8f);
        const float d = 3;
        const Vector<uint32_t, 2> alone(0xFFFFFFFFu, 0);
        auto sums = [&](V s, V e, int c, double (&out)[4]) {
            const int N = 30000;
            double tau = 0;
            out[1] = out[2] = out[3] = 0;
            for (int k = 0; k < N; k++) {
                const double dt = double(d) / N, t = (k + 0.5) * dt, z = 0.8 * t, x = 0.48 * t;
                const double fog = z < 2 ? 0.3 * (1 + floor(z) + 2 * floor(x)) : 0, T = exp(-e[c] * t - tau - fog * dt / 2);
                out[1] += z < 2 ? T * dt : 0, out[2] += T * (s[c] + fog) * dt, out[3] += T * (s[c] + fog) * t * dt;
                tau += fog * dt;
            }
            out[0] = exp(-e[c] * d - tau);
        };
        camera_fog = {ZERO, scaled(ONE, 1.5f)}, fog_glow = ONE, stepped = celled = true;
        const unsigned N = 1u << 20;
        double met[3][4] = {}, passed[3] = {}, lit[3] = {};
        bool kept = true;
        for (unsigned i = 0; i < N; i++) {
            uint32_t state = hash(i);
            V glow = ZERO, weight = ONE, glowing = ZERO;
            MediumRay ray = {false, 0, 0, d};
            const V through = passing_hook(Medium{s, e}, alone, ZERO, dir, 0, d, &state, ray, false, &glow);
            Medium at = {s, e};
            state = hash(i + N);
            const float along = track_0(&at, alone, ZERO, dir, d, &state, &weight, &glowing, &ray, false, false);
            kept &= at.extinction.x == e.x && at.scatter.z == s.z;
            for (int c = 0; c < 3; c++) {
                passed[c] += double(through[c]) / N, lit[c] += double(glow[c]) / N, met[c][1] += double(glowing[c]) / N;
                met[c][0] += double(along < d ? 0 : weight[c]) / N, met[c][2] += double(along < d ? weight[c] : 0) / N;
                met[c][3] += double(along < d ? weight[c] * along : 0) / N;
            }
        }
        bool off = !kept, missed[2] = {};
        for (int c = 0; c < 3; c++) {
            double of[3][4];
            sums(s, e, c, of[0]), sums(s, s, c, of[1]), sums(mean, e, c, of[2]);
            off |= fabs(passed[c] - of[0][0]) > 0.003 || fabs(lit[c] - of[0][1]) > 0.006;
            for (int k = 0; k < 4; k++) {
                off |= fabs(met[c][k] - of[0][k]) > 0.006;
                for (int left = 0; left < 2; left++) missed[left] |= fabs(met[c][k] - of[left + 1][k]) > 0.03;
            }
            printf("volume alone in a colored medium, %c: passed %.4f, through %.4f of %.4f; glow %.4f, %.4f of %.4f; "
                "scattered %.4f of %.4f, at %.4f of %.4f\n", "rgb"[c], passed[c], met[c][0], of[0][0], lit[c], met[c][1],
                of[0][1], met[c][2], of[0][2], met[c][3], of[0][3]);
        }
        off |= !missed[0] || !missed[1], failed += off;
        printf("volume alone in a colored medium: medium kept %d, controls missed %d %d%s\n", kept, missed[0], missed[1],
            off ? "  FAILED" : "");
        camera_fog = {ZERO, ZERO}, fog_glow = ZERO, stepped = celled = false;
    }
    {
        // 3 units of white fog of extinction 0.9, 0.6 and 0.3, with cells for the last two alone, whose bounds lie below
        // the first's: 1 - exp(-0.9) scatters in the first
        camera_fog = {ZERO, scaled(ONE, 1.5f)}, stepped = celled = true;
        double first = 0;
        const unsigned N = 1u << 20;
        for (unsigned i = 0; i < N; i++) {
            uint32_t state = hash(i);
            V glow = ZERO, weight = ONE;
            MediumRay ray = {false, 0, 0, 3};
            Medium at = camera_fog;
            const float along = track_0(&at, Vector<uint32_t, 2>(0, 0xFFFFFFFFu), V(0.5f, 0.5f, 3), V(0, 0, -1), 3, &state,
                &weight, &glow, &ray, false, false);
            first += along < 1 ? double(weight.x) / N : 0;
        }
        const bool off = fabs(first - (1 - exp(-0.9))) > 0.002;
        failed += off, camera_fog = {ZERO, ZERO}, stepped = celled = false;
        printf("fog before its cells: scattered %.4f of %.4f%s\n", first, 1 - exp(-0.9), off ? "  FAILED" : "");
    }
    {
        auto buildSheet = [](int nx, int ny, float x0, float x1, float y0, float y1, auto hz, auto grad) {
            mesh.clear(); mesh_lo = V(1e9f, 1e9f, 1e9f); mesh_hi = V(-1e9f, -1e9f, -1e9f);
            auto vtx = [&](int ix, int iy, V& p, V& n) {
                const float x = x0 + (x1 - x0) * ix / nx, y = y0 + (y1 - y0) * iy / ny;
                p = V(x, y, hz(x, y)); auto g = grad(x, y); n = normv(V(-g.x, -g.y, 1.0f));
                for (int a = 0; a < 3; a++) mesh_lo[a] = fminf(mesh_lo[a], p[a] - 1e-4f), mesh_hi[a] = fmaxf(mesh_hi[a], p[a] + 1e-4f);
            };
            for (int iy = 0; iy < ny; iy++) for (int ix = 0; ix < nx; ix++) {
                V p00, n00, p10, n10, p01, n01, p11, n11;
                vtx(ix, iy, p00, n00); vtx(ix + 1, iy, p10, n10); vtx(ix, iy + 1, p01, n01); vtx(ix + 1, iy + 1, p11, n11);
                mesh.push_back({{p00, p10, p11}, {n00, n10, n11}}); mesh.push_back({{p00, p11, p01}, {n00, n11, n01}});
            }
        };
        auto runRay = [](V cam, V dir, int N, double& se, double& sd) {
            const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, dir}, true, 1e30f, true, NO_HIT, true);
            Domain dom = {cam, cam + scaled(dir, h.distance), h};
            double sum = 0, sum2 = 0;
            for (int i = 0; i < N; i++) {
                Reservoir path = {}; path.seed = hash(uint32_t(3 * i + 101)), path.path = stratumOf(i);
                Selection sel = {}; sel.random_state = hash(uint32_t(3 * i + 103)); sel.sums = true;
                const float end = walk_hook(dom, path, false, 1, &sel).jac;
                const double y = sel.color.x + partsPast(dom, path, end, i, sel).color.x;
                sum += y; sum2 += y * y;
            }
            const double mean = sum / N, var = fmax(sum2 / N - mean * mean, 0.0);
            sd = sqrt(var); se = sqrt(var / N); return mean;
        };
        // 1a. Smooth flat refractive sheet + finite delta point light: exact analytical check
        bounces = 2, sky = 0, cdf = false, sun = true, sun_pos = V(0, 0, 2.0f), sun_intensity = 10.0f, sun_rad = 0;
        camera_fog = none, world = none, mesh_encloses = false, mesh_vol = none;
        scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}}; mesh_mat = dielectric(1.5f);
        buildSheet(3, 3, -1, 1, -1, 1, [](float, float) { return 1.0f; }, [](float, float) { return Vector<float, 2>(0, 0); });
        const double pt_truth = (0.8 / 3.141592653589793) * 0.96 * 10.0 / (2.5 * 2.5);
        double s_se = 0, s_sd = 0, p_se = 0, p_sd = 0;
        manifold_on = true; const double f_sms = runRay(V(0, 0, 0.5f), V(0, 0, -1), 1 << 14, s_se, s_sd);
        const Hit h1 = HookScene_traverseInstanceBVH_0(Ray{V(0, 0, 0.5f), V(0, 0, -1)}, true, 1e30f, true, NO_HIT, true);
        Reservoir rp = {}; rp.seed = 77u; Selection rsel = {}; rsel.random_state = 99u; rsel.sums = false;
        walk_hook(Domain{V(0, 0, 0.5f), V(0, 0, 0.5f) + scaled(V(0, 0, -1), h1.distance), h1}, rp, false, 1, &rsel);
        const bool ok1a = fabs(f_sms - pt_truth) <= 2.0 * s_se && fabs(rsel.glow.x - pt_truth) < 0.001 && rsel.w_sum == 0.0f;
        failed += !ok1a; printf("manifold flat point light: SMS %.5f +- %.5f, ReSTIR glow %.5f of %.5f%s\n", f_sms, s_se, rsel.glow.x, pt_truth, ok1a ? "" : "  FAILED");
        // 1b. Smooth curved refractive lens + HDRI sun onto diffuse floor
        sun = false, cdf = true, sun_w = 16, sun_h = 8, sun_col = 4, sun_row = 0, sun_rad = 50.0f;
        buildSheet(10, 10, -1.5f, 1.5f, -1.5f, 1.5f, [](float x, float y) { return 1.0f - 0.12f * (x * x + y * y); },
            [](float x, float y) { return Vector<float, 2>(-0.24f * x, -0.24f * y); });
        manifold_on = false; const double l_pt = runRay(V(0, 0, 0.5f), V(0, 0, -1), 1 << 19, p_se, p_sd);
        manifold_on = true; const double l_sms = runRay(V(0, 0, 0.5f), V(0, 0, -1), 1 << 14, s_se, s_sd);
        const double l_z = fabs(l_sms - l_pt) / sqrt(s_se * s_se + p_se * p_se);
        const bool ok1b = l_z <= 2.0 && s_sd < 0.25 * p_sd;
        failed += !ok1b;
        printf("manifold smooth lens: PT %.5f +- %.5f (sd %.3f), SMS %.5f +- %.5f (sd %.3f, z=%.2f)%s\n",
            l_pt, p_se, p_sd, l_sms, s_se, s_sd, l_z, ok1b ? "" : "  FAILED");
        // 1c. The same lens under a world that beside the sun lights transmitted rays alone, of no density to the sky's samples
        glass_sky = 0.5f;
        manifold_on = false; const double g_pt = runRay(V(0, 0, 0.5f), V(0, 0, -1), 1 << 19, p_se, p_sd);
        manifold_on = true; const double g_sms = runRay(V(0, 0, 0.5f), V(0, 0, -1), 1 << 17, s_se, s_sd);
        const double g_z = fabs(g_sms - g_pt) / sqrt(s_se * s_se + p_se * p_se);
        const bool ok1c = g_z <= 3.0 && g_pt > l_pt + 0.05;
        failed += !ok1c, glass_sky = 0;
        printf("manifold lens, a sky for transmitted rays: PT %.5f +- %.5f, SMS %.5f +- %.5f (z=%.2f), without %.5f%s\n",
            g_pt, p_se, g_sms, s_se, g_z, l_sms, ok1c ? "" : "  FAILED");
        // 2 & 2b. Rough refractive water sheet (r=0.05, IOR=1.333) + HDRI sun + underwater volume (g=0.9):
        // (2) sheet encloses seawater; (2b) reef.blend layout: separate seawater boundary below non-volume sheet
        const Medium seawater = {scaled(ONE, 0.3f), scaled(ONE, 0.35f), 0.9f};
        camera_fog = seawater, world = none; mesh_mat = dielectric(1.333f); mesh_mat.roughness = 0.05f; sun_row = 1;
        buildSheet(10, 10, -2.0f, 2.0f, -0.5f, 4.5f, [](float x, float y) { return 1.0f + 0.04f * cosf(1.2f * x) * cosf(1.2f * y); },
            [](float x, float y) { return Vector<float, 2>(-0.048f * sinf(1.2f * x) * cosf(1.2f * y), -0.048f * cosf(1.2f * x) * sinf(1.2f * y)); });
        auto runVol = [&](const char* tag) {
            double lp_se = 0, lp_sd = 0, ls_se = 0, ls_sd = 0;
            manifold_on = false; const double v_pt = runRay(ZERO, V(0, 1, 0), 1 << 19, p_se, p_sd), v_pt_lo = runRay(ZERO, V(0, 1, 0), 64, lp_se, lp_sd);
            // 2^16 SMS paths: the path tracer's own part of them, the last scattering vertex's phase ray to the lit sun,
            // is heavy-tailed, and at 2^14 one sample of it can double their SD
            manifold_on = true; const double v_sms = runRay(ZERO, V(0, 1, 0), 1 << 16, s_se, s_sd), v_sms_lo = runRay(ZERO, V(0, 1, 0), 64, ls_se, ls_sd);
            const double v_z = fabs(v_sms - v_pt) / sqrt(s_se * s_se + p_se * p_se);
            const bool ok = v_z <= 2.0 && s_sd < 0.5 * p_sd && v_sms_lo > 0.3 * v_pt;
            failed += !ok; printf("manifold %s: PT %.5f +- %.5f (sd %.3f, 64spp %.4f), SMS %.5f +- %.5f (sd %.3f, z=%.2f, 64spp %.4f)%s\n",
                tag, v_pt, p_se, p_sd, v_pt_lo, v_sms, s_se, s_sd, v_z, v_sms_lo, ok ? "" : "  FAILED");
            return v_sms;
        };
        mesh_encloses = true, mesh_vol = seawater; scene = {{V(0, 4, 0), 1, false, lambert(0, 0), 1, false, none}};
        const double unmirrored = runVol("rough water vol");
        // The same water of corners in the other order reads the same, sample for sample but for rounding
        mesh_mirrored = true;
        for (Tri& tr : mesh) std::swap(tr.p[1], tr.p[2]), std::swap(tr.n[1], tr.n[2]);
        const double apart = fabs(runVol("rough water vol, mirrored") / unmirrored - 1);
        failed += !(apart < 0.01); printf("manifold rough water vol, mirrored: %.1e apart%s\n", apart, apart < 0.01 ? "" : "  FAILED");
        for (Tri& tr : mesh) std::swap(tr.p[1], tr.p[2]), std::swap(tr.n[1], tr.n[2]);
        mesh_mirrored = false;
        mesh_encloses = false, mesh_vol = none;
        scene = {{V(0, 4, 0), 1, false, lambert(0, 0), 1, false, none}, {V(0, 2, -10), 10.85f, false, dielectric(1.0f), 1, true, seawater}};
        runVol("separate vol boundary");
        // 3. Multi-solution wavy refractive surface: Bernoulli-trial multiplicity correction
        camera_fog = none, world = none, mesh_encloses = false, mesh_vol = none; mesh_mat = dielectric(1.5f); sun_row = 0;
        scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
        buildSheet(32, 4, -1.5f, 1.5f, -1.0f, 1.0f, [](float x, float) { return 1.0f + 0.10f * cosf(8.0f * x); },
            [](float x, float) { return Vector<float, 2>(-0.80f * sinf(8.0f * x), 0.0f); });
        manifold_on = false; const double w_pt = runRay(V(0, 0, 0.5f), V(0, 0, -1), 1 << 19, p_se, p_sd);
        manifold_on = true; const double w_sms = runRay(V(0, 0, 0.5f), V(0, 0, -1), 1 << 15, s_se, s_sd);
        const double w_z = fabs(w_sms - w_pt) / sqrt(s_se * s_se + p_se * p_se);
        const bool ok3 = w_z <= 2.0;
        failed += !ok3;
        printf("manifold wavy multi-sol: PT %.5f +- %.5f, SMS %.5f +- %.5f (z=%.2f)%s\n",
            w_pt, p_se, w_sms, s_se, w_z, ok3 ? "" : "  FAILED");
        // 4. Glass ball (a closed mesh: two refractions, a chain of 2) under the HDRI sun onto a diffuse floor
        auto buildBall = [](V c, float r, int nt, int np) {
            mesh.clear(); mesh_lo = V(1e9f, 1e9f, 1e9f); mesh_hi = V(-1e9f, -1e9f, -1e9f);
            auto at = [&](int it, int ip) {
                const float t = 3.14159265f * it / nt, q = 6.2831853f * ip / np;
                return V(sinf(t) * cosf(q), sinf(t) * sinf(q), cosf(t));
            };
            auto tri = [&](V a, V b, V d) {
                mesh.push_back({{c + scaled(a, r), c + scaled(b, r), c + scaled(d, r)}, {a, b, d}});
                for (const V& u : {a, b, d}) for (int k = 0; k < 3; k++)
                    mesh_lo[k] = fminf(mesh_lo[k], c[k] + r * u[k] - 1e-4f), mesh_hi[k] = fmaxf(mesh_hi[k], c[k] + r * u[k] + 1e-4f);
            };
            // Wound outward: d(theta) x d(phi) is the outward normal
            for (int it = 0; it < nt; it++) for (int ip = 0; ip < np; ip++) {
                if (it > 0) tri(at(it, ip), at(it + 1, ip), at(it, ip + 1));
                if (it < nt - 1) tri(at(it, ip + 1), at(it + 1, ip), at(it + 1, ip + 1));
            }
        };
        mesh_mat = dielectric(1.5f); sun_row = 0; bounces = 8;
        buildBall(V(0, 0, 1), 0.5f, 24, 48);
        const V ball_cam(2.0f, 0, 0.2f), ball_dir = normv(V(0.1f, 0, 0) - ball_cam);
        // The sky past the ball's two faces is the path tracer's alone: SMS on renders it as off does, path for path
        manifold_on = false; const double b_pt = runRay(ball_cam, ball_dir, 1 << 14, p_se, p_sd);
        manifold_on = true; const double b_sms = runRay(ball_cam, ball_dir, 1 << 14, s_se, s_sd);
        const bool ok4 = b_pt > 0 && b_sms == b_pt && s_sd == p_sd;
        failed += !ok4;
        printf("manifold glass ball under the sky, two casters: off %.5f (sd %.3f), SMS on %.5f (sd %.3f)%s\n",
            b_pt, p_sd, b_sms, s_sd, ok4 ? "" : "  FAILED");
        // 5. Dispersive glass prism (flat faces, Abbe 20) under the HDRI sun: the wavelength drawn at the chain's caster
        auto buildPrism = [](std::initializer_list<V> section, float y0, float y1) {
            mesh.clear(); mesh_lo = V(1e9f, 1e9f, 1e9f); mesh_hi = V(-1e9f, -1e9f, -1e9f);
            const std::vector<V> q(section); V mid = ZERO;
            for (const V& a : q) mid = mid + scaled(a, 1.0f / q.size());
            mid.y = 0.5f * (y0 + y1);
            // Flat, wound outward from the middle
            auto tri = [&](V a, V b, V d) {
                V n = normv(crossv(b - a, d - a));
                if (dotv(n, a + b + d - scaled(mid, 3)) < 0) std::swap(b, d), n = scaled(n, -1);
                mesh.push_back({{a, b, d}, {n, n, n}});
                for (const V& u : {a, b, d}) for (int k = 0; k < 3; k++)
                    mesh_lo[k] = fminf(mesh_lo[k], u[k] - 1e-4f), mesh_hi[k] = fmaxf(mesh_hi[k], u[k] + 1e-4f);
            };
            auto at = [](V a, float y) { return V(a.x, y, a.z); };
            for (size_t i = 0; i < q.size(); i++) {
                const V a = q[i], b = q[(i + 1) % q.size()];
                tri(at(a, y0), at(b, y0), at(b, y1)); tri(at(a, y0), at(b, y1), at(a, y1));
            }
            tri(at(q[0], y0), at(q[1], y0), at(q[2], y0)); tri(at(q[0], y1), at(q[1], y1), at(q[2], y1));
        };
        mesh_mat = dielectric(1.5f); mesh_mat.dispersion = 0.05f; bounces = 8;
        buildPrism({V(0, 0, 1.3f), V(-0.4f, 0, 0.7f), V(0.4f, 0, 0.7f)}, -1.0f, 1.0f);
        const V prism_cam(2.0f, 0, 0.2f), prism_dir = normv(V(0.15f, 0, 0) - prism_cam);
        manifold_on = false; const double d_pt = runRay(prism_cam, prism_dir, 1 << 19, p_se, p_sd);
        manifold_on = true; const double d_sms = runRay(prism_cam, prism_dir, 1 << 16, s_se, s_sd);
        const double d_z = fabs(d_sms - d_pt) / sqrt(s_se * s_se + p_se * p_se);
        const bool ok5 = d_pt > 0 && d_z <= 2.0;
        failed += !ok5;
        printf("manifold dispersive prism: PT %.5f +- %.5f (sd %.3f), SMS %.5f +- %.5f (sd %.3f, z=%.2f)%s\n",
            d_pt, p_se, p_sd, d_sms, s_se, s_sd, d_z, ok5 ? "" : "  FAILED");
        // Each channel's mean, standard error and SD over N paths from cam along dir, seeds offset by off: mode 0 the
        // summed colour; with sums off, 1 the resampled f * W and 2 the offered colour, each plus the glow SMS adds
        // unresampled. With replayed, mode 1's kept paths replayed onto their own domain: counted, and those of
        // another f
        auto runRay3 = [](V cam, V dir, int N, double mean[3], double se[3], double sd[3], uint32_t off = 0,
            int mode = 0, int* replayed = nullptr, int* differ = nullptr) {
            const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, dir}, true, 1e30f, true, NO_HIT, true);
            const Domain dom = {cam, cam + scaled(dir, h.distance), h};
            double sum[3] = {0, 0, 0}, sum2[3] = {0, 0, 0};
            for (int i = 0; i < N; i++) {
                const uint32_t k = uint32_t(i) + off;
                Reservoir path = {}; path.seed = hash(3 * k + 101), path.path = stratumOf(i);
                Selection sel = {}; sel.random_state = hash(3 * k + 103); sel.sums = mode == 0;
                const long drawn = caster_draws;
                path_draws = 0;
                const float end = walk_hook(dom, path, false, 1, &sel).jac;
                caster_draws_max = std::max(caster_draws_max, caster_draws - drawn);
                sms_lit += manifold_on && sel.color.x + sel.glow.x > 0;
                const Reservoir kept = finalize(sel, 1);
                if (mode == 1 && replayed && kept.f[0] > 0 && kept.w > 0) {
                    Selection again = {};
                    const Shift shift = walk_hook(dom, kept, true, 1, &again);
                    ++*replayed, *differ += !(fabsf(shift.f[0] - kept.f[0]) <= 1e-3f * kept.f[0]);
                }
                const Parts parts = partsPast(dom, path, end, i, sel);
                for (int c = 0; c < 3; c++) {
                    const double y = parts.color[c] + (mode == 0 ? sel.color[c]
                        : (mode == 1 ? double(kept.f[c]) * kept.w : double(sel.color[c])) + sel.glow[c] + parts.glow[c]);
                    sum[c] += y, sum2[c] += y * y;
                }
            }
            for (int c = 0; c < 3; c++) {
                mean[c] = sum[c] / N;
                const double var = fmax(sum2[c] / N - mean[c] * mean[c], 0.0);
                sd[c] = sqrt(var), se[c] = sqrt(var / N);
            }
        };
        auto zOf = [](double a, double sa, double b, double sb) {
            const double d = fabs(a - b), s = sqrt(sa * sa + sb * sb);
            return s > 0 ? d / s : (d == 0 ? 0.0 : INFINITY);
        };
        // PT of 2^19 paths against SMS of ns paths, seeds of its own, on channels 0 .. channels - 1: PT > 0 (or, where
        // dark, both exactly 0) and z <= 3 on each; where measured, printed alone
        // Where truth is given, each within 3 standard errors of it too
        auto check = [&](const char* name, V cam, V dir, int channels = 1, int ns = 1 << 14, bool dark = false,
            bool measured = false, double truth = 0) {
            const clock_t t0 = clock();
            double pm[3], pse[3], psd[3], sm[3], sse[3], ssd[3];
            manifold_on = false; runRay3(cam, dir, 1 << 19, pm, pse, psd);
            manifold_on = true; runRay3(cam, dir, ns, sm, sse, ssd, 1u << 20);
            bool ok = true;
            printf("manifold %s:", name);
            for (int c = 0; c < channels; c++) {
                const double z = zOf(sm[c], sse[c], pm[c], pse[c]);
                ok = ok && (pm[c] > 0 || (dark && pm[c] == 0 && sm[c] == 0)) && z <= 3;
                printf("%s%s PT %.5f +- %.5f (sd %.3f), SMS %.5f +- %.5f (sd %.3f, z=%.2f)", c ? ";" : "",
                    channels > 1 ? (c == 0 ? " R" : c == 1 ? " G" : " B") : "", pm[c], pse[c], psd[c], sm[c], sse[c],
                    ssd[c], z);
                if (truth > 0) ok = ok && fabs(pm[c] - truth) <= 3 * pse[c] && fabs(sm[c] - truth) <= 3 * sse[c], printf(" of %.5f", truth);
            }
            printf(" [%.1f s]%s\n", double(clock() - t0) / CLOCKS_PER_SEC, measured ? " (measured only)" : ok ? "" : "  FAILED");
            failed += !ok && !measured;
            return ok;
        };
        // 5a. The prism channel by channel, the wavelength drawn at its caster; and undispersed
        check("dispersive prism by channel", prism_cam, prism_dir, 3, 1 << 16);
        mesh_mat.albedo = V(0.8f, 0.4f, 0.1f);
        check("tinted dispersive prism by channel", prism_cam, prism_dir, 3, 1 << 16);
        mesh_mat.albedo = ONE;
        // Its coloured light part by solves, part by the paths that meet it, under a wide sun
        seed_thinning = 40, sun_w = sun_h = 4, sun_col = 1;
        check("dispersive prism of rare seeds", prism_cam, prism_dir, 3, 1 << 17);
        seed_thinning = 1, sun_w = 16, sun_h = 8, sun_col = 4;
        mesh_mat.dispersion = 0;
        check("prism, dispersion off", prism_cam, prism_dir, 3);
        // 5b. A seed's success p small: a sheet waving as cos(60 x) over 12 periods, a solution or two in each period
        // seen by the floor below, each found by a few percent of seeds; SMS's variance finite, its SD alike at 2^12
        // and 2^15 paths
        {
            const clock_t t0 = clock();
            buildSheet(96, 1, -0.6f, 0.6f, -1.0f, 1.0f, [](float x, float) { return 1.0f + 0.016f * cosf(60.0f * x); },
                [](float x, float) { return Vector<float, 2>(-0.96f * sinf(60.0f * x), 0.0f); });
            double pm[3], pse[3], psd[3], am[3], ase[3], asd[3], bm[3], bse[3], bsd[3];
            manifold_on = false; runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 19, pm, pse, psd);
            manifold_on = true; runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 12, am, ase, asd, 1u << 20);
            runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 15, bm, bse, bsd, 1u << 21);
            const double za = zOf(am[0], ase[0], pm[0], pse[0]), zb = zOf(bm[0], bse[0], pm[0], pse[0]),
                ratio = fmax(asd[0], bsd[0]) / fmin(asd[0], bsd[0]);
            const bool ok = pm[0] > 0 && za <= 3 && zb <= 3 && ratio <= 1.5;
            failed += !ok;
            printf("manifold low-p wavy sheet: PT %.5f +- %.5f (sd %.3f), SMS 2^12 %.5f +- %.5f (sd %.3f, z=%.2f), "
                "SMS 2^15 %.5f +- %.5f (sd %.3f, z=%.2f), SD ratio %.3f [%.1f s]%s\n", pm[0], pse[0], psd[0], am[0],
                ase[0], asd[0], za, bm[0], bse[0], bsd[0], zb, ratio, double(clock() - t0) / CLOCKS_PER_SEC,
                ok ? "" : "  FAILED");
        }
        // 5b0. A curved receiver whose rays set out a fifth off it, nearer the glass: solved from the ball itself it is dark
        {
            const std::vector<Shape> kept = scene;
            scene = {{V(0, 0, -1), 1, false, lambert(0.8f, 0), 1, false, none}}, shape_lift = 0.2f, sun_w = sun_h = 4, sun_col = 1;
            buildSheet(96, 1, -0.6f, 0.6f, -1.0f, 1.0f, [](float x, float) { return 1.0f + 0.03125f * cosf(8 * x); },
                [](float x, float) { return Vector<float, 2>(-0.25f * sinf(8 * x), 0.0f); });
            const V from = normv(V(0.3f, 0.1f, 0.6f));
            check("ball its rays leave by a fifth", from, normv(V(0.1f, 0, 0) - from), 1, 1 << 18);
            // Bumps of the ball, whose grooves' sides both set out as it does, leave it the same light but for what a wall
            // of albedo 0.8 takes once more where a groove sends light on
            double level[3], level_se[3], sd[3], rough[3], rough_se[3];
            manifold_on = false, runRay3(from, normv(V(0.1f, 0, 0) - from), 1 << 19, level, level_se, sd);
            bumps = 0.5f;
            for (const bool on : {false, true}) {
                manifold_on = on, runRay3(from, normv(V(0.1f, 0, 0) - from), 1 << 19, rough, rough_se, sd);
                const bool ok = fabs(rough[0] - 0.995 * level[0]) < 0.01 * level[0] + 3 * hypot(level_se[0], rough_se[0]);
                failed += !ok;
                printf("manifold bumped ball its rays leave by a fifth, SMS %d: %.5f +- %.5f of %.5f%s\n", on, rough[0], rough_se[0], 0.995 * level[0],
                    ok ? "" : "  FAILED");
            }
            bumps = 0;
            scene = kept, shape_lift = 1e-4f, sun_w = 16, sun_h = 8, sun_col = 4;
        }
        // 5b1. A caster lifting the rays that leave it: SMS's shadow ray ends at the light's point all the same. Beside it
        // a glowing triangle blocked its own light, 2 % of it past a flat sheet lifting by 1e-4
        {
            double m[3], se[3], sd[3];
            mesh_lift = 1e-2f, sun = slot_leaf = true, cdf = false, sun_rad = 0, sun_pos = V(0.1f, 0, 2.2f);
            runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 12, m, se, sd);
            mesh_lift = 0, sun = slot_leaf = false, cdf = true, sun_rad = 50, sun_pos = SUN;
            failed += aimed == 0 || strayed > 0;
            printf("shadow rays off a lifting caster: %d of %d past the light's point%s\n", strayed, aimed,
                aimed == 0 || strayed > 0 ? "  FAILED" : "");
        }
        // And off a flat sheet whose smooth normal lies 10 degrees off its plane, in grazing light, on the face's side
        // it leaves by: its light that of no lift, also with the faces turned, which that normal then points through,
        // and the lift negative. Lifted to the smooth normal's side, every start lay on the other: half the light lost
        {
            buildSheet(24, 24, -6, 6, -6, 6, [](float, float) { return 1.0f; },
                [](float, float) { return Vector<float, 2>(-5.67f, 0); });
            const float steep = atanf(1 / 5.67f), up = asinf(sinf(steep + 0.3375f) / 1.5f) - steep;
            sun = slot_leaf = true, cdf = false, sun_rad = 0, sun_pos = V(-5 * cosf(up), 0, 1 + 5 * sinf(up));
            double m[3][3], se[3], sd[3];
            for (int k = 0; k < 3; k++) {
                mesh_lift = k == 0 ? 0 : k == 1 ? 1e-4f : -1e-4f;
                if (k == 2) for (Tri& tr : mesh) std::swap(tr.p[1], tr.p[2]), std::swap(tr.n[1], tr.n[2]);
                runRay3(V(2.85f, 0, 0.5f), V(0, 0, -1), 1 << 12, m[k], se, sd);
            }
            mesh_lift = 0, sun = slot_leaf = false, cdf = true, sun_rad = 50, sun_pos = SUN;
            const bool ok = m[0][0] > 0 && fabs(m[1][0] - m[0][0]) <= 1e-3 * m[0][0]
                && fabs(m[2][0] - m[0][0]) <= 1e-3 * m[0][0];
            failed += !ok;
            printf("smooth normal far off the caster's face: %.5f, lifted %.5f, turned %.5f%s\n", m[0][0], m[1][0],
                m[2][0], ok ? "" : "  FAILED");
        }
        // 5b'. A smooth normal tilted so far off a rough flat sheet's face that most rays go past the face and are drawn
        // again: the path tracer's, no SMS solution one of them. Taken from both, SMS read 0.07515 +- 0.00019 against the
        // path tracer's 0.17830 +- 0.00112 here, z = 90.6
        buildSheet(96, 1, -0.6f, 0.6f, -1.0f, 1.0f, [](float, float) { return 1.0f; },
            [](float, float) { return Vector<float, 2>(3.0f, 0.0f); });
        mesh_mat.roughness = 0.05f;
        check("smooth normal tilted 72 degrees off the face", V(0, 0, 0.5f), V(0, 0, -1), 1, 1 << 17);
        // And the floor's own under a wide untilted sheet, near half its rays drawn past its face and mirrored toward the
        // low sun: taken from both, SMS read 0.41112 +- 0.00506 against 0.63848 +- 0.00732 here, z = 25.55
        buildSheet(4, 4, -3.0f, 3.0f, -3.0f, 3.0f, [](float, float) { return 1.0f; },
            [](float, float) { return Vector<float, 2>(0.0f, 0.0f); });
        scene[0].tilt = 1.5f, sun_row = 2, sun_col = 8;
        check("floor's smooth normal tilted 86 degrees off its face", V(0, 0, 0.5f), V(0, 0, -1), 1, 1 << 17);
        scene[0].tilt = 0, sun_row = 0, sun_col = 4, mesh_mat.roughness = 0;
        // 5b''. A flat sheet's normal mapped as a host maps it: waving as sin(8 x), then tilted by the length of the
        // segment arriving, as a bump's step grows with it. Due: what the floor's directions bring from the sun's pixel,
        // each bent by the normal it meets, less what that reflects
        auto bent = [](int n) {
            double sum = 0;
            for (int i = 0; i < n; i++) for (int j = 0; j < n; j++) {
                const double r = sqrt((i + 0.5) / n), a = 6.283185307179586 * (j + 0.5) / n, z = sqrt(1 - r * r);
                const V d(r * cos(a), r * sin(a), z), raw = mappedRaw(scaled(d, 1 / z), 1 / z);
                const V m = scaled(raw, 1 / sqrtf(dotv(raw, raw)));
                const double c = dotv(d, m), sin2 = 2.25 * (1 - c * c);
                if (sin2 >= 1 || c <= 0) continue;
                const double o = sqrt(1 - sin2), rs = (1.5 * c - o) / (1.5 * c + o), rp = (c - 1.5 * o) / (c + 1.5 * o);
                sum += (1 - 0.5 * (rs * rs + rp * rp))
                    * HookScene_env_map_sample_0(scaled(d, 1.5f) + scaled(m, o - 1.5 * c), 0, 0).x;
            }
            return 0.8 * sum / n / n;
        };
        {   // A solve's T + 1 seeds at most, by those whose solution no seed finds again
            buildSheet(96, 1, -0.6f, 0.6f, -1.0f, 1.0f, [](float, float) { return 1.0f; }, [](float, float) { return Vector<float, 2>(0, 0); });
            double m[3], se[3], sd[3];
            solve_draws_max = 0, seeds_once = true, manifold_on = true;
            runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 10, m, se, sd, 1u << 20);
            seeds_once = false, solve_cap = solve_draws_max;
        }
        buildSheet(96, 1, -2.0f, 2.0f, -2.0f, 2.0f, [](float, float) { return 1.0f; },
            [](float, float) { return Vector<float, 2>(0.0f, 0.0f); });
        const auto kept_bounces = bounces;
        bounces = 1, map_amp = 0.15f, map_freq = 8.0f;
        check("mapped normal waving along x", V(0, 0, 0.5f), V(0, 0, -1), 1, 1 << 16, false, false, bent(2000));
        map_amp = 1e-6f, map_len = 2, sun_row = 1;
        check("mapped normal tilted by the length arriving", V(0, 0, 0.5f), V(0, 0, -1), 1, 1 << 16, false, false, bent(2000));
        map_grooved = true, map_amp = 0.5f, map_len = 0, map_freq = 8, sun_row = 0, mesh_mat.roughness = 0.05f;
        check("grooves of a mapped normal, rough glass", V(0, 0, 0.5f), V(0, 0, -1), 1, 1 << 17);
        // Waves flat where they would lean to +x, which show no groove there: 0.151 by 2^23 rays
        map_flat = true, mesh_mat.roughness = 0;
        check("grooves of a normal mapped flat in places", V(-0.05f, 0, 0.5f), V(0, 0, -1), 1, 1 << 17, false, false, 0.151);
        // A guard: off a mirror's back, whose normals look away, all leaning one way and seen from the other, so that the side they
        // paint shows itself to three quarters of what a flat one would
        map_flat = false; const Material glass = mesh_mat; mesh_mat = lambert(1, 0), mesh_mat.metallic = 1, mesh_mat.roughness = 0.1f, map_amp = 1e-6f, map_tilt = -0.3f;
        cdf = false, sun_rad = 0, lamp_sampled = true, lamp_pos = V(-1.84f, 0, 0.7f), lamp_radius = 0.1f, lamp_glow = 100;
        check("grooves of a mapped normal, a mirror's back", V(0, 0, 0.3f), V(0, 0, -1), 1, 1 << 17);
        mesh_mat = glass, cdf = true, sun_rad = 50, lamp_sampled = map_grooved = false, lamp_pos = LAMP, lamp_radius = lamp_glow = map_tilt = 0;
        // A map so fine that its solutions lie under 1e-4 of their distance apart: all the light of a sheet of 8 waves, off
        // to the side where they turn it to the sun
        const float half = 6e-4f, wave = 1.5e-4f, aside = 0.2f;
        buildSheet(1, 1, -half, half, aside - half, aside + half, [](float, float) { return 1.0f; },
            [](float, float) { return Vector<float, 2>(0.0f, 0.0f); });
        map_amp = 0.15f, map_len = 0, map_freq = 6.2831853f / wave, sun_row = 0, seeds_spread = true;
        {
            const double away = 1 + aside * aside, z = 1 / sqrt(away);
            const V d(0, aside * z, z);
            double fine = 0, mean[3], se[3], sd[3];
            for (int i = 0; i < 4000; i++) {
                const V raw = mappedRaw(V(half * ((i + 0.5f) / 2000 - 1), aside, 1), 1 / z), n = scaled(raw, 1 / sqrtf(dotv(raw, raw)));
                const double c = dotv(d, n), o = sqrt(1 - 2.25 * (1 - c * c)), rs = (1.5 * c - o) / (1.5 * c + o), rp = (c - 1.5 * o) / (c + 1.5 * o);
                fine += (1 - 0.5 * (rs * rs + rp * rp)) * HookScene_env_map_sample_0(scaled(d, 1.5f) + scaled(n, o - 1.5 * c), 0, 0).x / 4000;
            }
            fine *= 0.8 / 3.141592653589793 * 4 * half * half * z * z / away;  // By the sheet's solid angle and the cosine
            sms_sum = sms_sum2 = solve_trials = solve_finds = 0;  // The solver's alone, apart from the sun beside the sheet
            manifold_on = true, runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 14, mean, se, sd);
            const double lit = sms_sum / (1 << 14), error = sqrt(fmax(sms_sum2 / (1 << 14) - lit * lit, 0) / (1 << 14));
            // Of solutions of one chance p, the share its trials bring
            fine *= 1 - pow(1 - double(solve_finds) / fmax(solve_trials, 1), solve_cap);
            const bool ok = fabs(lit - fine) <= 3 * error;
            failed += !ok;
            printf("manifold mapped normal finer than 1e-4 of the distance: SMS %.4e +- %.1e of %.4e%s\n", lit, error, fine, ok ? "" : "  FAILED");
        }
        map_amp = 0, map_len = 0, sun_row = 0, bounces = kept_bounces, seeds_spread = false;
        // 5b3. A solve stops T trials past its first and leaves (1 - p)^(T + 1) of a solution of chance p to the paths that
        // meet its light: all of it together at every p.
        {
            double m[3], se[3], sd[3], pm[3], pse[3], psd[3];
            const auto capped = [&](const char* name, double truth, int paths, V cam = V(0, 0, 0.5f), V dir = V(0, 0, -1), double keeps = 1) {
                const clock_t t0 = clock();
                manifold_on = false, runRay3(cam, dir, 1 << 20, pm, pse, psd);
                solve_draws_max = check_draws_max = checks = checks_kept = solve_trials = solve_finds = 0, sms_sum = sms_sum2 = 0;
                manifold_on = true, runRay3(cam, dir, paths, m, se, sd, 1u << 21);
                const double z = zOf(m[0], se[0], pm[0], pse[0]), p = double(solve_finds) / fmax(solve_trials, 1);
                const bool ok = pm[0] > 0 && z <= 4 && (truth == 0 || fabs(m[0] - truth) <= 4 * se[0])
                    && solve_draws_max <= solve_cap && check_draws_max <= solve_cap
                    && checks_kept <= keeps * checks;
                failed += !ok;
                printf("manifold capped, %s: p %.4f, PT %.5f +- %.5f (sd %.3f), SMS %.5f +- %.5f (sd %.3f, z=%.2f)", name, p,
                    pm[0], pse[0], psd[0], m[0], se[0], sd[0], z);
                if (truth > 0) printf(" of %.5f", truth);
                printf(", %ld of %ld paths' light kept, at most %ld seeds a solve, %ld a check, of %ld [%.1f s]%s\n", checks_kept, checks,
                    solve_draws_max, check_draws_max, solve_cap, double(clock() - t0) / CLOCKS_PER_SEC, ok ? "" : "  FAILED");
                return p;
            };
            struct Wave { const char* name; float slope, turns, thinning; };
            for (const Wave& w : {Wave{"calm sheet", 0.07f, 4, 1}, Wave{"waving sheet", 0.5f, 30, 2}, Wave{"choppy sheet", 0.96f, 60, 5}}) {
                buildSheet(96, 1, -0.6f, 0.6f, -1.0f, 1.0f, [&](float x, float) { return 1 + w.slope / w.turns * cosf(w.turns * x); },
                    [&](float x, float) { return Vector<float, 2>(-w.slope * sinf(w.turns * x), 0); });
                seed_thinning = w.thinning;
                capped(w.name, 0, 1 << 16);
            }
            // The two shares apart: a flat sheet's one solution, of one p
            buildSheet(96, 1, -0.6f, 0.6f, -1.0f, 1.0f, [](float, float) { return 1.0f; }, [](float, float) { return Vector<float, 2>(0, 0); });
            seed_thinning = 10, bounces = 1;
            const double whole = bent(2000), p = capped("flat sheet of rare seeds", whole, 1 << 18);
            const double solved = sms_sum / (1 << 18) / whole, solved_se = sqrt(sms_sum2 / (1 << 18) - pow(sms_sum / (1 << 18), 2)) / 512 / whole,
                due = 1 - pow(1 - p, solve_cap);
            const bool ok = fabs(solved - due) <= 4 * solved_se + 0.01 && due > 0.1 && due < 0.9;
            failed += !ok;
            printf("manifold capped, the solver's share %.4f +- %.4f of %.4f%s\n", solved, solved_se, due, ok ? "" : "  FAILED");
            // Under a wide sun, each at a p by which solves bring most, where a check that misses would count light twice,
            // then at one by which paths do, where one that finds too much would lose it
            sun_w = sun_h = 4, sun_col = 1;
            const std::vector<Shape> floor = scene;
            const auto waves = [&](float slope, float turns, float z = 1, float x = 0, int faces = 96) {
                buildSheet(faces, 1, x - 0.6f, x + 0.6f, -1.0f, 1.0f, [=](float a, float) { return z + slope / turns * cosf(turns * (a - x)); },
                    [=](float a, float) { return Vector<float, 2>(-slope * sinf(turns * (a - x)), 0); });
            };
            for (const float thinning : {1.0f, 24.0f}) {
                seed_thinning = thinning, bounces = kept_bounces;
                // Folds, where the wave focuses on the floor
                waves(0.25f, 8), capped("sheet focused on the floor", 0, 1 << 17);
                waves(0.6f, 8), capped("folded light of a steep sheet", 0, 1 << 17);
                // The sheet beyond a thin receiver, translucent, then of rough glass, that the camera sees from below
                for (const bool glassy : {false, true}) {
                    Material thin = lambert(0, 0);
                    if (glassy) thin = dielectric(1.5f), thin.roughness = 0.6f; else thin.translucent = scaled(ONE, 0.8f);
                    scene = {{V(0, 0, -100), 100, false, thin, 1, false, none}};
                    scene[0].axis = V(0, 0, 1), scene[0].cap = 0.9998f;
                    waves(0.25f, 8), capped(glassy ? "through a rough glass receiver" : "through a translucent receiver", 0, 1 << 17,
                        V(0, 0, -0.5f), V(0, 0, 1), thinning > 1 ? 1 : 0.02);  // Solves bring nearly all: checks miss few
                    // Of faces so small that a step off a solution crosses their edges
                    if (!glassy && thinning == 1) waves(0.25f, 8, 1, 0, 384), capped("through a translucent receiver, fine faces", 0, 1 << 16,
                        V(0, 0, -0.5f), V(0, 0, 1), 0.02);
                }
                // A sheet half diffuse and half clear between the floor and the wave, passed straight on the way to it
                {
                    Material veil = lambert(0.8f, 0);
                    veil.transmission = 0.5f, veil.ior = 1;
                    scene = {{V(0, 0, 100.5f), 100, false, veil, 1, false, none}, {V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
                    scene[0].axis = V(0, 0, -1), scene[0].cap = 0.9998f, refracted_share = true;
                    closure_mats[0] = lambert(0.8f, 0), closure_mats[1] = dielectric(1), closure_weights[0] = closure_weights[1] = 0.5f;
                    closure_count = 2;
                    waves(0.25f, 8), capped("past a half clear sheet", 0, 1 << 17, V(0, 0, 0.3f));
                    seeds_stopped = true, capped("past a half clear sheet no seed passes", 0, 1 << 17, V(0, 0, 0.3f));
                    seeds_stopped = false;
                    closure_count = 0, refracted_share = false;
                }
                // A curved receiver whose rays start well off it, under a steep fine wave, smooth and rough
                scene = {{V(0, 0, -1), 1, false, lambert(0.8f, 0), 1, false, none}};
                shape_lift = 0.02f;
                for (const float rough : {0.0f, 0.1f}) {
                    mesh_mat.roughness = rough;
                    const V from = normv(V(0.3f, 0.1f, 0.6f));
                    waves(0.5f, 40), capped(rough > 0 ? "lifted ball under a rough wave" : "lifted ball under a fine wave", 0, 1 << 17,
                        from, normv(V(0.1f, 0, 0) - from));
                }
                // Solved from the ball itself, not from where its rays set out, a tenth nearer the wave, it is dark
                mesh_mat.roughness = 0, shape_lift = 0.1f;
                waves(0.25f, 8), capped("ball its rays leave by a tenth", 0, 1 << 17, normv(V(0.3f, 0.1f, 0.6f)), normv(V(0.1f, 0, 0) - normv(V(0.3f, 0.1f, 0.6f))));
                shape_lift = 1e-4f;
                // A soft lamp, small and near, by its rim
                scene = {{V(3, 0, -101), 100, false, lambert(0.8f, 0), 1, false, none}};
                const float rad = sun_rad;
                sun_rad = 0, cdf = false, lamp_radius = 0.3f, lamp_glow = 5, lamp_sampled = lamp_soft = true;
                for (const float slope : {0.1f, 0.4f})
                    waves(slope, 12, -0.5f, 3), capped(slope < 0.2f ? "near soft lamp" : "near soft lamp past a steep wave", 0, 1 << 17,
                        V(3, 0, -0.8f), V(0, 0, -1));
                // The wave within the lamp's own sphere
                waves(0.1f, 12, -0.05f, 3), capped("wave within a soft lamp", 0, 1 << 17, V(3, 0, -0.8f), V(0, 0, -1));
                lamp_radius = lamp_glow = 0, lamp_sampled = lamp_soft = false, sun_rad = rad, cdf = true, scene = floor;
            }
            sun_w = 16, sun_h = 8, sun_col = 4;
            seed_thinning = 1, bounces = kept_bounces;
        }
        // 5c. Delta arming: a floor of a smooth specular lobe (IOR 1.5, roughness 0), then of a smooth clear coat, over
        // its diffuse one under the lens and the sun, seen obliquely so its mirror path refracts by the lens toward
        // the sun pixel
        buildSheet(10, 10, -1.5f, 1.5f, -1.5f, 1.5f, [](float x, float y) { return 1.0f - 0.12f * (x * x + y * y); },
            [](float x, float y) { return Vector<float, 2>(-0.24f * x, -0.24f * y); });
        const V glint_dir = normv(V(0.022f, 0.126f, -0.99f)), glint_cam = scaled(glint_dir, 0.5f / glint_dir.z);
        Material glinting = lambert(0.8f, 0);
        glinting.ior = 1.5f, glinting.roughness = 0;
        scene[0].material = glinting;
        check("delta arming, smooth specular floor", glint_cam, glint_dir);
        // Its coat IOR and tint set: the C++ Material has none of Slang's defaults, lambert's leaving them 0
        Material coated = lambert(0.8f, 0);
        coated.coat = 1, coated.coat_roughness = 0, coated.coat_ior = 1.5f, coated.coat_tint = ONE;
        scene[0].material = coated;
        check("delta arming, smooth coat floor", glint_cam, glint_dir);
        // A near-specular coat (roughness 0.01) left to the path tracer as the delta ones
        coated.coat_roughness = 0.01f;
        scene[0].material = coated;
        check("near-specular coat floor (roughness 0.01)", glint_cam, glint_dir);
        // A mixed x: closures, a 0.05 rough (then a smooth) glossy, a metal of albedo 0.9, and a diffuse 0.8, half each,
        // the surface's material their average; SMS takes every closure's lobes but delta ones and the path tracer arms
        // on any non-delta lobe
        closure_mats[1] = lambert(0.8f, 0), closure_weights[0] = closure_weights[1] = 0.5f, closure_count = 2;
        for (const float rough : {0.05f, 0.0f}) {
            closure_mats[0] = Material{scaled(ONE, 0.9f), ZERO, rough, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
            Material averaged = lambert(0.85f, 0);
            averaged.metallic = 0.5f, averaged.roughness = 0.5f * (rough + 1);
            scene[0].material = averaged;
            char name[80];
            snprintf(name, sizeof name, "mixed floor, %g rough glossy + diffuse closures", rough);
            check(name, glint_cam, glint_dir);
        }
        // The mixed floor (0.05 rough) under a binding limit by kind: glossy 0, then diffuse 0; SMS sums only the live
        // kinds' slots of the closures. Glossy 0 leaves PT the diffuse caustic alone, heavy-tailed: PT 2^21, SMS 2^16
        for (const uint32_t limit : {0x1F7DF01Fu, 0x1F7DF7C0u}) {
            closure_mats[0] = Material{scaled(ONE, 0.9f), ZERO, 0.05f, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
            Material averaged = lambert(0.85f, 0);
            averaged.metallic = 0.5f, averaged.roughness = 0.525f;
            scene[0].material = averaged;
            fkBounceLimits = limit;
            if (limit == 0x1F7DF7C0u) {
                check("mixed floor, diffuse limit 0", glint_cam, glint_dir);
                continue;
            }
            double pm[3], pse[3], psd[3], sm[3], sse[3], ssd[3];
            manifold_on = false; runRay3(glint_cam, glint_dir, 1 << 21, pm, pse, psd, 1u << 24);
            manifold_on = true; runRay3(glint_cam, glint_dir, 1 << 16, sm, sse, ssd, 3u << 23);
            const double z = zOf(sm[0], sse[0], pm[0], pse[0]);
            const bool ok = pm[0] > 0 && z <= 3;
            failed += !ok;
            printf("manifold mixed floor, glossy limit 0: PT %.5f +- %.5f (sd %.3f), SMS %.5f +- %.5f (sd %.3f, z=%.2f)%s\n",
                pm[0], pse[0], psd[0], sm[0], sse[0], ssd[0], z, ok ? "" : "  FAILED");
        }
        fkBounceLimits = 0x1F7DF7DFu;
        closure_count = 0;
        scene[0].material = lambert(0.8f, 0);
        // An axis-aligned box of flat faces, wound outward, each face split along its (lo, lo) - (hi, hi) diagonal
        auto buildBox = [](V lo, V hi) {
            mesh.clear(); mesh_lo = lo - V(1e-4f, 1e-4f, 1e-4f); mesh_hi = hi + V(1e-4f, 1e-4f, 1e-4f);
            for (int a = 0; a < 3; a++) for (int s = 0; s < 2; s++) {
                const int b = (a + 1) % 3, c = (a + 2) % 3;
                auto corner = [&](int u, int v) { V p; p[a] = s ? hi[a] : lo[a], p[b] = u ? hi[b] : lo[b], p[c] = v ? hi[c] : lo[c]; return p; };
                V n = ZERO; n[a] = s ? 1.0f : -1.0f;
                const V p00 = corner(0, 0), p10 = corner(1, 0), p11 = corner(1, 1), p01 = corner(0, 1);
                // (p10 - p00) x (p11 - p00) along +a
                if (s) mesh.push_back({{p00, p10, p11}, {n, n, n}}), mesh.push_back({{p00, p11, p01}, {n, n, n}});
                else mesh.push_back({{p00, p11, p10}, {n, n, n}}), mesh.push_back({{p00, p01, p11}, {n, n, n}});
            }
        };
        // 5d. Light facing away: the harness has no one-sided area emitter (its light tree holds the point lamp alone,
        // which no path meets), so the sun pixel behind the receiver's face: a diffuse ball's side facing +x under a
        // sun toward -x (row 1, column 0), lit by way of a mirror slab at x = 1.5 alone
        buildBox(V(1.5f, -1, 0.2f), V(1.55f, 1, 3.2f));
        mesh_mat = Material{ONE, ZERO, 0, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
        scene = {{ZERO, 0.5f, false, lambert(0.8f, 0), 1, false, none}};
        sun_row = 1, sun_col = 0;
        check("light facing away past a mirror", V(1.2f, 0, 0), V(-1, 0, 0));
        // The mirror rough (glossy metal, roughness 0.1, gold-tinted): glossy SMS of a reflecting caster, by channel
        mesh_mat.roughness = 0.1f, mesh_mat.albedo = V(1.0f, 0.78f, 0.34f);
        check("light facing away past a rough gold mirror", V(1.2f, 0, 0), V(-1, 0, 0), 3);
        mesh_mat.roughness = 0, mesh_mat.albedo = ONE;
        // 5e. An unmapped world: a constant sky 0.5 of no distribution past a glass ball (coarser than 4's, for time),
        // which SMS cannot sample and the path tracer keeps
        mesh_mat = dielectric(1.5f);
        buildBall(V(0, 0, 1), 0.5f, 12, 24);
        scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
        sun_rad = 0, cdf = false, sky = 0.5f, sun_row = 0, sun_col = 4;
        check("unmapped sky past a glass ball", ball_cam, ball_dir);
        sun_rad = 50, cdf = true, sky = 0;
        // 5f. The glass ball at low bounce limits: at 1 its chain of 2 cut short, the caustic dark (both exactly 0
        // allowed there alone); at 2 and 3 lit
        for (const uint32_t most : {1u, 2u, 3u}) {
            bounces = most;
            char name[64];
            snprintf(name, sizeof name, "glass ball, %u bounces", most);
            check(name, ball_cam, ball_dir, 1, 1 << 14, most == 1);
        }
        bounces = 8;
        // 5g. An axis-aligned glass box, normals exactly +-x, +-y, +-z: the sun near overhead through its top and
        // bottom; low from +y (row 3, column 4) through its sides and bottom, and from +x (column 8)
        buildBox(V(-0.3f, -0.4f, 0.6f), V(0.5f, 0.4f, 1.0f));
        check("axis-aligned box, sun overhead", V(0, 0, 0.5f), V(0, 0, -1));
        buildBox(V(-0.3f, -0.4f, 0.1f), V(0.5f, 0.4f, 0.7f));
        sun_row = 3, sun_col = 4;
        check("axis-aligned box, sun from +y", V(0.1f, -0.8f, 0.3f), V(0, 0, -1));
        sun_col = 8;
        check("axis-aligned box, sun from +x", V(-0.7f, 0.05f, 0.3f), V(0, 0, -1));
        sun_row = 0, sun_col = 4;
        // The point lamp exactly overhead, light along -z through faces of normal +-z: no path meets a point lamp, so
        // against the slab's paraxial irradiance on its axis, (0.8 / PI) T^2 I / (a + t / n + c)^2
        {
            buildBox(V(-0.3f, -0.4f, 0.6f), V(0.5f, 0.4f, 1.0f));
            bounces = 3, cdf = false, sun_rad = 0, sun = true, sun_pos = V(0, 0, 5), sun_intensity = 10;
            const double truth = 0.8 / 3.141592653589793 * 0.96 * 0.96 * 10 / pow(4 + 0.4 / 1.5 + 0.6, 2);
            double m[3], se[3], sd[3];
            manifold_on = true; runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 15, m, se, sd, 1u << 20);
            const bool ok = fabs(m[0] - truth) <= fmax(3 * se[0], 1e-3 * truth);
            failed += !ok;
            printf("manifold axis-aligned box, lamp overhead: analytic %.5f, SMS %.5f +- %.5f%s\n", truth, m[0], se[0],
                ok ? "" : "  FAILED");
            sun = false, sun_pos = SUN, sun_intensity = 1e8f, cdf = true, sun_rad = 50, bounces = 8;
        }
        // 5h. ReSTIR: SMS added unresampled as glow with sums off. The glass ball under the sun: the resampled f * W
        // plus the glow, of seeds of its own, as the summed colour; the offered colour plus the glow, of the same
        // seeds, the summed colour within 1e-3; each kept path replayed onto its own domain, the same f
        {
            const clock_t t0 = clock();
            buildBall(V(0, 0, 1), 0.5f, 12, 24);
            double tm[3], tse[3], tsd[3], rm[3], rse[3], rsd[3], om[3], ose[3], osd[3];
            int replayed = 0, differ = 0;
            manifold_on = true;
            runRay3(ball_cam, ball_dir, 1 << 14, tm, tse, tsd, 1u << 20, 0);
            runRay3(ball_cam, ball_dir, 1 << 14, rm, rse, rsd, 1u << 22, 1, &replayed, &differ);
            runRay3(ball_cam, ball_dir, 1 << 14, om, ose, osd, 1u << 20, 2);
            const double z = zOf(rm[0], rse[0], tm[0], tse[0]);
            const bool ok = tm[0] > 0 && z <= 3 && fabs(om[0] - tm[0]) <= 1e-3 * tm[0] && replayed > 0 && differ == 0;
            failed += !ok;
            printf("manifold ReSTIR glass ball: summed %.5f +- %.5f, resampled + glow %.5f +- %.5f (z=%.2f), offered + "
                "glow %.5f, %d replayed, %d differ [%.1f s]%s\n", tm[0], tse[0], rm[0], rse[0], z, om[0], replayed, differ,
                double(clock() - t0) / CLOCKS_PER_SEC, ok ? "" : "  FAILED");
        }
        // 5h2. The glass ball in a homogeneous fog (scatter 0.08, extinction 0.1, the medium_caustic scene's) bounded by
        // a clear sphere of radius 4 about it, the camera and the ball's inside in it: every segment of the chain
        // attenuated
        {
            const Medium haze = {scaled(ONE, 0.08f), scaled(ONE, 0.1f), 0};
            buildBall(V(0, 0, 1), 0.5f, 12, 24);
            scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none},
                {V(0, 0, 1), 4, false, dielectric(1.0f), 1, true, haze}};
            camera_fog = haze;
            own_faces = 0;
            check("glass ball in fog", ball_cam, ball_dir);
            failed += own_faces > 0;
            printf("  %ld of its chains' rays met the face they leave again%s\n", own_faces, own_faces > 0 ? "  FAILED" : "");
            camera_fog = none;
            scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
        }
        // 5h3. Against the exact light a floor point gets from the glowing triangle past flat glass faces, by quadrature over
        // its cosine weighted directions, the bounces for that one chain: a block whose top glows, the chain ending on a
        // caster; then a pane, a face looking down and one looking up, with a veil half clear or half covering inside it
        {
            sun_rad = 0, cdf = false;
            const V x(0.05f, 0.03f, 0), under(0.05f, 0.03f, 0.04f), down(0, 0, -1), up(0, 0, 1);
            auto exact = [&](std::initializer_list<double> faces, bool tinted = false) {
                const V *q = mesh[mesh_light].p;
                double sum = 0;
                const int n = 2048;
                for (int i = 0; i < n; i++) for (int j = 0; j < n; j++) {
                    double s = sqrt((i + 0.5) / n), c = sqrt(1 - s * s), z = 0, r = 0, T = 1, in = 1, out = 1.5;
                    const double a = 6.283185307179586 * (j + 0.5) / n;
                    for (const double face : faces) {
                        const double st = s * in / out, ct = sqrt(1 - st * st), rs = (in * c - out * ct) / (in * c + out * ct),
                            rp = (out * c - in * ct) / (out * c + in * ct);
                        if (tinted) T *= sqrt(exp(-(face - z) / c) * (in > out ? 0.5 : 1));  // Either face by its colour's root
                        r += (face - z) * s / c, z = face, T *= 1 - 0.5 * (rs * rs + rp * rp), s = st, c = ct, std::swap(in, out);
                    }
                    r += (q[0].z - z) * s / c;
                    const double px = x.x + r * cos(a), py = x.y + r * sin(a);
                    auto side = [&](int k) { const V &g = q[k], &h = q[(k + 1) % 3]; return (h.x - g.x) * (py - g.y) - (h.y - g.y) * (px - g.x) > 0; };
                    if (side(0) == side(1) && side(1) == side(2)) sum += T;
                }
                return 0.8 * 5 * sum / n / n;
            };
            buildBox(V(-1, -1, 1), V(1, 1, 1.5f));
            mesh_light = 0;
            while (mesh[mesh_light].n[0].z < 0.5f) mesh_light++;
            bounces = 1;
            check("glowing glass block, its top by its bottom", under, down, 1, 1 << 14, false, false, exact({1}));
            buildSheet(1, 1, -4, 4, -4, 4, [](float, float) { return 1.0f; }, [](float, float) { return Vector<float, 2>(0, 0); });
            for (int k = 0; k < 2; k++) {
                mesh.push_back({{mesh[k].p[0] + up, mesh[k].p[1] + up, mesh[k].p[2] + up}, {up, up, up}});
                mesh[k] = {{mesh[k].p[0], mesh[k].p[2], mesh[k].p[1]}, {down, down, down}};
            }
            mesh_light = mesh.size(), mesh_hi.z = 3.001f;
            mesh.push_back({{V(-0.6f, -0.5f, 3), V(0.7f, -0.4f, 3), V(0.1f, 0.8f, 3)}, {up, up, up}});
            bounces = 2;
            Material veil = lambert(1, 0);
            for (const bool clears : {true, false}) {
                veil.transmission = clears ? 0.5f : 0, refracted_share = clears;
                scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none},
                    {V(0, 0, 101.5f), 100, false, veil, clears ? 1 : 0.5f, false, none}};
                check(clears ? "half clear veil in a pane" : "half covering veil in a pane", under, down, 1, 1 << 14, false, false,
                    0.5 * exact({1, 2}));
            }
            // The light in no leaf of the tree, which no solve draws: its paths' alone
            scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
            tree_empty = true;
            check("light no tree holds past a pane", under, down, 1, 1 << 17, false, false, exact({1, 2}));
            tree_empty = false;
            // The pane coloured by each ray's length to it and by its side, as glass reading Ray Length and Backfacing
            scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
            mesh_tinted = true;
            check("pane coloured by the ray's length and side", under, down, 1, 1 << 14, false, false, exact({1, 2}, true));
            mesh_tinted = false;
            // 20 clear layers between the pane's faces
            for (int k = 0; k < 20; k++) scene.push_back({V(0, 0, 101.1f + 0.04f * k), 100, false, dielectric(1), 1, false, none});
            {
                double m[3], se[3], sd[3];
                manifold_on = true, runRay3(under, down, 1 << 14, m, se, sd, 1u << 20);
                const double truth = exact({1, 2});
                const bool ok = fabs(m[0] - truth) <= 3 * se[0];
                failed += !ok;
                printf("manifold 20 clear layers in a pane: SMS %.5f +- %.5f of %.5f%s\n", m[0], se[0], truth, ok ? "" : "  FAILED");
            }
            scene.resize(1);
            // A black card shadow rays pass between the pane and the light, which a path's ray meets: no light
            scene.push_back({V(0, 0, 102.5f), 100, false, lambert(0, 0), 1, false, none});
            scene[1].unshadowed = true;
            check("card hidden from shadow rays past a pane", under, down, 1, 1 << 14, true);
            scene.resize(1);
            // A layer between the pane's faces, clear to rays longer than 0.1, as every one that comes to it
            scene.push_back({V(0, 0, 101.5f), 100, false, lambert(0, 0), 1, false, none});
            scene[1].opens = 0.1f;
            check("layer clear by the ray's length in a pane", under, down, 1, 1 << 14, false, false, exact({1, 2}));
            scene.resize(1);
            // One mesh of two glasses, a water sheet waving, of IOR 1.2 on one side and 1.5 on the other: against the path
            // tracer alone, no closed form
            buildSheet(16, 4, -1.6f, 1.6f, -1.6f, 1.6f, [](float a, float b) { return 1 + 0.06f * cosf(5 * a + 0.4f) * cosf(3 * b); },
                [](float a, float b) { return Vector<float, 2>(-0.3f * sinf(5 * a + 0.4f) * cosf(3 * b), -0.18f * cosf(5 * a + 0.4f) * sinf(3 * b)); });
            mesh_light = mesh.size(), mesh_hi.z = 3.001f;
            mesh.push_back({{V(-0.6f, -0.5f, 3), V(0.7f, -0.4f, 3), V(0.1f, 0.8f, 3)}, {up, up, up}});
            bounces = 1, mesh_halved = true;
            check("one mesh of two glasses", under, down, 1, 1 << 16);
            mesh_halved = false;
            // A clear pane through a sphere lamp of radius 0.4 above its middle: the lamp's light from within, sent out
            // through the pane, beside what its lower cap sends straight down
            buildSheet(4, 2, -1, 7, -4, 4, [](float, float) { return 0.1f; }, [](float, float) { return Vector<float, 2>(0, 0); });
            mesh_light = 0xFFFFFFFFu, mesh_mat = dielectric(1.5f), scene = {{V(3, 0, -101), 100, false, lambert(0.8f, 0), 1, false, none}};
            sun_rad = 0, cdf = false, lamp_radius = 0.4f, lamp_glow = 1, lamp_sampled = true, bounces = 4;
            check("pane through a sphere lamp", V(3, 0, -0.5f), V(0, 0, -1), 1, 1 << 16);
            // Of a pane of two faces that ends under the lamp, is cut by it, reaches past its middle, or lies within it
            struct Cut { const char* name; float low, high; };
            for (const Cut& c : {Cut{"pane under a sphere lamp", -0.75f, -0.45f}, Cut{"pane cut by a sphere lamp", -0.6f, -0.2f},
                Cut{"pane cut deep by a sphere lamp", -0.6f, 0.1f}, Cut{"pane within a sphere lamp", -0.2f, 0.2f}}) {
                buildBox(V(1.7f, -1.3f, c.low), V(4.2f, 1.2f, c.high));
                check(c.name, V(3, 0, -0.9f), V(0, 0, -1), 1, 1 << 18);
            }
            lamp_radius = lamp_glow = 0, lamp_sampled = false;
            refracted_share = false, mesh_light = 0xFFFFFFFFu, sun_rad = 50, cdf = true, bounces = 8;
            scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
        }
        // 5i. Contact caustics: x 1e-3 below a flat glass sheet at the origin, 1e-2 and 0.5 below it at (1000, 1000, 0)
        // (|p| ~ 1.4e3, a float's ulp 6e-5 to 1.2e-4 there: a 1e-3 gap is 8-16 ulps, its directions quantized by ~10%
        // in PT and SMS alike); the sun overhead. With the seeds SMS drew per path, its trials included, and the share
        // of SMS paths lit
        auto seeds = [] {
            printf("  %.2f seeds drawn per SMS path (most %ld), %.4f of SMS paths lit\n", double(caster_draws) / (1 << 14),
                caster_draws_max, double(sms_lit) / (1 << 14));
        };
        auto contact = [&](const char* name, V at, float gap, bool measured = false) {
            buildSheet(4, 4, at.x - 1, at.x + 1, at.y - 1, at.y + 1, [gap](float, float) { return gap; },
                [](float, float) { return Vector<float, 2>(0, 0); });
            scene = {{V(at.x, at.y, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
            caster_draws = caster_draws_max = sms_lit = 0;
            check(name, V(at.x, at.y, 0.5f * fminf(gap, 1e-3f)), V(0, 0, -1), 1, 1 << 14, false, measured);
            seeds();
        };
        sun_row = 0, sun_col = 4, mesh_mat = dielectric(1.5f);
        contact("contact 1e-3 below a sheet at the origin", ZERO, 1e-3f);
        contact("contact 1e-2 below a sheet at |p| 1.4e3", V(1000, 1000, 0), 1e-2f);
        // A tinted sheet that hardly parts light, under a tinted clear one and a coloured sun: its three colours are those
        // of the same sheet of one index
        mesh_mat.albedo = V(0.9f, 0.6f, 0.3f), sun_tint = V(0.4f, 1, 2), occluder_rule = manifold_on = true;
        buildSheet(4, 4, -4, 4, -4, 4, [](float, float) { return 0.5f; }, [](float, float) { return Vector<float, 2>(0, 0); });
        scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}, {ZERO, 3, false, dielectric(1), 1, false, none}};
        scene[1].material.albedo = V(0.9f, 0.5f, 0.2f);
        {
            double one[3], one_se[3], many[3], many_se[3], sd[3];
            runRay3(V(0, 0, 0.3f), V(0, 0, -1), 1 << 18, one, one_se, sd, 1u << 20);
            mesh_mat.dispersion = 1e-3f;
            runRay3(V(0, 0, 0.3f), V(0, 0, -1), 1 << 20, many, many_se, sd, 1u << 21);
            bool ok = true;
            for (int c = 0; c < 3; c++) ok &= one[c] > 0 && fabs(many[c] - one[c]) <= 3 * hypot(one_se[c], many_se[c]);
            failed += !ok;
            printf("manifold tinted sheet parting light: %.5f %.5f %.5f +- %.5f %.5f %.5f of %.5f %.5f %.5f%s\n", many[0], many[1],
                many[2], many_se[0], many_se[1], many_se[2], one[0], one[1], one[2], ok ? "" : "  FAILED");
        }
        mesh_mat = dielectric(1.5f), sun_tint = ONE, occluder_rule = false;
        contact("0.5 below a sheet at |p| 1.4e3", V(1000, 1000, 0), 0.5f);
        // One in 128 of its seeds left, the sheet passes the light it did: each solution found so much rarer counts so
        // much more. Its trials end where no seed finds the first one's solution again
        {
            double am[3], ase[3], asd[3], bm[3], bse[3], bsd[3];
            runRay3(V(1000, 1000, 5e-4f), V(0, 0, -1), 1 << 14, am, ase, asd, 1u << 20);
            seed_thinning = 128;
            runRay3(V(1000, 1000, 5e-4f), V(0, 0, -1), 1 << 20, bm, bse, bsd, 1u << 21);
            seed_thinning = 1, seeds_once = true, caster_draws = caster_draws_max = sms_lit = 0;
            const double z = zOf(am[0], ase[0], bm[0], bse[0]);
            double lost[3], lse[3], lsd[3];
            runRay3(V(1000, 1000, 5e-4f), V(0, 0, -1), 1 << 14, lost, lse, lsd, 1u << 20);
            seeds_once = false;
            const bool ok = am[0] > 0 && z <= 3 && bse[0] < 0.15 * am[0] && sms_lit > 1000, ends = caster_draws_max < 1 << 20;
            failed += !ok + !ends;
            printf("manifold seeds thinned to 1 / 128: %.5f +- %.5f of %.5f (z=%.2f)%s\n", bm[0], bse[0], am[0], z,
                ok ? "" : "  FAILED");
            printf("manifold solutions never found again: most trials of a path %ld%s\n", caster_draws_max,
                ends ? "" : "  FAILED");
            seeds();
        }
        // The float32 geometry limit: 1e-3 below it there, 8-16 ulps, measured alone
        contact("float32 geometry limit, contact 1e-3 below a sheet at |p| 1.4e3", V(1000, 1000, 0), 1e-3f, true);
        // 5j. A chain of 2 with d2 >> d1: x 1e-3 below a glass slab 1 thick (its faces' diagonals clear of x's
        // solutions), the sun overhead
        buildBox(V(-1.7f, -2, 1e-3f), V(2.3f, 2, 1.001f));
        scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
        caster_draws = caster_draws_max = sms_lit = 0;
        check("chain of 2, d1 1e-3 under a slab 1 thick", V(0, 0, 5e-4f), V(0, 0, -1));
        seeds();
        // Energy: the sky past a clear slab 1 thick onto a white floor 0.5 below it, two casters, the path tracer's
        // alone: SMS on renders it as off does, path for path
        {
            buildBox(V(-1.7f, -2, 0.5f), V(2.3f, 2, 1.5f));
            scene = {{V(0, 0, -100), 100, false, lambert(1, 0), 1, false, none}};
            double e_se, e_sd, o_se, o_sd;
            manifold_on = false; const double e_off = runRay(V(0, 0, 0.25f), V(0, 0, -1), 1 << 14, e_se, e_sd);
            manifold_on = true; const double e_on = runRay(V(0, 0, 0.25f), V(0, 0, -1), 1 << 14, o_se, o_sd);
            const bool ok = e_off > 0 && e_on == e_off && o_sd == e_sd;
            failed += !ok;
            printf("manifold sky past a clear slab onto a white floor: off %.5f (sd %.3f), SMS on %.5f (sd %.3f)%s\n",
                e_off, e_sd, e_on, o_sd, ok ? "" : "  FAILED");
        }
        // 5k. G3 SMS fixes: (a) zero-radius lamp through mapped-normal casters, (b) huge sun sphere cone sampling,
        // (c) skipping pass-1 HDRI SMS at volume vertices when fog_sky is false
        {
            // (a) Zero-radius point lamp through a mapped-normal slab (analytic paraxial) and waving bumped sheet
            buildBox(V(-0.3f, -0.4f, 0.6f), V(0.5f, 0.4f, 1.0f));
            scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
            bounces = 3, cdf = false, sun_rad = 0, sun = true, sun_pos = V(0, 0, 5), sun_intensity = 10;
            map_amp = 1e-6f, map_freq = 0;
            const double truth = 0.8 / 3.141592653589793 * 0.96 * 0.96 * 10 / pow(4 + 0.4 / 1.5 + 0.6, 2);
            double m[3], se[3], sd[3];
            manifold_on = true; runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 14, m, se, sd, 1u << 20);
            bool ok = fabs(m[0] - truth) <= fmax(3 * se[0], 1e-3 * truth);
            failed += !ok;
            printf("manifold mapped slab, zero-radius lamp: analytic %.5f, SMS %.5f +- %.5f%s\n", truth, m[0], se[0], ok ? "" : "  FAILED");
            buildSheet(4, 4, -2, 2, -2, 2, [](float, float) { return 1.0f; }, [](float, float) { return Vector<float, 2>(0, 0); });
            map_amp = 0.15f, map_freq = 8.0f, bounces = 1, caster_draws_max = 0;
            runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 12, m, se, sd, 1u << 20);
            ok = m[0] > 0.03 && m[0] < 0.06 && caster_draws_max < 2000;
            failed += !ok;
            printf("manifold bumped sheet, zero-radius lamp: SMS %.5f +- %.5f, max seeds %ld%s\n", m[0], se[0], caster_draws_max, ok ? "" : "  FAILED");
            sun = false, sun_pos = SUN, sun_intensity = 1e8f, map_amp = map_freq = 0;
            // (b) Huge sun sphere (R >= MANIFOLD_SUN at z = 1e9) through 1-face sheet, 2-face slab, bumped sheet
            const float sr = 4.59e6f, ssin = sr / 1e9f;
            lamp_pos = V(0, 0, 1e9f), lamp_radius = sr, lamp_glow = 1.0f / (3.14159265f * ssin * ssin), lamp_sampled = true;
            bounces = 1, caster_draws = sms_lit = 0;
            const double sun1 = 0.8 / 3.141592653589793 * 0.96 / 2.25;
            runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 14, m, se, sd, 1u << 20);
            ok = fabs(m[0] - sun1) <= fmax(3 * se[0], 2e-3 * sun1) && sms_lit > 8000;
            failed += !ok;
            printf("manifold huge sun sphere, 1-face sheet: analytic %.5f, SMS %.5f +- %.5f, lit %ld%s\n", sun1, m[0], se[0], sms_lit, ok ? "" : "  FAILED");
            buildBox(V(-6, -6, 0.6f), V(6, 6, 1.0f));
            bounces = 2, sms_lit = 0;
            const double sun2 = 0.8 / 3.141592653589793 * 0.96 * 0.96;
            runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 14, m, se, sd, 1u << 20);
            ok = fabs(m[0] - sun2) <= fmax(3 * se[0], 2e-3 * sun2) && sms_lit > 8000;
            failed += !ok;
            printf("manifold huge sun sphere, 2-face slab: analytic %.5f, SMS %.5f +- %.5f, lit %ld%s\n", sun2, m[0], se[0], sms_lit, ok ? "" : "  FAILED");
            buildSheet(16, 4, -2, 2, -2, 2, [](float, float) { return 1.0f; }, [](float, float) { return Vector<float, 2>(0, 0); });
            map_amp = 0.15f, map_freq = 8.0f, bounces = 1, sms_lit = 0;
            const float wsr = 1e8f, wsin = wsr / 1e9f;
            lamp_radius = wsr, lamp_glow = 1.0f / (3.14159265f * wsin * wsin);
            double pm[3], pse[3], psd[3];
            manifold_on = false; runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 16, pm, pse, psd, 1u << 20);
            manifold_on = true; runRay3(V(0, 0, 0.5f), V(0, 0, -1), 1 << 14, m, se, sd, 1u << 21);
            const double zb = zOf(m[0], se[0], pm[0], pse[0]);
            ok = m[0] > 0.05 && zb <= 3 && sms_lit > 8000;
            failed += !ok;
            printf("manifold huge sun sphere, bumped sheet: PT %.5f +- %.5f, SMS %.5f +- %.5f (z=%.2f), lit %ld%s\n", pm[0], pse[0], m[0], se[0], zb, sms_lit, ok ? "" : "  FAILED");
            lamp_pos = LAMP, lamp_radius = lamp_glow = 0, lamp_sampled = false, map_amp = map_freq = 0;
            // (c) Volume vertex skips pass-1 HDRI SMS when fog_sky is false and preserves sky escape energy
            const Medium haze = {scaled(ONE, 0.5f), scaled(ONE, 0.5f), 0};
            buildSheet(4, 4, -4, 4, -4, 4, [](float, float) { return 1.0f; }, [](float, float) { return Vector<float, 2>(0, 0); });
            scene = {{V(0, 0, 0), 4, false, dielectric(1.0f), 1, true, haze}};
            camera_fog = haze, cdf = true, sun_rad = 50, sky = 0, fog_sky = false, bounces = 2;
            for (const float rough : {0.0f, 0.05f}) {
                mesh_mat.roughness = rough;
                double f_off, f_on, o_se2, e_se2, o_sd2, e_sd2;
                manifold_on = false; f_off = runRay(V(0, 0, 0.2f), V(0, 0, -1), 1 << 13, e_se2, e_sd2);
                caster_draws = 0, manifold_on = true; f_on = runRay(V(0, 0, 0.2f), V(0, 0, -1), 1 << 13, o_se2, o_sd2);
                ok = f_off > 0 && f_on == f_off && caster_draws == 0;
                failed += !ok;
                printf("manifold fog_sky=false rough %.2f skips HDRI SMS: off %.5f, on %.5f, draws %ld%s\n", rough, f_off, f_on, caster_draws, ok ? "" : "  FAILED");
            }
            mesh_mat.roughness = 0, camera_fog = none, fog_sky = true, bounces = 8;
            scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}};
        }
        thinGlass(failed);
        pointCaustics(failed);
        // A clear ball of 320 faces with the round ball's normals gives each ray that meets it, by its outline too, all of
        // an even sky, but for what circles within past a path's last vertex
        {
            const float kept = sun_rad;
            buildBall(ZERO, 1, 11, 16);
            scene = {}, sun_rad = 0, sky = 1, cdf = false, manifold_on = false, bounces = 1024;
            for (const float rough : {0.0f, 0.3f}) for (const bool rim : {false, true}) {
                mesh_mat = dielectric(1.5f), mesh_mat.roughness = rough;
                double sum = 0, squares = 0;
                int met = 0;
                for (int i = 0; i < 1 << 18; i++) {
                    const Random u = pcg(hash(5 * i + 1)), v = pcg(u.state), w = pcg(v.state), q = pcg(w.state);
                    const float z = 1 - 2 * u.value, r = sqrtf(1 - z * z), phi = 6.2831853f * v.value, far = rim ? 0.96f + 0.04f * w.value : sqrtf(w.value);
                    const V out(r * cosf(phi), r * sinf(phi), z), t = normv(crossv(fabsf(z) < 0.9f ? V(0, 0, 1) : V(1, 0, 0), out)), b = crossv(out, t);
                    const V from = scaled(out, 3) + scaled(t, far * cosf(6.2831853f * q.value)) + scaled(b, far * sinf(6.2831853f * q.value)), dir = scaled(out, -1);
                    const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dir}, true, 1e30f, true, NO_HIT, true);
                    if (hit.instance_index == 0xFFFFFFFFu) continue;
                    Reservoir path = {};
                    path.seed = hash(5 * i + 2);
                    Selection sel = {};
                    sel.sums = true;
                    walk_hook(Domain{from, from + scaled(dir, hit.distance), hit}, path, false, 1, &sel);
                    met++, sum += sel.color[0], squares += double(sel.color[0]) * sel.color[0];
                }
                const double mean = sum / met, error = sqrt(fmax(squares / met - mean * mean, 0) / met);
                const bool ok = met > 10000 && fabs(mean - 1) < 4 * error + 0.002;
                failed += !ok;
                printf("clear ball of 320 smoothed faces, roughness %.1f, %s: %.5f +- %.5f of 1, %d rays%s\n", rough, rim ? "its outline" : "all of it", mean,
                    error, met, ok ? "" : "  FAILED");
            }
            sun_rad = kept, cdf = true;
        }
        mesh_mat.dispersion = 0;
        bounces = 2;
        mesh.clear(); manifold_on = false; sun_rad = 0; sun_pos = SUN; sun_intensity = 1e8f;
    }
    {
        // A path moves to another pixel only where it moves back: of two pixels seeing a ball at 1 and at 1.4 through a
        // fog of 1, constant or varying by its key, under a lamp, a sky and an emitting ball, each kept path, whatever it
        // ends at, replays onto its own pixel to its own f, and each pixel's mean stays the same with the other's paths
        // moved in by restir_spatial's pairwise weights, their confidences 1, both of the same seeds for less noise
        const auto view = [&](int k) { scene = {{V(0, 0, -3), k ? 1.6f : 2.0f, false, lambert(0.8f, 0), 1, false, none},
            {V(1, 0, 0), 0.5f, false, lambert(0, 2), 1, false, none}}; };
        bounces = 2, sky = 0.02f, sun = true, sun_pos = V(-3, 0, 0), sun_intensity = 20, seen = summing = false;
        camera_fog = {ONE, ONE};
        for (const bool varies : {false, true}) {
            std::vector<std::pair<Domain, Reservoir>> paths[2];
            varying = varies;
            for (const int k : {0, 1}) view(k), keeping = &paths[k], furnace("  through fog", ZERO, V(0, 0, -1), 0,
                NAN, failed);
            keeping = nullptr;
            for (const int k : {0, 1}) {
                int ends[5] = {}, bad = 0; double off = 0, off2 = 0;
                const size_t n = paths[k].size();
                for (size_t i = 0; i < n; i++) {
                    const auto& [dom, r] = paths[k][i];
                    const auto& [other, y] = paths[1 - k][i];
                    Selection sel = {};
                    view(1 - k); const float there = r.w > 0 ? walk_hook(other, r, true, 1, &sel).f[0] : 0;
                    view(k); const float here = y.w > 0 ? walk_hook(dom, y, true, 1, &sel).f[0] : 0;
                    if (r.w > 0) ends[r.path >> 12 & 7]++, bad += !(fabsf(walk_hook(dom, r, true, 1, &sel).f[0] - r.f[0])
                        <= 1e-3f * r.f[0]);
                    const double moved = (r.w > 0 ? r.w * r.f[0] * (r.f[0] / (r.f[0] + there) - 1) : 0)
                        + (here > 0 ? y.w * here * y.f[0] / (y.f[0] + here) : 0);
                    off += moved / n, off2 += moved * moved / n;
                }
                const double se = sqrt((off2 - off * off) / n);
                const bool wrong = bad > 0 || !(fabs(off) < 4 * se) || !ends[0] || !ends[1] || !ends[4];
                failed += wrong;
                printf("moved between pixels, %s fog: %d of %zu differ on their own, ends %d %d %d %d %d, mean off by %.5f "
                    "+- %.5f%s\n", varies ? "varying" : "constant", bad, n, ends[0], ends[1], ends[2], ends[3], ends[4],
                    off, se, wrong ? "  FAILED" : "");
            }
        }
        scaledReconnection(failed);
    }
    {
        // A soft lamp of radius 0.3 within 2 white mean free paths, seen whole from afar: as bright as a walk apart from
        // FlexKernels returned it, 0.5455 +- 0.0004, its disk facing the camera and past that where the light last
        // scattered, its light samples counting whichever side of the arriving ray they lie on
        camera_fog = none, sun = varying = resampled = seen = false, cdf = summing = true, sky = 0;
        lamp_soft = lamp_sampled = true, bounces = 30, furnace_channel = 0, lamp_radius = 0.3f, lamp_glow = 1 / 0.09f;
        Material clear = dielectric(1);
        scene = {{LAMP, 1, false, clear, 1, true, fog}};
        furnace("soft lamp within a volume", LAMP + V(0, 0, 100), LAMP, 0.01f, 0.5455, failed);
        // A translucent face whose plane cuts a lamp of radius 0.5, 1 away along it, 0.1 below its centre: a sphere's
        // light and a soft lamp's from both sides of the face, by bounces alone, by light samples too, and by them
        // alone past the last bounce. The lamp fills a cone of cosine cos_max about its centre:
        // L = 0.5 / PI * glow * integral |n.l| dl
        // Alike with a clear ball about the lamp, whose faces its rays pass straight
        Material leaf = lambert(0.5f, 0);
        leaf.translucent = scaled(ONE, 0.5f);
        lamp_radius = 0.5f, lamp_glow = 10;
        for (const bool past : {false, true}) for (const bool soft : {false, true}) {
            scene = {{V(2, 0, -1000.1f), 1000, false, leaf, 1, false, none}};
            if (past) scene.push_back({LAMP, 0.6f, false, clear, 1, false, none});
            const double d2 = 1.01, cos_max = soft ? sqrt(d2 / (d2 + 0.25)) : sqrt(1 - 0.25 / d2);
            double due = 0;
            for (int i = 0; i < 1000; i++) for (int j = 0; j < 1000; j++) {
                const double c = 1 - (i + 0.5) / 1000 * (1 - cos_max), phi = 2 * M_PI * (j + 0.5) / 1000;
                due += fabs(c * 0.1 + sqrt(1 - c * c) * cos(phi)) / sqrt(d2) * (1 - cos_max) * 1e-6 * lamp_glow;
            }
            lamp_soft = soft;
            const std::string lamp = std::string(soft ? "soft lamp cut by a face" : "lamp cut by a face")
                + (past ? ", past a clear ball" : "");
            bounces = 1, lamp_sampled = false;
            furnace((lamp + ", bounces").c_str(), V(2, 0, 3), V(2, 0, 0), 0, due, failed, 0, SPARSE_ROW_ERROR);
            lamp_sampled = true;
            furnace((lamp + ", sampled").c_str(), V(2, 0, 3), V(2, 0, 0), 0, due, failed);
            bounces = 0;
            furnace((lamp + ", last").c_str(), V(2, 0, 3), V(2, 0, 0), 0, due, failed);
        }
        // A ball half transmitting at IOR 1 and translucent, about a lamp and under an even sky, seen past the lamp:
        // lit alike all over, 0.5 scatters, of it 0.5 back and 0.25 through, T = 0.5 * sqrt(0.5) crosses. Its inside
        // is lit by 1 from the lamp and none crossing, or by T of the sky's
        leaf.transmission = 0.5f, leaf.ior = 1, leaf.translucent = scaled(ONE, 0.25f);
        scene = {{LAMP, 1, false, leaf, 1, false, none}};
        const double T = 0.5 * sqrt(0.5), lamp_inside = 0.25 / 0.75, sky_inside = (T + 0.125) / 0.75;
        lamp_soft = false, occluder_rule = true, bounces = 60;
        for (const bool sampled : {false, true}) {
            lamp_sampled = sampled, lamp_radius = 0.3f, lamp_glow = 1 / 0.09f, sky = 0;
            furnace(sampled ? "ball about a lamp, sampled" : "ball about a lamp, bounces", LAMP + V(0, 0, 3),
                LAMP + V(0.9f, 0, 0), 0, 0.125 * (1 + lamp_inside) + T * lamp_inside, failed, 0,
                sampled ? ROW_ERROR : SPARSE_ROW_ERROR);
            lamp_radius = lamp_glow = 0, sky = 1, cdf = sampled, lamp_sampled = false;
            furnace(sampled ? "ball under a sky, sampled" : "ball under a sky, bounces", LAMP + V(0, 0, 3),
                LAMP + V(0.9f, 0, 0), 0, 0.25 + 0.125 * sky_inside + T * sky_inside, failed);
            cdf = true;
        }
        occluder_rule = false;
        lamp_radius = lamp_glow = 0, sky = 1, lamp_soft = lamp_sampled = summing = false;
    }
    {
        // A white face with a normal painted into it under a sun of irradiance 1 across its rays:
        // Lambert's cosine about the normal it is shaded by, over PI. Away from the view that is the opposite of the painted
        // one, which the sun was sampled by; toward it the painted one, whose lift led into the face. From behind no light
        const V g(0, 0, 1);
        camera_fog = none, varying = seen = false, bounces = 1, sky = 0, cdf = lamp_soft = lamp_sampled = resampled = false;
        lamp_radius = lamp_glow = 0, sun = summing = true, sun_intensity = 1e8f;
        scene = {{scaled(g, -1), 1, false, lambert(1, 0), 1, false, none}};
        struct Painted { const char* name; float tilt; V view, sun; double cosine; } rows[] = {
            {"normal into its face, from the view", 120, V(-3, 0, 4), V(-8000, 0, 6000), 0.8 * 0.8660254 + 0.6 * 0.5},
            {"  the sun behind the face", 120, V(-3, 0, 4), V(-8000, 0, -6000), 0},
            {"normal into its face, to the view", 100, V(4, 0, 3), V(8000, 0, 6000), 0.8 * 0.9848078 - 0.6 * 0.1736482}};
        for (const Painted& row : rows) {
            scene[0].tilt = row.tilt * 0.017453293f, sun_pos = row.sun;
            furnace(row.name, row.view, ZERO, 0, row.cosine / M_PI, failed);
        }
        sky = 1, summing = sun = false, bounces = 0, sun_pos = SUN;
    }
    {
        // An escape to the sky past no fog is no path of a pixel in fog that scatters
        scene = {{center, 1, false, lambert(1, 0), 1, false, none}}, bounces = 4;
        std::vector<std::pair<Domain, Reservoir>> paths;
        keeping = &paths;
        furnace("white sphere, kept", camera, center, 0.3f, 1, failed);
        keeping = nullptr, camera_fog = {scaled(ONE, 0.2f), scaled(ONE, 0.2f)};
        int connected = 0, shifted = 0;
        for (const auto& [dom, r] : paths) {
            if ((r.path >> 10 & 3) != 3) continue;
            Selection sel = {};
            connected++, shifted += walk_hook(dom, r, true, 1, &sel).f[0] > 0;
        }
        failed += connected < 100 || shifted > 0;
        printf("escapes replayed in fog: %d of %d shifted%s\n", shifted, connected, connected < 100 || shifted ? "  FAILED"
            : "");
        camera_fog = none, bounces = 64;
    }
    {
        // White isotropic fog under half a sky, with and without a volume alone in it that scatters nearly straight on,
        // which leaves the light as it is, and the fog's own scattering
        camera_fog = {ONE, ONE}, below = V(0, 0, 1), bounces = 1024, summing = true;
        scene = {{center, 1, false, dielectric(1), 1, true, camera_fog}};
        const double due = furnace("fog under half a sky", center, V(0, 0, -1), 0, NAN, failed), due_se = furnace_se;
        beside = true;
        const double got = furnace("  with a volume alone", center, V(0, 0, -1), 0, NAN, failed);
        const bool same = fabs(got - due) < 0.005 + 4 * hypot(due_se, furnace_se);
        failed += !same;
        printf("volume alone scattering straight on: %.4f of %.4f%s\n", got, due, same ? "" : "  FAILED");
        beside = summing = false, below = ZERO, camera_fog = none, bounces = 64;
    }
    {
        // Dark fog of its own extinction per channel about a dispersive ball: tracked, it dims each wavelength inside the
        // ball as the same fog told as constant does, by exp(-extinction(λ) d)
        camera_fog = {ZERO, V(3, 0, 0)}, summing = true;
        scene = {{center, 1, false, dispersive, 1, false, none}};
        for (furnace_channel = 0; furnace_channel < 3; furnace_channel++) {
            varying = false;
            const double due = furnace("constant fog, dispersive ball", camera, center, 0.3f, NAN, failed), se = furnace_se;
            varying = true;
            const double got = furnace("  tracked", camera, center, 0.3f, NAN, failed);
            const bool same = fabs(got - due) < 4 * hypot(se, furnace_se);
            failed += !same;
            printf("tracked fog by wavelength, %c: %.4f of %.4f%s\n", "rgb"[furnace_channel], got, due, same ? "" : "  FAILED");
        }
        furnace_channel = 0, varying = summing = false, camera_fog = none;
    }
    {
        // A black ball in a glowing fog in a black shell, the number of its roulette 0, as one white number in 2^24 is:
        // it reflects nothing, so its path ends there and gathers the fog's glow before it alone
        scene = {{center, 1, false, lambert(0, 0), 1, false, none}, {center, 4, true, lambert(0, 0), 1, false, none}};
        varying = true, camera_fog = {ZERO, scaled(ONE, 0.2f)}, fog_glow = ONE;
        uint32_t seed = 1;
        while (draw(noiseAddress(seed, 0), 8).value > 0) seed++;
        const V down(0, 0, -1);
        const Hit hit = HookScene_traverseInstanceBVH_0(Ray{camera, down}, true, 1e30f, true, NO_HIT, true);
        Reservoir path = {};
        path.seed = seed;
        Selection sel = {};
        walk_hook(Domain{camera, camera + scaled(down, hit.distance), hit}, path, false, 1, &sel);
        const bool ended = sel.glow.x >= 0 && sel.glow.x < INFINITY;
        failed += !ended;
        printf("black ball in glowing fog, roulette at 0: glow %.4f%s\n", sel.glow.x, ended ? "" : "  FAILED");
        // Light without bound, the fog's or the ball's own seen directly, is left out as offer leaves it out
        for (const bool ball : {false, true}) for (const bool sums : {false, true}) {
            int endless = 0;
            fog_glow = ball ? ZERO : scaled(ONE, INFINITY), scene[0].material = lambert(0, ball ? INFINITY : 0);
            for (int i = 0; i < 2000; i++) {
                path.seed = hash(i), sel = {}, sel.sums = sums;
                walk_hook(Domain{camera, camera + scaled(down, hit.distance), hit}, path, false, 1, &sel);
                endless += !(sel.glow.x + sel.color.x < INFINITY);
            }
            failed += endless > 0;
            printf("%s glowing without bound%s: %d of 2000 paths endless%s\n", ball ? "ball" : "fog", sums ? ", ReSTIR off" : "",
                endless, endless ? "  FAILED" : "");
        }
        varying = false, camera_fog = none, fog_glow = ZERO;
    }
    {
        // A white bowl under a sky and a sun, seen by one eye through a pane about it, clear or a cutout, and by another in a
        // mirror, as many vertices off. The pane halves what glows to a ray past it, what the sun lights and either the sky
        // or its shadow rays' light. Each path past the pane is the one of a scene that reads no passes at half its light,
        // each by the mirror that very one; each shift made from the pane to the mirror is that scene's whole, back its
        // half, and each path replayed where it was drawn itself. The resampled mean past the pane is the summed one, half
        // that without it
        const V eye(0, 0, 1), other(0.6f, 0, -0.3f), ball(-0.6f, 0, 0.2f);
        Material silver = lambert(1, 0);
        silver.metallic = 1, silver.roughness = 0;
        const std::vector<Shape> open = {{ZERO, 1.5f, true, lambert(0.8f, 0), 1, false, none, false, false, 0, V(0, 0, -1), 0},
            {V(0, 0, -1.2f), 0.2f, false, lambert(0.5f, 2), 1, false, none}, {ball, 0.3f, false, silver, 1, false, none}};
        camera_fog = none, varying = seen = false, bounces = 4, sky = 1, cdf = sun = true, resampled = summing = false;
        sun_pos = V(3000, 0, 8000), lamp_radius = lamp_glow = 0, lobes_alike = true;
        const auto path = [&](bool mirrored, int i) {
            const Random u = pcg(hash(5 * i + 1)), v = pcg(u.state);
            const V from = mirrored ? other : eye, dir = mirrored ? normv(ball - other + V(0, 0.4f * u.value - 0.2f,
                0.4f * v.value - 0.2f)) : normv(V(0.8f * (2 * u.value - 1), 0.8f * (2 * v.value - 1), -1));
            const Hit hit = HookScene_traverseInstanceBVH_0(Ray{from, dir}, true, 1e30f, true, NO_HIT, true);
            return Domain{from, from + scaled(dir, hit.distance), hit};
        };
        const auto drawn = [&](const Domain& dom, int i, bool reads) {
            passes_seen = passes_halve = reads, segment_start = dom.x0;
            Reservoir r = {};
            r.seed = hash(5 * i + 2);
            Selection sel = {};
            sel.random_state = hash(5 * i + 3);
            walk_hook(dom, r, false, 1, &sel);
            return finalize(sel, 1);
        };
        const auto shifted = [&](const Domain& dom, const Reservoir& r, bool reads) {
            passes_seen = passes_halve = reads, segment_start = dom.x0;
            Selection sel = {};
            return walk_hook(dom, r, true, 1, &sel);
        };
        const auto alike = [](float a, float b) { return fabsf(a - b) <= 2e-4f * fabsf(b); };
        for (const bool cutout : {false, true}) for (const bool world : {false, true}) {
            std::vector<Shape> paned = open;
            paned.push_back({eye, 0.001f, true, cutout ? lambert(0, 0) : dielectric(1), cutout ? 0.0f : 1.0f, false, none});
            scene = paned, lobe_world = world, camera_hits = camera_misfits = 0;
            int kept = 0, unlike = 0, own = 0, shifts[8] = {}, unshifted[8] = {}, wrong[8] = {};
            for (int i = 0; i < 1 << 15; i++) {
                const Domain behind = path(false, i), before = path(true, i);
                const Reservoir r0 = drawn(behind, i, false), r1 = drawn(behind, i, true), q0 = drawn(before, i, false),
                    q1 = drawn(before, i, true);
                kept += r0.f[0] > 0;
                unlike += r0.path != r1.path || !alike(r1.f[0], 0.5f * r0.f[0]) || q0.path != q1.path || q1.f[0] != q0.f[0];
                for (const bool back : {false, true}) {  // From past the pane to by the mirror, and back
                    const Reservoir &a = back ? q0 : r0, &b = back ? q1 : r1;
                    if (!(a.f[0] > 0 && b.f[0] > 0)) continue;
                    const Shift self = shifted(back ? before : behind, b, true);
                    own += !alike(self.jac > 0 ? self.f[0] / self.jac : 0, b.f[0]);
                    const Shift whole = shifted(back ? behind : before, a, false), read = shifted(back ? behind : before, b, true);
                    const int type = b.path >> 12 & 7;
                    if (!(whole.f[0] > 0)) continue;
                    if (!(read.f[0] > 0)) { unshifted[type]++; continue; }
                    shifts[type]++, wrong[type] += !alike(read.f[0], (back ? 0.5f : 1.0f) * whole.f[0]);
                }
            }
            int made = 0, bad = unlike + own + camera_misfits;
            printf("%s, %s halved past it: %d kept, %d unlike, %d misreplayed, %d of %d camera hits off;", cutout ? "cutout" : "clear pane",
                world ? "the sky" : "its shadow rays", kept, unlike, own, camera_misfits, camera_hits);
            for (int t = 0; t < 8; t++) if (shifts[t] + unshifted[t])
                printf(" end %d: %d shifted, %d wrong, %d refused;", t, shifts[t], wrong[t], unshifted[t]), made += shifts[t], bad += wrong[t];
            failed += bad > 0 || made == 0 || kept == 0 || camera_hits == 0;
            printf("%s\n", bad > 0 || made == 0 || kept == 0 || camera_hits == 0 ? "  FAILED" : "");
            // The means of what is resampled and of what is summed, by the reading scene, and of the bowl alone
            double means[3], errors[3];
            for (int k = 0; k < 3; k++) {
                scene = k == 2 ? open : paned, passes_seen = passes_halve = true, summing = k > 0, resampled = k == 0;
                seen = k == 2;  // Without the pane what glows is met by the camera's ray itself
                means[k] = furnace(k == 0 ? "  resampled" : k == 1 ? "  summed" : "  without it", eye, ZERO, 0.5f, NAN, failed);
                errors[k] = furnace_se;
            }
            const bool meet = fabs(means[0] - means[1]) < 4 * hypot(errors[0], errors[1])
                && fabs(2 * means[1] - means[2]) < 4 * hypot(2 * errors[1], errors[2]) && errors[0] < ROW_ERROR * means[0];
            failed += !meet, summing = resampled = seen = false;
            printf("  resampled, summed and halved %s%s\n", meet ? "agree" : "differ", meet ? "" : "  FAILED");
        }
        // The length a shadow ray leaves the fog with, from the camera on past the pane, not from the pane
        passes_halve = lobe_world = lobes_alike = false, sky = 0, checking = true, sun_pos = SUN;
        bounces = 0, camera_fog = {scaled(ONE, 10), scaled(ONE, 10)}, segments = misfits = 0;
        scene = {{ZERO, 1, false, dielectric(1), 1, true, camera_fog}, {ZERO, 0.05f, true, dielectric(1), 1, false, none}};
        furnace("sun in fog past a pane", ZERO, V(0, 0, -1), 0, NAN, failed);
        failed += segments == 0 || misfits > 0;
        printf("  %d fog shadow rays, %d of another length%s\n", segments, misfits, segments == 0 || misfits > 0 ? "  FAILED" : "");
        checking = sun = passes_seen = false, sky = 1, camera_fog = none;
    }
    {
        // A target behind a clear body of its own medium, none, in fog that deepens toward it, from z = 3 to -3 but for the
        // body's 1 => T = exp(-0.025 (6^2 - (3.5^2 - 2.5^2))) = exp(-0.75), with the fog taken constant past the body
        // exp(-0.594). What it glows, and what a sun of irradiance 1 at a cosine of 0.6 lights, 1.5 of the fog's depth up
        varying = deepening = summing = seen = true, resampled = cdf = false, bounces = 1, sky = 0;
        camera_fog = {ZERO, scaled(ONE, 0.31f)}, lamp_radius = lamp_glow = 0;
        for (const bool body : {false, true}) {
            const double passed = exp(body ? -0.75 : -0.9);
            scene = {{V(0, 0, -4), 1, false, lambert(0, 1), 1, false, none}};
            if (body) scene.push_back({ZERO, 0.5f, false, dielectric(1), 1, true, none});
            furnace(body ? "deepening fog past a body" : "deepening fog", camera, center, 0, passed, failed);
            scene[0].material = lambert(0.5f, 0), sun = true, sun_pos = V(8000, 0, 6000);
            furnace("  lit by a sun", camera, center, 0, 0.5 / M_PI * 0.6 * exp(-1.5) * passed, failed);
            sun = false;
        }
        varying = deepening = summing = seen = false, sky = 1, camera_fog = none, sun_pos = SUN, bounces = 64;
    }
    {
        // Subsurface scattering at Blender's limits, 12 bounces, 4 diffuse, 4 glossy, none in a volume: white returns all
        // the sky's light, its samples summed or resampled, dense too, and skin what the walk apart returns by channel
        const uint32_t limits = fkBounceLimits;
        fkBounceLimits = 0x1F000000u | 12u << 12 | 4u << 6 | 4u, bounces = 12, sky = 1, cdf = subsurface = seen = true;
        const V path(0.2f, 0.05f, 0.02f), albedo(0.99f, 0.95f, 0.9f);
        for (const float ior : {1.0f, 1.4f}) for (const bool kept : {false, true}) {
            resampled = kept, summing = !kept;
            for (const float size : {0.1f, 0.01f}) {
                scene = {{center, 1, false, dielectric(ior), 1, true, {scaled(ONE, 1 / size), scaled(ONE, 1 / size), 0x1p-11f}}};
                char name[64];
                snprintf(name, sizeof name, "white wax %g, IOR %g%s", size, ior, kept ? ", kept" : "");
                furnace(name, camera, center, 0.3f, 1, failed);
            }
            scene[0].volume = {V(albedo.x / path.x, albedo.y / path.y, albedo.z / path.z),
                V(1 / path.x, 1 / path.y, 1 / path.z), 0x1p-11f};
            for (furnace_channel = 0; furnace_channel < 3; furnace_channel++) {
                const double due = simulated(path[furnace_channel], albedo[furnace_channel], ior);
                furnace(kept ? "skin, kept" : "skin", camera, center, 0.3f, due, failed);
            }
            furnace_channel = 0;
        }
        // However many steps the light took, the sky past skin is told of as many bounces as past a diffuse ball in its
        // place, and with the camera in the skin of none
        const Shape skin = {center, 1, false, dielectric(1), 1, true, scene[0].volume};
        resampled = false, summing = true;
        uint32_t deepest[3];
        for (int k = 0; k < 3; k++) {
            scene = {k == 0 ? Shape{center, 1, false, lambert(1, 0), 1, false, none} : skin}, sky_deepest = 0;
            camera_fog = k == 2 ? skin.volume : none;
            furnace(k == 0 ? "sky past a diffuse ball" : k == 1 ? "sky past skin" : "sky from within skin", k == 2 ? center : camera,
                k == 2 ? camera : center, 0.3f, k == 0 ? 1 : NAN, failed);
            deepest[k] = sky_deepest;
        }
        const bool told = deepest[1] == deepest[0] && deepest[2] == 0;
        failed += !told, camera_fog = none;
        printf("  the sky at depth %u past skin, of %u, and %u from within, of 0%s\n", deepest[1], deepest[0], deepest[2],
            told ? "" : "  FAILED");
        // and behind a rough face, whose facets' bounces hold what it stops
        Material frosted = dielectric(1.4f);
        frosted.roughness = 0.5f;
        scene = {{center, 1, false, frosted, 1, true, {scaled(ONE, 10), scaled(ONE, 10), 0x1p-11f}}};
        for (const bool kept : {false, true}) {
            resampled = kept, summing = !kept;
            furnace(kept ? "white wax, rough, kept" : "white wax, rough", camera, center, 0.3f, 1, failed);
        }
        // and one 333 mean free paths wide, whose steps double past 4096: 0.99453 with their albedo kept as it is
        const float dense = 0.99997f / 0.003f;
        scene[0] = {center, 1, false, dielectric(1), 1, true, {scaled(ONE, dense), scaled(ONE, 1 / 0.003f), 0x1p-11f}};
        resampled = false, summing = true;
        furnace("dense, albedo 0.99997", camera, center, 0.3f, simulated(0.003f, double(dense) * 0.003f, 1), failed);
        // Wax of IOR 1 costs a path the pass into it alone and grants it none: in a shell of albedo 0.5 glowing by 1, at 2
        // bounces, a path adds sum_{k=0..2} 0.5^k = 1.75, past the ball as without it. The last vertex samples light in
        // place of k = 3, and no light tree holds the shell
        fkBounceLimits = limits, bounces = 2, sky = 0, cdf = false;
        scene = {{center, 4, true, lambert(0.5f, 1), 1, false, none}};
        furnace("glowing shell, 2 bounces", camera, center, 0.3f, 1.75, failed);
        scene.push_back({center, 1, false, dielectric(1), 1, true, {scaled(ONE, 2), scaled(ONE, 2), 0x1p-11f}});
        furnace("  past a ball of white wax", camera, center, 0.3f, 1.75, failed);
        sky = 1, subsurface = seen = resampled = summing = false;
    }
    sameMixed(failed);
    metalMixed(failed);
    mixedDispersion(failed);
    behindParting(failed);
    hiddenKinds(failed);
    widelyScattered(failed);
    clearFilm(failed);
    pastShadowless(failed);
    anyCount(failed);
    longPaths(failed);
    bumped(failed);
    coated(failed);
    translucentLobes(failed);
    glossyToonLobes(failed);
    dualGridMedia(failed);
    shadowFactored(failed);
    analyticFlightTest(failed);
    volumePassFaces(failed);
    deltaPointLamp(failed);
    return failed;
}
