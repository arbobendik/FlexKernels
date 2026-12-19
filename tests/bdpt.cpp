// Bidirectional path tracing against the unidirectional walk on a small Cornell box of triangles, on the CPU
// build/bdpt-cpu [scene=abc..r|all] [spp=256] [mode=compare|pt|bdpt|ref|trace] [size=24] [paths=1] [bounces=8]
//     [rows=all|default] [at=X] [out=DIR]
// Scenes: a the empty box, b a rough metal block in it, c a smooth glass block, d the light 10 times smaller across at
// 100 times the emission, e a smooth glass ball of flat triangles, f..i a block of smooth glass, mirror, rough glass
// and glass of IOR 1.0001; j the ceiling open to a mapped sky alone, bright above; k lamps besides the ceiling's light:
// a sphere, a rectangle facing down and an ellipse facing the camera; l the ceiling open to the sun 1e9 away under a
// dim sky, a small emitter on the right wall; m the back wall a mix of closures, Lambert and rough metal; n smooth normals
// on a diffuse and a glossy ball; o a half covered Lambert and a tinted pane of IOR 1; p a grey medium of g 0.3 filling
// the box and the camera, q one of coloured extinction and g -0.5, each also run with Cycles' volume bounces limited
// to 0 and 1 and with 3 transparent passes (fkBounceLimits); r f's glass dispersive. Each frame renders every pixel
// once by pt_initial_hook (restir_initial with ReSTIR off, the walk through walkCallable) or bdpt_hook at paths()
// samples per pixel; a pixel's frame value is its addColor plus the splats landing on it, so that per pixel, per 4 x 4
// block and over the image the frames give means and standard errors, splats' correlations between pixels included.
// Built with -DBDPT_STRATEGY=1, 2 or 3 beside the walk's FK_BDPT_STRATEGY, BDPT is s = 0, s = 1 or t = 1 alone,
// unweighted: each alone complete on the diffuse scene a. mode=ref (scenes a..i) checks both against a tracer of the test's own
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <chrono>
#include <string>
#include <vector>
#include <algorithm>
#include <array>
#include <map>
#include <fstream>
#include <sstream>
#include <sys/stat.h>
#include "pathtracer.cpp"
#ifndef BDPT_STRATEGY
#define BDPT_STRATEGY 0
#endif
static const char* const BDPT_NAME = BDPT_STRATEGY == 1 ? "bdpt s=0" : BDPT_STRATEGY == 2 ? "bdpt s=1"
    : BDPT_STRATEGY == 3 ? "bdpt t=1" : "bdpt";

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

// ---- Scene: instance 0 the walls, 1 the light, 2 and on the objects, each instance's triangles in a row; flat
// triangles but where a scene gives corner normals, smooth_n then their interpolation
static Material lambert(V albedo, float emits = 0) {
    return Material{albedo, scaled(ONE, emits), 1, 0, 0, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
static Material metal(V albedo, float roughness) {
    return Material{albedo, ZERO, roughness, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
static Material glass(float ior, V albedo = ONE) {
    return Material{albedo, ZERO, 0, 0, 1, ior, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
}
// Corners a, b, c, unit face normal n (cross(b - a, c - a)), instance and its triangle within it; corner normals,
// coverage and a count of closures (fkClosureMaterial(0, k), 0 for its material alone); a volume's face, its medium
// behind it (against n)
struct Tri {
    V a, b, c, n;
    uint32_t instance, local;
    Material m;
    V na, nb, nc;
    float coverage;
    uint32_t closures;
    bool encloses = false;
    Medium volume = Medium{ZERO, ZERO};
};
static std::vector<Tri> tris;
static std::vector<uint32_t> offsets;  // First global triangle of each instance
static std::vector<std::array<V, 2>> boxes;  // Each instance's bounds
static V environment_color = ZERO;     // Black world: ambient and missed rays
static Medium camera_medium = Medium{ZERO, ZERO};  // The medium the camera is in
static float at = 0;                // The scene's triangles and its camera moved by this along each axis
static bool volumes = false;        // Whether the scene has volumes (p, q)
static bool dispersion_on = false;  // fcptDispersionUsed(), scene r's
static bool backfacing_black = false;  // Scene t: emitters black and dark from behind
static bool emissive(const Tri& t) { return t.m.emissive.x + t.m.emissive.y + t.m.emissive.z > 0; }
// A triangle facing hint, its corner normals those given or its face's
static void addTri(uint32_t instance, V a, V b, V c, const Material& m, V hint, const V* normals = nullptr) {
    while (offsets.size() <= instance) offsets.push_back(uint32_t(tris.size()));
    V n = unit(crossv(b - a, c - a)), na = n, nb = n, nc = n;
    if (normals) na = normals[0], nb = normals[1], nc = normals[2];
    if (dotv(n, hint) < 0) std::swap(b, c), std::swap(nb, nc), n = scaled(n, -1);
    if (!normals) na = nb = nc = n;
    uint32_t local = uint32_t(tris.size()) - offsets[instance];
    tris.push_back({a, b, c, n, instance, local, m, na, nb, nc, 1, 0});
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
// An icosahedron subdivided levels times onto the sphere, faces outward; smooth > 0 gives each corner the normal
// unit((1 - smooth) n_face + smooth n_sphere), tilted off the face by about smooth times the corner's angle to it
static void addBall(uint32_t instance, V center, float radius, int levels, const Material& m, float smooth = 0) {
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
    for (auto& t : f) {
        V face = unit(crossv(t[1] - t[0], t[2] - t[0]));
        if (dotv(face, t[0] + t[1] + t[2]) < 0) face = scaled(face, -1);
        V normals[3];
        for (int i = 0; i < 3; i++) normals[i] = unit(scaled(face, 1 - smooth) + scaled(t[i], smooth));
        addTri(instance, center + scaled(t[0], radius), center + scaled(t[1], radius), center + scaled(t[2], radius), m,
            t[0] + t[1] + t[2], smooth > 0 ? normals : nullptr);
    }
}

// ---- Lamps (FCPT's, leaf.x 2): shape 0 a sphere of radius r about c, 1 a rectangle c + u a + v b, |u|, |v| <= 1, 2 an
// ellipse, u^2 + v^2 <= 1, 3 a soft lamp, the disk of radius r about c facing each point it lights; rectangles and
// ellipses emit toward -(a x b), radiance L
struct Lamp { V c, a, b; float r; uint32_t shape; V L; };
static std::vector<Lamp> lamps;
static uint32_t sun = NONE;  // The lamp at infinity, else NONE
static float area(const Lamp& l) {
    const float ab = lengthv(crossv(l.a, l.b));
    return l.shape == 0 ? 4 * PI_F * l.r * l.r : l.shape == 1 ? 4 * ab : l.shape == 3 ? PI_F * l.r * l.r : PI_F * ab;
}
// ---- Sky: an equirect map of sky_w x sky_h cells in FK's sky frame, (s, t) = (atan2(-f.z, -f.x) / 2 PI + 0.5,
// acos(f.y) / PI) of f = skyFrame(dir); its CDF as FCPT's environment.h lays it out (map-lights-media.md B.2)
static uint32_t sky_w = 0, sky_h = 0;
static std::vector<V> sky_texels;
static std::vector<Vector<float, 4>> sky_cdf;  // (w + 1) x h
static float p_sky = 0, p_sun = 0;             // bdptLights' shares of light subpaths
static V skyFrame(V d) { return V(-d.x, d.z, d.y); }  // zUp(): true on cpp
static V sky(V dir) {
    if (!sky_w) return environment_color;
    const V f = skyFrame(dir);
    const float s = atan2f(-f.z, -f.x) / (2 * PI_F) + 0.5f, t = acosf(fminf(fmaxf(f.y, -1.0f), 1.0f)) / PI_F;
    const uint32_t x = std::min(uint32_t(s * sky_w), sky_w - 1), y = std::min(uint32_t(t * sky_h), sky_h - 1);
    return sky_texels[y * sky_w + x];
}
// The map's direction of a cell's centre, to place its features
static V skyCell(float column, float row) {
    const float phi = (column + 0.5f) / sky_w * 2 * PI_F, theta = (row + 0.5f) / sky_h * PI_F;
    return skyFrame(V(sinf(theta) * cosf(phi), cosf(theta), sinf(theta) * sinf(phi)));
}
// A sky of w x h cells, of base radiance base modulated by its column and row, bright cells set after
static void setSky(uint32_t w, uint32_t h, V base) {
    sky_w = w, sky_h = h, sky_texels.assign(w * h, ZERO);
    for (uint32_t y = 0; y < h; y++)
        for (uint32_t x = 0; x < w; x++)
            sky_texels[y * w + x] = scaled(base, (1 + 0.5f * sinf(1.3f * x)) * (0.6f + 0.8f * y / h));
}
static void buildSkyCdf() {
    sky_cdf.assign((sky_w + 1) * sky_h, Vector<float, 4>(0, 0, 0, 0));
    std::vector<double> rows(sky_h, 0);
    double total = 0;
    for (uint32_t y = 0; y < sky_h; y++) {
        const double weight = sin((y + 0.5) / sky_h * M_PI);
        std::vector<double> cell(sky_w);
        for (uint32_t x = 0; x < sky_w; x++) {
            const V c = sky_texels[y * sky_w + x];
            cell[x] = (0.299 * c.x + 0.587 * c.y + 0.114 * c.z) * weight, rows[y] += cell[x];
        }
        double sum = 0;
        for (uint32_t x = 0; x < sky_w; x++)
            sum += cell[x], sky_cdf[y * (sky_w + 1) + x] = Vector<float, 4>(x + 1 == sky_w ? 1.0f
                : float(sum / rows[y]), float(cell[x] / rows[y]), 0, 0);
        total += rows[y];
    }
    double sum = 0;
    for (uint32_t y = 0; y < sky_h; y++)
        sum += rows[y], sky_cdf[y * (sky_w + 1) + sky_w] = Vector<float, 4>(y + 1 == sky_h ? 1.0f : float(sum / total),
            float(rows[y] / total), 0, 0);
}

// ---- Light tree over the emitters, emissive triangles and lamps, depth first: first child n + 1, second
// lightSecond(n)
// Slots: a triangle's its global number, lamp k's tris.size() + 1 + k (FCPT's count + 1 + k)
struct Node { LightBounds b; U4 leaf; uint32_t second, slot; };
static std::vector<Node> nodes;
static std::vector<uint64_t> trails;     // By slot: bit d set where the way down took the second child
static std::vector<uint32_t> leaf_nodes; // By slot: its leaf, NONE if none
static V minv(V a, V b) { return V(fminf(a.x, b.x), fminf(a.y, b.y), fminf(a.z, b.z)); }
static V maxv(V a, V b) { return V(fmaxf(a.x, b.x), fmaxf(a.y, b.y), fmaxf(a.z, b.z)); }
static std::array<V, 2> boundsOf(uint32_t first, uint32_t end) {
    V low = scaled(ONE, 1e30f), high = scaled(ONE, -1e30f);
    for (uint32_t i = first; i < end; i++)
        low = minv(minv(minv(low, tris[i].a), tris[i].b), tris[i].c),
            high = maxv(maxv(maxv(high, tris[i].a), tris[i].b), tris[i].c);
    return {low, high};
}
static uint32_t lampSlot(uint32_t k) { return uint32_t(tris.size()) + 1 + k; }
static std::array<V, 2> lampBounds(const Lamp& l) {
    if (l.shape == 0 || l.shape == 3) return {l.c - scaled(ONE, l.r), l.c + scaled(ONE, l.r)};
    const V e = V(fabsf(l.a.x) + fabsf(l.b.x), fabsf(l.a.y) + fabsf(l.b.y), fabsf(l.a.z) + fabsf(l.b.z));
    return {l.c - e, l.c + e};
}
struct Emitter { uint32_t slot; V centroid; LightBounds b; U4 leaf; };
static std::vector<Emitter> emitters;
static uint32_t buildNode(std::vector<uint32_t> ids, int depth, uint64_t trail) {
    const uint32_t n = uint32_t(nodes.size());
    nodes.push_back({});
    if (ids.size() == 1) {
        const Emitter& e = emitters[ids[0]];
        nodes[n] = {e.b, e.leaf, 0, e.slot};
        trails[e.slot] = trail, leaf_nodes[e.slot] = n;
        return n;
    }
    // Split at the median along the centroids' longest axis
    V low = scaled(ONE, 1e30f), high = scaled(ONE, -1e30f);
    for (uint32_t i : ids) low = minv(low, emitters[i].centroid), high = maxv(high, emitters[i].centroid);
    const V extent = high - low;
    const int axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : extent.y >= extent.z ? 1 : 2;
    auto key = [&](uint32_t i) { const V s = emitters[i].centroid; return axis == 0 ? s.x : axis == 1 ? s.y : s.z; };
    std::sort(ids.begin(), ids.end(), [&](uint32_t i, uint32_t j) { return key(i) < key(j); });
    const size_t half = ids.size() / 2;
    const uint32_t first = buildNode(std::vector<uint32_t>(ids.begin(), ids.begin() + half), depth + 1, trail);
    const uint32_t second = buildNode(std::vector<uint32_t>(ids.begin() + half, ids.end()), depth + 1,
        trail | 1ull << depth);
    const LightBounds &a = nodes[first].b, &b = nodes[second].b;
    // One normal cone where both children face alike, else every direction
    const bool alike = a.cos_theta_o == 1 && b.cos_theta_o == 1 && dotv(a.w, b.w) > 0.99999f;
    nodes[n] = {LightBounds{minv(a.low, b.low), maxv(a.high, b.high), alike ? a.w : V(0, 0, 1), a.phi + b.phi,
        alike ? 1.0f : -1.0f}, U4(0, 0, 0, 0), second, NONE};
    return n;
}
// BDPT's light subpath starts: a float CDF over the emitters' slots by their leaves' power, as FCPT's host, the sun
// apart
static std::vector<float> start_cdf;
static std::vector<uint32_t> start_slots;
static void buildLightTree() {
    emitters.clear();
    for (uint32_t i = 0; i < tris.size(); i++) {
        const Tri& t = tris[i];
        if (!emissive(t)) continue;
        const float area = lengthv(crossv(t.b - t.a, t.c - t.a)) / 2,
            mean = (t.m.emissive.x + t.m.emissive.y + t.m.emissive.z) / 3;
        emitters.push_back({i, scaled(t.a + t.b + t.c, 1 / 3.0f), LightBounds{minv(minv(t.a, t.b), t.c),
            maxv(maxv(t.a, t.b), t.c), t.n, PI_F * mean * area, 1}, U4(1, t.instance, t.local, 0)});
    }
    for (uint32_t k = 0; k < lamps.size(); k++) {
        const Lamp& l = lamps[k];
        const std::array<V, 2> box = lampBounds(l);
        const float mean = (l.L.x + l.L.y + l.L.z) / 3;
        emitters.push_back({lampSlot(k), l.c, LightBounds{box[0], box[1],
            l.shape == 0 || l.shape == 3 ? V(0, 0, 1) : scaled(unit(crossv(l.a, l.b)), -1), PI_F * mean * area(l),
            l.shape == 0 || l.shape == 3 ? -1.0f : 1.0f}, U4(2, k, 0, l.shape)});
    }
    nodes.clear(), trails.assign(tris.size() + 1 + lamps.size(), 0), leaf_nodes.assign(trails.size(), NONE);
    std::vector<uint32_t> ids;
    for (uint32_t i = 0; i < emitters.size(); i++) ids.push_back(i);
    if (ids.empty()) nodes.push_back({LightBounds{ZERO, ZERO, V(0, 0, 1), 0, 1}, U4(1, 0, 0, 0), 0, NONE});
    else buildNode(ids, 0, 0);
    start_cdf.clear(), start_slots.clear();
    double total = 0, sum = 0;
    for (const Emitter& e : emitters) if (e.slot != (sun == NONE ? NONE : lampSlot(sun))) total += e.b.phi;
    for (const Emitter& e : emitters)
        if (e.slot != (sun == NONE ? NONE : lampSlot(sun)))
            sum += e.b.phi, start_cdf.push_back(float(sum / total)), start_slots.push_back(e.slot);
    if (!start_cdf.empty()) start_cdf.back() = 1;
}
