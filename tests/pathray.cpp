// Light Path depth b and lobe of the vertex before, LOBE_NONE for camera rays; a surface transmitting or translucent
// lets light through
#include <stdio.h>
#include "pathtracer.cpp"

int main() {
    const unsigned FCPT_LOBE_NONE = 3, FCPT_LOBE_DIFFUSE_TRANSMISSION = 7;
    const unsigned lobes[] = {0u, 1u, 2u, 4u, 5u, 6u, FCPT_LOBE_DIFFUSE_TRANSMISSION};
    int differ = 0;
    for (unsigned b = 0; b < 64; b++) {
        for (unsigned lobe : lobes)
            differ += arrivalLobe_0(b, lobe) != (b ? lobe : FCPT_LOBE_NONE);
    }
    printf("path ray: %d of 448 lobes differ from flex-cuda-pt's%s\n", differ, differ ? "  FAILED" : "");
    Material leaf{};
    leaf.albedo = Vector<float, 3>(0.5f, 0.5f, 0.5f), leaf.translucent = Vector<float, 3>(0.5f, 0.5f, 0.5f);
    leaf.roughness = 0.5f, leaf.ior = 1.5f, leaf.specular_level = 0;
    int reflected = 0, transmitted = 0, wrong_lobe = 0;
    for (unsigned i = 0; i < 256; i++) {
        const Vector<float, 3> in(0, 0, -1), n(0, 0, 1);
        const SampleBSDF s = sampleBSDF(in, n, leaf, 1, 1.5f, drawFacets(in, n, leaf, i + 1), i + 1, Vector<float, 2>(0, 0));
        reflected += !s.refracted, transmitted += s.refracted;
        wrong_lobe += s.lobe != (s.refracted ? FCPT_LOBE_DIFFUSE_TRANSMISSION : 0u);
    }
    const bool distinct = reflected > 0 && transmitted > 0 && wrong_lobe == 0;
    printf("translucent lobes: %d reflected, %d transmitted, %d wrong%s\n", reflected, transmitted, wrong_lobe,
        distinct ? "" : "  FAILED");
    const Vector<float, 3> none(0, 0, 0), green(0, 0.1f, 0);
    const bool passes = !passesLight(0, none) && passesLight(0.5f, none) && passesLight(0, green);
    printf("lets light through: transmitting and translucent%s\n", passes ? "" : "  FAILED");
    return differ != 0 || !distinct || !passes;
}
