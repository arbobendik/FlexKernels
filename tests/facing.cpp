#include <stdio.h>
#include <math.h>
#include <initializer_list>
#include "pathtracer.cpp"

// A planar lamp's leaf is never picked from behind its plane, a one-sided node not from behind its bounding sphere's
// reach, from in front both weigh as two-sided ones, and a pick's probability is the share lightPdf takes
int main() {
    using V = Vector<float, 3>;
    // An area light at z = 1 emitting down (w = -z), and a two-sided triangle's bounds beside it
    const LightBounds lamp{V(-0.5f, -0.5f, 1), V(0.5f, 0.5f, 1), V(0, 0, -1), 4, 1, 2};
    const LightBounds lamp2{V(-0.5f, -0.5f, 1), V(0.5f, 0.5f, 1), V(0, 0, -1), 4, 1, 0};
    const LightBounds node{V(-0.5f, -0.5f, 1), V(0.5f, 0.5f, 1), V(0, 0, -1), 4, 1, 1};
    const LightBounds triangle{V(2, -0.5f, 0), V(3, 0.5f, 0.5f), V(-1, 0, 0), 1, 1, 0};
    int failed = 0, picked = 0, front = 0, mismatched = 0, lit = 0;
    float largest = 0;
    for (int i = 0; i < 4096; i++) {
        const float u = pcg(hash(3 * i + 1)).value, v = pcg(hash(3 * i + 2)).value, w = pcg(hash(3 * i + 3)).value;
        // Points behind the lamp (z > 1) and in front of it (z < 1), facing every way
        const V p(4 * u - 2, 4 * v - 2, 3 * w - 0.5f), n = i & 1 ? V(0, 0, 0) : V(u - 0.5f, v - 0.5f, w - 0.5f);
        const float one = importance(lamp, p, n), two = importance(lamp2, p, n), cone = importance(node, p, n);
        // Behind its plane (z >= 1) the leaf, behind by more than its bounding sphere's radius sqrt(0.5) the node: none
        if (p.z > 1.71f) largest = fmaxf(largest, cone);
        if (p.z >= 1) {
            largest = fmaxf(largest, one), lit += two > 0; // Two-sided, as before: lit
            float pick = pcg(hash(7 * i)).value, probability = 1;
            const uint32_t child = pickChild(lamp, triangle, p, n, &pick, &probability);
            picked += child == 0;
        }
        if (p.z < 1) front += one != two || cone != two; // In front: as two-sided, bit for bit
        float pick = pcg(hash(5 * i)).value, probability = 1;
        const uint32_t child = pickChild(lamp, triangle, p, n, &pick, &probability);
        const float shares = childShare(lamp, triangle, p, n, 0) + childShare(lamp, triangle, p, n, 1);
        if (child < 2)
            mismatched += probability != childShare(lamp, triangle, p, n, child) || fabsf(shares - 1) > 1e-6f;
    }
    failed = largest != 0 || picked || front || mismatched;
    printf("one-sided lamp: importance behind %g (0; two-sided lit there %d times), picked behind %d (0), in front"
        " unlike two-sided %d (0), pick probability unlike its share or shares not 1: %d (0)%s\n", largest, lit, picked,
        front, mismatched, failed ? "  FAILED" : "");
    return failed;
}
