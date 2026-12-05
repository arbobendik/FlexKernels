#include "lights.h"

// A rect lamp (FCPT's walk) by solid angle, as Cycles samples it, from far, near, grazing and a sided point lifted off a
// surface clear of it; by area from one whose surface's plane cuts it, each point from its own side
int main() {
    const V C(0, 0, 1), A(0.5f, 0, 0), B(0, 0.25f, 0), UP(0, 0, 1);
    T[0] = C, T[1] = lin(C, A, 1), T[2] = lin(C, B, 1), NODE = Vector<uint32_t, 4>(2, 0, 0, 1);
    const V k[4] = {lin(lin(C, A, -1), B, -1), lin(lin(C, A, 1), B, -1), lin(lin(C, A, 1), B, 1), lin(lin(C, A, -1), B, 1)};
    const Row r[] = {{"far", V(0, 0, -4), UP, 0, false, true}, {"near", V(0.1f, 0.05f, 0.95f), UP, 0, false, true},
        {"grazing", V(1.5f, 0.1f, 0.97f), UP, 0, false, true}, {"sided, offset", V(0.1f, 0.05f, 0.9f), UP, 0.01f, true, true},
        {"sided, its plane cutting", V(0.1f, 0.05f, 0.7f), V(1, 0, 0), 1e-4f, true, false}};
    return rows("rect lamp", r, 5, [&](float s, float t) { return lin(lin(C, A, 2 * s - 1), B, 2 * t - 1); }, 0.5,
        [&](V p) { return omega(p, k[0], k[1], k[2]) + omega(p, k[0], k[2], k[3]); });
}
