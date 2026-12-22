// cases NAME[,NAME..] SECONDS_OFF SECONDS_ON PROCS: each case's mean with SMS off and on, from the same vertex
#include "walk_gen.cpp"
#include <unistd.h>
#include <sys/wait.h>
#include <sys/mman.h>
#include <functional>
#include <map>
using P2 = Vector<float, 2>;
static V cam, aim;
static void sheet(int nx, int ny, float x0, float x1, float y0, float y1, std::function<float(float, float)> hz, std::function<P2(float, float)> grad, bool clear = true) {
    if (clear) mesh.clear(), mesh_lo = V(1e9f, 1e9f, 1e9f), mesh_hi = V(-1e9f, -1e9f, -1e9f);
    auto vtx = [&](int ix, int iy, V& p, V& n) {
        const float x = x0 + (x1 - x0) * ix / nx, y = y0 + (y1 - y0) * iy / ny;
        p = V(x, y, hz(x, y)); auto g = grad(x, y); n = normv(V(-g.x, -g.y, 1.0f));
        for (int a = 0; a < 3; a++) mesh_lo[a] = fminf(mesh_lo[a], p[a] - 1e-4f), mesh_hi[a] = fmaxf(mesh_hi[a], p[a] + 1e-4f);
    };
    for (int iy = 0; iy < ny; iy++) for (int ix = 0; ix < nx; ix++) {
        V p00, n00, p10, n10, p01, n01, p11, n11;
        vtx(ix, iy, p00, n00), vtx(ix + 1, iy, p10, n10), vtx(ix, iy + 1, p01, n01), vtx(ix + 1, iy + 1, p11, n11);
        mesh.push_back({{p00, p10, p11}, {n00, n10, n11}}), mesh.push_back({{p00, p11, p01}, {n00, n11, n01}});
    }
}
static void ball(V c, float r, int nt, int np, bool clear = true) {
    if (clear) mesh.clear(), mesh_lo = V(1e9f, 1e9f, 1e9f), mesh_hi = V(-1e9f, -1e9f, -1e9f);
    auto at = [&](int it, int ip) { const float t = 3.14159265f * it / nt, q = 6.2831853f * ip / np; return V(sinf(t) * cosf(q), sinf(t) * sinf(q), cosf(t)); };
    auto tri = [&](V a, V b, V d) {
        mesh.push_back({{c + scaled(a, r), c + scaled(b, r), c + scaled(d, r)}, {a, b, d}});
        for (const V& u : {a, b, d}) for (int k = 0; k < 3; k++)
            mesh_lo[k] = fminf(mesh_lo[k], c[k] + r * u[k] - 1e-4f), mesh_hi[k] = fmaxf(mesh_hi[k], c[k] + r * u[k] + 1e-4f);
    };
    for (int it = 0; it < nt; it++) for (int ip = 0; ip < np; ip++) {
        if (it > 0) tri(at(it, ip), at(it + 1, ip), at(it, ip + 1));
        if (it < nt - 1) tri(at(it, ip + 1), at(it + 1, ip), at(it + 1, ip + 1));
    }
}
static P2 flat(float, float) { return P2(0, 0); }
static void lens() { sheet(10, 10, -1.5f, 1.5f, -1.5f, 1.5f, [](float x, float y) { return 1.0f - 0.12f * (x * x + y * y); }, [](float x, float y) { return P2(-0.24f * x, -0.24f * y); }); }
static void pane() { sheet(3, 3, -3, 3, -3, 3, [](float, float) { return 1.0f; }, flat); }
static void slab(bool clear = true, float z = 1) {
    sheet(3, 3, -3, 3, -3, 3, [z](float, float) { return z + 0.2f; }, flat, clear); const size_t n = mesh.size();
    sheet(3, 3, -3, 3, -3, 3, [z](float, float) { return z; }, flat, false);
    for (size_t i = n; i < mesh.size(); i++) { std::swap(mesh[i].p[1], mesh[i].p[2]); for (V& m : mesh[i].n) m = V(0, 0, -1); }
}
static void wavy() { sheet(32, 4, -1.5f, 1.5f, -1.0f, 1.0f, [](float x, float) { return 1.0f + 0.10f * cosf(8.0f * x); }, [](float x, float) { return P2(-0.80f * sinf(8.0f * x), 0.0f); }); }
static void lampAt(V p, float r, float glow = 5, bool soft = false) { lamp_sampled = slot_leaf = true, lamp_soft = soft, LAMP = p, lamp_radius = r, lamp_glow = glow; }
static void base() {
    const Medium none = {ZERO, ZERO};
    bounces = 8, sky = 0, cdf = false, sun = false, sun_rad = 0, camera_fog = none, world = none, mesh_encloses = false, mesh_vol = none;
    lamp_sampled = lamp_soft = slot_leaf = false, lamp_radius = 0, mesh_cover = 1, tri_lamp = false;
    scene = {{V(0, 0, -100), 100, false, lambert(0.8f, 0), 1, false, none}}; mesh_mat = dielectric(1.5f);
    cam = V(0.1f, 0.05f, 0.5f), aim = V(0, 0, -1);
}
static void sunOn() { cdf = true, sun_w = 16, sun_h = 8, sun_col = 4, sun_row = 0, sun_rad = 5; }
static std::map<std::string, std::function<void()>> CASES = {
    {"pane", [] { pane(), lampAt(V(0, 0, 4), 1); }},
    {"lens", [] { lens(), lampAt(V(0, 0, 4), 1); }},
    {"wavy", [] { wavy(), lampAt(V(0, 0, 4), 1); }},
    {"slab", [] { slab(), lampAt(V(0, 0, 4), 1); }},
    {"slabs", [] { slab(), slab(false, 2), lampAt(V(0, 0, 5), 1.5f); }},
    {"slabs3", [] { slab(), slab(false, 1.5f), slab(false, 2), lampAt(V(0, 0, 5), 1.5f); }},
    {"ball", [] { ball(V(0, 0, 1), 0.5f, 24, 48), lampAt(V(0, 0, 4), 1); cam = V(2, 0, 0.2f), aim = normv(V(0.1f, 0, 0) - cam); }},
    {"ballcoarse", [] { ball(V(0, 0, 1), 0.5f, 8, 12), lampAt(V(0, 0, 4), 1); cam = V(2, 0, 0.2f), aim = normv(V(0.1f, 0, 0) - cam); }},
    {"ballside", [] { ball(V(0, 0, 1), 0.5f, 24, 48), lampAt(V(1.5f, 0, 4), 1); cam = V(2, 0, 0.2f), aim = normv(V(-0.6f, 0, 0) - cam); }},
    {"balls", [] { ball(V(0, 0, 1), 0.5f, 16, 32), ball(V(0, 0, 2.2f), 0.5f, 16, 32, false), lampAt(V(0, 0, 5), 1.5f); cam = V(2, 0, 0.2f), aim = normv(V(0.1f, 0, 0) - cam); }},
    {"mirror", [] { sheet(8, 8, -1, 1, -1, 1, [](float x, float) { return 1 + 0.1f * x * x; }, [](float x, float) { return P2(0.2f * x, 0); });
        mesh_mat = Material{ONE, ZERO, 0, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO}; for (Tri& t : mesh) for (V& p : t.p) p.z += 0; lampAt(V(2, 0, 0.6f), 0.4f); }},
    {"rough1", [] { lens(), lampAt(V(0, 0, 4), 1); mesh_mat.roughness = 0.1f; }},
    {"rough3", [] { lens(), lampAt(V(0, 0, 4), 1); mesh_mat.roughness = 0.3f; }},
    {"rough5", [] { pane(), lampAt(V(0, 0, 4), 1); mesh_mat.roughness = 0.5f; }},
    {"roughslab", [] { slab(), lampAt(V(0, 0, 4), 1); mesh_mat.roughness = 0.3f; }},
    {"roughball", [] { ball(V(0, 0, 1), 0.5f, 16, 32), lampAt(V(0, 0, 4), 1); mesh_mat.roughness = 0.2f; cam = V(2, 0, 0.2f), aim = normv(V(0.1f, 0, 0) - cam); }},
    {"roughmirror", [] { sheet(8, 8, -1, 1, -1, 1, [](float x, float) { return 1 + 0.1f * x * x; }, [](float x, float) { return P2(0.2f * x, 0); });
        mesh_mat = Material{ONE, ZERO, 0.3f, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO}; lampAt(V(2, 0, 0.6f), 0.4f); }},
    {"skylens", [] { lens(), sunOn(); }},
    {"skypane", [] { pane(), sunOn(); }},
    {"skyfull", [] { lens(), cdf = true, sky = 1; }},
    {"skyrough", [] { lens(), cdf = true, sky = 1, mesh_mat.roughness = 0.3f; }},
    {"skyball", [] { ball(V(0, 0, 1), 0.5f, 16, 32), cdf = true, sky = 1; cam = V(2, 0, 0.2f), aim = normv(V(0.1f, 0, 0) - cam); }},
    {"soft", [] { lens(), lampAt(V(0, 0, 4), 1, 5, true); }},
    {"tri", [] { lens(), lampAt(V(0, 0, 4), 0); tri_lamp = true, tri_p[0] = V(-1.5f, -1, 4), tri_p[1] = V(0, 1.5f, 4), tri_p[2] = V(1.5f, -1, 4); }},
    {"cover", [] { lens(), lampAt(V(0, 0, 4), 1); mesh_cover = 0.5f; }},
    {"coverslab", [] { slab(), lampAt(V(0, 0, 4), 1); mesh_cover = 0.5f; }},
    {"last1", [] { lens(), lampAt(V(0, 0, 4), 1); bounces = 1; }},
    {"last2", [] { slab(), lampAt(V(0, 0, 4), 1); bounces = 2; }},
    {"last2ball", [] { ball(V(0, 0, 1), 0.5f, 24, 48), lampAt(V(0, 0, 4), 1), bounces = 2; cam = V(2, 0, 0.2f), aim = normv(V(0.1f, 0, 0) - cam); }},
    {"disp", [] { lens(), lampAt(V(0, 0, 4), 1); mesh_mat.dispersion = 0.05f; }},
    {"dispslab", [] { slab(), lampAt(V(0, 0, 4), 1); mesh_mat.dispersion = 0.05f; }},
    {"glossy", [] { lens(), lampAt(V(0, 0, 4), 1); scene[0].material = Material{scaled(ONE, 0.8f), ZERO, 0.3f, 1, 0, 1.5f, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO}; }},
    {"plastic", [] { lens(), lampAt(V(0, 0, 4), 1); scene[0].material.ior = 1.5f, scene[0].material.roughness = 0.4f; }},
    {"plastic05", [] { lens(), lampAt(V(0, 0, 4), 1); scene[0].material.ior = 1.5f, scene[0].material.roughness = 0.05f; }},
    // Second bounce by the floor: a white ball beside the lens; SMS there by its chance q
    {"chance", [] { lens(), lampAt(V(0, 0, 4), 1); for (Shape& s : scene) s.material = lambert(0.3f, 0);
        scene.push_back({V(0.9f, 0, 0.3f), 0.3f, false, lambert(0.3f, 0), 1, false, {ZERO, ZERO}}); cam = V(0.2f, 0, 0.5f); }},
    {"room", [] { ball(V(0, 0, 1), 0.5f, 16, 32), lampAt(V(0, 0, 3), 0.5f);
        scene = {{ZERO, 5, true, lambert(0.6f, 0), 1, false, {ZERO, ZERO}}, {V(0, 0, -100), 100, false, lambert(0.6f, 0), 1, false, {ZERO, ZERO}}};
        cam = V(2, 0, 0.2f), aim = normv(V(0.1f, 0, 0) - cam); }},
};
struct Sums { double n, y, y2, top; };
static Sums run(uint32_t first, double seconds) {
    const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, aim}, true, 1e30f, true, NO_HIT, true);
    const Domain dom = {cam, cam + scaled(aim, h.distance), h};
    Sums s = {0, 0, 0, 0}; const clock_t end = clock() + clock_t(seconds * CLOCKS_PER_SEC);
    for (uint32_t k = first; clock() < end;) for (int j = 0; j < 256; j++, k++) {
        Reservoir path = {}; path.seed = hash(3 * k + 101);
        Selection sel = {}; sel.random_state = hash(3 * k + 103), sel.sums = true;
        walk_hook(dom, path, false, 1, &sel);
        const double y = (double(sel.color.x) + sel.color.y + sel.color.z) / 3;
        s.n++, s.y += y, s.y2 += y * y, s.top = fmax(s.top, y);
    }
    return s;
}
int main(int argc, char** argv) {
    const double t[2] = {atof(argv[2]), atof(argv[3])}; const int procs = atoi(argv[4]);
    Sums* out = (Sums*)mmap(0, 64 * sizeof(Sums), PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    std::string names = argv[1]; if (names == "all") { names = ""; for (auto& c : CASES) names += c.first + ","; }
    printf("%-11s %10s %9s %8s | %10s %9s %8s | %8s %7s %6s  top off, on (share of the mean)\n", "case", "off", "+-", "paths", "on", "+-", "paths", "on/off-1", "+-", "z");
    for (size_t i = 0; i < names.size();) {
        const size_t j = std::min(names.find(',', i), names.size()); const std::string name = names.substr(i, j - i); i = j + 1;
        if (!CASES.count(name)) { printf("no case %s\n", name.c_str()); continue; }
        base(), CASES[name](), treeMake(); double m[2], se[2], n[2], top[2];
        for (int on = 0; on < 2; on++) {
            manifold_on = on; fflush(stdout);
            for (int p = 0; p < procs; p++) if (!fork()) { out[p] = run(uint32_t(p + on * procs) * (1u << 27), t[on]); _exit(0); }
            for (int p = 0; p < procs; p++) wait(0);
            Sums s = {0, 0, 0, 0}; for (int p = 0; p < procs; p++) s.n += out[p].n, s.y += out[p].y, s.y2 += out[p].y2, s.top = fmax(s.top, out[p].top);
            n[on] = s.n, m[on] = s.y / s.n, se[on] = sqrt(fmax(s.y2 / s.n - m[on] * m[on], 0) / s.n), top[on] = s.top / s.y;
        }
        const double d = m[1] - m[0], sd = sqrt(se[0] * se[0] + se[1] * se[1]);
        printf("%-11s %10.6f %9.6f %8.2g | %10.6f %9.6f %8.2g | %+7.3f%% %6.3f%% %6.2f  %.4f%% %.4f%%\n", name.c_str(), m[0], se[0], n[0], m[1], se[1], n[1],
            100 * d / m[0], 100 * sd / m[0], d / sd, 100 * top[0], 100 * top[1]);
    }
}
