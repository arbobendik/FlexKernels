#include <stdio.h>
#include <math.h>
#include <string.h>
#include <vector>
#include <initializer_list>
#include "pathtracer.cpp"
#include "terms.h"

using V = Vector<float, 3>;
static const V ZERO(0, 0, 0), ONE(1, 1, 1);
static float dotv(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static V scaled(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }
struct Shape { V center; float radius; bool inward; Material layer[2]; unsigned layers; float coverage; bool encloses;
    Medium volume; bool hidden = false; bool hair = false; float tilt = 0; V axis = V(0, 0, 1); float cap = -2; };
static std::vector<Shape> scene;
static const Hit NO_HIT = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, 0};
static Medium camera_fog = {ZERO, ZERO};
static float handed_distance;
static V segment_start;
static bool checking = false;
static int segments = 0, misfits = 0;
static Material lambert(float albedo, float emits) {
    return Material{scaled(ONE, albedo), scaled(ONE, emits), 1, 0, 0, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
static Material dielectric(float ior) {
    return Material{ONE, ZERO, 0, 0, 1, ior, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}

static Hit last_shaded = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, 0};
static int skips = 0, skip_misfits = 0, own_skips = 0;
static V last_point;
static float last_ior = 1;
Hit HookScene_traverseInstanceBVH_0(Ray ray, bool, float max_len, bool surface, Hit left, bool viewed) {
    if (left.instance_index != 0xFFFFFFFFu)
        skips++, skip_misfits += left.instance_index != last_shaded.instance_index
            || left.distance != last_shaded.distance
            || ray.origin.x != last_point.x || ray.origin.y != last_point.y || ray.origin.z != last_point.z
            || last_ior != 1;
    own_skips += left.instance_index != 0xFFFFFFFFu && !surface;
    Hit hit = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, max_len};
    const float near = surface ? 1e-4f : 0.0f;
    for (unsigned i = 0; i < scene.size(); i++) {
        if (viewed && scene[i].hidden) continue;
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
    return hit;
}
static V handed_direction;
static int shaded_misfits = 0;
static bool unit_normals = true;
Surface HookScene_surfaceAtPath_0(Hit hit, V origin, uint32_t state, float, uint32_t layer, uint32_t depth, uint32_t,
    V dir, Vector<float, 2>) {
    last_shaded = hit, last_point = origin, last_ior = scene[hit.instance_index].layer[layer].ior;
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
    Surface surface = {smooth, n, 1e-4f, s.layer[layer], false, state, s.coverage, s.encloses, s.volume, 0xFFFFFFFFu};
    if (s.hair) surface.hair = V(0, 0, 1), surface.geometry_offset = 0;
    return surface;
}
Surface HookScene_surfaceAt_0(Hit hit, V origin, uint32_t state) {
    return HookScene_surfaceAtPath_0(hit, origin, state, 0, 0, 1, 0, ZERO, Vector<float, 2>(-1, -1));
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
Surface HookScene_lightSurfaceAt_0(Hit hit, V point, uint32_t state, V, uint32_t, float) {
    return HookScene_surfaceAt_0(hit, point, state);
}
uint32_t HookScene_layers_0(Hit hit) { return scene[hit.instance_index].layers; }
// Sun: irradiance 1 along -x, a delta light 1e4 along +x of intensity 1e8
static bool sun = false;
static const V SUN(1e4f, 0, 0);
static int light_reads = 0;
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) { return light_reads++, Vector<uint32_t, 4>(sun ? 2 : 1, 0, 0, 0); }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
LightBounds HookScene_lightBounds_0(uint32_t) {
    return sun ? LightBounds{SUN, SUN, V(1, 0, 0), 1, -1} : LightBounds{ZERO, ZERO, V(0, 0, 1), 0, 1};
}
Vector<uint32_t, 4> HookScene_lightTrail_0(uint32_t) { return Vector<uint32_t, 4>(0, 0, 0, 0); }
uint32_t HookScene_lightSlot_0(Hit) { return 0; }
static bool slot_leaf = false;
bool HookScene_slotLeaf_0(uint32_t, uint32_t, Vector<uint32_t, 4>) { return slot_leaf; }
Light HookScene_light_0(uint32_t) { return Light{SUN, 0, ONE, 1e8f, 0}; }
uint32_t HookScene_triangleOffset_0(uint32_t) { return 0; }
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t) { return Matrix<float, 3, 3>(0.0f); }
V HookScene_calculatePointLightContrib_0(uint32_t, V, uint32_t, uint32_t, float) { return ZERO; }
V HookScene_hitPosition_0(Hit hit) {
    const Shape& s = scene[hit.instance_index];
    const V on(sinf(hit.uv.x) * cosf(hit.uv.y), sinf(hit.uv.x) * sinf(hit.uv.y), cosf(hit.uv.x));
    return s.center + scaled(on, s.radius);
}
// Shadows pass index-matched clear surfaces and the uncovered share of others, media by exp(-extinction * d)
static V shadowThrough(Ray ray, float l, bool surface, Hit left = NO_HIT) {
    float share = 1;
    for (float along = 0;; surface = true, left = NO_HIT) {
        const Hit hit = HookScene_traverseInstanceBVH_0(ray, false, l - along, surface, left, false);
        if (hit.instance_index == 0xFFFFFFFFu) return scaled(ONE, share);
        const Material& m = scene[hit.instance_index].layer[0];
        if (!(m.transmission == 1 && m.ior == 1 && scene[hit.instance_index].layers == 1))
            share *= 1 - scene[hit.instance_index].coverage;
        if (!(share > 0)) return ZERO;
        along += hit.distance, ray.origin = ray.origin + scaled(ray.unit_direction, hit.distance);
    }
}
// A sky drawn from cell (1, 0) of its 4 x 2 alone, its draws' directions held to that cell, z up
static bool one_cell = false;
static int cell_draws = 0, cell_misses = 0;
V HookScene_shadowTransmittanceIn_0(Ray ray, float l, V extinction, uint32_t, uint32_t, uint32_t, uint32_t,
    bool surface, float length, float, Hit left, Hit) {
    const V from = ray.origin - segment_start;
    if (checking && !surface) segments++, misfits += fabsf(sqrtf(dotv(from, from)) - length) > 1e-6f;
    if (one_cell && !(l < 4294967296.0f)) {
        // s = atan2(-y, x) / (2 * PI) + 0.5 in [0.25, 0.5), t = acos(z) / PI < 0.5
        const float s = atan2f(-ray.unit_direction.y, ray.unit_direction.x) / 6.2831853f + 0.5f;
        cell_draws++, cell_misses += !(s >= 0.25f && s < 0.5f && acosf(ray.unit_direction.z) / 3.14159265f < 0.5f);
    }
    const Hit first = HookScene_traverseInstanceBVH_0(ray, false, l, surface, left, false);
    // A ray toward the sky past every surface leaves its medium at once, as the walk's escapes do
    const float inside = first.instance_index == 0xFFFFFFFFu && !(l < 4294967296.0f) ? 0 : fminf(first.distance, l);
    const V through = shadowThrough(ray, l, surface, left);
    return V(through.x * expf(-extinction.x * inside), through.y * expf(-extinction.y * inside),
        through.z * expf(-extinction.z * inside));
}
static uint32_t bounces = 64;
uint32_t HookScene_maxBounces_0() { return bounces; }
static float sky = 1;
static bool escapes_checked = false;
static int escapes = 0, escape_misfits = 0;
static V below(0, 0, 0);
// A world reading the ray's kind: half as bright to rays leaving by any lobe but the diffuse one
static bool lobe_world = false;
bool HookScene_worldReadsPath_0() { return lobe_world; }
bool HookScene_flagsEscapes_0() { return true; }
V HookScene_env_map_sample_0(V dir, uint32_t depth, uint32_t lobe) {
    lobe &= ~8u;  // An escape's flag, pathtracer.slang's LOBE_ESCAPE
    if (escapes_checked) escapes += depth == 0 && lobe == 0, escape_misfits += depth != 0 || lobe != 0 && lobe != 3;
    return scaled(ONE, (dotv(below, below) > 0 && !(dotv(dir, below) < 0) ? 0 : sky) * (lobe_world && lobe != 0 ? 0.5f : 1));
}
V HookScene_ambient_0() { return ONE; }
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(4, 2); }
static bool cdf = true;
static int cdf_reads = 0;
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() { return Vector<uint32_t, 2>(cdf ? 5 : 1, cdf ? 2 : 1); }
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2> cell) {
    cdf_reads++;
    if (one_cell)
        return cell.x == 4 ? Vector<float, 4>(1, cell.y == 0, 0, 0) : Vector<float, 4>(cell.x >= 1, cell.x == 1, 0, 0);
    return cell.x == 4 ? Vector<float, 4>((cell.y + 1) / 2.0f, 0.5f, 0, 0)
        : Vector<float, 4>((cell.x + 1) / 4.0f, 0.25f, 0, 0);
}
static bool varying = false;
Medium HookScene_cameraMedium_0(V direction, float distance, uint32_t* filling) {
    handed_direction = direction, handed_distance = distance;
    *filling = varying ? 0 : 0xFFFFFFFFu;
    return camera_fog;
}
static int majorants_of_none = 0;
bool HookScene_varyingUsed_0() { return true; }
bool HookScene_hairUsed_0() { return true; }
bool HookScene_lampsUsed_0() { return true; }
bool HookScene_dispersionUsed_0() { return true; }
bool HookScene_shadowFirst_0() { return true; }
static Medium world = {ZERO, ZERO};
// Asked of the face being left, the one shaded last
static int outside_asked = 0, outside_misfits = 0;
Medium HookScene_outsideMedium_0(Hit hit) {
    outside_asked++, outside_misfits += hit.instance_index != last_shaded.instance_index;
    return world;
}
float HookScene_majorant_0(uint32_t filling) {
    majorants_of_none += filling == 0xFFFFFFFFu;
    return camera_fog.extinction.x;
}
static int tracked = 0, tracked_misfits = 0, walk_tracks = 0;
float HookScene_trackMedium_0(uint32_t, V, V, float distance, uint32_t* state, V* weight, V*, V* scatter, V* extinction,
    float* g, uint32_t, uint32_t, bool camera) {
    tracked++, tracked_misfits += camera != (walk_tracks++ == 0);
    const Random u = pcg(*state);
    *state = u.state;
    const float along = -logf(1 - u.value) / camera_fog.extinction.x;
    if (along < distance) {
        *weight = scaled(*weight, camera_fog.scatter.x / camera_fog.extinction.x);
        *scatter = camera_fog.scatter, *extinction = camera_fog.extinction, *g = camera_fog.g;
    }
    return along < distance ? along : 2 * distance;
}
// A scattering vertex's medium as the walk hands it on, checked in the homogeneous fog of albedo 1
static bool scatters_checked = false;
static int scatters = 0, scatter_misfits = 0;
void HookScene_scattered_0(V scatter, V extinction) {
    if (scatters_checked) scatters++, scatter_misfits += scatter.x != 2 || extinction.x != 2;
}

static bool summing = false, seen = false;
// The pixel by its resampled sample, f * W after finalize, in place of the offered sum
static bool resampled = false;
// Standard error of the last furnace's mean
static double furnace_se = 0;
// Cycles' clamps of direct and indirect contributions, 0 for none
static Vector<float, 2> clamps(0, 0);
// Channel the furnace reads
static int furnace_channel = 0;
// The digest of the walk drawing by noise address, no tensor bound, for two diffuse spheres under a sky of 0.7, its
// first vertex from the per-pixel Sobol sequence
static const uint64_t UNMARKED_DIGEST = 0xf848fada9203ffb1ull;
// The digest of main's replays of those paths onto hair, through glibc's acosf, asinf and atan2f, whose last bits
// changed by 2.43: 2.44's digest, else 2.39's (CI's Ubuntu 24.04); a further change of them needs a digest of its own
#if __GLIBC_PREREQ(2, 43)
static const uint64_t HAIR_SKY_DIGEST = 0x31d8917f4940ce9cull;
#else
static const uint64_t HAIR_SKY_DIGEST = 0x5ca09c5b1783c95eull;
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
static double furnace(const char* name, V camera, V aim, float angle, double truth, int& failed, float absorbs = 0) {
    const int N = 1 << 17;
    double sum = 0, sum2 = 0, through = 0;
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
        path.seed = hash(3 * i + 2);
        Selection sel = {};
        sel.random_state = hash(3 * i + 3);
        sel.sums = summing;
        sel.clamps = clamps;
        segment_start = camera, walk_tracks = 0;
        walk_hook(dom, path, false, 1, &sel);
        misfits += dotv(handed_direction, dir) < 1 - 1e-6f
            || fabsf(handed_distance - hit.distance) > 1e-5f * hit.distance;
        const Reservoir kept = finalize(sel, 1);
        if (keeping) keeping->push_back({dom, kept});
        for (int k = 0; k < 3; k++) digested(sel.color[k]), digested(kept.f[k]), digested(sel.r.radiance[k]);
        digested(kept.w);
        const double y = resampled ? kept.f[furnace_channel] * kept.w
            : sel.color[furnace_channel] + (seen ? sel.glow[furnace_channel] : 0);
        through += exp(-absorbs * hit.distance);
        sum += y, sum2 += y * y;
    }
    const double mean = sum / N, se = sqrt(fmax(sum2 / N - mean * mean, 0) / N);
    furnace_se = se;
    truth *= through / N;
    const bool ok = truth != truth || (fabs(mean - truth) < fmax(4 * se, 1e-4) && se < 0.01);
    failed += !ok;
    printf("%-28s %.5f +- %.5f of %.5f%s\n", name, mean, se, truth, ok ? "" : "  FAILED");
    return mean;
}

// Path regeneration: restir_initial over an RW x RH image at one path per pixel, ReSTIR off, each pixel's samples in
// frames of their own against one launch whose walks take the further samples' work items; colours by item
static const unsigned RW = 6, RH = 4, RP = RW * RH, RS = 3, RF = 5;
static uint32_t regen_frame = 0, next_item = 0;
static bool regen = false;
static Vector<float, 4> item_colors[RP * RS];
static int item_stores[RP * RS];
static const V regen_camera(0, 0, 3);
Vector<uint32_t, 2> HookScene_renderSize_0() { return Vector<uint32_t, 2>(RW, RH); }
uint32_t HookScene_frame_0() { return regen_frame; }
uint32_t HookScene_samples_0() { return 1; }
bool HookScene_restirUsed_0() { return false; }
bool HookScene_regenerates_0() { return regen; }
uint32_t HookScene_takeItem_0() { return next_item < RP * RS ? next_item++ : 0xFFFFFFFFu; }
void HookScene_storePathColor_0(uint32_t item, Vector<float, 4> color) { item_colors[item] = color, item_stores[item]++; }
void HookScene_addColor_0(Vector<int32_t, 2> p, Vector<float, 4> color) {
    const unsigned item = (regen_frame - RF) * RP + p.y * RW + p.x;
    item_colors[item] = color, item_stores[item]++;
}
void HookScene_storeReservoirInitial_0(Vector<int32_t, 2>, Reservoir, Hit) {}
// The last pixel is outside the image
bool HookScene_currentDomain_0(Vector<int32_t, 2> p, Domain* dom) {
    *dom = {};
    return p.x != int(RW) - 1 || p.y != int(RH) - 1;
}
// The sample of seed at p: a ray through the pixel at a point of the seed, false where it misses
bool HookScene_storedDomainInitial_0(Vector<int32_t, 2> p, uint32_t seed, Domain* dom) {
    const Random u = pcg(seed), v = pcg(u.state);
    const V d((p.x + u.value) / RW - 0.5f, 0.5f - (p.y + v.value) / RH, -1);
    const V dir = scaled(d, 1 / sqrtf(dotv(d, d)));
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
uint32_t HookScene_waveKey_0(Hit hit) { return hit.instance_index == 0xFFFFFFFFu ? 1000u : hit.instance_index; }
// Each pixel's colour by restir_initial, then by the wave split at every loop head (stop 1, 2, ...: one launch per
// vertex, paths resumed in reverse order), compared bit for bit
static int waved(V center, const Medium& clear, const char* what, const std::vector<Shape>* shapes) {
    scene = {{center, 1, false, {lambert(0.8f, 0)}, 1, 1, false, clear},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, {lambert(0.5f, 2)}, 1, 1, false, clear}};
    if (shapes) scene = *shapes;
    bounces = 6;
    memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);
    for (regen_frame = RF; regen_frame < RF + RS; regen_frame++)
        for (unsigned i = 0; i < RP; i++) restir_initial_hook(Vector<uint32_t, 3>(i % RW, i / RW, 0));
    Vector<float, 4> own[RP * RS];
    memcpy(own, item_colors, sizeof own);
    memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);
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
        unequal += memcmp(&own[i], &item_colors[i], sizeof own[i]) != 0, stores += item_stores[i] > 1;
    const bool ok = unequal == 0 && stores == 0 && suspended > 0;  // Paths resumed, else nothing was tested
    printf("wavefront%s: %d of %u pixels' colours unequal to restir_initial's, %d stored twice, %d resumptions%s\n", what,
        unequal, RP * RS, stores, suspended, ok ? "" : "  FAILED");
    return !ok;
}

// Each item's colour by its own frame's launch, then by one launch's regeneration, compared bit for bit
static int regenerated(V center, const Medium& clear, const char* what = "",
    const std::vector<Shape>* shapes = nullptr, unsigned most = 6) {
    scene = {{center, 1, false, {lambert(0.8f, 0)}, 1, 1, false, clear},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, {lambert(0.5f, 2)}, 1, 1, false, clear}};
    if (shapes) scene = *shapes;
    bounces = most, walk_calls = 0;
    memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);  // Of a row before
    for (regen_frame = RF; regen_frame < RF + RS; regen_frame++)
        for (unsigned i = 0; i < RP; i++) restir_initial_hook(Vector<uint32_t, 3>(i % RW, i / RW, 0));
    Vector<float, 4> own[RP * RS];
    memcpy(own, item_colors, sizeof own);
    const int walked = walk_calls;
    int stores = 0, unequal = 0;
    for (unsigned i = 0; i < RP * RS; i++) stores += item_stores[i] > 1;
    memset(item_colors, 0, sizeof item_colors), memset(item_stores, 0, sizeof item_stores);
    regen = true, regen_frame = RF, next_item = RP, walk_calls = 0;
    for (unsigned i = 0; i < RP; i++) restir_initial_regen_hook(Vector<uint32_t, 3>(i % RW, i / RW, 0));
    regen = false;
    for (unsigned i = 0; i < RP * RS; i++)
        unequal += memcmp(&own[i], &item_colors[i], sizeof own[i]) != 0, stores += item_stores[i] != 1;
    const bool ok = unequal == 0 && stores == 0 && next_item == RP * RS && walk_calls < walked && walked > int(RP);
    printf("regenerated paths%s: %d of %u items unequal to their own launch's, %d not stored once, %d paths walked by"
        " %d walks%s\n", what, unequal, RP * RS, stores, walked, walk_calls, ok ? "" : "  FAILED");
    return !ok;
}

// Pixels seeing instance 1 first, each paired with one seeing instance 2: the mean and standard error of their pairwise
// MIS of their own sample and their pair's shifted (Sec. 3.2), each confidence 1, against their own sample's f * W,
// which unbiased shifts keep
static double pairwise(const std::vector<std::pair<Domain, Reservoir>>& paths, double& own, double& se) {
    std::vector<size_t> seen[2];
    for (size_t i = 0; i < paths.size(); i++) {
        const uint32_t first = paths[i].first.hit.instance_index;
        if (first == 1 || first == 2) seen[first - 1].push_back(i);
    }
    const size_t n = std::min(seen[0].size(), seen[1].size());
    double sum = 0, sum2 = 0, alone = 0;
    for (size_t i = 0; i < n; i++) {
        const auto& [dom, r] = paths[seen[0][i]];
        const auto& [pair_dom, pair_r] = paths[seen[1][i]];
        Selection sel = {};
        const Shift there = walk_hook(pair_dom, r, true, 1, &sel);
        const Shift here = walk_hook(dom, pair_r, true, 1, &sel);
        double y = 0;
        if (r.f[0] > 0) y += r.f[0] / (r.f[0] + there.f[0]) * r.f[0] * r.w;
        if (pair_r.f[0] > 0 && here.f[0] > 0) y += pair_r.f[0] / (pair_r.f[0] + here.f[0]) * here.f[0] * pair_r.w;
        sum += y - r.f[0] * r.w;
        sum2 += (y - r.f[0] * r.w) * (y - r.f[0] * r.w);
        alone += r.f[0] * r.w;
    }
    own = alone / n;
    se = sqrt(fmax(sum2 / n - sum / n * sum / n, 0) / n);
    return sum / n + own;
}

int main() {
    int failed = 0;
    const V camera(0, 0, 3), center(0, 0, 0);
    const Medium none = {ZERO, ZERO}, fog = {scaled(ONE, 2), scaled(ONE, 2)};
    scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
    escapes_checked = true;
    furnace("white sphere", camera, center, 0.3f, 1, failed);
    escapes_checked = false;
    // Sky without a luminance distribution: escapes alone bring it all
    cdf = false, cdf_reads = 0;
    furnace("white sphere, sky unsampled", camera, center, 0.3f, 1, failed);
    failed += cdf_reads > 0;
    printf("sky unsampled: %d reads of its distribution%s\n", cdf_reads, cdf_reads > 0 ? "  FAILED" : "");
    cdf = true;
    // A mirror at the last bounce samples no light, its BSDF ray brings an inward emitting shell's 1
    const Material mirror = {ONE, ZERO, 0, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    bounces = 0, sky = 0, cdf_reads = light_reads = 0;
    scene = {{center, 1, false, {mirror}, 1, 1, false, none}, {center, 4, true, {lambert(0, 1)}, 1, 1, false, none}};
    furnace("mirror at the last bounce", camera, center, 0.3f, 1, failed);
    failed += cdf_reads + light_reads > 0;
    printf("mirror at the last bounce: %d sky, %d light samples%s\n", cdf_reads, light_reads,
        cdf_reads + light_reads > 0 ? "  FAILED" : "");
    {
        // Emission met past the last vertex, replayed onto its own domain by its reconnection: the same f, behind a
        // mirror at the last bounce, and reconnected at a rough bounce's next vertex (RC_SURFACE): a pane nearly all
        // clear, too little diffuse to sample light, at the last bounce
        const Shape shell = {center, 4, true, {lambert(0, 1)}, 1, 1, false, none};
        int past[4] = {}, bad = 0;
        for (const uint32_t n : {0u, 1u}) {
            std::vector<std::pair<Domain, Reservoir>> paths;
            keeping = &paths, bounces = n;
            if (n == 0) scene = {{center, 1, false, {mirror}, 1, 1, false, none}, shell};
            else scene = {{center, 1, false, {lambert(0.5f, 0)}, 1, 1, false, none},
                {V(1.2f, 0, 1.2f), 0.5f, false, {Material{ONE, ZERO, 0, 0, 0.97f, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f,
                0, 0, ZERO}}, 1, 1, false, none}, shell};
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
    bounces = 0, sky = 1, scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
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
    scene[0].layer[0] = mirror;
    furnace("mirror at the last bounce, sky", camera, center, 0.3f, 1, failed);
    bounces = 64, scene[0].layer[0] = lambert(1, 0);
    {
        // A clear shell is a transparent pass, which counts no bounce: one bounce lights the sphere behind it, and
        // each kept path replays onto its own domain to its own f
        std::vector<std::pair<Domain, Reservoir>> paths;
        keeping = &paths;
        bounces = 1;
        scene.push_back({center, 2, false, {dielectric(1)}, 1, 1, false, none});
        furnace("white sphere behind a clear shell", camera, center, 0.3f, 1, failed);
        keeping = nullptr;
        int bad = 0;
        for (const auto& [dom, r] : paths) {
            Selection sel = {};
            const Shift shift = walk_hook(dom, r, true, 1, &sel);
            float f = 0;
            if (shift.jac > 0) f = shift.f[0] / shift.jac;
            bad += !(fabsf(f - r.f[0]) <= 1e-4f * r.f[0]);
        }
        failed += bad > 0;
        printf("clear shell, replayed: %d of %zu differ%s\n", bad, paths.size(), bad > 0 ? "  FAILED" : "");
        // A hole in a covering shell passes alike, and a shell of two clear layers lights the sphere with one bounce as
        // with 64
        scene.back() = {center, 2, false, {lambert(1, 0)}, 1, 0, false, none};
        furnace("white sphere behind a hole", camera, center, 0.3f, 1, failed);
        scene.back() = {center, 2, false, {dielectric(1), dielectric(1)}, 2, 1, false, none};
        bounces = 64;
        const double layered = furnace("white sphere behind two clear layers", camera, center, 0.3f, NAN, failed);
        bounces = 1;
        furnace("  1 bounce", camera, center, 0.3f, layered, failed);
        // Passes push the bounces to vertex 30 alone, where K = b + 1 fills PATH_K: past 30 shells around the camera
        // the sphere is the last vertex, which samples the sky as a last vertex does (as without the passes pushing them)
        scene.pop_back();
        for (int i = 0; i < 30; i++) {
            scene.push_back({camera, 0.1f + 0.01f * i, false, {dielectric(1)}, 1, 1, false, none});
        }
        furnace("white sphere past 30 clear shells", camera, center, 0.3f, 1, failed);
        // Summed with 64 bounces as well, a path ends past 30 passes, its transparent count of 5 bits, as FCPT sends
        // every limit at most 30: the sphere past the 30 shells is lit, past 31 dark
        bounces = 64;
        summing = true;
        const double lit = furnace("  64 bounces, summed", camera, center, 0.3f, NAN, failed);
        failed += !(lit > 0.9);
        scene.push_back({camera, 0.4f, false, {dielectric(1)}, 1, 1, false, none});
        furnace("  past 31 shells", camera, center, 0.3f, 0, failed);
        summing = false;
        scene.resize(1);
        // Reconnections past a pass, its count stored with the suffix: in a shell of albedo 0.5 emitting 1 seen through
        // a clear shell around the camera, each kept path replaying onto its own domain to its own f
        bounces = 8;
        paths.clear();
        keeping = &paths;
        scene = {{center, 4, true, {lambert(0.5f, 1)}, 1, 1, false, none},
            {camera, 0.5f, false, {dielectric(1)}, 1, 1, false, none}};
        furnace("emitting shell past a clear one", camera, center, 0.3f, 2 - pow(0.5, 9), failed);
        keeping = nullptr;
        int surfaces = 0;
        bad = 0;
        for (const auto& [dom, r] : paths) {
            surfaces += (r.path >> 10 & 3) == 1;
            Selection sel = {};
            const Shift shift = walk_hook(dom, r, true, 1, &sel);
            float f = 0;
            if (shift.jac > 0) f = shift.f[0] / shift.jac;
            bad += !(fabsf(f - r.f[0]) <= 1e-4f * r.f[0]);
        }
        failed += surfaces == 0 || bad > 0;
        printf("emitting shell past a clear one: %d reconnections at a surface, %d replays differ%s\n", surfaces, bad,
            surfaces == 0 || bad > 0 ? "  FAILED" : "");
        scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
        bounces = 64;
    }
    {
        // Cycles' limits by kind: inside a shell of albedo 0.5 emitting 1, d diffuse bounces bring 1 - 0.5^(d + 1), and
        // each kept path replays onto its own domain to its own f; a glossy limit stops no diffuse bounce
        std::vector<std::pair<Domain, Reservoir>> paths;
        keeping = &paths;
        scene = {{center, 4, true, {lambert(0.5f, 1)}, 1, 1, false, none}};
        fkBounceLimits = 0x1F7DF7C1u;
        furnace("diffuse limit 1", camera, center, 0.3f, 0.75, failed);
        keeping = nullptr;
        int bad = 0;
        for (const auto& [dom, r] : paths) {
            Selection sel = {};
            const Shift shift = walk_hook(dom, r, true, 1, &sel);
            float f = 0;
            if (shift.jac > 0) f = shift.f[0] / shift.jac;
            bad += !(fabsf(f - r.f[0]) <= 1e-4f * r.f[0]);
        }
        int surfaces = 0;
        for (const auto& [dom, r] : paths) {
            surfaces += (r.path >> 10 & 3) == 1;
        }
        failed += bad > 0 || surfaces == 0;
        printf("diffuse limit 1, replayed: %d of %zu differ, %d reconnected at a surface%s\n", bad, paths.size(),
            surfaces, bad > 0 || surfaces == 0 ? "  FAILED" : "");
        // A stored suffix past a prefix of other bounces: paths through a clear sphere around the camera in a bowl
        // open to the sky, replayed with the sphere glass, refract where they passed and lose the bounce the pass
        // left: under 3 bounces none meeting the sky from vertex 3 is in the image of the shift
        paths.clear();
        keeping = &paths;
        const V inside(0, -3, 1);
        scene = {{center, 5, true, {lambert(0.5f, 0)}, 1, 1, false, none},
            {inside, 0.5f, false, {dielectric(1)}, 1, 1, false, none}};
        scene[0].axis = V(0, 0, -1);
        scene[0].cap = -0.5f;
        bounces = 3;
        fkBounceLimits = 0x1F7DF7DFu;
        furnace("bowl past a clear sphere", inside, center, 0.5f, NAN, failed);
        keeping = nullptr;
        scene[1].layer[0] = dielectric(1.5f);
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
        // Filter Glossy: microfacets at least as rough as the blur; at one bounce a mirror shell around a white sphere
        // samples light past its diffuse bounce, blurred under filter 1, alone
        fkBounceLimits = 0x1F7DF7DFu;
        Material rough = mirror;
        rough.coat_roughness = 0.2f;
        rough = blurred(rough, 0.3f);
        int blurs = rough.roughness != 0.3f || rough.coat_roughness != 0.3f || blurred(rough, 0.1f).roughness != 0.3f;
        scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none},
            {center, 4, true, {mirror}, 1, 1, false, none}};
        sun = true;
        bounces = 1;
        int reads[2] = {};
        for (int filtered = 0; filtered < 2; filtered++) {
            fkFilterGlossy = filtered;
            light_reads = 0;
            furnace("mirror shell, filter 0 and 1", camera, center, 0.3f, NAN, failed);
            reads[filtered] = light_reads;
        }
        blurs += !(reads[1] > reads[0]);
        sun = false;
        bounces = 64;
        // A stored suffix a blur reaches is reused by no shift: the bowl's under filter 1 replay onto their own domain
        // to nothing, under none to their own f
        scene = {{center, 5, true, {lambert(0.5f, 0)}, 1, 1, false, none}};
        scene[0].axis = V(0, 0, -1);
        scene[0].cap = -0.5f;
        for (int filtered = 0; filtered < 2; filtered++) {
            fkFilterGlossy = filtered;
            paths.clear();
            keeping = &paths;
            furnace("bowl, filter 0 and 1", inside, center, 0.5f, NAN, failed);
            keeping = nullptr;
            for (const auto& [dom, r] : paths) {
                const uint32_t type = r.path >> 12 & 7, k = r.path >> 5 & 31;
                if ((r.path >> 10 & 3) != 1 || (r.path & 31) <= k || (type != 3 && type != 4)) continue;
                Selection sel = {};
                blurs += (walk_hook(dom, r, true, 1, &sel).f[0] > 0) == bool(filtered);
            }
        }
        // Shifted from a rough metal sphere's pixels into a white sphere's, both in the bowl under filter 1.2: their
        // pairwise MIS as the white pixels' own samples
        paths.clear();
        keeping = &paths;
        scene.push_back({V(-0.6f, 0, 0), 0.5f, false, {lambert(0.8f, 0)}, 1, 1, false, none});
        scene.push_back({V(0.6f, 0, 0), 0.5f, false, {Material{scaled(ONE, 0.8f), ZERO, 0.3f, 1, 0, 1.5f, ONE, ONE, 1,
            ZERO, ZERO, 0.5f, 0, 0, ZERO}}, 1, 1, false, none});
        fkFilterGlossy = 1.2f;
        furnace("spheres in the bowl, filter 1.2", V(0, -2.5f, 0.5f), center, 0.35f, NAN, failed);
        keeping = nullptr;
        double own = 0, pair_se = 0;
        const double paired = pairwise(paths, own, pair_se);
        blurs += !(fabs(paired - own) < 4 * pair_se);
        printf("  white pixels shifted from the metal's %.5f +- %.5f of %.5f\n", paired, pair_se, own);
        fkFilterGlossy = 0;
        failed += blurs > 0;
        printf("filter glossy: %d wrong%s\n", blurs, blurs > 0 ? "  FAILED" : "");
        // Filter Glossy's roughness sqrt(sqrt(1 - p / f) / 2) below density f
        int blur_rows = 0;
        for (const float pdf : {0.1f, 0.6f, 1.1f, 1.3f}) {
            blur_rows += fabs(blurOf(1 / 1.2f, pdf) - sqrt(sqrt(fmax(1 - pdf / 1.2, 0)) / 2)) > 1e-6;
        }
        // Each half of the symmetric check fails a shift alone: the bowl's stored suffixes marked blurred, and their
        // prefixes blurred under filter 1
        scene.resize(1);
        paths.clear();
        keeping = &paths;
        furnace("bowl, no filter", inside, center, 0.5f, NAN, failed);
        keeping = nullptr;
        int suffixes = 0, shifted_blurred[2] = {};
        for (const auto& [dom, r] : paths) {
            const uint32_t type = r.path >> 12 & 7, k = r.path >> 5 & 31;
            if ((r.path >> 10 & 3) != 1 || (r.path & 31) <= k || (type != 3 && type != 4)) continue;
            Reservoir marked = r;
            marked.bounces |= 1u << 31;
            Selection sel = {};
            shifted_blurred[0] += walk_hook(dom, marked, true, 1, &sel).f[0] > 0;
            fkFilterGlossy = 1;
            shifted_blurred[1] += walk_hook(dom, r, true, 1, &sel).f[0] > 0;
            fkFilterGlossy = 0;
            suffixes++;
        }
        blur_rows += suffixes == 0 || shifted_blurred[0] > 0 || shifted_blurred[1] > 0;
        // A volume's phase density blurs a mirror shell past a collision in fog: at one bounce it samples light there
        sun = true;
        bounces = 1;
        camera_fog = {scaled(ONE, 2), scaled(ONE, 2)};
        scene = {{center, 4, true, {mirror}, 1, 1, false, none}};
        int fog_reads[2] = {};
        for (int filtered = 0; filtered < 2; filtered++) {
            fkFilterGlossy = filtered;
            light_reads = 0;
            furnace("mirror shell in fog, filter 0 and 1", camera, center, 0.3f, NAN, failed);
            fog_reads[filtered] = light_reads;
        }
        blur_rows += !(fog_reads[1] > fog_reads[0]);
        // Filter Glossy off (filter POW32) blurs nothing past any density, 0 and below 1 / POW32 too, so neither blurs
        // a material nor marks or fails a shift, blurs() deciding all three
        blur_rows += blurOf(4294967296.0f, 0) != 0 || blurOf(4294967296.0f, 1e-12f) != 0;
        blur_rows += ::blurs(4294967296.0f, 0) || ::blurs(4294967296.0f, 1e-12f) || !::blurs(1, 0);
        fkFilterGlossy = 0;
        camera_fog = none;
        sun = false;
        bounces = 64;
        failed += blur_rows > 0;
        printf("filter glossy rows: %d wrong, %d suffixes, %d and %d shifted, %d and %d light samples%s\n", blur_rows,
            suffixes, shifted_blurred[0], shifted_blurred[1], fog_reads[0], fog_reads[1], blur_rows > 0 ? "  FAILED" : "");
        // Without reflective caustics a glossy shell emitting 1 around a white sphere reflects nothing past its
        // diffuse bounce: exactly the shell's 1, through a clear shell too, which keeps the diffuse bounce; with them
        // more
        fkBounceLimits = 0x1F7DF7DFu;
        sky = 0;
        const Material glossy_glow = {ONE, ONE, 0.3f, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
        scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}, {center, 4, true, {glossy_glow}, 1, 1, false,
            none}};
        int caustic = 0;
        fkCaustics = 2;
        furnace("glossy shell, no reflective caustics", camera, center, 0.3f, 1, failed);
        scene.push_back({center, 2, false, {dielectric(1)}, 1, 1, false, none});
        furnace("  past a clear shell", camera, center, 0.3f, 1, failed);
        scene.pop_back();
        // Its reservoirs reconnected at the shell past the sphere's diffuse bounce, reflected there and on, replayed
        // without reflective caustics, none shifted; with them, all
        paths.clear();
        keeping = &paths;
        fkCaustics = 3;
        caustic += !(furnace("  reflective caustics", camera, center, 0.3f, NAN, failed) > 1.01);
        keeping = nullptr;
        int dropped = 0, kept_lobe[2] = {};
        for (const auto& [dom, r] : paths) {
            if ((r.path >> 10 & 3) != 1 || (r.path >> 18 & 7) != 2 || (r.path >> 15 & 7) != 0
                || (r.path & 31) <= (r.path >> 5 & 31)) continue;
            for (const uint32_t c : {2u, 3u}) {
                fkCaustics = c;
                Selection sel = {};
                kept_lobe[c - 2] += walk_hook(dom, r, true, 1, &sel).f[0] > 0;
            }
            dropped++;
        }
        caustic += kept_lobe[0] > 0 || kept_lobe[1] != dropped || dropped == 0;
        // Without refractive caustics a glass shell around a white sphere and an emitter keeps its reflection: the
        // refractions it drops reach the black sky alone
        scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none},
            {V(0, 2, 0), 0.3f, false, {lambert(0, 5)}, 1, 1, false, none},
            {center, 4, true, {dielectric(1.5f)}, 1, 1, false, none}};
        fkCaustics = 3;
        const double glass = furnace("glass shell, caustics", camera, center, 0.3f, NAN, failed);
        fkCaustics = 1;
        furnace("  no refractive caustics", camera, center, 0.3f, glass, failed);
        fkCaustics = 0;
        caustic += !(furnace("  no caustics", camera, center, 0.3f, NAN, failed) < glass);
        fkCaustics = 3;
        sky = 1;
        failed += caustic > 0;
        printf("caustics: %d and %d of %d replays shifted, %d wrong%s\n", kept_lobe[0], kept_lobe[1], dropped, caustic,
            caustic > 0 ? "  FAILED" : "");
        // Glossy past glossy is kept without caustics: a glossy shell of albedo 0.5 emitting 1 alike with and without;
        // a volume's scattering ends a diffuse bounce's: a white sphere in fog inside it alike too
        sky = 0;
        scene = {{center, 2, true, {Material{scaled(ONE, 0.5f), ONE, 0.3f, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0,
            ZERO}}, 1, 1, false, none}};
        for (const float sigma : {0.0f, 6.0f}) {
            camera_fog = {scaled(ONE, sigma), scaled(ONE, sigma)};
            fkCaustics = 3;
            const double kept = furnace("glossy shell, caustics", V(0, 0, 1.01f), center, 0.3f, NAN, failed);
            fkCaustics = 0;
            furnace("  none", V(0, 0, 1.01f), center, 0.3f, kept, failed);
            scene.push_back({center, 1, false, {lambert(1, 0)}, 1, 1, false, none});
        }
        scene.pop_back();
        camera_fog = none;
        fkCaustics = 3;
        sky = 1;
        // Layer passes count no transparent pass: a coated sphere under the sky alike at transparent limits 0 and 8
        scene = {{center, 1, false, {dielectric(1.5f), lambert(0.8f, 0)}, 2, 1, false, none}};
        fkBounceLimits = 0x087DF7DFu;
        const double coated = furnace("coated sphere, transparent limit 8", camera, center, 0.3f, NAN, failed);
        fkBounceLimits = 0x007DF7DFu;
        furnace("  transparent limit 0", camera, center, 0.3f, coated, failed);
        // No reconnection past a layer pass, which pushes the bounces back uncounted by the transparent passes: none
        // seen through a clear coat over a white sphere in the bowl
        paths.clear();
        keeping = &paths;
        scene = {{center, 5, true, {lambert(0.5f, 0)}, 1, 1, false, none},
            {center, 1, false, {dielectric(1), lambert(0.8f, 0)}, 2, 1, false, none}};
        scene[0].axis = V(0, 0, -1);
        scene[0].cap = -0.5f;
        fkBounceLimits = 0x1F7DF7DFu;
        furnace("clear coat in the bowl", inside, center, 0.2f, NAN, failed);
        keeping = nullptr;
        int coat_reconnections = 0;
        for (const auto& [dom, r] : paths) {
            coat_reconnections += (r.path >> 10 & 3) == 1;
        }
        failed += coat_reconnections > 0;
        printf("  %d reconnections at a surface%s\n", coat_reconnections, coat_reconnections > 0 ? "  FAILED" : "");
        bounces = 64;
        scene = {{center, 4, true, {lambert(0.5f, 1)}, 1, 1, false, none}};
        fkBounceLimits = 0x1F7DF01Fu;
        furnace("glossy limit 0", camera, center, 0.3f, 1, failed);
        // Past a kind's limit a ray passes transparent surfaces still: diffuse limit 0 lights a white sphere in a clear
        // shell by an emitting one
        sky = 0;
        fkBounceLimits = 0x1F7DF7C0u;
        scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none},
            {center, 2, false, {dielectric(1)}, 1, 1, false, none},
            {center, 4, true, {lambert(0, 1)}, 1, 1, false, none}};
        furnace("diffuse limit 0, past a clear shell", camera, center, 0.3f, 1, failed);
        // Translucency is transmission: a translucent sphere's two passes light it under transmission limit 1 alone
        scene[0].layer[0] = Material{ZERO, ZERO, 1, 0, 0, 1, ONE, ONE, 1, ONE, ZERO, 0.5f, 0, 0, ZERO};
        scene.erase(scene.begin() + 1);
        fkBounceLimits = 0x1F7C17C0u;
        furnace("translucent, transmission limit 1", camera, center, 0.3f, 1, failed);
        fkBounceLimits = 0x1F7C07DFu;
        furnace("translucent, transmission limit 0", camera, center, 0.3f, 0, failed);
        // Past T transparent passes the next surface ends the path, T = 0 as 1: an emitter past clear shells
        scene = {{center, 1, false, {lambert(0, 1)}, 1, 1, false, none},
            {center, 1.5f, false, {dielectric(1)}, 1, 1, false, none}};
        fkBounceLimits = 0x007DF7DFu;
        furnace("1 clear shell, transparent limit 0", camera, center, 0.3f, 1, failed);
        scene.push_back({center, 2, false, {dielectric(1)}, 1, 1, false, none});
        for (const uint32_t t : {0u, 1u, 2u}) {
            fkBounceLimits = 0x007DF7DFu | t << 24;
            furnace("2 clear shells, transparent limit 0, 1, 2", camera, center, 0.3f, double(t == 2), failed);
        }
        // A mirror shell of albedo 0.5 emitting 1: glossy limit 2 as 2 bounces, a limit above them as none
        scene = {{center, 4, true, {Material{scaled(ONE, 0.5f), ONE, 0, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0,
            ZERO}}, 1, 1, false, none}};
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
        scene = {{center, 1, false, {dielectric(1)}, 1, 1, true, camera_fog}};
        fkBounceLimits = 0x1F01F7DFu;
        furnace("sun in fog 0.2, volume limit 0", center, V(0, 0, -1), 0, 0.0123111280712487, failed);
        fkBounceLimits = 0x1F05F7DFu;
        furnace("sun in fog 0.2, volume limit 1", center, V(0, 0, -1), 0, 0.014264, failed);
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
        wrong += suffixBounces(marked, prefix, true, false) != (2 | 2u << 24);
        wrong += suffixBounces(marked, prefix, false, false) != (2 | 1u << 6 | 2u << 24);
        wrong += !suffixWithin(prefix, 1 | 2u << 24, 0x1F7DF7C2u) || suffixWithin(prefix, 2 | 2u << 24, 0x1F7DF7C2u);
        wrong += suffixWithin(prefix, 1 | 1u << 24, 0x1F7DF7C2u);
        failed += wrong > 0;
        printf("bounce kinds and limits: %d wrong%s\n", wrong, wrong > 0 ? "  FAILED" : "");
        // Cycles' clamps: sum(|rgb|) <= 3 c, none for c = 0; direct for light sampled at the first vertex and what its
        // bounce meets, transparent passes aside; the clamped colour alone, w_sum as resampled
        const V red(3, 0, 0);
        int clamped = clampContribution(red, 0.5f)[0] != 1.5f || clampContribution(red, 0)[0] != 3;
        clamped += clampContribution(V(-1, 0, 0), 1)[0] != -1 || clampContribution(V(NAN, 1, 0), 0)[0] != 0;
        const Reservoir empty = {};
        const uint32_t kinds[][3] = {{0, 0, 1}, {0, 1, 0}, {1, 1, 1}, {1, 2, 0}, {1, 1 | 1u << 6, 0}, {3, 1u << 12, 1},
            {0, 3u << 24, 1}, {4, 1u << 18, 0}};
        for (const auto& row : kinds) {
            clamped += (withEnd(empty, row[0], 1, ONE, row[1]).bounces >> 30 & 1) != row[2];
        }
        Selection resampling = {};
        resampling.clamps = Vector<float, 2>(1, 0);
        offer(&resampling, withEnd(empty, 0, 1, ONE, 0), V(3, 3, 3));
        clamped += resampling.color[0] != 1 || resampling.w_sum != 3;
        // A shifted sample's f * W clamped before its MIS weight
        Reservoir unit = withEnd(empty, 0, 1, ONE, 0);
        unit.w = 1;
        offerShifted(&resampling, unit, Shift{V(3, 3, 3), 1}, 0.25f);
        clamped += fabsf(resampling.color[0] - 1.25f) > 1e-6f || resampling.clamps[0] != 1;
        // Inside a shell of albedo 0.5 emitting 1, ReSTIR off: an indirect clamp near 0 leaves the direct 0.5;
        // resampled, the reservoirs alike under any clamp; an emitter of 5 seen directly clamped to 1
        sky = 0;
        sun = false;
        camera_fog = none;
        fkBounceLimits = 0x1F7DF7DFu;
        scene = {{center, 4, true, {lambert(0.5f, 1)}, 1, 1, false, none}};
        summing = true;
        clamps = Vector<float, 2>(0, 1e-6f);
        furnace("shell, indirect clamp 1e-6", camera, center, 0.3f, 0.5, failed);
        summing = false;
        std::vector<std::pair<Domain, Reservoir>> kept[2];
        for (int run = 0; run < 2; run++) {
            clamps = Vector<float, 2>(0.1f * run, 0.1f * run);
            keeping = &kept[run];
            furnace("shell, clamps 0 and 0.1, resampled", camera, center, 0.3f, NAN, failed);
        }
        keeping = nullptr;
        for (size_t i = 0; i < kept[0].size(); i++) {
            clamped += memcmp(&kept[0][i].second, &kept[1][i].second, sizeof(Reservoir)) != 0;
        }
        seen = true;
        clamps = Vector<float, 2>(1, 0);
        scene[0].layer[0] = lambert(0, 5);
        furnace("emitter of 5 seen, direct clamp 1", camera, center, 0.3f, 1, failed);
        seen = false;
        clamps = Vector<float, 2>(0, 0);
        sky = 1;
        failed += clamped > 0;
        printf("clamps: %d wrong%s\n", clamped, clamped > 0 ? "  FAILED" : "");
        sun = false;
        camera_fog = none;
        sky = 1;
        fkBounceLimits = 0x1F7DF7DFu;
        scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
    }
    {
        // A world reading the ray's kind lights a glossy sphere alike through its sky samples and its escapes
        lobe_world = true;
        scene[0].layer[0] = Material{ONE, ZERO, 0.4f, 0, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
        const double sampled = furnace("glossy sphere, world by ray kind, sky sampled", camera, center, 0.3f, NAN, failed),
            sampled_se = furnace_se;
        cdf = false;
        const double escaped = furnace("  sky unsampled", camera, center, 0.3f, NAN, failed);
        const bool alike = fabs(sampled - escaped) < 4 * hypot(sampled_se, furnace_se);
        failed += !alike;
        printf("world by ray kind: sampled and escaped %s%s\n", alike ? "agree" : "differ", alike ? "" : "  FAILED");
        // A world reading no Light Path keeps main's walk bit for bit, its stored sky radiance the world times the
        // transmittance: two diffuse spheres side by side under a sky of 0.7, sampled
        cdf = true, lobe_world = false, sky = 0.7f, digest = 1469598103934665603ull, unit_normals = false;
        scene[0].layer[0] = lambert(0.8f, 0);
        scene.push_back({V(1.5f, 0, 0), 0.6f, false, {lambert(0.8f, 0)}, 1, 1, false, none});
        furnace("two diffuse spheres, sky 0.7", camera, center, 0.3f, NAN, failed);
        scene.pop_back();
        const bool kept_main = digest == UNMARKED_DIGEST;
        failed += !kept_main;
        printf("world reading no Light Path: walk %s main's (digest %016llx)%s\n", kept_main ? "equals" : "differs from",
            (unsigned long long)digest, kept_main ? "" : "  FAILED");
        sky = 1, scene[0].layer[0] = lambert(1, 0);
    }
    {
        // Paths ending at the sky from a glossy sphere, replayed with it as hair under a world reading the ray's kind
        // and one reading none: its sky lobes by the facets main draws there
        lobe_world = true;
        scene.push_back({V(1.5f, 0, 0), 0.6f, false, {Material{ONE, ZERO, 0.4f, 0, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO,
            0.5f, 0, 0, ZERO}}, 1, 1, false, none});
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
        bounces = 30, sky = 0, scene = {{center, 4, true, {lambert(0.9f, 1)}, 1, 1, false, none}};
        const double truth = 9 * (1 - pow(0.9, 30)), closed = furnace("closed furnace, 30 bounces", center,
            V(center.x + 1, center.y, center.z), 0.3f, NAN, failed);
        const bool sums = fabs(closed - truth) < 4 * furnace_se;
        failed += !sums;
        printf("  of %.5f%s\n", truth, sums ? "" : "  FAILED");
        scene = kept_scene, sky = kept_sky, bounces = kept_bounces;
    }
    {
        // White and coloured metal by their rebounces, limited per view: never above what they receive (1 and 4 standard
        // errors) and not below the values measured with the limit, less 0.002 and 4 standard errors
        const float ROUGHNESS[3] = {0.25f, 0.5f, 1};
        const float COLOR[3] = {0.9f, 0.5f, 0.2f};
        const double LOWER[3][4] = {{0.9941, 0.8953, 0.4973, 0.1989}, {0.9936, 0.8903, 0.4738, 0.1825},
            {0.9160, 0.7175, 0.2543, 0.0800}};
        int off = 0;
        for (int k = 0; k < 3; k++) for (int c = 0; c < 4; c++) {
            const V albedo = c == 0 ? ONE : V(COLOR[0], COLOR[1], COLOR[2]);
            scene[0].layer[0] = Material{albedo, ZERO, ROUGHNESS[k], 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0,
                ZERO};
            furnace_channel = c == 0 ? 0 : c - 1;
            char name[64];
            snprintf(name, sizeof name, "  metal %s r%g channel %d", c == 0 ? "white" : "coloured", ROUGHNESS[k],
                furnace_channel);
            const double mean = furnace(name, camera, center, 0.3f, NAN, failed);
            off += mean > 1 + 4 * furnace_se || mean < LOWER[k][c] - 0.002 - 4 * furnace_se;
        }
        furnace_channel = 0, scene[0].layer[0] = lambert(1, 0);
        failed += off > 0;
        printf("metal rebounces: %d of 12 rows above 1 or below their measured value%s\n", off, off > 0 ? "  FAILED" : "");
    }
    // A white sheen over it drawn as its own lobe, reconnected and replayed by ReSTIR
    scene[0].layer[0].sheen = ONE, scene[0].layer[0].sheen_roughness = 0.5f;
    furnace("white sheen, ReSTIR off", camera, center, 0.3f, 1, failed);
    summing = false;
    furnace("white sheen", camera, center, 0.3f, 1, failed);
    scene[0].layer[0] = lambert(1, 0);
    scene[0].coverage = 0.3f;
    furnace("white sphere covered at 0.3", camera, center, 0.3f, 1, failed);
    scene[0].layer[0] = lambert(0, 0);
    furnace("black sphere covered at 0.3", camera, center, 0.3f, 0.49, failed);
    scene = {{center, 1, false, {dielectric(1.5f), dielectric(1.5f)}, 2, 1, false, none}};
    furnace("coat over glass", camera, center, 0.3f, 1, failed);
    {
        // The coat lobe against the exported layer of the same coat, tinted (0.9, 0.6, 0.3) per crossing over glass
        // 1.5, the layer's glass of the tint squared, sqrt(albedo) per crossing: the blue channel seen straight on
        // (cosine 1) and at the rim (cosine 0.19); a rough 2.0 coat over 1.5 glass returns all it receives once the
        // light it traps inside has the bounces to leave
        Material layer = dielectric(1.5f), lobe = dielectric(1.5f);
        layer.albedo = V(0.81f, 0.36f, 0.09f);
        lobe.coat = 1, lobe.coat_roughness = 0, lobe.coat_ior = 1.5f, lobe.coat_tint = V(0.9f, 0.6f, 0.3f);
        furnace_channel = 2;
        for (const float rim : {0.0f, 1.04f}) {
            scene = {{center, 1, false, {layer, dielectric(1.5f)}, 2, 1, false, none}};
            const double layered = furnace("tinted coat over glass, layer", camera, V(rim, 0, 0), 0.002f, NAN, failed),
                layered_se = furnace_se;
            scene = {{center, 1, false, {lobe}, 1, 1, false, none}};
            const double lobed = furnace("  coat lobe", camera, V(rim, 0, 0), 0.002f, NAN, failed);
            const bool near = fabs(lobed - layered) < fmax(4 * hypot(layered_se, furnace_se), 0.01);
            failed += !near;
            printf("tinted coat over glass at %s: lobe %.4f, layer %.4f%s\n", rim > 0 ? "the rim" : "the center",
                lobed, layered, near ? "" : "  FAILED");
        }
        furnace_channel = 0;
        lobe.coat_tint = ONE, lobe.coat_roughness = 0.3f, lobe.coat_ior = 2.0f;
        scene = {{center, 1, false, {lobe}, 1, 1, false, none}};
        bounces = 1024;
        summing = true;
        furnace("rough coat 2.0 over glass 1.5", camera, center, 0.3f, 1, failed);
        summing = false;
        bounces = 64;
    }
    // Each wavelength's weights integrate to white: a dispersive glass in the white sky keeps 1 in red, the channel
    // with the most negative weight
    Material dispersive = dielectric(1.5f);
    dispersive.dispersion = 0.2f;
    scene = {{center, 1, false, {dispersive}, 1, 1, false, none}};
    furnace("dispersive glass", camera, center, 0.3f, 1, failed);
    summing = true;
    furnace("dispersive glass, ReSTIR off", camera, center, 0.3f, 1, failed);
    summing = false;
    // Rough over a red ball, offers of different colours along a path: the resampled f * W against the summed offers
    scene[0].layer[0].roughness = 0.3f;
    Material red = lambert(1, 0);
    red.albedo = V(0.8f, 0.2f, 0.05f);
    scene.push_back({center, 0.5f, false, {red}, 1, 1, false, none});
    summing = true;
    const double summed = furnace("dispersive glass on red, summed", camera, center, 0.3f, NAN, failed);
    const double summed_se = furnace_se;
    summing = false, resampled = true;
    const double chosen = furnace("  resampled", camera, center, 0.3f, NAN, failed);
    resampled = false;
    const bool agree = fabs(chosen - summed) < 4 * sqrt(summed_se * summed_se + furnace_se * furnace_se);
    failed += !agree;
    printf("dispersive glass on red: resampled %.5f, summed %.5f%s\n", chosen, summed, agree ? "" : "  FAILED");
    scene = {{center, 1, false, {dielectric(1)}, 1, 1, true, fog}};
    scatters_checked = true;
    furnace("medium of albedo 1", camera, center, 0.3f, 1, failed);
    scatters_checked = false;
    scene[0].volume.g = 0.8f;
    furnace("medium of albedo 1 scattering forward", camera, center, 0.3f, 1, failed);
    scene = {{center, 1, false, {dielectric(1)}, 1, 1, false, none}, {center, 0.5f, false, {lambert(1, 0)}, 1, 1, false,
        none}};
    furnace("white sphere in a shell", camera, center, 0.15f, 1, failed);
    scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}, {V(0, 0, 3.2f), 2, false, {dielectric(1)}, 1, 1,
        false, none}};
    furnace("white sphere beside a shell", V(2.2f, 0, 0.6f), V(0, 0, 0.6f), 0.1f, 1, failed);
    // Clear shell of radius 1 about the camera, absorbing outside medium, walls emitting 1 at radius 10: exp(-0.1 * 9)
    world = {ZERO, scaled(ONE, 0.1f)}, sky = 0;
    scene = {{center, 10, true, {lambert(0, 1)}, 1, 1, false, none},
        {center, 1, false, {dielectric(1)}, 1, 1, true, none}};
    furnace("walls past a shell, outside absorbing", center, V(0, 0, 1), 3.14159265f, exp(-0.9), failed);
    world = none, sky = 1;
    failed += outside_asked == 0 || outside_misfits > 0;
    printf("outside medium: %d asked, %d off the face left%s\n", outside_asked, outside_misfits,
        outside_asked == 0 || outside_misfits > 0 ? "  FAILED" : "");
    scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
    camera_fog = {ZERO, scaled(ONE, 0.5f)};
    furnace("white sphere in an absorber", camera, center, 0.3f, 1, failed, 0.5f);
    camera_fog = none;
    scene = {{center, 1, true, {lambert(0.5f, 1)}, 1, 1, false, none}};
    furnace("inside walls of albedo 0.5", center, V(0, 0, 1), 3.14159265f, 1, failed);
    scene = {{center, 1, false, {lambert(0.5f, 1)}, 1, 1, false, none}};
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
            scene = {{center, 1, false, {dielectric(1)}, 1, 1, true, camera_fog}};
            snprintf(name, sizeof name, "sun in fog %.1f %s", sigma, kind);
            furnace(name, center, V(0, 0, -1), 0, in_scattered, failed);
            sun = false, seen = true;
            scene = {{center, 1, true, {lambert(0, 1)}, 1, 1, false, none}};
            snprintf(name, sizeof name, "walls in fog %.1f %s", sigma, kind);
            furnace(name, center, V(0, 0, -1), 0, exp(-double(sigma)), failed);
        }
    }
    // Single and double scattering: 0.0123111 + 0.001953, the double by Monte Carlo
    bounces = 1, sun = true, seen = false, varying = summing = false;
    camera_fog = {scaled(ONE, 0.2f), scaled(ONE, 0.2f)};
    scene = {{center, 1, false, {dielectric(1)}, 1, 1, true, camera_fog}};
    furnace("sun in fog 0.2, bounces 1", center, V(0, 0, -1), 0, 0.014264, failed);
    // (s / 4 pi) int_0^T exp(-s (t + sqrt(1 - t^2) - x)) dt at the camera's x, by scipy's quad
    bounces = 0;
    camera_fog = {scaled(ONE, 10), scaled(ONE, 10)};
    scene = {{center, 1, false, {dielectric(1)}, 1, 1, true, camera_fog}};
    checking = true;
    furnace("sun in fog by its face", V(1 - 0.5e-4f, 0, 0), V(1 - 0.5e-4f, 0, -1), 0, 0.00757074921909657, failed);
    checking = false;
    // Black shell covered at 0.5 around an emitter of 1: 0.5 without a bounce too, its pass the last vertex's BSDF ray
    bounces = 0, sky = 0, sun = false, camera_fog = none;
    scene = {{center, 2, false, {lambert(0, 0)}, 1, 0.5f, false, none}, {center, 1, false, {lambert(0, 1)}, 1, 1, false,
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
        scene = {{center, 2, inward, {lambert(0, 0)}, 1, 0.5f, false, none}, {center, 1, false, {lambert(1, 0)}, 1, 1,
            false, none}};
        snprintf(name, sizeof name, "sphere in a cutout%s", turn);
        furnace(name, V(0, 0, 5), center, 0.1f, 0.25, failed);
        scene[1] = {center, 1, false, {ball}, 1, 1, true, none};
        snprintf(name, sizeof name, "absorber in a cutout%s", turn);
        furnace(name, V(0, 0, 5), center, 0.1f, 0.0685110023574737, failed);
    }
    Material ball = dielectric(1);
    ball.absorption = scaled(ONE, 0.5f);
    scene = {{center, 1, false, {ball}, 1, 0.5f, true, none}};
    furnace("cutout absorber", V(0, 0, 5), center, 0.1f, 4 * 0.0685110023574737, failed);
    // Emitter of 1 inside each, seen straight: 0 hidden; visible 1, 1, 1 and e^-0.6
    bounces = 4, sky = 0, sun = false, camera_fog = none;
    for (int restir = 0; restir < 2; restir++) {
        summing = !restir;
        for (int k = 0; k < 4; k++)
            for (int hide = 0; hide < 2; hide++) {
                const Shape front = k == 1 ? Shape{center, 2, false, {lambert(0, 0)}, 1, 0, false, none}
                    : Shape{center, k == 3 ? 1.6f : 2, false, {dielectric(1)}, 1, 1, k >= 2,
                        k == 3 ? Medium{ZERO, ONE} : none};
                scene = {front, {center, 1, false, {lambert(0, 1)}, 1, 1, false, none, hide == 1}};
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
    scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}, {V(0, 2.2f, 0), 1, false, {lambert(0, 1)}, 1, 1,
        false, none}};
    twins("hidden emitter after a bounce", V(0, 0, 5), center, 0.1f, 1);
    camera_fog = {scaled(ONE, 0.3f), scaled(ONE, 0.3f)};
    scene = {{center, 10, true, {lambert(0, 0)}, 1, 1, false, none}, {V(0, 3, 0), 1, false, {lambert(0, 1)}, 1, 1,
        false, none}, {V(0, 3, 0), 1.5f, false, {dielectric(1)}, 1, 1, false, none}};
    twins("hidden emitter after fog", center, V(0, 0, 1), 0.1f, 1);
    camera_fog = none;
    scene = {{center, 2, false, {dielectric(1.5f)}, 1, 1, false, none}, {center, 1, false, {lambert(0, 1)}, 1, 1, false,
        none}};
    twins("hidden emitter through glass 1.5", V(0, 0, 5), center, 0.1f, 1);
    scene = {{center, 2, false, {dielectric(1)}, 1, 1, true, {scaled(ONE, 0.3f), scaled(ONE, 0.3f)}},
        {V(0, 3.5f, 0), 1, false, {lambert(0, 1)}, 1, 1, false, none}};
    twins("hidden emitter past fog in a clear shell", V(0, 0, 5), center, 0.1f, 1);
    // Light shell glowing L / 2 on each side: L = 1 from outside, 0.5 from inside
    bounces = 4, sky = 0, sun = false, camera_fog = none, seen = true;
    for (int restir = 0; restir < 2; restir++) {
        summing = !restir;
        Material glow = dielectric(1);
        glow.emissive = scaled(ONE, 0.5f);
        scene = {{center, 1, false, {glow}, 1, 1, false, none}};
        furnace(restir ? "light shell from outside" : "light shell from outside, ReSTIR off", V(0, 0, 5), center, 0, 1,
            failed);
        furnace(restir ? "light shell from inside" : "light shell from inside, ReSTIR off", center, V(0, 0, 1), 0, 0.5,
            failed);
    }
    // Only the top layer emits: a glowing layer under a clear one dark from outside
    Material glow = dielectric(1);
    glow.emissive = scaled(ONE, 0.5f);
    scene = {{center, 1, false, {dielectric(1), glow}, 2, 1, false, none}};
    furnace("glowing lower layer under a clear top", V(0, 0, 5), center, 0, 0, failed);
    summing = seen = false;
    // Light from below a face never reaches it: 0
    for (const float degrees : {0.0f, 15.0f, 30.0f, 50.0f, 60.0f, 75.0f}) {
        const float tilt = degrees / 57.29578f;
        const V g(-sinf(tilt / 2), 0, cosf(tilt / 2));
        char name[64];
        scene = {{scaled(g, -1000), 1000, false, {lambert(1, 0)}, 1, 1, false, none}};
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
    scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
    scene[0].tilt = 1.2566371f;
    furnace("white sphere, smooth normals tilted 72 deg", camera, center, 0.3f, 1, failed);
    bounces = 64, sky = 1, sun = false, camera_fog = none, seen = false, own_skips = 0, hair_connects = 0, cdf = false;
    scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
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
        scene = {{ZERO, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
        scene[0].hair = true, scene[0].tilt = tilt;
        furnace(tilt == 0 ? "hair under the sun, its normal toward it" : "hair under the sun, its normal away",
            scaled(p, 5), p, 0.001f, 0.25 / 3.14159265, failed);
    }
    // Rough glass cap lit from behind: its BSDF straight through times 1e8 / d^2
    {
        Material glass = dielectric(1.5f);
        glass.roughness = 0.6f;
        scene = {{ZERO, 1, false, {glass}, 1, 1, false, none}};
        scene[0].axis = V(-1, 0, 0), scene[0].cap = 0.95f;
        const V through(1, 0, 0), face(-1, 0, 0);
        const Vector<float, 2> eta = vertexEta(glass, 1);
        const double reach = 1e4 + 1 - 1e-4, f = faceBSDF(through, through, face, face, glass, eta.x, eta.y, 0).x;
        furnace("rough glass lit from behind", V(-5, 0, 0), V(-1, 0, 0), 0, f * 1e8 / (reach * reach), failed);
    }
    bounces = 64, sun = false;
    sky = 0;
    scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}, {V(0, 0, -2.5f), 1, false, {lambert(0, 1)}, 1, 1,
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
        const bool off = !(fabs(sampled - escaped) < 4 * sqrt(sampled_se * sampled_se + furnace_se * furnace_se));
        failed += off;
        printf("%s: sampled %.5f, unsampled %.5f%s\n", name, sampled, escaped, off ? "  FAILED" : "");
    };
    for (const float sigma : {0.0f, 0.5f}) {
        const Medium absorber = {ZERO, scaled(ONE, sigma)};
        char name[64];
        camera_fog = absorber;
        scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none},
            {center, 3, false, {dielectric(1)}, 1, 1, true, absorber}};
        snprintf(name, sizeof name, "sky in fog %.1f", sigma);
        sky_twins(name, V(0, 0, 2), center);
        camera_fog = none;
        Material translucent = lambert(0.5f, 0);
        translucent.translucent = scaled(ONE, 0.5f);
        scene = {{center, 1, false, {translucent}, 1, 0.5f, true, absorber}};
        snprintf(name, sizeof name, "sky into a translucent absorber %.1f", sigma);
        sky_twins(name, camera, center);
    }
    // White sphere under a sky of 1 drawn from one cell
    scene = {{center, 1, false, {lambert(1, 0)}, 1, 1, false, none}};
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
    const Material metal = {scaled(ONE, 0.9f), ZERO, 0.3f, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    const std::vector<Shape> mixed = {{center, 1, false, {metal}, 1, 0.6f, false, none},
        {V(0, -0.2f, -1.5f), 1.2f, false, {lambert(0.7f, 0)}, 1, 1, false, none},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, {lambert(0.5f, 2)}, 1, 1, false, none},
        {center, 2, false, {dielectric(1), dielectric(1)}, 2, 1, false, none}};
    failed += waved(center, none, " of metal, glass layers and partial coverage", &mixed);
    // and in thin fog, the camera's segment and the walk's scattering vertices suspended between surfaces and resumed
    const Medium thin = {scaled(ONE, 0.1f), scaled(ONE, 0.1f)};
    const std::vector<Shape> thinned = {{center, 1, false, {metal}, 1, 0.6f, false, thin},
        {V(0, -0.2f, -1.5f), 1.2f, false, {lambert(0.7f, 0)}, 1, 1, false, thin},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, {lambert(0.5f, 2)}, 1, 1, false, thin}};
    camera_fog = thin;
    failed += waved(center, thin, " in thin fog", &thinned);
    camera_fog = none;
    // and a fog ball the camera sees, a floor under it: paths suspended within and past its medium, resumed there
    const std::vector<Shape> fog_ball = {{center, 1, false, {dielectric(1)}, 1, 1, true, fog},
        {V(0, -0.2f, -1.5f), 1.2f, false, {lambert(0.7f, 0)}, 1, 1, false, none},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, {lambert(0.5f, 2)}, 1, 1, false, none}};
    failed += waved(center, none, " of a fog ball", &fog_ball);
    // Regenerated paths under Cycles' light paths: a rough metal sphere of partial coverage, its transparent passes
    // pushing the bounces back, inside a shell of two clear layers, before a white wall, under bounce limits by kind,
    // both clamps, Filter Glossy and no caustics, each item bit for bit its own launch's, each path's state begun anew
    // where it regenerates
    const std::vector<Shape> lit = {{center, 1, false, {metal}, 1, 0.6f, false, none},
        {V(0, -0.2f, -1.5f), 1.2f, false, {lambert(0.7f, 0)}, 1, 1, false, none},
        {V(1.2f, 0.8f, 0.5f), 0.4f, false, {lambert(0.5f, 2)}, 1, 1, false, none},
        {center, 2, false, {dielectric(1), dielectric(1)}, 2, 1, false, none}};
    fkBounceLimits = (0x1F7DF7DFu & ~0xFFFu) | 2u | 3u << 6;
    fkClampDirect = 0.6f, fkClampIndirect = 0.4f, fkFilterGlossy = 1, fkCaustics = 0;
    failed += regenerated(center, none, " under light paths", &lit);
    // and suspended at every loop head and resumed, the bounces counted by kind, Filter Glossy's density and the
    // diffuse bounce caustics keep carried across each suspension
    failed += waved(center, none, " under light paths", &lit);
    fkBounceLimits = 0x1F7DF7DFu, fkClampDirect = fkClampIndirect = fkFilterGlossy = 0, fkCaustics = 3;
    // and at 2 bounces alone, which the sphere's and the shell's transparent passes push back path by path
    failed += regenerated(center, none, " past transparent passes", &lit, 2);
    // Bounce-0 (NOISE_FIRST) Owen-scrambled Sobol stratification: 1D and 2D unique strata at N = 16, 64, 256,
    // draw vs drawPair equality, and dim-2 joint stratification for NOISE_LIGHT_PICK (with LIGHT_U/V) and NOISE_RR
    {
        static const uint32_t NOISE_FIRST = 1u << 22u, NOISE_SECOND = 0x80000000u;
        static const uint32_t TRIPLES[2][2] = {{5u, 4u}, {3u, 8u}};
        static const char* const TAG[2] = {"", "  FAILED"};
        int sobol_bad = 0;
        const Vector<uint32_t, 2> pixel(17u, 29u);
        for (const auto& t : TRIPLES) {
            const uint32_t v0 = t[0], v1 = t[0] | NOISE_SECOND, v2 = t[1];
            for (const uint32_t side : {4u, 8u, 16u}) {
                const uint32_t n = side * side, half = side / 2u;
                std::vector<uint32_t> s0(n), s1(n), s2(n), s2d(n), j012(n / 2u), j021(n / 2u);
                for (uint32_t k = 0; k < n; k++) {
                    const uint32_t orig = noiseOrigin(pixel, k);
                    const uint32_t addr = noiseAddress(orig, 0u);
                    sobol_bad += (addr & NOISE_FIRST) == 0u || (noiseAddress(orig, 1u) & NOISE_FIRST) != 0u;
                    const Vector<float, 2> uv = drawPair(addr, v0);
                    const Random r0 = draw(addr, v0), r1 = draw(addr, v1), r2 = draw(addr, v2);
                    sobol_bad += uv.x != r0.value || uv.y != r1.value || r0.state != addr;
                    const uint32_t b0 = uint32_t(r0.value * n), b1 = uint32_t(r1.value * n), b2 = uint32_t(r2.value * n);
                    const uint32_t c2d = uint32_t(uv.x * side) + uint32_t(uv.y * side) * side;
                    const uint32_t c012 = uint32_t(uv.x * half) + (uint32_t(uv.y * half) + uint32_t(r2.value * 2u) * half) * half;
                    const uint32_t c021 = uint32_t(uv.x * half) + (uint32_t(r2.value * half) + uint32_t(uv.y * 2u) * half) * half;
                    if (b0 < n && b1 < n && b2 < n && c2d < n && c012 < n / 2u && c021 < n / 2u)
                        s0[b0]++, s1[b1]++, s2[b2]++, s2d[c2d]++, j012[c012]++, j021[c021]++;
                    else sobol_bad++;
                }
                for (uint32_t i = 0; i < n; i++) sobol_bad += s0[i] != 1u || s1[i] != 1u || s2[i] != 1u || s2d[i] != 1u;
                for (uint32_t i = 0; i < n / 2u; i++) sobol_bad += j012[i] != 2u || j021[i] != 2u;
            }
        }
        failed += sobol_bad > 0;
        printf("bounce-0 sobol stratification: %d misfits%s\n", sobol_bad, TAG[sobol_bad > 0]);
    }
    return failed;
}
