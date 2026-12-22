#include <stdio.h>
#include <math.h>
#include <initializer_list>
#include "pathtracer.cpp"

using V = Vector<float, 3>;
static V got_extinction(0, 0, 0);
static uint32_t got_filling, got_state, got_depth, got_lobe;
static float got_length, got_width;
static bool got_surface;
static int handed = 0;
V HookScene_shadowTransmittanceIn_0(Ray, float, V extinction, Vector<uint32_t, 2> filling, uint32_t state, uint32_t depth,
    uint32_t lobe, bool surface, float length, float width, Hit, Hit) {
    got_extinction = extinction, got_filling = filling.x, got_state = state, got_depth = depth, got_lobe = lobe;
    got_surface = surface, got_length = length, got_width = width, handed++;
    return V(1, 1, 1);
}
// One point lamp at lamp_at, the light tree's root its leaf, its bounds the lamp's point lit all around
static V lamp_at(0, 0, 1);
Vector<uint32_t, 4> HookScene_lightNode_0(uint32_t) { return Vector<uint32_t, 4>(2, 0, 0, 0); }
uint32_t HookScene_lightSecond_0(uint32_t) { return 0; }
LightBounds HookScene_lightBounds_0(uint32_t) { return LightBounds{lamp_at, lamp_at, lamp_at, 1, -1}; }
Light HookScene_light_0(uint32_t) { return Light{lamp_at, 0, V(1, 1, 1), 1, 0}; }
bool fcptLampsUsed() { return true; }
bool fcptCameraMediaUsed() { return true; }
bool fcptMediaUsed() { return true; }
bool fcptShadowFirst() { return true; }
bool fcptShadowlessUsed() { return false; }
uint32_t HookScene_shadowless_0(Hit, Hit) { return 0; }
bool fcptPathTold() { return false; }
bool fcptVeiledUsed() { return false; }
V HookScene_veilTransmittance_0(Ray, float, uint32_t, uint32_t, uint32_t, Hit, uint32_t) { return V(1, 1, 1); }
static Medium outside = {V(0, 0, 0), V(0.7f, 0.8f, 0.9f)};  // Medium outside all volumes
Medium HookScene_outsideMedium_0(Hit) { return outside; }
uint32_t HookScene_outsideAlone_0(Hit) { return 0xFFFFFFFFu; }

int main() {
    const V up(0, 0, 1), ZERO(0, 0, 0), ONE(1, 1, 1);
    const unsigned NONE = 0xFFFFFFFFu, FILLS = 7, AIR = 3;
    const V carried(0.2f, 0.2f, 0.2f), extinct(4, 5, 6);
    int cases = 0, differ = 0;
    for (const bool encloses : {false, true})
        for (const float arriving : {-1.0f, 1.0f})
            for (const bool turned : {false, true})
                for (int k = 0; k < 16; k++) {
                        const float a = 0.4f * k, facing = turned ? -1.0f : 1.0f;
                        const V f = up, g(0, 0, facing), in(0.6f, 0, 0.8f * arriving), light(cosf(a), 0, sinf(a));
                        Hit none = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, 0};
                        Surface faced = {up, g, 0, {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1}, false, 0, 1, encloses,
                            {ONE, extinct}, FILLS};
                        ShadowContext context = shadowContext_0(&faced, turned, carried, Vector<uint32_t, 2>(AIR, 0xFFFFFFFFu), in, 5, 2,
                            0.75f, 0.125f, &none, false);
                        lamp_at = light;
                        sampleLightTree_0(ZERO, light, light, 0, false, 77, &context);
                        V ext[2] = {carried, carried};
                        unsigned fill[2] = {AIR, AIR};
                        if (encloses) {
                            const bool back = dot_0(g, f) < 0, ahead = dot_0(g, f) > 0;
                            ext[back] = extinct, fill[back] = FILLS;
                            if (dot_0(in, f) > 0) ext[ahead] = outside.extinction, fill[ahead] = NONE;
                        }
                        const unsigned i = dot_0(g, light) > 0;
                        cases++, differ += got_extinction.x != ext[i].x || got_extinction.z != ext[i].z
                            || got_filling != fill[i] || got_state != 77 || got_depth != 5 || got_lobe != 2
                            || !got_surface || got_length != 0.75f || got_width != 0.125f;
                    }
    differ += cases - handed;
    printf("shadow media: %d of %d hooks handed another medium than flex-cuda-pt's%s\n", differ, cases,
        differ ? "  FAILED" : "");
    return differ != 0;
}
