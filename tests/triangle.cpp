#include "lights.h"

// An emissive triangle (FCPT's walk) by solid angle where Cycles takes it so (longest edge^2 above its plane's distance^2
// in its normal's units), else by area: a rotated, scaled triangle from far, near, grazing, a sided point lifted off a
// surface clear of it and one whose plane cuts it, and either side of the switch
int main() {
    const auto turn = [](V v) {  // Legs 1.2 along x and 0.7 along y, turned 0.5 about x then 0.3 about z, raised 1
        const float cx = cosf(0.5f), sx = sinf(0.5f), cz = cosf(0.3f), sz = sinf(0.3f);
        const V r(v.x, cx * v.y - sx * v.z, sx * v.y + cx * v.z);
        return V(cz * r.x - sz * r.y, sz * r.x + cz * r.y, r.z + 1);
    };
    T[0] = turn(V(-0.4f, -0.2f, 0)), T[1] = turn(V(0.8f, -0.2f, 0)), T[2] = turn(V(-0.4f, 0.5f, 0));
    NODE = Vector<uint32_t, 4>(1, 0, 0, 0);
    const V e1 = lin(T[1], T[0], -1), e2 = lin(T[2], T[0], -1), n = cross(e1, e2), c = lin(T[0], lin(e1, e2, 1), 1.0f / 3);
    const V down = lin(ZERO, n, -1 / float(len(n))), up = lin(ZERO, down, -1), cut = lin(ZERO, e1, 1 / float(len(e1)));
    // Cycles' switch at a distance s off the centroid: |dot(n, t0 - p)| / |n|^2 = s / |n| = the longest edge
    const float edge = sqrtf(fmaxf(dotd(e1, e1), fmaxf(dotd(e2, e2), dotd(lin(e2, e1, -1), lin(e2, e1, -1))))) * len(n);
    const Row r[] = {{"far", lin(c, down, 6), up, 0, false, false}, {"near", lin(c, down, 0.05f), up, 0, false, true},
        {"grazing", lin(lin(c, e1, 1.5f), down, 0.02f), up, 0, false, true},
        {"sided, offset", lin(c, down, 0.1f), up, 0.01f, true, true},
        {"sided, its plane cutting", lin(c, down, 0.3f), cut, 1e-4f, true, false},
        {"inside the switch", lin(c, down, edge * 0.98f), up, 0, false, true},
        {"outside the switch", lin(c, down, edge * 1.02f), up, 0, false, false}};
    return rows("triangle", r, 7, [&](float s, float t) { return lin(T[0], lin(e1, lin(e2, e1, -1), t), sqrtf(s)); },
        len(n) / 2, [&](V p) { return omega(p, T[0], T[1], T[2]); });
}
