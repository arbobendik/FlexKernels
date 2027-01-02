// Bidirectional path tracing against the unidirectional walk on a small Cornell box of triangles, on the CPU
// build/bdpt-cpu [scene=abc..r|all] [spp=256] [mode=compare|pt|bdpt|ref|trace] [size=24] [paths=1] [bounces=8]
//     [rows=all|default] [lightpaths=N] [lightbounces=N] [at=X] [wide=X] [spread=X] [out=DIR]
// Scenes: a the empty box, b a brushed metal block in it, c a smooth glass block, d the light 10 times smaller across at
// 100 times the emission, e a smooth glass ball of flat triangles, f..i a block of smooth glass, mirror, rough glass
// and glass of IOR 1.0001; j the ceiling open to a mapped sky alone, bright above; k lamps besides the ceiling's light:
// a sphere, a rectangle facing down and an ellipse facing the camera; l the ceiling open to the sun 1e9 away under a
// dim sky, a small emitter on the right wall; m the back wall a mix of closures, Lambert and rough metal; n smooth normals
// on a diffuse and a glossy ball; o a half covered Lambert and a tinted pane of IOR 1; p a grey medium of g 0.3 filling
// the box and the camera, q one of coloured extinction and g -0.5, each also run with Cycles' volume bounces limited
// to 0 and 1 and with 3 transparent passes (fkBounceLimits); r f's glass dispersive; 1 and 2 c's block and the back
// wall scattering and passing rays straight on, 1 a mix of Lambert, Transparent (0.27) and rough metal, 2 half
// transmitting at IOR 1; 3 a ball of that and translucent about a lamp, its image known; 8 two sheets of glowing glass
// so near that a ray leaving one starts on the other, meeting it no distance from there; 9 a's right wall with normals
// painted into it; A a wall alone under a pane of clear glass and a sun of 0.01 degrees, its image known; C two clear
// panes before a glowing wall, seen past a diffuse wall's edge and lighting that wall by a mirror alone: black with 1
// transparent pass, as each path to the light takes 2; K two hollow balls of glass as good as smooth, of roughness
// 0.003 and 0.01; B under j's sky, below a slab of glass that passes shadow rays straight, tinted; D thin fog and E a
// matte floor under a small bright sky, below a pane black to all but shadow rays, their light known; G p's fog over a
// plate with a clear volume under it; H j with a rough metal block, its sky by the ray's kind and depth; N D with that
// sky; I j with a block of hair scattering alike all round; T C, its panes skipped by their shader; M a closed box seen
// from outside, in it a sphere lamp touching its wall and 1e-5 off it a glowing square and a rectangle lamp: black; L
// the three outside at that wall; P a matte plate 0.1 before a tilted glowing square of edge 40, lit as its geometry
// tells, its rays met in single precision, as L's and M's; O a rectangle, a ball lamp and another in a row, V the first
// two in one another, a ball lamp cutting them and one about all and the camera, before a mirror; S a floor below a
// tinted pane that parts light a little, below one of another tint, below a ball lamp; R a ball of glass that parts
// light before an absorbing one, under an even sky; W a ball lamp of a limit of bounces of its own, none, 0, 1 and 3,
// beside a rectangle of none, X j's sky limited so, a clear pane in both, no bounce; Q a plate in fog thinning toward
// its lamp, past a clear body, its image known; F a flat matte sheet of 1 along no axis, 1e-4 below a tinted pane under
// an even sky, lifted by its corners; Y a matte plate below a rectangle lying in a tilted black ceiling of edge 100,
// met in single precision; Z a plate below a clear pane and right above that a soft lamp, its image known; 0 a's walls
// with bumps of 35 degrees, glossy, glass, a translucent leaf, and a lamp without size; 5 a's box open to a sky
// dimmer by the clear panes on the way to it, two of them before the camera; 6 two spot lamps and a soft one;
// , two blocks of coated thick glass (IOR 1.5 under coat IOR 2.0, smooth and rough coat).
// Each frame renders every pixel once by pt_initial_hook (restir_initial with ReSTIR off, the walk through
// walkCallable) or bdpt_hook at paths() samples per pixel; a pixel's frame value is its addColor plus the splats
// landing on it, so that per pixel, per 4 x 4 block and over the image the frames give means and standard errors,
// splats' correlations between pixels included.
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
    uint32_t closure_offset = 0;  // Its first closure in fkClosureMaterial's
    bool encloses = false;
    bool alone = false;
    Medium volume = Medium{ZERO, ZERO};
    uint32_t fills = NONE;
};
static std::vector<Tri> tris;
static std::vector<uint32_t> offsets;  // First global triangle of each instance
static std::vector<std::array<V, 2>> boxes;  // Each instance's bounds
static V environment_color = ZERO;     // Black world: ambient and missed rays
static Medium camera_medium = Medium{ZERO, ZERO};  // The medium the camera is in
static float at = 0;                // The scene's triangles and its camera moved by this along each axis
static bool deepening = false;      // Whether fog of key 0 fills the scene, absorbing deepened(z) (Q)
static float deepened(float z) { return 0.1f * (4 - z); }
static V deepened_scatter = ZERO, deepened_extinction = ONE;  // Of 1 each by channel (U's scatters, coloured)
static bool alone_fog = false;      // Whether a volume alone of key 1 encloses a surface-volume (&)
static Medium alone_medium = Medium{ZERO, ZERO, 0};
static bool volumes = false;        // Whether the scene has volumes (p, q)
static bool dispersion_on = false;  // fcptDispersionUsed(), scenes r's, R's and S's
static bool apart = false;          // Whether a shadow ray passes what a path's ray doesn't (scenes B, D, E)
static bool covered = true;         // Whether D and E have their pane
static bool skipped = false;        // Whether instances 2 and 3 are no surface to their shader (T)
static bool hairy = false;          // Whether instance 2 is hair scattering alike all round (I)
static bool relief = false;         // Whether the normals painted are a relief's, a groove (0)
static bool aiming = false;         // Whether opaque surfaces aim toward refracted sun (7)
static V aim_dir = V(0, 0, 1);
static float aim_width = 0;
static bool by_path = false;        // Whether the world reads Light Path (H)
static bool passed_seen = false;     // Whether the world is dimmer by the straight passes to it, its camera's rays told apart (5)
static bool limited = false;        // Whether the first lamp or the sky has a limit of bounces of its own (W, X)
static uint32_t limit = 0xFFFFFFFFu;  // That limit, none by default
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
// ellipses emit toward -(a x b), radiance L; a sphere or soft lamp a spot where cone > -1, emitting toward directions
// within the cone of that cosine about axis alone
struct Lamp { V c, a, b; float r; uint32_t shape; V L; V axis = V(0, 0, 1); float cone = -1; };
static std::vector<Lamp> lamps;
static uint32_t sun = NONE;  // The lamp at infinity, else NONE
static float area(const Lamp& l) {
    const float ab = lengthv(crossv(l.a, l.b));
    return l.shape == 0 ? 4 * PI_F * (l.r > 0 ? l.r * l.r : 1) : l.shape == 1 ? 4 * ab : l.shape == 3 ? PI_F * l.r * l.r : PI_F * ab;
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
        const double mass = rows[y] > 0 ? rows[y] : 1;  // Of a black row, which no sample picks, 0 for each cell
        for (uint32_t x = 0; x < sky_w; x++)
            sum += cell[x], sky_cdf[y * (sky_w + 1) + x] = Vector<float, 4>(x + 1 == sky_w ? 1.0f
                : float(sum / mass), float(cell[x] / mass), 0, 0);
        total += rows[y];
    }
    double sum = 0;
    for (uint32_t y = 0; y < sky_h; y++)
        sum += rows[y], sky_cdf[y * (sky_w + 1) + sky_w] = Vector<float, 4>(y + 1 == sky_h ? 1.0f : float(sum / total),
            float(rows[y] / total), 0, 0);
}

static void buildLightTree();
static std::array<V, 2> boundsOf(uint32_t first, uint32_t end);
static std::vector<Material> closure_materials;
static std::vector<float> closure_weights;
// fkClosureMaterial and fkClosureWeight: scene m's back wall, a red Lambert and a rough white metal, half each; from 2
// scene x's block, Glass of IOR 1.45 (0.2) and Transparent (0.8), from 4 scene 1's
static Material mixMaterial(uint32_t offset, uint32_t k) { return closure_materials[offset + k]; }
static float mixWeight(uint32_t offset, uint32_t k) { return closure_weights[offset + k]; }
// ---- Camera: FCPT's pinhole, plane = x (2u / W - 1) + y (1 - 2v / H) + z, looking down -z into the box
struct Camera { V origin, x, y, z; };
static const Camera BOX_CAMERA = {V(0, 0, 3.5f), V(0.38f, 0, 0), V(0, 0.38f, 0), V(0, 0, -1)};
// scenes/cornell.blend's camera (scene t, cam=blender): its frame 0.5 x 0.3125 at 0.866, Blender's +x right, +z up
static const Camera BLEND_CAMERA = {V(0, 0, 3.5f), V(0.57735f, 0, 0), V(0, 0.360844f, 0), V(0, 0, -1)};
static Camera camera = BOX_CAMERA;
// The box [-1, 1]^3 open toward +z, the light a square of side `side` just below the ceiling facing down; scenes
// past i open the ceiling to a sky (j, l), add lamps (k), mix closures (m), smooth normals (n) or alpha passes (o)
// A surface's margin, rays leaving it start past; below 0 they meet what lies at their start too, as FCPT's, 8's what
// rounding put just behind it as well
static double margin = 1e-4;
static bool single = false;  // Whether rays meet triangles in single precision, as a graphics card's
static float lift = 1e-4f;  // Of a ray's start off its surface, below 0 the kernels' by its corners (geometryOffset)
static float lamp_r = 0.5f;  // radius=X: soft lamp radius for fog scenes =, @ and :
static void buildScene(char id) {
    margin = 1e-4, lift = 1e-4f, single = strchr("LMPY_~{}", id);
    tris.clear(), offsets.clear(), lamps.clear(), sun = NONE, sky_w = sky_h = 0, p_sky = p_sun = 0;
    deepening = id == 'Q' || id == 'U', alone_fog = id == '%' || id == '&', volumes = strchr("pqGQU^_~{}%&=@", id), dispersion_on = strchr("rRSJU", id);
    deepened_scatter = id == 'U' ? V(0.2f, 0.7f, 2) : ZERO, deepened_extinction = id == 'U' ? deepened_scatter : ONE;
    backfacing_black = id == 't' || id == '&', apart = strchr("BDENJ", id), by_path = strchr("HN5", id), passed_seen = id == '5', limited = strchr("WX", id), hairy = id == 'I', relief = id == '0' || id == '+', skipped = id == 'T', aiming = id == '7';
    environment_color = ZERO, camera_medium = Medium{ZERO, ZERO};
    // s: Principled walls (a dielectric coat of roughness 0.5 and IOR 1.5 over the diffuse), as Blender's defaults
    const auto wall = [&](V albedo) {
        Material m = lambert(albedo);
        if (id == 's') m.roughness = 0.5f, m.ior = 1.5f;
        return m;
    };
    if (id == 't') {
        // FCPT's scenes/cornell.blend as Blender has it, its 16 faces' corners and face normals (Blender's x, y, z
        // to x, z - 1, -y - 1.5, so that the camera at Blender's (0, -5, 1) sits at (0, 0, 3.5)), each quad split
        // (0, 1, 2), (0, 2, 3) as Blender's loop triangles; its left wall is not flat; the light diffuse as well as
        // emitting
        const auto at = [](float x, float y, float z) { return V(x, z - 1, -y - 1.5f); };
        const Material white = lambert(V(0.725f, 0.71f, 0.68f)), red = lambert(V(0.63f, 0.065f, 0.05f)),
            green = lambert(V(0.14f, 0.45f, 0.091f));
        Material light = lambert(V(0.78f, 0.78f, 0.78f));
        light.emissive = V(17, 12, 4);
        const float corners[16][12] = {
            {-1.01f, -0.99f, 0.0f, 1.0f, -0.99f, 0.0f, 1.0f, 1.04f, 0.0f, -0.99f, 1.04f, 0.0f},
            {-1.02f, -0.99f, 1.99f, -1.02f, 1.04f, 1.99f, 1.0f, 1.04f, 1.99f, 1.0f, -0.99f, 1.99f},
            {-0.99f, 1.04f, 0.0f, 1.0f, 1.04f, 0.0f, 1.0f, 1.04f, 1.99f, -1.02f, 1.04f, 1.99f},
            {1.0f, 1.04f, 0.0f, 1.0f, -0.99f, 0.0f, 1.0f, -0.99f, 1.99f, 1.0f, 1.04f, 1.99f},
            {-1.01f, -0.99f, 0.0f, -0.99f, 1.04f, 0.0f, -1.02f, 1.04f, 1.99f, -1.02f, -0.99f, 1.99f},
            {0.53f, -0.75f, 0.6f, 0.7f, -0.17f, 0.6f, 0.13f, 0.0f, 0.6f, -0.05f, -0.57f, 0.6f},
            {-0.05f, -0.57f, 0.0f, -0.05f, -0.57f, 0.6f, 0.13f, 0.0f, 0.6f, 0.13f, 0.0f, 0.0f},
            {0.53f, -0.75f, 0.0f, 0.53f, -0.75f, 0.6f, -0.05f, -0.57f, 0.6f, -0.05f, -0.57f, 0.0f},
            {0.7f, -0.17f, 0.0f, 0.7f, -0.17f, 0.6f, 0.53f, -0.75f, 0.6f, 0.53f, -0.75f, 0.0f},
            {0.13f, 0.0f, 0.0f, 0.13f, 0.0f, 0.6f, 0.7f, -0.17f, 0.6f, 0.7f, -0.17f, 0.0f},
            {-0.53f, -0.09f, 1.2f, 0.04f, 0.09f, 1.2f, -0.14f, 0.67f, 1.2f, -0.71f, 0.49f, 1.2f},
            {-0.53f, -0.09f, 0.0f, -0.53f, -0.09f, 1.2f, -0.71f, 0.49f, 1.2f, -0.71f, 0.49f, 0.0f},
            {-0.71f, 0.49f, 0.0f, -0.71f, 0.49f, 1.2f, -0.14f, 0.67f, 1.2f, -0.14f, 0.67f, 0.0f},
            {-0.14f, 0.67f, 0.0f, -0.14f, 0.67f, 1.2f, 0.04f, 0.09f, 1.2f, 0.04f, 0.09f, 0.0f},
            {0.04f, 0.09f, 0.0f, 0.04f, 0.09f, 1.2f, -0.53f, -0.09f, 1.2f, -0.53f, -0.09f, 0.0f},
            {-0.24f, -0.16f, 1.98f, -0.24f, 0.22f, 1.98f, 0.23f, 0.22f, 1.98f, 0.23f, -0.16f, 1.98f}};
        for (int f = 0; f < 16; f++) {
            const float* c = corners[f];
            const V q[4] = {at(c[0], c[1], c[2]), at(c[3], c[4], c[5]), at(c[6], c[7], c[8]), at(c[9], c[10], c[11])};
            // Blender's face normal, Newell's, as the hint: each triangle faces as its quad
            V n = ZERO;
            for (int i = 0; i < 4; i++) {
                const V u = q[i], v = q[(i + 1) % 4];
                n = n + V((u.y - v.y) * (u.z + v.z), (u.z - v.z) * (u.x + v.x), (u.x - v.x) * (u.y + v.y));
            }
            const Material& m = f == 15 ? light : f == 3 ? green : f == 4 ? red : white;
            // Corner normals Blender's face normal, as FCPT exports a flat face's: off the left wall's triangles
            const V corner[3] = {unit(n), unit(n), unit(n)};
            addTri(0, q[0], q[1], q[2], m, n, corner), addTri(0, q[0], q[2], q[3], m, n, corner);
        }
    } else {
        const Material white = wall(V(0.7f, 0.7f, 0.7f)), red = wall(V(0.6f, 0.06f, 0.06f)),
            green = wall(V(0.1f, 0.5f, 0.1f));
        const bool open = strchr("5jlBHIXJ", id);
        addQuad(0, V(-1, -1, -1), V(1, -1, -1), V(1, -1, 1), V(-1, -1, 1), white, V(0, 1, 0));  // Floor
        if (!open) addQuad(0, V(-1, 1, -1), V(1, 1, -1), V(1, 1, 1), V(-1, 1, 1), white, V(0, -1, 0));  // Ceiling
        addQuad(0, V(-1, -1, -1), V(1, -1, -1), V(1, 1, -1), V(-1, 1, -1), white, V(0, 0, 1));  // Back
        if (id == 'm') {
            // The back wall a mix of a red Lambert and a rough white metal, half each
            tris.back().closures = tris[tris.size() - 2].closures = 2;
            tris.back().m = tris[tris.size() - 2].m = closure_materials[0];
        }
        addQuad(0, V(-1, -1, -1), V(-1, 1, -1), V(-1, 1, 1), V(-1, -1, 1), red, V(1, 0, 0));    // Left
        addQuad(0, V(1, -1, -1), V(1, 1, -1), V(1, 1, 1), V(1, -1, 1), green, V(-1, 0, 0));     // Right
        if (id == '0') {
            Material leaf = lambert(V(0.2f, 0.2f, 0.2f));
            leaf.translucent = V(0.6f, 0.6f, 0.6f);
            addQuad(0, V(-0.6f, -0.5f, 0.1f), V(0.6f, -0.5f, 0.1f), V(0.6f, 0.5f, 0.1f), V(-0.6f, 0.5f, 0.1f), leaf, V(0, 0, 1));
        }
        const float side = id == 'd' ? 0.05f : 0.5f, emits = id == 'd' ? 1500 : 15, s = side / 2, y = 0.995f;
        if (!open && id != 's' && id != 'y' && id != '8' && id != '4' && id != '&' && id != '@')
            addQuad(1, V(-s, y, -s), V(s, y, -s), V(s, y, s), V(-s, y, s), lambert(ZERO, emits), V(0, -1, 0));
        if (id == 's') {
            // A rectangle lamp facing down under the ceiling and a Principled box, as Blender's Cornell box
            lamps.push_back({V(0, 0.98f, 0), V(0, 0, 0.25f), V(0.25f, 0, 0), 0, 1, V(15, 15, 15)});
            addBox(2, V(-0.3f, -0.4f, -0.3f), V(0.3f, 0.6f, 0.3f), 0.35f, wall(V(0.7f, 0.7f, 0.7f)));
        }
        if (id == 'b') {
            Material brushed = metal(V(0.9f, 0.7f, 0.5f), 0.6f);
            brushed.anisotropy = 0.8f, brushed.tangent = V(0.8f, 0.6f, 0);
            addBox(2, V(-0.3f, -0.4f, -0.3f), V(0.3f, 0.6f, 0.3f), 0.35f, brushed);
        }
        if (id == 'c') addBox(2, V(0.3f, -0.65f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, glass(1.5f));
        if (id == 'r') {
            Material m = glass(1.5f);
            m.dispersion = 0.5f;
            addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, m);
        }
        if (id == 'f') addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, glass(1.5f));
        if (id == 'g') addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, metal(V(0.9f, 0.9f, 0.9f), 0.0f));
        if (id == 'h') {
            Material m = glass(1.5f);
            m.roughness = 0.8f;
            addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, m);
            lamps.push_back({V(0.5f, 0.6f, 0.3f), ZERO, ZERO, 0, 0, V(9, 9, 9)});  // And a lamp without size
        }
        // Brushed metal and rough glass under a ball lamp of radius 0.02, which few of the rays off their facets meet
        if (id == '4') {
            Material brushed = metal(V(0.9f, 0.9f, 0.9f), 0.7f), m = glass(1.5f);
            brushed.anisotropy = 0.8f, brushed.tangent = V(0.8f, 0.6f, 0), m.roughness = 0.8f;
            addBox(2, V(-0.4f, -0.5f, -0.2f), V(0.3f, 0.5f, 0.3f), 0.35f, brushed);
            addBox(3, V(0.4f, -0.6f, 0.2f), V(0.35f, 0.35f, 0.35f), -0.5f, m);
            lamps.push_back({V(0, 0.95f, 1.6f), ZERO, ZERO, 0.02f, 0, V(9600, 9600, 9600)});  // Above the view
        }
        if (id == 'i') addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, glass(1.0001f));
        if (id == 'e') addBall(2, V(0.1f, -0.55f, 0.1f), 0.45f, 2, glass(1.5f));
        // B: under j's sky, a slab of glass that lets shadow rays pass tinted, as a Mix Shader by Is Shadow Ray does
        if (id == 'B') addBox(3, V(0, 0.8f, 0), V(0.99f, 0.05f, 0.99f), 0, glass(1.333f));
        // J: B's of glass that parts light, a ball of it below, whose own shadow rays pass otherwise than its paths
        // U: a ball that parts light in a box of fog that deepens away and scatters blue ten times as much as red
        if (id == 'J' || id == 'U') {
            Material m = glass(id == 'J' ? 1.333f : 1.5f);
            m.dispersion = 0.1f;
            if (id == 'J') addBox(3, V(0, 0.8f, 0), V(0.99f, 0.05f, 0.99f), 0, m);
            m.roughness = 0.3f, m.albedo = V(0.9f, 0.6f, 0.3f);
            addBall(2, V(0.1f, -0.45f, 0.1f), 0.45f, 2, m);
        }
        if (id == 'U') {  // The fog in a box of its own, as light subpaths start in none else
            addBox(4, ZERO, V(0.97f, 0.97f, 0.97f), 0, glass(1.0f));
            for (Tri& t : tris) if (t.instance == 4) t.encloses = true, t.fills = 0;
        }
        // Two hollow balls of glass: a light path through one meets four faces, each multiplying the last one's error
        if (id == 'K') for (int i = 0; i < 4; i++) {
            Material m = glass(1.185f);
            m.roughness = i < 2 ? 0.003f : 0.01f;
            addBall(2 + i, V(i < 2 ? -0.42f : 0.42f, -0.55f, 0.1f), i % 2 ? 0.36f : 0.4f, 1, m);
            if (i % 2) for (Tri& t : tris) if (t.instance == uint32_t(2 + i))
                std::swap(t.b, t.c), t.n = t.na = t.nb = t.nc = scaled(t.n, -1);
        }
        if (id == 'H') addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, metal(V(0.9f, 0.9f, 0.9f), 0.4f));
        if (id == 'I') addBox(2, V(0.3f, -0.6f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, lambert(V(0.9f, 0.7f, 0.5f)));
        // Two clear panes before the camera alone, past which a sky above the box lights it, and a lamp in it
        if (id == '5') {
            for (const float z : {2.8f, 2.9f}) addQuad(3, V(-1, -1, z), V(1, -1, z), V(1, 1, z), V(-1, 1, z), glass(1.0f), V(0, 0, 1));
            setSky(16, 8, ZERO);
            for (const int x : {3, 4}) for (const int y : {3, 4}) sky_texels[y * 16 + x] = V(12, 10, 8);
            p_sky = 0.5f;
            lamps.push_back({V(-0.3f, 0.1f, -0.3f), ZERO, ZERO, 0.15f, 0, V(3, 4, 5)});
        }
        if (id == 'j' || id == 'B' || id == 'J' || id == 'H' || id == 'I' || id == 'X') {
            // The sky alone, bright about +y above the open ceiling
            setSky(16, 8, V(0.25f, 0.3f, 0.45f));
            sky_texels[3 * 16 + 4] = V(40, 34, 26), sky_texels[3 * 16 + 3] = V(10, 9, 8),
                sky_texels[4 * 16 + 4] = V(10, 9, 8), sky_texels[4 * 16 + 3] = V(6, 6, 6);
            p_sky = 1;
        }
        if (id == 'W') {
            lamps.push_back({V(-0.45f, 0.25f, -0.35f), ZERO, ZERO, 0.1f, 0, V(120, 100, 80)});
            lamps.push_back({V(0.45f, 0.92f, -0.45f), V(0, 0, 0.12f), V(0.18f, 0, 0), 0, 1, V(20, 20, 20)});
        }
        if (id == 'W' || id == 'X') addQuad(3, V(-0.8f, -1, 0.2f), V(0.5f, -1, 0.2f), V(0.5f, 0.6f, 0.2f),
            V(-0.8f, 0.6f, 0.2f), glass(1.0f), V(0, 0, 1));
        if (id == 'k') {
            // A sphere lamp, a rectangle facing down and an ellipse on the back wall facing the camera
            lamps.push_back({V(-0.45f, 0.25f, -0.35f), ZERO, ZERO, 0.1f, 0, V(12, 10, 8)});
            lamps.push_back({V(0.45f, 0.92f, -0.45f), V(0, 0, 0.12f), V(0.18f, 0, 0), 0, 1, V(20, 20, 20)});
            lamps.push_back({V(0.35f, -0.25f, -0.97f), V(0, 0.15f, 0), V(0.2f, 0, 0), 0, 2, V(4, 8, 14)});
        }
        if (id == 'l') {
            // The sun 1e9 away, 0.5 degrees in radius, a dim sky and a small emitter on the right wall
            setSky(16, 8, V(0.05f, 0.07f, 0.12f));
            const V toward = unit(V(0.3f, 1, -0.25f));
            const float far = 1e9f;
            lamps.push_back({scaled(toward, far), ZERO, ZERO, far * sinf(0.5f * PI_F / 180), 0, V(8000, 7000, 5500)});
            sun = 0, p_sun = 0.5f, p_sky = 0.25f;
            addQuad(1, V(0.995f, -0.5f, -0.6f), V(0.995f, -0.2f, -0.6f), V(0.995f, -0.2f, -0.3f),
                V(0.995f, -0.5f, -0.3f), lambert(ZERO, 4), V(-1, 0, 0));
        }
        if (id == 'n') {
            // Smooth normals a few degrees off the faces: a diffuse ball and a glossy one
            addBall(2, V(-0.4f, -0.6f, -0.3f), 0.38f, 1, lambert(V(0.8f, 0.8f, 0.6f)), 0.25f);
            addBall(3, V(0.4f, -0.62f, 0.15f), 0.36f, 1, metal(V(0.95f, 0.8f, 0.5f), 0.3f), 0.25f);
        }
        if (id == 'y' || id == 'z') {
            // Four balls of 20 triangles, their normals up to 37 degrees off the faces, so that many rays sampled leave
            // to the wrong side of the face: diffuse, rough metal, a mirror and rough glass, under a rectangle lamp
            // the ceiling's size or, no box around them, under a sky
            if (id == 'y') lamps.push_back({V(0, 0.98f, 0), V(0, 0, 0.9f), V(0.9f, 0, 0), 0, 1, V(2, 2, 2)});
            else tris.clear(), setSky(16, 8, V(0.5f, 0.5f, 0.5f)), p_sky = 1;
            Material rough = glass(1.5f);
            rough.roughness = 0.3f;
            addBall(2, V(-0.48f, 0.4f, 0), 0.48f, 0, lambert(V(0.9f, 0.9f, 0.9f)), 1);
            addBall(3, V(0.48f, 0.4f, 0), 0.48f, 0, metal(V(0.9f, 0.9f, 0.9f), 0.3f), 1);
            addBall(4, V(-0.48f, -0.5f, 0), 0.48f, 0, metal(V(0.9f, 0.9f, 0.9f), 0), 1);
            addBall(5, V(0.48f, -0.5f, 0), 0.48f, 0, rough, 1);
        }
        if (id == 'o') {
            // A yellow Lambert half covered before the back wall, a tinted pane of IOR 1 nearer the camera
            addQuad(2, V(-0.7f, -0.9f, -0.4f), V(-0.1f, -0.9f, -0.4f), V(-0.1f, 0.1f, -0.4f), V(-0.7f, 0.1f, -0.4f),
                lambert(V(0.8f, 0.7f, 0.1f)), V(0, 0, 1));
            tris.back().coverage = tris[tris.size() - 2].coverage = 0.5f;
            addQuad(3, V(0.05f, -1, 0.3f), V(0.75f, -1, 0.3f), V(0.75f, 0.4f, 0.3f), V(0.05f, 0.4f, 0.3f),
                glass(1.0f, V(0.3f, 0.8f, 0.9f)), V(0, 0, 1));
        }
        if (id == 'v') {
            // The lobes of other kinds: a sheen box, a translucent one, a diffuse and a glossy toon ball, a coated
            // back wall
            Material sheen = lambert(V(0.3f, 0.5f, 0.7f));
            sheen.sheen = V(0.9f, 0.8f, 0.6f), sheen.sheen_roughness = 0.4f;
            addBox(2, V(-0.45f, -0.6f, -0.35f), V(0.3f, 0.4f, 0.3f), 0.4f, sheen);
            Material translucent = lambert(V(0.2f, 0.2f, 0.2f));
            translucent.translucent = V(0.6f, 0.7f, 0.3f);
            addBox(3, V(0.45f, -0.75f, -0.4f), V(0.25f, 0.25f, 0.25f), -0.3f, translucent);
            Material toon = lambert(V(0.8f, 0.6f, 0.5f)), glossy_toon = metal(V(0.9f, 0.9f, 0.8f), 0.2f);
            toon.toon = V(0.8f, 0.8f * 0.5f, 0.8f * 0.2f), glossy_toon.toon = V(-0.8f, -0.8f * 0.3f, -0.8f * 0.1f);
            addBall(4, V(-0.2f, -0.2f, 0.35f), 0.22f, 2, toon, 1);
            addBall(5, V(0.4f, -0.25f, 0.25f), 0.22f, 2, glossy_toon, 1);
            for (Tri& t : tris)
                if (t.instance == 0 && t.n.z > 0.5f) t.m.coat = 0.8f, t.m.coat_roughness = 0.1f;
        }
        if (id == 'w') {
            // Soft lamps (Cycles' soft falloff, shape 3): one under the ceiling, a small one low by the left wall,
            // and a rough metal box catching both
            lamps.push_back({V(0.1f, 0.6f, -0.2f), ZERO, ZERO, 0.12f, 3, V(30, 26, 20)});
            lamps.push_back({V(-0.7f, -0.6f, 0.2f), ZERO, ZERO, 0.04f, 3, V(200, 120, 60)});
            addBox(2, V(0.35f, -0.6f, -0.3f), V(0.3f, 0.4f, 0.3f), 0.4f, metal(V(0.9f, 0.8f, 0.6f), 0.25f));
        }
        if (id == '6') {
            // Spot lamps: a wide one high on the left toward the floor's right, a narrow one toward the back wall, a soft
            // one of a wide disk toward the left wall
            lamps.push_back({V(-0.5f, 0.7f, -0.3f), ZERO, ZERO, 0.08f, 0, V(60, 50, 40), unit(V(0.6f, -1, -0.2f)),
                cosf(35 * PI_F / 180)});
            lamps.push_back({V(0.5f, 0.3f, 0.2f), ZERO, ZERO, 0.05f, 0, V(300, 300, 400), unit(V(-0.2f, -0.3f, -1)),
                cosf(12 * PI_F / 180)});
            lamps.push_back({V(0.3f, -0.4f, -0.2f), ZERO, ZERO, 0.15f, 3, V(30, 20, 40), unit(V(-1, 0.2f, -0.1f)),
                cosf(22.5f * PI_F / 180)});
        }
        if (id == 'x') {
            // c's block a mix of Glass of IOR 1.45 (weight 0.2) and Transparent (weight 0.8), each closure refracting
            // by its own IOR
            const uint32_t first = uint32_t(tris.size());
            addBox(2, V(0.3f, -0.65f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, closure_materials[2]);
            for (uint32_t i = first; i < tris.size(); i++) tris[i].closures = 2, tris[i].closure_offset = 2;
        }
        if (id == '1' || id == '2') {
            // c's block and the back wall
            Material m = closure_materials[4];
            m.transmission = id == '1' ? closure_weights[5] : 0.5f;
            addBox(2, V(0.3f, -0.65f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.5f, m);
            for (Tri& t : tris)
                if (t.instance == 2 || (t.instance == 0 && t.n.z > 0.5f))
                    t.m = m, t.closures = id == '1' ? 3 : 0, t.closure_offset = 4;
        }
        if (id == '3') {
            // A ball alone, 0.3 transmitting at IOR 1 and translucent, filling the view, a lamp at its centre beside it
            Material leaf = lambert(V(0.7f, 0.7f, 0.7f));
            leaf.transmission = 0.3f, leaf.ior = 1, leaf.translucent = V(0.3f, 0.3f, 0.3f);
            tris.clear(), addBall(2, V(1.9f, 0, 0), 3.3f, 3, leaf);
            lamps.push_back({V(1.9f, 0, 0), ZERO, ZERO, 0.3f, 0, V(121, 121, 121)});
        }
        if (id == '8') {
            Material skin = glass(1.02f);
            skin.roughness = 0.15f, skin.emissive = V(0.3f, 0.1f, 0.2f);
            // A lift apart, both exact, and a margin that lets a ray meet a face at no distance, as FlexCudaPT's of 1e-4
            // doesn't; more than the last 1e-4 of a shadow ray, which it doesn't look at
            margin = -1e-6, lift = 1 / 512.0f;
            for (const float y : {-0.5f, -0.5f + lift})
                addQuad(2, V(-0.9f, y, -0.9f), V(0.9f, y, -0.9f), V(0.9f, y, 0.9f), V(-0.9f, y, 0.9f), skin,
                    V(0, 1, 0));
        }
        if (id == 'A') {
            const V toward = unit(V(0.2f, 0.5f, 1));
            const float far = 1e9f;
            tris.clear(), offsets.clear();
            addQuad(0, V(-2.5f, -2.5f, -1), V(2.5f, -2.5f, -1), V(2.5f, 2.5f, -1), V(-2.5f, 2.5f, -1), lambert(V(0.7f, 0.7f, 0.7f)),
                V(0, 0, 1));
            // Behind the camera, where the sun's way to all that is seen crosses it
            for (const float z : {9.0f, 9.1f}) addQuad(1, V(-0.6f, 2.4f, z), V(4.6f, 2.4f, z), V(4.6f, 7.6f, z), V(-0.6f, 7.6f, z),
                glass(1.5f), V(0, 0, z > 9 ? 1 : -1));
            lamps.push_back({scaled(toward, far), ZERO, ZERO, far * sinf(0.01f * PI_F / 180), 0,
                V(1e8f, 1e8f, 1e8f)});
            sun = 0, p_sun = 1;
        }
        if (id == 'D' || id == 'E' || id == 'N') {
            // Four cells of a sky about +y alone, over thin fog or a matte floor, below a pane black to a path's ray
            tris.clear(), offsets.clear(), setSky(16, 8, V(1e-4f, 1e-4f, 1e-4f)), p_sky = 1;
            for (const int cell : {51, 52, 67, 68}) sky_texels[cell] = V(20, 20, 20);
            addQuad(0, V(-3, -3, -2), V(3, -3, -2), V(3, 3, -2), V(-3, 3, -2), lambert(ZERO), V(0, 0, 1));
            if (id == 'E') addQuad(1, V(-3, -1, -2), V(3, -1, -2), V(3, -1, 1), V(-3, -1, 1), lambert(V(0.7f, 0.7f, 0.7f)),
                V(0, 1, 0));
            if (id != 'E') {
                addBox(1, V(0, 0, 0), V(0.99f, 0.99f, 0.99f), 0, glass(1.0f)), volumes = true;
                for (Tri& t : tris) if (t.instance == 1) t.encloses = true, t.volume = Medium{V(0.05f, 0.05f, 0.05f),
                    V(0.05f, 0.05f, 0.05f)};
            }
            if (covered) addBox(3, V(0, 1.5f, 0), V(4, 0.05f, 4), 0, lambert(ZERO));
        }
        if (id == 'P') {
            // Seen from between the plate and its light, straight on
            const V n = unit(V(0.3f, 0.5f, 0.8f)), a = unit(crossv(n, V(0, 1, 0))), b = crossv(a, n);
            lift = 0, tris.clear(), offsets.clear();
            for (const uint32_t i : {0u, 1u}) {
                const V c = scaled(n, i ? 0 : 0.1f), x = scaled(a, i ? 20 : 0.05f), y = scaled(b, i ? 20 : 0.05f);
                addQuad(i, c - x - y, c + x - y, c + x + y, c - x + y, i ? lambert(ZERO, 1) : white, scaled(n, i ? 1 : -1));
            }
            camera = Camera{scaled(n, 0.05f), scaled(a, 0.38f), scaled(b, 0.38f), n};
        }
        if (id == 'L' || id == 'M') {
            // Flat faces' rays start on them, as renderers' (geometryOffset)
            const float side = id == 'M' ? -1 : 1;
            lift = 0, tris.clear(), offsets.clear(), addBox(0, V(0, 0, -0.5f), V(1, 1, 0.5f), 0, white);
            for (const float y : {-1.0f, 1.0f})
                addQuad(0, V(-1, y, 0.1f), V(1, y, 0.1f), V(1, y, 1), V(-1, y, 1), white, V(0, -y, 0));
            lamps.push_back({V(-0.5f, 0.3f, side * 0.1f), ZERO, ZERO, 0.1f, 0, V(12, 12, 12)});
            const float x = 0.2f, y = -0.3f, z = side * 1e-5f;
            lamps.push_back({V(0.5f, 0.3f, z), V(x, 0, 0), V(0, -x, 0), 0, 1, V(8, 8, 8)});
            addQuad(1, V(-x, y - x, z), V(x, y - x, z), V(x, y + x, z), V(-x, y + x, z), lambert(ZERO, 8),
                V(0, 0, side));
        }
        if (id == 'R') {
            tris.clear(), offsets.clear(), environment_color = ONE;
            Material m = glass(1.5f);
            m.dispersion = 0.1f;
            Material within = glass(1.5f);
            within.absorption = V(0.9f, 0.6f, 0.14f);
            addBall(0, V(0, 0, 1), 0.7f, 2, m, 1), addBall(1, V(0, 0, -1), 1, 2, within, 1);
            camera = Camera{V(0, 0, 3), V(0.1f, 0, 0), V(0, 0.1f, 0), V(0, 0, -1)};
        }
        if (id == 'S') {
            tris.clear(), offsets.clear();
            addQuad(0, V(-6, 0, -6), V(6, 0, -6), V(6, 0, 6), V(-6, 0, 6), lambert(V(0.5f, 0.5f, 0.5f)), V(0, 1, 0));
            addBox(1, V(0, 1.5f, 0), V(3, 0.05f, 3), 0, glass(1.5f, V(0.9f, 0.3f, 0.1f)));
            Material m = glass(1.5f, V(0.3f, 0.8f, 0.5f));
            m.dispersion = 0.1f;
            addBox(2, V(0, 1.2f, 0), V(3, 0.1f, 3), 0, m);
            lamps.push_back({V(0, 2.2f, 0), ZERO, ZERO, 0.5f, 0, V(3, 5, 6)});
            camera = Camera{V(0, 0.55f, 0), V(1.2f, 0, 0), V(0, 0, -1.2f), V(0, -1, 0)};
        }
        if (id == 'Y') {
            const V n = unit(V(0.3f, 0.5f, 0.8f)), a = unit(crossv(n, V(0, 1, 0))), b = crossv(a, n);
            lift = 0, tris.clear(), offsets.clear();
            for (const uint32_t i : {0u, 1u}) {
                const V c = scaled(n, i ? 1 : -1), x = scaled(a, i ? 50 : 0.2f), y = scaled(b, i ? 50 : 0.2f);
                addQuad(i, c - x - y, c + x - y, c + x + y, c - x + y, i ? lambert(ZERO) : white, scaled(n, i ? -1 : 1));
            }
            lamps.push_back({n, scaled(b, 0.2f), scaled(a, 0.2f), 0, 1, V(8, 8, 8)});
            camera = Camera{scaled(n, -0.6f), scaled(a, -0.38f), scaled(b, 0.38f), scaled(n, -1)};
        }
        if (id == 'F') {
            // Its normals short of 1 by some of their last bits, as a renderer's flat faces' may be
            tris.clear(), offsets.clear(), environment_color = ONE, lift = -1, margin = 1e-5;
            const V n = unit(V(0.3f, 0.5f, 0.8f)), a = unit(crossv(n, V(0, 1, 0))), b = crossv(a, n);
            for (const uint32_t i : {0u, 1u}) {
                const V c = scaled(n, i ? 1e-4f : 0), x = scaled(a, 0.5f), y = scaled(b, 0.5f);
                addQuad(i, c - x - y, c + x - y, c + x + y, c - x + y, i ? glass(1, scaled(ONE, 0.5f))
                    : lambert(scaled(ONE, 0.8f)), n);
            }
            for (Tri& t : tris) t.n = t.na = t.nb = t.nc = scaled(t.n, 0.9999998f);
            camera = Camera{n, scaled(a, 0.38f), scaled(b, -0.38f), scaled(n, -1)};
        }
        if (id == 'Z') {
            tris.clear(), offsets.clear();
            addQuad(0, V(-3, -3, -1), V(3, -3, -1), V(3, 3, -1), V(-3, 3, -1), white, V(0, 0, 1));
            addQuad(1, V(-9, -9, 0.9f), V(9, -9, 0.9f), V(9, 9, 0.9f), V(-9, 9, 0.9f), glass(1.0f), V(0, 0, -1));
            lamps.push_back({V(0, 0, 1), ZERO, ZERO, 1, 3, V(10, 10, 10)});
            camera = Camera{V(0, 0, 0.5f), V(0.8f, 0, 0), V(0, 0.8f, 0), V(0, 0, -1)};
        }
        if (id == '^' || id == '_') {
            // FK #192: homogeneous fog box standing coplanar on floor (y = -1), camera outside; _ uses FCPT's
            // single-precision intersection and non-positive margin
            if (id == '_') margin = -1e-6;
            Medium medium = Medium{V(0.3f, 0.3f, 0.3f), V(0.6f, 0.6f, 0.6f)};
            medium.g = 0;
            const uint32_t first = uint32_t(tris.size());
            addBox(2, V(-0.1f, -0.55f, 0.3f), V(0.45f, 0.45f, 0.45f), 0, glass(1.0f));
            for (uint32_t i = first; i < tris.size(); i++) tris[i].encloses = true, tris[i].volume = medium;
            lamps.push_back({V(-0.6f, 0.3f, 0.2f), ZERO, ZERO, 0.08f, 3, V(40, 40, 40)});
            lamps.push_back({V(0.6f, 0.5f, -0.2f), V(0, 0, 0.12f), V(0.12f, 0, 0), 0, 1, V(30, 30, 30)});
        }
        if (id == '~') {
            // Stacked coplanar fog boxes standing on a transmitting thin glass pane (y = -0.3) over an air-filled
            // floor (y = -1), with a lamp inside the inner fog box and one in air below the pane
            margin = -1e-6;
            Material pane = glass(1.5f, 0.15f);
            addQuad(2, V(-0.8f, -0.3f, -0.8f), V(0.8f, -0.3f, -0.8f), V(0.8f, -0.3f, 0.8f), V(-0.8f, -0.3f, 0.8f),
                pane, V(0, 1, 0));
            Medium outer = Medium{V(0.25f, 0.25f, 0.25f), V(0.5f, 0.5f, 0.5f)}; outer.g = 0;
            Medium inner = Medium{V(0.5f, 0.5f, 0.5f), V(1.0f, 1.0f, 1.0f)}; inner.g = 0;
            const uint32_t f1 = uint32_t(tris.size());
            addBox(3, V(0, 0.125f, 0), V(0.6f, 0.425f, 0.6f), 0, glass(1.0f));
            for (uint32_t i = f1; i < tris.size(); i++) tris[i].encloses = true, tris[i].volume = outer;
            const uint32_t f2 = uint32_t(tris.size());
            addBox(4, V(0, -0.025f + 1.5e-5f, 0), V(0.35f, 0.275f - 1.5e-5f, 0.35f), 0, glass(1.0f));
            for (uint32_t i = f2; i < tris.size(); i++) tris[i].encloses = true, tris[i].volume = inner;
            lamps.push_back({V(0, 0.0f, 0), ZERO, ZERO, 0.06f, 3, V(30, 30, 30)});
            lamps.push_back({V(0, -0.75f, 0), ZERO, ZERO, 0.06f, 3, V(30, 30, 30)});
        }
        if (id == '{' || id == '}') {
            // Controlled coplanar hit-order pair: vertical frosted glass pane (z = 0.5) sharing its plane with the
            // front face of a dense absorbing fog box (z in [-0.98, 0.5]); { puts boundary first, } puts pane first
            margin = -1e-6;
            Material pane = glass(1.5f, 0.25f);
            Medium fog = Medium{V(0.3f, 0.3f, 0.3f), V(2.0f, 2.0f, 2.0f)}; fog.g = 0;
            auto addPane = [&](uint32_t inst) {
                addQuad(inst, V(-0.98f, -0.98f, 0.5f), V(0.98f, -0.98f, 0.5f), V(0.98f, 0.98f, 0.5f),
                    V(-0.98f, 0.98f, 0.5f), pane, V(0, 0, 1));
            };
            auto addFog = [&](uint32_t inst) {
                const uint32_t f = uint32_t(tris.size());
                addBox(inst, V(0, 0, -0.24f), V(0.98f, 0.98f, 0.74f), 0, glass(1.0f));
                for (uint32_t i = f; i < tris.size(); i++) tris[i].encloses = true, tris[i].volume = fog;
            };
            if (id == '{') { addFog(2); addPane(3); } else { addPane(2); addFog(3); }
            lamps.push_back({V(0, 0.3f, -0.3f), ZERO, ZERO, 0.06f, 3, V(40, 40, 40)});
            lamps.push_back({V(0, 0.3f, 0.8f), ZERO, ZERO, 0.06f, 3, V(40, 40, 40)});
        }
        if (id == 'O' || id == 'V') {
            tris.clear(), offsets.clear();
            addTri(0, V(0, 0, 9), V(1, 0, 9), V(0, 1, 9), lambert(ZERO), V(0, 0, 1));  // Behind the camera
            lamps = {{V(0, 0, 0), ZERO, ZERO, 0.5f, 0, V(1, 1, 1)}, {V(0, 0, 1), V(0, 0.2f, 0), V(0.2f, 0, 0), 0, 1,
                V(4, 4, 4)}, {V(-0.3f, 0, -3), ZERO, ZERO, 0.6f, 0, V(8, 8, 8)}};
            if (id == 'V') {
                lamps[1].c.z = 0.1f, lamps[2] = {V(0.2f, 0.1f, -0.4f), ZERO, ZERO, 0.5f, 0, V(2, 2, 2)};
                lamps.push_back({V(0, 0, 2), ZERO, ZERO, 4, 0, V(0.5f, 0.5f, 0.5f)});
                addQuad(1, V(-9, -9, -3), V(9, -9, -3), V(9, 9, -3), V(-9, 9, -3), metal(V(1, 1, 1), 0), V(0, 0, 1));
            }
        }
        if (id == 'Q') {
            // Between plate and camera a body of IOR 1 with no medium in it; the lamp behind the camera
            tris.clear(), offsets.clear();
            addQuad(0, V(-2.5f, -2.5f, -1), V(2.5f, -2.5f, -1), V(2.5f, 2.5f, -1), V(-2.5f, 2.5f, -1), white, V(0, 0, 1));
            addQuad(1, V(-0.2f, -0.2f, 3.9f), V(0.2f, -0.2f, 3.9f), V(0.2f, 0.2f, 3.9f), V(-0.2f, 0.2f, 3.9f),
                lambert(ZERO, 4000), V(0, 0, -1));
            addBox(2, V(0, 0, 2.25f), V(4, 4, 0.25f), 0, glass(1.0f));
            addBox(3, V(0, 0, 1), V(5, 5, 3), 0, glass(1.0f));
            for (Tri& t : tris) if (t.instance > 1) t.encloses = true, t.fills = t.instance == 3 ? 0 : NONE;
            camera_medium.extinction = scaled(ONE, deepened(3.5f));
        }
        if (id == 'C' || id == 'T') {
            tris.clear(), offsets.clear();
            const auto level = [&](uint32_t instance, float x0, float x1, float z, const Material& m, float up) {
                addQuad(instance, V(x0, -9, z), V(x1, -9, z), V(x1, 9, z), V(x0, 9, z), m, V(0, 0, up));
            };
            level(0, -9, 1, -1, white, 1), level(1, 1.5f, 4, -3, lambert(ZERO, 1), 1);
            level(2, 1, 9, -2, glass(1), 1), level(3, 1, 9, -2.5f, glass(1), 1);
            level(4, 0.7f, 4, 2, metal(V(0.9f, 0.9f, 0.9f), 0), -1);
        }
        if (id == '9') for (Tri& t : tris) if (t.instance == 0 && t.n.x < -0.5f) t.na = t.nb = t.nc = V(0.5f, 0, -0.8660254f);
        if (id == '0') {
            // Every face of the box leaning by 35 degrees to one side in one half and to the other in the other
            for (Tri& t : tris) if (t.instance == 0) {
                const V along = unit(fabsf(t.n.y) > 0.5f ? V(1, 0, 0.6f) : crossv(t.n, V(0.4f, 1, 0)));
                t.na = t.nb = t.nc = scaled(t.n, 0.8191520f) + scaled(along, t.local % 2 ? 0.5735764f : -0.5735764f);
                if (fabsf(t.n.x) > 0.5f) t.m.ior = 1.5f, t.m.roughness = t.n.x > 0 ? 0 : 0.4f;
                if (t.n.z > 0.5f && t.m.translucent.x == 0) t.m.metallic = 1, t.m.roughness = 0.9f;
                if (t.n.z < -0.5f) t.m = glass(1.5f), t.m.roughness = 0.4f;
            }
            lamps.push_back({V(0.5f, 0.6f, 0.3f), ZERO, ZERO, 0, 0, V(3, 3, 3)});
        }
        if (id == '+') {
            // Pure rough coat, partial tinted coat, shared-groove bumped coated metal (rough and sharp r=0.01),
            // grooved smooth-coat rough metal, and coat-bumped metal (rough and sharp r=0.01)
            for (Tri& t : tris) if (t.instance == 0) {
                if (t.n.x > 0.5f) { t.m = lambert(V(0.1f, 0.1f, 0.1f)); t.m.coat = 1, t.m.coat_roughness = 0.2f, t.m.coat_ior = 2.5f, t.m.coat_tint = ONE; }
                if (t.n.x < -0.5f) { t.m = lambert(V(0.8f, 0.8f, 0.8f)); t.m.coat = 0.5f, t.m.coat_roughness = 0.1f, t.m.coat_ior = 2.0f, t.m.coat_tint = V(0.9f, 0.4f, 0.2f); }
                if (t.n.z > 0.5f) {
                    const bool sharp = t.local % 2 != 0;
                    t.m = metal(V(0.9f, 0.9f, 0.9f), sharp ? 0.01f : 0.15f);
                    t.m.coat = 1, t.m.coat_roughness = sharp ? 0.01f : 0.2f, t.m.coat_ior = 1.5f, t.m.coat_tint = ONE;
                    const V along = unit(crossv(t.n, V(0.4f, 1, 0)));
                    t.na = t.nb = t.nc = scaled(t.n, sharp ? 0.7071068f : 0.8660254f) + scaled(along, sharp ? 0.7071068f : -0.5f);
                }
                if (t.n.y > 0.5f) {
                    t.m = metal(V(0.9f, 0.9f, 0.9f), 0.5f); t.m.coat = 1, t.m.coat_roughness = 0.0f, t.m.coat_ior = 1.5f, t.m.coat_tint = ONE;
                    const V along = unit(crossv(t.n, V(1, 0, 0.4f)));
                    t.na = t.nb = t.nc = scaled(t.n, 0.8660254f) + scaled(along, t.local % 2 ? 0.5f : -0.5f);
                }
            }
            const uint32_t first = uint32_t(tris.size());
            addBox(2, V(0.1f, -0.55f, 0.1f), V(0.35f, 0.35f, 0.35f), -0.4f, metal(V(0.9f, 0.85f, 0.7f), 0.15f));
            for (uint32_t i = first; i < tris.size(); i++) {
                const bool sharp = (i - first) % 2 != 0;
                Tri& t = tris[i]; t.m.roughness = sharp ? 0.01f : 0.15f;
                t.m.coat = 1, t.m.coat_roughness = sharp ? 0.01f : 0.2f, t.m.coat_ior = 1.5f, t.m.coat_tint = ONE;
                const V along = unit(fabsf(t.n.y) > 0.5f ? V(1, 0, 0) : crossv(t.n, V(0, 1, 0)));
                t.m.coat_normal = scaled(t.n, sharp ? 0.8191520f : 0.9063078f) + scaled(along, sharp ? 0.5735764f : 0.4226183f);
            }
        }
        if (id == ',') {
            Material m0 = glass(1.5f), m1 = glass(1.5f);
            m0.roughness = 0.05f, m0.coat = 1, m0.coat_ior = 2.0f, m0.coat_tint = ONE;
            m1.roughness = 0.30f, m1.coat = 1, m1.coat_ior = 2.0f, m1.coat_roughness = 0.2f, m1.coat_tint = ONE;
            addBox(2, V(0.4f, -0.6f, 0.25f), V(0.28f, 0.35f, 0.28f), -0.5f, m0);
            addBox(3, V(-0.45f, -0.55f, -0.3f), V(0.25f, 0.4f, 0.25f), 0.35f, m1);
        }
        if (id == 'u') {
            // A tinted pane of IOR 1 across the box just under the light: every light path's last edge passes it
            addQuad(2, V(-1, 0.9f, -1), V(1, 0.9f, -1), V(1, 0.9f, 1), V(-1, 0.9f, 1), glass(1.0f, V(0.9f, 0.8f, 0.7f)),
                V(0, -1, 0));
        }
        if (id == '-') {
            // Coated transmitting panes of base IOR 1 across the box under the light: full tinted and partial coat
            Material full = glass(1.0f, ONE), half = glass(1.0f, ONE);
            full.coat = 1, full.coat_roughness = 0, full.coat_ior = 1.5f, full.coat_tint = V(0.9f, 0.8f, 0.7f);
            half.coat = 0.5f, half.coat_roughness = 0, half.coat_ior = 1.5f, half.coat_tint = ONE;
            addQuad(2, V(-1, 0.9f, -1), V(0, 0.9f, -1), V(0, 0.9f, 1), V(-1, 0.9f, 1), full, V(0, -1, 0));
            addQuad(3, V(0, 0.9f, -1), V(1, 0.9f, -1), V(1, 0.9f, 1), V(0, 0.9f, 1), half, V(0, -1, 0));
        }
        if (id == '=') {
            // Soft lamp of radius lamp_r in homogeneous absorbing fog (sigma_t = 1), exact Beer-Lambert known
            tris.clear(), offsets.clear();
            addQuad(0, V(-3, -3, -1), V(3, -3, -1), V(3, 3, -1), V(-3, 3, -1), white, V(0, 0, 1));
            const uint32_t first = uint32_t(tris.size());
            addBox(1, V(0, 0, 0), V(4, 4, 4), 0, glass(1.0f));
            const Medium fog = Medium{ZERO, ONE, 0};
            for (uint32_t i = first; i < tris.size(); i++) tris[i].encloses = true, tris[i].volume = fog;
            camera_medium = fog;
            lamps.push_back({V(0, 0, 0), ZERO, ZERO, lamp_r, 3, scaled(ONE, 1.0f / (lamp_r * lamp_r)),
                V(0, 0, -1), cosf(70.0f * PI_F / 180.0f)});
            camera = Camera{V(0, 0, -0.2f), V(0.8f, 0, 0), V(0, 0.8f, 0), V(0, 0, -1)};
        }
        if (id == '@') {
            // Soft lamp of radius lamp_r in a box of homogeneous scattering fog (sigma_s = 0.6, sigma_t = 1, g = 0.3)
            const Medium fog = Medium{V(0.6f, 0.6f, 0.6f), ONE, 0.3f};
            const uint32_t first = uint32_t(tris.size());
            addBox(1, V(0, 0, 1.501f), V(0.998f, 0.998f, 2.499f), 0, glass(1.0f));
            for (uint32_t i = first; i < tris.size(); i++) tris[i].encloses = true, tris[i].volume = fog;
            camera_medium = fog;
            lamps.push_back({V(0, 0.3f, 0), ZERO, ZERO, lamp_r, 3, scaled(ONE, 1.0f / (lamp_r * lamp_r))});
        }
        if (id == ':') {
            // No volumes: opaque ceiling at z = 0.08 cutting the upper rim of a soft lamp's tilted facing disk (y_0 above, start.p below)
            tris.clear(), offsets.clear();
            addQuad(0, V(-3, -3, -1), V(3, -3, -1), V(3, 3, -1), V(-3, 3, -1), white, V(0, 0, 1));
            addQuad(1, V(-3, -3, 0.08f), V(3, -3, 0.08f), V(3, 3, 0.08f), V(-3, 3, 0.08f), lambert(ZERO), V(0, 0, -1));
            lamps.push_back({V(0, 0, 0), ZERO, ZERO, lamp_r, 3, scaled(ONE, 1.0f / (lamp_r * lamp_r)),
                V(0, 0, -1), cosf(70.0f * PI_F / 180.0f)});
            camera = Camera{V(0, 0, -0.2f), V(0.8f, 0, 0), V(0, 0.8f, 0), V(0, 0, -1)};
        }
        if (id == '7') {
            // Matte floor under a refractive sheet lit by a 0.5 deg sun with surface aim, camera seeing both the floor
            // directly and its TIR SDS reflection in the sheet
            tris.clear(), offsets.clear(), lamps.clear();
            const float inc = 35.0f * PI_F / 180.0f, rad = 0.5f * PI_F / 180.0f, n = 1.333f;
            const V sun_dir = unit(V(0, sinf(inc), cosf(inc)));
            sky_w = 512, sky_h = 256, sky_texels.assign(sky_w * sky_h, ZERO), p_sky = 1.0f;
            for (uint32_t y = 0; y < sky_h; y++) for (uint32_t x = 0; x < sky_w; x++)
                if (dotv(skyCell(float(x), float(y)), sun_dir) > cosf(rad)) sky_texels[y * sky_w + x] = V(1e4f, 1e4f, 1e4f);
            aim_dir = unit(V(sun_dir.x / n, sun_dir.y / n, sqrtf(1.0f - (1.0f - sun_dir.z * sun_dir.z) / (n * n))));
            aim_width = rad * rad;
            addQuad(0, V(-60, -60, 0.01f), V(60, -60, 0.01f), V(60, 60, 0.01f), V(-60, 60, 0.01f), glass(n, ONE), V(0, 0, 1));
            addQuad(1, V(-60, -60, -2.0f), V(60, -60, -2.0f), V(60, 60, -2.0f), V(-60, 60, -2.0f), lambert(V(0.8f, 0.8f, 0.8f)), V(0, 0, 1));
            const float rx = 1.2f, half = tanf(0.5f);
            camera = Camera{V(0, -1.5f, -0.8f), scaled(V(1, 0, 0), half), scaled(V(0, cosf(rx), sinf(rx)), half), V(0, sinf(rx), -cosf(rx))};
        }
        if (id == 'G') {
            // In p's fog a plate over the floor, under it a clear volume, whose face is the first the light's rays meet
            addQuad(2, V(-0.9f, -0.5f, -0.9f), V(0.9f, -0.5f, -0.9f), V(0.9f, -0.5f, 0.9f), V(-0.9f, -0.5f, 0.9f),
                white, V(0, 1, 0));
            const uint32_t first = uint32_t(tris.size());
            addBox(3, V(0, -0.75f, 0), V(0.8f, 0.1f, 0.8f), 0, glass(1.0f));
            for (uint32_t i = first; i < tris.size(); i++) tris[i].encloses = true;
        }
        if (id == '&') {
            // Emitter inside an ordinary surface-volume box enclosed inside an independent volume-alone box
            addQuad(1, V(-0.25f, 0.95f, -0.25f), V(0.25f, 0.95f, -0.25f), V(0.25f, 0.95f, 0.25f), V(-0.25f, 0.95f, 0.25f),
                lambert(ZERO, 30), V(0, -1, 0));
            alone_medium = Medium{V(0.6f, 0.6f, 0.6f), V(1.2f, 1.2f, 1.2f), 0.0f};
            const uint32_t s0 = uint32_t(tris.size());
            addBox(uint32_t(offsets.size()), V(0, 0.56f, 0), V(0.55f, 0.41f, 0.55f), 0, glass(1.0f));
            for (uint32_t i = s0; i < tris.size(); i++)
                tris[i].encloses = true, tris[i].volume = Medium{V(0.15f, 0.15f, 0.15f), V(0.3f, 0.3f, 0.3f), 0.0f};
            const uint32_t a0 = uint32_t(tris.size());
            addBox(uint32_t(offsets.size()), V(0, 0.195f, 0), V(0.95f, 0.795f, 0.95f), 0, glass(1.0f));
            for (uint32_t i = a0; i < tris.size(); i++) tris[i].encloses = true, tris[i].alone = true, tris[i].fills = 1;
        }
        if (id == 'p' || id == 'q' || id == 'G' || id == '%') {
            // A homogeneous medium filling the box and the camera: a closed volume of IOR 1 faces just inside the
            // walls, the light within it, reaching past the camera at z = 3.5; past its faces no medium
            const V extinction = id == '%' ? V(0.8f, 0.8f, 0.8f) : id != 'q' ? V(0.4f, 0.4f, 0.4f) : V(0.2f, 0.4f, 0.6f);
            Medium medium = Medium{id == '%' ? V(0.75f, 0.75f, 0.75f) : id != 'q' ? V(0.3f, 0.3f, 0.3f) : scaled(extinction, 0.5f), extinction};
            medium.g = id == '%' ? 0.85f : id != 'q' ? 0.3f : -0.5f;
            if (id == '%') {
                for (Tri& t : tris) if (t.instance == 0) t.m = lambert(V(0.05f, 0.05f, 0.05f));
                alone_medium = Medium{V(0.9f, 0.9f, 0.9f), V(0.95f, 0.95f, 0.95f), -0.85f};
                const uint32_t a0 = uint32_t(tris.size());
                addBox(uint32_t(offsets.size()), V(0, 0, 0.4f), V(0.75f, 0.75f, 0.75f), 0, glass(1.0f));
                for (uint32_t i = a0; i < tris.size(); i++) tris[i].encloses = true, tris[i].alone = true, tris[i].fills = 1;
            }
            const uint32_t first = uint32_t(tris.size());
            addBox(uint32_t(offsets.size()), V(0, 0, 1.501f), V(0.998f, 0.998f, 2.499f), 0, glass(1.0f));
            for (uint32_t i = first; i < tris.size(); i++) tris[i].encloses = true, tris[i].volume = medium;
            camera_medium = medium;
        }
    }
    for (Tri& t : tris) for (V* p : {&t.a, &t.b, &t.c}) *p = *p + V(at, at, at);
    offsets.push_back(uint32_t(tris.size()));
    boxes.clear();
    for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
    offsets.pop_back();
    if (sky_w) buildSkyCdf();
    buildLightTree();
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
            l.shape == 0 || l.shape == 3 ? l.axis : scaled(unit(crossv(l.a, l.b)), -1),
            PI_F * mean * area(l), l.shape == 0 || l.shape == 3 ? l.cone : 1.0f}, U4(2, k, 0, l.shape)});
    }
    nodes.clear(), trails.assign(tris.size() + 1 + lamps.size(), 0), leaf_nodes.assign(trails.size(), NONE);
    std::vector<uint32_t> ids;
    for (uint32_t i = 0; i < emitters.size(); i++) ids.push_back(i);
    if (ids.empty()) nodes.push_back({LightBounds{ZERO, ZERO, V(0, 0, 1), 0, 1}, U4(1, 0, 0, 0), 0, NONE});
    else buildNode(ids, 0, 0);
    start_cdf.clear(), start_slots.clear();
    double total = 0, sum = 0;
    const auto starts = [&](const Emitter& e) {  // Every emitter but the sun starts light subpaths
        return e.slot != (sun == NONE ? NONE : lampSlot(sun));
    };
    for (const Emitter& e : emitters) if (starts(e)) total += e.b.phi;
    for (const Emitter& e : emitters)
        if (starts(e))
            sum += e.b.phi, start_cdf.push_back(float(sum / total)), start_slots.push_back(e.slot);
    if (!start_cdf.empty()) start_cdf.back() = 1;
}

// ---- Traversal: brute force in double past each instance's box, nearest t in (near, max_len); uv the barycentrics
// of b and c. Lamps met as FCPT's traversal meets them, always but the one left: a sphere from either side, a
// rectangle's or an ellipse's front alone (rayLight)
// In single precision as a graphics card's, by Woop, Benthin and Wald's test (2013), where single: a hit then errs by
// its triangle's corners' rounding
static bool hitSingle(const Tri& t, const double o[3], const double d[3], double& along, double& u, double& v) {
    const float dir[3] = {float(d[0]), float(d[1]), float(d[2])}, from[3] = {float(o[0]), float(o[1]), float(o[2])};
    const int z = fabsf(dir[0]) > fabsf(dir[1]) ? fabsf(dir[0]) > fabsf(dir[2]) ? 0 : 2
        : fabsf(dir[1]) > fabsf(dir[2]) ? 1 : 2, x = (z + 1) % 3, y = (x + 1) % 3;
    const float sx = dir[x] / dir[z], sy = dir[y] / dir[z], sz = 1 / dir[z];
    float X[3], Y[3], Z[3];
    for (int i = 0; i < 3; i++) {
        const V& c = i == 0 ? t.a : i == 1 ? t.b : t.c;
        const float at[3] = {c.x - from[0], c.y - from[1], c.z - from[2]};
        X[i] = at[x] - sx * at[z], Y[i] = at[y] - sy * at[z], Z[i] = sz * at[z];
    }
    const float a = X[2] * Y[1] - Y[2] * X[1], b = X[0] * Y[2] - Y[0] * X[2], c = X[1] * Y[0] - Y[1] * X[0],
        det = a + b + c;
    if (((a < 0 || b < 0 || c < 0) && (a > 0 || b > 0 || c > 0)) || det == 0) return false;
    along = (a * Z[0] + b * Z[1] + c * Z[2]) / det, u = b / det, v = c / det;
    return true;
}
static bool hitTri(const Tri& t, const double o[3], const double d[3], double& along, double& u, double& v) {
    if (single) return hitSingle(t, o, d, along, u, v);
    const double a[3] = {t.a.x, t.a.y, t.a.z}, e1[3] = {t.b.x - a[0], t.b.y - a[1], t.b.z - a[2]},
        e2[3] = {t.c.x - a[0], t.c.y - a[1], t.c.z - a[2]};
    const double p[3] = {d[1] * e2[2] - d[2] * e2[1], d[2] * e2[0] - d[0] * e2[2], d[0] * e2[1] - d[1] * e2[0]};
    const double det = e1[0] * p[0] + e1[1] * p[1] + e1[2] * p[2];
    if (fabs(det) < 1e-18) return false;
    const double s[3] = {o[0] - a[0], o[1] - a[1], o[2] - a[2]};
    u = (s[0] * p[0] + s[1] * p[1] + s[2] * p[2]) / det;
    if (u < 0 || u > 1) return false;
    const double q[3] = {s[1] * e1[2] - s[2] * e1[1], s[2] * e1[0] - s[0] * e1[2], s[0] * e1[1] - s[1] * e1[0]};
    v = (d[0] * q[0] + d[1] * q[1] + d[2] * q[2]) / det;
    if (v < 0 || u + v > 1) return false;
    along = (e2[0] * q[0] + e2[1] * q[1] + e2[2] * q[2]) / det;
    return true;
}
// Whether the ray may meet the box before far
static bool slab(const double o[3], const double d[3], const std::array<V, 2>& box, double far) {
    double lo = 0, hi = far;
    const double low[3] = {box[0].x, box[0].y, box[0].z}, high[3] = {box[1].x, box[1].y, box[1].z};
    for (int i = 0; i < 3; i++) {
        if (d[i] == 0) { if (o[i] < low[i] - 1e-6 || o[i] > high[i] + 1e-6) return false; continue; }
        double t0 = (low[i] - 1e-6 - o[i]) / d[i], t1 = (high[i] + 1e-6 - o[i]) / d[i];
        if (t0 > t1) std::swap(t0, t1);
        lo = fmax(lo, t0), hi = fmin(hi, t1);
        if (lo > hi) return false;
    }
    return true;
}
static const double LAMP_BIAS = 0.0000152587890625;  // FK's BIAS, rayLight's least distance
static double hitLamp(const Lamp& l, const double o[3], const double d[3], double gone = 0) {
    const double c[3] = {l.c.x, l.c.y, l.c.z}, L[3] = {c[0] - o[0], c[1] - o[1], c[2] - o[2]};
    if (l.shape == 0) {
        if (!(l.r > 0)) return -1;
        const double tca = L[0] * d[0] + L[1] * d[1] + L[2] * d[2];
        const double perp[3] = {L[0] - tca * d[0], L[1] - tca * d[1], L[2] - tca * d[2]};
        const double d2 = perp[0] * perp[0] + perp[1] * perp[1] + perp[2] * perp[2], r2 = double(l.r) * l.r;
        if (d2 > r2) return -1;
        const double thc = sqrt(r2 - d2);
        return tca - thc > LAMP_BIAS ? tca - thc : tca + thc > LAMP_BIAS ? tca + thc : -1;
    }
    if (l.shape == 3) {
        if (!(l.r > 0)) return -1;
        // A soft lamp's disk facing the point gone before the ray's origin (rayLight's): across n at the centre, within
        // the radius
        const double n[3] = {L[0] + gone * d[0], L[1] + gone * d[1], L[2] + gone * d[2]};
        const double facing = d[0] * n[0] + d[1] * n[1] + d[2] * n[2];
        if (!(facing > 0)) return -1;
        const double t = (L[0] * n[0] + L[1] * n[1] + L[2] * n[2]) / facing;
        if (!(t > LAMP_BIAS)) return -1;
        const double p[3] = {o[0] + t * d[0] - c[0], o[1] + t * d[1] - c[1], o[2] + t * d[2] - c[2]};
        return p[0] * p[0] + p[1] * p[1] + p[2] * p[2] <= double(l.r) * l.r ? t : -1;
    }
    Light lt = {};
    lt.position = l.c, lt.variance = l.r;
    const float t = rayLight(lt, Vector<float, 4>(l.a.x, l.a.y, l.a.z, l.shape == 2 ? 1.0f : 0.0f),
        Vector<float, 4>(l.b.x, l.b.y, l.b.z, 0.0f),
        Ray{V(float(o[0]), float(o[1]), float(o[2])), V(float(d[0]), float(d[1]), float(d[2]))}, 1e9f, float(gone));
    return t < 1e9f ? double(t) : -1;
}
static bool leftTri(Hit left, uint32_t i) {
    return left.instance_index != NONE && left.is_point_light == 0 && left.triangle_index == i;
}
static Hit intersect(Ray ray, float max_len, bool surface, Hit left, bool with_lamps = true,
    float gone = 0) {
    Hit hit = {V2(0, 0), NONE, 0, 0, max_len};
    // Matches FCPT adapter.cuh + traverse: leaving a triangle reached past margin pulls back by margin to keep
    // coplanar faces; leaving one reached within margin drops the skip and advances past margin
    const bool left_tri = left.instance_index != NONE && left.is_point_light == 0;
    const bool pullback = surface && margin > 0 && left_tri && left.distance >= margin;
    const bool drop_skip = surface && margin > 0 && left_tri && left.distance < margin;
    const double near = pullback ? -margin : surface ? margin : 0,
        o[3] = {ray.origin.x, ray.origin.y, ray.origin.z},
        d[3] = {ray.unit_direction.x, ray.unit_direction.y, ray.unit_direction.z};
    double best = max_len;
    for (uint32_t instance = 0; instance < offsets.size(); instance++) {
        if (!slab(o, d, boxes[instance], best)) continue;
        const uint32_t end = instance + 1 < offsets.size() ? offsets[instance + 1] : uint32_t(tris.size());
        for (uint32_t i = offsets[instance]; i < end; i++) {
            double along, u, v;
            if ((!drop_skip && leftTri(left, i)) || !hitTri(tris[i], o, d, along, u, v)) continue;
            if (!(along > near) || !(along < best)) continue;
            best = along;
            hit = {V2(float(u), float(v)), tris[i].instance, i, 0, float(along)};
        }
    }
    if (with_lamps)
        for (uint32_t k = 0; k < lamps.size(); k++) {
            if (left.is_point_light == 1 && left.instance_index == k) continue;
            const double t = hitLamp(lamps[k], o, d, gone);
            if (t > near && t < best) best = t, hit = {V2(0, 0), k, 0, 1, float(t)};
        }
    return hit;
}
// FK's occluderTransmittance: a covered IOR 1 occluder's straight pass, else none; the uncovered rest passes
// A mix's: its closures' by their weights' shares, each by its own IOR
static V occluder(const Tri& t, V dir, bool passing = true) {
    if (apart && !passing && t.instance == 3) return t.m.transmission > 0 ? V(0.9f, 0.6f, 0.3f) : ONE;  // The slab to a shadow ray
    V through = occluderTransmittance(dir, t.n, t.m, 1);
    if (t.closures >= 2) {
        float total = 0;
        through = ZERO;
        for (uint32_t k = 0; k < t.closures; k++) {
            total += closure_weights[t.closure_offset + k];
            through = through + scaled(occluderTransmittance(dir, t.n, closure_materials[t.closure_offset + k], 1),
                closure_weights[t.closure_offset + k]);
        }
        through = total > 0 ? scaled(through, 1 / total) : ZERO;
    }
    return scaled(through, t.coverage) + scaled(ONE, 1 - t.coverage);
}

// ---- SCENE_LIST_1
static std::vector<uint32_t> trace_log;
static bool trace_on = false;
static long lamp_surfaces = 0;  // surfaceAtPath asked of a lamp's hit, which the walks never should
static long crooked_surfaces = 0;  // Asked along no unit direction, as one of two points rounding to one is
// Of what 5's camera rays meet, told of bounces, or a lamp not of the two panes before it
static long mistold = 0;
static long transmitted = 0, met = 0;  // Surfaces a transmitted ray met, of all met by paths
static V last_dir = ZERO;  // The last traced ray's direction, toward the surface the path tracer shades next
// Sky and sun starts: rays from over 1e-3 R outside the scene's bounding box, R half its diagonal, toward the side of
// its centre, the camera's aside, which none leaving a surface or passing the sun is; of them those that, R along them,
// lie on no face of the box they enter it by (to 1e-4 R) and those not exactly parallel to their bundle's first, a
// bundle the light subpaths of an 8 x 8 pixel tile in a frame (none may be either)
static V start_center, start_extent;       // The scene's bounding box, set once its scene is built
static V start_camera;                     // The camera's origin, set with it
static std::array<uint32_t, 3> bundle_key;  // Frame and tile of the pixel bdpt_hook runs, set by render
static std::map<std::array<uint32_t, 3>, V> bundle_dirs;
static long far_starts = 0, far_off = 0, far_unparallel = 0;
Hit HookScene_traverseInstanceBVH_0(Ray ray, bool with_lamps, float max_len, bool surface, Hit left, bool, uint32_t = 30,
    float gone = 0) {
    const Hit hit = intersect(ray, max_len, surface, left, with_lamps, gone);
    const V d = ray.unit_direction, h = start_extent, o = ray.origin - start_center;
    const float r = lengthv(h), at[3] = {o.x, o.y, o.z}, to[3] = {d.x, d.y, d.z}, half[3] = {h.x, h.y, h.z};
    bool outside = false, on = true, entered = false;
    for (int k = 0; k < 3; k++) {
        const float q = at[k] + r * to[k], over = fabsf(q) - half[k];
        outside |= fabsf(at[k]) > half[k] + 1e-3f * r;
        on &= over <= 1e-4f * r, entered |= fabsf(over) <= 1e-4f * r && q * to[k] < 0;
    }
    const bool on_eye = fabsf(dotv(o, d) + r) <= 1e-3f * r;
    if (outside && dotv(o, d) < 0 && lengthv(ray.origin - start_camera) > 1e-3f * r) {
        far_starts++;
        far_off += !(on && entered) && !on_eye;
        const auto [first, fresh] = bundle_dirs.emplace(bundle_key, d);
        far_unparallel += !fresh && !(first->second.x == d.x && first->second.y == d.y && first->second.z == d.z);
    }
    last_dir = ray.unit_direction;
    if (trace_on) trace_log.push_back(hit.instance_index == NONE ? 0x80000000u : hit.is_point_light ?
        0x40000000u | hit.instance_index : hit.triangle_index);
    return hit;
}
// Every occluder within l, lamps none, in order: the product of their occluderTransmittance and of exp(-extinction d)
// over each segment between them, from the extinction given, switched at a volume's faces to its medium entering, to
// none leaving, as FCPT's occluded
static V attenuated(V through, V extinction, double d) {
    return V(through.x * float(exp(-extinction.x * d)), through.y * float(exp(-extinction.y * d)),
        through.z * float(exp(-extinction.z * d)));
}
static uint64_t stopped = 0;  // Shadow rays that met an opaque face but the one they lie in
V HookScene_shadowTransmittanceIn_0(Ray ray, float l, V extinction, U2 filling, uint32_t, uint32_t, uint32_t lobe,
    bool surface, float, float, Hit left, Hit) {
    const double near = surface ? margin : 0, o[3] = {ray.origin.x, ray.origin.y, ray.origin.z},
        d[3] = {ray.unit_direction.x, ray.unit_direction.y, ray.unit_direction.z};
    static std::vector<std::pair<double, uint32_t>> crossed;
    crossed.clear();
    for (uint32_t instance = 0; instance < offsets.size(); instance++) {
        if (!slab(o, d, boxes[instance], l)) continue;
        const uint32_t end = instance + 1 < offsets.size() ? offsets[instance + 1] : uint32_t(tris.size());
        for (uint32_t i = offsets[instance]; i < end; i++) {
            double along, u, v;
            if (leftTri(left, i) || !hitTri(tris[i], o, d, along, u, v) || !(along > near) || !(along < l)) continue;
            const V t = occluder(tris[i], ray.unit_direction, lobe & 32u);
            if (t.x == 0 && t.y == 0 && t.z == 0) {
                stopped += fabsf(dotv(ray.unit_direction, tris[i].n)) > 1e-3f;
                return ZERO;
            }
            crossed.push_back({along, i});
        }
    }
    std::sort(crossed.begin(), crossed.end());
    V through = ONE;
    double before = 0;
    // The deepening fog's mean over a segment is that at its middle
    const auto fog = [&](double end) {
        if (filling.x == 0) extinction = scaled(deepened_extinction, deepened(float(o[2] + d[2] * (before + end) / 2)));
    };
    const auto totalExt = [&]() {
        return filling.y == 1 ? extinction + alone_medium.extinction : extinction;
    };
    for (const auto& [at, i] : crossed) {
        fog(at);
        through = attenuated(through, totalExt(), at - before);
        const V t = occluder(tris[i], ray.unit_direction, lobe & 32u);
        through = V(through.x * t.x, through.y * t.y, through.z * t.z);
        if (tris[i].encloses) {
            const bool leaving = dotv(tris[i].n, ray.unit_direction) > 0;
            if (tris[i].alone) filling.y = leaving ? NONE : tris[i].fills;
            else {
                extinction = leaving ? ZERO : tris[i].volume.extinction;
                filling.x = leaving ? (deepening && !lengthv(deepened_scatter) ? 0 : NONE) : tris[i].fills;
            }
        }
        before = at;
    }
    fog(l);
    return attenuated(through, totalExt(), l - before);
}
Surface HookScene_surfaceAtPath_0(Hit hit, V origin, uint32_t state, float, uint32_t depth, uint32_t lobe, V dir, V2) {
    crooked_surfaces += dotv(dir, dir) != 0 && !(fabsf(lengthv(dir) - 1) < 1e-3f);
    met++, transmitted += lobe == 1, mistold += passed_seen && lobe == 3 && (depth & 0xFFFFu) != 0;
    if (hit.is_point_light) {
        lamp_surfaces++;
        Surface none = {};
        none.skip = true, none.random_state = state;
        return none;
    }
    const Tri& t = tris[hit.triangle_index];
    const float u = hit.uv.x, v = hit.uv.y;
    const V smooth = unit(scaled(t.na, 1 - u - v) + scaled(t.nb, u) + scaled(t.nc, v));
    float up = lift;
    if (lift < 0) up = geometryOffset(t.a, t.b, t.c, t.na, t.nb, t.nc, t.n, V(1 - u - v, u, v),
        HookScene_hitPosition_0(hit));
    Surface s = Surface{smooth, t.n, up, t.m, false, state, 1, false, Medium{ZERO, ZERO}, NONE};
    // Scene t's light, Blender's Mix Shader by Backfacing: its back no closure, black and not emitting. Seen along
    // dir as FCPT's surfaceAtPath, else (sceneSurfaceAt, no dir) from origin; where neither tells, as at the hit
    // itself, its view the ray just traced
    if (backfacing_black && emissive(t)) {
        float side = -dotv(dir, t.n);
        if (side == 0) side = dotv(origin - t.a, t.n);
        if (fabsf(side) < 1e-5f) side = -dotv(last_dir, t.n);
        if (side < 0) s.material = lambert(ZERO);
    }
    s.skip = skipped && (t.instance == 2 || t.instance == 3);
    if (hairy && t.instance == 2) s.hair = V(0, 1, 0), s.geometry_offset = 0;
    s.coverage = t.coverage;
    if (relief && t.instance == 0) s.relief_n = t.n;
    if (relief && hairy && t.instance == 2) s.relief_n = scaled(t.n, 2.0f * dotv(smooth, t.n)), s.groove = 0.5f;
    s.closure_offset = t.closure_offset, s.closure_count = t.closures;
    s.encloses = t.encloses, s.alone = t.alone, s.volume = t.volume, s.fills = t.fills;
    return s;
}
Surface sceneSurfaceAt(Hit hit, V origin, uint32_t state) {
    return HookScene_surfaceAtPath_0(hit, origin, state, 0, 0, 3, ZERO, V2(-1, -1));
}
// Whether a light's limit lets a path of a depth's bounces see it, its straight passes from bit 16 on
static bool lightReaches(uint32_t depth) { return !limited || limit == NONE || (depth & 0xFFFFu) <= limit + 1; }
bool fcptPassesSeen() { return by_path || limited; }
uint32_t HookScene_lampLimit_0(uint32_t k) { return limited && k == 0 ? limit : NONE; }
static float spread = 1; // spread=X: flat lamps shine within an angle of sin^2 X about their normal alone
float HookScene_lightSpread_0(uint32_t) { return spread; }
V HookScene_calculatePointLightContrib_0(uint32_t k, V dir, uint32_t depth, uint32_t lobe, float, V) {
    const Lamp& l = lamps[k];
    mistold += passed_seen && lobe == 3 && depth != 2u << 16;
    if (k == 0 && !lightReaches(depth)) return ZERO;
    if (l.shape == 0 || l.shape == 3) return dotv(scaled(dir, -1), l.axis) >= l.cone ? l.L : ZERO;
    const V n = crossv(l.a, l.b), across = crossv(dir, scaled(n, 1 / lengthv(n)));
    return dotv(dir, n) > 0 && dotv(across, across) <= spread ? l.L : ZERO;
}
// Lamps' points asked of: off their lamp (none may be: a sphere's off its sphere, a soft lamp's farther than r from c and
// a start's off the disk across its direction), and light subpaths' starts (startsLight) and those
// of them leaving a rectangle's or an ellipse's back, against its emitting side -(a x b), or outside a spot's cone (none
// may); the sun aside, its starts on the scene's bounding box; of emissive triangles (two-sided on the CPU) likewise the
// points off their triangle and the starts
static bool startsLight(uint32_t state, uint32_t depth, float length);
static long lamp_off = 0, lamp_starts = 0, lamp_behind = 0, tri_off = 0, tri_starts = 0;
// A lamp's: its emission alone toward dir, as FCPT's fcptLightSurfaceAt
Surface HookScene_lightSurfaceAt_0(Hit hit, V point, uint32_t state, V dir, uint32_t depth, float length) {
    if (hit.is_point_light && hit.instance_index != sun) {
        const Lamp& l = lamps[hit.instance_index];
        const bool start = startsLight(state, depth, length);
        const V d = point - l.c, n = crossv(l.a, l.b);
        if (l.shape == 1 || l.shape == 2) {
            const float nn = dotv(n, n);
            const float u = dotv(crossv(d, l.b), n) / nn, v = dotv(crossv(l.a, d), n) / nn;
            lamp_off += !(nn > 0) || fabsf(dotv(d, unit(n))) > 1e-5f
                || (l.shape == 1 ? fmaxf(fabsf(u), fabsf(v)) : u * u + v * v) > 1 + 1e-5f;
            lamp_behind += start && dotv(dir, n) <= 0;
        } else {
            lamp_behind += start && dotv(scaled(dir, -1), l.axis) < l.cone - 1e-5f;
            // A ball's start lies within it by twice the rounding of its coordinates (offFace)
            lamp_off += l.shape == 0 ? fabsf(lengthv(d) - l.r) > 1e-4f * l.r + 4e-6f * (lengthv(l.c) + l.r)
                : lengthv(d) > l.r * (1 + 1e-5f) || start && fabsf(dotv(d, unit(dir))) > 1e-4f * l.r;
        }
        lamp_starts += start;
    }
    if (!hit.is_point_light) {
        const Tri& t = tris[hit.triangle_index];
        const V e1 = t.b - t.a, e2 = t.c - t.a, d = point - t.a;
        const float d11 = dotv(e1, e1), d12 = dotv(e1, e2), d22 = dotv(e2, e2), det = d11 * d22 - d12 * d12;
        const float u = (d22 * dotv(d, e1) - d12 * dotv(d, e2)) / det, v = (d11 * dotv(d, e2) - d12 * dotv(d, e1)) / det;
        // At coordinates far from the origin (at=4000), float32 rounding of point scales with length(t.a)
        const float tol = 1e-5f + 4e-6f * lengthv(t.a);
        const float uv_tol = 1e-5f + tol / fmaxf(fminf(lengthv(e1), lengthv(e2)), 1e-5f);
        tri_off += fabsf(dotv(d, t.n)) > tol || u < -uv_tol || v < -uv_tol || u + v > 1 + uv_tol;
        tri_starts += startsLight(state, depth, length);
    }
    if (hit.is_point_light) {
        Surface lamp = {};
        lamp.material.emissive = HookScene_calculatePointLightContrib_0(hit.instance_index, dir, depth + 1, 0, length,
            point);
        lamp.random_state = state;
        return lamp;
    }
    // Seen along dir: from in front where dir runs against the face
    return sceneSurfaceAt(hit, point - dir, state);
}
Medium HookScene_cameraMedium_0(V, float, U2* filling) {
    *filling = U2(deepening && !lengthv(deepened_scatter) ? 0 : NONE, NONE);
    return camera_medium;
}
bool fcptVaryingUsed() { return deepening || alone_fog; }
float HookScene_majorant_0(uint32_t key) {
    if (key == 1) return -std::max({alone_medium.extinction.x, alone_medium.extinction.y, alone_medium.extinction.z});
    return deepened(-2) * std::max({deepened_extinction.x, deepened_extinction.y, deepened_extinction.z});
}
Medium HookScene_mediumAt_0(uint32_t key, V p, V, MediumRay, V* glow) {
    if (key == 1) return *glow = ZERO, alone_medium;
    return *glow = ZERO, Medium{scaled(deepened_scatter, deepened(p.z)), scaled(deepened_extinction, deepened(p.z))};
}
uint32_t HookScene_outsideFills_0(Hit) { return deepening && !lengthv(deepened_scatter) ? 0 : NONE; }
Medium HookScene_outsideMedium_0(Hit hit) {
    const float density = deepening && !lengthv(deepened_scatter) ? deepened(HookScene_hitPosition_0(hit).z) : 0;
    return Medium{scaled(deepened_scatter, density), scaled(deepened_extinction, density)};
}
V HookScene_hitPosition_0(Hit hit) {
    const Tri& t = tris[hit.triangle_index];
    return scaled(t.a, 1 - hit.uv.x - hit.uv.y) + scaled(t.b, hit.uv.x) + scaled(t.c, hit.uv.y);
}
// Of the global triangle, as the walk asks (triangleOffset(instance) + the leaf's triangle within the instance); a
// lamp's (triangle NONE, instance its number): (c, c + a, c + b)
Matrix<float, 3, 3> HookScene_worldTriangle_0(uint32_t instance, uint32_t triangle) {
    if (triangle == NONE) {
        const Lamp& l = lamps[instance];
        const V a = l.c + l.a, b = l.c + l.b;
        return Matrix<float, 3, 3>(l.c.x, l.c.y, l.c.z, a.x, a.y, a.z, b.x, b.y, b.z);
    }
    const Tri& t = tris[triangle];
    return Matrix<float, 3, 3>(t.a.x, t.a.y, t.a.z, t.b.x, t.b.y, t.b.z, t.c.x, t.c.y, t.c.z);
}
LightBounds HookScene_lightBounds_0(uint32_t n) { return nodes[n].b; }
U4 HookScene_lightNode_0(uint32_t n) { return nodes[n].leaf; }
uint32_t HookScene_lightSecond_0(uint32_t n) { return nodes[n].second; }
// An emitter's slot: its global triangle, a lamp's tris.size() + 1 + k; its trail x low, y high, z its leaf
uint32_t HookScene_lightSlot_0(Hit hit) {
    if (hit.instance_index == NONE) return NONE;
    if (hit.is_point_light) return lampSlot(hit.instance_index);
    return emissive(tris[hit.triangle_index]) ? hit.triangle_index : NONE;
}
U4 HookScene_lightTrail_0(uint32_t j) {
    return j < trails.size() ? U4(uint32_t(trails[j]), uint32_t(trails[j] >> 32), leaf_nodes[j], 0) : U4(0, 0, NONE, 0);
}
bool HookScene_slotLeaf_0(uint32_t n, uint32_t j, U4) { return nodes[n].leaf.x != 0 && nodes[n].slot == j; }
Light HookScene_light_0(uint32_t k) {
    const Lamp& l = lamps[k];  // Zeroed color/intensity, matching FCPT: emission comes from lightSurfaceAt
    return Light{l.c, 0, ZERO, 0, l.r};
}
uint32_t HookScene_triangleOffset_0(uint32_t instance) { return offsets[instance]; }
// H's sky by the ray's kind and depth, as a world reading Light Path: camera rays (LOBE_NONE) 5 times, glossy ones half
V HookScene_env_map_sample_0(V dir, uint32_t depth, uint32_t lobe) {
    if (!lightReaches(depth + 1)) return ZERO;
    return scaled(sky(dir), !by_path ? 1 : (lobe == 3 ? 5 : lobe == 2 || lobe == 5 ? 0.5f : 1) / ((depth + 1) & 0xFFFFu)
        / (passed_seen ? 1 + ((depth + 1) >> 16) : 1));
}
Vector<float, 4> HookScene_environmentCdf_0(U2 cell) {
    return sky_w ? sky_cdf[cell.y * (sky_w + 1) + cell.x] : Vector<float, 4>(0, 0, 0, 0);
}
U2 HookScene_environmentCdfSize_0() { return sky_w ? U2(sky_w + 1, sky_h) : U2(1, 1); }
U2 HookScene_environmentMapSize_0() { return sky_w ? U2(sky_w, sky_h) : U2(1, 1); }  // No map: the world is ambient()
V HookScene_ambient_0() { return environment_color; }
static uint32_t bounces = 8;
uint32_t HookScene_maxBounces_0() { return bounces; }
// The most bounces a light subpath makes (lightbounces=N), by default none fewer than the camera's
static uint32_t light_bounces = 30;
uint32_t HookScene_lightBounces_0() { return light_bounces; }
// The emission the camera's own rays met, as a renderer's Emission pass is handed it, summed over the paths
static double light_seen[3] = {};  // In doubles: a float's sum of so many rounds them off
bool fcptPassUsed() { return true; }
void HookScene_viewedLight_0(uint32_t, V light) { for (int c = 0; c < 3; c++) light_seen[c] += light[c]; }
bool fcptDispersionUsed() { return dispersion_on; }
static bool manifold_on = false;
static uint32_t manifold_caster = NONE;
static long manifold_refound_hits = 0;
bool fcptManifoldUsed() { return manifold_on; }
static bool veiled_on = false;
static uint32_t lamp_veiled = 0;
bool fcptVeiledUsed() { return veiled_on; }
uint32_t HookScene_lightHidden_0(Hit) { return lamp_veiled; }
bool HookScene_isManifoldCaster_0(Hit hit) { return manifold_on && !hit.is_point_light && hit.instance_index == manifold_caster; }
V HookScene_manifoldCallable_0(ManifoldVertex_0, uint32_t, V, V) { return ZERO; }
bool HookScene_manifoldRefound_0(ManifoldTrail_0, V, Hit, uint32_t) { manifold_refound_hits++; return manifold_on; }
bool fcptLampsUsed() { return !lamps.empty(); }
bool fcptShadowsApart() { return apart; }
// The slab, that shadow rays pass otherwise than paths: a light past it is its light samples' alone
bool fcptShadowlessUsed() { return apart; }
uint32_t HookScene_passingKind_0(Hit) { return 30; }
uint32_t HookScene_shadowless_0(Hit hit, Hit) { return apart && !hit.is_point_light && hit.instance_index == 3 ? 15 : 0; }
bool fcptWorldReadsPath() { return by_path || limited; }
bool fcptHairUsed() { return hairy; }
bool fcptReliefUsed() { return relief; }
bool fcptAimUsed() { return aiming; }
float HookScene_aimShare_0() { return aiming ? 0.5f : 0.0f; }
Vector<float, 4> HookScene_aim_0(Vector<float, 3> p) {
    if (!aiming || p.z >= 0.01f) return Vector<float, 4>(0, 0, 0, 0);
    return Vector<float, 4>(aim_dir.x, aim_dir.y, aim_dir.z, aim_width);
}
// I's hair, alike all round: f cos = albedo / (4 PI), white under a sky of 1 as bright as it
SampleBSDF HookScene_connectHair_0(V, V albedo, V, V, V out) {
    return SampleBSDF{out, albedo, 0, false, 2, 0.25f / PI_F};
}
SampleBSDF HookScene_sampleHair_0(V, V albedo, V, V, uint32_t state) {
    const V2 u = drawPair(state, 3);
    const float z = 1 - 2 * u.x, r = sqrtf(fmaxf(0, 1 - z * z));
    return SampleBSDF{V(r * cosf(2 * PI_F * u.y), r * sinf(2 * PI_F * u.y), z), albedo, state, false, 2, 0.25f / PI_F};
}
// SMS's hooks, none of which a bidirectional path takes

static uint32_t W = 24, H = 24, frame_index = 0, paths = 1;
// Whether bdptEmit asks: depth 0, length 1 and a light address (bounce 128) of the pixel's samples, as a light sample 1
// long has not
static U2 pixel_run(0, 0);
static bool startsLight(uint32_t state, uint32_t depth, float length) {
    if (depth != 0 || length != 1.0f) return false;
    for (uint32_t i = 0; i < paths; i++)
        if (state == noiseAddress(noiseOrigin(pixel_run, frame_index * paths + i), 128u)) return true;
    return false;
}
static V forward() { return unit(crossv(camera.y, camera.x)); }
// Image area on the plane at unit distance along forward: A_1 = |cross(2 x, 2 y)| / d^2, d = dot(z, forward)
static float imageArea() {
    const float d = dotv(camera.z, forward());
    return 4 * lengthv(crossv(camera.x, camera.y)) / (d * d);
}
// FCPT's project: continuous raster position along offset d from camera.origin, (-1, -1) behind the camera
static V2 projectDir(V d) {
    const float depth = dotv(crossv(camera.x, camera.y), d);
    if (!(depth < 0)) return V2(-1, -1);
    return V2((1 + dotv(d, crossv(camera.y, camera.z)) / depth) * 0.5f * W,
        (1 - dotv(d, crossv(camera.z, camera.x)) / depth) * 0.5f * H);
}
static V2 project(V position) { return projectDir(position - camera.origin); }
static bool onImage(V2 r) { return r.x >= 0 && r.x < W && r.y >= 0 && r.y < H; }
// The first surface or lamp seen, as FCPT's fkDomain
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
V HookScene_missed_0(I2, Domain dom, float scale) { return scaled(sky(unit(dom.x1 - dom.x0)), scale); }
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

// ---- SCENE_BDPT: splat added as given to pixel floor(raster); the box bounding the scene, the sun apart
void HookScene_splat_0(V2 raster, V value) {
    splats++;
    if (!onImage(raster)) { splats_off++; return; }
    const size_t i = size_t(floorf(raster.y)) * W + size_t(floorf(raster.x));
    frame_splat[3 * i] += value.x, frame_splat[3 * i + 1] += value.y, frame_splat[3 * i + 2] += value.z;
}
// Light's parting apart (apart=1), at every fourth sample: over K = N / 4 turns, here by the frame, whose light is over N
static bool parts_apart = false;
bool fcptPartsApart() { return parts_apart; }
uint32_t HookScene_partingTurn_0(uint32_t k) { return k % 4 ? 0xFFFFFFFFu : k / 4; }
static V turned(V parting) { return V(parting.x * 4 / paths, parting.y * 4 / paths, parting.z * 4 / paths); }
void HookScene_addParting_0(I2 p, Vector<float, 4> parting) {
    const V light = turned(V(parting.x, parting.y, parting.z));
    HookScene_addColor_0(p, Vector<float, 4>(light.x, light.y, light.z, 0));
}
void HookScene_splatParting_0(V2 raster, V value) { HookScene_splat_0(raster, turned(value)); }
void HookScene_storeParting_0(uint32_t, Vector<float, 4>) {}
bool fcptForesees(uint32_t) { return false; }
void HookScene_foretell_0(uint32_t, bool) {}
static uint32_t asuint(float x) { uint32_t u; memcpy(&u, &x, 4); return u; }
// w: whether the scene has volumes, where light subpaths may start in a medium; past it the light subpaths per sample
// (lightpaths=N, 0 for one per pixel), traced in bundles of 64, one per 8 x 8 tile of pixels
static uint32_t light_paths = 0;
static float wide = 1;                         // wide=K: the scene's sphere K times as large, as by a far object unseen
Vector<uint32_t, 4> HookScene_bdptLights_0() {
    return Vector<uint32_t, 4>(sun, asuint(p_sky), asuint(p_sun), (volumes ? 1u : 0u) | light_paths << 1);
}
uint32_t HookScene_bdptPick_0(float u) {
    const size_t k = std::upper_bound(start_cdf.begin(), start_cdf.end(), u) - start_cdf.begin();
    return k < start_slots.size() ? start_slots[k] : NONE;
}
float HookScene_bdptShare_0(uint32_t j) {
    for (size_t k = 0; k < start_slots.size(); k++)
        if (start_slots[k] == j) return start_cdf[k] - (k > 0 ? start_cdf[k - 1] : 0.0f);
    return 0;
}
static std::array<V, 2> sceneBox() {
    std::array<V, 2> box = boundsOf(0, uint32_t(tris.size()));
    for (uint32_t k = 0; k < lamps.size(); k++)
        if (k != sun) box = {minv(box[0], lampBounds(lamps[k])[0]), maxv(box[1], lampBounds(lamps[k])[1])};
    return box;
}
Vector<float, 4> HookScene_sceneSphere_0() {
    const V c = scaled(sceneBox()[0] + sceneBox()[1], 0.5f);
    return Vector<float, 4>(c.x, c.y, c.z, wide * lengthv(sceneBox()[1] - c));
}
V HookScene_sceneExtent_0() { return scaled(sceneBox()[1] - sceneBox()[0], 0.5f * wide); }
// sampleCamera and cameraPdf, defined once pathtracer.cpp has CameraSample and CameraPdf, which Slang emits only where
// bdpt calls them, each apart (a strategy alone may leave one out): the friends of SampleIf<true> and PdfIf<true>
// are defined by their instantiation alone
struct CameraSample;
struct CameraPdf;
template <class T> constexpr bool complete = requires { sizeof(T); };
template <bool B, class S = CameraSample> struct SampleIf {};
template <class S> struct SampleIf<true, S> {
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
};
template struct SampleIf<complete<CameraSample>>;
template <bool B, class P = CameraPdf> struct PdfIf {};
template <class P> struct PdfIf<true, P> {
    // A camera ray's direction density over the whole image: 1 / (A_1 cos^3), 0 off it
    friend P HookScene_cameraPdf_0(V x0, V dir) {
        P c = {};
        c.origin = x0;
        const float cosine = dotv(dir, forward()) / lengthv(dir);
        if (cosine > 0 && onImage(projectDir(dir))) c.pdf_dir = 1 / (imageArea() * cosine * cosine * cosine);
        return c;
    }
};
template struct PdfIf<complete<CameraPdf>>;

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
    double seconds = 0, most = 0;  // most: a pixel's largest value in one frame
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
            most = fmax(most, y), pixel[i].add(y), sums[0] += y, blocks[(i / W / BLOCK) * bw + i % W / BLOCK] += y / (BLOCK * BLOCK);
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
        const bool behind = backfacing_black && emissive(t) && dotv(dir, t.n) > 0;  // Scene t's light from behind
        if (emissive(t) && !behind && (only == 0 || int(edges) == only))
            color = color + V(beta.x * t.m.emissive.x, beta.y * t.m.emissive.y, beta.z * t.m.emissive.z);
        if (behind) break;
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
        hit = intersect(Ray{origin, dir}, 1e30f, false, Hit{V2(0, 0), NONE, 0, 0, 0}, false);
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
                bundle_key = {frame_index, x / 8, y / 8}, pixel_run = U2(x, y);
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
// The row of a scene's runs, its bounce limits': "" for none
static std::string row = "";
static int report(const char* what, char scene, const Image& image) {
    char name[64];
    int failed = 0;
    const char* channel[4] = {"", " r", " g", " b"};
    // M's wall: two points of its one face, rounded about 1e-8 apart, join at cosines as small, 1e-10 of L's light
    const double least = scene == 'M' ? 1e-9 : 0;
    const bool dark = (scene == 'A' && strcmp(what, "pt") == 0) || scene == 'M' || ((scene == 'C' || scene == 'T') && row == " t1");  // By the path tracer A, whose sun it never finds
    for (int c = 0; c < 4; c++) {
        snprintf(name, sizeof name, "%s %c%s mean%s", what, scene, row.c_str(), channel[c]);
        failed += line(name, image.whole[c].mean(), image.whole[c].se(), NAN,
            c > 0 || ((image.whole[0].mean() > least) != dark && image.nonfinite == 0));
    }
    printf("%s %c%s: %ld frames of %u paths at %ux%u in %.2f s, %ld non-finite, %ld splats (%ld off the image)\n", what,
        scene, row.c_str(), image.frames, paths, W, H, image.seconds, image.nonfinite, splats, splats_off);
    if (lamp_surfaces) printf("%s %c: surfaceAtPath asked of a lamp's hit %ld times\n", what, scene, lamp_surfaces);
    failed += line((std::string(what) + " surfaces shaded along no unit direction").c_str(), double(crooked_surfaces),
        0, 0, crooked_surfaces == 0);
    if (scene == 'o' || scene == 'u') {
        // Their one glass a pane of IOR 1, passed straight: past it a ray stays of its kind, a camera's or a diffuse
        failed += transmitted > 0 || met == 0;
        printf("%s %c%s: %ld of %ld surfaces met by a transmitted ray%s\n", what, scene, row.c_str(), transmitted, met,
            transmitted > 0 || met == 0 ? "  FAILED" : "");
    }
    if (scene == '5') failed += line((std::string(what) + " 5 depths mistold").c_str(), double(mistold), 0, 0, mistold == 0);
    lamp_surfaces = mistold = crooked_surfaces = transmitted = met = 0;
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
        snprintf(name, sizeof name, "%s vs pt %c%s%s", BDPT_NAME, scene, row.c_str(), channel[c]);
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
    // 0.27% expected beyond 3 SE of each; a single strategy's pixels unasserted, s = 0's rare hits of the light leaving
    // pixels' standard errors far too small at a test's sample counts
    const bool ok = blocks <= std::max(2, int(0.02 * a.block.size()))
        && (BDPT_STRATEGY != 0 || pixels <= 3 + int(0.02 * a.pixel.size()));
    printf("%s vs pt %c%s: %d of %zu blocks beyond 3 SE (worst %.2f), %d of %zu pixels%s\n", BDPT_NAME, scene,
        row.c_str(), blocks,
        a.block.size(), worst, pixels, a.pixel.size(), ok ? "" : "  FAILED");
    return failed + !ok;
}

// Scenes r, f and p: the path tracer's 4 x 4 blocks, a few bright paths each, are too skewed at a test's samples for
// their own standard errors. Both images are checked against tests/bdpt-reference.txt instead, by row: a line for the
// image, by mean channel, r, g, b the path tracer's means at 65536 samples (p at 32768), their errors (0.06 % of the
// image, p 0.14 to 0.18 %; under 1 % of any block), and the spreads and skewnesses of one sample, the path tracer's and
// BDPT's; then for the 36 blocks a line of such means, of errors, of BDPT's spreads and of its skewnesses. So these rows
// no longer show a path tracer's fault in a single block or pixel, and a wanted change of the picture needs new means.
// At 128 samples r shows a wrong use of the spectral weight from about 6 % of the image or 9 % of a typical block, not one
// left out, which averages 1 and moves the image's channels by about 1 %
static const char* STORED = "rfp";
// Standard errors of 1 in 1000 over the 8 rows' 8 * (36 + 2 * 4) comparisons, each two-sided
static const double STORED_LIMIT = 4.68;
// Off 1 by which the blocks' own spreads, over the stored and on average, tell of a changed BDPT, not a wrong one
static const double STORED_SPREAD = 0.25;
static std::map<std::string, std::array<std::vector<double>, 5>> readStored(const char* path) {
    std::map<std::string, std::array<std::vector<double>, 5>> stored;
    std::ifstream file(path);
    std::string name, numbers;
    while (std::getline(file, name))
        for (std::vector<double>& v : stored[name]) {
            std::getline(file, numbers);
            std::istringstream words(numbers);
            for (double x; words >> x;) v.push_back(x);
        }
    return stored;
}
// A mean's difference d from the stored over its limit: STORED_LIMIT standard errors, above the mean the upper limit of
// a gamma distribution of the mean's skewness k (Wilson and Hilferty)
static double overLimit(double d, double error, double spread, double skewness, double samples) {
    const double own = spread / sqrt(samples), se = hypot(own, error);
    const double k = fmax(skewness, 0.1) / sqrt(samples) * pow(own / se, 3);
    return fabs(d) / se / (d > 0 ? 2 / k * (pow(1 + k * STORED_LIMIT / 6 - k * k / 36, 3) - 1) : STORED_LIMIT);
}
static int compareStored(char scene, const Image& pt, const Image& bd) {
    static const auto stored = readStored("tests/bdpt-reference.txt");
    const auto& [whole, block, error, spread, skewness] = stored.at(scene + row);
    char name[64];
    int failed = 0, blocks = 0;
    const char* channel[4] = {"", " r", " g", " b"};
    for (const Image* image : {&pt, &bd})
        for (int c = 0; c < 4; c++) {
            const int at = image == &bd ? 16 + c : 8 + c;
            const double mean = image->whole[c].mean(), samples = double(image->frames * paths);
            snprintf(name, sizeof name, "%s vs stored %c%s%s", image == &bd ? BDPT_NAME : "pt", scene, row.c_str(),
                channel[c]);
            failed += line(name, mean, hypot(whole[at] / sqrt(samples), whole[4 + c]), whole[c],
                overLimit(mean - whole[c], whole[4 + c], whole[at], whole[at + 4], samples) <= 1);
        }
    double worst = 0, spreads = 0;
    const double samples = double(bd.frames * paths);
    for (size_t i = 0; i < block.size(); i++) {
        const double over = overLimit(bd.block[i].mean() - block[i], error[i], spread[i], skewness[i], samples);
        blocks += !(over <= 1), worst = fmax(worst, over);
        spreads += bd.block[i].se() * sqrt(double(bd.block[i].n) * paths) / spread[i] / block.size();
    }
    printf("%s vs stored %c%s: %d of %zu blocks beyond their limits (worst %.2f of its)%s\n", BDPT_NAME, scene,
        row.c_str(), blocks, block.size(), worst, blocks ? "  FAILED" : "");
    if (fabs(spreads - 1) > STORED_SPREAD) printf("%s %c%s: blocks spread %.2f times the stored, measure the reference "
        "again\n", BDPT_NAME, scene, row.c_str(), spreads);
    return failed + (blocks > 0);
}

// bdptRank, each place of n taken once, by seeds next to 2^32 too
static int ranks() {
    const uint32_t n = 921600;
    int failed = 0;
    for (const uint32_t seed : {1u, 0xFFFFFFF0u}) {
        std::vector<bool> taken(n);
        uint32_t left = n;
        for (uint32_t i = 0; i < n; i++) {
            const uint32_t rank = bdptRank_0(i, n, seed);
            if (!taken[rank]) taken[rank] = true, left--;
        }
        failed += line("light paths' places left out", left, 0, 0, left == 0);
    }
    return failed;
}
// bdptLobesDensity by the pair's own half vector: a refraction's, facing the side seen, of glass half translucent, whose
// matte share it sets; a coat's none where its normal leans past the view
static int densities() {
    const V n = V(0, 0, 1), in = unit(V(-0.985f, 0, -0.174f)), v = scaled(in, -1);
    int failed = 0;
    for (const bool refracted : {true, false}) {
        Material m = lambert(V(0.8f, 0.8f, 0.8f));
        m.roughness = 0.3f, m.ior = 1.5f;
        if (refracted) m.transmission = 0.5f, m.translucent = ONE;
        else m.coat = 1, m.coat_roughness = 0.3f, m.coat_ior = 1.5f, m.coat_tint = ONE, m.coat_normal = unit(V(-0.9f, 0, 0.43f));
        const V out = refracted ? unit(V(-0.656f, 0, -0.754f)) : unit(V(-0.5f, 0.3f, 0.8f));
        V h = unit(refracted ? scaled(v + scaled(out, 1.5f), -1) : v + out);
        if (dotv(h, n) < 0) h = scaled(h, -1);
        FixedArray<V, 6> throughputs;
        FixedArray<float, 6> pdfs;
        double due = 0;
        if (refracted) {
            BSDF(in, out, n, m, 1, 1.5f, refracted, Facets{h, ONE, ZERO}, 0, &throughputs, &pdfs);
            for (int i = 0; i < 6; i++) if (pdfs[i] > 0) due += pdfs[i];
        }
        const V got = bdptLobesDensity_0(in, out, n, &m, V2(1, 1.5f), refracted, Vector<float, 4>(0, 0, 0, 0), ZERO);
        const double sum = double(got.x) + got.y + got.z;
        const bool ok = refracted ? fabs(sum - due) <= 1e-4 * due : (got.x > 0 && got.y > 0 && std::isfinite(sum));
        failed += line(refracted ? "density through glass" : "density under a leaning coat", sum, 0, due, ok);
    }
    {   // Bumped coated metal (r=0.01, coat_normal tilted 20 deg): peak density at refracted mirror uses n_c and facetsAt
        Material m = metal(V(0.9f, 0.9f, 0.9f), 0.01f);
        m.coat = 1, m.coat_roughness = 0.2f, m.coat_ior = 1.5f, m.coat_tint = ONE;
        const V n_c = unit(V(sinf(20.0f * PI_F / 180), 0, cosf(20.0f * PI_F / 180)));
        m.coat_normal = n_c;
        const V in_c = unit(V(0.4f, 0, -0.9165151f));
        const float ci = -dotv(in_c, n_c), eta = 1.0f / 1.5f;
        const V x = scaled(in_c, eta) + scaled(n_c, eta * ci - sqrtf(1 - eta * eta * (1 - ci * ci)));
        const V y = x - scaled(n, 2 * dotv(x, n));
        const float co = dotv(y, n_c), eo = 1.5f;
        const V out = scaled(y, eo) + scaled(n_c, sqrtf(1 - eo * eo * (1 - co * co)) - eo * co);
        const V got = bdptLobesDensity_0(in_c, out, n, &m, V2(1, 1.5f), false, Vector<float, 4>(0, 0, 0, 0), ZERO);
        failed += line("density bumped coated metal r=0.01", got.y, 0, 5.6, got.y > 4.0f && std::isfinite(got.y));
        // Cross-wall exit through opposite coat groove wall n_c1 = 2 (n_c.n) n - n_c
        const V n_c1 = scaled(n, 2 * dotv(n_c, n)) - n_c;
        const float co1 = dotv(y, n_c1);
        const V out1 = scaled(y, eo) + scaled(n_c1, sqrtf(1 - eo * eo * (1 - co1 * co1)) - eo * co1);
        const V got1 = bdptLobesDensity_0(in_c, out1, n, &m, V2(1, 1.5f), false, Vector<float, 4>(0, 0, 0, 0), ZERO);
        failed += line("density bumped coated metal cross-wall", got1.y, 0, 11.0, got1.y > 8.0f && std::isfinite(got1.y));
        m.coat_roughness = 0.0f;
        const V got_sm = bdptLobesDensity_0(in_c, out, n, &m, V2(1, 1.5f), false, Vector<float, 4>(0, 0, 0, 0), ZERO);
        failed += line("density bumped smooth-coat metal r=0.01", got_sm.y, 0, 1e5, got_sm.y > 1000.0f && std::isfinite(got_sm.y));
    }
    {   // Coated thick glass (g1.5 c2.0 r0.05): coat-glass refraction peak in both directions and inside-glass TIR
        Material m = glass(1.5f);
        m.roughness = 0.05f, m.coat = 1, m.coat_ior = 2.0f, m.coat_tint = ONE;
        const float s_air = 0.6f, c_air = sqrtf(1 - s_air * s_air);
        const float s_g = s_air / 1.5f, c_g = sqrtf(1 - s_g * s_g);
        const V d_air = V(s_air, 0, -c_air), d_g = V(s_g, 0, -c_g);
        const V g_in = bdptLobesDensity_0(d_air, d_g, n, &m, V2(1, 1.5f), true, Vector<float, 4>(0, 0, 0, 0), ZERO);
        failed += line("density coated thick glass enter", g_in.z, 0, 100.0, g_in.z > 10.0f && std::isfinite(g_in.z));
        const V g_out = bdptLobesDensity_0(scaled(d_g, -1), scaled(d_air, -1), n, &m, V2(1.5f, 1), true, Vector<float, 4>(0, 0, 0, 0), ZERO);
        failed += line("density coated thick glass exit", g_out.z, 0, 100.0, g_out.z > 10.0f && std::isfinite(g_out.z));
        const V tir_in = V(0.8f, 0, 0.6f), tir_out = V(0.8f, 0, -0.6f);
        const V g_tir = bdptLobesDensity_0(tir_in, tir_out, n, &m, V2(1.5f, 1), false, Vector<float, 4>(0, 0, 0, 0), ZERO);
        failed += line("density coated thick glass TIR", g_tir.y, 0, 100.0, g_tir.y > 10.0f && std::isfinite(g_tir.y));
        // Grazing perturbed shading normal: physical medium side follows geometry_n, local coat mirror follows oriented smooth_n
        Material mr = m; mr.roughness = 0.0f, mr.coat_roughness = 0.5f;
        Surface sp = {V(0.6f, 0, 0.8f), V(0, 0, 1), 0, mr, false, 0, 1.0f, false, 0, 0xFFFFFFFFu};
        const V d_gr = V(sqrtf(0.99f), 0, -0.1f), o_gr = unit(V(-0.95458f, 0, 0.29795f));
        const V g_fwd = bdptDensity_0(&sp, d_gr, o_gr, 0, Vector<float, 4>(0, 0, 0, 0));
        const V g_rev = bdptDensity_0(&sp, scaled(o_gr, -1), scaled(d_gr, -1), 0, Vector<float, 4>(0, 0, 0, 0));
        failed += line("density coated glass perturbed grazing fwd", g_fwd.y, 0, 0.00134, g_fwd.y > 1e-3f && std::isfinite(g_fwd.y));
        failed += line("density coated glass perturbed grazing rev", g_rev.y, 0, 0.00208, g_rev.y > 1e-3f && std::isfinite(g_rev.y));
        sp.material.roughness = 0.30f, sp.material.coat_roughness = 0.2f;
        const V t_fwd = bdptDensity_0(&sp, d_gr, d_gr, 0, Vector<float, 4>(0, 0, 0, 0));
        const V t_rev = bdptDensity_0(&sp, scaled(d_gr, -1), scaled(d_gr, -1), 0, Vector<float, 4>(0, 0, 0, 0));
        failed += line("density coated glass perturbed cross fwd", t_fwd.z, 0, 0.025, t_fwd.z > 2.0f * t_rev.z && t_fwd.z > 1e-2f && std::isfinite(t_fwd.z));
        failed += line("density coated glass perturbed cross rev", t_rev.z, 0, 0.011, t_rev.z > 5e-3f && std::isfinite(t_rev.z));
        // FK #314: coated subunit thick glass (ior=0.5, coat_ior=1.5) preserves n_g < 1 in BDPT density
        Material ms = glass(0.5f); ms.roughness = 0.05f, ms.coat = 1, ms.coat_ior = 1.5f, ms.coat_tint = ONE;
        const float sa = 0.3f, ca = sqrtf(1 - sa * sa), sg = sa / 0.5f, cg = sqrtf(1 - sg * sg);
        const V da(sa, 0, -ca), dg(sg, 0, -cg);
        const V si = bdptLobesDensity_0(da, dg, n, &ms, V2(1, 0.5f), true, Vector<float, 4>(0, 0, 0, 0), ZERO);
        const V so = bdptLobesDensity_0(scaled(dg, -1), scaled(da, -1), n, &ms, V2(0.5f, 1), true, Vector<float, 4>(0, 0, 0, 0), ZERO);
        const float j_due = (1.0f / (0.5f * 0.5f)) * (ca / cg);
        failed += line("density coated subunit glass enter", si.z, 0, 6659.0, si.z > 100.0f && std::isfinite(si.z));
        failed += line("density coated subunit glass exit/enter", so.z / fmaxf(si.z, 1e-9f), 0, j_due, fabsf(so.z / fmaxf(si.z, 1e-9f) - j_due) < 0.05f * j_due);
    }
    {   // Coat IOR 1.0 over matte: zero coat mirror density, finite diffuse density matching bare matte
        Material m = lambert(V(0.8f, 0.8f, 0.8f));
        m.coat = 1, m.coat_roughness = 0.2f, m.coat_ior = 1.0f, m.coat_tint = scaled(ONE, 0.6f);
        const V in_g = unit(V(-0.9987492f, 0, -0.05f)), out_g = unit(V(0.9987492f, 0, 0.05f));
        const V got = bdptLobesDensity_0(in_g, out_g, n, &m, V2(1, 1), false, Vector<float, 4>(0, 0, 0, 0), ZERO);
        failed += line("density coat ior 1.0 mirror", got.y, 0, 0.0, std::isfinite(got.y) && got.y <= 1e-11f && got.x > 0.01f);
        // Tilted coat_normal at coat_ior 1.0 must still match bare matte density at grazing (coatThrough passes straight)
        Material bare = lambert(V(0.8f, 0.8f, 0.8f));
        const V bare_d = bdptLobesDensity_0(in_g, out_g, n, &bare, V2(1, 1), false, Vector<float, 4>(0, 0, 0, 0), ZERO);
        m.coat_normal = unit(V(-0.6f, 0, 0.8f));
        const V fwd = bdptLobesDensity_0(in_g, out_g, n, &m, V2(1, 1), false, Vector<float, 4>(0, 0, 0, 0), ZERO);
        const V retro = bdptLobesDensity_0(in_g, scaled(in_g, -1), n, &m, V2(1, 1), false, Vector<float, 4>(0, 0, 0, 0), ZERO);
        failed += line("density coat ior 1.0 tilted fwd", fwd.x, 0, bare_d.x, std::isfinite(fwd.x) && fabsf(fwd.x - bare_d.x) < 1e-5f && fwd.y <= 1e-11f);
        failed += line("density coat ior 1.0 tilted retro", retro.x, 0, bare_d.x, std::isfinite(retro.x) && fabsf(retro.x - bare_d.x) < 1e-5f && retro.y <= 1e-11f);
    }
    {   // FK #326: rough coat convolves non-thick non-delta roughness and glossy toon (preserving toon.x < 0), keeping r=0 delta
        const V in_d = unit(V(0.4f, 0, -0.9165151f)), out_off = unit(V(0.43f, 0, 0.902829f));
        const V out_t = unit(V(0.43f, 0, -0.902829f)), out_back = unit(V(-0.4f, 0, 0.9165151f));
        const Vector<float, 4> z4(0, 0, 0, 0);
        auto rc = [](Material m, float cr) { m.coat = 1, m.coat_ior = 1.5f, m.coat_roughness = cr, m.coat_tint = ONE; return m; };
        Material blk = rc(lambert(ZERO), 0.2f), mir = rc(metal(ONE, 0.0f), 0.2f), met = rc(metal(ONE, 0.005f), 0.2f);
        Material diel = rc(lambert(ZERO), 0.2f); diel.ior = 2.5f, diel.roughness = 0.005f, diel.specular_level = 1.0f;
        const V d_blk = bdptLobesDensity_0(in_d, out_off, n, &blk, V2(1, 1.0f), false, z4, ZERO);
        const V d_mir = bdptLobesDensity_0(in_d, out_off, n, &mir, V2(1, 1.5f), false, z4, ZERO);
        const V d_met = bdptLobesDensity_0(in_d, out_off, n, &met, V2(1, 1.5f), false, z4, ZERO);
        const V d_diel = bdptLobesDensity_0(in_d, out_off, n, &diel, V2(1, 2.5f), false, z4, ZERO);
        failed += line("density rc exact mirror stays delta", d_mir.y, 0, d_blk.y, fabsf(d_mir.y - d_blk.y) < 1e-5f);
        failed += line("density rc sharp metal broadened", d_met.y, 0, 5.0 * d_mir.y, d_met.y > 5.0f * d_mir.y && std::isfinite(d_met.y));
        failed += line("density rc glossy diel broadened", d_diel.y, 0, 2.5 * d_mir.y, d_diel.y > 2.5f * d_mir.y && std::isfinite(d_diel.y));
        Material tg = rc(glass(1.5f), 0.2f); tg.roughness = 0.02f, tg.dispersion = -1.0f;
        Material stg = rc(glass(1.5f), 0.2f); stg.roughness = 0.0f, stg.dispersion = -1.0f;
        const V d_tg = bdptLobesDensity_0(in_d, out_t, n, &tg, V2(1, 1.5f), true, z4, ZERO);
        const V d_stg = bdptLobesDensity_0(in_d, out_t, n, &stg, V2(1, 1.5f), true, z4, ZERO);
        failed += line("density rc thin glass broadened", d_tg.z, 0, 5.0, d_tg.z > 1.0f && std::isfinite(d_tg.z));
        failed += line("density rc smooth thin glass delta", d_stg.z, 0, 1e-6, d_stg.z <= 2e-6f);
        Material t0 = rc(lambert(ONE), 0.1f); t0.toon = V(-1.0f, 0.0f, 0.0f);
        Material t1 = rc(lambert(ONE), 0.2f); t1.toon = V(-1.0f, -0.01f, 0.0f);
        const V d_t0 = bdptLobesDensity_0(in_d, out_off, n, &t0, V2(1, 1.5f), false, z4, ZERO);
        const V d_t0b = bdptLobesDensity_0(in_d, out_back, n, &t0, V2(1, 1.5f), false, z4, ZERO);
        const V d_t1 = bdptLobesDensity_0(in_d, out_off, n, &t1, V2(1, 1.5f), false, z4, ZERO);
        failed += line("density rc toonGloss(0) broadened", d_t0.y, 0, 5.0, d_t0.y > 1.0f && d_t0.x <= 2e-6f && std::isfinite(d_t0.y));
        failed += line("density rc toonGloss(0) stays glossy", d_t0b.y, 0, 0.01, d_t0b.x <= 2e-6f && d_t0b.y < 0.05f && std::isfinite(d_t0b.y));
        failed += line("density rc toonGloss(0.01) broadened", d_t1.y, 0, 5.0, d_t1.y > 1.0f && d_t1.x <= 2e-6f && std::isfinite(d_t1.y));
        // FK #336: bare glossy toon lands in glossy row (.y / f[1]), diffuse toon in diffuse row (.x / f[0])
        Material gt = lambert(ONE), dt = lambert(ONE); gt.toon = V(-1.0f, -0.5f, -0.1f), dt.toon = V(1.0f, 0.5f, 0.1f);
        const V dg = bdptLobesDensity_0(in_d, out_off, n, &gt, V2(1, 1.5f), false, z4, ZERO);
        const V dd = bdptLobesDensity_0(in_d, out_off, n, &dt, V2(1, 1.5f), false, z4, ZERO);
        Surface sg = Surface{n, n, 1e-4f, gt, false, 1u, 1, false, Medium{ZERO, ZERO}, NONE};
        Surface sd = Surface{n, n, 1e-4f, dt, false, 1u, 1, false, Medium{ZERO, ZERO}, NONE};
        const Matrix<float, 3, 3> fg = bdptTerms_0(&sg, in_d, out_off, 0.0f), fd = bdptTerms_0(&sd, in_d, out_off, 0.0f);
        failed += line("density bare glossy toon in glossy", dg.y, 0, 0.5, dg.y > 0.1f && dg.x == 0.0f && fg.rows[1].x > 0.05f && fg.rows[0].x == 0.0f);
        failed += line("density bare diffuse toon in diffuse", dd.x, 0, 0.5, dd.x > 0.1f && dd.y == 0.0f && fd.rows[0].x > 0.05f && fd.rows[1].x == 0.0f);
        Material met1 = metal(ONE, 0.005f), c1 = met1; c1.coat = 1, c1.coat_ior = 1.0f, c1.coat_roughness = 0.2f, c1.coat_tint = ONE;
        const V out_mir = unit(V(0.4f, 0, 0.9165151f));
        const V d_m1 = bdptLobesDensity_0(in_d, out_mir, n, &met1, V2(1, 1), false, z4, ZERO);
        const V d_c1 = bdptLobesDensity_0(in_d, out_mir, n, &c1, V2(1, 1), false, z4, ZERO);
        failed += line("density rc coat_ior 1.0 unbroadened", d_c1.y, 0, d_m1.y, fabsf(d_c1.y - d_m1.y) < 1e-3f * d_m1.y);
    }
    {   // FK #311: per-closure coatCovers in bdptOnward and bdptBounced on mixed closures
        const auto saved_mats = closure_materials;
        const auto saved_weights = closure_weights;
        const bool saved_relief = relief;
        Material blk_diff = lambert(ZERO), white_diff = lambert(ONE);
        Material bm = metal(ONE, 0.6f); bm.anisotropy = 0.5f, bm.tangent = V(1, 0, 0);
        Material c_bm = bm; c_bm.coat = 1, c_bm.coat_roughness = 0, c_bm.coat_ior = 1.5f, c_bm.coat_tint = ZERO;
        Material c_diff = white_diff; c_diff.coat = 1, c_diff.coat_roughness = 0, c_diff.coat_ior = 1.5f, c_diff.coat_tint = ZERO;
        const V in_d = unit(V(0.6f, 0, -0.8f)), out_d = unit(V(-0.6f, 0, 0.8f));
        auto avg = [&](bool onward, const Material& merged, const Material& c0, const Material& c1, bool bumped) {
            closure_materials = {c0, c1}, closure_weights = {0.5f, 0.5f}, relief = bumped;
            double sum = 0;
            const int N = 2048;
            for (int i = 0; i < N; i++) {
                Surface s = Surface{bumped ? unit(V(0.5f, 0, 0.8660254f)) : n, n, 1e-4f, merged, false, uint32_t(i * 747796405u + 1u), 1, false, Medium{ZERO, ZERO}, NONE};
                if (bumped) s.relief_n = n;
                s.closure_offset = 0, s.closure_count = 2;
                const V r = onward ? bdptOnward_0(&s, in_d, out_d, 0.0f, 0.0f) : bdptBounced_0(&s, in_d, out_d, 0.0f, 0.0f, 0u);
                sum += r.x;
            }
            return sum / N;
        };
        const double l_on = avg(true, blk_diff, c_bm, blk_diff, false);
        failed += line("bdptOnward coated black metal mix leak", l_on, 0, 0.0, l_on < 1e-6);
        const double k_on = avg(true, c_diff, c_diff, bm, false);
        failed += line("bdptOnward uncoated metal sibling kept", k_on, 0, 0.03, k_on > 0.02);
        const double l_bn = avg(false, blk_diff, c_diff, blk_diff, true);
        failed += line("bdptBounced bumped coated black mix leak", l_bn, 0, 0.0, l_bn < 1e-6);
        const double k_bn = avg(false, c_diff, c_diff, white_diff, true);
        failed += line("bdptBounced bumped uncoated sibling kept", k_bn, 0, 0.02, k_bn > 0.005);
        closure_materials = saved_mats, closure_weights = saved_weights, relief = saved_relief;
    }
    {   // FK #315: IOR=1+sheen behind matches bdptScattered, and SMS brushed metal avoids double sheen attenuation
        Material m1 = glass(1.0f); m1.roughness = 0.5f, m1.transmission = 0.9f, m1.sheen = ONE, m1.sheen_roughness = 0.5f;
        const V vb(sqrtf(1 - 0.3f * 0.3f), 0, -0.3f), in_d = scaled(vb, -1);
        double p_draw = 0, p_told = 0; const int N = 16384;
        for (int i = 0; i < N; i++) {
            const uint32_t st = uint32_t(i * 747796405u + 1u);
            const SampleBSDF s = sampleBSDF(in_d, n, m1, 1, 1, drawFacets(in_d, n, m1, st), st, V2(0, 0));
            p_draw += (s.refracted && dotv(s.unit_direction, in_d) > 0.9999f) ? 1.0 / N : 0.0;
            Surface sf = Surface{n, n, 1e-4f, m1, false, st, 1, false, Medium{ZERO, ZERO}, NONE};
            p_told += (1.0 - 1.0 / bdptScattered_0(&sf, in_d, st)) / N;
        }
        const double fac = (1.0 - p_draw) / (1.0 - p_told);
        failed += line("bdptScattered ior=1 sheen behind factor", fac, 0, 1.0, fabsf(float(fac) - 1.0f) < 0.02f);
        Material bm0 = metal(ONE, 0.4f); bm0.anisotropy = 0.5f, bm0.tangent = V(1, 0, 0);
        Material bm1 = bm0; bm1.sheen = ONE, bm1.sheen_roughness = 0.5f;
        const V vp = unit(V(0.5f, 0.2f, 0.8426f)), wo = unit(V(-0.4f, 0.3f, 0.866f)), h = unit(vp + wo);
        ManifoldShade_0 ms{n, n, n, vp, wo, h, V2(1, 1), n, true};
        const float w0 = manifoldBSDFWeight_0(&ms, &bm0, false, 7).x, w1 = manifoldBSDFWeight_0(&ms, &bm1, false, 7).x;
        const float due_s = 1.0f - sheenProfile(vp, n, bm1).albedo;
        failed += line("sms brushed metal sheen ratio", w1 / w0, 0, due_s, fabsf(w1 / w0 - due_s) < 1e-4f);
    }
    return failed;
}
// FK #310: BDPT+SMS must not enter manifold_state=1 (and suppress camera SDS caustics via bdptRefound) on coated
// underlays (including -0.0f smooth-metal underlay) or mixed coated closures, while keeping unmixed rough coatMirror active
static int smsCoat() {
    int failed = 0;
    const Camera saved_cam = camera;
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces;
    const auto saved_mats = closure_materials;
    const auto saved_weights = closure_weights;
    W = H = 8, bounces = 6, sky_w = sky_h = 0, environment_color = ZERO;
    camera = {V(0, 0, 1.5f), V(0.05f, 0, 0), V(0, 0.05f, 0), V(0, 0, -1)};
    Material emit = lambert(ZERO); emit.emissive = ONE;
    Material mir = metal(ONE, 0.0f);
    struct Case { const char* name; Material m; bool mixed; int min_hits, max_hits; };
    Material c_sdiff = lambert(ONE); c_sdiff.coat = 1, c_sdiff.coat_roughness = 0.0f, c_sdiff.coat_ior = 1.5f, c_sdiff.coat_tint = ONE;
    Material c_rblk = lambert(ZERO); c_rblk.coat = 1, c_rblk.coat_roughness = 0.25f, c_rblk.coat_ior = 2.0f, c_rblk.coat_tint = ONE;
    Material c_rdiff = lambert(ONE); c_rdiff.coat = 1, c_rdiff.coat_roughness = 0.25f, c_rdiff.coat_ior = 1.05f, c_rdiff.coat_tint = ONE;
    Material c_rmet = metal(ONE, 0.0f); c_rmet.coat = 1, c_rmet.coat_roughness = 0.25f, c_rmet.coat_ior = 1.05f, c_rmet.coat_tint = ONE;
    const Case CASES[] = {
        {"sms bdpt uncoated diffuse ctrl", lambert(ONE), false, 10, 100000},
        {"sms bdpt rough coatMirror ctrl", c_rblk, false, 10, 100000},
        {"sms bdpt smooth coat diffuse", c_sdiff, false, 0, 0},
        {"sms bdpt rough coat diffuse underlay", c_rdiff, false, 0, 5},
        {"sms bdpt rough coat smooth metal -0", c_rmet, false, 0, 5},
        {"sms bdpt mixed smooth coat diffuse", c_sdiff, true, 0, 0},
        {"sms bdpt mixed rough coat black", c_rblk, true, 0, 0},
    };
    for (const Case& tc : CASES) {
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear(), sky_w = sky_h = 0;
        // Instance 0: receiver at x = 1; Instance 1: mirror caster at x = -0.5; Instance 2: emitter at x = 2; Instance 3: entry mirror (normal 0.6,0,0.8)
        offsets.push_back(0);
        addQuad(0, V(1, -0.5f, -0.2f), V(1, 0.5f, -0.2f), V(1, 0.5f, 0.8f), V(1, -0.5f, 0.8f), tc.m, V(-1, 0, 0));
        if (tc.mixed) {
            closure_materials = {tc.m, lambert(ZERO)}, closure_weights = {0.5f, 0.5f};
            for (Tri& t : tris) t.closures = 2, t.closure_offset = 0;
        }
        offsets.push_back(uint32_t(tris.size()));
        addQuad(1, V(-0.5f, -2, 0.4f), V(-0.5f, 2, 0.4f), V(-0.5f, 2, 3.0f), V(-0.5f, -2, 3.0f), mir, V(1, 0, 0));
        offsets.push_back(uint32_t(tris.size()));
        addQuad(2, V(2.0f, -5, 0.5f), V(2.0f, 5, 0.5f), V(2.0f, 5, 8.0f), V(2.0f, -5, 8.0f), emit, V(-1, 0, 0));
        offsets.push_back(uint32_t(tris.size()));
        addQuad(3, V(-0.24f, -0.3f, 0.18f), V(0.24f, -0.3f, -0.18f), V(0.24f, 0.3f, -0.18f), V(-0.24f, 0.3f, 0.18f), mir, V(0.6f, 0, 0.8f));
        offsets.push_back(uint32_t(tris.size()));
        for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
        offsets.pop_back();
        buildLightTree();
        manifold_on = true, manifold_caster = 1, manifold_refound_hits = 0;
        render(1, 16);
        const bool ok = manifold_refound_hits >= tc.min_hits && manifold_refound_hits <= tc.max_hits;
        failed += line(tc.name, double(manifold_refound_hits), 0, double(tc.min_hits), ok);
    }
    // FK #319: BDPT must also exclude thin-walled, coated, and anisotropic rough casters from SMS
    {
        struct CasterCase { const char* name; Material cm; };
        Material thin_c = glass(1.5f); thin_c.dispersion = -1.0f;
        Material coat_c = mir; coat_c.coat = 1.0f, coat_c.coat_roughness = 0.0f, coat_c.coat_ior = 1.5f, coat_c.coat_tint = V(0.2f, 0.2f, 0.2f);
        const CasterCase CCASES[] = {
            {"sms bdpt thin caster guard", thin_c},
            {"sms bdpt coated caster guard", coat_c},
        };
        for (const CasterCase& cc : CCASES) {
            tris.clear(), offsets.clear(), lamps.clear(), boxes.clear(), sky_w = sky_h = 0;
            offsets.push_back(0);
            addQuad(0, V(1, -0.5f, -0.2f), V(1, 0.5f, -0.2f), V(1, 0.5f, 0.8f), V(1, -0.5f, 0.8f), lambert(ONE), V(-1, 0, 0));
            offsets.push_back(uint32_t(tris.size()));
            addQuad(1, V(-0.5f, -2, 0.4f), V(-0.5f, 2, 0.4f), V(-0.5f, 2, 3.0f), V(-0.5f, -2, 3.0f), cc.cm, V(1, 0, 0));
            offsets.push_back(uint32_t(tris.size()));
            addQuad(2, V(cc.cm.transmission > 0 ? -2.0f : 2.0f, -5, 0.5f), V(cc.cm.transmission > 0 ? -2.0f : 2.0f, 5, 0.5f),
                V(cc.cm.transmission > 0 ? -2.0f : 2.0f, 5, 8.0f), V(cc.cm.transmission > 0 ? -2.0f : 2.0f, -5, 8.0f),
                emit, V(cc.cm.transmission > 0 ? 1 : -1, 0, 0));
            offsets.push_back(uint32_t(tris.size()));
            addQuad(3, V(-0.24f, -0.3f, 0.18f), V(0.24f, -0.3f, -0.18f), V(0.24f, 0.3f, -0.18f), V(-0.24f, 0.3f, 0.18f), mir, V(0.6f, 0, 0.8f));
            offsets.push_back(uint32_t(tris.size()));
            for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
            offsets.pop_back();
            buildLightTree();
            manifold_on = true, manifold_caster = 1, manifold_refound_hits = 0;
            render(1, 16);
            failed += line(cc.name, double(manifold_refound_hits), 0, 0.0, manifold_refound_hits == 0);
        }
    }
    manifold_on = false, manifold_caster = NONE;
    camera = saved_cam, W = saved_w, H = saved_h, bounces = saved_b;
    closure_materials = saved_mats, closure_weights = saved_weights;
    return failed;
}
// FK #312: smooth and rough mixed dispersive prism must disperse equally in PT and BDPT when merged dispersion <= 0
static int mixedDispersion() {
    int failed = 0;
    const Camera saved_cam = camera;
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces;
    const bool saved_disp = dispersion_on;
    const auto saved_mats = closure_materials;
    const auto saved_weights = closure_weights;
    W = H = 4, bounces = 6, dispersion_on = true, sky_w = sky_h = 0, environment_color = ZERO;
    camera = {V(0, 0, 1.5f), V(0.01f, 0, 0), V(0, 0.01f, 0), V(0, 0, -1)};
    Material emit = lambert(ZERO, 10);
    for (const float rough : {0.0f, 0.25f}) {
        Material c_thin = glass(1.6f); c_thin.roughness = 0.25f, c_thin.dispersion = -1.0f;
        Material c_disp = glass(1.6f); c_disp.roughness = rough, c_disp.dispersion = 0.15f;
        Material blended = c_disp; blended.dispersion = -0.425f;
        closure_materials = {c_thin, c_disp}, closure_weights = {0.5f, 0.5f};
        double mean[4][3] = {}, se[4][3] = {};
        for (int is_ctrl : {0, 1}) {
            tris.clear(), offsets.clear(), lamps.clear(), boxes.clear();
            offsets.push_back(0);
            const Material& m = is_ctrl ? c_disp : blended;
            addQuad(0, V(-1, -1, 0), V(1, -1, 0), V(1, 1, 0), V(-1, 1, 0), m, V(0, 0, 1));
            addQuad(0, V(-0.5f, -0.5f, -0.2113249f), V(0.5f, -0.5f, -0.7886751f),
                V(0.5f, 0.5f, -0.7886751f), V(-0.5f, 0.5f, -0.2113249f), m, V(-0.5f, 0, -0.8660254f));
            for (Tri& t : tris) t.closures = 2, t.closure_offset = 0;
            offsets.push_back(uint32_t(tris.size()));
            addQuad(1, V(0.92f, -0.6f, -2.5f), V(1.55f, -0.6f, -2.5f), V(1.55f, 0.6f, -2.5f), V(0.92f, 0.6f, -2.5f), emit, V(0, 0, 1));
            offsets.push_back(uint32_t(tris.size()));
            for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
            offsets.pop_back();
            buildLightTree();
            for (int which : {0, 1}) {
                const int idx = is_ctrl * 2 + which;
                const Image im = render(which, 128);
                for (int c = 0; c < 3; c++) mean[idx][c] = im.whole[1 + c].mean(), se[idx][c] = im.whole[1 + c].se();
            }
        }
        for (int which : {0, 1}) {
            const int got = which, ctrl = 2 + which;
            const double br_got = mean[got][2] - mean[got][0], br_ctrl = mean[ctrl][2] - mean[ctrl][0];
            const double br_se = hypot(hypot(se[got][2], se[got][0]), hypot(se[ctrl][2], se[ctrl][0]));
            const bool ok = br_ctrl > 0.05 && br_got > 0.05 && fabs(br_got - br_ctrl) < 4 * br_se + 0.02;
            char label[64];
            snprintf(label, sizeof label, "mixed disp r=%g %s B-R", rough, which ? "bdpt" : "pt");
            failed += line(label, br_got, br_se, br_ctrl, ok);
        }
        const double pt_br = mean[0][2] - mean[0][0], bdpt_br = mean[1][2] - mean[1][0];
        const double pair_se = hypot(hypot(se[0][2], se[0][0]), hypot(se[1][2], se[1][0]));
        char plabel[64];
        snprintf(plabel, sizeof plabel, "mixed disp r=%g pt vs bdpt B-R", rough);
        failed += line(plabel, bdpt_br, pair_se, pt_br, fabs(bdpt_br - pt_br) < 4 * pair_se + 0.02);
    }
    camera = saved_cam, W = saved_w, H = saved_h, bounces = saved_b, dispersion_on = saved_disp;
    closure_materials = saved_mats, closure_weights = saved_weights;
    return failed;
}
// FK #322: bdptLightSample must unpack lightVeils when veiledUsed() is true (preserving delta light.density == 0
// and masking f[k], bdptWalked, bdptOnward, and bdptBounced by the light's hidden ray-visibility bits)
static int bdptVeils() {
    int failed = 0;
    const Camera saved_cam = camera;
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces;
    const bool saved_apart = apart, saved_vol = volumes, saved_veiled = veiled_on;
    const uint32_t saved_lv = lamp_veiled;
    const Medium saved_med = camera_medium;
    W = H = 4, bounces = 1, light_bounces = 0, sky_w = sky_h = 0, environment_color = ZERO;
    camera = {V(0, 0, 1.5f), V(0.1f, 0, 0), V(0, 0.1f, 0), V(0, 0, -1)};
    const auto run = [](const Material& mat, V lpos, float lr, V lval, uint32_t lv, bool is_apart, bool is_vol) {
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear(), sun = NONE;
        apart = is_apart, volumes = is_vol, veiled_on = true, lamp_veiled = lv;
        camera_medium = is_vol ? Medium{V(0.5f, 0.5f, 0.5f), V(0.5f, 0.5f, 0.5f), 0.0f} : Medium{ZERO, ZERO};
        offsets.push_back(0);
        addQuad(0, V(-1, -1, 0), V(1, -1, 0), V(1, 1, 0), V(-1, 1, 0), mat, V(0, 0, 1));
        if (is_apart) {
            offsets.push_back(uint32_t(tris.size()));
            addQuad(1, V(8, 8, -9), V(9, 8, -9), V(9, 9, -9), V(8, 9, -9), lambert(ZERO), V(0, 0, 1));
            offsets.push_back(uint32_t(tris.size()));
            addQuad(2, V(8, 8, -8), V(9, 8, -8), V(9, 9, -8), V(8, 9, -8), lambert(ZERO), V(0, 0, 1));
            offsets.push_back(uint32_t(tris.size()));
            addQuad(3, V(0.5f, -2, -0.2f), V(0.5f, 2, -0.2f), V(0.5f, 2, 2), V(0.5f, -2, 2), lambert(ZERO), V(-1, 0, 0));
        }
        offsets.push_back(uint32_t(tris.size()));
        for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
        offsets.pop_back();
        lamps.push_back({lpos, ZERO, ZERO, lr, 0, lval});
        buildLightTree();
        return render(1, 16).whole[0].mean();
    };
    const Material diff = lambert(ONE), met = metal(ONE, 0.35f);
    Material rglass = glass(1.5f); rglass.roughness = 0.25f;
    Material cdiff = lambert(ONE); cdiff.coat = 1, cdiff.coat_roughness = 0.25f, cdiff.coat_ior = 1.5f, cdiff.coat_tint = ONE;
    const V dl(25, 25, 25), fl(5e5f, 5e5f, 5e5f);
    const float fr = 2e-3f;
    const double d0 = run(diff, V(0.8f, 0, 0.8f), 0, dl, 0, false, false);
    const double d_hg = run(diff, V(0.8f, 0, 0.8f), 0, dl, 2, false, false);
    const double d_hd = run(diff, V(0.8f, 0, 0.8f), 0, dl, 1, false, false);
    failed += line("bdpt veils delta diffuse (hide glossy)", d_hg, 0, d0, d0 > 0.1 && fabs(d_hg - d0) < 1e-5);
    failed += line("bdpt veils delta diffuse (hide diffuse)", d_hd, 0, 0.0, d_hd < 1e-6);
    const double f_hd = run(diff, V(0.8f, 0, 0.8f), fr, fl, 1, false, false);
    failed += line("bdpt veils finite diffuse (hide diffuse)", f_hd, 0, 0.0, f_hd < 1e-6);
    const double m0 = run(met, V(0.15f, 0, 1.0f), 0, dl, 0, false, false);
    const double m_hd = run(met, V(0.15f, 0, 1.0f), 0, dl, 1, false, false);
    const double m_hg = run(met, V(0.4f, 0, 0.9f), fr, fl, 2, false, false);
    failed += line("bdpt veils delta rough metal (hide diffuse)", m_hd, 0, m0, m0 > 0.1 && fabs(m_hd - m0) < 1e-5);
    failed += line("bdpt veils finite rough metal (hide glossy)", m_hg, 0, 0.0, m_hg < 1e-6);
    const double g0 = run(rglass, V(0.0f, 0, -0.8f), 0, dl, 0, false, false);
    const double g_hdg = run(rglass, V(0.0f, 0, -0.8f), 0, dl, 3, false, false);
    const double g_ht = run(rglass, V(0.25f, 0, -0.8f), fr, fl, 4, false, false);
    failed += line("bdpt veils delta rough glass (hide diff+gloss)", g_hdg, 0, g0, g0 > 0.05 && fabs(g_hdg - g0) < 1e-5);
    failed += line("bdpt veils finite rough glass (hide trans)", g_ht, 0, 0.0, g_ht < 1e-6);
    const double c_h = run(cdiff, V(0.4f, 0, 0.9f), fr, fl, 7, false, false);
    failed += line("bdpt veils finite coated (hide all)", c_h, 0, 0.0, c_h < 1e-6);
    const double v0 = run(lambert(ZERO), V(0.4f, 0, 0.8f), 0, dl, 0, false, true);
    const double v_hd = run(lambert(ZERO), V(0.4f, 0, 0.8f), 0, dl, 1, false, true);
    const double v_hv = run(lambert(ZERO), V(0.4f, 0, 0.8f), fr, fl, 8, false, true);
    failed += line("bdpt veils delta volume (hide diffuse)", v_hd, 0, v0, v0 > 0.02 && fabs(v_hd - v0) < 1e-5);
    failed += line("bdpt veils finite volume (hide volume)", v_hv, 0, 0.0, v_hv < 1e-6);
    const double w0 = run(diff, V(1.0f, 0, 0.8f), fr, fl, 0, true, false);
    const double w_hd = run(diff, V(1.0f, 0, 0.8f), fr, fl, 1, true, false);
    failed += line("bdpt veils walked apart (open ctrl)", w0, 0, 0.1, w0 > 0.1);
    failed += line("bdpt veils walked apart (hide diffuse)", w_hd, 0, 0.0, w_hd < 1e-6);
    camera = saved_cam, W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb;
    apart = saved_apart, volumes = saved_vol, veiled_on = saved_veiled, lamp_veiled = saved_lv;
    camera_medium = saved_med;
    return failed;
}
// FK #330: bdptWalked and bdptWalkedSky must evaluate coated single and mixed closures via coatOn under shadowsApart()
static int apartCoat() {
    int failed = 0;
    const Camera saved_cam = camera;
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces, saved_lp = light_paths;
    const bool saved_apart = apart, saved_bp = by_path;
    const float saved_psky = p_sky;
    const auto saved_mats = closure_materials;
    const auto saved_weights = closure_weights;
    W = H = 4, bounces = 1, light_bounces = 0, light_paths = 1;
    camera = {V(0, 0, 0.3f), V(0.05f, 0, 0), V(0, 0.05f, 0), V(0, 0, -1)};
    const Material diff = lambert(ONE);
    Material ctint = lambert(ONE); ctint.coat = 1, ctint.coat_roughness = 0.2f, ctint.coat_ior = 1.5f, ctint.coat_tint = V(0.1f, 0.8f, 0.8f);
    Material cpure = lambert(ZERO); cpure.coat = 1, cpure.coat_roughness = 0.25f, cpure.coat_ior = 2.0f, cpure.coat_tint = ONE;
    struct Case { const char* name; Material m; bool is_sky, is_apart, mixed, world_kind; };
    const Case CASES[] = {
        {"apart coat ctrl apart=0 lamp", ctint, false, false, false, false},
        {"apart coat ctrl uncoated lamp", diff, false, true, false, false},
        {"apart coat tinted lamp", ctint, false, true, false, false},
        {"apart coat pure clearcoat lamp", cpure, false, true, false, false},
        {"apart coat mixed lamp", ctint, false, true, true, false},
        {"apart coat ctrl apart=0 sky", ctint, true, false, false, false},
        {"apart coat tinted sky", ctint, true, true, false, false},
        {"apart coat pure clearcoat sky", cpure, true, true, false, false},
        {"apart coat mixed sky", ctint, true, true, true, false},
        {"apart coat tinted sky worldReadsPath", ctint, true, true, false, true},
    };
    for (const Case& tc : CASES) {
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear(), sun = NONE;
        apart = tc.is_apart, by_path = tc.world_kind, sky_w = sky_h = 0, environment_color = ZERO;
        offsets.push_back(0);
        addQuad(0, V(-1, -1, 0), V(1, -1, 0), V(1, 1, 0), V(-1, 1, 0), tc.m, V(0, 0, 1));
        if (tc.mixed) {
            closure_materials = {tc.m, lambert(V(0.4f, 0.4f, 0.4f))}, closure_weights = {0.5f, 0.5f};
            for (Tri& t : tris) t.closures = 2, t.closure_offset = 0;
        }
        if (tc.is_apart) {
            offsets.push_back(uint32_t(tris.size()));
            addQuad(1, V(8, 8, -9), V(9, 8, -9), V(9, 9, -9), V(8, 9, -9), lambert(ZERO), V(0, 0, 1));
            offsets.push_back(uint32_t(tris.size()));
            addQuad(2, V(8, 8, -8), V(9, 8, -8), V(9, 9, -8), V(8, 9, -8), lambert(ZERO), V(0, 0, 1));
            offsets.push_back(uint32_t(tris.size()));
            // Shadowless occluder (instance 3) above camera: blocks paths, shadow rays pass (T_shadow=1, T_path=0)
            addQuad(3, V(-8, -8, 0.6f), V(8, -8, 0.6f), V(8, 8, 0.6f), V(-8, 8, 0.6f), lambert(ZERO), V(0, 0, -1));
        }
        offsets.push_back(uint32_t(tris.size()));
        for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
        offsets.pop_back();
        if (tc.is_sky) {
            setSky(16, 8, ONE), p_sky = 1;
            buildSkyCdf();
        } else {
            p_sky = 0;
            lamps.push_back({V(0.3f, 0.0f, 1.2f), ZERO, ZERO, 0.1f, 0, V(40, 40, 40)});
        }
        buildLightTree();
        start_center = ZERO, start_extent = 10, start_camera = camera.origin, bundle_dirs.clear();
        const Image pt = render(0, 256), bd = render(1, 256);
        bool ok = true;
        for (int c = 0; c < 3; c++) {
            const double pm = pt.whole[1 + c].mean(), bm = bd.whole[1 + c].mean();
            const double se = hypot(pt.whole[1 + c].se(), bd.whole[1 + c].se());
            if (!(pm > 1e-4) || fabs(bm - pm) > 4.5 * se + 1e-3 * pm) ok = false;
        }
        failed += line(tc.name, bd.whole[1].mean(), hypot(pt.whole[1].se(), bd.whole[1].se()), pt.whole[1].mean(), ok);
    }
    sky_w = sky_h = 0, p_sky = saved_psky, environment_color = ZERO;
    camera = saved_cam, W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb, light_paths = saved_lp;
    apart = saved_apart, by_path = saved_bp, closure_materials = saved_mats, closure_weights = saved_weights;
    return failed;
}
// The emission handed to a renderer's Emission pass is the picture of the box and its lamps with every surface black, by
// both methods
static int heard(uint32_t spp) {
    int failed = 0;
    buildScene('k');
    for (Tri& t : tris) t.m.albedo = ZERO;
    for (int which : {0, 1}) {
        std::fill(light_seen, light_seen + 3, 0.0);
        const Image image = render(which, spp);
        const double pixels = double(image.frames) * W * H;
        for (int c = 0; c < 3; c++) {
            double all = 0;
            for (uint32_t i = 0; i < W * H; i++) all += image.rgb[3 * i + c] / pixels;
            failed += line(which ? "bdpt emission handed on" : "pt emission handed on", light_seen[c] / pixels, 0, all,
                all > 0 && fabs(light_seen[c] / pixels - all) < 1e-4 * all);
        }
    }
    return failed;
}
// Multi-bounce coat transmission under a Light Path world distinguishing reflection (0.5) from transmission (1.0)
static int bouncedWorld() {
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces, saved_lp = light_paths;
    const Camera saved_cam = camera;
    int failed = 0;
    W = H = 4, bounces = 1, light_bounces = 0, light_paths = 1;
    for (const bool leaf : {false, true}) {
        buildScene('a');
        tris.clear(), offsets.clear(), lamps.clear();
        Material m = leaf ? lambert(V(0.5f, 0.5f, 0.5f)) : glass(1.5f);
        if (leaf) m.translucent = V(0.5f, 0.5f, 0.5f);
        else m.dispersion = -1, m.roughness = 0.4f;
        m.coat = 1, m.coat_ior = 2.0f, m.coat_roughness = 0.2f, m.coat_tint = ONE;
        m.coat_normal = unit(V(-0.7f, 0, 0.7141428f));
        addQuad(0, V(-4, -4, 0), V(4, -4, 0), V(4, 4, 0), V(-4, 4, 0), m, V(0, 0, 1));
        boxes = {boundsOf(0, uint32_t(tris.size()))};
        setSky(16, 8, ZERO), p_sky = 1;
        for (uint32_t y = 0; y < sky_h; y++) for (uint32_t x = 0; x < sky_w; x++)
            if (dotv(skyCell(float(x), float(y)), V(0, 0, -1)) > 0.1f) sky_texels[y * sky_w + x] = ONE;
        buildSkyCdf(), buildLightTree();
        camera = Camera{V(0.8f, 0, 0.6f), V(0.2f, 0, -0.25f), V(0, 0.3f, 0), unit(V(-0.8f, 0, -0.6f))};
        start_center = ZERO, start_extent = 10, start_camera = camera.origin, bundle_dirs.clear();
        by_path = false; const double plain = render(1, 64).whole[0].mean();
        by_path = true;  const double kind = render(1, 64).whole[0].mean();
        failed += line(leaf ? "bounced coat translucent world kind" : "bounced coat glass world kind", kind, 0, plain,
            plain > 0 && fabs(kind - plain) < 1e-4 * plain);
    }
    W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb, light_paths = saved_lp, camera = saved_cam;
    return failed;
}
// FK #313: rayLight solves the sheared plane system via triple products (keeping thin valid lights and rejecting
// collinear/zero/non-finite axes with 0 NaNs) and matches triangulated parallelogram MIS in PT and BDPT
static int shearedLights() {
    int failed = 0;
    struct ShapeCase { const char* name; V a, b; bool ellipse; };
    const float c45 = 0.70710678f, s45 = 0.70710678f, c30 = 0.8660254f, s30 = 0.5f;
    const ShapeCase CASES[] = {
        {"rayLight ortho rect", V(1.5f, 0, 0), V(0, 0.7f, 0), false},
        {"rayLight ortho ellipse", V(1.5f, 0, 0), V(0, 0.7f, 0), true},
        {"rayLight sheared 45 rect", V(1, 0, 0), V(c45, s45, 0), false},
        {"rayLight sheared 30 rect", V(1, 0, 0), V(c30, s30, 0), false},
        {"rayLight sheared 45 disk", V(1, 0, 0), V(c45, s45, 0), true},
        {"rayLight sheared 30 disk", V(1, 0, 0), V(c30, s30, 0), true},
        {"rayLight sheared 30 ellipse", V(2, 0, 0), V(0.6f * c30, 0.6f * s30, 0), true},
    };
    for (const ShapeCase& sc : CASES) {
        Light lt = {}; lt.position = ZERO;
        const Vector<float, 4> ar(sc.a.x, sc.a.y, sc.a.z, sc.ellipse ? 1.0f : 0.0f), br(sc.b.x, sc.b.y, sc.b.z, 0.0f);
        const int G = 160;
        const float span = 4.0f, step = 2 * span / G;
        int hits = 0, fp = 0, fn = 0;
        const double ax = sc.a.x, ay = sc.a.y, bx = sc.b.x, by = sc.b.y, det = ax * by - ay * bx;
        for (int iy = 0; iy < G; iy++) for (int ix = 0; ix < G; ix++) {
            const float x = -span + (ix + 0.5f) * step, y = -span + (iy + 0.5f) * step;
            const float t = rayLight(lt, ar, br, Ray{V(x, y, -2.0f), V(0, 0, 1)}, 1e9f, 0.0f);
            const bool hit = t < 1e9f;
            const double u = (x * by - y * bx) / det, v = (ax * y - ay * x) / det;
            const double metric = sc.ellipse ? (u * u + v * v) : fmax(fabs(u), fabs(v));
            hits += hit, fp += hit && metric > 1.0 + 1e-5, fn += !hit && metric < 1.0 - 1e-5;
        }
        const double area_hit = hits * double(step) * step;
        const double area_true = (sc.ellipse ? M_PI : 4.0) * double(lengthv(crossv(sc.a, sc.b)));
        const double ratio = area_hit / area_true;
        failed += line(sc.name, ratio, 0, 1.0, fabs(ratio - 1.0) < 0.02 && fp == 0 && fn == 0);
    }
    {   // Thin valid lights (nonzero cross product where Gram dot(b,b) rounds to 1): must hit at t=2 with finite PDF
        Light lt = {}; lt.position = ZERO;
        int bad = 0;
        for (float eps : {1e-4f, 1e-7f}) for (float e : {0.0f, 1.0f}) {
            const V a(1, 0, 0), b(1, eps, 0);
            const Vector<float, 4> ar(a.x, a.y, a.z, e), br(b.x, b.y, b.z, 0.0f);
            const float t0 = rayLight(lt, ar, br, Ray{V(0, 0, -2), V(0, 0, 1)}, 1e9f, 0.0f);
            const float t1 = rayLight(lt, ar, br, Ray{V(0.5f, 0.5f * eps, -2), V(0, 0, 1)}, 1e9f, 0.0f);
            const float t2 = rayLight(lt, ar, br, Ray{V(1.5f, 1.5f * eps, -2), V(0, 0, 1)}, 1e9f, 0.0f);
            const float pdf = solidAngle(1.0f, scaled(crossv(a, b), e > 0 ? float(2 * M_PI) : 8.0f), V(0, 0, 2));
            bad += !(t0 == 2.0f && t1 == 2.0f && std::isfinite(t2) && t2 >= 1e9f && std::isfinite(pdf) && pdf > 0);
        }
        failed += line("rayLight thin valid lights", double(bad), 0, 0.0, bad == 0);
    }
    {   // Exact collinear, zero-axis, and non-finite axes: must miss cleanly with zero NaNs
        const V DEG[][2] = {{V(1, 0, 0), V(2, 0, 0)}, {V(1, 0, 0), V(-4, 0, 0)}, {V(1, 0, 0), ZERO},
            {V(1, 0, 0), V(NAN, 0, 0)}, {V(1, 0, 0), V(INFINITY, 1, 0)}};
        int bad = 0;
        Light lt = {}; lt.position = ZERO;
        for (const auto& pair : DEG) for (float e : {0.0f, 1.0f}) {
            const float t = rayLight(lt, Vector<float, 4>(pair[0].x, pair[0].y, pair[0].z, e),
                Vector<float, 4>(pair[1].x, pair[1].y, pair[1].z, 0.0f), Ray{V(0, 0, -2), V(0, 0, 1)}, 1e9f, 0.0f);
            bad += !(std::isfinite(t) && t >= 1e9f);
        }
        failed += line("rayLight degenerate axes", double(bad), 0, 0.0, bad == 0);
    }
    if (BDPT_STRATEGY == 0) { // Full-MIS PT + BDPT on 30-deg sheared RECTANGLE lamp vs 2-triangle parallelogram
        const Camera saved_cam = camera;
        const float saved_spread = spread;
        const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces, saved_lp = light_paths, saved_p = paths;
        spread = 1.0f, W = H = 12, bounces = 4, light_bounces = 30, light_paths = 0, paths = 1, sky_w = sky_h = 0, environment_color = ZERO;
        const V lc(0, 1.0f, 0), la(0.8f, 0, 0), lb(0.8f * c30, 0, -0.8f * s30), glow(12, 12, 12);
        // cross(la, lb) = (0, +0.32, 0) -> front (-cross) faces -Y (down toward floor at y = 0)
        for (const bool is_mirror : {false, true}) {
            double m_val[4] = {}, m_se[4] = {};
            for (const int use_lamp : {0, 1}) {
                tris.clear(), offsets.clear(), lamps.clear(), boxes.clear();
                offsets.push_back(0);
                addQuad(0, V(-3, 0, -3), V(3, 0, -3), V(3, 0, 3), V(-3, 0, 3), is_mirror ? metal(ONE, 0.0f) : lambert(ONE), V(0, 1, 0));
                offsets.push_back(uint32_t(tris.size()));
                if (use_lamp) {
                    lamps.push_back({lc, la, lb, 0, 1, glow});
                } else {
                    addQuad(1, lc - la - lb, lc + la - lb, lc + la + lb, lc - la + lb, lambert(ZERO, 12), V(0, -1, 0));
                    offsets.push_back(uint32_t(tris.size()));
                }
                for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
                offsets.pop_back();
                buildLightTree();
                camera = Camera{V(0, 1.0f, 1.0f), V(0.75f, 0, 0), V(0, 0.75f, 0), unit(V(0, -1.0f, -0.5f))};
                start_center = ZERO, start_extent = 6, start_camera = camera.origin, bundle_dirs.clear();
                for (int which : {0, 1}) {
                    const Image im = render(which, 128);
                    m_val[use_lamp * 2 + which] = im.whole[0].mean(), m_se[use_lamp * 2 + which] = im.whole[0].se();
                }
            }
            for (int which : {0, 1}) {
                const double ref = m_val[which], got = m_val[2 + which], se = hypot(m_se[which], m_se[2 + which]);
                char label[64];
                snprintf(label, sizeof label, "sheared 30 rect %s %s vs tri", is_mirror ? "mirror" : "diffuse", which ? "bdpt" : "pt");
                failed += line(label, got, se, ref, ref > 0.1 && fabs(got - ref) < 4 * se + 0.02 * ref);
            }
        }
        spread = saved_spread, W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb, light_paths = saved_lp, paths = saved_p, camera = saved_cam;
    }
    return failed;
}
// FK #317: rough thin-walled glass at IOR 1.0 must match clear IOR 1.0 control and keep PT == BDPT
static int thinIor1() {
    int failed = 0;
    const Camera saved_cam = camera;
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces, saved_lp = light_paths, saved_p = paths;
    W = H = 6, bounces = 4, light_bounces = 4, light_paths = 0, paths = 1, sky_w = sky_h = 0, environment_color = ZERO;
    camera = {V(0, 0.5f, 2.0f), V(0.15f, 0, 0), V(0, 0.15f, 0), unit(V(0, -0.35f, -1.0f))};
    Material floor_m = lambert(V(0.8f, 0.8f, 0.8f)), emit_m = lambert(ZERO, 12.0f);
    double ctrl = 0, ctrl_se = 0;
    for (int k : {0, 1, 2}) {
        Material pane = glass(1.0f, V(0.64f, 0.64f, 0.64f));
        pane.dispersion = -1.0f, pane.roughness = k == 0 ? 0.0f : 0.5f, pane.anisotropy = k == 2 ? 0.8f : 0.0f, pane.tangent = V(1, 0, 0);
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear();
        offsets.push_back(0);
        addQuad(0, V(-1.5f, -1.5f, -0.5f), V(1.5f, -1.5f, -0.5f), V(1.5f, 1.5f, -0.5f), V(-1.5f, 1.5f, -0.5f), floor_m, V(0, 0, 1));
        addQuad(0, V(-1.5f, -1.5f, 0.3f), V(1.5f, -1.5f, 0.3f), V(1.5f, 1.5f, 0.3f), V(-1.5f, 1.5f, 0.3f), pane, V(0, 0, 1));
        offsets.push_back(uint32_t(tris.size()));
        addQuad(1, V(-0.6f, 0.8f, 0.9f), V(0.6f, 0.8f, 0.9f), V(0.6f, 1.5f, 0.9f), V(-0.6f, 1.5f, 0.9f), emit_m, V(0, 0, -1));
        offsets.push_back(uint32_t(tris.size()));
        for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
        offsets.pop_back();
        buildLightTree();
        start_center = ZERO, start_extent = 4, start_camera = camera.origin, bundle_dirs.clear();
        const Image pt = render(0, 128), bd = render(1, 128);
        const double pm = pt.whole[0].mean(), pe = pt.whole[0].se(), bm = bd.whole[0].mean(), be = bd.whole[0].se();
        if (k == 0) ctrl = pm, ctrl_se = pe;
        const double se_pb = hypot(pe, be), se_pc = hypot(pe, ctrl_se);
        const char* tag = k == 0 ? "thin ior=1 clear" : k == 1 ? "thinRound ior=1" : "thinBrushed ior=1";
        failed += line((std::string(tag) + " pt vs bdpt").c_str(), bm, se_pb, pm, pm > 0.05 && fabs(bm - pm) < 4 * se_pb + 0.01);
        if (k > 0) failed += line((std::string(tag) + " pt vs clear").c_str(), pm, se_pc, ctrl, fabs(pm - ctrl) < 4 * se_pc + 0.01);
    }
    camera = saved_cam, W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb, light_paths = saved_lp, paths = saved_p;
    return failed;
}
// FK #316: walk-level reciprocity via bdptTerms/bdptBounced on rotated anisotropic translucent, coated, mixed, and grooved surfaces
static int anisoReciprocity() {
    int failed = 0;
    const auto saved_mats = closure_materials;
    const auto saved_weights = closure_weights;
    const bool saved_relief = relief;
    const V up(0, 0, 1), v_gl(0.4f, 0.4f, 0.8246211f), l_gl(-0.15f, -0.15f, -0.9772410f);
    const V v_ob(0.4949747f, 0.4949747f, 0.7141428f), l_ob(0.2f, 0.2f, -0.9591663f);
    const V v_tr(0.55f, 0.55f, 0.6284903f), l_tr(0.68f, 0.68f, -0.2742262f);
    const V v_gr(0, 0.55f, 0.8351646f), l_gr(0, -0.25f, -0.9682458f), l_gt(0, 0.25f, -0.9682458f), n_gr(0.75f, 0, 0.6614378f);
    auto eval = [&](const Material& mat, V sn, bool grooved, bool mixed, const Material& m1, V va, V lb, float eta2, int N) {
        relief = grooved;
        if (mixed) closure_materials = {mat, m1}, closure_weights = {0.5f, 0.5f};
        double f_sum = 0, r_sum = 0;
        for (int i = 0; i < N; i++) {
            // A groove's macro-surface is half painted wall n and half opposite wall n' = 2(n.g)g - n
            const V n_wall = (grooved && (i & 1)) ? V(-sn.x, -sn.y, sn.z) : sn;
            Surface s = Surface{n_wall, up, 1e-4f, mixed ? m1 : mat, false, uint32_t(i * 747796405u + 1u), 1, false, Medium{ZERO, ZERO}, NONE};
            if (grooved) s.relief_n = up;
            if (mixed) s.closure_offset = 0, s.closure_count = 2;
            auto one = [&](V a, V b) {
                const auto t = bdptTerms_0(&s, scaled(a, -1), b, 0.0f);
                double v = double(t.rows[0].x) + t.rows[1].x + t.rows[2].x;
                if (grooved || mat.coat > 0) v += bdptBounced_0(&s, scaled(a, -1), b, 0.0f, 0.0f, 0u).x;
                if (mat.transmission > 0 && mat.coat == 0) v += bdptOnward_0(&s, scaled(a, -1), b, 0.0f, 0.0f).x;
                return v;
            };
            f_sum += one(va, lb) / (-lb.z * eta2) / N;
            r_sum += one(lb, va) / (va.z) / N;
        }
        return f_sum / fmax(r_sum, 1e-12);
    };
    Material leaf = {V(0.4f), ZERO, 0.3f, 0, 0, 1.5f, ZERO, ONE, 1, V(0.6f), ZERO, 0.5f, 0.8f, 0.125f, V(1, 0, 0)};
    Material c_gl = {ONE, ZERO, 0.5f, 0, 1, 1.5f, ZERO, ONE, 1, ZERO, ZERO, 0.5f, 0.9f, 0.125f, V(1, 0, 0)};
    c_gl.coat = 1, c_gl.coat_roughness = 0.2f, c_gl.coat_ior = 1.3f, c_gl.coat_tint = ONE;
    Material c_th = c_gl; c_th.anisotropy = 0.8f, c_th.dispersion = -1, c_th.coat_ior = 1.5f;
    Material c_lf = leaf; c_lf.coat = 1, c_lf.coat_roughness = 0.2f, c_lf.coat_ior = 1.5f, c_lf.coat_tint = ONE;
    Material bm = metal(ONE, 0.4f); bm.anisotropy = 0.8f, bm.anisotropic_rotation = 0.125f, bm.tangent = V(1, 0, 0);
    Material g_bare = c_gl; g_bare.coat = 0;
    struct Row { const char* name; Material m; V sn; bool gr, mx; Material m1; V va, lb; float eta2; int N; double tol; };
    const Row ROWS[] = {
        {"aniso walk translucent rot=0.125", leaf, up, false, false, bm, v_tr, l_tr, 1.0f, 8192, 0.03},
        {"aniso walk coated thick glass rot=0.125", c_gl, up, false, false, bm, v_gl, l_gl, 2.25f, 16384, 0.04},
        {"aniso walk coated thin glass rot=0.125", c_th, up, false, false, bm, v_ob, l_ob, 1.0f, 16384, 0.04},
        {"aniso walk coated translucent rot=0.125", c_lf, up, false, false, bm, v_tr, l_tr, 1.0f, 16384, 0.03},
        {"aniso walk mixed translucent rot=0.125", leaf, up, false, true, bm, v_tr, l_tr, 1.0f, 8192, 0.03},
        {"aniso walk grooved coated thin rot=0.125", c_th, n_gr, true, false, bm, v_gr, l_gt, 1.0f, 16384, 0.04},
        {"aniso walk grooved thick glass rot=0.125", g_bare, n_gr, true, false, bm, v_gr, l_gr, 2.25f, 16384, 0.04},
    };
    for (const Row& r : ROWS) {
        const double ratio = eval(r.m, r.sn, r.gr, r.mx, r.m1, r.va, r.lb, r.eta2, r.N);
        failed += line(r.name, ratio, 0, 1.0, fabs(ratio - 1.0) <= r.tol);
    }
    closure_materials = saved_mats, closure_weights = saved_weights, relief = saved_relief;
    return failed;
}
// FK #324: bdptLightSample must not add coat or relief bdptBounced terms on hair under point/ball lamps or sky
static int hairBounced() {
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces, saved_lp = light_paths, saved_p = paths;
    const Camera saved_cam = camera;
    const bool saved_hairy = hairy, saved_relief = relief;
    int failed = 0;
    struct HairCase { const char* name; float coat; bool rel; };
    const HairCase CASES[] = {{"coat=0", 0.0f, false}, {"coat=0.25", 0.25f, false}, {"coat=1", 1.0f, false}, {"relief", 0.0f, true}};
    const char* LIGHTS[] = {"point", "ball", "sky"};
    W = H = 4, bounces = 2, light_bounces = 4, light_paths = 0, paths = 1;
    for (const HairCase& hc : CASES) for (int lt = 0; lt < 3; lt++) {
        buildScene('a');
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear();
        hairy = true, relief = hc.rel;
        Material m = lambert(V(0.9f, 0.7f, 0.5f));
        if (hc.coat > 0) m.coat = hc.coat, m.coat_ior = 1.5f, m.coat_roughness = 0.2f, m.coat_tint = ONE;
        addQuad(2, V(-2, -2, 0), V(2, -2, 0), V(2, 2, 0), V(-2, 2, 0), m, V(0, 0, 1));
        if (hc.rel) for (Tri& t : tris) t.na = t.nb = t.nc = unit(V(0.5735764f, 0.0f, 0.8191520f));
        offsets.push_back(uint32_t(tris.size()));
        for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
        offsets.pop_back();
        if (lt == 0) lamps.push_back({V(0.4f, 0.7f, 0.6f), ZERO, ZERO, 0, 0, V(9, 9, 9)});
        else if (lt == 1) lamps.push_back({V(0.4f, 0.7f, 0.6f), ZERO, ZERO, 0.15f, 0, V(90, 90, 90)});
        else { setSky(16, 8, ONE), sky_texels.assign(16 * 8, ONE), p_sky = 1, buildSkyCdf(); }
        buildLightTree();
        camera = Camera{V(0.4f, 0, 1.5f), V(0.15f, 0, 0), V(0, 0.15f, 0), unit(V(-0.4f, 0, -1.5f))};
        start_center = ZERO, start_extent = 6, start_camera = camera.origin, bundle_dirs.clear();
        const uint32_t hair_spp = lt == 2 ? 512u : 128u;
        const Image pt = render(0, hair_spp), bd = render(1, hair_spp);
        const double ref = pt.whole[0].mean(), got = bd.whole[0].mean(), se = hypot(pt.whole[0].se(), bd.whole[0].se());
        char label[64];
        snprintf(label, sizeof label, "hair %s %s", hc.name, LIGHTS[lt]);
        failed += line(label, got, se, ref, ref > 0.01 && fabs(got - ref) < 4 * se + 0.008 * ref);
    }
    W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb, light_paths = saved_lp, paths = saved_p;
    camera = saved_cam, hairy = saved_hairy, relief = saved_relief;
    return failed;
}
// FCPT #424: telephoto camera 4,000 units away viewing uncoated strips at 26.39, 30 and 60 deg must match PT pixel by pixel
static int farCamera() {
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces, saved_lp = light_paths, saved_p = paths;
    const Camera saved_cam = camera;
    const bool saved_single = single;
    const float saved_lift = lift;
    int failed = 0;
    W = 32, H = 11, bounces = 4, light_bounces = 4, light_paths = 0, paths = 1, single = true, lift = -1.0f;
    const float DEGS[] = {26.39f, 30.0f, 60.0f};
    for (const float deg : DEGS) {
        buildScene('a');
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear();
        const Material mat = lambert(V(0.8f, 0.8f, 0.8f));
        for (int s = 0; s < 24; s++) {
            const float x0 = -12.0f + s, x1 = x0 + 1.0f;
            addQuad(uint32_t(s), V(x0, -0.5f, 0), V(x1, -0.5f, 0), V(x1, 0.5f, 0), V(x0, 0.5f, 0), mat, V(0, 0, 1));
        }
        offsets.push_back(uint32_t(tris.size()));
        for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
        offsets.pop_back();
        setSky(16, 8, ONE), sky_texels.assign(16 * 8, ONE), p_sky = 1, buildSkyCdf();
        buildLightTree();
        const float dist = 4000.0f, rad = deg * PI_F / 180.0f;
        const V fwd(0, -sinf(rad), -cosf(rad)), right(1, 0, 0), up = crossv(right, fwd);
        camera = Camera{scaled(fwd, -dist), scaled(right, 0.45f / dist), scaled(up, 0.45f * cosf(rad) / dist), fwd};
        start_center = scaled(sceneBox()[0] + sceneBox()[1], 0.5f), start_extent = HookScene_sceneExtent_0();
        start_camera = camera.origin, bundle_dirs.clear();
        const Image pt = render(0, 128), bd = render(1, 128);
        int blk = 0, dbl = 0, off30 = 0;
        for (uint32_t i = 0; i < W * H; i++) {
            const double a = pt.pixel[i].mean(), b = bd.pixel[i].mean();
            const double r = a > 1e-9 ? b / a : 1.0;
            blk += r < 0.2, dbl += r > 1.5, off30 += fabs(r - 1.0) > 0.3;
        }
        const double ref = pt.whole[0].mean(), got = bd.whole[0].mean(), se = hypot(pt.whole[0].se(), bd.whole[0].se());
        char label[64];
        snprintf(label, sizeof label, "far4000 %.2fdeg b=%d d=%d o=%d", deg, blk, dbl, off30);
        failed += line(label, got, se, ref, blk == 0 && dbl == 0 && off30 == 0 && fabs(got - ref) < 4 * se + 0.005 * ref);
    }
    W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb, light_paths = saved_lp, paths = saved_p;
    camera = saved_cam, single = saved_single, lift = saved_lift;
    return failed;
}
// FK #326 + #335: rough coat over sharp base lobes (metal, aniso metal, glossy dielectric, thin/thick/dispersive glass,
// glossy toon, principled diffuse+gloss) and controls must match PT and BDPT with bounded SE and positive radiance
static int coatRoughness() {
    int failed = 0;
    const Camera saved_cam = camera;
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces, saved_lp = light_paths, saved_p = paths;
    const bool saved_disp = dispersion_on;
    W = H = 8, bounces = 6, light_bounces = 6, light_paths = 0, paths = 1, sky_w = sky_h = 0, environment_color = ZERO;
    camera = {V(0, -0.85f, 0.95f), V(1, 0, 0), V(0, 0, 1), V(0, 1, 0)};
    const Material wall = lambert(V(0.75f, 0.75f, 0.75f));
    auto rc = [](Material m, float cr) { m.coat = 1, m.coat_ior = 1.5f, m.coat_roughness = cr, m.coat_tint = ONE; return m; };
    Material m_met = rc(metal(V(0.75f, 0.75f, 0.75f), 0.005f), 0.2f);
    Material m_aniso = rc(metal(V(0.75f, 0.75f, 0.75f), 0.01f), 0.2f); m_aniso.anisotropy = 0.8f, m_aniso.tangent = V(1, 0, 0);
    Material m_diel = rc(lambert(ZERO), 0.2f); m_diel.ior = 2.5f, m_diel.roughness = 0.005f, m_diel.specular_level = 1.0f;
    Material m_tglass = rc(glass(1.5f, V(0.75f, 0.75f, 0.75f)), 0.2f); m_tglass.roughness = 0.02f, m_tglass.dispersion = -1.0f;
    Material m_toon0 = rc(wall, 0.1f); m_toon0.toon = V(-1.0f, 0.0f, 0.0f);
    Material m_toon1 = rc(wall, 0.2f); m_toon1.toon = V(-1.0f, -0.01f, 0.0f);
    Material c_smooth = rc(metal(V(0.75f, 0.75f, 0.75f), 0.005f), 0.0f);
    Material c_mirror = rc(metal(V(0.75f, 0.75f, 0.75f), 0.0f), 0.2f);
    Material c_thick = rc(glass(1.5f, V(0.75f, 0.75f, 0.75f)), 0.2f); c_thick.roughness = 0.02f;
    Material c_rough = rc(metal(V(0.75f, 0.75f, 0.75f), 0.3f), 0.3f);
    struct Case { const char* name; Material m; bool pane; };
    const Case CASES[] = {
        {"rc metal(0.005) c=0.2", m_met, false}, {"rc anisoMetal(0.01,0.8) c=0.2", m_aniso, false},
        {"rc glossyDiel(0.005) c=0.2", m_diel, false}, {"rc thinGlass(0.02) c=0.2", m_tglass, true},
        {"rc toonGloss(0) c=0.1", m_toon0, false}, {"rc toonGloss(0.01) c=0.2", m_toon1, false},
        {"ctrl smoothCoat metal(0.005)", c_smooth, false}, {"ctrl exactMirror(0) c=0.2", c_mirror, false},
        {"ctrl thickGlass(0.02) c=0.2", c_thick, true}, {"ctrl roughMetal(0.3) c=0.3", c_rough, false},
    };
    const float lamp_r_box = 0.22f, rad = 18.0f / (PI_F * lamp_r_box * lamp_r_box);
    for (const Case& tc : CASES) {
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear();
        offsets.push_back(0);
        addQuad(0, V(-1, -1, 0), V(-1, 1, 0), V(-1, 1, 2), V(-1, -1, 2), wall, V(1, 0, 0));
        addQuad(0, V(1, -1, 0), V(1, -1, 2), V(1, 1, 2), V(1, 1, 0), wall, V(-1, 0, 0));
        addQuad(0, V(-1, -1, 0), V(1, -1, 0), V(1, -1, 2), V(-1, -1, 2), wall, V(0, 1, 0));
        addQuad(0, V(-1, -1, 0), V(1, -1, 0), V(1, 1, 0), V(-1, 1, 0), wall, V(0, 0, 1));
        addQuad(0, V(-1, -1, 2), V(-1, 1, 2), V(1, 1, 2), V(1, -1, 2), wall, V(0, 0, -1));
        addQuad(0, V(-1, 1, 0), V(1, 1, 0), V(1, 1, 2), V(-1, 1, 2), tc.pane ? wall : tc.m, V(0, -1, 0));
        if (tc.pane) addQuad(0, V(-0.9f, 0.2f, 0.1f), V(0.9f, 0.2f, 0.1f), V(0.9f, 0.2f, 1.9f), V(-0.9f, 0.2f, 1.9f), tc.m, V(0, -1, 0));
        offsets.push_back(uint32_t(tris.size()));
        boxes.push_back(boundsOf(0, uint32_t(tris.size())));
        offsets.pop_back();
        lamps.push_back({V(0.35f, 0.15f, 1.55f), ZERO, ZERO, lamp_r_box, 0, V(rad, rad, rad)});
        buildLightTree();
        start_center = V(0, 0, 1), start_extent = 3, start_camera = camera.origin, bundle_dirs.clear();
        const Image pt = render(0, 512), bd = render(1, 512);
        const double pm = pt.whole[0].mean(), pe = pt.whole[0].se(), bm = bd.whole[0].mean(), be = bd.whole[0].se();
        const double se = hypot(pe, be), z = (bm - pm) / fmax(se, 1e-12);
        const bool ok = pm > 0.5 && fabs(bm - pm) < 3.5 * se + 0.01 * pm && be < 4.0 * pe + 0.15;
        char label[96];
        snprintf(label, sizeof label, "%s (z=%+.2f)", tc.name, z);
        failed += line(label, bm, se, pm, ok);
    }
    // FK #335: open area-light geometry exposes (r/cr)^4 starvation, fireflies, and dispersive negative radiance
    W = H = 4, bounces = 8, light_bounces = 8;
    camera = {V(0, 0, 2.0f), V(0.02f, 0, 0), V(0, 0.02f, 0), V(0, 0, -1)};
    Material o_m005 = rc(metal(ONE, 0.005f), 0.4f), o_m02 = rc(metal(ONE, 0.02f), 0.4f), o_m4 = rc(metal(ONE, 0.4f), 0.4f);
    Material o_thin = rc(glass(1.5f, ONE), 0.4f); o_thin.roughness = 0.02f, o_thin.dispersion = -1.0f;
    Material o_g133 = rc(glass(1.33f, ONE), 0.3f); o_g133.roughness = 0.02f;
    Material o_g177 = rc(glass(1.77f, ONE), 0.3f); o_g177.roughness = 0.02f;
    Material o_disp = rc(glass(1.5f, ONE), 0.3f); o_disp.roughness = 0.05f, o_disp.dispersion = 0.2f;
    Material o_prin = rc(lambert(V(0.6f, 0.6f, 0.6f)), 0.4f); o_prin.ior = 1.5f, o_prin.roughness = 0.005f, o_prin.specular_level = 1.0f;
    struct OpenCase { const char* name; Material m; bool trans; bool disp; };
    const OpenCase OPEN[] = {
        {"rc335 metal(0.005) c=0.4", o_m005, false, false}, {"rc335 metal(0.02) c=0.4", o_m02, false, false},
        {"rc335 thinGlass(0.02) c=0.4", o_thin, true, false}, {"rc335 thick(1.33,0.02) c=0.3", o_g133, true, false},
        {"rc335 thick(1.77,0.02) c=0.3", o_g177, true, false}, {"rc335 disp(0.05,0.2) c=0.3", o_disp, true, true},
        {"rc335 principled(0.005) c=0.4", o_prin, false, false}, {"rc335 ctrl metal(0.4) c=0.4", o_m4, false, false},
    };
    const Material emit = lambert(ZERO, 30.0f);
    for (const OpenCase& tc : OPEN) {
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear();
        dispersion_on = tc.disp;
        offsets.push_back(0);
        const bool thin = tc.m.dispersion < 0.0f;
        addQuad(0, V(-1, -1, 0), V(1, -1, 0), V(1, 1, 0), V(-1, 1, 0), tc.m, V(0, 0, 1));
        if (tc.trans && !thin) addQuad(0, V(-1, -1, -0.4f), V(-1, 1, -0.4f), V(1, 1, -0.4f), V(1, -1, -0.4f), tc.m, V(0, 0, -1));
        offsets.push_back(uint32_t(tris.size()));
        boxes.push_back(boundsOf(0, uint32_t(tris.size())));
        const uint32_t t0 = uint32_t(tris.size());
        if (tc.trans) addQuad(1, V(-0.6f, -0.6f, -2.0f), V(0.6f, -0.6f, -2.0f), V(0.6f, 0.6f, -2.0f), V(-0.6f, 0.6f, -2.0f), emit, V(0, 0, 1));
        else addQuad(1, V(-0.6f, -0.6f, 3.5f), V(-0.6f, 0.6f, 3.5f), V(0.6f, 0.6f, 3.5f), V(0.6f, -0.6f, 3.5f), emit, V(0, 0, -1));
        boxes.push_back(boundsOf(t0, uint32_t(tris.size())));
        buildLightTree();
        start_center = V(0, 0, 0), start_extent = 5, start_camera = camera.origin, bundle_dirs.clear();
        const Image pt = render(0, 1024), bd = render(1, 1024);
        bool ok = true;
        double worst_z = 0, pm0 = pt.whole[0].mean(), bm0 = bd.whole[0].mean(), se0 = hypot(pt.whole[0].se(), bd.whole[0].se());
        for (int c = 0; c < (tc.disp ? 3 : 1); c++) {
            const double pm = pt.whole[c].mean(), pe = pt.whole[c].se(), bm = bd.whole[c].mean(), be = bd.whole[c].se();
            const double se = hypot(pe, be), z = (bm - pm) / fmax(se, 1e-12);
            if (fabs(z) > fabs(worst_z)) worst_z = z;
            ok = ok && pm > 0.1 && bm > 0.0 && fabs(bm - pm) < 3.5 * se + 0.01 * pm && be < 3.0 * pe + 0.05;
        }
        char label[96];
        snprintf(label, sizeof label, "%s (z=%+.2f)", tc.name, worst_z);
        failed += line(label, bm0, se0, pm0, ok);
    }
    dispersion_on = saved_disp;
    camera = saved_cam, W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb, light_paths = saved_lp, paths = saved_p;
    return failed;
}
// FCPT #418 Option A: exact delta point/spot lamps (r == 0) in PT and BDPT (light subpaths, MIS, sharp shadow,
// fog/glass/rough metal/mirror, and r > 0 finite sphere control)
static int bdptDeltaLamp() {
    int failed = 0;
    const Camera saved_cam = camera;
    const uint32_t saved_w = W, saved_h = H, saved_b = bounces, saved_lb = light_bounces, saved_lp = light_paths, saved_p = paths;
    const uint32_t saved_sw = sky_w, saved_sh = sky_h, saved_sun = sun;
    const float saved_psky = p_sky, saved_psun = p_sun;
    const V saved_env = environment_color;
    const bool saved_vol = volumes;
    const Medium saved_med = camera_medium;
    W = H = 16, bounces = 6, light_bounces = 6, light_paths = 0, paths = 1, sky_w = sky_h = 0, p_sky = p_sun = 0, environment_color = ZERO;
    const Material wall = lambert(V(0.75f, 0.75f, 0.75f)), red = lambert(V(0.75f, 0.15f, 0.15f)), blue = lambert(V(0.15f, 0.25f, 0.75f));
    const Material rmet = metal(V(0.85f, 0.85f, 0.85f), 0.25f), mir = metal(V(0.9f, 0.9f, 0.9f), 0.0f);
    Material rglass = glass(1.5f); rglass.roughness = 0.35f;
    auto buildBox = [&](bool with_objs, bool with_fog, Lamp lamp) {
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear(), sun = NONE;
        volumes = with_fog;
        camera_medium = with_fog ? Medium{V(0.15f, 0.15f, 0.15f), V(0.25f, 0.25f, 0.25f), 0.2f} : Medium{ZERO, ZERO};
        offsets.push_back(0);
        addQuad(0, V(-1, -1, 0), V(-1, 1, 0), V(-1, 1, 2), V(-1, -1, 2), red, V(1, 0, 0));
        addQuad(0, V(1, -1, 0), V(1, -1, 2), V(1, 1, 2), V(1, 1, 0), blue, V(-1, 0, 0));
        addQuad(0, V(-1, -1, 0), V(1, -1, 0), V(1, -1, 2), V(-1, -1, 2), wall, V(0, 1, 0));
        addQuad(0, V(-1, -1, 0), V(1, -1, 0), V(1, 1, 0), V(-1, 1, 0), wall, V(0, 0, 1));
        addQuad(0, V(-1, -1, 2), V(-1, 1, 2), V(1, 1, 2), V(1, -1, 2), wall, V(0, 0, -1));
        addQuad(0, V(-1, 1, 0), V(1, 1, 0), V(1, 1, 2), V(-1, 1, 2), with_objs && lamp.r > 0 ? mir : wall, V(0, -1, 0));
        if (with_objs) {
            offsets.push_back(uint32_t(tris.size()));
            addBox(1, V(-0.45f, 0.0f, 0.35f), V(0.28f, 0.28f, 0.35f), 0.3f, rmet);
            offsets.push_back(uint32_t(tris.size()));
            addBox(2, V(0.45f, 0.0f, 0.35f), V(0.28f, 0.28f, 0.35f), -0.3f, rglass);
        }
        if (with_fog) {
            const uint32_t fi = uint32_t(offsets.size()), f0 = uint32_t(tris.size());
            addBox(fi, V(0, 0, 1), V(2, 2, 2), 0, glass(1.0f));
            for (uint32_t i = f0; i < tris.size(); i++) tris[i].encloses = true, tris[i].volume = camera_medium;
        }
        offsets.push_back(uint32_t(tris.size()));
        for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
        offsets.pop_back();
        lamps.push_back(lamp);
        buildLightTree();
        camera = {V(0, -0.92f, 1.0f), V(1, 0, 0), V(0, 0, 1), V(0, 1, 0)};
        start_center = V(0, 0, 1), start_extent = 3, start_camera = camera.origin, bundle_dirs.clear();
        lamp_off = lamp_starts = lamp_behind = 0;
    };
    struct Case { const char* name; bool objs; bool fog; Lamp lamp; };
    const float spot30 = cosf(30.0f * PI_F / 180.0f);
    const Case CASES[] = {
        {"delta point diffuse", false, false, {V(0.2f, 0.1f, 1.6f), ZERO, ZERO, 0, 0, V(18, 15, 12)}},
        {"finite r=0.05 diffuse", false, false, {V(0.2f, 0.1f, 1.6f), ZERO, ZERO, 0.05f, 0, scaled(V(18, 15, 12), 1 / (PI_F * 0.05f * 0.05f))}},
        {"delta spot diffuse", false, false, {V(0.0f, 0.1f, 1.7f), ZERO, ZERO, 0, 0, V(30, 24, 18), unit(V(0.2f, 0.1f, -1)), spot30}},
        {"finite r=0.05 spot diffuse", false, false, {V(0.0f, 0.1f, 1.7f), ZERO, ZERO, 0.05f, 0, scaled(V(30, 24, 18), 1 / (PI_F * 0.05f * 0.05f)), unit(V(0.2f, 0.1f, -1)), spot30}},
        {"delta point fog+glass+metal", true, true, {V(0.15f, -0.55f, 1.85f), ZERO, ZERO, 0, 0, V(18, 15, 12)}},
        {"delta spot fog+glass+metal", true, true, {V(0.0f, -0.1f, 1.7f), ZERO, ZERO, 0, 0, V(30, 24, 18), unit(V(0.1f, 0.2f, -1)), spot30}},
        {"finite r=0.15 control (visible)", true, false, {V(0.0f, 0.2f, 1.3f), ZERO, ZERO, 0.15f, 0, scaled(V(18, 15, 12), 1 / (PI_F * 0.15f * 0.15f))}},
    };
    double prev_mse = 0;
    for (size_t ci = 0; ci < std::size(CASES); ci++) {
        const Case& tc = CASES[ci];
        buildBox(tc.objs, tc.fog, tc.lamp);
        const uint32_t nspp = BDPT_STRATEGY == 3 ? 512u : 128u;
        if (BDPT_STRATEGY == 3 && (tc.objs || tc.lamp.r > 0)) continue;
        const Image pt = render(0, nspp), bd = render(1, nspp);
        const double pm = pt.whole[0].mean(), pe = pt.whole[0].se(), bm = bd.whole[0].mean(), be = bd.whole[0].se();
        const double se = hypot(pe, be), z = (bm - pm) / fmax(se, 1e-12);
        double pt_mse = 0, bd_mse = 0;
        for (uint32_t i = 0; i < W * H; i++) pt_mse += pt.pixel[i].se() * pt.pixel[i].se(), bd_mse += bd.pixel[i].se() * bd.pixel[i].se();
        // Compare delta MSE against matching finite r=0.05 sphere MSE (not >2x worse) and PT unbiasedness
        const double mse_ratio = bd_mse / fmax(pt_mse, 1e-12);
        const double vs_finite = (ci == 1 || ci == 3) ? prev_mse / fmax(bd_mse, 1e-12) : 0.0;
        if (ci == 0 || ci == 2) prev_mse = bd_mse;
        const bool ok = pm > 0.05 && std::isfinite(bm) && fabs(bm - pm) < 4.0 * se + 0.015 * pm
            && (BDPT_STRATEGY == 3 || (ci != 1 && ci != 3) || vs_finite < 1.8)
            && lamp_starts > 0 && lamp_off == 0 && lamp_behind == 0;
        char label[128];
        snprintf(label, sizeof label, "%s (z=%+.2f pixMseR=%.2f d/f=%.2f starts=%ld off=%ld beh=%ld)",
            tc.name, z, mse_ratio, vs_finite, lamp_starts, lamp_off, lamp_behind);
        failed += line(label, bm, se, pm, ok);
    }
    if (BDPT_STRATEGY == 0) {
    // Sharp shadow edge in BDPT: floor z=0, knife-edge blocker at z=1 covering x>=0, delta lamp at (0,0,2)
    tris.clear(), offsets.clear(), lamps.clear(), boxes.clear(), sun = NONE, volumes = false, camera_medium = {ZERO, ZERO};
    W = H = 8, bounces = 1, light_bounces = 1;
    offsets.push_back(0);
    addQuad(0, V(-2, -2, 0), V(2, -2, 0), V(2, 2, 0), V(-2, 2, 0), wall, V(0, 0, 1));
    addQuad(0, V(0, -2, 1), V(2, -2, 1), V(2, 2, 1), V(0, 2, 1), lambert(ZERO), V(0, 0, 1));
    offsets.push_back(uint32_t(tris.size()));
    boxes.push_back(boundsOf(0, uint32_t(tris.size())));
    offsets.pop_back();
    lamps.push_back({V(0, 0, 2), ZERO, ZERO, 0, 0, V(16, 16, 16)});
    buildLightTree();
    camera = {V(0, 0, 0.5f), V(0.04f, 0, 0), V(0, 0.04f, 0), V(0, 0, -1)};
    start_center = V(0, 0, 1), start_extent = 4, start_camera = camera.origin, bundle_dirs.clear();
    lamp_off = lamp_starts = lamp_behind = 0;
    const Image spt = render(0, 64), sbd = render(1, 64);
    double lit_pt = 0, lit_bd = 0, shd_pt = 0, shd_bd = 0;
    for (uint32_t y = 0; y < H; y++) for (uint32_t x = 0; x < W; x++) {
        const double p = spt.pixel[y * W + x].mean(), b = sbd.pixel[y * W + x].mean();
        if (x < W / 2) lit_pt += p, lit_bd += b;
        else shd_pt += p, shd_bd += b;
    }
    lit_pt /= (W * H / 2), lit_bd /= (W * H / 2);
    const bool sh_ok = lit_pt > 0.5 && fabs(lit_bd - lit_pt) < 0.05 * lit_pt && shd_pt == 0 && shd_bd == 0
        && lamp_starts > 0 && lamp_off == 0;
    failed += line("delta point sharp edge PT vs BDPT", lit_bd, 0, lit_pt, sh_ok);
    // Analytic mirror caustic: vertical perfect mirror at y=1 equals virtual mirrored delta lamp at (0,1.3,0.7)
    auto buildMir = [&](bool with_mirror) {
        tris.clear(), offsets.clear(), lamps.clear(), boxes.clear(), sun = NONE, volumes = false, camera_medium = {ZERO, ZERO};
        W = H = 16, bounces = 2, light_bounces = 2;
        offsets.push_back(0);
        addQuad(0, V(-2, -2, 0), V(2, -2, 0), V(2, 1, 0), V(-2, 1, 0), wall, V(0, 0, 1));
        if (with_mirror) addQuad(0, V(-4, 1, 0), V(4, 1, 0), V(4, 1, 4), V(-4, 1, 4), metal(ONE, 0.0f), V(0, -1, 0));
        offsets.push_back(uint32_t(tris.size()));
        boxes.push_back(boundsOf(0, uint32_t(tris.size())));
        offsets.pop_back();
        lamps.push_back({V(0, 0.7f, 0.7f), ZERO, ZERO, 0, 0, V(16, 16, 16)});
        if (!with_mirror) lamps.push_back({V(0, 1.3f, 0.7f), ZERO, ZERO, 0, 0, V(16, 16, 16)});
        buildLightTree();
        camera = {V(0, 0, 1.0f), V(0.9f, 0, 0), V(0, 0.9f, 0), V(0, 0, -1)};
        start_center = V(0, 0, 1), start_extent = 5, start_camera = camera.origin, bundle_dirs.clear();
        lamp_off = lamp_starts = lamp_behind = 0;
    };
    buildMir(true);
    const Image mpt = render(0, 32), mbd = render(1, 256);
    buildMir(false);
    const Image mref = render(0, 32);
    const double mb = mbd.whole[0].mean(), mr = mref.whole[0].mean(), mse = hypot(mbd.whole[0].se(), mref.whole[0].se());
    const double mz = (mb - mr) / fmax(mse, 1e-12);
    char mlabel[128];
    snprintf(mlabel, sizeof mlabel, "delta point mirror caustic (z=%+.2f pt=%.3f)", mz, mpt.whole[0].mean());
    failed += line(mlabel, mb, mse, mr, mb > 1.15 * mpt.whole[0].mean() && fabs(mb - mr) < 4.0 * mse);
    }
    camera = saved_cam, W = saved_w, H = saved_h, bounces = saved_b, light_bounces = saved_lb, light_paths = saved_lp, paths = saved_p;
    sky_w = saved_sw, sky_h = saved_sh, sun = saved_sun, p_sky = saved_psky, p_sun = saved_psun, environment_color = saved_env;
    volumes = saved_vol, camera_medium = saved_med;
    return failed;
}
int main(int argc, char** argv) {
    std::string scenes = "abcde", mode = "compare", out = "../.agent/bdpt-images", rows = "all";
    uint32_t spp = 256;
    for (int i = 1; i < argc; i++) {
        const std::string arg = argv[i];
        const size_t eq = arg.find('=');
        const std::string key = arg.substr(0, eq), value = eq == std::string::npos ? "" : arg.substr(eq + 1);
        if (key == "scene") scenes = value == "all" ? "abcdefghijklmnopqrstuvwxyz012345689ABCDEFGHIJKLMNOPQRSTUVWXYZ+^_~{}%&=@:-" : value;
        else if (key == "apart") parts_apart = atoi(value.c_str());
        else if (key == "spp") spp = uint32_t(atoi(value.c_str()));
        else if (key == "mode") mode = value;
        else if (key == "size") W = H = uint32_t(atoi(value.c_str()));
        else if (key == "lightpaths") light_paths = uint32_t(atoi(value.c_str()));
        else if (key == "wide") wide = float(atof(value.c_str()));
        else if (key == "spread") spread = float(atof(value.c_str()));
        else if (key == "radius") lamp_r = float(atof(value.c_str()));
        else if (key == "wh") W = uint32_t(atoi(value.c_str())), H = uint32_t(atoi(value.c_str() + value.find('x') + 1));
        else if (key == "cam") camera = value == "blender" ? BLEND_CAMERA : BOX_CAMERA;
        else if (key == "at") at = float(atof(value.c_str()));
        else if (key == "paths") paths = std::max(1, atoi(value.c_str()));
        else if (key == "bounces") bounces = uint32_t(atoi(value.c_str()));
        else if (key == "lightbounces") light_bounces = uint32_t(atoi(value.c_str()));
        else if (key == "out") out = value;
        else if (key == "rows") rows = value;
        else { printf("usage: %s [scene=abc..r|all] [spp=N] [mode=compare|pt|bdpt|ref|trace] [size=N] [paths=N] "
            "[bounces=N] [rows=all|default] [wh=WxH] [cam=box|blender] [lightpaths=N] "
            "[lightbounces=N] [at=X] [wide=X] [spread=X] [out=DIR]\n", argv[0]); return 1; }
    }
    camera.origin = camera.origin + V(at, at, at);
    if (!out.empty()) mkdir(out.c_str(), 0755);
    closure_materials = {lambert(V(0.7f, 0.1f, 0.1f)), metal(V(0.9f, 0.9f, 0.9f), 0.3f), glass(1.45f), glass(1.0f),
        lambert(V(0.7f, 0.5f, 0.3f)), glass(1.0f, V(0.6f, 0.85f, 0.75f)), metal(V(0.9f, 0.9f, 0.9f), 0.6f)};
    closure_weights = {0.5f, 0.5f, 0.2f, 0.8f, 0.4f, 0.27f, 0.33f};
    fkClosureMaterial = mixMaterial, fkClosureWeight = mixWeight;
    int failed = ranks() + densities() + smsCoat() + (BDPT_STRATEGY == 0 ? mixedDispersion() + thinIor1() + anisoReciprocity() + bdptVeils() + apartCoat() + coatRoughness() : 0) + (BDPT_STRATEGY == 0 || BDPT_STRATEGY == 3 ? bdptDeltaLamp() : 0) + shearedLights() + (mode == "compare" && BDPT_STRATEGY == 0 ? heard(spp) + bouncedWorld() + hairBounced() + farCamera() : 0);
    const Camera asked_camera = camera;
    double brace_pt = NAN, brace_pt_se = 0, brace_bd = NAN, brace_bd_se = 0;
    for (const char scene : scenes) {
        if ((scene < 'a' || scene > 'z') && strchr("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ+^_~{}%&=@:-,", scene) == nullptr) {
            printf("no scene %c  FAILED\n", scene), failed++;
            continue;
        }
        camera = asked_camera;
        buildScene(scene), stopped = 0;
        start_center = scaled(sceneBox()[0] + sceneBox()[1], 0.5f), start_extent = HookScene_sceneExtent_0();
        start_camera = camera.origin, bundle_dirs.clear();
        lamp_off = lamp_starts = lamp_behind = tri_off = tri_starts = far_starts = far_off = far_unparallel = 0;
        printf("scene %c: %zu triangles, %zu lamps, %zu light tree nodes, %s, %u bounces\n", scene, tris.size(),
            lamps.size(), nodes.size(), sky_w ? "mapped sky" : "black world", bounces);
        // The media scenes' rows: Cycles' volume bounces 0 and 1, 3 transparent passes, besides no limits; Blender's
        // default limits by kind and a tight one (diffuse 1, glossy 2) on scenes of several kinds
        std::vector<std::pair<std::string, uint32_t>> limits = {{"", 0x1F7DF7DFu}};
        if ((scene == 'p' || scene == 'q') && rows == "all")
            limits.push_back({" v0", 0x1F7DF7DFu & ~(0x1Fu << 18)}),
                limits.push_back({" v1", (0x1F7DF7DFu & ~(0x1Fu << 18)) | 1u << 18}),
                limits.push_back({" t3", (0x1F7DF7DFu & ~(0x1Fu << 24)) | 3u << 24});
        // Scenes o's, u's and C's panes under 1 and 2 transparent passes
        if ((scene == 'o' || scene == 'u' || scene == 'C' || scene == 'T') && rows == "all")
            limits.push_back({" t1", (0x1F7DF7DFu & ~(0x1Fu << 24)) | 1u << 24}),
                limits.push_back({" t2", (0x1F7DF7DFu & ~(0x1Fu << 24)) | 2u << 24});
        // Blender's default limits by kind: diffuse 4, glossy 4, transmission 12, volume 0, transparent 8
        if (std::string("abcmnpsv").find(scene) != std::string::npos && rows == "all")
            limits.push_back({" bl", 4u | 4u << 6 | 12u << 12 | 0u << 18 | 8u << 24}),
                limits.push_back({" d1", 1u | 2u << 6 | 31u << 12 | 31u << 18 | 31u << 24});
        // The light's own limit of bounces
        if (limited) for (const char* tag : {" l0", " l1", " l3"}) limits.push_back({tag, 0x1F7DF7DFu});
        // Scenes a's emitting triangles, j's sky, k's lamps, l's sun and 6's spots lit by 3 bundles of light subpaths per sample,
        // the camera paths of the other tiles pairing with none: 3 of 9 tiles at the default size
        if (std::string("ajkl6").find(scene) != std::string::npos && rows == "all") limits.push_back({" b3", 0x1F7DF7DFu});
        // Light subpaths of at most 1 bounce on scenes a, c's glass, k's lamps and l's sun, the camera's strategies
        // weighing the longer ones nothing; not by t = 1 alone, which they leave without the longer paths
        if (BDPT_STRATEGY != 3 && std::string("ackl").find(scene) != std::string::npos && rows == "all") limits.push_back({" L1", 0x1F7DF7DFu});
        const uint32_t asked = light_paths, most = light_bounces;
        for (const auto& [tag, kinds] : limits) {
            row = tag, fkBounceLimits = kinds, limit = limited && !tag.empty() ? atoi(tag.c_str() + 2) : NONE;
            light_paths = tag == " b3" ? 3u * 64u : asked;
            light_bounces = tag == " L1" ? 1u : most;
            if (!tag.empty()) printf("scene %c%s: fkBounceLimits 0x%08X\n", scene, tag.c_str(), kinds);
            std::string stem = out + "/" + scene + tag + "-";
            std::replace(stem.begin(), stem.end(), ' ', '-');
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
                printf("trace %c%s: %d of %u samples differ\n", scene, row.c_str(), differ, spp * W * H);
                continue;
            }
            if (mode == "ref") {
                // The reference against both: "bdpt vs pt" lines read "pt vs ref" and "bdpt vs ref"
                const Image ref = render(2, spp);
                failed += report("ref", scene, ref);
                if (!out.empty()) writePFM(stem + "ref.pfm", ref);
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
                failed += report(BDPT_NAME, scene, bd);
                if (mode == "bdpt") ascii(bd);
                // Light paths alone, of which a wide scene's even starts brought the box one in thousands
                if (BDPT_STRATEGY == 3 && wide > 1) failed += line("light paths' error in a wide scene", bd.whole[0].se(), 0,
                    NAN, bd.whole[0].se() < 0.1 * bd.whole[0].mean());
                if (!out.empty()) writePFM(stem + "bdpt.pfm", bd), writePFM(stem + "bdpt-splat.pfm", bd, true);
            }
            if (scene == 'A') {
                // Only light paths bring a sun so small through glass. The wall is lit alike all over by its irradiance, PI sin^2 L cos,
                // past the pane, (1 - F) / (1 + F) of it by Fresnel's F at each face: 0.7 of that over PI
                const double sine = sin(0.01 * M_PI / 180), c = 1 / sqrt(1.29), t = sqrt(1 - (1 - c * c) / 2.25),
                    rs = (c - 1.5 * t) / (c + 1.5 * t), rp = (t - 1.5 * c) / (t + 1.5 * c), F = (rs * rs + rp * rp) / 2,
                    truth = 0.7 * 1e8 * sine * sine * c * (1 - F) / (1 + F);
                if (bd.frames) {
                    const double mean = bd.whole[0].mean(), error = bd.whole[0].se();
                    failed += line("bdpt A of its closed form", mean, error, truth, fabs(mean - truth) < 0.01 * truth + 3 * error);
                }
            }
            if (scene == 'O' || scene == 'V') {
                // Each lamp a camera's ray meets shines once, as lamps block nothing, and V's once more by the mirror
                double truth = 0;
                for (int i = 0; i < 1000000; i++) {
                    const V d = unit(scaled(camera.x, (i % 1000 + 0.5f) / 500 - 1) + scaled(camera.y, (i / 1000 + 0.5f) / 500 - 1)
                        + camera.z);
                    double from[3] = {camera.origin.x, camera.origin.y, camera.origin.z}, dir[3] = {d.x, d.y, d.z};
                    for (const Lamp& l : lamps) if (hitLamp(l, from, dir) > 0) truth += l.L.x / 1e6;
                    const double wall = (-3 - from[2]) / dir[2];
                    for (int k = 0; k < 3; k++) from[k] += wall * dir[k];
                    dir[2] = -dir[2];
                    if (scene == 'V') for (const Lamp& l : lamps) if (hitLamp(l, from, dir) > 0) truth += l.L.x / 1e6;
                }
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt, each lamp once" : "bdpt, each lamp once", mean, error, truth,
                        fabs(mean - truth) < 0.002 * truth + 3 * error);
                }
            }
            if (scene == 'D' || scene == 'E') {
                // Straight light by the sky's samples alone, as the pane stops a path's own rays: whole, as without the pane
                covered = false, buildScene(scene);
                const Image open = render(0, spp);
                covered = true, buildScene(scene);
                const double truth = open.whole[0].mean();
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = hypot(image->whole[0].se(), open.whole[0].se());
                    failed += line(image == &pt ? "pt through its pane" : "bdpt through its pane", mean, error, truth,
                        fabs(mean - truth) < 0.01 * truth + 3 * error);
                }
            }
            if (scene == 'L') {
                // Its image integrated by its geometry alone: the sphere's light on a point PI L r^2 cos / d^2, the
                // rectangle's and the square's over their points, floor and walls lighting each other by form factors
                const double truth = 0.5473;
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt L of its geometry" : "bdpt L of its geometry", mean, error, truth,
                        fabs(mean - truth) < 0.005 * truth + 3 * error);
                }
            }
            if (scene == '&') {
                Ray probe = {V(0.1f, 0.9f, 0.0f), V(0, -1, 0)};
                Hit none = {}; none.instance_index = NONE;
                U2 fill = U2(NONE, NONE);
                Medium sm = bdptStartMedium_0(&probe, &none, false, &fill);
                failed += line("bdptStartMedium enclosing volume-alone", double(fill.y), 0, 1.0, fill.y == 1);
                failed += line("bdptStartMedium inner ordinary extinction", sm.extinction.x, 0, 0.3,
                    fabsf(sm.extinction.x - 0.3f) < 1e-5f);
                // Nested ordinary volumes inside the volume-alone: must keep innermost ordinary and still find volume-alone
                const uint32_t m0 = uint32_t(tris.size());
                addBox(uint32_t(offsets.size()), V(0, 0.39f, 0), V(0.75f, 0.59f, 0.75f), 0, glass(1.0f));
                for (uint32_t i = m0; i < tris.size(); i++)
                    tris[i].encloses = true, tris[i].fills = 2, tris[i].volume = Medium{V(1, 1, 1), V(5, 5, 5), 0};
                for (Tri& t : tris) if (t.instance == 2) t.fills = 0;
                offsets.push_back(uint32_t(tris.size()));
                boxes.clear();
                for (size_t i = 0; i + 1 < offsets.size(); i++) boxes.push_back(boundsOf(offsets[i], offsets[i + 1]));
                offsets.pop_back();
                fill = U2(NONE, NONE);
                sm = bdptStartMedium_0(&probe, &none, false, &fill);
                failed += line("bdptStartMedium nested ordinary key", double(fill.x), 0, 0.0, fill.x == 0);
                failed += line("bdptStartMedium nested ordinary extinction", sm.extinction.x, 0, 0.3,
                    fabsf(sm.extinction.x - 0.3f) < 1e-5f);
                failed += line("bdptStartMedium nested enclosing volume-alone", double(fill.y), 0, 1.0, fill.y == 1);
            }
            if (scene == 'Q') {
                // The plate's light by the lamp's points, each way's fog by its integral but in the body, from z = 2 to 2.5
                const auto passed = [](double z, double cosine) {
                    return exp(-0.05 * (25 - (4 - z) * (4 - z) - (4 - 2.25)) / cosine);
                };
                double truth = 0;
                for (int i = 0; i < 40000; i++) {
                    const double x = 1.71 * ((i % 200 + 0.5) / 100 - 1), y = 1.71 * ((i / 200 + 0.5) / 100 - 1),
                        seen = 4.5 / sqrt(x * x + y * y + 4.5 * 4.5);
                    for (int k = 0; k < 16; k++) {
                        const double u = x - 0.1 * (k % 4 - 1.5), v = y - 0.1 * (k / 4 - 1.5), d2 = u * u + v * v + 4.9 * 4.9,
                            c = 4.9 / sqrt(d2);
                        truth += 0.7 / M_PI * 4000 * 0.16 * c * c / d2 * passed(3.9, c) * passed(3.5, seen) / 16 / 40000;
                    }
                }
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt Q of its geometry" : "bdpt Q of its geometry", mean, error, truth,
                        fabs(mean - truth) < 0.005 * truth + 3 * error);
                }
            }
            if (scene == 'Z') {
                // The lamp fills a cone about its centre at distance d, sin^2 = 1 / (d^2 + 1):
                // L = 0.7 / PI * 10 * PI * sin^2 * 2 / d
                double truth = 0;
                for (int i = 0; i < 40000; i++) {
                    const double x = 1.2 * ((i % 200 + 0.5) / 100 - 1), y = 1.2 * ((i / 200 + 0.5) / 100 - 1),
                        d2 = x * x + y * y + 4;
                    truth += 7 / (d2 + 1) * 2 / sqrt(d2) / 40000;
                }
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt Z of its geometry" : "bdpt Z of its geometry", mean, error, truth,
                        fabs(mean - truth) < 0.005 * truth + 3 * error);
                }
            }
            if (scene == '=') {
                // Soft lamp of radius r in absorbing fog (sigma_t = 1): disk facing p crosses L = sqrt(d^2 + rho^2),
                // L_out = (0.7 / PI) * (2 PI L_e d int_d^sqrt(d^2 + r^2) exp(-L) / L^3 dL) * exp(-d_cam)
                double truth = 0;
                const double r2 = double(lamp_r) * lamp_r;
                for (int i = 0; i < 10000; i++) {
                    const double x = 0.64 * ((i % 100 + 0.5) / 50 - 1), y = 0.64 * ((i / 100 + 0.5) / 50 - 1),
                        d2 = x * x + y * y + 1, d = sqrt(d2), d_cam = sqrt(x * x + y * y + 0.64),
                        L1 = sqrt(d2 + r2), dL = (L1 - d) / 64;
                    double integral = 0;
                    for (int k = 0; k < 64; k++) {
                        const double L = d + (k + 0.5) * dL;
                        integral += exp(-L) / (L * L * L) * dL;
                    }
                    truth += 1.4 / r2 * d * exp(-d_cam) * integral / 10000;
                }
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt = of its Beer-Lambert" : "bdpt = of its Beer-Lambert", mean,
                        error, truth, fabs(mean - truth) < 0.002 * truth + 3 * error);
                }
            }
            if (scene == 'S' || scene == 'R') {
                // Parting leaves each colour that of the same glass parting none: S's panes by so little; R's ball but for
                // what it reflects itself by its index at each wavelength, as a black ball behind it tells; all by the same
                // random numbers, but for the path tracer's past a diffuse bounce, which draw a wavelength more
                const auto again = [&](int kernel, bool parts, bool black) {
                    dispersion_on = parts;
                    for (Tri& t : tris) {
                        t.m.dispersion = parts && t.instance == 0 ? 0.1f : 0;
                        if (scene == 'R' && t.instance == 1) t.m.absorption = black ? ZERO : V(0.9f, 0.6f, 0.14f);
                    }
                    return render(kernel, spp);
                };
                for (const int kernel : {0, 1}) {
                    const Image& image = kernel ? bd : pt;
                    if (!image.frames) continue;
                    const Image whole = again(kernel, false, false);
                    const Image more = scene == 'R' ? again(kernel, true, true) : whole;
                    const Image less = scene == 'R' ? again(kernel, false, true) : whole;
                    for (int c = 1; c < 4; c++) {
                        const double mean = image.whole[c].mean(), error = image.whole[c].se(),
                            due = whole.whole[c].mean() + more.whole[c].mean() - less.whole[c].mean();
                        failed += line(kernel ? "bdpt as glass parting none" : "pt as glass parting none", mean, error, due,
                            fabs(mean - due) < 0.015 * due + 3 * error);
                    }
                }
            }
            if (scene == 'Y') {
                // The plate's 0.7 of a rectangle of radiance 8 and edge 0.4, 2 over it, by 8 cos^2 / d^2 / PI over it and
                // the 0.304 wide view
                double truth = 0;
                for (int i = 0; i < 160000; i++) {
                    const double x = 0.4 * ((i % 20 + 0.5) / 20 - 0.5) - 0.304 * ((i / 400 % 20 + 0.5) / 20 - 0.5),
                        z = 0.4 * ((i / 20 % 20 + 0.5) / 20 - 0.5) - 0.304 * ((i / 8000 + 0.5) / 20 - 0.5),
                        d2 = x * x + z * z + 4;
                    truth += 0.7 * 8 * 0.16 / M_PI * 4 / (d2 * d2) / 160000;
                }
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt Y of its geometry" : "bdpt Y of its geometry", mean, error, truth,
                        fabs(mean - truth) < 0.005 * truth + 3 * error);
                }
                failed += line("Y's shadow rays stopped", double(stopped), 0, NAN, stopped == 0);
            }
            if (scene == 'F') {
                // Of a sky of 1 the pane passes sqrt(0.5) down to the sheet and as much of its 0.8 back up
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt F of its light" : "bdpt F of its light", mean, error, 0.4,
                        fabs(mean - 0.4) < 0.0005 + 3 * error);
                }
            }
            if (scene == 'P') {
                // The square fills the plate's sky but for a 1e-4th; a shadow ray stopped met the square it goes to
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt P of its geometry" : "bdpt P of its geometry", mean, error, 0.7,
                        fabs(mean - 0.7) < 0.0035 + 3 * error);
                }
                failed += line("P's shadow rays stopped", double(stopped), 0, NAN, stopped == 0);
            }
            if (scene == '3') {
                // Its wall lit alike all over, by the lamp's 121 * 0.3^2 / 3.3^2 = 1 and its inside's own radiance: of
                // the 0.7 scattered 0.7 stays in and 0.3 leaves, of the rest sqrt(0.7) crosses, by its tint
                const double inside = 0.49 / (1 - 0.49), truth = 0.21 * (1 + inside) + 0.3 * sqrt(0.7) * inside;
                for (const Image* image : {&pt, &bd}) if (image->frames) {
                    const double mean = image->whole[0].mean(), error = image->whole[0].se();
                    failed += line(image == &pt ? "pt 3 of its closed form" : "bdpt 3 of its closed form", mean, error,
                        truth, fabs(mean - truth) < 0.01 * truth + 3 * error);
                }
            }
            if (scene == 'K' && mode == "compare") {
                // Rare bright paths leave its pixels' errors too small, and one wrong factor makes the image's too large to
                // tell: no sample far above the lamp's radiance of 15, and the image's mean
                failed += line("bdpt K largest sample", bd.most, 0, NAN, bd.most < 150);
                const double error = hypot(pt.whole[0].se(), bd.whole[0].se());
                failed += line("bdpt vs pt K", bd.whole[0].mean(), error, pt.whole[0].mean(),
                    fabs(bd.whole[0].mean() - pt.whole[0].mean()) < 4 * error);
                continue;
            }
            // Its lamp's light by its light samples, not by rays that happen to meet it: no dots, which a mean hides
            if (scene == '4' && mode == "compare")
                failed += line("bdpt 4 largest sample", bd.most, 0, pt.most, bd.most < 4 * pt.most);
            // A's image is known, and the path tracer never finds it
            if (mode == "compare" && scene != 'A')
                failed += strchr(STORED, scene) ? compareStored(scene, pt, bd) : compare(scene, pt, bd);
            if ((scene == '^' || scene == '_') && mode == "compare" && W == 24 && H == 24 && row.empty() && bounces == 8) {
                // Floor band under the coplanar fog box matches the sunk-5mm reference (~0.291); unfixed coplanar
                // handling shifts PT/BDPT by 11-17% (0.258 / 0.242 or 0.325)
                double pb = 0, bb = 0, pe = 0, be = 0;
                int n = 0;
                for (uint32_t y = 20; y <= 23; y++) for (uint32_t x = 6; x <= 14; x++, n++) {
                    const uint32_t p = y * W + x;
                    pb += pt.pixel[p].mean(); bb += bd.pixel[p].mean();
                    pe += pt.pixel[p].se() * pt.pixel[p].se(); be += bd.pixel[p].se() * bd.pixel[p].se();
                }
                const double pm = pb / n, bm = bb / n, pse = sqrt(pe) / n, bse = sqrt(be) / n, due = 0.2903;
                failed += line(scene == '^' ? "pt ^ coplanar floor band" : "pt _ coplanar floor band", pm, pse, due,
                    fabs(pm - due) < 0.015 + 4 * pse);
                failed += line(scene == '^' ? "bdpt ^ coplanar floor band" : "bdpt _ coplanar floor band", bm, bse, due,
                    fabs(bm - due) < 0.015 + 4 * bse);
            }
            if (scene == '{' && mode == "compare" && row.empty()) {
                brace_pt = pt.whole[0].mean(), brace_pt_se = pt.whole[0].se();
                brace_bd = bd.whole[0].mean(), brace_bd_se = bd.whole[0].se();
            }
            if (scene == '}' && mode == "compare" && row.empty()) {
                if (std::isfinite(brace_pt)) {
                    const double pe = hypot(pt.whole[0].se(), brace_pt_se), be = hypot(bd.whole[0].se(), brace_bd_se);
                    failed += line("pt } vs { coplanar hit order", pt.whole[0].mean(), pe, brace_pt,
                        fabs(pt.whole[0].mean() - brace_pt) < 4 * pe);
                    failed += line("bdpt } vs { coplanar hit order", bd.whole[0].mean(), be, brace_bd,
                        fabs(bd.whole[0].mean() - brace_bd) < 4 * be);
                }
                U2 fill = U2(NONE, NONE);
                Ray probe_ray = {V(0.1f, 0.2f, 0.0f), V(0, 0, 1)};
                Hit none_h = {V2(0, 0), NONE, 0, 0, 0};
                const Medium sm = bdptStartMedium_0(&probe_ray, &none_h, false, &fill);
                failed += line("bdptStartMedium coplanar ping-pong", sm.extinction.x, 0, 2.0,
                    fabs(sm.extinction.x - 2.0) < 1e-4);
            }
        }
        row = "", fkBounceLimits = 0x1F7DF7DFu, light_paths = asked, light_bounces = most;
        // Scene k's rectangle and ellipse lamps, every scene's emissive triangles and scenes j's and l's sky and sun
        // start light subpaths wherever BDPT ran, but for s = 0 alone, which traces none
        const bool glowing = std::any_of(tris.begin(), tris.end(), [](const Tri& t) { return dotv(t.m.emissive, ONE) > 0; });
        const bool unstarted = mode != "pt" && mode != "trace" && BDPT_STRATEGY != 1 && (scene == 'k' && !lamp_starts || glowing && !tri_starts
            || (scene == 'j' || scene == 'l') && !far_starts);
        const bool bad = lamp_off || lamp_behind || tri_off || far_off || far_unparallel || unstarted;
        printf("scene %c emitters: %ld light subpaths started on lamps, %ld leaving a lamp's back or outside a spot's cone, "
            "%ld points off their lamp; %ld started on emissive triangles, %ld points off their triangle; %ld from the sky "
            "and sun, %ld off the scene's box, %ld not parallel to their bundle%s\n", scene, lamp_starts, lamp_behind,
            lamp_off, tri_starts, tri_off, far_starts, far_off, far_unparallel, bad ? "  FAILED" : "");
        failed += bad;
    }
    return failed;
}
