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
