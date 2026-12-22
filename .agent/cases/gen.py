# tests/walk.cpp with its main renamed, a tree over the mesh, a lamp one may move, the mesh's coverage, a triangle lamp
import re, sys
s = open('tests/walk.cpp').read()
def sub(a, b, n=1):
    global s
    assert s.count(a) >= 1, a
    s = s.replace(a, b) if n == 0 else s.replace(a, b, n)
sub('#include "pathtracer.cpp"', '#include PATHTRACER')
sub('int main() {', 'int walk_main() {')
sub('static const V LAMP(3, 0, 0);', 'static V LAMP(3, 0, 0);\nstatic bool tri_lamp = false; static V tri_p[3]; static const uint32_t TRI_INST = 2000u;\nstatic float mesh_cover = 1;\n#include "tree.h"')
sub('if (tmin <= tmax) for (uint32_t i = 0; i < mesh.size(); i++) {',
    'uint32_t cand[8192]; const int nc = tmin <= tmax ? treeCandidates(ray.origin, ray.unit_direction, hit.distance, cand) : 0;\n        for (int ci = 0; ci < nc; ci++) { const uint32_t i = cand[ci];')
sub('    if (!mesh.empty()) {\n        float tmin = near', '    if (tri_lamp) { const V e1 = tri_p[1] - tri_p[0], e2 = tri_p[2] - tri_p[0], h = crossv(ray.unit_direction, e2); const float det = dotv(e1, h);\n'
    '        if (fabsf(det) > 1e-12f && left.instance_index != TRI_INST) { const V s = ray.origin - tri_p[0]; const float u = dotv(s, h) / det; const V q = crossv(s, e1);\n'
    '            const float v = dotv(ray.unit_direction, q) / det, t = dotv(e2, q) / det;\n'
    '            if (u >= 0 && v >= 0 && u + v <= 1 && t > near && t < hit.distance) hit = {Vector<float, 2>(u, v), TRI_INST, 0, 0, t}; } }\n'
    '    if (!mesh.empty()) {\n        float tmin = near')
sub('    if (hit.instance_index == MESH_INST) {\n        const Tri& tr', '    if (hit.instance_index == TRI_INST) { const V n = normv(crossv(tri_p[1] - tri_p[0], tri_p[2] - tri_p[0]));\n'
    '        return Surface{n, n, 1e-4f, lambert(0, lamp_glow), false, state, 1.0f, false, mesh_vol, 0xFFFFFFFFu}; }\n    if (hit.instance_index == MESH_INST) {\n        const Tri& tr')
sub('mesh_lift, mesh_mat, false, state, 1.0f,', 'mesh_lift, mesh_mat, false, state, mesh_cover,')
sub('Surface HookScene_lightSurfaceAt_0(Hit hit, V point, uint32_t state, V, uint32_t, float) {\n    if (lamp_sampled) {', 'Surface HookScene_lightSurfaceAt_0(Hit hit, V point, uint32_t state, V, uint32_t, float) {\n    if (lamp_sampled && !tri_lamp) {')
sub('Vector<uint32_t, 4>(sun || lamp_sampled ? 2 : 1, 0, 0, lamp_soft ? 3 : 0);', 'tri_lamp ? Vector<uint32_t, 4>(1, TRI_INST, 0, 0) : Vector<uint32_t, 4>(sun || lamp_sampled ? 2 : 1, 0, 0, lamp_soft ? 3 : 0);')
sub('uint32_t HookScene_lightSlot_0(Hit) { return 0; }', 'uint32_t HookScene_lightSlot_0(Hit h) { return tri_lamp && h.instance_index != TRI_INST ? 0xFFFFFFFFu : 0; }')
sub('return inst == MESH_INST ? triMat(mesh[tri].p)', 'return inst == TRI_INST ? triMat(tri_p) : inst == MESH_INST ? triMat(mesh[tri].p)')
sub('        if (hit.instance_index == MESH_INST) return ZERO;\n        const Shape& s = scene[hit.instance_index];\n        const Material& m = s.material;\n',
    '        if (hit.instance_index == TRI_INST) return ZERO;\n        if (hit.instance_index == MESH_INST) { if (mesh_cover >= 1) return ZERO; share *= 1 - mesh_cover; along += hit.distance, ray.origin = ray.origin + scaled(ray.unit_direction, hit.distance); continue; }\n        const Shape& s = scene[hit.instance_index];\n        const Material& m = s.material;\n')
sub('        if (hit.instance_index == MESH_INST) return ZERO;\n        const Shape& s = scene[hit.instance_index]; const Material& m = s.material;',
    '        if (hit.instance_index == TRI_INST) return ZERO;\n        if (hit.instance_index == MESH_INST) { if (mesh_cover >= 1) return ZERO; tr = scaled(tr, 1 - mesh_cover); along += hit.distance, ray.origin = ray.origin + scaled(ray.unit_direction, hit.distance); continue; }\n        const Shape& s = scene[hit.instance_index]; const Material& m = s.material;')
open(sys.argv[1], 'w').write(s)
