// A white wax ball on the processor. Due by physics: a body that absorbs nothing returns what arrives.
// Even sky of radiance 1: every ray toward it brings 1. A far lamp of irradiance E: the flux E pi R^2 leaves in all,
// which over every direction w and the disc seen from each is a mean radiance of E pi R^2 / (4 pi pi R^2) = E / (4 pi).
#define main walk_rows
#include "../walk.cpp"
#undef main
static double around(const char* name, double due, int N) {  // Mean over all directions and the disc seen
    double sum = 0, sum2 = 0;
    for (int i = 0; i < N; i++) {
        Random u[4] = {pcg(hash(5 * i + 1))};
        for (int k = 1; k < 4; k++) u[k] = pcg(u[k - 1].state);
        const float z = 1 - 2 * u[0].value, q = sqrtf(1 - z * z), turn = 6.2831853f * u[1].value;
        const V w(q * cosf(turn), q * sinf(turn), z);
        const V t = normv(crossv(w, fabsf(z) < 0.9f ? V(0, 0, 1) : V(1, 0, 0)));
        const float radius = sqrtf(u[2].value), angle = 6.2831853f * u[3].value;
        const V from = scaled(w, 3) + scaled(t, radius * cosf(angle)) + scaled(crossv(w, t), radius * sinf(angle));
        const Ray ray = {from, scaled(w, -1)};
        const Hit hit = HookScene_traverseInstanceBVH_0(ray, true, 1e30f, true, NO_HIT, true);
        Reservoir path = {};
        path.seed = hash(5 * i + 2);
        Selection sel = {};
        sel.random_state = hash(5 * i + 3), sel.sums = true;
        walk_hook({from, from + scaled(ray.unit_direction, hit.distance), hit}, path, false, 1, &sel);
        const double y = sel.color[0] / due;
        sum += y, sum2 += y * y;
    }
    const double mean = sum / N, se = sqrt((sum2 / N - mean * mean) / N);
    printf("%s: %.4f +- %.4f of 1%s\n", name, mean, se, fabs(mean - 1) < 0.01 + 4 * se ? "" : "  RED");
    return mean;
}
int main(int argc, char** argv) {
    const int N = argc > 1 ? atoi(argv[1]) : 1 << 14;
    const V center(0, 0, 0);
    // 12 bounces; diffuse 4, glossy 4, transmission 12, volume 0 or 30, transparent 31
    for (const uint32_t volume : {0u, 30u}) for (const float density : {3.0f, 10.0f, 30.0f}) for (const float ior : {1.0f, 1.4f}) {
        bounces = 12, fkBounceLimits = 0x1F000000u | volume << 18 | 12u << 12 | 4u << 6 | 4u;
        Material face = dielectric(ior);
        Medium body = {scaled(ONE, density), scaled(ONE, density)};
#ifdef WAX
        subsurface = true, face.untinted = 1, body.g = 2;
#endif
        scene = {{center, 1, false, face, 1, true, body}};
        char name[96];
        const auto called = [&](const char* light) {
            snprintf(name, sizeof name, "white wax, %g paths in radius, ior %g, volume limit %u, %s", density, ior, volume, light);
            return name;
        };
        cdf = true, sky = 1, sun = false;
        around(called("even sky"), 1, N);
        // The harness's lamp at 1e4 of intensity 1e8 lights by E = 1 there
        sky = 0, sun = true;
        around(called("one lamp"), 1 / (4 * M_PI), N);
    }
}
