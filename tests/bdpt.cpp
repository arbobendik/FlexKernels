// Bidirectional path tracing against the unidirectional walk on a small Cornell box of triangles, on the CPU
// build/bdpt-cpu [scene=abcde|all] [spp=256] [mode=compare|pt|bdpt] [size=24] [paths=1] [bounces=8] [out=DIR]
// Scenes: a the empty box, b a rough metal block in it, c a smooth glass block, d the light 10 times smaller across at
// 100 times the emission, e a smooth glass ball of flat triangles. Each frame renders every pixel once by
// pt_initial_hook (restir_initial with ReSTIR off, the walk through walkCallable) or bdpt_hook at paths() samples per
// pixel; a pixel's frame value is its addColor plus the splats landing on it, so that per pixel, per 4 x 4 block and
// over the image the frames give means and standard errors, splats' correlations between pixels included
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <chrono>
#include <string>
#include <vector>
#include <algorithm>
#include <array>
#include <sys/stat.h>
#include "pathtracer.cpp"

using V = Vector<float, 3>;
using V2 = Vector<float, 2>;
using I2 = Vector<int32_t, 2>;
using U2 = Vector<uint32_t, 2>;
using U4 = Vector<uint32_t, 4>;
static const uint32_t NONE = 0xFFFFFFFFu;
static const float PI_F = 3.14159265f;
static const V ZERO(0, 0, 0), ONE(1, 1, 1);
static const Hit NO_HIT = {V2(0, 0), NONE, 0, 0, 0};
static V vec(double x, double y, double z) { return V(float(x), float(y), float(z)); }
static float dotv(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static V scaled(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }
static V crossv(V a, V b) { return V(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x); }
static float lengthv(V a) { return sqrtf(dotv(a, a)); }
static V unit(V a) { return scaled(a, 1 / lengthv(a)); }

// ---- Scene: instance 0 the walls, 1 the light, 2 the object; flat triangles, geometry_n = smooth_n
static Material lambert(V albedo, float emits = 0) {
    return Material{albedo, scaled(ONE, emits), 1, 0, 0, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
static Material metal(V albedo, float roughness) {
    return Material{albedo, ZERO, roughness, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
static Material glass(float ior) { return Material{ONE, ZERO, 0, 0, 1, ior, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO}; }
// Corners a, b, c, unit face normal n (cross(b - a, c - a)), instance and its triangle within it
struct Tri { V a, b, c, n; uint32_t instance, local; Material m; };
static std::vector<Tri> tris;
static std::vector<uint32_t> offsets;  // First global triangle of each instance
static V environment_color = ZERO;     // Black world: ambient and missed rays
static bool emissive(const Tri& t) { return t.m.emissive.x + t.m.emissive.y + t.m.emissive.z > 0; }
// A triangle facing hint
static void addTri(uint32_t instance, V a, V b, V c, const Material& m, V hint) {
    while (offsets.size() <= instance) offsets.push_back(uint32_t(tris.size()));
    V n = unit(crossv(b - a, c - a));
    if (dotv(n, hint) < 0) std::swap(b, c), n = scaled(n, -1);
    uint32_t local = uint32_t(tris.size()) - offsets[instance];
    tris.push_back({a, b, c, n, instance, local, m});
}
static void addQuad(uint32_t instance, V a, V b, V c, V d, const Material& m, V hint) {
    addTri(instance, a, b, c, m, hint), addTri(instance, a, c, d, m, hint);
}
// A box of half sizes h about center, turned by angle about y, faces outward
static void addBox(uint32_t instance, V center, V h, float angle, const Material& m) {
    V corner[8];
    for (int i = 0; i < 8; i++) {
        const float x = i & 1 ? h.x : -h.x, y = i & 2 ? h.y : -h.y, z = i & 4 ? h.z : -h.z;
        corner[i] = center + V(x * cosf(angle) + z * sinf(angle), y, -x * sinf(angle) + z * cosf(angle));
    }
    const int faces[6][4] = {{0, 1, 3, 2}, {4, 5, 7, 6}, {0, 1, 5, 4}, {2, 3, 7, 6}, {0, 2, 6, 4}, {1, 3, 7, 5}};
    for (auto& f : faces) {
        const V mid = scaled(corner[f[0]] + corner[f[1]] + corner[f[2]] + corner[f[3]], 0.25f);
        addQuad(instance, corner[f[0]], corner[f[1]], corner[f[2]], corner[f[3]], m, mid - center);
    }
}
// An icosahedron subdivided levels times onto the sphere, faces outward
static void addBall(uint32_t instance, V center, float radius, int levels, const Material& m) {
    const float g = (1 + sqrtf(5)) / 2;
    std::vector<V> v = {V(-1, g, 0), V(1, g, 0), V(-1, -g, 0), V(1, -g, 0), V(0, -1, g), V(0, 1, g), V(0, -1, -g),
        V(0, 1, -g), V(g, 0, -1), V(g, 0, 1), V(-g, 0, -1), V(-g, 0, 1)};
    std::vector<std::array<V, 3>> f;
    const int ico[20][3] = {{0, 11, 5}, {0, 5, 1}, {0, 1, 7}, {0, 7, 10}, {0, 10, 11}, {1, 5, 9}, {5, 11, 4},
        {11, 10, 2}, {10, 7, 6}, {7, 1, 8}, {3, 9, 4}, {3, 4, 2}, {3, 2, 6}, {3, 6, 8}, {3, 8, 9}, {4, 9, 5},
        {2, 4, 11}, {6, 2, 10}, {8, 6, 7}, {9, 8, 1}};
    for (auto& t : ico) f.push_back({unit(v[t[0]]), unit(v[t[1]]), unit(v[t[2]])});
    for (int l = 0; l < levels; l++) {
        std::vector<std::array<V, 3>> next;
        for (auto& t : f) {
            const V ab = unit(t[0] + t[1]), bc = unit(t[1] + t[2]), ca = unit(t[2] + t[0]);
            next.push_back({t[0], ab, ca}), next.push_back({ab, t[1], bc}), next.push_back({ca, bc, t[2]}),
                next.push_back({ab, bc, ca});
        }
        f = next;
    }
    for (auto& t : f)
        addTri(instance, center + scaled(t[0], radius), center + scaled(t[1], radius), center + scaled(t[2], radius), m,
            t[0] + t[1] + t[2]);
}
static void buildLightTree();
// The box [-1, 1]^3 open toward +z, the light a square of side `side` just below the ceiling facing down
static void buildScene(char id) {
    tris.clear(), offsets.clear();
    const Material white = lambert(V(0.7f, 0.7f, 0.7f)), red = lambert(V(0.6f, 0.06f, 0.06f)),
        green = lambert(V(0.1f, 0.5f, 0.1f));
    addQuad(0, V(-1, -1, -1), V(1, -1, -1), V(1, -1, 1), V(-1, -1, 1), white, V(0, 1, 0));  // Floor
    addQuad(0, V(-1, 1, -1), V(1, 1, -1), V(1, 1, 1), V(-1, 1, 1), white, V(0, -1, 0));     // Ceiling
    addQuad(0, V(-1, -1, -1), V(1, -1, -1), V(1, 1, -1), V(-1, 1, -1), white, V(0, 0, 1));  // Back
    addQuad(0, V(-1, -1, -1), V(-1, 1, -1), V(-1, 1, 1), V(-1, -1, 1), red, V(1, 0, 0));    // Left
    addQuad(0, V(1, -1, -1), V(1, 1, -1), V(1, 1, 1), V(1, -1, 1), green, V(-1, 0, 0));     // Right
    const float side = id == 'd' ? 0.05f : 0.5f, emits = id == 'd' ? 1500 : 15, s = side / 2, y = 0.995f;
    addQuad(1, V(-s, y, -s), V(s, y, -s), V(s, y, s), V(-s, y, s), lambert(ZERO, emits), V(0, -1, 0));
    if (id == 'b') addBox(2, V(-0.3f, -0.4f, -0.3f), V(0.3f, 0.6f, 0.3f), 0.35f, metal(V(0.9f, 0.7f, 0.5f), 0.3f));
    if (id == 'c') addBox(2, V(0.3f, -0.65f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, glass(1.5f));
    if (id == 'f') addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, glass(1.5f));
    if (id == 'g') addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, metal(V(0.9f, 0.9f, 0.9f), 0.0f));
    if (id == 'h') { Material m = glass(1.5f); m.roughness = 0.3f; addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, m); }
    if (id == 'i') addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, glass(1.0001f));
    if (id == 'e') addBall(2, V(0.1f, -0.55f, 0.1f), 0.45f, 2, glass(1.5f));
    buildLightTree();
}

// ---- Light tree over the emissive triangles, depth first: first child n + 1, second lightSecond(n)
struct Node { LightBounds b; U4 leaf; uint32_t second; };
static std::vector<Node> nodes;
static std::vector<uint64_t> trails;     // By global triangle: bit d set where the way down took the second child
static std::vector<uint32_t> leaf_nodes; // By global triangle: its leaf, NONE if not emissive
static V minv(V a, V b) { return V(fminf(a.x, b.x), fminf(a.y, b.y), fminf(a.z, b.z)); }
static V maxv(V a, V b) { return V(fmaxf(a.x, b.x), fmaxf(a.y, b.y), fmaxf(a.z, b.z)); }
static uint32_t buildNode(std::vector<uint32_t> ids, int depth, uint64_t trail) {
    const uint32_t n = uint32_t(nodes.size());
    nodes.push_back({});
    if (ids.size() == 1) {
        const Tri& t = tris[ids[0]];
        const float area = lengthv(crossv(t.b - t.a, t.c - t.a)) / 2,
            mean = (t.m.emissive.x + t.m.emissive.y + t.m.emissive.z) / 3;
        nodes[n] = {LightBounds{minv(minv(t.a, t.b), t.c), maxv(maxv(t.a, t.b), t.c), t.n, PI_F * mean * area, 1},
            U4(1, t.instance, t.local, 0), 0};
        trails[ids[0]] = trail, leaf_nodes[ids[0]] = n;
        return n;
    }
    // Split at the median along the centroids' longest axis
    V low = scaled(ONE, 1e30f), high = scaled(ONE, -1e30f);
    for (uint32_t i : ids) {
        const V c = scaled(tris[i].a + tris[i].b + tris[i].c, 1 / 3.0f);
        low = minv(low, c), high = maxv(high, c);
    }
    const V extent = high - low;
    const int axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : extent.y >= extent.z ? 1 : 2;
    auto key = [&](uint32_t i) { const V s = tris[i].a + tris[i].b + tris[i].c; return axis == 0 ? s.x : axis == 1 ? s.y : s.z; };
    std::sort(ids.begin(), ids.end(), [&](uint32_t i, uint32_t j) { return key(i) < key(j); });
    const size_t half = ids.size() / 2;
    const uint32_t first = buildNode(std::vector<uint32_t>(ids.begin(), ids.begin() + half), depth + 1, trail);
    const uint32_t second = buildNode(std::vector<uint32_t>(ids.begin() + half, ids.end()), depth + 1,
        trail | 1ull << depth);
    const LightBounds &a = nodes[first].b, &b = nodes[second].b;
    // One normal cone where both children face alike, else every direction
    const bool alike = a.cos_theta_o == 1 && b.cos_theta_o == 1 && dotv(a.w, b.w) > 0.99999f;
    nodes[n] = {LightBounds{minv(a.low, b.low), maxv(a.high, b.high), alike ? a.w : V(0, 0, 1), a.phi + b.phi,
        alike ? 1.0f : -1.0f}, U4(0, 0, 0, 0), second};
    return n;
}
// BDPT's light subpath starts: a float CDF over the emissive triangles' slots by their leaves' power, as FCPT's host
static std::vector<float> start_cdf;
static std::vector<uint32_t> start_slots;
static void buildLightTree() {
    nodes.clear(), trails.assign(tris.size(), 0), leaf_nodes.assign(tris.size(), NONE);
    std::vector<uint32_t> ids;
    for (uint32_t i = 0; i < tris.size(); i++) if (emissive(tris[i])) ids.push_back(i);
    if (ids.empty()) nodes.push_back({LightBounds{ZERO, ZERO, V(0, 0, 1), 0, 1}, U4(1, 0, 0, 0), 0});
    else buildNode(ids, 0, 0);
    start_cdf.clear(), start_slots.clear();
    double total = 0, sum = 0;
    for (uint32_t i : ids) total += nodes[leaf_nodes[i]].b.phi;
    for (uint32_t i : ids) sum += nodes[leaf_nodes[i]].b.phi, start_cdf.push_back(float(sum / total)), start_slots.push_back(i);
    if (!start_cdf.empty()) start_cdf.back() = 1;
}

// ---- Traversal: brute force in double, nearest t in (near, max_len); uv the barycentrics of b and c
static Hit intersect(Ray ray, float max_len, bool surface, Hit left) {
    Hit hit = {V2(0, 0), NONE, 0, 0, max_len};
    const double near = surface ? 1e-4 : 0, o[3] = {ray.origin.x, ray.origin.y, ray.origin.z},
        d[3] = {ray.unit_direction.x, ray.unit_direction.y, ray.unit_direction.z};
    double best = max_len;
    for (uint32_t i = 0; i < tris.size(); i++) {
        if (left.instance_index != NONE && left.triangle_index == i) continue;
        const Tri& t = tris[i];
        const double a[3] = {t.a.x, t.a.y, t.a.z}, e1[3] = {t.b.x - a[0], t.b.y - a[1], t.b.z - a[2]},
            e2[3] = {t.c.x - a[0], t.c.y - a[1], t.c.z - a[2]};
        const double p[3] = {d[1] * e2[2] - d[2] * e2[1], d[2] * e2[0] - d[0] * e2[2], d[0] * e2[1] - d[1] * e2[0]};
        const double det = e1[0] * p[0] + e1[1] * p[1] + e1[2] * p[2];
        if (fabs(det) < 1e-18) continue;
        const double s[3] = {o[0] - a[0], o[1] - a[1], o[2] - a[2]};
        const double u = (s[0] * p[0] + s[1] * p[1] + s[2] * p[2]) / det;
        if (u < 0 || u > 1) continue;
        const double q[3] = {s[1] * e1[2] - s[2] * e1[1], s[2] * e1[0] - s[0] * e1[2], s[0] * e1[1] - s[1] * e1[0]};
        const double v = (d[0] * q[0] + d[1] * q[1] + d[2] * q[2]) / det;
        if (v < 0 || u + v > 1) continue;
        const double along = (e2[0] * q[0] + e2[1] * q[1] + e2[2] * q[2]) / det;
        if (!(along > near) || !(along < best)) continue;
        best = along;
        hit = {V2(float(u), float(v)), t.instance, i, 0, float(along)};
    }
    return hit;
}

// ---- SCENE_LIST_1
static std::vector<uint32_t> trace_log;
static bool trace_on = false;
Hit HookScene_traverseInstanceBVH_0(Ray ray, bool, float max_len, bool surface, Hit left, bool) {
    const Hit hit = intersect(ray, max_len, surface, left);
    if (trace_on) trace_log.push_back(hit.triangle_index | (hit.instance_index == NONE ? 0x80000000u : 0u));
    return hit;
}
// Opaque or ior 1.5: anything within l blocks
V HookScene_shadowTransmittanceIn_0(Ray ray, float l, V, U2, uint32_t, uint32_t, uint32_t, bool surface, float, float,
    Hit left, Hit) {
    return intersect(ray, l, surface, left).instance_index == NONE ? ONE : ZERO;
}
Surface HookScene_surfaceAtPath_0(Hit hit, V, uint32_t state, float, uint32_t, uint32_t, uint32_t, V, V2) {
    const Tri& t = tris[hit.triangle_index];
    return Surface{t.n, t.n, 1e-4f, t.m, false, state, 1, false, Medium{ZERO, ZERO}, NONE};
}
Surface HookScene_surfaceAt_0(Hit hit, V origin, uint32_t state) {
    return HookScene_surfaceAtPath_0(hit, origin, state, 0, 0, 0, 3, ZERO, V2(-1, -1));
}
Surface HookScene_lightSurfaceAt_0(Hit hit, V point, uint32_t state, V, uint32_t, float) {
    return HookScene_surfaceAt_0(hit, point, state);
}
SampleBSDF HookScene_connectHair_0(V, V, V, V, V) { return SampleBSDF{}; }
SampleBSDF HookScene_sampleHair_0(V, V, V, V, uint32_t) { return SampleBSDF{}; }
uint32_t HookScene_layers_0(Hit) { return 1; }
float HookScene_majorant_0(uint32_t) { return 0; }
Vector<float, 4> HookScene_majorantCells_0(uint32_t, V) { return Vector<float, 4>(0, 0, 0, 0); }
float HookScene_majorantCell_0(uint32_t, uint32_t) { return 0; }
Medium HookScene_outsideMedium_0(Hit) { return Medium{ZERO, ZERO}; }
uint32_t HookScene_outsideAlone_0(Hit) { return NONE; }
Medium HookScene_cameraMedium_0(V, float, U2* filling) { *filling = U2(NONE, NONE); return Medium{ZERO, ZERO}; }
Medium HookScene_mediumAt_0(uint32_t, V, V, MediumRay, V* glow) { *glow = ZERO; return Medium{ZERO, ZERO}; }
void HookScene_scattered_0(V, V) {}
V HookScene_hitPosition_0(Hit hit) {
    const Tri& t = tris[hit.triangle_index];
    return scaled(t.a, 1 - hit.uv.x - hit.uv.y) + scaled(t.b, hit.uv.x) + scaled(t.c, hit.uv.y);
}
// Of the global triangle, as the walk asks (triangleOffset(instance) + the leaf's triangle within the instance)
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t, uint32_t triangle) {
    const Tri& t = tris[triangle];
    return Matrix<float, 3, 3>(t.a.x, t.a.y, t.a.z, t.b.x, t.b.y, t.b.z, t.c.x, t.c.y, t.c.z);
}
LightBounds HookScene_lightBounds_0(uint32_t n) { return nodes[n].b; }
U4 HookScene_lightNode_0(uint32_t n) { return nodes[n].leaf; }
uint32_t HookScene_lightSecond_0(uint32_t n) { return nodes[n].second; }
// An emitter's slot: its global triangle; its trail x low, y high, z its leaf
uint32_t HookScene_lightSlot_0(Hit hit) {
    return hit.instance_index != NONE && emissive(tris[hit.triangle_index]) ? hit.triangle_index : NONE;
}
U4 HookScene_lightTrail_0(uint32_t j) {
    return j < tris.size() ? U4(uint32_t(trails[j]), uint32_t(trails[j] >> 32), leaf_nodes[j], 0) : U4(0, 0, NONE, 0);
}
bool HookScene_slotLeaf_0(uint32_t n, uint32_t j, U4) {
    return nodes[n].leaf.x == 1 && offsets[nodes[n].leaf.y] + nodes[n].leaf.z == j;
}
Light HookScene_light_0(uint32_t) { return Light{ZERO, 0, ZERO, 0, 0}; }
uint32_t HookScene_triangleOffset_0(uint32_t instance) { return offsets[instance]; }
V HookScene_calculatePointLightContrib_0(uint32_t, V, uint32_t, uint32_t, float) { return ZERO; }
V HookScene_env_map_sample_0(V, uint32_t, uint32_t) { return environment_color; }
Vector<float, 4> HookScene_environmentCdf_0(U2) { return Vector<float, 4>(0, 0, 0, 0); }
U2 HookScene_environmentCdfSize_0() { return U2(1, 1); }
U2 HookScene_environmentMapSize_0() { return U2(1, 1); }  // No map: the world is ambient()
V HookScene_ambient_0() { return environment_color; }
static uint32_t bounces = 8;
uint32_t HookScene_maxBounces_0() { return bounces; }
bool fcptVaryingUsed() { return false; }
bool fcptHairUsed() { return false; }
bool fcptDispersionUsed() { return false; }
bool fcptLampsUsed() { return false; }
bool fcptShadowFirst() { return true; }
bool fcptWorldReadsPath() { return false; }
bool fcptFlagsEscapes() { return false; }
bool fcptSceneUnchanged() { return false; }
bool fcptPreviousScenes() { return false; }
bool fcptTemporalQueued() { return false; }
bool fcptRegenerates() { return false; }

// ---- Camera: FCPT's pinhole, plane = x (2u / W - 1) + y (1 - 2v / H) + z, looking down -z into the box
struct Camera { V origin, x, y, z; };
static const Camera camera = {V(0, 0, 3.5f), V(0.38f, 0, 0), V(0, 0.38f, 0), V(0, 0, -1)};
static uint32_t W = 24, H = 24, frame_index = 0, paths = 1;
static V forward() { return unit(crossv(camera.y, camera.x)); }
// Image area on the plane at unit distance along forward: A_1 = |cross(2 x, 2 y)| / d^2, d = dot(z, forward)
static float imageArea() {
    const float d = dotv(camera.z, forward());
    return 4 * lengthv(crossv(camera.x, camera.y)) / (d * d);
}
// FCPT's project: continuous raster position of a point, (-1, -1) behind the camera
static V2 project(V position) {
    const V d = position - camera.origin;
    const float depth = dotv(crossv(camera.x, camera.y), d);
    if (!(depth < 0)) return V2(-1, -1);
    return V2((1 + dotv(crossv(d, camera.y), camera.z) / depth) * 0.5f * W,
        (1 - dotv(crossv(camera.x, d), camera.z) / depth) * 0.5f * H);
}
static bool onImage(V2 r) { return r.x >= 0 && r.x < W && r.y >= 0 && r.y < H; }
static Domain primary(V2 raster) {
    const V plane = scaled(camera.x, 2 * raster.x / W - 1) + scaled(camera.y, 1 - 2 * raster.y / H) + camera.z;
    const V dir = unit(plane);
    Domain dom = {};
    dom.hit = intersect(Ray{camera.origin, dir}, 4294967296.0f, false, NO_HIT);
    dom.x0 = camera.origin;
    dom.x1 = camera.origin + (dom.hit.instance_index != NONE ? scaled(dir, dom.hit.distance) : dir);
    dom.raster = raster;
    return dom;
}
U2 HookScene_renderSize_0() { return U2(W, H); }
uint32_t HookScene_frame_0() { return frame_index; }
uint32_t HookScene_samples_0() { return paths; }
bool HookScene_restirUsed_0() { return false; }
// Every pixel is live; the passes draw its domain from the seed
bool HookScene_currentDomain_0(I2 p, Domain* dom) {
    *dom = {};
    dom->hit.instance_index = NONE;
    return p.x >= 0 && p.y >= 0 && uint32_t(p.x) < W && uint32_t(p.y) < H;
}
// FCPT's pixelDomain: jitter = drawPair(seed, NOISE_CAMERA_X = 14), box over the pixel; false where the ray misses
bool HookScene_storedDomainInitial_0(I2 p, uint32_t seed, Domain* dom) {
    const V2 jitter = drawPair(seed, 14u);
    *dom = primary(V2(p.x + jitter.x, p.y + jitter.y));
    return dom->hit.instance_index != NONE;
}
V HookScene_missed_0(I2, Domain, float scale) { return scaled(environment_color, scale); }
Shift HookScene_walkCallable_0(Domain dom, Reservoir r, bool replay, float scale, Selection* sel) {
    return walk_hook(dom, r, replay, scale, sel);
}
// The frame's film: addColor's sums (w ignored, one frame per sample set) and the splats, by pixel
static std::vector<double> frame_color, frame_splat;
static long splats = 0, splats_off = 0;
void HookScene_addColor_0(I2 p, Vector<float, 4> c) {
    const size_t i = size_t(p.y) * W + p.x;
    frame_color[3 * i] += c.x, frame_color[3 * i + 1] += c.y, frame_color[3 * i + 2] += c.z;
}

// ---- SCENE_BDPT: splat added as given to pixel floor(raster); the sphere bounding the scene
void HookScene_splat_0(V2 raster, V value) {
    splats++;
    if (!onImage(raster)) { splats_off++; return; }
    const size_t i = size_t(floorf(raster.y)) * W + size_t(floorf(raster.x));
    frame_splat[3 * i] += value.x, frame_splat[3 * i + 1] += value.y, frame_splat[3 * i + 2] += value.z;
}
Vector<uint32_t, 4> HookScene_bdptLights_0() { return Vector<uint32_t, 4>(NONE, 0, 0, 0); }
uint32_t HookScene_bdptPick_0(float u) {
    const size_t k = std::upper_bound(start_cdf.begin(), start_cdf.end(), u) - start_cdf.begin();
    return k < start_slots.size() ? start_slots[k] : NONE;
}
float HookScene_bdptShare_0(uint32_t j) {
    for (size_t k = 0; k < start_slots.size(); k++)
        if (start_slots[k] == j) return start_cdf[k] - (k > 0 ? start_cdf[k - 1] : 0.0f);
    return 0;
}
Vector<float, 4> HookScene_sceneSphere_0() {
    V low = scaled(ONE, 1e30f), high = scaled(ONE, -1e30f);
    for (const Tri& t : tris) low = minv(minv(minv(low, t.a), t.b), t.c), high = maxv(maxv(maxv(high, t.a), t.b), t.c);
    const V c = scaled(low + high, 0.5f);
    return Vector<float, 4>(c.x, c.y, c.z, lengthv(high - c));
}
// sampleCamera and cameraPdf, defined once pathtracer.cpp has CameraSample and CameraPdf, which Slang emits only where
// bdpt calls them: the friends of HooksIf<true> are defined by its instantiation alone
struct CameraSample;
struct CameraPdf;
template <class T> constexpr bool complete = requires { sizeof(T); };
template <bool B, class S = CameraSample, class P = CameraPdf> struct HooksIf {};
template <class S, class P> struct HooksIf<true, S, P> {
    // Pinhole (pbrt-v3 PerspectiveCamera::Sample_Wi, lens area 1): lens point = start = origin; raster the projection
    // of p; We = 1 / (A_1 cos^4); pdf = dist^2 / |cos| the solid-angle density at p of the lens point, cos = dot(w,
    // forward) the lens normal's; importance 0 off the image, also pdf 0 behind the camera
    friend S HookScene_sampleCamera_0(V p, V2) {
        S s = {};
        s.origin = camera.origin, s.start = camera.origin;
        const V to = p - camera.origin;
        const float dist = lengthv(to), cosine = dotv(to, forward()) / dist;
        if (!(cosine > 0)) return s;
        s.raster = project(p), s.pdf = dist * dist / cosine;
        if (onImage(s.raster)) s.importance = 1 / (imageArea() * cosine * cosine * cosine * cosine);
        return s;
    }
    // A camera ray's direction density over the whole image: 1 / (A_1 cos^3), 0 off it
    friend P HookScene_cameraPdf_0(V x0, V dir) {
        P c = {};
        c.origin = x0;
        const float cosine = dotv(dir, forward()) / lengthv(dir);
        if (cosine > 0 && onImage(project(camera.origin + dir))) c.pdf_dir = 1 / (imageArea() * cosine * cosine * cosine);
        return c;
    }
};
template struct HooksIf<complete<CameraSample> && complete<CameraPdf>>;

// ---- Images: per frame, each pixel's mean channel, each 4 x 4 block's mean of those and the image's of each channel
struct Stat {
    double s = 0, s2 = 0;
    long n = 0;
    void add(double x) { s += x, s2 += x * x, n++; }
    double mean() const { return n ? s / n : 0; }
    double se() const { return n ? sqrt(fmax(s2 / n - mean() * mean(), 0) / n) : 0; }
};
static const uint32_t BLOCK = 4;
struct Image {
    std::vector<Stat> pixel, block;
    Stat whole[4];  // Mean channel, r, g, b
    std::vector<double> rgb, splat;
    long nonfinite = 0, frames = 0;
    double seconds = 0;
    Image() : pixel(W * H), block(((W + BLOCK - 1) / BLOCK) * ((H + BLOCK - 1) / BLOCK)), rgb(3 * W * H), splat(3 * W * H) {}
    void addFrame() {
        std::vector<double> blocks(block.size(), 0), sums(4, 0);
        const uint32_t bw = (W + BLOCK - 1) / BLOCK;
        for (uint32_t i = 0; i < W * H; i++) {
            double v[3];
            for (int c = 0; c < 3; c++) {
                v[c] = frame_color[3 * i + c] + frame_splat[3 * i + c];
                if (!std::isfinite(v[c])) nonfinite++, v[c] = 0;
                rgb[3 * i + c] += v[c], splat[3 * i + c] += frame_splat[3 * i + c], sums[1 + c] += v[c];
            }
            const double y = (v[0] + v[1] + v[2]) / 3;
            pixel[i].add(y), sums[0] += y, blocks[(i / W / BLOCK) * bw + i % W / BLOCK] += y / (BLOCK * BLOCK);
        }
        for (size_t b = 0; b < block.size(); b++) block[b].add(blocks[b]);
        for (int c = 0; c < 4; c++) whole[c].add(sums[c] / (W * H));
        frames++;
    }
};
// ---- Reference: a path tracer of its own, independent of FlexKernels' walk, for Lambert walls and lights, smooth
// dielectrics (Fresnel picks reflection or refraction, no eta^2 as the walk's radiance) and rough-free mirrors only:
// BSDF sampling alone, emission met at k <= maxBounces + 2 edges, Russian roulette past 3
static uint64_t ref_state = 1;
static double refRandom() {
    ref_state = ref_state * 6364136223846793005ull + 1442695040888963407ull;
    return double(ref_state >> 11) * 0x1p-53;
}
static V refTrace(V origin, V dir, Hit hit) {
    V beta = ONE, color = ZERO;
    for (uint32_t edges = 1; edges <= bounces + 2; edges++) {
        if (hit.instance_index == NONE) break;
        const Tri& t = tris[hit.triangle_index];
        const V p = origin + scaled(dir, hit.distance);
        static const int only = getenv("REFK") ? atoi(getenv("REFK")) : 0;
        if (emissive(t) && (only == 0 || int(edges) == only))
            color = color + V(beta.x * t.m.emissive.x, beta.y * t.m.emissive.y, beta.z * t.m.emissive.z);
        V n = t.n;
        if (t.m.transmission > 0) {
            const double c = -dotv(dir, n);
            const bool entering = c > 0;
            const double eta_i = entering ? 1.0 : t.m.ior, eta_o = entering ? t.m.ior : 1.0, ci = fabs(c);
            const double sin_o = eta_i / eta_o * sqrt(fmax(0.0, 1 - ci * ci));
            double F = 1;
            if (sin_o < 1) {
                const double co = sqrt(1 - sin_o * sin_o);
                const double rs = (eta_o * ci - eta_i * co) / (eta_o * ci + eta_i * co);
                const double rp = (eta_i * ci - eta_o * co) / (eta_i * ci + eta_o * co);
                F = (rs * rs + rp * rp) / 2;
            }
            const V nf = entering ? n : scaled(n, -1);
            if (refRandom() < F) {
                dir = dir - scaled(nf, 2 * dotv(dir, nf));
                origin = p + scaled(nf, 1e-4f);
            } else {
                const double eta = eta_i / eta_o, co = sqrt(fmax(0.0, 1 - sin_o * sin_o));
                dir = unit(scaled(dir, float(eta)) + scaled(nf, float(eta * ci - co)));
                origin = p - scaled(nf, 1e-4f);
            }
        } else if (t.m.metallic > 0) {
            if (dotv(dir, n) > 0) n = scaled(n, -1);
            dir = dir - scaled(n, 2 * dotv(dir, n));
            beta = V(beta.x * t.m.albedo.x, beta.y * t.m.albedo.y, beta.z * t.m.albedo.z);
            origin = p + scaled(n, 1e-4f);
        } else {
            if (dotv(dir, n) > 0) n = scaled(n, -1);
            const double u = refRandom(), v = refRandom(), r = sqrt(u), phi = 2 * M_PI * v;
            const V a = fabs(n.x) > 0.5f ? V(0, 1, 0) : V(1, 0, 0), x = unit(crossv(a, n)), y = crossv(n, x);
            dir = unit(scaled(x, float(r * cos(phi))) + scaled(y, float(r * sin(phi))) + scaled(n, float(sqrt(1 - u))));
            beta = V(beta.x * t.m.albedo.x, beta.y * t.m.albedo.y, beta.z * t.m.albedo.z);
            origin = p + scaled(n, 1e-4f);
        }
        if (edges > 3) {
            const double q = fmin(1.0, fmax(beta.x, fmax(beta.y, beta.z)));
            if (refRandom() >= q) break;
            beta = scaled(beta, float(1 / q));
        }
        hit = intersect(Ray{origin, dir}, 1e30f, false, Hit{V2(0, 0), NONE, 0, 0, 0});
    }
    return color;
}
static void refPixel(uint32_t x, uint32_t y) {
    for (uint32_t i = 0; i < paths; i++) {
        const uint32_t seed = noiseOrigin(Vector<uint32_t, 2>(x, y), frame_index * paths + i);
        Domain dom;
        if (!HookScene_storedDomainInitial_0(I2(int(x), int(y)), seed, &dom)) continue;
        const V c = scaled(refTrace(dom.x1 - scaled(unit(dom.x1 - dom.x0), dom.hit.distance), unit(dom.x1 - dom.x0),
            dom.hit), 1.0f / paths);
        HookScene_addColor_0(I2(int(x), int(y)), Vector<float, 4>(c.x, c.y, c.z, 0));
    }
}

static Image render(int which, uint32_t spp) {
    Image image;
    const auto start = std::chrono::steady_clock::now();
    splats = splats_off = 0;
    for (frame_index = 0; frame_index < std::max(spp / paths, 1u); frame_index++) {
        frame_color.assign(3 * W * H, 0), frame_splat.assign(3 * W * H, 0);
        for (uint32_t y = 0; y < H; y++)
            for (uint32_t x = 0; x < W; x++) {
                if (which == 1) bdpt_hook(Vector<uint32_t, 3>(x, y, 0));
                else if (which == 2) refPixel(x, y);
                else pt_initial_hook(Vector<uint32_t, 3>(x, y, 0));
            }
        image.addFrame();
    }
    image.seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    return image;
}
// Little-endian RGB PFM, rows bottom up, of the mean over frames (splats: their part alone)
static void writePFM(const std::string& path, const Image& image, bool splat_only = false) {
    FILE* f = fopen(path.c_str(), "wb");
    if (!f) { printf("cannot write %s\n", path.c_str()); return; }
    fprintf(f, "PF\n%u %u\n-1.0\n", W, H);
    for (uint32_t y = H; y-- > 0;)
        for (uint32_t x = 0; x < W; x++)
            for (int c = 0; c < 3; c++) {
                const float v = float((splat_only ? image.splat : image.rgb)[3 * (y * W + x) + c] / image.frames);
                fwrite(&v, 4, 1, f);
            }
    fclose(f);
}
static void ascii(const Image& image) {
    const char* ramp = " .:-=+*#%@";
    for (uint32_t y = 0; y < H; y++) {
        printf("  ");
        for (uint32_t x = 0; x < W; x++) {
            const double v = image.pixel[y * W + x].mean();
            putchar(ramp[std::min(9, int(10 * v / (v + 0.5)))]);
        }
        putchar('\n');
    }
}
static int line(const char* name, double mean, double se, double truth, bool ok) {
    printf("%-28s %.5f +- %.5f of %.5f%s\n", name, mean, se, truth, ok ? "" : "  FAILED");
    return !ok;
}
// One image alone: finite, lit
static int report(const char* what, char scene, const Image& image) {
    char name[64];
    int failed = 0;
    const char* channel[4] = {"", " r", " g", " b"};
    for (int c = 0; c < 4; c++) {
        snprintf(name, sizeof name, "%s %c mean%s", what, scene, channel[c]);
        failed += line(name, image.whole[c].mean(), image.whole[c].se(), NAN,
            c > 0 || (image.whole[0].mean() > 0 && image.nonfinite == 0));
    }
    printf("%s %c: %ld frames of %u paths at %ux%u in %.2f s, %ld non-finite, %ld splats (%ld off the image)\n", what,
        scene, image.frames, paths, W, H, image.seconds, image.nonfinite, splats, splats_off);
    return failed;
}
// Differences b - a in combined standard errors: the image's by channel past 4, blocks' and pixels' past 3
static int compare(char scene, const Image& a, const Image& b) {
    auto z = [](const Stat& x, const Stat& y) {
        const double se = fmax(sqrt(x.se() * x.se() + y.se() * y.se()), 1e-6 * (fabs(x.mean()) + fabs(y.mean())) + 1e-12);
        return (y.mean() - x.mean()) / se;
    };
    char name[64];
    int failed = 0;
    const char* channel[4] = {"", " r", " g", " b"};
    for (int c = 0; c < 4; c++) {
        const double se = sqrt(a.whole[c].se() * a.whole[c].se() + b.whole[c].se() * b.whole[c].se());
        snprintf(name, sizeof name, "bdpt vs pt %c%s", scene, channel[c]);
        failed += line(name, b.whole[c].mean(), se, a.whole[c].mean(), fabs(z(a.whole[c], b.whole[c])) <= 4);
    }
    int blocks = 0, pixels = 0;
    double worst = 0;
    for (size_t i = 0; i < a.block.size(); i++) {
        const double d = z(a.block[i], b.block[i]);
        blocks += fabs(d) > 3, worst = fmax(worst, fabs(d));
    }
    for (size_t i = 0; i < a.pixel.size(); i++) pixels += fabs(z(a.pixel[i], b.pixel[i])) > 3;
    if (getenv("ZMAP")) for (uint32_t y = 0; y < H; y++) {
        printf("  ");
        for (uint32_t x = 0; x < W; x++) {
            const double d = z(a.pixel[y * W + x], b.pixel[y * W + x]);
            putchar(d > 3 ? 'P' : d < -3 ? 'N' : d > 2 ? '+' : d < -2 ? '-' : '.');
        }
        putchar('\n');
    }
    // 0.27% expected beyond 3 SE of each
    const bool ok = blocks <= std::max(2, int(0.02 * a.block.size())) && pixels <= 3 + int(0.02 * a.pixel.size());
    printf("bdpt vs pt %c: %d of %zu blocks beyond 3 SE (worst %.2f), %d of %zu pixels%s\n", scene, blocks,
        a.block.size(), worst, pixels, a.pixel.size(), ok ? "" : "  FAILED");
    return failed + !ok;
}

int main(int argc, char** argv) {
    std::string scenes = "abcde", mode = "compare", out = "../.agent/bdpt-images";
    uint32_t spp = 256;
    for (int i = 1; i < argc; i++) {
        const std::string arg = argv[i];
        const size_t eq = arg.find('=');
        const std::string key = arg.substr(0, eq), value = eq == std::string::npos ? "" : arg.substr(eq + 1);
        if (key == "scene") scenes = value == "all" ? "abcdef" : value;
        else if (key == "spp") spp = uint32_t(atoi(value.c_str()));
        else if (key == "mode") mode = value;
        else if (key == "size") W = H = uint32_t(atoi(value.c_str()));
        else if (key == "paths") paths = std::max(1, atoi(value.c_str()));
        else if (key == "bounces") bounces = uint32_t(atoi(value.c_str()));
        else if (key == "out") out = value;
        else { printf("usage: %s [scene=abcde|all] [spp=N] [mode=compare|pt|bdpt] [size=N] [paths=N] [bounces=N] "
            "[out=DIR]\n", argv[0]); return 1; }
    }
    if (!out.empty()) mkdir(out.c_str(), 0755);
    int failed = 0;
    for (const char scene : scenes) {
        buildScene(scene);
        printf("scene %c: %zu triangles, %zu light tree nodes, %u bounces\n", scene, tris.size(), nodes.size(), bounces);
        const std::string stem = out + "/" + scene + "-";
        Image pt, bd;
        if (mode == "trace") {
            // PT and BDPT's camera subpath (BDPT_DEBUG=1) meet the same surfaces with the same random numbers
            int differ = 0;
            frame_color.assign(3 * W * H, 0), frame_splat.assign(3 * W * H, 0);
            for (frame_index = 0; frame_index < spp; frame_index++)
                for (uint32_t y = 0; y < H; y++)
                    for (uint32_t x = 0; x < W; x++) {
                        trace_on = true, trace_log.clear();
                        pt_initial_hook(Vector<uint32_t, 3>(x, y, 0));
                        const std::vector<uint32_t> pt_log = trace_log;
                        trace_log.clear();
                        bdpt_hook(Vector<uint32_t, 3>(x, y, 0));
                        trace_on = false;
                        if (pt_log != trace_log && differ++ < 10) {
                            printf("pixel %u %u frame %u: pt", x, y, frame_index);
                            for (uint32_t h : pt_log) printf(" %x", h);
                            printf(" | bdpt");
                            for (uint32_t h : trace_log) printf(" %x", h);
                            printf("\n");
                        }
                    }
            printf("trace %c: %d of %u samples differ\n", scene, differ, spp * W * H);
            continue;
        }
        if (mode == "ref") {
            // The reference against both: "bdpt vs pt" lines read "pt vs ref" and "bdpt vs ref"
            const Image ref = render(2, spp);
            failed += report("ref", scene, ref);
            pt = render(0, spp);
            printf("-- pt vs ref\n");
            failed += compare(scene, ref, pt);
            bd = render(1, spp);
            printf("-- bdpt vs ref\n");
            failed += compare(scene, ref, bd);
            continue;
        }
        if (mode != "bdpt") {
            pt = render(0, spp);
            failed += report("pt", scene, pt);
            if (mode == "pt") ascii(pt);
            if (!out.empty()) writePFM(stem + "pt.pfm", pt);
        }
        if (mode != "pt") {
            bd = render(1, spp);
            failed += report("bdpt", scene, bd);
            if (mode == "bdpt") ascii(bd);
            if (!out.empty()) writePFM(stem + "bdpt.pfm", bd), writePFM(stem + "bdpt-splat.pfm", bd, true);
        }
        if (mode == "compare") failed += compare(scene, pt, bd);
    }
    return failed;
}
