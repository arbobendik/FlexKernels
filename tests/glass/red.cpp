// White rough glass on main: energy drawn (sampleBSDF) and evaluated (BSDF over the sphere, 1024 x 1024 midpoints); due 1
#include <stdio.h>
#include <math.h>
#include <thread>
#include <vector>
#include "pathtracer.cpp"
#include "terms.h"
using V = Vector<float, 3>;
static const float ROUGH[] = {0.3f, 0.6f, 1}, COS[] = {0.98f, 0.8f, 0.5f, 0.3f, 0.1f}, IOR[] = {1.5f, 1};
int main() {
    double got[60][3]; std::vector<std::thread> pool;
    for (int t = 0; t < 3; t++) pool.emplace_back([&, t] { for (int c = t; c < 60; c += 3) {
        const float r = ROUGH[c / 5 % 3], mu = COS[c % 5], ior = IOR[c / 30]; const bool inside = c / 15 % 2;
        const V ONE(1, 1, 1), ZERO(0, 0, 0), n(0, 0, 1), d(sqrtf(1 - mu * mu), 0, inside ? mu : -mu);
        const Material m = {ONE, ZERO, r, 0, 1, ior, ZERO, ONE, 1};
        const float a = inside ? ior : 1, b = inside ? 1 : ior;
        double drawn = 0, straight = 0, sent = 0;
        for (unsigned i = 0; i < 1u << 19; i++) {
            const SampleBSDF s = sampleBSDF(d, n, m, a, b, hash(i), Vector<float, 2>(0, 0));
            drawn += s.throughput.x / (1 << 19);
            straight += (s.unit_direction.x * d.x + s.unit_direction.z * d.z > 0.99999f) / double(1 << 19);
        }
        if (ior != 1) for (int i = 0; i < 1024; i++) for (int j = 0; j < 512; j++) {  // even in phi
            const float z = (i + 0.5f) / 512 - 1, p = (j + 0.5f) / 512 * 3.14159265f, s = sqrtf(1 - z * z);
            sent += faceBSDF(d, V(s * cosf(p), s * sinf(p), z), n, n, m, a, b, hash(i * 1024 + j)).x * 12.566371 / (1024 * 512);
        }
        got[c][0] = drawn, got[c][1] = sent, got[c][2] = straight;
    } });
    for (auto& t : pool) t.join();
    int red = 0;
    for (int c = 0; c < 60; c++) {
        const bool bad = fabs(got[c][0] - 1) > 0.01 || (c < 30 ? fabs(got[c][1] - 1) > 0.01 : got[c][2] < 1);
        red += bad;
        printf("ior %.1f roughness %.1f %s cosine %.2f: due 1, drawn %.4f, %s %.4f%s\n", IOR[c / 30], ROUGH[c / 5 % 3],
            c / 15 % 2 ? "inside " : "outside", COS[c % 5], got[c][0], c < 30 ? "evaluated" : "straight on", got[c][c < 30 ? 1 : 2],
            bad ? "  RED" : "");
    }
    printf("%d of 60 red\n", red);
    return red > 0;
}
