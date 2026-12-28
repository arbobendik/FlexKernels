module pathtracer;
__exported import noise;

#ifdef FK_HELD
#define HELD __constref
#ifndef FK_CPU
#define HELD_MAT __constref
#else
#define HELD_MAT
#endif
[ForceInline] func coldCopy(HELD_MAT x: Material) -> Material {
    __target_switch { case cuda: __intrinsic_asm "BSDFMaterial(*($0))"; default: return x; }
}
#else
#define HELD
#define HELD_MAT
#define coldCopy(x) (x)
#endif

public static const float PI = 3.141592653589793;
public static const float BIAS = 0.0000152587890625;
public static const float INV_PI = 0.3183098861837907;
public static const float LEAST_NORMAL = 1.17549435e-38f;

public static const uint LOBE_DIFFUSE = 0u;
public static const uint LOBE_REFRACT = 1u;
public static const uint LOBE_REFLECT = 2u;
// 3 is the walk's LOBE_NONE of camera rays
// The sheen or velvet lobe, which Light Path reads as a diffuse reflection
public static const uint LOBE_SHEEN_VELVET = 4u;
public static const uint LOBE_COAT = 5u;  // The coat's, a glossy reflection
public static const uint LOBE_TOON = 6u;  // The toon lobe, which Light Path reads as a diffuse reflection
// A metal's light that met more than one facet, drawn as the diffuse, for a renderer a glossy reflection (lobeRead)
public static const uint LOBE_METAL = 7u;
// Flagging the lobe an escape leaves by where the scene asks, for a renderer's denoising guides, which take its sky
public static const uint LOBE_ESCAPE = 8u;
// Flagging the lobe shadowTransmittanceIn is asked with for light passing surfaces as a path's ray, not as a shadow ray
public static const uint LOBE_PASSING = 32u;

// On CUDA the consumer's BSDFMaterial, whose fields a native build folds to constants where its scene lacks their
// features
__target_intrinsic(cuda, "BSDFMaterial")
__extern_cpp public struct Material {
    __extern_cpp public float3 albedo;
    __extern_cpp public float3 emissive;
    __extern_cpp public float roughness;
    __extern_cpp public float metallic;
    __extern_cpp public float transmission;
    __extern_cpp public float ior;
    __extern_cpp public float3 absorption;
    // Blender's Specular Tint and twice its Specular IOR Level
    __extern_cpp public float3 specular_tint = float3(1.0f);
    __extern_cpp public float specular_level = 1.0f;
    // Blender's Translucent BSDF's color, which the diffuse lobe transmits to the other side of the face
    __extern_cpp public float3 translucent = float3(0.0f);
    // Blender's sheen over the base, its weight times its tint, and its roughness
    __extern_cpp public float3 sheen = float3(0.0f);
    __extern_cpp public float sheen_roughness = 0.5f;
    // Blender's anisotropy and its rotation in turns about the normal, and the tangent the hit writes once they shade
    __extern_cpp public float anisotropy = 0.0f;
    __extern_cpp public float anisotropic_rotation = 0.0f;
    __extern_cpp public float3 tangent = float3(0.0f);
    // Velvet sheen lobe if 1
    __extern_cpp public float velvet = 0.0f;
#ifdef FK_TOON
    // (w, w * Size, w * Smooth) of a Toon BSDF taking weight |w|, glossy for w < 0
    __extern_cpp public float3 toon = float3(0.0f);
#endif
    // Scale over Abbe number of the spread of the IOR by wavelength, 0 for none; below 0 a sheet of no thickness (isThin)
    __extern_cpp public float dispersion = 0.0f;
    // Coat weight, roughness, ior and tint
    __extern_cpp public float coat = 0.0f;
    __extern_cpp public float coat_roughness = 0.03f;
    __extern_cpp public float coat_ior = 1.5f;
    __extern_cpp public float3 coat_tint = float3(1.0f);
    // Coat normal, the shading normal where 0
    __extern_cpp public float3 coat_normal = float3(0.0f);
#ifdef FK_TOON
    // Blender's roughness of the diffuse, in [0, 1], Lambert's at 0
    __extern_cpp public float diffuse_roughness = 0.0f;
#endif
};

__extern_cpp public struct SampleBSDF {
    __extern_cpp public float3 unit_direction;
    __extern_cpp public float3 throughput;
    __extern_cpp public uint random_state;
    __extern_cpp public bool refracted;
    __extern_cpp public uint lobe;
    // Solid angle PDF, 0 for delta lobes
    __extern_cpp public float pdf;
}

// sampleBSDF's choice among the lobes for one half vector: F, the weights and their shares, and what the leaves reuse
__extern_cpp public struct Weights {
    __extern_cpp public float v_dot_h;
    __extern_cpp public float3 refracted;
    __extern_cpp public float3 F;
    __extern_cpp public float reflect_weight;
    __extern_cpp public float3 diffuse_weight;
    __extern_cpp public float3 refract_weight;
    __extern_cpp public float p_diffuse;
    __extern_cpp public float p_reflect;
    __extern_cpp public float p_refract;
    __extern_cpp public float p_sheen_velvet;
    __extern_cpp public float p_toon;
    __extern_cpp public float3 sheen;
    __extern_cpp public float3 toon;
    __extern_cpp public float3 coat;
    __extern_cpp public float p_coat;
    __extern_cpp public float translucent_share;
    // A round metal's rebounces: their albedo, bare and under a coat, and what goes toward the reflection's l: loss(l) / mean,
    // 1 with no coat about, and the bare metal's s(l) * F(l) * loss(l) / mean
    __extern_cpp public float3 rebound;
    __extern_cpp public float3 coated;
    __extern_cpp public float round;
    __extern_cpp public float3 sent;
    // diffuse_weight of the light leaving behind, which crosses a coat once
    __extern_cpp public float3 translucent_weight;
    // What of F meets the facets again where they stop it, glass's part and a stretched metal's, brushed: a round metal's
    // comes back by rebound, that of a gloss by the diffuse under it
    __extern_cpp public float3 onward;
    __extern_cpp public float3 brushed;
    // sqrt(F0) of the gloss over the diffuse, 0 without, -1 seen from inside
    __extern_cpp public float gloss;
    // What the layers above the gloss pass toward the reflection's l, and the mean of what all leave a diffuse, a facet's
    __extern_cpp public float3 over;
    __extern_cpp public float3 mean;
}

// A vertex's facets, drawn once from its random_state for sampleBSDF and every BSDF toward its lights: the VNDF's
// half vector h and the coat's microfacet coat_h; what the layers above the gloss pass toward h's reflection, and the mean
// of what all leave a diffuse under them, 0 without: neither depends on a light
__extern_cpp public struct Facets {
    __extern_cpp public float3 h;
    __extern_cpp public float3 coat_h;
    __extern_cpp public float3 over;
    __extern_cpp public float3 mean;
}

// One half vector ggx_n's dielectric terms: v_dot_h, the refraction through it, F_dielectric and the reflection's
// masking G1_l toward reflect(in_dir, ggx_n)
struct HalfTerms {
    float v_dot_h;
    float3 refracted;
    float3 F_dielectric;
    float G1_l;
    // What the layers above pass of the reflection, 1 without
    float3 over;
}

// The coat at one microfacet coat_h: its own weight, and what it leaves each lobe under it
struct CoatLayer {
    float3 coat;
    float3 gloss;
    float3 metal;
    float3 diffuse;
    float3 through;
    float3 down;
    // What of the metal has no coat over it
    float3 under;
}

// Tangent and roughness along tangent and bitangent, 0 when isotropic
__extern_cpp public struct AnisotropicFrame {
    __extern_cpp public float3 tangent;
    __extern_cpp public float2 alphas;
}

// The coat's values at a vertex: its normal on n's side (the shading normal where coat_normal is 0), alpha_c =
// coat_roughness^2 and its index max(coat_ior, 1.01); zero without coat
__extern_cpp public struct CoatFrame {
    __extern_cpp public float3 normal;
    __extern_cpp public float alpha;
    __extern_cpp public float ior;
    // What its inner face returns of a diffuse base's light
    __extern_cpp public float inner;
}

// The row of a material's sheen_roughness in its table, between j and j + 1 by t, and its scale's logarithm, a velvet's
// its scale
__extern_cpp public struct SheenRow {
    __extern_cpp public bool on;
    __extern_cpp public bool velvet;
    __extern_cpp public uint j;
    __extern_cpp public float t;
    __extern_cpp public float most;
}

// The sheen's values at a vertex: on, and its albedo by the view, exp(bilinear SHEEN_ALBEDO), bilinear VELVET_ALBEDO
// for velvet; zero without sheen
__extern_cpp public struct SheenProfile {
    __extern_cpp public bool on;
    __extern_cpp public float albedo;
    // The lobe's scale, by which no light finds more than 1 of it returned: its albedo, the largest at grazing, is at most 1
    __extern_cpp public float most;
    __extern_cpp public SheenRow row;
}

#ifdef FK_TOON
// The toon's values at a vertex: glossy, a, s, b, K or W, P(theta_v) and the axis R or n
__extern_cpp public struct ToonProfile {
    __extern_cpp public bool glossy;
    __extern_cpp public float a;
    __extern_cpp public float s;
    __extern_cpp public float b;
    __extern_cpp public float norm;
    __extern_cpp public float view;
    __extern_cpp public float3 axis;
}
#endif

// What reads a table is one function in SPIR-V, where every read fills an array of its own with the whole of it: copied into
// each call, tables came to half a million numbers in a program, and to most of the memory compiling it took
// Its material stays an argument there, a copy of 176 bytes for each of 161 calls of the bidirectional program: handed over by
// one place of the thread's, NVIDIA's driver never came back from a coat, a sheen and a brushed metal together (Xid 109)
#ifdef FK_NOISE_LINKED
#define TABLED(ELSEWHERE) [noinline]
#else
#define TABLED(ELSEWHERE) ELSEWHERE
#endif

// SHEEN_ALBEDO nodes per side, least sheen_roughness
public static const uint SHEEN_NODES = 24u;
public static const float SHEEN_LEAST = 0.05f;
// albedo = integral f * n_dot_l dl over the hemisphere, f of the sheen lobe
// SHEEN_ALBEDO[i * SHEEN_NODES + j] = ln(albedo) at
// sqrt(n_dot_v) = i / (SHEEN_NODES - 1)
// sqrt(sheen_roughness) = sqrt(SHEEN_LEAST) + j / (SHEEN_NODES - 1) * (1 - sqrt(SHEEN_LEAST))
// exp(bilinear SHEEN_ALBEDO) >= albedo
public static const float SHEEN_ALBEDO[576] = {
    0.6209f, 0.4945f, 0.3808f, 0.2844f, 0.2001f, 0.1258f, 0.0599f, 0.0011f, -0.0516f, -0.0989f, -0.1416f, -0.1801f,
    -0.2151f, -0.2469f, -0.2759f, -0.3023f, -0.3265f, -0.3486f, -0.3689f, -0.3876f, -0.4048f, -0.4207f, -0.4344f, -0.4493f,
    0.5924f, 0.4705f, 0.3590f, 0.2644f, 0.1815f, 0.1083f, 0.0433f, -0.0147f, -0.0666f, -0.1134f, -0.1555f, -0.1937f,
    -0.2282f, -0.2597f, -0.2883f, -0.3145f, -0.3384f, -0.3604f, -0.3805f, -0.3990f, -0.4161f, -0.4318f, -0.4454f, -0.4607f,
    0.5228f, 0.4060f, 0.3026f, 0.2125f, 0.1333f, 0.0632f, 0.0007f, -0.0551f, -0.1052f, -0.1504f, -0.1912f, -0.2281f,
    -0.2617f, -0.2922f, -0.3200f, -0.3455f, -0.3687f, -0.3901f, -0.4097f, -0.4277f, -0.4444f, -0.4597f, -0.4739f, -0.4880f,
    0.4357f, 0.3277f, 0.2316f, 0.1473f, 0.0728f, 0.0066f, -0.0526f, -0.1056f, -0.1534f, -0.1965f, -0.2355f, -0.2709f,
    -0.3031f, -0.3324f, -0.3592f, -0.3836f, -0.4060f, -0.4266f, -0.4455f, -0.4629f, -0.4790f, -0.4938f, -0.5075f, -0.5209f,
    0.3313f, 0.2346f, 0.1474f, 0.0701f, 0.0014f, -0.0601f, -0.1152f, -0.1649f, -0.2097f, -0.2503f, -0.2872f, -0.3206f,
    -0.3511f, -0.3790f, -0.4044f, -0.4277f, -0.4490f, -0.4687f, -0.4867f, -0.5033f, -0.5187f, -0.5329f, -0.5460f, -0.5586f,
    0.2111f, 0.1279f, 0.0511f, -0.0177f, -0.0797f, -0.1355f, -0.1860f, -0.2316f, -0.2730f, -0.3107f, -0.3449f, -0.3762f,
    -0.4047f, -0.4307f, -0.4546f, -0.4765f, -0.4966f, -0.5151f, -0.5321f, -0.5478f, -0.5623f, -0.5758f, -0.5882f, -0.6001f,
    0.0755f, 0.0080f, -0.0565f, -0.1157f, -0.1698f, -0.2192f, -0.2642f, -0.3052f, -0.3427f, -0.3769f, -0.4082f, -0.4368f,
    -0.4630f, -0.4871f, -0.5091f, -0.5294f, -0.5481f, -0.5653f, -0.5811f, -0.5957f, -0.6093f, -0.6218f, -0.6334f, -0.6445f,
    -0.0757f, -0.1249f, -0.1757f, -0.2238f, -0.2689f, -0.3108f, -0.3496f, -0.3854f, -0.4184f, -0.4487f, -0.4766f, -0.5023f,
    -0.5259f, -0.5476f, -0.5676f, -0.5860f, -0.6030f, -0.6187f, -0.6333f, -0.6467f, -0.6591f, -0.6706f, -0.6813f, -0.6916f,
    -0.2432f, -0.2712f, -0.3064f, -0.3421f, -0.3770f, -0.4106f, -0.4423f, -0.4722f, -0.5001f, -0.5260f, -0.5501f, -0.5724f,
    -0.5931f, -0.6122f, -0.6299f, -0.6462f, -0.6614f, -0.6754f, -0.6884f, -0.7004f, -0.7116f, -0.7220f, -0.7316f, -0.7409f,
    -0.4281f, -0.4315f, -0.4492f, -0.4710f, -0.4946f, -0.5188f, -0.5427f, -0.5658f, -0.5880f, -0.6090f, -0.6287f, -0.6473f,
    -0.6647f, -0.6808f, -0.6959f, -0.7100f, -0.7230f, -0.7351f, -0.7464f, -0.7569f, -0.7667f, -0.7758f, -0.7843f, -0.7925f,
    -0.6323f, -0.6076f, -0.6052f, -0.6112f, -0.6221f, -0.6358f, -0.6509f, -0.6666f, -0.6824f, -0.6979f, -0.7129f, -0.7272f,
    -0.7409f, -0.7538f, -0.7659f, -0.7774f, -0.7881f, -0.7981f, -0.8075f, -0.8163f, -0.8245f, -0.8321f, -0.8393f, -0.8463f,
    -0.8579f, -0.8012f, -0.7760f, -0.7641f, -0.7606f, -0.7624f, -0.7677f, -0.7751f, -0.7838f, -0.7931f, -0.8028f, -0.8125f,
    -0.8220f, -0.8312f, -0.8401f, -0.8486f, -0.8567f, -0.8644f, -0.8717f, -0.8785f, -0.8850f, -0.8910f, -0.8967f, -0.9024f,
    -1.1077f, -1.0143f, -0.9633f, -0.9311f, -0.9114f, -0.8999f, -0.8941f, -0.8922f, -0.8929f, -0.8954f, -0.8991f, -0.9035f,
    -0.9085f, -0.9136f, -0.9189f, -0.9242f, -0.9294f, -0.9344f, -0.9393f, -0.9440f, -0.9485f, -0.9527f, -0.9568f, -0.9610f,
    -1.3850f, -1.2495f, -1.1692f, -1.1141f, -1.0760f, -1.0495f, -1.0313f, -1.0188f, -1.0106f, -1.0054f, -1.0024f, -1.0011f,
    -1.0009f, -1.0015f, -1.0028f, -1.0044f, -1.0064f, -1.0085f, -1.0107f, -1.0130f, -1.0153f, -1.0175f, -1.0198f, -1.0223f,
    -1.6942f, -1.5102f, -1.3965f, -1.3154f, -1.2565f, -1.2131f, -1.1808f, -1.1565f, -1.1382f, -1.1244f, -1.1139f, -1.1060f,
    -1.1001f, -1.0956f, -1.0923f, -1.0900f, -1.0883f, -1.0871f, -1.0864f, -1.0860f, -1.0858f, -1.0858f, -1.0860f, -1.0867f,
    -2.0409f, -1.8008f, -1.6487f, -1.5379f, -1.4554f, -1.3928f, -1.3446f, -1.3070f, -1.2773f, -1.2538f, -1.2349f, -1.2196f,
    -1.2072f, -1.1970f, -1.1886f, -1.1817f, -1.1759f, -1.1710f, -1.1669f, -1.1635f, -1.1606f, -1.1581f, -1.1560f, -1.1547f,
    -2.4327f, -2.1270f, -1.9306f, -1.7857f, -1.6761f, -1.5916f, -1.5253f, -1.4725f, -1.4300f, -1.3954f, -1.3669f, -1.3433f,
    -1.3235f, -1.3068f, -1.2927f, -1.2806f, -1.2701f, -1.2611f, -1.2533f, -1.2464f, -1.2404f, -1.2350f, -1.2303f, -1.2267f,
    -2.8799f, -2.4966f, -2.2486f, -2.0641f, -1.9233f, -1.8135f, -1.7264f, -1.6562f, -1.5990f, -1.5517f, -1.5123f, -1.4791f,
    -1.4510f, -1.4269f, -1.4061f, -1.3881f, -1.3724f, -1.3586f, -1.3464f, -1.3357f, -1.3261f, -1.3175f, -1.3098f, -1.3036f,
    -3.3975f, -2.9209f, -2.6120f, -2.3810f, -2.2036f, -2.0643f, -1.9529f, -1.8625f, -1.7882f, -1.7262f, -1.6741f, -1.6299f,
    -1.5920f, -1.5593f, -1.5309f, -1.5061f, -1.4843f, -1.4650f, -1.4479f, -1.4326f, -1.4189f, -1.4065f, -1.3954f, -1.3863f,
    -4.0081f, -3.4164f, -3.0342f, -2.7475f, -2.5265f, -2.3521f, -2.2121f, -2.0978f, -2.0031f, -1.9239f, -1.8568f, -1.7995f,
    -1.7502f, -1.7074f, -1.6700f, -1.6372f, -1.6082f, -1.5824f, -1.5595f, -1.5389f, -1.5204f, -1.5037f, -1.4886f, -1.4761f,
    -4.7491f, -4.0092f, -3.5364f, -3.1814f, -2.9070f, -2.6900f, -2.5150f, -2.3715f, -2.2523f, -2.1520f, -2.0668f, -1.9937f,
    -1.9306f, -1.8756f, -1.8274f, -1.7849f, -1.7473f, -1.7138f, -1.6839f, -1.6570f, -1.6328f, -1.6110f, -1.5911f, -1.5747f,
    -5.6876f, -4.7403f, -4.1526f, -3.7111f, -3.3695f, -3.0986f, -2.8796f, -2.6994f, -2.5492f, -2.4224f, -2.3144f, -2.2214f,
    -2.1409f, -2.0707f, -2.0090f, -1.9546f, -1.9063f, -1.8633f, -1.8248f, -1.7903f, -1.7592f, -1.7310f, -1.7055f, -1.6843f,
    -6.6894f, -5.3435f, -4.8626f, -4.3441f, -3.9339f, -3.6027f, -3.3310f, -3.1051f, -2.9151f, -2.7539f, -2.6159f, -2.4969f,
    -2.3936f, -2.3034f, -2.2242f, -2.1544f, -2.0924f, -2.0373f, -1.9880f, -1.9437f, -1.9039f, -1.8679f, -1.8348f, -1.8078f,
    -9.6955f, -7.6249f, -6.6107f, -5.7233f, -5.0483f, -4.5213f, -4.1012f, -3.7605f, -3.4801f, -3.2464f, -3.0496f, -2.8823f,
    -2.7388f, -2.6148f, -2.5070f, -2.4127f, -2.3296f, -2.2562f, -2.1909f, -2.1327f, -2.0805f, -2.0335f, -1.9905f, -1.9537f
};

// albedo = integral f * n_dot_l dl over the hemisphere, f of the velvet lobe
// VELVET_ALBEDO[i * SHEEN_NODES + j] = albedo at
// sqrt(n_dot_v) = i / (SHEEN_NODES - 1)
// sqrt(sheen_roughness) = sqrt(VELVET_LEAST) + j / (SHEEN_NODES - 1) * (1 - sqrt(VELVET_LEAST))
// bilinear VELVET_ALBEDO >= albedo
public static const float VELVET_LEAST = 0.01f;
public static const float VELVET_ALBEDO[576] = {
    1.03604f, 1.04969f, 1.0247f, 1.01461f, 1.00961f, 1.0068f, 1.00505f, 1.0039f, 1.00313f,
    1.00258f, 1.00213f, 1.00174f, 1.00139f, 1.00113f, 1.00097f, 1.00093f, 1.00098f, 1.00108f,
    1.00119f, 1.00128f, 1.00132f, 1.00134f, 1.00133f, 1.00131f, 0.907341f, 0.982758f, 0.983867f,
    0.987145f, 0.989889f, 0.991949f, 0.993481f, 0.99464f, 0.995514f, 0.996202f, 0.996783f, 0.997259f,
    0.997621f, 0.997881f, 0.998069f, 0.99823f, 0.998401f, 0.998602f, 0.998829f, 0.999051f, 0.999248f,
    0.999416f, 0.999554f, 0.999666f, 0.4705f, 0.720479f, 0.825413f, 0.880248f, 0.913171f, 0.934224f,
    0.948453f, 0.958545f, 0.965972f, 0.971619f, 0.975998f, 0.979463f, 0.982253f, 0.984537f, 0.986437f,
    0.988039f, 0.989404f, 0.990578f, 0.991595f, 0.992474f, 0.993232f, 0.993946f, 0.994618f, 0.995143f,
    0.103391f, 0.376527f, 0.589906f, 0.716831f, 0.793741f, 0.843842f, 0.877875f, 0.901892f, 0.919514f,
    0.932841f, 0.943174f, 0.951355f, 0.95795f, 0.963352f, 0.967837f, 0.971608f, 0.974813f, 0.97756f,
    0.97993f, 0.981985f, 0.983773f, 0.98533f, 0.986689f, 0.987881f, 0.00549575f, 0.121308f, 0.330383f,
    0.509574f, 0.635823f, 0.721304f, 0.780631f, 0.823377f, 0.855f, 0.878958f, 0.897554f, 0.912288f,
    0.92417f, 0.933904f, 0.94199f, 0.948788f, 0.954564f, 0.959515f, 0.963786f, 0.96749f, 0.970712f,
    0.973521f, 0.975974f, 0.978117f, 6.61684e-05f, 0.0197857f, 0.134809f, 0.304415f, 0.456845f, 0.574617f,
    0.661371f, 0.725478f, 0.773616f, 0.810615f, 0.839515f, 0.862483f, 0.881046f, 0.896275f, 0.908938f,
    0.919593f, 0.928652f, 0.936419f, 0.943122f, 0.948936f, 0.953994f, 0.958404f, 0.962256f, 0.965621f,
    6.08604e-08f, 0.00167625f, 0.0368659f, 0.144052f, 0.286438f, 0.418522f, 0.526809f, 0.611797f, 0.677611f,
    0.728972f, 0.769568f, 0.802119f, 0.828613f, 0.85042f, 0.868594f, 0.883912f, 0.896951f, 0.908142f,
    0.917807f, 0.926193f, 0.933494f, 0.939862f, 0.945423f, 0.950285f, 1.25723e-12f, 5.34419e-05f, 0.00689807f,
    0.0529875f, 0.151352f, 0.273795f, 0.389782f, 0.489247f, 0.570689f, 0.636345f, 0.689308f, 0.732306f,
    0.767559f, 0.796797f, 0.82128f, 0.841979f, 0.859637f, 0.874817f, 0.887945f, 0.899347f, 0.90928f,
    0.917949f, 0.925524f, 0.932147f, 1.3243e-19f, 4.34399e-07f, 0.000783197f, 0.0150598f, 0.0670014f, 0.156855f,
    0.264148f, 0.367524f, 0.458924f, 0.536339f, 0.600868f, 0.654321f, 0.698765f, 0.735947f, 0.767304f,
    0.793975f, 0.81681f, 0.836493f, 0.853549f, 0.868387f, 0.881328f, 0.892632f, 0.902517f, 0.911163f,
    1.21215e-29f, 5.61858e-10f, 4.58034e-05f, 0.00315008f, 0.0245591f, 0.0787702f, 0.161048f, 0.256356f, 0.349499f,
    0.43383f, 0.507297f, 0.570105f, 0.623414f, 0.668656f, 0.70719f, 0.740185f, 0.768629f, 0.793246f,
    0.814644f, 0.8333f, 0.849601f, 0.863861f, 0.876341f, 0.887267f, 1.18e-43f, 6.58941e-14f, 1.12095e-06f,
    0.000447875f, 0.00728175f, 0.0341812f, 0.0884685f, 0.164118f, 0.249804f, 0.334535f, 0.412717f, 0.482445f,
    0.543312f, 0.596086f, 0.641678f, 0.681142f, 0.715394f, 0.745232f, 0.771299f, 0.794104f, 0.81408f,
    0.831588f, 0.846935f, 0.860384f, 0.0f, 3.57222e-19f, 8.93677e-09f, 3.87386e-05f, 0.0016727f, 0.0126485f,
    0.0432065f, 0.0963084f, 0.166104f, 0.243926f, 0.321657f, 0.39457f, 0.46081f, 0.519763f, 0.571757f,
    0.617429f, 0.657506f, 0.692694f, 0.723625f, 0.750828f, 0.774739f, 0.795752f, 0.814208f, 0.830406f,
    0.0f, 3.95293e-26f, 1.71185e-11f, 1.77652e-06f, 0.000278371f, 0.00388712f, 0.0185851f, 0.051246f, 0.102469f,
    0.167095f, 0.23838f, 0.31022f, 0.378577f, 0.441685f, 0.498804f, 0.549939f, 0.595501f, 0.63594f,
    0.671776f, 0.703496f, 0.731528f, 0.756251f, 0.778023f, 0.797168f, 0.0f, 3.24832e-35f, 5.40527e-15f,
    3.64183e-08f, 3.07466e-05f, 0.000948591f, 0.00691073f, 0.0245214f, 0.0580932f, 0.107074f, 0.167111f, 0.232879f,
    0.299713f, 0.364121f, 0.424437f, 0.479848f, 0.530119f, 0.575395f, 0.615977f, 0.652184f, 0.684402f,
    0.712959f, 0.738198f, 0.760445f, 0.0f, 0.0f, 1.74471e-19f, 2.68698e-10f, 2.01521e-06f, 0.00017266f,
    0.00214895f, 0.0103928f, 0.0300239f, 0.06363f, 0.11019f, 0.166118f, 0.227146f, 0.289683f, 0.35066f,
    0.408507f, 0.462324f, 0.51169f, 0.556544f, 0.597014f, 0.633331f, 0.66572f, 0.694487f, 0.719913f,
    0.0f, 0.0f, 3.08186e-25f, 5.37352e-13f, 6.7686e-08f, 2.15671e-05f, 0.000531871f, 0.0037964f, 0.0139498f,
    0.034771f, 0.0677712f, 0.111826f, 0.164029f, 0.220927f, 0.279718f, 0.337675f, 0.393289f, 0.445565f,
    0.493927f, 0.538158f, 0.578278f, 0.614346f, 0.64653f, 0.675068f, 0.0f, 0.0f, 1.27566e-32f,
    1.98236e-16f, 9.54645e-10f, 1.65077e-06f, 9.77844e-05f, 0.00114505f, 0.00568278f, 0.0172268f, 0.0385165f, 0.0704336f,
    0.111939f, 0.16071f, 0.213977f, 0.269376f, 0.324579f, 0.378065f, 0.428723f, 0.475863f, 0.519157f,
    0.558469f, 0.593769f, 0.625195f, 0.0f, 0.0f, 3.71e-42f, 7.81385e-21f, 4.26179e-12f, 6.59225e-08f,
    1.21035e-05f, 0.000267655f, 0.00194808f, 0.00754345f, 0.019913f, 0.0410557f, 0.0715148f, 0.110424f, 0.155951f,
    0.205847f, 0.258068f, 0.310556f, 0.361781f, 0.410492f, 0.455929f, 0.497659f, 0.535512f, 0.569487f,
    0.0f, 0.0f, 0.0f, 1.45017e-26f, 3.94085e-15f, 1.07907e-09f, 8.70304e-07f, 4.40725e-05f, 0.000526944f,
    0.00279516f, 0.00910075f, 0.0217338f, 0.0421972f, 0.0708745f, 0.107093f, 0.149399f, 0.195912f, 0.244817f,
    0.294247f, 0.342617f, 0.388693f, 0.431747f, 0.471393f, 0.507518f, 0.0f, 0.0f, 0.0f,
    3.37723e-34f, 3.80886e-19f, 4.90657e-12f, 2.86603e-08f, 4.38328e-06f, 0.000101341f, 0.000814766f, 0.00349242f, 0.0100821f,
    0.0224322f, 0.0417282f, 0.0682778f, 0.101541f, 0.1403f, 0.18293f, 0.22785f, 0.27341f, 0.318203f,
    0.361181f, 0.401751f, 0.439621f, 0.0f, 0.0f, 0.0f, 1e-44f, 1.13511e-24f, 3.09601e-15f,
    2.829e-10f, 2.00208e-07f, 1.15122e-05f, 0.000164009f, 0.00102415f, 0.00382522f, 0.0102177f, 0.0217333f, 0.039361f,
    0.0633666f, 0.0933079f, 0.128186f, 0.166681f, 0.207392f, 0.249039f, 0.290635f, 0.331344f, 0.370641f,
    0.0f, 0.0f, 0.0f, 0.0f, 8.14998e-33f, 6.36955e-20f, 3.45818e-13f, 2.37366e-09f, 5.25425e-07f,
    1.73998e-05f, 0.000188743f, 0.00102674f, 0.00357492f, 0.00922096f, 0.019297f, 0.0347333f, 0.0558823f, 0.0825094f,
    0.11391f, 0.149101f, 0.187013f, 0.226641f, 0.267131f, 0.307802f, 0.0f, 0.0f, 0.0f,
    0.0f, 0.0f, 7.3833e-28f, 4.41417e-18f, 1.48474e-12f, 3.29402e-09f, 4.59631e-07f, 1.27394e-05f, 0.000130862f,
    0.000711395f, 0.00253174f, 0.00673074f, 0.0145471f, 0.0270257f, 0.0448186f, 0.0681154f, 0.09668f, 0.129946f,
    0.16713f, 0.207334f, 0.249632f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f,
    3.35173e-37f, 1.16604e-24f, 3.3994e-17f, 1.6423e-12f, 1.93988e-09f, 2.40242e-07f, 7.14224e-06f, 8.33758e-05f, 0.00051761f,
    0.00207299f, 0.00607771f, 0.0141988f, 0.0280109f, 0.0485893f, 0.0762827f, 0.110697f, 0.150843f, 0.195364f
};

// Fraunhofer d, F and C lines in um
static const float LINE_D = 0.5875618f;
static const float LINE_F = 0.4861327f;
static const float LINE_C = 0.6562725f;

// w_c(λ) = M xyz(λ) D65(λ) every 5 nm from 380 to 780 nm: CIE 1931 2 degree observer, illuminant D65 and M from XYZ to
// linear Rec. 709, in 1 / um with integral w_c(λ) dλ = 1 per channel by trapezoids
// => a white light, D65, integrates to (1, 1, 1)
public static const float WAVELENGTH_WEIGHTS[243] = {
    0.0054747f, -0.0046569f, 0.032575f, 0.0093464f, -0.0079637f, 0.055773f, 0.018461f, -0.015794f, 0.11073f,
    0.041641f, -0.035775f, 0.25139f, 0.093493f, -0.080718f, 0.56742f, 0.15851f, -0.13765f, 0.97019f,
    0.30943f, -0.27083f, 1.9174f, 0.55218f, -0.48754f, 3.4689f, 0.95017f, -0.84802f, 6.0944f,
    1.4211f, -1.2893f, 9.452f, 1.7341f, -1.6063f, 12.128f, 2.0803f, -1.9881f, 15.687f,
    2.206f, -2.2012f, 18.477f, 2.0304f, -2.177f, 19.927f, 1.6343f, -2.0034f, 20.869f,
    0.99411f, -1.6263f, 20.578f, 0.20011f, -1.1141f, 19.721f, -0.6796f, -0.45403f, 17.776f,
    -1.6168f, 0.3786f, 14.715f, -2.5341f, 1.2754f, 11.865f, -3.3908f, 2.2146f, 9.1767f,
    -4.0375f, 3.0522f, 6.5951f, -4.613f, 3.8978f, 4.6459f, -5.4304f, 5.0121f, 3.3199f,
    -6.3777f, 6.3381f, 2.297f, -7.4414f, 7.9174f, 1.4539f, -8.3858f, 9.6011f, 0.66466f,
    -9.0168f, 11.24f, -0.044036f, -9.1775f, 12.632f, -0.58127f, -8.9755f, 13.915f, -0.9573f,
    -8.2529f, 14.862f, -1.2443f, -6.9213f, 15.039f, -1.4307f, -5.2917f, 14.909f, -1.5515f,
    -3.4322f, 14.705f, -1.6357f, -1.2719f, 14.244f, -1.6703f, 1.1517f, 13.322f, -1.6362f,
    3.7389f, 12.212f, -1.5692f, 6.4359f, 10.947f, -1.4773f, 9.1644f, 9.5477f, -1.364f,
    12.02f, 8.188f, -1.2545f, 14.787f, 6.7443f, -1.1311f, 16.723f, 5.0878f, -0.96561f,
    18.143f, 3.5702f, -0.80726f, 19.919f, 2.3627f, -0.69273f, 21.055f, 1.3137f, -0.58598f,
    21.39f, 0.4239f, -0.48298f, 20.993f, -0.23857f, -0.39412f, 19.822f, -0.68663f, -0.31502f,
    18.12f, -0.94125f, -0.24891f, 15.709f, -1.0202f, -0.19076f, 13.198f, -0.9892f, -0.14401f,
    11.24f, -0.93347f, -0.11133f, 9.3665f, -0.83821f, -0.085241f, 7.4125f, -0.70064f, -0.062832f,
    5.7123f, -0.56079f, -0.045867f, 4.4228f, -0.44653f, -0.033966f, 3.3449f, -0.34457f, -0.024825f,
    2.4931f, -0.26018f, -0.018081f, 1.8224f, -0.19216f, -0.01297f, 1.295f, -0.13767f, -0.0090757f,
    0.92929f, -0.099564f, -0.0064162f, 0.61836f, -0.066713f, -0.0042115f, 0.40212f, -0.043546f, -0.0027183f,
    0.28445f, -0.030872f, -0.0019144f, 0.20673f, -0.022461f, -0.0013883f, 0.15044f, -0.016345f, -0.0010103f,
    0.10942f, -0.011887f, -0.00073479f, 0.070997f, -0.0077135f, -0.00047679f, 0.045395f, -0.0049319f, -0.00030485f,
    0.034241f, -0.0037201f, -0.00022995f, 0.025576f, -0.0027787f, -0.00017176f, 0.018422f, -0.0020014f, -0.00012371f,
    0.013169f, -0.0014308f, -8.8439e-5f, 0.0083889f, -0.00091141f, -5.6337e-5f, 0.0053708f, -0.00058351f, -3.6068e-5f,
    0.0032828f, -0.00035666f, -2.2046e-5f, 0.0019601f, -0.00021296f, -1.3163e-5f, 0.0016894f, -0.00018354f, -1.1345e-5f,
    0.0014105f, -0.00015325f, -9.4725e-6f, 0.00097124f, -0.00010552f, -6.5224e-6f, 0.00066868f, -7.2649e-5f, -4.4906e-6f
};
// CDF of p(λ) at the nodes, p constant per bin with mass the mean of |w_r| + |w_g| + |w_b| at the bin's ends
public static const float WAVELENGTH_CDF[81] = {
    0.0f, 6.5109e-5f, 0.00018773f, 0.00045414f, 0.0010561f, 0.0021851f, 0.0043017f, 0.0082413f, 0.015215f,
    0.026492f, 0.042028f, 0.061835f, 0.085811f, 0.11225f, 0.1396f, 0.16643f, 0.1913f, 0.21376f,
    0.23379f, 0.252f, 0.26913f, 0.28513f, 0.30023f, 0.31536f, 0.33154f, 0.34944f, 0.36938f,
    0.39128f, 0.41529f, 0.44129f, 0.4684f, 0.49524f, 0.52063f, 0.54398f, 0.56476f, 0.58348f,
    0.60239f, 0.62285f, 0.64475f, 0.6681f, 0.69291f, 0.71846f, 0.74394f, 0.76952f, 0.79534f,
    0.82079f, 0.84549f, 0.86935f, 0.89192f, 0.91229f, 0.92987f, 0.94483f, 0.95753f, 0.96791f,
    0.97606f, 0.98237f, 0.98722f, 0.99086f, 0.99356f, 0.99551f, 0.99691f, 0.99788f, 0.99852f,
    0.99895f, 0.99925f, 0.99948f, 0.99964f, 0.99975f, 0.99983f, 0.99988f, 0.99991f, 0.99994f,
    0.99996238f, 0.9999759f, 0.99998453f, 0.99998996f, 0.99999324f, 0.99999553f, 0.99999748f, 0.99999897f, 1.0f
};
static const float WAVELENGTH_LEAST = 0.38f;
static const float WAVELENGTH_STEP = 0.005f;
// S(λ) at the nodes of WAVELENGTH_WEIGHTS, linear between them: 0 <= S_c <= 1, S_r + S_g + S_b = 1,
// integral w_c(λ) S_k(λ) dλ = 1 for c = k, else 0, minimizing sum_i |S(λ_i+1) - S(λ_i)|^2
public static const float SPECTRAL_PRIMARIES[243] = {
    0.028202f, 0.000001f, 0.971797f, 0.0282f, 0.0f, 0.9718f, 0.028193f, 0.0f, 0.971807f,
    0.028175f, 0.0f, 0.971825f, 0.028133f, 0.0f, 0.971867f, 0.028042f, 0.0f, 0.971958f,
    0.027864f, 0.0f, 0.972136f, 0.02753f, 0.0f, 0.97247f, 0.026928f, 0.0f, 0.973072f,
    0.025925f, 0.0f, 0.974075f, 0.024446f, 0.0f, 0.975554f, 0.022589f, 0.0f, 0.977411f,
    0.020686f, 0.0f, 0.979314f, 0.019396f, 0.0f, 0.980604f, 0.019726f, 0.0f, 0.980274f,
    0.023057f, 0.0f, 0.976943f, 0.028299f, 0.00549f, 0.966211f, 0.022768f, 0.045605f, 0.931627f,
    0.011818f, 0.113528f, 0.874654f, 0.001924f, 0.200379f, 0.797697f, 0.0f, 0.296925f, 0.703075f,
    0.0f, 0.40065f, 0.59935f, 0.0f, 0.507423f, 0.492577f, 0.0f, 0.612892f, 0.387108f,
    0.0f, 0.713114f, 0.286886f, 0.0f, 0.804214f, 0.195786f, 0.0f, 0.882209f, 0.117791f,
    0.0f, 0.943131f, 0.056869f, 0.0f, 0.983365f, 0.016635f, 0.0f, 1.0f, 0.0f,
    0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f,
    0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f,
    0.0f, 0.998556f, 0.001444f, 0.0f, 0.978926f, 0.021074f, 0.030285f, 0.929235f, 0.04048f,
    0.104472f, 0.846153f, 0.049375f, 0.21104f, 0.738975f, 0.049985f, 0.3382f, 0.617193f, 0.044607f,
    0.474207f, 0.490193f, 0.0356f, 0.608477f, 0.366411f, 0.025112f, 0.731855f, 0.253173f, 0.014972f,
    0.836879f, 0.156428f, 0.006693f, 0.918024f, 0.080531f, 0.001445f, 0.971943f, 0.028057f, 0.0f,
    0.9988f, 0.0012f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f,
    1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f,
    1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f,
    1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f,
    1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f,
    1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 0.999999f, 0.0f, 0.000001f,
    0.999999f, 0.0f, 0.000001f, 0.999999f, 0.0f, 0.000001f, 0.999998f, 0.000001f, 0.000001f,
    0.999998f, 0.000001f, 0.000001f, 0.999997f, 0.000001f, 0.000002f, 0.999995f, 0.000002f, 0.000003f,
    0.999993f, 0.000002f, 0.000005f, 0.999989f, 0.000004f, 0.000007f, 0.999984f, 0.000006f, 0.00001f,
    0.999979f, 0.000008f, 0.000013f, 0.999974f, 0.00001f, 0.000016f, 0.999973f, 0.000012f, 0.000015f,
    0.999967f, 0.000015f, 0.000018f, 0.999969f, 0.000015f, 0.000016f, 0.999962f, 0.000017f, 0.000021f
};

#ifdef FK_HAIR
// HAIR_WIDTHS and HAIR_TILTS scale the R lobe's width w and the cuticle tilt alpha per lobe
static const float HAIR_WIDTHS[4] = {1.0f, 0.5f, 2.0f, 2.0f};
static const float HAIR_TILTS[4] = {-2.0f, 1.0f, 4.0f, 0.0f};
#endif

public float3 normalize(float3 a) {
    __target_switch {
    case cuda: __intrinsic_asm "(($0) * make_float3(rnorm3df(($0).x, ($0).y, ($0).z)))";
    case wgsl: __intrinsic_asm "normalize($0)";
    default: return a * (1.0f / sqrt(dot(a, a)));
    }
}
public float inverseSqrt(float x) {
    __target_switch {
    case cuda: __intrinsic_asm "rsqrtf($0)";
    case wgsl: __intrinsic_asm "inverseSqrt($0)";
    default: return 1.0f / sqrt(x);
    }
}
[ForceInline] public float3 select(float3 f, float3 t, bool cond) { return select(cond, t, f); }
[ForceInline] public float3 select(float3 f, float3 t, bool3 cond) { return select(cond, t, f); }
[ForceInline] public float2 select(float2 f, float2 t, bool cond) { return select(cond, t, f); }
// A light's area over its triangle's of the same corners: 1, of a rectangle (w 1) 8, of an ellipse (w 2) 2 PI
[ForceInline] public float areaOver(uint w) { return select(select(1.0f, 8.0f, w == 1u), 2.0f * PI, w >= 2u); }
// Whether any surface of the scene has a feature: a constant a consumer's shader defines, true where it defines none
#define FEATURE(USED, GLSL, WGSL) [ForceInline] public bool USED() { \
    __target_switch { GLSL WGSL default: return true; } }
#define ON_GLSL(NAME) case glsl: __intrinsic_asm NAME;
// A macro before the generated text, whose PRELUDE makes it true where the consumer defines none
#define ON_HOST(PRELUDE, NAME) case cuda: case cpp: __requirePrelude(PRELUDE); __intrinsic_asm NAME;
#ifdef FK_RESTIR_PASSES
#define ON_WGSL(NAME) case wgsl: __intrinsic_asm NAME;
#else
#define ON_WGSL(NAME)
#endif
// On SPIR-V the importing module says so by its pipeline's constants: true alone would compile the sheen's and coat's tables
// into every scene, over half of a plain one's walk
#ifdef FK_NOISE_LINKED
extern public bool fkSheenUsed();
extern public bool fkVelvetUsed();
extern public bool fkAnisotropyUsed();
extern public bool fkTranslucencyUsed();
extern public bool fkCoatUsed();
extern public bool fkMixedMetalUsed();
#define ON_SPIRV(NAME) case spirv: return NAME();
#else
#define ON_SPIRV(NAME)
#endif
FEATURE(sheenUsed, ON_SPIRV(fkSheenUsed) ON_GLSL("(SHEEN)") ON_HOST("#ifndef FK_SHEEN\n#define FK_SHEEN true\n#endif\n", "(FK_SHEEN)"), ON_WGSL("(SHEEN)"))
FEATURE(velvetUsed, ON_SPIRV(fkVelvetUsed) ON_GLSL("(VELVET)") ON_HOST("#ifndef FK_VELVET\n#define FK_VELVET true\n#endif\n", "(FK_VELVET)"), )
FEATURE(anisotropyUsed, ON_SPIRV(fkAnisotropyUsed) ON_GLSL("(ANISOTROPY)") ON_HOST("#ifndef FK_ANISOTROPY\n#define FK_ANISOTROPY true\n#endif\n", "(FK_ANISOTROPY)"), ON_WGSL("(ANISOTROPY)"))
FEATURE(translucencyUsed, ON_SPIRV(fkTranslucencyUsed) ON_GLSL("(TRANSLUCENT)") ON_HOST("#ifndef FK_TRANSLUCENT\n#define FK_TRANSLUCENT true\n#endif\n", "(FK_TRANSLUCENT)"), ON_WGSL("(TRANSLUCENT)"))
FEATURE(coatUsed, ON_SPIRV(fkCoatUsed) ON_GLSL("(COAT)") ON_HOST("#ifndef FK_COAT\n#define FK_COAT true\n#endif\n", "(FK_COAT)"), ON_WGSL("(COAT)"))
// Whether a surface of several closures has a whole metal among them, which a mix's density then counts by the view
// (closuresLobes): no, where the consumer doesn't say so, as a scene without one pays for the text that never runs in it
[ForceInline] public bool mixedMetalUsed() {
    __target_switch {
    ON_SPIRV(fkMixedMetalUsed)
    ON_HOST("#ifndef FK_MIXED_METAL\n#define FK_MIXED_METAL false\n#endif\n", "(FK_MIXED_METAL)")
    default: return false;
    }
}
FEATURE(dispersiveUsed, , ON_WGSL("(DISPERSION)"))
FEATURE(lampsFeature, , ON_WGSL("(LAMPS)"))  // Point lights and lamps of an area
FEATURE(flatLampsFeature, , ON_WGSL("(FLAT_LAMPS)"))  // Lamps of an area or soft ones; without them all are balls
// Bumps lit as the relief they stand for: a constant on wgsl, elsewhere the scene's own word (reliefUsed)
[ForceInline] public bool reliefFeature() { __target_switch { ON_WGSL("(RELIEF)") default: return false; } }
// Whether some surface is rough and clear or a metal of anisotropy: a walk's consumer without any leaves out what their
// facets bounce on, so that a wrong no loses that light
#ifdef FK_NOISE_LINKED
extern public bool fkRoughGlassUsed();
#endif
[ForceInline] public bool roughGlassUsed() {
    __target_switch {
#ifdef FK_NOISE_LINKED
    case spirv: return fkRoughGlassUsed();
#endif
#ifdef FK_RESTIR_PASSES
    case cuda: __intrinsic_asm "fcptRoughGlassUsed()";
    case cpp: __intrinsic_asm "fcptRoughGlassUsed()";
#endif
    case glsl: __intrinsic_asm "(ROUGH_GLASS)";
    case wgsl: __intrinsic_asm "(ROUGH_GLASS)";
    default: return true;
    }
}
#ifdef FK_TOON
// Whether any surface's diffuse is rough; on CUDA the consumer's FK_ROUGH_DIFFUSE, true where it defines none, before the
// PTX, in which a roughness that is 0 everywhere still leaves the term
#ifdef FK_NOISE_LINKED
extern public bool fkRoughDiffuseUsed();
#endif
[ForceInline] func roughDiffuseUsed() -> bool {
    __target_switch {
#ifdef FK_NOISE_LINKED
    case spirv: return fkRoughDiffuseUsed();
#endif
    case cuda:
        __requirePrelude("#ifndef FK_ROUGH_DIFFUSE\n#define FK_ROUGH_DIFFUSE true\n#endif\n");
        __intrinsic_asm "(FK_ROUGH_DIFFUSE)";
    default: return true;
    }
}
#endif
// Whether some surface is a sheet of no thickness (isThin)
#ifdef FK_NOISE_LINKED
extern public bool fkThinUsed();
#endif
[ForceInline] public bool thinUsed() {
    __target_switch {
#ifdef FK_NOISE_LINKED
    case spirv: return fkThinUsed();
#endif
#ifdef FK_RESTIR_PASSES
    case cuda: __intrinsic_asm "fcptThinUsed()";
#endif
    case cpp: return true;
    default: return false;
    }
}
// Whether glass absorbs by its material all the way through it; not on CUDA, whose media absorb by their extinction
[ForceInline] public bool absorptiveUsed() {
    __target_switch {
#ifdef FK_RESTIR_PASSES
    case wgsl: __intrinsic_asm "(ABSORPTION)";
#endif
    case cpp: return true;
    default: return false;
    }
}
public float unshared(float x) {
    __target_switch {
    case wgsl: __intrinsic_asm "$0";
    default: return x;
    }
}
public float3 negate(float3 x) {
    __target_switch {
    case wgsl: __intrinsic_asm "(-$0)";
    default: return -x;
    }
}
public float3 mix(float3 e1, float3 e2, float e3) {
    __target_switch {
    case wgsl: __intrinsic_asm "mix($0, $1, $2)";
    default: return e1 * (1.0f - e3) + e2 * e3;
    }
}
public float sign(float e) {
    __target_switch {
    case wgsl: __intrinsic_asm "sign($0)";
    default: return select(select(0.0f, -1.0f, e < 0.0f), 1.0f, e > 0.0f);
    }
}
// n on w's side of the face, n itself where w runs along it
[ForceInline] public func facing(n: float3, w: float3) -> float3 { return select(n, negate(n), dot(n, w) < 0.0f); }
public uint insertBits(uint e, uint newbits, uint offset, uint count) {
    __target_switch {
    case wgsl: __intrinsic_asm "insertBits($0, $1, $2, $3)";
    default: return (e & ~(((1u << count) - 1u) << offset)) | ((newbits & ((1u << count) - 1u)) << offset);
    }
}

[CudaDeviceExport] public func rgb_to_greyscale(rgb: float3) -> float {
    return dot(rgb, float3(0.299, 0.587, 0.114));
}

[CudaDeviceExport] public func trowbridgeReitz(alpha: float, n: float3, h: float3) -> float {
    let numerator: float = alpha * alpha;
    let n_dot_h: float = dot(n, h);
    // D = alpha^2 / (PI * (n_dot_h^2 * (alpha^2 - 1) + 1)^2)
    // n_dot_h^2 * (alpha^2 - 1) + 1 = |h - n_dot_h * n|^2 + alpha^2 * n_dot_h^2, not 1 - n_dot_h^2 of the rounded cosine,
    // whose steps of 1.2e-7 are 12 times alpha^2 at roughness 0.01: one facet, met from both sides, had two densities
    // => D = numerator / max(PI * denom^2, LEAST_NORMAL), finite as alpha -> 0
    let across: float3 = h - n_dot_h * n;
    let denom: float = dot(across, across) + numerator * n_dot_h * n_dot_h;
    return numerator / max(PI * denom * denom, LEAST_NORMAL);
}

// Smith masking of GGX
// G1 = 2 * n_dot_x / (n_dot_x + sqrt(alpha^2 + (1 - alpha^2) * n_dot_x^2))
// alpha = 0 => G1 = 1
[CudaDeviceExport] public func smithG1(alpha: float, n_dot_x: float) -> float {
    // A smooth surface masks nothing
    if (!(alpha > 0.0f)) {
        return 1.0f;
    }
    let alpha_sq: float = alpha * alpha;
    return 2.0f * n_dot_x / (n_dot_x + sqrt(alpha_sq + (1.0f - alpha_sq) * n_dot_x * n_dot_x));
}

[CudaDeviceExport] public func fresnel(cos_theta: float, eta_i: float, eta_o: float) -> float {
    // Compute sini using Snell's law
    let sin_theta = sqrt(max(0.0f, 1.0f - cos_theta * cos_theta));
    let sin_psi = (eta_i / eta_o) * sin_theta;
    // Total internal reflection
    var kr: float = 1.0f;
    if (sin_psi < 1.0f) {
        // Index-matched: no bend, so cos_psi is cos_theta exactly, lest rounding near grazing reflect
        let cos_psi = select(sqrt(max(0.0f, 1.0f - sin_psi * sin_psi)), cos_theta, eta_i == eta_o);
        // cos = abs(cosi);
        let Rs = ((eta_o * cos_theta) - (eta_i * cos_psi)) / ((eta_o * cos_theta) + (eta_i * cos_psi));
        let Rp = ((eta_i * cos_theta) - (eta_o * cos_psi)) / ((eta_i * cos_theta) + (eta_o * cos_psi));
        kr = (Rs * Rs + Rp * Rp) / 2.0f;
    }

    return kr;
}

// Sampling the GGX VNDF (Heitz 2018, Listing 1)
// Output Ne: normal sampled with PDF D_Ve(Ne) = G1(Ve) * max(0, dot(Ve, Ne)) * D(Ne) / Ve.z
[CudaDeviceExport] public func sampleGGXVNDF(Ve: float3, alpha: float, U1: float, U2: float) -> float3 {
    // The Ve argument is the view direction in tangent space, where the normal is (0, 0, 1).
    // Section 3.2: transforming the view direction to the hemisphere configuration.
    let Vh: float3 = normalize(float3(alpha * Ve.x, alpha * Ve.y, Ve.z));
    // Section 4.1: orthonormal basis (with special case if cross product is zero).
    let lensq: float = Vh.x * Vh.x + Vh.y * Vh.y;
    let T1: float3 = select(float3(1.0f, 0.0f, 0.0f), float3(-Vh.y, Vh.x, 0.0f) * inverseSqrt(lensq), lensq > 0.0f);
    let T2: float3 = cross(Vh, T1);
    // Section 4.2: parameterization of the projected area.
    let r: float = sqrt(U1);
    let phi: float = 2.0 * PI * U2;
    let t1: float = r * cos(phi);
    var t2: float = r * sin(phi);
    let s: float = 0.5 * (1.0 + Vh.z);
    t2 = (1.0 - s) * sqrt(max(0.0, 1.0 - t1 * t1)) + s * t2;
    // Section 4.3: reprojection onto hemisphere.
    let Nh: float3 = t1 * T1 + t2 * T2 + sqrt(max(0.0, 1.0 - unshared(t1) * unshared(t1) - t2 * t2)) * Vh;
    // Section 3.4: transforming the normal back to the ellipsoid configuration.
    return normalize(float3(alpha * Nh.x, alpha * Nh.y, max(0.0, Nh.z)));
}

// Corresponding PDF is: pdf = cos(theta) / PI
[CudaDeviceExport] public func sampleCosWeightedHemisphere(random_1: float, random_2: float) -> float3 {
    let r = sqrt(random_1);
    let theta: float = 2.0f * PI * random_2;
    let x = r * cos(theta);
    let z = r * sin(theta);
    let y = sqrt(max(0.0f, 1.0f - x * x - z * z));
    return float3(x, y, z);
}

// Some tangent of n
[ForceInline] func tangentOf(n: float3) -> float3 {
    var a: float3 = float3(0.0, 1.0, 0.0);
    if (abs(dot(n, a)) > 1.0f - BIAS) {
        a = float3(1.0, 0.0, 0.0);
    }
    return normalize(cross(n, a));
}
[CudaDeviceExport] public func tangentToWorld(v: float3, n: float3) -> float3 {
    let tangent: float3 = tangentOf(n);
    let bitangent: float3 = cross(n, tangent);
    return v.x * tangent + v.y * n + v.z * bitangent;
}

[CudaDeviceExport] public func worldToTangent(v: float3, n: float3) -> float3 {
    let tangent: float3 = tangentOf(n);
    let bitangent: float3 = cross(n, tangent);
    return float3(dot(v, tangent), dot(v, n), dot(v, bitangent));
}

// t projected off n, any perpendicular where t lies along n
[ForceInline] func perpendicular(t: float3, n: float3) -> float3 {
    let projected: float3 = t - n * dot(n, t);
    if (dot(projected, projected) > 0.0f) {
        return normalize(projected);
    }
    return normalize(tangentToWorld(float3(1.0f, 0.0f, 0.0f), n));
}

// Tangent frame of the normal map from the triangle's edges and UV deltas
[CudaDeviceExport] public func normalMapTBN(p0: float3, p1: float3, p2: float3, uv0: float2, uv1: float2, uv2: float2, n: float3) -> float3x3 {
    let e1: float3 = p1 - p0;
    let e2: float3 = p2 - p0;
    let duv1: float2 = uv1 - uv0;
    let duv2: float2 = uv2 - uv0;
    let det: float = duv1.x * duv2.y - duv1.y * duv2.x;
    let inv_det: float = 1.0f / det;
    var t: float3 = (e1 * duv2.y - e2 * duv1.y) * inv_det;
    let b_geom: float3 = (e2 * duv1.x - e1 * duv2.x) * inv_det;

    // Gram-Schmidt: make tangent perpendicular to interpolated normal.
    t = perpendicular(t, n);
    // T runs along u, B against v, up the image, on mirrored mappings too, where the frame is left-handed
    let b: float3 = cross(n, t);

    return float3x3(t, select(b, negate(b), dot(b, b_geom) > 0.0f), n);
}

[CudaDeviceExport] public func tangentToWorldNormalMap(v: float3, tbn: float3x3) -> float3 {
    return mul(v, tbn);
}

// Tangent of the angle between a face's normal and a corner's of any length: 0 where they are alike, where an acos of
// their cosine, 1 - 2^-24 by rounding, gives 3.5e-4
[ForceInline] func tilt(geometry_n: float3, n: float3) -> float {
    return length(cross(geometry_n, n)) / max(abs(dot(geometry_n, n)), LEAST_NORMAL);
}

// Offset along the smooth normal to prevent unnatural hard shadow / reflection borders due to the difference
// between the smooth normal and geometry
[CudaDeviceExport] public func geometryOffset(t0: float3, t1: float3, t2: float3, n0: float3, n1: float3, n2: float3, geometry_n: float3, uvw: float3, position: float3) -> float {
    let edge1: float3 = t1 - t0;
    let edge2: float3 = t2 - t0;
    let edge3: float3 = t2 - t1;
    let min_edge_length: float = min(length(edge1), min(length(edge2), length(edge3)));
    let diffs: float3 = float3(distance(position, t0), distance(position, t1), distance(position, t2));
    // At most that of 38 degrees
    let angle_tan: float3 = min(float3(tilt(geometry_n, n0), tilt(geometry_n, n1), tilt(geometry_n, n2)),
        float3(PI * 0.25f));
    // Keep geometry offset within reasonable range
    return clamp(dot(diffs * angle_tan, uvw), 0.0f, min_edge_length * 0.125f);
}

// Lets light through: rays leave from the hit, not lifted
[CudaDeviceExport] public func passesLight(transmission: float, translucent: float3) -> bool {
    return transmission > 0.0f || rgb_to_greyscale(translucent) > 0.0f;
}

// Each lobe toward out_dir: its throughput and PDF_lobe in the diffuse, refraction, reflection, sheen, toon and coat
// slots, PDF_lobe = 0 where it doesn't reach out_dir
// out_dir across the face (refracted): the refraction, and the diffuse where translucent through the shading normal
// otherwise: the diffuse, but where translucent through the shading normal, the reflection, the sheen, the toon and the
// coat
// as throughput = BSDF_lobe * n_dot_l / PDF_lobe
// => BSDF * n_dot_l = sum throughput * PDF_lobe
[CudaDeviceExport] public func BSDF(in_dir: float3, out_dir: float3, n: float3, HELD_MAT material: Material, eta_i: float,
    eta_o: float, refracted: bool, facets: Facets, random_state: uint, out throughputs: float3[6], out pdfs: float[6]) {
    let v: float3 = negate(in_dir);
    let n_dot_v: float = dot(n, v);
    let n_i: float3 = facing(n, v);
    let n_i_dot_l: float = dot(n_i, out_dir);
    let translucent: bool = translucencyUsed() && rgb_to_greyscale(material.translucent) > 0.0f;
    let through: bool = dot(n, out_dir) * n_dot_v < 0.0f;
    // Directions a lobe can't sample carry no throughput
    throughputs = {};
    pdfs = {};
    // Refracted, the refraction and the diffuse of a translucent surface alone leave
    if (refracted && !(translucent && through) && !(material.transmission > 0.0f)) {
        return;
    }
    let alpha: float = material.roughness * material.roughness;
    let frame: AnisotropicFrame = anisotropicFrame(material, n_i);
    let sheen_profile: SheenProfile = sheenProfile(v, n_i, material);
    let coat_frame: CoatFrame = coatFrame(material, n_i);
#ifdef FK_TOON
    let toon: bool = isToon(material);
#else
    let toon: bool = false;
#endif
    // The coat where the vertex drew a microfacet of it
    let coated: bool = coatUsed() && material.coat > 0.0f && dot(facets.coat_h, facets.coat_h) > 0.0f;
    // The lobes reaching out_dir
    let diffuse_on: bool = (translucent && through) == refracted;
    let toon_on: bool = !refracted && toon;
    let coat_on: bool = !refracted && coated;
    // out_dir's half vector, facing n_i: refractive half-vector (eq. 16) refracted, else reflective half-vector
    var ggx_n: float3 = float3(0.0f);
    if (refracted) {
        ggx_n = crossedHalf(v, out_dir, n_i, eta_i, eta_o, material);
    } else {
        ggx_n = reflectedHalf(in_dir, out_dir);
    }
    // Coat: its own microfacet out_dir's reflective one, over the vertex's half vector
    let coat_n: float3 = select(float3(0.0f), ggx_n, coat_on);
    let w: Weights = lobeWeights(in_dir, v, n_i, facets, ggx_n, coat_n, frame, sheen_profile,
        coat_frame, material, eta_i, eta_o);
    // Diffuse
    if (diffuse_on && w.p_diffuse > 0.0f) {
        pdfs[0] = diffusePDF(n_i_dot_l, abs(n_dot_v), material, w);
        throughputs[0] = diffuseBSDF(out_dir, v, n_i, material, w);
    }
    // The VNDF's density of the half vector for the refraction and the reflection alone, where its lobe has a share
    if (select(w.p_reflect, w.p_refract, refracted) > 0.0f) {
        let pdf_h: float = vndfPDF(v, ggx_n, n_i, abs(n_dot_v), alpha, frame, w.v_dot_h);
        if (refracted) {
            // Refraction
            pdfs[1] = refractPDF(dot(out_dir, ggx_n), pdf_h, w, eta_i, eta_o);
            if (isThin(material)) pdfs[1] = thinPDF(v, out_dir, n_i, alpha, frame, w);
            throughputs[1] = refractBSDF(maskingG1(out_dir, n_i, -1.0f, alpha, frame), material, w);
        } else {
            // Reflection at out_dir's reflective half vector
            pdfs[2] = reflectPDF(pdf_h, w);
            throughputs[2] = reflectBSDF(maskingG1(out_dir, n_i, 1.0f, alpha, frame), w);
        }
        if (bouncesOn(material, eta_i, eta_o)) {
            // The chance to leave from the facet's height is in the density, as sampleBSDF draws it
            var carried: float3;
            let leaves: float = glassLeaving(w, random_state, v, out_dir, n_i, alpha, frame, refracted, carried);
            pdfs[1] *= leaves;
            pdfs[2] *= leaves;
            throughputs[1] = refractBSDF(1.0f, material, w);
            throughputs[2] = reflectBSDF(1.0f, w) * carried;
            if (!refracted && w.p_reflect > 0.0f && metalLayered(material, w.gloss < 0.0f))
                throughputs[2] += w.brushed * ((metalUnder(v, out_dir, n_i, w.mean, coldCopy(material)) - 1.0f) / w.p_reflect);
        }
    }
    // Sheen
    if (!refracted && w.p_sheen_velvet > 0.0f) {
        pdfs[3] = sheenVelvetPDF(n_i_dot_l, abs(n_dot_v), w);
        throughputs[3] = sheenVelvetBSDF(out_dir, v, ggx_n, n_i, material, w);
    }
#ifdef FK_TOON
    // Toon
    if (toon_on && w.p_toon > 0.0f) {
        let profile: ToonProfile = toonProfile(v, n_i, material);
        pdfs[4] = toonPDF(out_dir, n_i, profile, w);
        throughputs[4] = toonBSDF(out_dir, n_i, profile, w);
    }
#endif
    // Coat
    if (coat_on && w.p_coat > 0.0f) {
        pdfs[5] = coatPDF(v, coat_n, coat_frame, w);
        throughputs[5] = coatBSDF(w);
    }
}

// BSDF * n_dot_l toward a light from BSDF's lobes, those that don't reach it left out, each weighed against a light
// sample's density where weigh, not for a delta light's or one no BSDF sample competes with
// radiance = L / PDF_light
// Per lobe: w_power = PDF_light^2 / (PDF_light^2 + PDF_lobe^2)
// => throughput * PDF_lobe / PDF_light * w_power = throughput * PDF_lobe / (PDF_light * (1 + (PDF_lobe / PDF_light)^2))
// Delta lights or no competing BSDF sample: w_power = 1
[CudaDeviceExport] public func lobeSum(__constref throughputs: float3[6], __constref pdfs: float[6], density: float,
    weigh: bool) -> float3 {
    var f: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) {
            if (weigh) {
                let ratio: float = pdfs[i] / density;
                f += throughputs[i] * pdfs[i] / (1.0f + ratio * ratio);
            } else {
                f += throughputs[i] * pdfs[i];
            }
        }
    }
    return f;
}

// Half vector from the VNDF, an anisotropic material's in its frame
[CudaDeviceExport] public func sampleHalfVector(v: float3, n_i: float3, alpha: float, frame: AnisotropicFrame,
    inout random_state: uint, first: uint) -> float3 {
    return halfVector(v, n_i, alpha, frame, drawPair(random_state, first));
}

// sampleHalfVector's by the random numbers random_h, v above n_i or, between the facets, below
[ForceInline] func halfVector(v: float3, n_i: float3, alpha: float, frame: AnisotropicFrame,
    random_h: float2) -> float3 {
    // One tangent frame (tangent, n_i x tangent, n_i): the anisotropic frame's, else one about n_i, isotropic
    var tangent: float3 = frame.tangent;
    var alphas: float2 = frame.alphas;
    if (!(frame.alphas.x > 0.0f)) {
        tangent = tangentOf(n_i);
        alphas = float2(alpha);
    }
    // Stretch Ve to alpha = 1, sample the isotropic VNDF, unstretch
    let Ve: float3 = anisotropicLocal(v, tangent, n_i);
    let Nh: float3 = sampleGGXVNDF(float3(alphas.x * Ve.x, alphas.y * Ve.y, Ve.z), 1.0f, random_h.x,
        random_h.y);
    let h: float3 = normalize(float3(alphas.x * Nh.x, alphas.y * Nh.y, Nh.z));
    return h.x * tangent + h.y * cross(n_i, tangent) + h.z * n_i;
}

#ifdef FK_TOON
// Toon of mark (w, w * Size, w * Smooth), glossy for w < 0
// a = Size * PI / 2, s = Smooth * PI / 2, b = min(a + s, PI / 2)
// K = 2 * PI * G(b), W = 2 * PI * H(b) glossy, R = 2 * n_dot_v * n - v
[CudaDeviceExport] public func toonProfile(v: float3, n_i: float3, material: Material) -> ToonProfile {
    let glossy: bool = material.toon.x < 0.0f;
    let a: float = clamp(material.toon.y / material.toon.x, 1e-5f, 1.0f) * PI / 2.0f;
    let s: float = clamp(material.toon.z / material.toon.x, 0.0f, 1.0f) * PI / 2.0f;
    let b: float = min(a + s, PI / 2.0f);
    // view = P(theta_v)
    let view: float = toonP(angleTo(n_i, v), a, s);
    var axis: float3 = n_i;
    if (glossy) {
        axis = normalize(2.0f * dot(n_i, v) * n_i - v);
    }
    return ToonProfile(glossy, a, s, b, 2.0f * PI * toonIntegral(b, a, s, glossy), view, axis);
}
// A toon of mark w != 0
[ForceInline] public func isToon(material: Material) -> bool {
    return abs(material.toon.x) > 0.0f;
}
// The angle between two directions, by its sine too, as the cosine of one under 3e-4 rounds to 1
[ForceInline] func angleTo(a: float3, b: float3) -> float { return atan2(length(cross(a, b)), dot(a, b)); }
// P(t) = 1 below a, 1 - (t - a) / s up to a + s, 0 beyond
[CudaDeviceExport] public func toonP(t: float, a: float, s: float) -> float {
    return select(max(1.0f - (t - a) / max(s, BIAS), 0.0f), 1.0f, t < a);
}
// G(t) = integral_0^t P cos sin = sin(min(t, a))^2 / 2 + (1 + a / s) * (cos(2a) - cos(2t)) / 4
//      - ((sin(2t) / 8 - t * cos(2t) / 4) - (sin(2a) / 8 - a * cos(2a) / 4)) / s beyond a
// H(t) = integral_0^t P sin = 1 - cos(min(t, a)) + (1 + a / s) * (cos(a) - cos(t))
//      - ((sin(t) - t * cos(t)) - (sin(a) - a * cos(a))) / s beyond a, glossy
[CudaDeviceExport] public func toonIntegral(t: float, a: float, s: float, glossy: bool) -> float {
    // 1 - cos(x) = 2 * sin(x / 2)^2, no 0 for the least toon
    let half: float = sin(min(t, a) / 2.0f);
    var integral: float = select(sin(min(t, a)) * sin(min(t, a)) / 2.0f, 2.0f * half * half, glossy);
    if (t > a && s > 0.0f) {
        if (glossy) integral += (1.0f + a / s) * (cos(a) - cos(t)) - ((sin(t) - t * cos(t)) - (sin(a) - a * cos(a))) / s;
        else integral += (1.0f + a / s) * (cos(2.0f * a) - cos(2.0f * t)) / 4.0f
            - ((sin(2.0f * t) / 8.0f - t * cos(2.0f * t) / 4.0f) - (sin(2.0f * a) / 8.0f - a * cos(2.0f * a) / 4.0f))
            / s;
    }
    return integral;
}
#endif

// Without what its inner face returns, which the weights alone read
[ForceInline] func coatFace(HELD_MAT material: Material, n: float3) -> CoatFrame {
    var frame: CoatFrame = CoatFrame(float3(0.0f), 0.0f, 0.0f, 0.0f);
    if (coatUsed() && material.coat > 0.0f) {
        let given: bool = dot(material.coat_normal, material.coat_normal) > 0.0f;
        var n_c: float3 = n;
        if (given) {
            n_c = normalize(material.coat_normal);
        }
        let ior: float = max(material.coat_ior, 1.01f);
        frame = CoatFrame(facing(n_c, n), material.coat_roughness * material.coat_roughness, ior, 0.0f);
    }
    return frame;
}
[CudaDeviceExport] public func coatFrame(material: Material, n: float3) -> CoatFrame {
    var frame: CoatFrame = coatFace(material, n);
    if (coatUsed() && material.coat > 0.0f) frame.inner = coatInner(frame.ior);
    return frame;
}

// A layer returns r of the light on it, of which what lies above passes o and sends the rest back to it:
// out = r * o * A, below = (1 - r) * A, A = sum_k (r * (1 - o))^k = 1 / (1 - r * (1 - o)), out + below = 1
[ForceInline] func layerAgain(r: float3, o: float3) -> float3 {
    return 1.0f / max(1.0f - r * (1.0f - o), float3(BIAS));
}

// One half vector ggx_n's dielectric terms
[ForceInline] func halfTerms(in_dir: float3, v: float3, n_i: float3, ggx_n: float3, frame: AnisotropicFrame,
    material: Material, eta_i: float, eta_o: float, f0: float, eta_level: float, over: float3, layered: bool) -> HalfTerms {
    // Calculate shared half vector dot products
    let v_dot_h: float = dot(ggx_n, v);
    // F_dielectric = specular_tint * F0 + (1 - specular_tint * F0) * (F(eta_level) - F0) / (1 - F0)
    // F_dielectric = 1 past total internal reflection: eta_i^2 * (1 - v_dot_h^2) >= eta_o^2
    let total: bool = eta_i * eta_i * (1.0f - v_dot_h * v_dot_h) >= eta_o * eta_o;
    // From the denser side by the angle the light has outside, as F is the same both ways along a path:
    // cos_outside = sqrt(1 - (eta_i / eta_o)^2 * (1 - v_dot_h^2))
    var cosine: float = abs(v_dot_h);
    if (eta_i > eta_o) cosine = sqrt(max(1.0f - eta_i * eta_i / (eta_o * eta_o) * (1.0f - v_dot_h * v_dot_h), 0.0f));
    let F_level: float = fresnel(cosine, 1.0f, eta_level);
    let F_dielectric: float3 = select(material.specular_tint * f0 + (1.0f - material.specular_tint * f0)
        * (F_level - f0) / (1.0f - f0), float3(1.0f), total);
    // Try refraction through the properly oriented half vector, where the material transmits short of total internal
    // reflection
    var refracted: float3 = float3(0.0f);
    if (material.transmission > 0.0f && !total) {
        let eta: float = eta_i / eta_o;
        refracted = normalize(refract(in_dir, ggx_n, eta));
    }
    // The reflection returns F_dielectric * G1_l, G1_l its masking toward reflect(in_dir, ggx_n): the diffuse's, the layers'
    // and what a round metal loses, 1 - G1_l
    var G1_l: float = 0.0f;
    if (layered || material.metallic > 0.0f || material.transmission < 1.0f) {
        G1_l = maskingG1(reflect(in_dir, ggx_n), n_i, 1.0f, material.roughness * material.roughness, frame);
    }
    // A thin sheet's reflection is a closure of its own beside it
    if (isThin(material)) {
        return HalfTerms(v_dot_h, thinned(reflect(in_dir, ggx_n), n_i), float3(0.0f), G1_l, over);
    }
    return HalfTerms(v_dot_h, refracted, F_dielectric, G1_l, over);
}

// The coat at one microfacet coat_h
[ForceInline] func coatLayer(in_dir: float3, v: float3, n_i: float3, coat_h: float3, coat_frame: CoatFrame,
    row: SheenRow, material: Material, eta_i: float, eta_o: float) -> CoatLayer {
    // Coat: under the sheen, over the base lobes at coat_h
    // f_c: coatFresnel's, behind the coat its other face's
    // => coat = material.coat * f_c, behind * coat_tint^2 crossing the coat in and out
    // Each lobe under it: mix(1, (1 - f_c) * its way, material.coat)
    // gloss: its mirrored light crosses twice: coat_tint^2, less what layersOver takes
    // metal, diffuse: returned by the coat's inner face again and again: coatSeries of the metal's albedo, the diffuse's
    // through: refracted, crossing once: coat_tint
    // down, the diffuse leaving behind, translucent: coat_tint / (1 - coat_tint^2 * albedo * R_i)
    // White of albedo b, translucent 1 - b: b * (1 - R_i) / (1 - b * R_i) + (1 - b) / (1 - b * R_i) = 1
    var layer: CoatLayer = CoatLayer(float3(0.0f), float3(1.0f), float3(1.0f), float3(1.0f), float3(1.0f), float3(1.0f), float3(1.0f));
    if (coatUsed() && material.coat > 0.0f && dot(coat_h, coat_h) > 0.0f) {
        let behind: bool = eta_i > eta_o;
        // A thin sheet bends no light toward the coat behind it, which meets it from the air
        let f_c: float = coatFresnel(in_dir, v, coat_h, coat_frame, select(eta_i, 1.0f, isThin(material)), behind);
        let tint2: float3 = material.coat_tint * material.coat_tint;
        // Under a sheen: out and below of layerAgain
        var over: float3 = float3(1.0f);
        if (row.on && !behind) over = sheenPass(dot(n_i, reflect(in_dir, coat_h)), row, material);
        let again: float3 = layerAgain(float3(material.coat * f_c), over);
        let under: float3 = (1.0f - material.coat) * again;
        layer.under = under;
        let crossed: float3 = material.coat * (1.0f - f_c) * again;
        layer.coat = material.coat * f_c * over * again * select(float3(1.0f), tint2, behind);
        layer.gloss = under + crossed * select(tint2, float3(1.0f), behind);
        layer.metal = under + crossed;
        layer.diffuse = layer.metal;
        layer.down = layer.metal;
        layer.through = under + crossed * material.coat_tint;
        if (!behind) {
            if (material.metallic > 0.0f) layer.metal = under + crossed * coatSeries(coat_frame, material, metalMean(material));
            layer.diffuse = under + crossed * coatSeries(coat_frame, material, coatDiffuse(material));
            layer.down = under + crossed * material.coat_tint / (1.0f - tint2 * coatDiffuse(material) * coat_frame.inner);
        }
    }
    return layer;
}

// Schlick's rise toward grazing with Hoffman's F82 edge tint, as Blender's Principled metal: mu_82 = 1 / 7, the
// cosine of about 82 degrees where mu * (1 - mu)^6 peaks, so the tint sets F there exactly
// F_s(mu) = albedo + (1 - albedo) * (1 - mu)^5, mu = |v.h|
// g(mu) = mu * (1 - mu)^6 / (mu_82 * (1 - mu_82)^6), 1 at mu_82
// F_metal(mu) = F_s(mu) - (1 - specular_tint) * F_s(mu_82) * g(mu)
// => F_metal(mu_82) = specular_tint * edge, edge = F_s(mu_82) = albedo + (1 - albedo) * 6^5 / 7^5
// Clamped: the dip takes a dark metal of a low tint below 0 past mu_82, a tint above 1 above 1
// => F_metal = clamp(albedo + (1 - albedo) * (1 - mu)^5 - (1 - specular_tint) * edge * 7^7 / 6^6 * mu * (1 - mu)^6,
//    0, 1)
[ForceInline] func metalFresnel(material: Material, v_dot_h: float) -> float3 {
    let mu_h: float = min(abs(v_dot_h), 1.0f);
    let grazing: float = (1.0f - mu_h) * (1.0f - mu_h);
    let edge: float3 = material.albedo + (1.0f - material.albedo) * (7776.0f / 16807.0f);
    return clamp(material.albedo + (1.0f - material.albedo) * grazing * grazing * (1.0f - mu_h)
        - (1.0f - material.specular_tint) * edge * mu_h * grazing * grazing * grazing * (823543.0f / 46656.0f),
        float3(0.0f), float3(1.0f));
}

// What a round metal sends evenly: bare, and under a coat, by its inner face's even light
struct Rebound {
    float3 even;
    float3 coated;
};

// The lobes' weights and shares of one half vector's terms under one coat layer, over lobeWeights' terms free of both
[ForceInline] func facetWeights(half: HalfTerms, layer: CoatLayer, layered: bool, material: Material, scale: float3,
    sheen_component: float, toon_component: float, rebound: Rebound, sheen: float3, toon: float3, lit: float3)
    -> Weights {
    let coat_weight: float3 = scale * layer.coat;
    let coat_component: float = rgb_to_greyscale(coat_weight);
    // Only a metal evaluates it: mix() weighs it by metallic, 0 elsewhere
    var F_metal: float3 = float3(0.0f);
    if (material.metallic > 0.0f) {
        F_metal = metalFresnel(material, half.v_dot_h);
    }
    // A dielectric's under what lies above it: out and below of layerAgain, r = F_dielectric * G1_l, glass's own r
    // F_dielectric, as what its facets stop bounces on (bounceOn), times coat_tint^2 of a coat, which what comes back
    // crosses twice
    var again: float3 = float3(1.0f);
    var clear: float3 = float3(1.0f);
    var F_gloss: float3 = half.F_dielectric;
    var F_clear: float3 = half.F_dielectric;
    if (layered) {
        let crossed: float3 = select(float3(1.0f), material.coat_tint * material.coat_tint, coatUsed() && material.coat > 0.0f);
        again = layerAgain(half.F_dielectric * half.G1_l * crossed, half.over);
        if (material.transmission > 0.0f) clear = layerAgain(half.F_dielectric * crossed, half.over);
        F_clear *= half.over * layer.gloss * clear;
        F_gloss = mix(F_gloss * half.over * layer.gloss * again, F_clear, material.transmission);
    }
    var F: float3 = mix(F_gloss, F_metal * layer.metal * lit, material.metallic) * scale;
    let brushed: float3 = select(0.0f, material.metallic, brushedMetal(material)) * F_metal * layer.metal * scale;
    let F_greyscale: float = rgb_to_greyscale(F);
    // BSDF weights (these are artistic choices to balance the lobes)
    let reflect_weight: float = 1.0f;
    // => diffuse_weight = 1 - F_dielectric * G1_l, the rest of what it receives
    let received: float3 = (1.0f - material.transmission) * (1.0f - material.metallic)
        * (1.0f - half.F_dielectric * half.G1_l) * again * scale;
    let diffuse_weight: float3 = received * layer.diffuse;
    var translucent_weight: float3 = float3(0.0f);
    let refract_weight: float3 = material.transmission * (1.0f - material.metallic) * (1.0f - half.F_dielectric) * clear
        * scale * layer.through;
    // What this half vector's facet loses comes back whole: drawn by F * G1_l and it, white's every draw weighs
    // G1_l + (1 - G1_l) = 1. Glass draws by F, as what its facets stop bounces on
    let rebound_weight: float3 = rebound.even * max(1.0f - half.G1_l, 0.0f) * scale * layer.under;
    var coated_weight: float3 = float3(0.0f);
    if (coatUsed() && material.metallic > 0.0f)
        coated_weight = rebound.coated * max(1.0f - half.G1_l, 0.0f) * scale * (layer.metal - layer.under);
    let round: bool = material.metallic > 0.0f && !(material.transmission * (1.0f - material.metallic) > 0.0f)
        && !brushedMetal(material);
    // Add fresnel term for improved sampling performance
    let reflect_component: float = max(reflect_weight * F_greyscale * select(1.0f, half.G1_l, round), 0.0f);
    var diffuse_component: float = max(rgb_to_greyscale(diffuse_weight), 0.0f) + rgb_to_greyscale(rebound_weight);
    if (coatUsed() && material.metallic > 0.0f) diffuse_component += rgb_to_greyscale(coated_weight);
    var share: float = select(0.0f, translucentShare(material), translucencyUsed());
    if (share > 0.0f) {
        translucent_weight = received * layer.down;
        // Its two sides' weights by translucentShare, a round metal's rebounces in front alone
        let back: float = max(rgb_to_greyscale(translucent_weight), 0.0f) * share;
        diffuse_component = max(rgb_to_greyscale(diffuse_weight), 0.0f) * (1.0f - share) + rgb_to_greyscale(rebound_weight + coated_weight)
            + back;
        share = select(1.0f, back / diffuse_component, diffuse_component > 0.0f);
    }
    let refract_component: float = max(rgb_to_greyscale(refract_weight) * sign(length(half.refracted)), 0.0f);
    // p_sheen_velvet = min(sheen_component, 1), 1 without base lobes
    // p_lobe = lobe_component / base_component * (1 - p_sheen_velvet)
#ifdef FK_TOON
    let base_component: float = reflect_component + diffuse_component + refract_component + toon_component
        + coat_component;
#else
    let base_component: float = reflect_component + diffuse_component + refract_component + coat_component;
#endif
    let p_sheen_velvet: float = select(min(sheen_component, 1.0f), 1.0f,
        sheen_component > 0.0f && !(base_component > 0.0f));
    let base_component_inv: float = (1.0f - p_sheen_velvet) / max(base_component, LEAST_NORMAL);
    let p_diffuse: float = diffuse_component * base_component_inv;
    let p_reflect: float = reflect_component * base_component_inv;
    let p_refract: float = refract_component * base_component_inv;
    return Weights(half.v_dot_h, half.refracted, F, reflect_weight, diffuse_weight, refract_weight, p_diffuse,
        p_reflect, p_refract, p_sheen_velvet, toon_component * base_component_inv, sheen, toon, coat_weight,
        coat_component * base_component_inv, share, rebound_weight, coated_weight, 0.0f, float3(0.0f), translucent_weight,
        F_clear * (material.transmission * (1.0f - material.metallic)) * scale + brushed, brushed, 0.0f, half.over, float3(0.0f));
}

// The lobes' weights seen from in_dir with every half vector and coat microfacet the normal's: each lobe's albedo, as
// a renderer's denoising guides take them (Cycles' closure albedos): diffuse_weight * albedo, F, refract_weight *
// albedo, sheen, coat
[CudaDeviceExport] public func normalWeights(in_dir: float3, n: float3, material: Material, eta_i: float, eta_o: float)
    -> Weights {
    let v: float3 = negate(in_dir);
    let n_i: float3 = facing(n, v);
    let coat_frame: CoatFrame = coatFrame(material, n_i);
    let coat_h: float3 = select(float3(0.0f), coat_frame.normal, coatUsed() && material.coat > 0.0f);
    // A guide's metal keeps the first bounce and the even lobe, by which its albedo stays under 1
    return weightsOf<false>(in_dir, v, n_i, facetsAt(in_dir, n_i, n_i, coat_h, material, coat_frame), n_i, coat_h, anisotropicFrame(material, n_i),
        sheenProfile(v, n_i, material), coat_frame, material, eta_i, eta_o);
}

// What a gloss or a coat of sqrt(F0) r and alpha a returns of the light at cosine mu, from either side as its lobe is
// reciprocal, F * G1 averaged over the visible normals, and the cosine c its facets meet that light at, at which a layer
// above it sees what it returns: E = F(c) * G
// x = mu / a
// c^2 = mu^2 + a^2 (1 + (0.3297 + 3.7907 a) mu) / (0.1896 + 2.1265 a + 1.5245 a^2) - a mu^2 (1.6685 - 0.9795 mu) / (1 - 0.5452 a)
// G = 1 - (0.1053 + 0.2322 a + 0.0545 a^2 + (0.0294 - 0.0554 a + 0.4664 a^2) x)
//       / (1 + (-0.3404 + 0.1926 a + 0.1521 a^2) x + (0.5999 - 0.1771 a)^2 x^2)
// A fit of the integral, within 0.008 for indices of 1.2 to 2.4 at cosines from 0.035, 0.05 at 1.02
[ForceInline] func glossReturn(r: float, alpha: float, mu: float) -> float2 {
    let a: float = max(alpha, 1e-4f);
    let m: float = min(mu, 1.0f);
    let x: float = m / a;
    let c: float = sqrt(clamp(m * m + a * a * (1.0f + (0.32970f + 3.79067f * a) * m) / (0.18957f + a * (2.12650f + 1.52453f * a))
        - a * m * m * (1.66846f - 0.97955f * m) / (1.0f - 0.54520f * a), 0.0f, 1.0f));
    let masked: float = (0.10527f + a * (0.23215f + 0.05449f * a) + (0.02944f + a * (0.46638f * a - 0.05540f)) * x)
        / (1.0f + (a * (0.19257f + 0.15214f * a) - 0.34041f) * x + (0.59986f - 0.17709f * a) * (0.59986f - 0.17709f * a) * x * x);
    return float2(fresnel(c, 1.0f - r, 1.0f + r) * clamp(1.0f - masked, 0.0f, 1.0f), c);
}
// Its cosine mean, 2 * integral_0^1 mu * E(mu) dmu, of the fit, not of the integral it stands for: only then is an even
// sky returned whole. Within 0.0012 for r from 0.07 to 0.43
[ForceInline] func glossMean(r: float, a: float) -> float {
    return clamp((0.00839f + r * (0.38094f - 0.34247f * r) + a * (- 0.08315f + r * (0.00065f + 2.64851f * r)
        + a * (0.08274f - r * (0.33346f + 0.58610f * r)))) / (1.0f - 1.18564f * r + a * (1.18445f + 2.18221f * a + 1.83207f * r)),
        0.0f, 1.0f);
}

// The alpha of the round gloss that returns of light at cosine mu and an azimuth, cos2 the square of its cosine from the
// first axis, what a stretched one does: G1's there, a = sqrt(alpha_x^2 * cos2 + alpha_y^2 * (1 - cos2)), toward the
// mean m of both axes the more the rougher the gloss and the steeper the light, as its facets then turn it off that
// azimuth: a + (m - a) * s / (1 + s), s = min(m * sqrt(alpha_x * alpha_y), 1) * (0.3 + 4 mu + 12 mu^2), a fit
[ForceInline] func stretchedAlpha(alphas: float2, cos2: float, mu: float) -> float {
    let a: float = sqrt(alphas.x * alphas.x * cos2 + alphas.y * alphas.y * (1.0f - cos2));
    let m: float = 0.5f * (alphas.x + alphas.y);
    let s: float = min(m * sqrt(alphas.x * alphas.y), 1.0f) * (0.3f + mu * (4.0f + 12.0f * mu));
    return a + (m - a) * s / (1.0f + s);
}

// sqrt(F0) of a coat
[ForceInline] func coatR(coat_frame: CoatFrame) -> float {
    return (coat_frame.ior - 1.0f) / (coat_frame.ior + 1.0f);
}

// The light at cosine mu that a sheen or a velvet passes
[ForceInline] func sheenPass(mu: float, HELD row: SheenRow, HELD_MAT material: Material) -> float3 {
    return 1.0f - material.sheen * sheenAlbedo(mu, row);
}

// What a coat returns of the light at cosine mu, mu_l to its own normal n_c, tilted from n_i: by the area it shows the
// light over the surface's, mu_l / mu, at most all of it
[ForceInline] func coatReturn(mu_l: float, mu: float, HELD_MAT material: Material, HELD coat_frame: CoatFrame) -> float2 {
    let mu_c: float = max(mu_l, 0.0f);
    let seen: float2 = glossReturn(coatR(coat_frame), coat_frame.alpha, mu_c);
    return float2(material.coat * min(seen.x * mu_c / max(mu, BIAS), 1.0f), seen.y);
}

// What the layers above a gloss, a sheen and a coat, pass of its reflection toward l
func layersOver(l: float3, n_i: float3, HELD row: SheenRow, HELD material: Material, HELD coat_frame: CoatFrame) -> float3 {
    return layersPass(max(dot(n_i, l), 0.0f), dot(coat_frame.normal, l), max(dot(n_i, l), 0.0f), row, material, coat_frame);
}
func layersPass(mu: float, mu_c: float, shown: float, HELD row: SheenRow, HELD material: Material, HELD coat_frame: CoatFrame) -> float3 {
    var pass: float3 = float3(1.0f);
    if (row.on) pass = sheenPass(mu, row, material);
    if (coatUsed() && coat_frame.ior > 0.0f) pass *= 1.0f - coatReturn(mu_c, shown, material, coat_frame).x;
    return pass;
}

// What a surface's own coat and sheen pass of its emission toward v, for a host to weigh it by before mixing it with others':
// past the coat once, (1 - w) + w * (1 - R) * coat_tint, then past the sheen, with what goes back and forth between the two
// Emission is what shows bare: what the coat's inner face returns isn't added to it
[CudaDeviceExport] public func emissionPass(v: float3, n: float3, material: Material) -> float3 {
    let row: SheenRow = sheenRow(material);
    let coat_frame: CoatFrame = coatFace(material, n);
    let mu: float = max(dot(n, v), 0.0f);
    var pass: float3 = float3(1.0f);
    if (row.on) pass = sheenPass(mu, row, material);
    // As coatLayer's through toward a view, which meets no coat from below the coat's own normal
    let mu_c: float = dot(coat_frame.normal, v);
    if (coatUsed() && mu_c > 0.0f) {
        let coat: float2 = glossReturn(coatR(coat_frame), coat_frame.alpha, mu_c);
        pass *= mix(float3(1.0f), (1.0f - coat.x) * material.coat_tint, material.coat);
        // The sheen at the cosine the coat's facets return the light at, a leaning coat's turned as its mirror's
        let mirrored: float = dot(n, reflect(negate(v), coat_frame.normal)) + coat.y - mu_c;
        if (row.on) pass *= layerAgain(float3(material.coat * coat.x), sheenPass(mirrored, row, material));
    }
    return pass;
}

// What all layers leave the diffuse of the light at cosine mu, past what those above the gloss pass, coat what a coat
// returns of it and the cosine it does at: below of layerAgain for the coat and below for the gloss
[ForceInline] func layersLeave(past: float3, coat: float2, mu: float, r: float, alpha: float, HELD row: SheenRow,
    HELD material: Material, HELD coat_frame: CoatFrame) -> float3 {
    var left: float3 = past;
    if (row.on && coat.x > 0.0f) left *= layerAgain(float3(coat.x), sheenPass(coat.y, row, material));
    if (r > 0.0f) {
        let gloss: float2 = glossReturn(r, alpha, mu);
        var over: float3 = float3(1.0f);
        if (row.on) over = sheenPass(gloss.y, row, material);
        if (coat_frame.ior > 0.0f) over *= 1.0f - material.coat * glossReturn(coatR(coat_frame), coat_frame.alpha, gloss.y).x;
        left *= (1.0f - gloss.x) * layerAgain(float3(gloss.x), over);
    }
    return left;
}

// A stretched gloss's alphas for a mean over the azimuth, by the two of Gauss and Chebyshev, cos^2 = (1 +- sqrt(1/2)) / 2,
// at a cosine of 0.5; an even one's own
[ForceInline] func evenAlphas(frame: AnisotropicFrame, alpha: float) -> float2 {
    if (!(frame.alphas.x > 0.0f)) return float2(alpha);
    return float2(stretchedAlpha(frame.alphas, 0.8535534f, 0.5f), stretchedAlpha(frame.alphas, 0.1464466f, 0.5f));
}

// A white diffuse under a gloss takes what it leaves of the light coming in, a(l) = 1 - E(l), as of that going out, a(v), which
// lobeWeights draws: BSDF = a(v) * a(l) / (PI * A), A = 2 * integral_0^1 mu * a(mu) dmu
// => toward v integral BSDF * n_dot_l dl = a(v), and of one light from l a(l) leaves: with what the gloss returns, 1 each
// layersLight = a(l) / A, A the mean of the very a(l) above, not of what it fits
// Under a coat: Gauss' four points for the weight t^3, mu = t^2, for A: 2 mu dmu = 4 t^3 dt
// Under a sheen or a velvet, whose tables bend at every node, four of their own: as near to A as can be for all roughnesses
// and never below it, as a return below its table and a mean above its integral send back at most what arrives
// Under a coat tilted by theta, n_c.n_i = cos(theta): what it returns at each, the mean of four azimuths about n_i,
// mu_l = mu * cos(theta) + sqrt(1 - mu^2) * sin(theta) * cos(phi), phi = (j + 1/2) * PI / 4
static const float LAYER_NODES[8] = {0.068371f, 0.287131f, 0.624548f, 0.917471f, 0.065009f, 0.225064f, 0.511959f, 0.864545f};
static const float LAYER_WEIGHTS[8] = {0.018633f, 0.170167f, 0.436017f, 0.375182f, 0.013621f, 0.100178f, 0.349875f, 0.536326f};
static const float LEAN_COSINES[4] = {0.9238795f, 0.3826834f, -0.3826834f, -0.9238795f};
static const float UPRIGHT = 0.9999f;  // From this cosine to n_i on a coat's normal counts as n_i
[noinline] func layersMean(r: float, n_i: float3, material: Material, coat_frame: CoatFrame) -> float3 {
    let row: SheenRow = sheenRow(material);
    let upright: float = min(dot(coat_frame.normal, n_i), 1.0f);
    let even: float2 = evenAlphas(anisotropicFrame(material, n_i), material.roughness * material.roughness);
    let first: uint = select(0u, 4u, row.on);
    var mean: float3 = float3(0.0f);
    for (var i: uint = first; i < first + 4u; i++) {
        let mu: float = LAYER_NODES[i];
        var past: float3 = float3(1.0f);
        var coat: float2 = float2(0.0f);
        if (row.on) past = sheenPass(mu, row, material);
        if (coat_frame.ior > 0.0f && upright < UPRIGHT) {
            let lean: float = sqrt((1.0f - mu * mu) * (1.0f - upright * upright));
            for (var j: uint = 0u; j < 4u; j++)
                coat += 0.25f * coatReturn(mu * upright + lean * LEAN_COSINES[j], mu, material, coat_frame);
        } else if (coat_frame.ior > 0.0f) coat = coatReturn(mu, mu, material, coat_frame);
        mean += LAYER_WEIGHTS[i] * layersLeave(past * (1.0f - coat.x), coat, mu, r, select(even.x, even.y, (i & 1u) != 0u),
            row, material, coat_frame);
    }
    return max(mean, float3(BIAS));
}
// (1 - glossReturn) / (1 - glossMean) of a round gloss alone, in two divisions for their nine, by each quotient's own two terms:
// c^2 = m^2 + bent / width
// Fresnel's by cos_t = p / (1 + r), p^2 = 4 r + (1 - r)^2 c^2: F = (s.x^2 t.y^2 + t.x^2 s.y^2) / (2 s.y^2 t.y^2),
//    s = (1 + r)^2 c -+ (1 - r) p, t = (1 - r) c -+ p
// G = open / all, both times a^2; glossMean = kept / whole
// => (1 - F G) / (1 - glossMean) = (lit - returned) * whole / (lit * (whole - kept))
[ForceInline] func glossLight(r: float, alpha: float, mu: float) -> float {
    let a: float = max(alpha, 1e-4f);
    let m: float = min(mu, 1.0f);
    let width: float = 0.18957f + a * (2.12650f + 1.52453f * a);
    let steep: float = 1.0f - 0.54520f * a;
    let bent: float = a * (a * (1.0f + (0.32970f + 3.79067f * a) * m) * steep - m * m * (1.66846f - 0.97955f * m) * width);
    let c2: float = clamp(m * m + bent / (width * steep), 0.0f, 1.0f);
    let c: float = sqrt(c2);
    let p: float = sqrt(4.0f * r + (1.0f - r) * (1.0f - r) * c2);
    let near: float2 = float2((1.0f + r) * (1.0f + r), 1.0f - r) * c;
    let far: float2 = float2((1.0f - r) * p, p);
    let less: float2 = (near - far) * (near - far);
    let more: float2 = (near + far) * (near + far);
    let all: float = a * a + (a * (0.19257f + 0.15214f * a) - 0.34041f) * a * m
        + (0.59986f - 0.17709f * a) * (0.59986f - 0.17709f * a) * m * m;
    let open: float = clamp(all - a * (a * (0.10527f + a * (0.23215f + 0.05449f * a))
        + (0.02944f + a * (0.46638f * a - 0.05540f)) * m), 0.0f, all);
    let q: float = min(r, 0.6f);  // glossMean's, whose fit goes on past 1 from 0.76
    let kept: float = max(0.00839f + q * (0.38094f - 0.34247f * q) + alpha * (- 0.08315f + q * (0.00065f + 2.64851f * q)
        + alpha * (0.08274f - q * (0.33346f + 0.58610f * q))), 0.0f);
    let whole: float = 1.0f - 1.18564f * q + alpha * (1.18445f + 2.18221f * alpha + 1.83207f * q);
    let lit: float = 2.0f * more.x * more.y * all;
    return (lit - (less.x * more.y + less.y * more.x) * open) * whole / (lit * (whole - kept));
}
[ForceInline] func layersLight(HELD w: Weights, l: float3, n_i: float3, mu: float, HELD material: Material) -> float3 {
    let r: float = max(w.gloss, 0.0f);
    let layered: bool = (sheenUsed() || coatUsed()) && w.mean.x > 0.0f;
    let alpha: float = material.roughness * material.roughness;
    if (!layered && (!anisotropyUsed() || material.anisotropy == 0.0f || !(alpha > 0.0f)))
        return float3(glossLight(r, alpha, mu));
    return layersLightSlow(w, l, n_i, mu, coldCopy(material));
}
[noinline] func layersLightSlow(w: Weights, l: float3, n_i: float3, mu: float, material: Material) -> float3 {
    let r: float = max(w.gloss, 0.0f);
    let layered: bool = (sheenUsed() || coatUsed()) && w.mean.x > 0.0f;
    if (layered && !(r > 0.0f)) {
        // A matte under a coat or a sheen alone
        if (!(w.gloss < 0.0f) && (!coatUsed() || !(material.coat > 0.0f) || !(rgb_to_greyscale(material.sheen) > 0.0f)))
            return w.over / w.mean;
    }
    let alpha: float = material.roughness * material.roughness;
    let frame: AnisotropicFrame = anisotropicFrame(material, n_i);
    if (!layered && !(frame.alphas.x > 0.0f)) return float3(glossLight(r, alpha, mu));
    var toward: float = alpha;
    if (frame.alphas.x > 0.0f) {
        // Stretched: its alpha toward l
        let local: float3 = anisotropicLocal(l, frame.tangent, n_i);
        let x2: float = local.x * local.x;
        toward = stretchedAlpha(frame.alphas, x2 / max(x2 + local.y * local.y, LEAST_NORMAL), mu);
    }
    if (layered) {
        var coat_frame: CoatFrame = coatFace(material, n_i);
        if (w.gloss < 0.0f) {
            // From inside a sheen alone lies over it
            coat_frame.ior = 0.0f;
            return layersOver(l, n_i, sheenRow(material), material, coat_frame) / layersMean(0.0f, n_i, material, coat_frame);
        }
        var coat: float2 = float2(0.0f);
        let row: SheenRow = sheenRow(material);
        if (row.on && coat_frame.ior > 0.0f) coat = coatReturn(dot(coat_frame.normal, l), mu, material, coat_frame);
        return layersLeave(w.over, coat, mu, r, toward, row, material, coat_frame) / w.mean;
    }
    let even: float2 = evenAlphas(frame, alpha);
    return float3((1.0f - glossReturn(r, toward, mu).x)
        / (1.0f - 0.5f * (glossMean(r, even.x) + glossMean(r, even.y))));
}

// A metal under layers sends their light out by its lobe K, whose own integral is 1: with what they pass, p, toward v alone
// one light would leave up to 1.75 times what arrives. Alike from both sides:
// BSDF = K * p(v) * p(l) / sqrt(M(v) * M(l)), M(w) = integral K(w, l) * p(l) * n_dot_l dl
// => toward v integral BSDF * n_dot_l dl = p(v) / sqrt(M(v)) * integral K * p / sqrt(M) = p(v) as M turns slowly over a lobe
// M(w) = p(w) + t * (A - p(w) + A^2 * (1 - A) * (d * D + g * (1 - t))): p(w) of a mirror, A = 2 * integral_0^1 mu * p dmu of a
// rough one. t = (n / (mu^2 + c * a^2 + n))^e, n = (y * a^2)^2, a^2 the lobe's alpha along w squared, toward the normal the
// mean s of both alphas' squares; D = a^2 / s - 1 as a brush throws light higher along it than across, where p is A too.
// M > 0: A * (1 - A) <= 1/4, |d| + |g| < 4. Fitted to white metals of every roughness, even and stretched, by 0.8 and less
// within: an even sky's mean over views -0.007 to 0.007 off 1, stretched -0.016 to 0.018; one light -0.055 to 0.043, under a
// velvet to 0.052, most above 1 at roughness 0.25 along the face. Stretched by 1: -0.023 to 0.023, and -0.096 to 0.055
static const float4 METAL_COAT = float4(8.362f, 11.882f, 0.4556f, -0.3692f);  // y, c, d, g
static const float4 METAL_SHEEN = float4(19.01f, 82.555f, 0.7371f, -0.1886f);
static const float4 METAL_VELVET = float4(0.8138f, 0.01888f, 1.289f, -0.881f);
static const float3 METAL_TURNS = float3(0.3032f, 0.3709f, 0.2013f);  // e of each
[ForceInline] func metalLayered(HELD_MAT material: Material, behind: bool) -> bool {
    return !behind && material.metallic > 0.0f && ((coatUsed() && material.coat > 0.0f)
        || (sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f));
}
// p(w) and 1 / sqrt(M(w)) of it, as one product, from outside: with a sheen over a coat p too of what goes back and forth between them
[ForceInline] func metalSeen(w: float3, n_i: float3, mean: float3, HELD material: Material, HELD coat_frame: CoatFrame,
    HELD frame: AnisotropicFrame, passed: bool, alone: bool) -> float3 {
    let row: SheenRow = sheenRow(material);
    let mu: float = clamp(dot(n_i, w), 0.0f, 1.0f);
    let mu_c: float = dot(coat_frame.normal, w);
    // Alone, coatReturn's ratio of the areas both normals show ends at 1
    let shown: float = select(mu, max(mu, mu_c), alone);
    var pass: float3 = layersPass(mu, mu_c, shown, row, material, coat_frame);
    if (row.on && coat_frame.ior > 0.0f) {
        let coat: float2 = coatReturn(mu_c, shown, material, coat_frame);
        pass *= layerAgain(float3(coat.x), sheenPass(coat.y, row, material));
    }
    let across: float3 = anisotropicLocal(w, frame.tangent, n_i) * float3(frame.alphas, 0.0f);
    let brushed: bool = frame.alphas.x > 0.0f;
    let rough: float = material.roughness * material.roughness;
    let even: float = select(rough * rough, 0.5f * dot(frame.alphas, frame.alphas), brushed);
    let mu2: float = mu * mu;
    let a2: float = select(even, mu2 * even + dot(across, across), brushed);
    var fit: float4 = METAL_COAT;
    var turn: float = METAL_TURNS.x;
    if (row.on) { fit = METAL_SHEEN; turn = METAL_TURNS.y; }
    if (row.on && isVelvet(material)) { fit = METAL_VELVET; turn = METAL_TURNS.z; }
    let n: float = fit.x * fit.x * a2 * a2;
    let t: float = pow(n / max(mu2 + fit.y * a2 + n, LEAST_NORMAL), turn);
    let bent: float = fit.z * (a2 / max(even, LEAST_NORMAL) - 1.0f) + fit.w * (1.0f - t);
    let M: float3 = max(pass + t * (mean - pass + mean * mean * (1.0f - mean) * bent), float3(LEAST_NORMAL));
    if (alone) return select(1.0f / M, pass, passed);
    return select(float3(1.0f), pass, passed) / sqrt(M);
}
// The share of metalUnder that sqrt(M(v) * M(l)) keeps. A coat seen from the side it leans to, by a bump of its own or of the metal,
// is told to return R(mu_c) mu_c / mu, all of it at a flat view, and light its lobe has handed on was divided by the root of 0.
// There a smooth metal sends all of v's light to its mirror v' = 2 (n.v) n - v, and over M(v') alone white hands on what it was
// left; the other end's share: metalTurned. Main's way is nearer to white where the coat is told to return less, a rough
// metal's longer: the slide
[ForceInline] func metalEven(v: float3, n_i: float3, HELD material: Material, HELD coat_frame: CoatFrame) -> float {
    let mu: float = dot(n_i, v);
    let mu_c: float = dot(coat_frame.normal, v);
    if (!(coatUsed() && coat_frame.ior > 0.0f && mu_c > mu)) return 1.0f;
    let told: float = coatReturn(mu_c, mu, material, coat_frame).x;
    // A level coat's normal may be n but for a rounding
    if (mu_c - mu < 1e-6f && told < 1.0f) return 1.0f;
    return clamp(10.0f * (min(0.6f + material.roughness, 0.95f) - told), 0.0f, 1.0f);
}
// p(l) / sqrt(M(v) * M(l)) for a metal under layers, whose weights hold p(v); mean drawFacets', A where all is metal
[noinline] func metalUnder(v: float3, l: float3, n_i: float3, known: float3, material: Material) -> float3 {
    let coat_frame: CoatFrame = coatFace(material, n_i);
    let frame: AnisotropicFrame = anisotropicFrame(material, n_i);
    var mean: float3 = known;
    if (material.metallic < 1.0f || !(known.x > 0.0f)) mean = layersMean(0.0f, n_i, material, coat_frame);
    let even: float = metalEven(v, n_i, material, coat_frame);
    var lit: float3 = float3(0.0f);
    if (even > 0.0f) lit = even * metalSeen(v, n_i, mean, material, coat_frame, frame, false, false)
        * metalSeen(l, n_i, mean, material, coat_frame, frame, true, false);
    if (even < 1.0f) lit += (1.0f - even) * metalSeen(2.0f * dot(n_i, v) * n_i - v, n_i, mean, material, coat_frame, frame, false, true)
        * metalSeen(l, n_i, mean, material, coat_frame, frame, true, true);
    return lit;
}

// What a surface's mirror n hands on from l toward w, over all draws of the coat's facets, whose mean glossReturn is
func mirrorWeight(w: float3, l: float3, n_i: float3, HELD_MAT material: Material, HELD coat_frame: CoatFrame, eta: float2) -> float3 {
    let row: SheenRow = sheenRow(material);
    let mu: float = dot(n_i, w);
    let mu_c: float = dot(coat_frame.normal, w);
    let over: float3 = layersPass(mu, 0.0f, mu, row, material, coat_frame);
    let r: float = glossR(material, eta.x, eta.y);
    let F: float3 = halfTerms(negate(w), w, n_i, n_i, anisotropicFrame(material, n_i), material, eta.x, eta.y, r * r,
        (1.0f + r) / (1.0f - r), over, true).F_dielectric;
    let past: float3 = layersOver(l, n_i, row, material, coat_frame);
    var gloss: float3 = F * past * layerAgain(F * material.coat_tint * material.coat_tint, past);
    var metal: float3 = metalFresnel(material, mu) * metalUnder(w, l, n_i, float3(0.0f), material);
    // From under its horizon no coat is met
    if (mu_c > 0.0f) {
        let taken: float = material.coat * glossReturn(coatR(coat_frame), coat_frame.alpha, mu_c).x;
        let again: float3 = layerAgain(float3(taken), layersPass(max(2.0f * mu_c * dot(n_i, coat_frame.normal) - mu, 0.0f), 0.0f, 1.0f,
            row, material, coat_frame));
        gloss *= (1.0f - taken) * again;
        metal *= (1.0f - material.coat + (material.coat - taken) * coatSeries(coat_frame, material, metalMean(material))) * again;
    }
    return over * mix(gloss, metal, material.metallic);
}
// A mirror with metal in it from l to o, drawn from the light at l, as the camera's end draws it from o: the one's weight over
// the other's, 1 where the coat's normal is n, and in back what the camera's end has of chance to draw it over the light's, as
// each draws by its weight
[noinline] public func metalTurned(material: Material, n: float3, l: float3, o: float3, eta: float2, out back: float) -> float3 {
    let n_i: float3 = facing(n, o);
    let coat_frame: CoatFrame = coatFrame(material, n_i);
    let leans: float3 = coat_frame.normal - n_i;
    back = 1.0f;
    if (!(material.metallic > 0.0f && coatUsed() && coat_frame.ior > 0.0f && dot(leans, leans) > 0.0f && dot(n_i, l) > 0.0f))
        return float3(1.0f);
    let camera: float3 = mirrorWeight(o, l, n_i, material, coat_frame, eta);
    let light: float3 = max(mirrorWeight(l, o, n_i, material, coat_frame, eta), float3(1e-6f));  // Not 0 where the draw's own rounds to more
    back = rgb_to_greyscale(camera) / rgb_to_greyscale(light);
    return camera / light;
}

// Facets of half vector h and coat microfacet coat_h with what the layers pass toward h's reflection, without their mean,
// which a light on the diffuse alone reads
[ForceInline] func facetsAt(in_dir: float3, n_i: float3, h: float3, coat_h: float3, HELD_MAT material: Material,
    HELD coat_frame: CoatFrame) -> Facets {
    var over: float3 = float3(1.0f);
    if (layeredBy(material, coat_frame) && glossR(material, 1.0f, material.ior) > 0.0f) over = layersOver(reflect(in_dir, h), n_i, sheenRow(material), material, coat_frame);
    return Facets(h, coat_h, over, float3(0.0f));
}
[ForceInline] func layeredBy(HELD_MAT material: Material, HELD coat_frame: CoatFrame) -> bool {
    return coat_frame.ior > 0.0f || (sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f);
}

// r = sqrt(specular_level) * |eta_i - eta_o| / (eta_i + eta_o)
[ForceInline] func glossR(HELD_MAT material: Material, eta_i: float, eta_o: float) -> float {
    return min(sqrt(material.specular_level) * abs(eta_i - eta_o) / (eta_i + eta_o), 1.0f - BIAS);
}

// The weights and shares of the lobes at a vertex, each by the facets reaching out_dir through it
// facets: sampleBSDF's half vector h and coat microfacet coat_h, the diffuse's, the sheen's and the toon's
// ggx_n: out_dir's half vector under coat_h, the refraction's and the reflection's
// coat_n: out_dir's coat microfacet over h, the coat's; coat_h and coat_n 0 without coat
// sampleBSDF, before its lobe: ggx_n = h, coat_n = coat_h
[CudaDeviceExport] public func lobeWeights(in_dir: float3, v: float3, n_i: float3, facets: Facets,
    ggx_n: float3, coat_n: float3, frame: AnisotropicFrame, sheen_profile: SheenProfile, coat_frame: CoatFrame,
    HELD_MAT material: Material, eta_i: float, eta_o: float) -> Weights {
    return weightsOf<true>(in_dir, v, n_i, facets, ggx_n, coat_n, frame, sheen_profile, coat_frame, material, eta_i, eta_o);
}
[ForceInline] func weightsOf<let BEYOND: bool>(in_dir: float3, v: float3, n_i: float3, facets: Facets,
    ggx_n: float3, coat_n: float3, frame: AnisotropicFrame, sheen_profile: SheenProfile, coat_frame: CoatFrame,
    HELD_MAT material: Material, eta_i: float, eta_o: float) -> Weights {
    let h: float3 = facets.h;
    let coat_h: float3 = facets.coat_h;
    // r = glossR
    // F0 = r^2
    // F0 = ((eta_level - 1) / (eta_level + 1))^2
    // => eta_level = (1 + r) / (1 - r)
    let r: float = glossR(material, eta_i, eta_o);
    let f0: float = r * r;
    let eta_level: float = (1.0f + r) / (1.0f - r);
    // Sheen: albedo, sheen_profile's
    // BSDF = sheen * f, sheen = material.sheen * most
    // => integral BSDF * n_dot_l dl = material.sheen * albedo, from either side
    // scale = 1 - material.sheen * albedo
    var scale: float3 = float3(1.0f);
    var sheen_component: float = 0.0f;
    var sheen: float3 = float3(0.0f);
    if (sheen_profile.on) {
        scale = 1.0f - material.sheen * sheen_profile.albedo;
        sheen_component = rgb_to_greyscale(material.sheen) * sheen_profile.albedo;
        sheen = material.sheen * sheen_profile.most;
    }
    var toon_component: float = 0.0f;
    var toon: float3 = float3(0.0f);
#ifdef FK_TOON
    // Toon: base lobes scaled by 1 - |w|, the toon of weight toon = |w| * albedo chosen by |w| * greyscale(albedo)
    if (isToon(material)) {
        let mark: float = min(abs(material.toon.x), 1.0f);
        scale *= 1.0f - mark;
        toon_component = mark * rgb_to_greyscale(material.albedo);
        toon = mark * material.albedo;
    }
#endif
    // Metal: what one bounce loses to other facets toward v, loss(v), meets them again and leaves as a term of its own,
    // drawn with the diffuse (Kulla and Conty 2017), by the mean over facets h of what each loses, 1 - G1_l:
    // BSDF = color * loss(v) * loss(l) / (PI * mean), mean = 2 * integral_0^1 mu * loss(mu) dmu
    // => white returns (1 - loss(v)) + loss(v) = 1 toward v, alike from both sides as far as loss(l)'s fit is it
    // color = F * (0.03 + 0.97 * F * q / (1 - F * (1 - q))): F = metalMean at the bounce lost and at each after it, which
    // leaves with the chance q = 1.26 - 1.09 * m, m = 0.496 r^3 / (1 - 1.6 r + 1.4 r^2) what an even sky loses, a fit of
    // light walked between Smith's microfacets, q > 1 for the first met flatter than F's mean. 0.03 leaves at once: of what
    // G1_v * G1_l calls lost, Smith's G2 = 1 / (1 + L_v + L_l) lets out 0.015 to 0.052 for roughness 0.25 to 1; one number,
    // between those that coloured balls allow
    // loss = metalLoss of a round metal; a stretched one's light goes from facet to facet instead (bounceOn)
    // Bare, light walked between the facets is followed instead of an even lobe. They shadow v and l jointly, G2 = J * G1_v *
    // G1_l, and what goes on from facet to facet lies about the first bounce's way, a smooth ratio of its light, or evenly:
    // BSDF = D * G2 / (4 * v.n * l.n) * (F_metal + color * psi * (a a - c c + q * d d)) + on * F(v) * F(l) * s(v) * s(l) * loss(v) * loss(l) / (PI * mean)
    // x x = x(v) * x(l), one of METAL_TABLE's functions of roughness and cosine, q = v.l - v.n * l.n, psi = sqrt(1 - kappa *
    // h.n^2), color = metalLater, on = metalOn, F * sqrt(on) = metalSpread, s so that white returns 1, from METAL_LOW on. Under a coat, whose metalUnder is a fit for it, the even lobe stays
    var rebound: Rebound = Rebound(float3(0.0f), float3(0.0f));
    var round: float = 0.0f;
    var sent: float3 = float3(0.0f);
    var joint: float = 0.0f;
    var later: float3 = float3(0.0f);
    if (material.metallic > 0.0f && !brushedMetal(material)) {
        // One least roughness for the lobe and its mean, or what 1 - G1_l rounds to near a mirror is multiplied by 1e8
        let least: float = max(material.roughness, 0.01f);
        if (BEYOND) {
            let bare: MetalWalk = metalWalk(least, dot(n_i, v), dot(v, ggx_n), dot(n_i, ggx_n), material.albedo, material.specular_tint);
            rebound.even = material.metallic * bare.even;
            joint = bare.joint;
            later = bare.later;
            sent = bare.sent;
            round = select(1.0f, bare.round, coatUsed());
        }
        if (!BEYOND || coatUsed()) {
            rebound.coated = material.metallic * metalAgain(metalMean(material), material.roughness);
            if (!BEYOND) rebound.even = rebound.coated;
        }
    }
    // h's terms and coat_h's layer, each once for the pairs sharing it
    let layered: bool = coat_frame.ior > 0.0f || sheen_profile.on;
    let behind: bool = eta_i > eta_o;
    let drawn_half: HalfTerms = halfTerms(in_dir, v, n_i, h, frame, material, eta_i, eta_o, f0, eta_level,
        select(facets.over, float3(1.0f), behind), layered);
    let drawn_layer: CoatLayer = coatLayer(in_dir, v, n_i, coat_h, coat_frame, sheen_profile.row, material, eta_i, eta_o);
    // What layers pass of a round metal toward l; a stretched one's is known only where its facets let the light go
    let under: bool = metalLayered(material, behind) && !brushedMetal(material);
    var lit: float3 = float3(1.0f);
    if (under) lit = metalUnder(v, reflect(in_dir, h), n_i, facets.mean, coldCopy(material));
    let drawn: Weights = facetWeights(drawn_half, drawn_layer, layered, material, scale, sheen_component, toon_component,
        rebound, sheen, toon, lit);
    // The other pairs where they differ from it: sampleBSDF's all alike, the coat's alike or unread without coat_n
    var leaving: Weights = drawn;
    var over: float3 = facets.over;
    if (any(ggx_n != h)) {
        if (layered && !behind) over = layersOver(reflect(in_dir, ggx_n), n_i, sheen_profile.row, material, coat_frame);
        if (under) lit = metalUnder(v, reflect(in_dir, ggx_n), n_i, facets.mean, coldCopy(material));
        leaving = facetWeights(halfTerms(in_dir, v, n_i, ggx_n, frame, material, eta_i, eta_o, f0, eta_level,
            select(over, float3(1.0f), behind), layered), drawn_layer, layered, material, scale, sheen_component, toon_component, rebound, sheen, toon, lit);
    }
    // What a bare round metal gives beyond G1_v * G1_l of the first bounce lies where that bounce's lobe is drawn, past the chances
    if (BEYOND && material.metallic > 0.0f)
        leaving.F += material.metallic * (metalFresnel(material, leaving.v_dot_h) * joint + later) * drawn_layer.under * lit * scale;
    var coated: Weights = drawn;
    if (coatUsed() && coat_frame.ior > 0.0f && any(coat_n != coat_h) && dot(coat_n, coat_n) > 0.0f) {
        coated = facetWeights(drawn_half, coatLayer(in_dir, v, n_i, coat_n, coat_frame, sheen_profile.row, material, eta_i,
            eta_o), layered, material, scale, sheen_component, toon_component, rebound, sheen, toon, lit);
    }
    return Weights(leaving.v_dot_h, leaving.refracted, leaving.F, leaving.reflect_weight, drawn.diffuse_weight,
        leaving.refract_weight, drawn.p_diffuse, leaving.p_reflect, leaving.p_refract, drawn.p_sheen_velvet, drawn.p_toon,
        sheen, toon, coated.coat, coated.p_coat, drawn.translucent_share, drawn.rebound, drawn.coated, round, sent,
        drawn.translucent_weight, leaving.onward, leaving.brushed, select(r, -1.0f, behind), over, facets.mean);
}

// translucent_share = greyscale(translucent) / (greyscale(albedo) + greyscale(translucent))
[CudaDeviceExport] public func translucentShare(material: Material) -> float {
    let translucent: float = rgb_to_greyscale(material.translucent);
    return select(0.0f, translucent / (rgb_to_greyscale(material.albedo) + translucent), translucencyUsed() && translucent > 0.0f);
}

// Tangent projected onto the normal plane, rotated by 2 * PI * anisotropic_rotation
// aspect = sqrt(1 - 0.9 * |anisotropy|)
// alpha_t = min(alpha / aspect, 1), alpha_b = alpha * aspect, swapped for anisotropy < 0: 1 the roughest, up to where the
// fits of what facets return go, and by which renderers read the two inputs
[CudaDeviceExport] public func anisotropicFrame(HELD_MAT material: Material, n_i: float3) -> AnisotropicFrame {
    let alpha: float = material.roughness * material.roughness;
    if (!anisotropyUsed() || material.anisotropy == 0.0f || !(alpha > 0.0f)) {
        return AnisotropicFrame(float3(0.0f), float2(0.0f));
    }
    let t: float3 = perpendicular(material.tangent, n_i);
    let angle: float = 2.0f * PI * material.anisotropic_rotation;
    let aspect: float = sqrt(1.0f - 0.9f * abs(material.anisotropy));
    let ratio: float = select(aspect, 1.0f / aspect, material.anisotropy < 0.0f);
    return AnisotropicFrame(t * cos(angle) + cross(n_i, t) * sin(angle), min(float2(alpha / ratio, alpha * ratio), 1.0f));
}

// w in the frame (t, n x t, n)
[CudaDeviceExport] public func anisotropicLocal(w: float3, t: float3, n: float3) -> float3 {
    return float3(dot(w, t), dot(w, cross(n, t)), dot(w, n));
}

// D = 1 / (PI * alpha_x * alpha_y * ((h.x / alpha_x)^2 + (h.y / alpha_y)^2 + h.z^2)^2)
[CudaDeviceExport] public func anisotropicD(h: float3, alphas: float2) -> float {
    let x: float = h.x / alphas.x;
    let y: float = h.y / alphas.y;
    let denom: float = x * x + y * y + h.z * h.z;
    return 1.0f / max(PI * alphas.x * alphas.y * denom * denom, LEAST_NORMAL);
}

// G1 = 2 * n_dot_w / (n_dot_w + sqrt(alpha_x^2 * w.x^2 + alpha_y^2 * w.y^2 + n_dot_w^2))
[CudaDeviceExport] public func anisotropicG1(w: float3, alphas: float2) -> float {
    let n_dot_w: float = max(w.z, 0.0f);
    return 2.0f * n_dot_w / (n_dot_w + length(float3(alphas.x * w.x, alphas.y * w.y, n_dot_w)));
}

// G1_l, the masking toward l on side of n_i, 1 above and -1 below: the reflection's and the refraction's
[CudaDeviceExport] public func maskingG1(l: float3, n_i: float3, side: float, alpha: float, frame: AnisotropicFrame)
    -> float {
    // Anisotropic masking toward l in its frame
    if (frame.alphas.x > 0.0f) {
        return anisotropicG1(anisotropicLocal(l, frame.tangent, n_i * side), frame.alphas);
    }
    return smithG1(alpha, max(side * dot(n_i, l), 0.0f));
}

// Each lobe by three functions under each other: XBSDF, its throughput toward l, XSample, sampleBSDF's case drawing
// it, and XPDF, its solid angle PDF, 0 for delta lobes; all three on the weights of one half vector

// PDF_VNDF of the half vector h, the refraction's and the reflection's
[CudaDeviceExport] public func vndfPDF(v: float3, h: float3, n_i: float3, n_i_dot_v: float, alpha: float,
    frame: AnisotropicFrame, v_dot_h: float) -> float {
    let n_dot_h: float = dot(n_i, h);
    // visible = G1_v * D
    // => PDF_VNDF = visible * v_dot_h / n_dot_v
    if (frame.alphas.x > 0.0f) {
        // Anisotropic G1_v * D, the VNDF's numerator
        let visible: float = anisotropicG1(anisotropicLocal(v, frame.tangent, n_i), frame.alphas)
            * anisotropicD(anisotropicLocal(h, frame.tangent, n_i), frame.alphas);
        return select(0.0f, visible * v_dot_h / n_i_dot_v, v_dot_h > 0.0f && n_dot_h > 0.0f && n_i_dot_v > 0.0f);
    }
    // PDF_VNDF = G1_v * v_dot_h * D / n_dot_v
    return select(0.0f, smithG1(alpha, n_i_dot_v) * v_dot_h * trowbridgeReitz(alpha, n_i, h) / n_i_dot_v,
        alpha > 0.0f && v_dot_h > 0.0f && n_dot_h > 0.0f && n_i_dot_v > 0.0f);
}

#ifdef FK_TOON
// (c - G(mu) / PI) / k of roughDiffuse, the light one bounce loses toward mu over its cosine mean
// G(mu) = s * (acos(mu) - s * mu) + 2 / 3 * (s / mu * (1 - s^3) - s), s = sqrt(1 - mu^2), 1 - s^3 = mu^2 * (1 + s + s^2)
//    / (1 + s)
[ForceInline] func roughLoss(mu: float) -> float {
    let s: float = sqrt(max(1.0f - mu * mu, 0.0f));
    let g: float = s * (acos(min(mu, 1.0f)) - s * mu + 2.0f / 3.0f * (mu * (1.0f + s + s * s) / (1.0f + s) - 1.0f));
    return (0.2877934f - g * INV_PI) / 0.2153052f;
}

// What a rough face's facets return of the light they send one another: of a leaf's what it passes too, as a share of a
// white face is no darker colour
[ForceInline] func roughColor(material: Material) -> float3 { return min(material.albedo + material.translucent, float3(1.0f)); }

// lost of roughDiffuse
[ForceInline] func roughLost(r: float) -> float { return 0.2153052f * r / (1.0f + 0.2877934f * r); }

[ForceInline] func roughExcess(x: float3) -> float3 { return x * select(float3(0.1f), float3(0.43f), x > float3(0.0f)); }

// A rough diffuse's BSDF over Lambert's: Fujii's Oren-Nayar and the bounces between its facets (Portsmouth, Kutz and
// Hill 2024), as Blender's: white returns 1 toward every view, a color less than its albedo
// t = v.l - n.v * n.l, over max(n.v, n.l) where > 0
// single = A * (1 + r * t), A = 1 / (1 + r * c), c = 1 / 2 - 2 / (3 PI)
// => its albedo E(mu) = A * (1 + r * G(mu) / PI), 1 - E(mu) = A * r * (c - G(mu) / PI)
// => 1 - E's cosine mean = A * r * k = lost, k = c - 2 / 3 + 28 / (15 PI)
// => f = single + albedo * (1 - lost) / (1 - albedo * lost) * (1 - E(n.v)) * (1 - E(n.l)) / lost
// Layers over it pass uneven more light straight on than on the mean, where rough facets lose the most, so white returns
// more than a smooth one toward some views and less toward others
// => over (1 + excess(v)) * (1 + excess(l)), alike from both sides, excess = A * r * uneven * (roughLoss - 1), times 0.43
// where > 0, else 0.1, a fit from below: under 99 mixes of a gloss, a coat and a sheen white of roughness 1 returns 0.0001
// to 0.022 less than a smooth one, 0.01 on average
[ForceInline] func roughDiffuse(l: float3, v: float3, n_i: float3, albedo: float3, r: float, uneven: float3) -> float3 {
    let mu_l: float = max(dot(n_i, l), 0.0f);
    let mu_v: float = max(dot(n_i, v), 0.0f);
    let t: float = dot(v, l) - mu_v * mu_l;
    let a: float = 1.0f / (1.0f + 0.2877934f * r);
    let lost: float = roughLost(r);
    let single: float = a * (1.0f + r * select(t, t / max(max(mu_v, mu_l), LEAST_NORMAL), t > 0.0f));
    let loss: float2 = float2(roughLoss(mu_v), roughLoss(mu_l));
    let seen: float3 = roughExcess(a * r * uneven * (loss.x - 1.0f));
    let lit: float3 = roughExcess(a * r * uneven * (loss.y - 1.0f));
    return (single + albedo * ((1.0f - lost) * lost * loss.x * loss.y) / (1.0f - albedo * lost)) / ((1.0f + seen) * (1.0f + lit));
}
#endif

[CudaDeviceExport] public func diffuseBSDF(l: float3, v: float3, n_i: float3, HELD_MAT material: Material, w: Weights)
    -> float3 {
    // BSDF = diffuse_weight * albedo / PI
    // => BSDF * n_dot_l = diffuse_weight * albedo * n_dot_l / PI

    // throughput = BSDF * n_dot_l / PDF
    //            = diffuse_weight * albedo * n_dot_l / PI / cosine_hemisphere.y * PI
    //            = diffuse_weight * albedo * n_dot_l / cosine_hemisphere.y

    // Since cosine_hemisphere.y is n_dot_l over the unit hemisphere, we can simplify the throughput to:
    // => throughput = albedo * diffuse_weight
    //
    // Translucent: BSDF = translucent_weight * translucent / PI behind, PDF = share * |cosine_hemisphere.y| / PI
    // => throughput = translucent_weight * translucent / share behind, diffuse_weight * albedo / (1 - share) in front
    let share: float = w.translucent_share;
    let through: bool = dot(n_i, l) < 0.0f;
    let side: float = select(1.0f, select(1.0f - share, share, through), share > 0.0f);
    let behind: bool = through && share > 0.0f;
    var f: float3 = select(w.diffuse_weight, w.translucent_weight, behind)
        * (select(material.albedo, material.translucent, behind) / side);
    let layered_mean: bool = (sheenUsed() || coatUsed()) && w.mean.x > 0.0f;
    if (!behind && material.metallic < 1.0f && (w.gloss > 0.0f || layered_mean)) f *= layersLight(w, l, n_i, max(dot(n_i, l), 0.0f), material);
#ifdef FK_TOON
    // Rough: * its BSDF over Lambert's, in front
    if (!through && roughDiffuseUsed() && material.diffuse_roughness > 0.0f) {
        var uneven: float3 = float3(0.0f);
        if (w.gloss > 0.0f || layered_mean) {
            var straight: Weights = w;
            if (layered_mean) straight.over = layersOver(n_i, n_i, sheenRow(material), material, coatFace(material, n_i));
            uneven = layersLight(straight, n_i, n_i, 1.0f, material) - 1.0f;
        }
        f *= roughDiffuse(l, v, n_i, roughColor(material), material.diffuse_roughness, uneven);
    }
#endif
    // A round metal's rebounces in front: + rebound * sent + coated * round
    if (!through && w.round > 0.0f) {
        var lit: float3 = float3(1.0f);
        if (metalLayered(material, w.gloss < 0.0f)) lit = metalUnder(v, l, n_i, w.mean, coldCopy(material));
        f += (w.rebound * w.sent + w.coated * w.round) * lit / side;
    }
    return f / w.p_diffuse;
}

// The lobe of the diffuse's draw in front: a metal alone has no diffuse, a blend's counts as its diffuse
[ForceInline] public func diffuseLobe(material: Material) -> uint {
    return select(LOBE_DIFFUSE, LOBE_METAL, material.metallic >= 1.0f);
}

// BSDF()'s lobes, terms = throughput * PDF, for those who read them by kind: LOBE_METAL's join the reflection
[ForceInline] public func metalGlossy(HELD_MAT material: Material, inout terms: float3[6], inout pdfs: float[6]) {
    if (diffuseLobe(material) == LOBE_METAL) {
        terms[2] = select(float3(0.0f), terms[2], pdfs[2] > 0.0f) + select(float3(0.0f), terms[0], pdfs[0] > 0.0f);
        pdfs[2] += pdfs[0];
        pdfs[0] = 0.0f;
    }
}

// Diffuse case of sampleBSDF, u its draw over the base lobes
[CudaDeviceExport] public func diffuseSample(u: float, v: float3, n_i: float3, n_i_dot_v: float, material: Material,
    w: Weights, random_state: uint) -> SampleBSDF {
    let random_d: float2 = drawPair(random_state, NOISE_DIR_1);
    // Sample cosine weighted hemisphere
    let cosine_hemisphere: float3 = sampleCosWeightedHemisphere(random_d.x, random_d.y);
    // Behind the surface with probability translucent_share: cosine sample mirrored across the tangent plane
    let through: bool = u < w.p_diffuse * w.translucent_share;
    let toward: float = select(cosine_hemisphere.y, - cosine_hemisphere.y, through);
    let dir: float3 = tangentToWorld(float3(cosine_hemisphere.x, toward, cosine_hemisphere.z), n_i);
    // w toward dir, not toward its half vector's reflection
    var toward_dir: Weights = w;
    if ((sheenUsed() || coatUsed()) && w.mean.x > 0.0f && !through) toward_dir.over = layersOver(dir, n_i, sheenRow(material), material, coatFace(material, n_i));
    if (!through && w.round > 0.0f) {
        let r: float = max(material.roughness, 0.01f);
        if (coatUsed()) toward_dir.round = metalLoss(r, dot(n_i, dir)) / metalLossMean(r);
        toward_dir.sent = metalSent(r, dot(n_i, dir), material.albedo, material.specular_tint);
    }
    return SampleBSDF(dir, diffuseBSDF(dir, v, n_i, material, toward_dir), random_state, through,
        select(diffuseLobe(material), LOBE_DIFFUSE, through),
        diffusePDF(toward, n_i_dot_v, material, w));
}

[CudaDeviceExport] public func diffusePDF(n_i_dot_l: float, n_i_dot_v: float, material: Material, w: Weights)
    -> float {
    // PDF_COSINE_HEMISPHERE = cosine_hemisphere.y / PI
    // => PDF = cosine_hemisphere.y / PI
    // Translucent: PDF = share * |cosine_hemisphere.y| / PI behind, (1 - share) * cosine_hemisphere.y / PI in front
    let share: float = w.translucent_share;
    return select(0.0f, w.p_diffuse * abs(n_i_dot_l) * INV_PI * select(1.0f - share, share, n_i_dot_l < 0.0f),
        n_i_dot_v > 0.0f);
}

// Velvet in place of the Charlie sheen
[ForceInline] public func isVelvet(HELD_MAT material: Material) -> bool {
    return velvetUsed() && material.velvet > 0.0f;
}

TABLED([ForceInline]) func sheenRow(HELD_MAT material: Material) -> SheenRow {
    var row: SheenRow = SheenRow(false, false, 0u, 0.0f, 0.0f);
    if (sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f) {
        let velvet: bool = isVelvet(material);
        let least: float = select(sqrt(SHEEN_LEAST), sqrt(VELVET_LEAST), velvet);
        let y: float = (clamp(sqrt(max(material.sheen_roughness, 0.0f)), least, 1.0f) - least) / (1.0f - least)
            * float(SHEEN_NODES - 1u);
        let j: uint = min(uint(y), SHEEN_NODES - 2u);
        let t: float = y - float(j);
        var most: float;
        if (velvet) most = 1.0f / max(VELVET_ALBEDO[j] + (VELVET_ALBEDO[j + 1u] - VELVET_ALBEDO[j]) * t, 1.0f);
        else most = - max(SHEEN_ALBEDO[j] + (SHEEN_ALBEDO[j + 1u] - SHEEN_ALBEDO[j]) * t, 0.0f);
        row = SheenRow(true, velvet, j, t, most);
    }
    return row;
}

// The albedo at cosine mu of the row's sheen, 0 without
TABLED([ForceInline]) func sheenAlbedo(mu: float, row: SheenRow) -> float {
    if (!row.on) return 0.0f;
    let x: float = clamp(sqrt(max(mu, 0.0f)), 0.0f, 1.0f) * float(SHEEN_NODES - 1u);
    let i: uint = min(uint(x), SHEEN_NODES - 2u);
    let k: uint = i * SHEEN_NODES + row.j;
    let u: float = x - float(i);
    if (row.velvet) {
        let a: float = VELVET_ALBEDO[k] + (VELVET_ALBEDO[k + SHEEN_NODES] - VELVET_ALBEDO[k]) * u;
        let b: float = VELVET_ALBEDO[k + 1u] + (VELVET_ALBEDO[k + SHEEN_NODES + 1u] - VELVET_ALBEDO[k + 1u]) * u;
        return (a + (b - a) * row.t) * row.most;
    }
    let a: float = SHEEN_ALBEDO[k] + (SHEEN_ALBEDO[k + SHEEN_NODES] - SHEEN_ALBEDO[k]) * u;
    let b: float = SHEEN_ALBEDO[k + 1u] + (SHEEN_ALBEDO[k + SHEEN_NODES + 1u] - SHEEN_ALBEDO[k + 1u]) * u;
    return exp(a + (b - a) * row.t + row.most);
}

[CudaDeviceExport] public func sheenProfile(v: float3, n_i: float3, material: Material) -> SheenProfile {
    let row: SheenRow = sheenRow(material);
    return SheenProfile(row.on, sheenAlbedo(dot(n_i, v), row), select(0.0f, select(exp(row.most), row.most, row.velvet), row.on), row);
}

// h: l's reflective half vector, normalize(l + v)
[CudaDeviceExport] public func sheenVelvetBSDF(l: float3, v: float3, h: float3, n_i: float3, material: Material,
    w: Weights) -> float3 {
    // BSDF = sheen * D * V
    // => BSDF * n_dot_l = sheen * D * V * n_dot_l

    // throughput = BSDF * n_dot_l / PDF
    //            = sheen * D * V * n_dot_l / p_sheen_velvet * 2 * PI

    // r = max(sheen_roughness, SHEEN_LEAST)
    // D = (2 + 1 / r) * (1 - n_dot_h^2)^(0.5 / r) / (2 * PI)
    // V = 1 / (4 * (n_dot_l + n_dot_v - n_dot_l * n_dot_v))
    // f holds D * V
    // => throughput = sheen * f * n_dot_l * 2 * PI / p_sheen_velvet
    //
    // Velvet: s = max(sheen_roughness, 0.01), sin2 = 1 - n_dot_h^2
    // D = exp(-n_dot_h^2 / (sin2 * s^2)) / (PI * s^2 * sin2^2), V = G / (4 * n_dot_l * n_dot_v)
    // G = min(1, 2 * n_dot_h * n_dot_v / v_dot_h, 2 * n_dot_h * n_dot_l / v_dot_h)
    // => throughput = sheen * f * n_dot_l * 2 * PI / p_sheen_velvet, f holding D * V
    let n_dot_h: float = dot(n_i, h);
    let n_dot_l: float = max(dot(n_i, l), 0.0f);
    let n_dot_v: float = max(dot(n_i, v), 0.0f);
    var f: float = 0.0f;
    if (isVelvet(material)) {
        let s2: float = max(material.sheen_roughness, 0.01f) * max(material.sheen_roughness, 0.01f);
        let sin2: float = max(1.0f - n_dot_h * n_dot_h, BIAS);
        f = exp(- n_dot_h * n_dot_h / (sin2 * s2)) / (PI * s2 * sin2 * sin2)
            * min(1.0f, 2.0f * n_dot_h * min(n_dot_l, n_dot_v) / max(abs(dot(h, v)), BIAS))
            / max(4.0f * n_dot_l * n_dot_v, BIAS);
    } else {
        let inv_r: float = 1.0f / max(material.sheen_roughness, SHEEN_LEAST);
        f = (2.0f + inv_r) * pow(max(1.0f - n_dot_h * n_dot_h, 0.0f), 0.5f * inv_r) * 0.5f * INV_PI
            / max(4.0f * (n_dot_l + n_dot_v - n_dot_l * n_dot_v), BIAS);
    }
    return w.sheen * (f * n_dot_l * 2.0f * PI / w.p_sheen_velvet);
}

// Sheen case of sampleBSDF
[CudaDeviceExport] public func sheenVelvetSample(v: float3, n_i: float3, n_i_dot_v: float, material: Material,
    w: Weights, random_state: uint) -> SampleBSDF {
    let random_s: float2 = drawPair(random_state, NOISE_DIR_1);
    let dir: float3 = sheenDirection(random_s, n_i);
    return SampleBSDF(dir, sheenVelvetBSDF(dir, v, normalize(dir + v), n_i, material, w), random_state, false,
        LOBE_SHEEN_VELVET, sheenVelvetPDF(random_s.x, n_i_dot_v, w));
}

// Uniform over n_i's hemisphere
[ForceInline] public func sheenDirection(u: float2, n_i: float3) -> float3 {
    let across: float = sqrt(max(0.0f, 1.0f - u.x * u.x));
    let phi: float = 2.0f * PI * u.y;
    return tangentToWorld(float3(across * cos(phi), u.x, across * sin(phi)), n_i);
}

[CudaDeviceExport] public func sheenVelvetPDF(n_i_dot_l: float, n_i_dot_v: float, w: Weights) -> float {
    // PDF_UNIFORM_HEMISPHERE = 1 / (2 * PI)
    // => PDF = p_sheen_velvet / (2 * PI)
    return select(0.0f, w.p_sheen_velvet * 0.5f * INV_PI, n_i_dot_l > 0.0f && n_i_dot_v > 0.0f);
}

#ifdef FK_TOON
[CudaDeviceExport] public func toonBSDF(l: float3, n_i: float3, profile: ToonProfile, w: Weights) -> float3 {
    // BSDF = toon * P(theta_v) * P(theta_l) / K
    // => BSDF * n_dot_l = toon * P(theta_v) * P(theta_l) * n_dot_l / K

    // throughput = BSDF * n_dot_l / PDF
    //            = toon * P(theta_v) * P(theta_l) * n_dot_l / K / p_toon / P(theta_l) / n_dot_l * K
    //            = toon * P(theta_v) / p_toon

    // view holds P(theta_v)
    // => throughput = toon * view / p_toon
    //
    // Glossy: BSDF = toon * P(alpha) / W, PDF = p_toon * P(alpha) / W
    // => throughput = toon * n_dot_l / p_toon, 0 below the surface
    return w.toon * select(profile.view, max(dot(n_i, l), 0.0f), profile.glossy) / w.p_toon;
}

// Toon case of sampleBSDF
[CudaDeviceExport] public func toonSample(n_i: float3, profile: ToonProfile, w: Weights, random_state: uint)
    -> SampleBSDF {
    let random_t: float2 = drawPair(random_state, NOISE_DIR_1);
    // target = u_1 * K / (2 * PI), t = G^-1(target), H^-1 glossy, closed below a
    // t = t - (G(t) - target) / (P(t) * sin(t) * cos(t)), P(t) * sin(t) glossy, 8 steps from (a + b) / 2
    let a: float = profile.a;
    let target: float = random_t.x * profile.norm / (2.0f * PI);
    var core: float = 0.0f;
    if (profile.glossy) {
        core = acos(clamp(1.0f - target, -1.0f, 1.0f));
    } else {
        core = asin(min(sqrt(2.0f * target), 1.0f));
    }
    var t: float = select((a + profile.b) / 2.0f, core, core < a);
    for (var k: int = 0; k < 8; k++) {
        let slope: float = toonP(t, a, profile.s) * sin(t) * select(cos(t), 1.0f, profile.glossy);
        t = clamp(t - select(0.0f, (toonIntegral(t, a, profile.s, profile.glossy) - target) / slope, slope > 0.0f),
            0.0f, profile.b);
    }
    let phi: float = 2.0f * PI * random_t.y;
    let dir: float3 = tangentToWorld(float3(sin(t) * cos(phi), cos(t), sin(t) * sin(phi)), profile.axis);
    return SampleBSDF(dir, toonBSDF(dir, n_i, profile, w), random_state, dot(n_i, dir) < 0.0f, LOBE_TOON,
        toonPDF(dir, n_i, profile, w));
}

[CudaDeviceExport] public func toonPDF(l: float3, n_i: float3, profile: ToonProfile, w: Weights) -> float {
    // PDF_TOON = P(theta_l) * n_dot_l / K
    // norm holds K, W glossy
    // => PDF = p_toon * P(theta_l) * n_dot_l / K
    // Glossy: PDF = p_toon * P(alpha) / W, cos(alpha) = l . axis
    let n_i_dot_l: float = dot(n_i, l);
    let t: float = angleTo(l, select(n_i, profile.axis, profile.glossy));
    return select(0.0f, w.p_toon * toonP(t, profile.a, profile.s) * select(n_i_dot_l, 1.0f, profile.glossy)
        / profile.norm, profile.glossy || n_i_dot_l > 0.0f);
}
#endif

// The light the coat's microfacet coat_h returns
// l_c = reflect(in_dir, coat_h), n = max(coat_ior, 1.01)
// f_c = F(v_dot_h_c, 1, n) * G1_c_l, 0 where l_c falls below n_c
// Behind, eta_i > eta_o, the coat's inner face: f_c = F(cos_c, n, 1) * G1_c_l
// sin_c = eta_i / n * sqrt(1 - v_dot_h_c^2), cos_c = sqrt(1 - sin_c^2)
[CudaDeviceExport] public func coatFresnel(in_dir: float3, v: float3, coat_h: float3, coat_frame: CoatFrame,
    eta_i: float, behind: bool) -> float {
    let n: float = coat_frame.ior;
    let n_dot_l_c: float = dot(coat_frame.normal, reflect(in_dir, coat_h));
    let v_dot_h_c: float = abs(dot(v, coat_h));
    let sin_c: float = eta_i / n * sqrt(max(1.0f - v_dot_h_c * v_dot_h_c, 0.0f));
    let cos_c: float = sqrt(max(1.0f - sin_c * sin_c, 0.0f));
    return select(0.0f, fresnel(select(v_dot_h_c, cos_c, behind), select(1.0f, n, behind), select(n, 1.0f, behind))
        * smithG1(coat_frame.alpha, n_dot_l_c), n_dot_l_c > 0.0f);
}

// A metal's F averaged over the cosine-weighted hemisphere, F_metal as facetWeights reflects it
// F = 2 * integral_0^1 mu * F_metal(mu) dmu, 2 * integral_0^1 mu * (1 - mu)^5 dmu = 2 * B(2, 6) = 1 / 21
// 2 * integral_0^1 mu * g(mu) dmu = 2 * B(3, 7) * 7^7 / 6^6 = 823543 / 5878656
// F_metal unclamped: F = albedo + (1 - albedo) / 21 - (1 - specular_tint) * edge * 823543 / 5878656
// clamp(F, 0, 1) within 0.0164 of F_metal's own mean for specular_tint in [0, 1], at near black zero-tint metal
// => F = clamp(albedo + (1 - albedo) / 21 - (1 - specular_tint) * edge * 823543 / 5878656, 0, 1)
[ForceInline] func metalMean(material: Material) -> float3 {
    return metalMean(material.albedo, material.specular_tint);
}
[ForceInline] func metalMean(albedo: float3, tint: float3) -> float3 {
    return clamp(albedo + (1.0f - albedo) / 21.0f - (1.0f - tint) * (albedo + (1.0f - albedo) * (7776.0f / 16807.0f)) * (823543.0f / 5878656.0f),
        float3(0.0f), float3(1.0f));
}

// What one bounce off round white metal of roughness r, 0.01 at least, loses of light at cosine mu, to facets below the
// face or behind others, the mean of 1 - G1_l over the visible normals, over that at cosine 0: a fit in u = mu / r^2 by
// whose share of its own mean white returns 0.996 to 1.002 of one light
[ForceInline] func metalLoss(r: float, mu_n: float) -> float {
    let u: float = clamp(mu_n, 0.0f, 1.0f) / (r * r);
    let last: float = 0.5951f + r * (-1.056f - 0.0209f * r);
    return (1.0f + u * (3.2186f + r * (-8.8944f + 9.3419f * r))) / (1.0f + u * (1.0632f + r * (-5.584f + 6.4395f * r)
        + u * (-0.2087f + r * (2.636f - 3.0048f * r) + u * last * last)));
}
// 2 * integral_0^1 mu * metalLoss(r, mu) dmu, a fit within 0.0018 of what white returns
[ForceInline] func metalLossMean(r: float) -> float {
    return r * r * r * r * (167.8618f + r * (-194.8177f + 71.6514f * r))
        / (1.0f + r * (10.8334f + r * (-30.3819f + 46.0889f * r)));
}

// The color of the even lobe under a coat, by F = metalMean
[ForceInline] func metalAgain(F: float3, r: float) -> float3 {
    let q: float = 1.26f - 0.541f * r * r * r / (1.0f + r * (1.4f * r - 1.6f));
    return F * (0.03f + 0.97f * F * q / (1.0f - F * (1.0f - q)));
}
// The color of what a round metal's facets send on, a fit of coloured light walked between Smith's microfacets: F of two bounces,
// F = albedo + (1 - albedo) * rise - k * dip, k = (1 - specular_tint) * edge, then metalOn: F's mean again and again
[ForceInline] func metalDip(albedo: float3, tint: float3) -> float3 {
    return (1.0f - tint) * (albedo + (1.0f - albedo) * (7776.0f / 16807.0f));
}
[ForceInline] func metalOn(r: float, mean: float3) -> float3 {
    let m: float = 0.1957f * r * r * r / (1.0f - 0.5799f * r);
    return (1.0f - m) / (1.0f - m * mean);
}
// Near the first bounce's way F hangs on r, the lower of v.n and l.n, and v.h, by the dip's own shape at both too; two bounces
// share the turn, so where one has the dip of a dark specular_tint half the other has less of it: k^2 * dip * (1 - dip) off F^2
[ForceInline] func metalLater(albedo: float3, tint: float3, r: float, low: float, v_h: float) -> float3 {
    let y: float = 1.0f - low;
    let peak: float = (823543.0f / 46656.0f) * low * (y * y * y * y * y * y);
    let z: float = 1.0f - v_h;
    let peak_h: float = (823543.0f / 46656.0f) * v_h * (z * z * z * z * z * z);
    let rise: float = 0.689f + (0.4715f - 0.4129f * r) * r + (-0.4713f + 0.4042f * r) * low + (-1.119f - 0.2672f * r) * v_h
        + 0.3007f * low * low - 0.3083f * low * v_h + 0.7028f * v_h * v_h;
    let dip: float = 0.342f + (0.0806f - 1.16f * r) * r + (1.486f + 1.183f * r) * low + (-0.7921f + 0.7374f * r) * v_h
        - 0.6634f * low * low - 1.282f * low * v_h + 0.2825f * v_h * v_h + (0.2329f + 0.4782f * r) * peak + (0.001372f + 0.8951f * r) * peak_h;
    let k: float3 = metalDip(albedo, tint);
    let F: float3 = saturate(albedo + (1.0f - albedo) * max(rise, 0.0f) - k * max(dip, 0.0f));
    return saturate(F * F + k * k * (0.06574f - 0.1096f * r - max(dip * (1.0f - dip), 0.0f) * (1.076f - 1.878f * r)));
}
// How much of the walked light a round metal of roughness r has: a third more by each of METAL_TABLE's rows, whose a, c, d stay the same up to 0.28125
[ForceInline] func metalWalked(r: float) -> float {
    return saturate(float(asint(r) - asint(METAL_LOW)) * (1.0f / 3145728.0f));
}
// What goes on evenly has metalSpread(v) * metalSpread(l), each of r and its own cosine: sqrt(metalOn) * F, or sqrt(metalAgain)
[ForceInline] func metalSpread(albedo: float3, tint: float3, r: float, mu_n: float) -> float3 {
    let mu: float = saturate(mu_n);
    let rise: float = 0.5825f + (-0.7477f + 0.4007f * r) * r + (-0.8541f + 0.626f * r) * mu;
    let dip: float = 1.14f + (-0.7422f - 0.3191f * r) * r + (-1.608f + 1.714f * r) * mu;
    let mean: float3 = metalMean(albedo, tint);
    let F: float3 = saturate(albedo + (1.0f - albedo) * max(rise, 0.0f) - metalDip(albedo, tint) * max(dip, 0.0f));
    return lerp(sqrt(metalAgain(mean, r)), sqrt(metalOn(r, mean)) * F, metalWalked(r));
}
// A bare metal of roughness r toward v and the mirrored l, by lobeWeights' formula: one function for all who ask, as it is long
struct MetalWalk {
    float3 even;
    float joint;
    float3 later;
    float round;
    float3 sent;
};
// The even light's part toward l
[noinline] func metalSent(r: float, mu_n: float, albedo: float3, tint: float3) -> float3 {
    let round: float = metalLoss(r, mu_n) / metalLossMean(r);
    if (r <= METAL_LOW) return float3(round);
    return round * metalAt(r, mu_n).w * metalSpread(albedo, tint, r, mu_n);
}
[noinline] func metalWalk(r: float, v_n: float, v_h: float, h_n: float, albedo: float3, tint: float3) -> MetalWalk {
    let l_n: float = 2.0f * v_h * h_n - v_n;
    let round: float = metalLoss(r, l_n) / metalLossMean(r);
    let mean: float3 = metalMean(albedo, tint);
    if (r <= METAL_LOW) return MetalWalk(metalAgain(mean, r), 0.0f, float3(0.0f), round, float3(round));
    let G_v: float = smithG1(r * r, v_n);
    let G_l: float = smithG1(r * r, max(l_n, 0.0f));
    let J: float = 1.0f / max(G_v + G_l - G_v * G_l, 1e-6f);
    let at_v: float4 = metalAt(r, v_n);
    let at_l: float4 = metalAt(r, l_n);
    let toward: float4 = at_v * at_l;
    let q: float = 2.0f * v_h * v_h - 1.0f - v_n * l_n;
    let r2: float = r * r;
    let near: float = J * max(toward.x - toward.y + q * toward.z, 0.0f) * sqrt(max(1.0f - h_n * h_n / (1.0f + 36.13f * r2 * r2 * r2), 0.0f));
    return MetalWalk(at_v.w * metalSpread(albedo, tint, r, v_n), metalWalked(r) * (J - 1.0f),
        metalLater(albedo, tint, r, min(v_n, l_n), abs(v_h)) * metalOn(r, mean) * (metalWalked(r) * near), round, round * at_l.w * metalSpread(albedo, tint, r, l_n));
}
// METAL_TABLE of a bare metal of roughness r at cosine mu: a, c, d, s of lobeWeights, s = 1 at METAL_LOW. Straight between rows,
// even in a float's bits: 0.21875, 0.234375, 0.25, 0.28125 ... 0.9375, 1, and between even steps of
// sqrt(mu * (1 + 2.3 r^2) / (mu + 2.3 r^2)), along which facets of little roughness scatter alike
TABLED([ForceInline]) func metalAt(r: float, mu_n: float) -> float4 {
    let row: float = clamp(float(asint(r) - asint(METAL_LOW)) * (1.0f / 1048576.0f), 0.0f, float(METAL_LINES) - 1.001f);
    let mu: float = clamp(mu_n, 0.0f, 1.0f);
    let x: float = sqrt(mu * (1.0f + 2.3f * r * r) / (mu + 2.3f * r * r)) * float(METAL_NODES - 1u);
    let j: uint = min(uint(x), METAL_NODES - 2u);
    let i: uint = uint(row) * METAL_NODES + j;
    let u: float = x - float(j);
    return lerp(lerp(METAL_TABLE[i], METAL_TABLE[i + 1u], u), lerp(METAL_TABLE[i + METAL_NODES], METAL_TABLE[i + METAL_NODES + 1u], u),
        row - float(uint(row)));
}
static const float METAL_LOW = 0.21875f;  // Up to here a round metal has one even lobe alone, from 0.28125 the walked light, between them both
static const uint METAL_NODES = 20u;
static const uint METAL_LINES = 19u;
static const float4 METAL_TABLE[380] = {
    float4(9.5401044f, 16.563318f, -40.723152f, 1.0f), float4(7.031221f, 10.618999f, -28.5779f, 1.0f),
    float4(4.2960202f, 2.8251879f, -14.143426f, 1.0f), float4(-0.40173511f, 0.66728461f, 0.63550317f, 1.0f),
    float4(0.14695157f, -0.38140193f, 0.19917864f, 1.0f), float4(0.23704177f, -0.18573089f, -0.072046233f, 1.0f),
    float4(0.23753157f, -0.2619974f, 0.18023919f, 1.0f), float4(0.38954039f, -0.18442576f, -0.096309441f, 1.0f),
    float4(0.45994556f, -0.29338967f, 0.097093218f, 1.0f), float4(0.66129772f, -0.33410245f, -0.10371018f, 1.0f),
    float4(0.78185384f, -0.44416538f, -0.025105871f, 1.0f), float4(0.92404649f, -0.65737664f, 0.0544366f, 1.0f),
    float4(1.0235167f, -0.59178204f, -0.10606926f, 1.0f), float4(1.0508745f, -0.69204328f, -0.12893896f, 1.0f),
    float4(1.210324f, -0.86074633f, -0.47409601f, 1.0f), float4(1.0774477f, -0.83369728f, -0.43342219f, 1.0f),
    float4(0.76423117f, -0.53142754f, -0.39147618f, 1.0f), float4(0.69948324f, -0.27281918f, -0.6334285f, 1.0f),
    float4(0.54492927f, 0.032212436f, -0.63651063f, 1.0f), float4(0.3934507f, 0.40128268f, -0.56674384f, 1.0f),
    float4(9.5401044f, 16.563318f, -40.723152f, 3.2166717f), float4(7.031221f, 10.618999f, -28.5779f, 2.4161711f),
    float4(4.2960202f, 2.8251879f, -14.143426f, 1.4401693f), float4(-0.40173511f, 0.66728461f, 0.63550317f, 0.76647843f),
    float4(0.14695157f, -0.38140193f, 0.19917864f, 0.75758857f), float4(0.23704177f, -0.18573089f, -0.072046233f, 0.78733024f),
    float4(0.23753157f, -0.2619974f, 0.18023919f, 0.79458149f), float4(0.38954039f, -0.18442576f, -0.096309441f, 0.82205522f),
    float4(0.45994556f, -0.29338967f, 0.097093218f, 0.82557949f), float4(0.66129772f, -0.33410245f, -0.10371018f, 0.83727072f),
    float4(0.78185384f, -0.44416538f, -0.025105871f, 0.84222849f), float4(0.92404649f, -0.65737664f, 0.0544366f, 0.84621851f),
    float4(1.0235167f, -0.59178204f, -0.10606926f, 0.84615655f), float4(1.0508745f, -0.69204328f, -0.12893896f, 0.85286488f),
    float4(1.210324f, -0.86074633f, -0.47409601f, 0.8529683f), float4(1.0774477f, -0.83369728f, -0.43342219f, 0.84672596f),
    float4(0.76423117f, -0.53142754f, -0.39147618f, 0.85584854f), float4(0.69948324f, -0.27281918f, -0.6334285f, 0.86013687f),
    float4(0.54492927f, 0.032212436f, -0.63651063f, 0.94685743f), float4(0.3934507f, 0.40128268f, -0.56674384f, 0.88890891f),
    float4(9.5401044f, 16.563318f, -40.723152f, 4.850616f), float4(7.031221f, 10.618999f, -28.5779f, 3.4184479f),
    float4(4.2960202f, 2.8251879f, -14.143426f, 1.6831961f), float4(-0.40173511f, 0.66728461f, 0.63550317f, 0.49472848f),
    float4(0.14695157f, -0.38140193f, 0.19917864f, 0.47989537f), float4(0.23704177f, -0.18573089f, -0.072046233f, 0.53093307f),
    float4(0.23753157f, -0.2619974f, 0.18023919f, 0.5439881f), float4(0.38954039f, -0.18442576f, -0.096309441f, 0.59598866f),
    float4(0.45994556f, -0.29338967f, 0.097093218f, 0.59810109f), float4(0.66129772f, -0.33410245f, -0.10371018f, 0.61612985f),
    float4(0.78185384f, -0.44416538f, -0.025105871f, 0.62384957f), float4(0.92404649f, -0.65737664f, 0.0544366f, 0.63253359f),
    float4(1.0235167f, -0.59178204f, -0.10606926f, 0.62751761f), float4(1.0508745f, -0.69204328f, -0.12893896f, 0.64902154f),
    float4(1.210324f, -0.86074633f, -0.47409601f, 0.65193944f), float4(1.0774477f, -0.83369728f, -0.43342219f, 0.64347114f),
    float4(0.76423117f, -0.53142754f, -0.39147618f, 0.67829947f), float4(0.69948324f, -0.27281918f, -0.6334285f, 0.67275636f),
    float4(0.54492927f, 0.032212436f, -0.63651063f, 0.7965239f), float4(0.3934507f, 0.40128268f, -0.56674384f, 0.74578116f),
    float4(9.5401044f, 16.563318f, -40.723152f, 0.48639593f), float4(7.031221f, 10.618999f, -28.5779f, 0.21040209f),
    float4(4.2960202f, 2.8251879f, -14.143426f, 0.00055829599f), float4(-0.40173511f, 0.66728461f, 0.63550317f, 0.00050994079f),
    float4(0.14695157f, -0.38140193f, 0.19917864f, 0.0082771335f), float4(0.23704177f, -0.18573089f, -0.072046233f, 0.0068104134f),
    float4(0.23753157f, -0.2619974f, 0.18023919f, 0.019222776f), float4(0.38954039f, -0.18442576f, -0.096309441f, 0.069698176f),
    float4(0.45994556f, -0.29338967f, 0.097093218f, 0.027957596f), float4(0.66129772f, -0.33410245f, -0.10371018f, 0.010882092f),
    float4(0.78185384f, -0.44416538f, -0.025105871f, 0.0090565241f), float4(0.92404649f, -0.65737664f, 0.0544366f, 0.020858553f),
    float4(1.0235167f, -0.59178204f, -0.10606926f, 0.0053294088f), float4(1.0508745f, -0.69204328f, -0.12893896f, 0.083131947f),
    float4(1.210324f, -0.86074633f, -0.47409601f, 0.12766917f), float4(1.0774477f, -0.83369728f, -0.43342219f, 0.16481526f),
    float4(0.76423117f, -0.53142754f, -0.39147618f, 0.40609614f), float4(0.69948324f, -0.27281918f, -0.6334285f, 0.27065899f),
    float4(0.54492927f, 0.032212436f, -0.63651063f, 0.21133891f), float4(0.3934507f, 0.40128268f, -0.56674384f, 0.586838f),
    float4(5.4204928f, 22.251091f, -31.377347f, 0.33070552f), float4(2.7091384f, 19.414643f, -22.424958f, 0.14997866f),
    float4(-0.033210546f, 12.167973f, -9.8225789f, 0.0022340475f), float4(-0.17107559f, 0.046979013f, 0.49424828f, 0.038932909f),
    float4(0.65701114f, -0.40231061f, -1.1070049f, 0.0602386f), float4(0.10012567f, -0.0087891521f, 0.053256818f, 0.09017126f),
    float4(0.17889876f, -0.09121f, 0.048299207f, 0.14962956f), float4(0.23705474f, -0.14332705f, 0.12285717f, 0.14926486f),
    float4(0.36745932f, -0.22166519f, 0.055907613f, 0.17732245f), float4(0.47500912f, -0.22463753f, 0.018261058f, 0.16280713f),
    float4(0.62487107f, -0.44663401f, 0.056871724f, 0.19086393f), float4(0.79686582f, -0.55626927f, -0.055918782f, 0.18433368f),
    float4(0.93775685f, -0.58006675f, -0.22497426f, 0.16778229f), float4(1.0289097f, -0.79419533f, -0.21653608f, 0.20269432f),
    float4(1.2014137f, -0.80090955f, -0.62723835f, 0.17169367f), float4(0.98693571f, -0.66059481f, -0.54347804f, 0.33973162f),
    float4(0.60460158f, -0.38718607f, -0.31836957f, 0.62470651f), float4(0.57607042f, -0.2611276f, -0.52145808f, 0.69935956f),
    float4(0.58422579f, 0.03666191f, -0.72769017f, 0.38525889f), float4(0.34716818f, 0.36131505f, -0.58802444f, 0.58872241f),
    float4(1.1791936f, 14.095604f, -14.144464f, 0.60650831f), float4(-1.710461f, 11.944764f, -5.3176198f, 0.35702778f),
    float4(-2.6859674f, 8.2443737f, 0.0089385522f, 0.18022683f), float4(0.073349072f, -0.01317276f, -0.075736104f, 0.037083196f),
    float4(-0.22750949f, 0.66722845f, 0.19052882f, 0.0032833893f), float4(0.26851734f, -0.39686444f, -0.091097807f, 0.16559423f),
    float4(0.20372061f, -0.10730592f, -0.030071991f, 0.092652168f), float4(0.3166853f, -0.20144507f, -0.080821089f, 0.1069656f),
    float4(0.47627648f, -0.30812926f, -0.17403458f, 0.034293545f), float4(0.56057013f, -0.30761661f, -0.18630327f, 0.033353988f),
    float4(0.66770452f, -0.45355248f, -0.15789932f, 0.11823724f), float4(0.78749173f, -0.49112073f, -0.22366604f, 0.096057064f),
    float4(0.79833462f, -0.60865934f, -0.094880294f, 0.23787934f), float4(0.96570334f, -0.68749913f, -0.33990735f, 0.22269146f),
    float4(0.9210357f, -0.72111327f, -0.30448055f, 0.32791171f), float4(0.80103415f, -0.65266604f, -0.30187461f, 0.48222817f),
    float4(0.79836949f, -0.45949456f, -0.58184325f, 0.40896212f), float4(0.66880758f, -0.23788397f, -0.64525228f, 0.41358626f),
    float4(0.62472094f, 0.078745133f, -0.80444777f, 0.19573217f), float4(0.33774515f, 0.3537443f, -0.61411298f, 0.60536541f),
    float4(0.63084179f, 2.605225f, -4.9808816f, 0.25955058f), float4(0.5458547f, 1.8864546f, -3.8698281f, 0.16464091f),
    float4(-0.39611492f, 3.731353f, -2.8211779f, 0.11978492f), float4(0.078505273f, -0.29464587f, 0.20588657f, 0.039482684f),
    float4(0.094345051f, 0.0024251292f, -0.040285529f, 0.0042287761f), float4(0.14984174f, -0.15762512f, -0.031593177f, 0.224432f),
    float4(0.14671821f, -0.031195224f, 0.030196564f, 0.17823738f), float4(0.26961056f, -0.25546329f, 0.028688208f, 0.2679722f),
    float4(0.27515927f, -0.086457407f, 0.014871432f, 0.28581753f), float4(0.3579699f, -0.32691443f, 0.14781483f, 0.41771596f),
    float4(0.41806729f, -0.22494434f, 0.0945735f, 0.3817697f), float4(0.49028755f, -0.43769279f, 0.24241885f, 0.46178883f),
    float4(0.59179684f, -0.39916208f, 0.077924651f, 0.42219496f), float4(0.80947354f, -0.6745276f, -0.087333493f, 0.36577858f),
    float4(0.66234927f, -0.57353246f, 0.010284199f, 0.50711314f), float4(0.69229081f, -0.50702577f, -0.2777799f, 0.54520434f),
    float4(0.6940019f, -0.35988834f, -0.52955392f, 0.51878973f), float4(0.50859947f, -0.19181574f, -0.46599633f, 0.63951458f),
    float4(0.47733587f, 0.044251894f, -0.62261855f, 0.55128526f), float4(0.31249945f, 0.3255823f, -0.566038f, 0.67633002f),
    float4(0.59698793f, 1.2646944f, -3.2766162f, 0.13396217f), float4(0.0076215176f, 2.647516f, -2.7631434f, 0.055474819f),
    float4(-0.38502298f, 1.9765223f, -0.74885383f, 0.0028488704f), float4(0.16426595f, -0.68989336f, 0.30220789f, 0.077284991f),
    float4(0.065975461f, 0.0094997975f, -0.029891577f, 0.11791625f), float4(0.03034683f, -0.018166993f, 0.1168112f, 0.33219483f),
    float4(0.11684434f, -0.0028857744f, 0.014801735f, 0.26483298f), float4(0.28864666f, -0.17932671f, -0.092991017f, 0.16490347f),
    float4(0.31859871f, -0.19140706f, -0.059709898f, 0.28627372f), float4(0.38926451f, -0.30225109f, -0.011357209f, 0.36461468f),
    float4(0.41328213f, -0.34030467f, 0.086493636f, 0.44822891f), float4(0.45409438f, -0.31436198f, 0.089792093f, 0.47477478f),
    float4(0.53090973f, -0.42082916f, 0.10588299f, 0.4859764f), float4(0.5589181f, -0.43993049f, 0.075072625f, 0.52581186f),
    float4(0.60456319f, -0.43351777f, -0.070493146f, 0.52922496f), float4(0.64693884f, -0.45309535f, -0.25783515f, 0.54989174f),
    float4(0.66289618f, -0.38443614f, -0.47134873f, 0.5351134f), float4(0.53327319f, -0.21071226f, -0.47969856f, 0.55483583f),
    float4(0.50990167f, 0.055522425f, -0.68915144f, 0.47627057f), float4(0.30133116f, 0.31441851f, -0.59248164f, 0.67429543f),
    float4(0.16251037f, 2.4189728f, -3.8837379f, 0.048390545f), float4(0.1706559f, 1.5421458f, -2.710329f, 0.0089404231f),
    float4(0.0079225337f, 0.54819769f, -0.65845654f, 0.0083826045f), float4(0.066196998f, -0.41819794f, 0.36511053f, 0.14569677f),
    float4(0.0022120868f, 0.044629271f, 0.068037258f, 0.24013547f), float4(0.13280221f, -0.073725035f, -0.06912359f, 0.18067665f),
    float4(0.20482073f, -0.13727971f, -0.093212684f, 0.20902193f), float4(0.12856401f, -0.0031672369f, 0.07062088f, 0.37591223f),
    float4(0.22176956f, -0.1702762f, 0.07811664f, 0.44752733f), float4(0.27512067f, -0.14894619f, 0.046026376f, 0.48178227f),
    float4(0.3278121f, -0.13596523f, 0.072925305f, 0.48266942f), float4(0.44032475f, -0.30537789f, 0.052983288f, 0.51675068f),
    float4(0.47782135f, -0.31545885f, 0.1299293f, 0.50430373f), float4(0.53384144f, -0.45314287f, 0.12131514f, 0.56288565f),
    float4(0.6223062f, -0.46840179f, -0.0871718f, 0.53113159f), float4(0.56752151f, -0.33199887f, -0.22056376f, 0.59239832f),
    float4(0.49199694f, -0.27856811f, -0.28464026f, 0.68820089f), float4(0.38786135f, -0.17261024f, -0.29010419f, 0.74178489f),
    float4(0.40343644f, 0.046264795f, -0.54305159f, 0.66903498f), float4(0.27838921f, 0.28192979f, -0.51846088f, 0.74683264f),
    float4(-0.26179505f, 4.7969345f, -6.2600747f, 0.021648158f), float4(-0.21953779f, 2.8486779f, -3.3619803f, 0.0076531237f),
    float4(0.085998839f, 0.024349563f, -0.38449751f, 0.032238476f), float4(-0.046866484f, -0.020023813f, 0.38796624f, 0.14099316f),
    float4(0.093455075f, -0.027023667f, -0.10067611f, 0.1210184f), float4(0.060544849f, 0.0028997301f, 0.043492887f, 0.26353404f),
    float4(0.095810901f, -0.022346818f, 0.060520763f, 0.33235947f), float4(0.097364544f, -0.013022361f, 0.11046173f, 0.45674575f),
    float4(0.15929547f, -0.10262134f, 0.088695763f, 0.53892945f), float4(0.21147886f, -0.12732077f, 0.10329848f, 0.57526253f),
    float4(0.27334471f, -0.19715119f, 0.16643401f, 0.59772413f), float4(0.33330582f, -0.15238974f, 0.089733902f, 0.59783611f),
    float4(0.39467678f, -0.26307198f, 0.19155456f, 0.60468801f), float4(0.46991427f, -0.34182797f, 0.15824806f, 0.59237544f),
    float4(0.53226621f, -0.3865958f, 0.0016759579f, 0.59842534f), float4(0.53138269f, -0.31904378f, -0.18248797f, 0.62809404f),
    float4(0.43567997f, -0.23803466f, -0.22291842f, 0.73108611f), float4(0.35174771f, -0.13891012f, -0.24976114f, 0.78222266f),
    float4(0.34590741f, 0.03661664f, -0.4630525f, 0.76640203f), float4(0.25432599f, 0.2484226f, -0.46581382f, 0.80236017f),
    float4(0.2327194f, 5.5870744f, -10.358641f, 0.016447939f), float4(-0.0031912681f, 2.7006295f, -4.3425876f, 0.013499739f),
    float4(0.032926859f, -0.025670701f, -0.035957052f, 0.038709346f), float4(0.014908133f, 0.048007181f, 0.0082867043f, 0.11450898f),
    float4(0.033262866f, -0.0038096496f, 0.0069350519f, 0.24723353f), float4(0.048448581f, 0.015902475f, 0.036446663f, 0.31018523f),
    float4(0.10891521f, -0.084017555f, -0.0075334131f, 0.39944847f), float4(0.10649543f, -0.039604286f, 0.037699386f, 0.51044234f),
    float4(0.18004723f, -0.11325296f, 0.0043690585f, 0.54232244f), float4(0.23151215f, -0.14466438f, 0.015011418f, 0.58329826f),
    float4(0.27996429f, -0.184034f, 0.065020946f, 0.61608744f), float4(0.33716872f, -0.21184073f, 0.053975904f, 0.63887263f),
    float4(0.36120017f, -0.22224864f, 0.1092755f, 0.67492676f), float4(0.42464569f, -0.29275679f, 0.12907732f, 0.65513721f),
    float4(0.48170711f, -0.32730183f, 0.0057770333f, 0.6533131f), float4(0.48696263f, -0.31360159f, -0.083334818f, 0.66786275f),
    float4(0.45386479f, -0.26387165f, -0.17189831f, 0.69710259f), float4(0.40133352f, -0.16564225f, -0.26684269f, 0.71425989f),
    float4(0.3872796f, 0.042600701f, -0.50565713f, 0.6750624f), float4(0.30622406f, 0.27184476f, -0.51314601f, 0.64691983f),
    float4(1.4620817f, 5.9846117f, -17.522309f, 0.046706095f), float4(0.68734836f, 3.3987733f, -9.1389512f, 0.056745823f),
    float4(0.0024793108f, 0.012650682f, -0.010428782f, 0.099339953f), float4(0.023152381f, 0.0020689454f, -0.0070105103f, 0.14733039f),
    float4(0.01653753f, 0.02303045f, 0.016870462f, 0.2667609f), float4(0.026196446f, 0.0079697548f, 0.023451884f, 0.38228537f),
    float4(0.033003303f, 0.0084936391f, 0.059269279f, 0.48654893f), float4(0.042513954f, 0.0095216948f, 0.10262173f, 0.58022178f),
    float4(0.083174446f, -0.037739209f, 0.099676313f, 0.64354983f), float4(0.11427516f, -0.047194467f, 0.11308057f, 0.6985676f),
    float4(0.16740214f, -0.10438153f, 0.11327839f, 0.73161689f), float4(0.20338129f, -0.097933539f, 0.10776221f, 0.76299573f),
    float4(0.26760377f, -0.14944391f, 0.085775478f, 0.76514529f), float4(0.33476517f, -0.19009138f, 0.040182263f, 0.75390755f),
    float4(0.39384631f, -0.24083373f, 0.013672831f, 0.73533845f), float4(0.42246458f, -0.24881781f, -0.027670499f, 0.72743507f),
    float4(0.44965229f, -0.2479568f, -0.17711799f, 0.72476136f), float4(0.42983882f, -0.1470138f, -0.32613591f, 0.73389533f),
    float4(0.36638418f, 0.039400853f, -0.45454497f, 0.76506461f), float4(0.28500395f, 0.22642032f, -0.45808803f, 0.77065986f),
    float4(3.3375771f, 5.2578729f, -19.980487f, 0.027582669f), float4(2.2269339f, 2.390687f, -12.302237f, 0.024082245f),
    float4(0.0040064276f, 0.0037670704f, 0.015087175f, 0.086577342f), float4(0.0058652334f, -0.0061582935f, -0.0045085397f, 0.19812584f),
    float4(-0.0028732108f, 0.023267901f, 0.01771254f, 0.3076371f), float4(-0.015224702f, 0.04859735f, 0.022943404f, 0.44350073f),
    float4(-0.010124716f, 0.064236889f, 0.035813373f, 0.54011187f), float4(-0.0066554213f, 0.054913549f, 0.063428274f, 0.64124592f),
    float4(0.0084857728f, 0.039958489f, 0.090496671f, 0.71534758f), float4(0.034199951f, 0.022868532f, 0.093240473f, 0.77513053f),
    float4(0.066268214f, -0.017102867f, 0.099364343f, 0.82340391f), float4(0.12255054f, -0.071581052f, 0.079582385f, 0.84108365f),
    float4(0.18522046f, -0.13146112f, 0.058844828f, 0.84572234f), float4(0.25799761f, -0.15715686f, -0.004900191f, 0.83601069f),
    float4(0.34288371f, -0.20712646f, -0.09157281f, 0.81582114f), float4(0.4248221f, -0.24336777f, -0.20795909f, 0.79183002f),
    float4(0.51551286f, -0.17883783f, -0.42391468f, 0.74284644f), float4(0.485015f, -0.13560753f, -0.39284128f, 0.74173245f),
    float4(0.37668037f, 0.034568287f, -0.40171312f, 0.80556334f), float4(0.2628638f, 0.16049926f, -0.36777218f, 0.86304377f),
    float4(1.7657269f, 5.1987263f, -11.552517f, 0.0060103181f), float4(1.0670105f, 3.2932525f, -7.0661308f, 0.0022762691f),
    float4(0.017201879f, 0.028088977f, -0.050035738f, 0.096358336f), float4(0.0040387917f, 0.019022973f, 0.0014774119f, 0.23274775f),
    float4(0.00077314593f, 0.024667396f, 0.0099554548f, 0.37477389f), float4(5.267246e-05f, -0.0068911864f, 0.013323789f, 0.53132297f),
    float4(0.0047098817f, -0.0096025201f, 0.022588408f, 0.65587824f), float4(0.01689025f, -0.052711691f, 0.020653629f, 0.77310994f),
    float4(0.037107687f, -0.076283788f, 0.038909809f, 0.84313554f), float4(0.072903424f, -0.10533254f, 0.020614832f, 0.88981124f),
    float4(0.12056338f, -0.093168779f, 0.010721536f, 0.89051995f), float4(0.19288525f, -0.11777123f, -0.049973345f, 0.87052587f),
    float4(0.2686182f, -0.1309295f, -0.089739271f, 0.83298602f), float4(0.34698725f, -0.12147529f, -0.15248578f, 0.79667345f),
    float4(0.43735493f, -0.13695021f, -0.24436672f, 0.74939114f), float4(0.51621338f, -0.1418213f, -0.33870431f, 0.70843485f),
    float4(0.59838186f, -0.15313244f, -0.513085f, 0.66347863f), float4(0.60703831f, -0.044413098f, -0.56241656f, 0.64105951f),
    float4(0.54923549f, -0.016536965f, -0.47275891f, 0.6541266f), float4(0.54919088f, 0.21070123f, -0.37315855f, 0.51993861f),
    float4(0.29907453f, 2.4736601f, -2.5936275f, 0.00011248035f), float4(0.49176379f, 0.68559343f, -3.2960327f, 0.011089137f),
    float4(-0.02596057f, -0.030648323f, 0.20502716f, 0.11451184f), float4(0.0019883236f, 0.0083173845f, -0.0062749681f, 0.23925345f),
    float4(-0.0063804209f, 0.022117904f, 0.011665382f, 0.38230728f), float4(-0.013880715f, 0.0092509389f, 0.022189286f, 0.53340775f),
    float4(-0.0089620081f, 0.017478713f, 0.025210746f, 0.65019847f), float4(-0.010217093f, -0.0040451941f, 0.029974274f, 0.77930658f),
    float4(1.2626537e-06f, 0.0088748889f, 0.030440979f, 0.87068716f), float4(0.027242001f, -0.051506349f, 0.040942354f, 0.92008345f),
    float4(0.07452138f, -0.033171835f, 0.018757309f, 0.93035082f), float4(0.14669612f, -0.10122119f, -0.028361008f, 0.90842379f),
    float4(0.22095456f, -0.11776278f, -0.063001391f, 0.87887404f), float4(0.30915875f, -0.067077976f, -0.16891126f, 0.84548951f),
    float4(0.39071355f, -0.097963579f, -0.21497476f, 0.81043079f), float4(0.48519731f, -0.087796941f, -0.31035095f, 0.76311251f),
    float4(0.59180057f, -0.037765631f, -0.48350902f, 0.70353733f), float4(0.67476994f, 0.005030282f, -0.67958528f, 0.65304695f),
    float4(0.64309509f, -0.044186144f, -0.58963382f, 0.67110824f), float4(0.63371758f, 0.18510669f, -0.41655134f, 0.62788062f),
    float4(0.12923847f, 0.58171232f, -1.268843f, 0.052694672f), float4(0.03811935f, -0.88814495f, -0.97879053f, 0.086639357f),
    float4(-0.0085959464f, 0.053984844f, 0.17045028f, 0.10828324f), float4(0.0026677522f, -0.036869485f, -0.019735983f, 0.22452738f),
    float4(-0.014382155f, -0.018771198f, 0.020182595f, 0.37550163f), float4(-0.010833275f, 0.010747376f, 0.012252271f, 0.49569476f),
    float4(-0.018851008f, 0.039135498f, 0.028031236f, 0.63227028f), float4(-0.011173606f, 0.012986805f, 0.032096406f, 0.72911466f),
    float4(-0.027358911f, 0.054047977f, 0.063495177f, 0.86062465f), float4(-0.0073568923f, 0.047422444f, 0.0449753f, 0.92363948f),
    float4(0.020543986f, 0.090900338f, 0.050112843f, 0.96630399f), float4(0.0717487f, 0.057953727f, 0.016191822f, 0.97236487f),
    float4(0.15691931f, 0.060776527f, -0.063002348f, 0.94113129f), float4(0.25251537f, 0.03604098f, -0.13669665f, 0.89929015f),
    float4(0.34197117f, -0.059116753f, -0.14263422f, 0.85848724f), float4(0.46590169f, 0.028932309f, -0.33023055f, 0.80948771f),
    float4(0.56601208f, 0.033451199f, -0.40288471f, 0.77029738f), float4(0.68636115f, 0.1358123f, -0.59108437f, 0.71760443f),
    float4(0.72689747f, -0.036550433f, -0.62590406f, 0.7070802f), float4(0.77095236f, -0.073260122f, -0.41936168f, 0.67587153f),
    float4(0.003156169f, 0.27453016f, -0.66552046f, 0.047370736f), float4(-0.014594367f, -0.20140137f, 0.0050593766f, 0.080158594f),
    float4(0.0065455275f, 0.10526038f, 0.00336844f, 0.098169023f), float4(-0.0024754556f, 0.015135734f, -0.0065586327f, 0.2257782f),
    float4(-0.024294213f, 0.013144078f, 0.019997442f, 0.3767975f), float4(-0.020402715f, -0.022046822f, 0.0035407556f, 0.48993326f),
    float4(-0.037771906f, -0.030418267f, 0.032607706f, 0.62974072f), float4(-0.029857669f, -0.054190333f, 0.024284306f, 0.72527547f),
    float4(-0.028413006f, -0.041570014f, 0.015324955f, 0.82090496f), float4(-0.037087687f, -0.050804744f, 0.035236121f, 0.91851241f),
    float4(-0.012825941f, -0.049041684f, 0.033127474f, 0.96430727f), float4(0.025056737f, -0.078661529f, 0.021272076f, 0.98991667f),
    float4(0.10277966f, -0.045110374f, -0.025258271f, 0.97074119f), float4(0.21349002f, -0.053157685f, -0.12934539f, 0.92684819f),
    float4(0.31855108f, -0.12641135f, -0.11904212f, 0.89036917f), float4(0.44754441f, -0.010357379f, -0.30844593f, 0.84569459f),
    float4(0.56787344f, 0.021308928f, -0.3517047f, 0.80914127f), float4(0.69079872f, -0.017561973f, -0.44726556f, 0.77668868f),
    float4(0.82922679f, -0.014819881f, -0.65264394f, 0.73602711f), float4(0.94096472f, 0.12048437f, -0.64467495f, 0.70619446f),
    float4(0.11128302f, 1.8253153f, -1.9522171f, 0.079169476f), float4(-0.067419849f, -0.18651012f, -0.11974452f, 0.12691993f),
    float4(0.021457555f, -0.0066292518f, 0.038868218f, 0.080456738f), float4(-0.009233683f, -0.070500114f, -0.0024600564f, 0.22186926f),
    float4(-0.024906117f, -0.041219159f, 0.010742316f, 0.35637655f), float4(-0.037032035f, 0.0046272111f, 0.015380949f, 0.48801524f),
    float4(-0.037423732f, 0.0055611761f, 0.0050943714f, 0.59637918f), float4(-0.054264976f, 0.016124834f, 0.014747464f, 0.71834562f),
    float4(-0.043489881f, 0.022876378f, 0.015770639f, 0.7971451f), float4(-0.048097396f, 0.027472169f, 0.01396905f, 0.88395257f),
    float4(-0.05025837f, 0.072580736f, 0.023248242f, 0.95872389f), float4(-0.019678435f, 0.076351878f, 0.024421533f, 0.99165648f),
    float4(0.031532511f, 0.16747195f, 0.0070230035f, 1.0056787f), float4(0.12153663f, 0.2041082f, -0.026864313f, 0.98681776f),
    float4(0.24656565f, 0.16442932f, -0.10062923f, 0.94624659f), float4(0.39843952f, 0.11901279f, -0.18491419f, 0.89687004f),
    float4(0.57226725f, 0.0097916116f, -0.25903035f, 0.84398059f), float4(0.74691996f, -0.0915055f, -0.40055895f, 0.80253121f),
    float4(0.94299325f, -0.13368212f, -0.6625202f, 0.7612845f), float4(1.1221407f, 0.052902464f, -1.1048468f, 0.73744029f),
    float4(-0.09097909f, -0.7137349f, 0.76763542f, 0.14192704f), float4(-0.12576534f, 0.10417022f, 0.10352639f, 0.18735647f),
    float4(0.04217882f, -0.020297847f, -0.034186973f, 0.0623196f), float4(-0.016924376f, 0.030433654f, -0.0039620782f, 0.22832864f),
    float4(-0.029563395f, 0.019048606f, -0.0069792946f, 0.34875684f), float4(-0.034980256f, 0.011643734f, 0.0021583672f, 0.46200827f),
    float4(-0.040952616f, -0.0034314913f, 0.011853186f, 0.57228249f), float4(-0.049592609f, 0.012346578f, 0.014882433f, 0.67710734f),
    float4(-0.058822115f, -0.0038672172f, 0.026215335f, 0.77345139f), float4(-0.053272044f, -0.023814046f, 0.019805167f, 0.84652083f),
    float4(-0.067867793f, -0.001334258f, 0.011619359f, 0.9252718f), float4(-0.061045932f, -0.062883212f, 0.007987805f, 0.97837447f),
    float4(-0.026741039f, -0.068020508f, -0.028018372f, 1.0048842f), float4(0.037619841f, -0.13177054f, -0.061822997f, 1.0100555f),
    float4(0.16753209f, -0.12688919f, -0.051662966f, 0.97967235f), float4(0.35203438f, -0.074772004f, -0.23275176f, 0.92983603f),
    float4(0.55559683f, -0.025363475f, 0.10222424f, 0.88343738f), float4(0.80719881f, 0.051123129f, -0.24347062f, 0.83051836f),
    float4(1.0553673f, 0.20705679f, -0.32403177f, 0.79338133f), float4(1.2974665f, -0.13784302f, -0.96103694f, 0.77119188f)};

// What the coat's inner face of IOR n returns of the base's diffuse light
// R_e = 2 * integral_0^1 F(x, 1, n) * x dx
//     = 1/2 + (n - 1)(3n + 1) / (6 (n + 1)^2) + n^2 (n^2 - 1)^2 / (n^2 + 1)^3 * ln((n - 1) / (n + 1))
//       - 2 n^3 (n^2 + 2n - 1) / ((n^2 + 1)(n^4 - 1)) + 8 n^4 (n^4 + 1) / ((n^2 + 1)(n^4 - 1)^2) * ln(n)
// R_i = 1 - (1 - R_e) / n^2
[ForceInline] func coatInner(n: float) -> float {
    let n2: float = n * n;
    let n4: float = n2 * n2;
    let r_e: float = 0.5f + (n - 1.0f) * (3.0f * n + 1.0f) / (6.0f * (n + 1.0f) * (n + 1.0f))
        + n2 * (n2 - 1.0f) * (n2 - 1.0f) / ((n2 + 1.0f) * (n2 + 1.0f) * (n2 + 1.0f))
        * log((n - 1.0f) / (n + 1.0f))
        - 2.0f * n2 * n * (n2 + 2.0f * n - 1.0f) / ((n2 + 1.0f) * (n4 - 1.0f))
        + 8.0f * n4 * (n4 + 1.0f) / ((n2 + 1.0f) * (n4 - 1.0f) * (n4 - 1.0f)) * log(n);
    return 1.0f - (1.0f - r_e) / n2;
}

// What a diffuse under a coat returns of even light
[ForceInline] func coatDiffuse(material: Material) -> float3 {
    var diffuse: float3 = material.albedo;
#ifdef FK_TOON
    // Rough: of even light albedo * (1 - lost) / (1 - albedo * lost), roughDiffuse's cosine mean
    if (roughDiffuseUsed() && material.diffuse_roughness > 0.0f) {
        let lost: float = roughLost(material.diffuse_roughness);
        diffuse *= (1.0f - lost) / (1.0f - roughColor(material) * lost);
    }
#endif
    return diffuse;
}

// A base's light between it and the coat, summed over its bounces: it crosses the coat in, is returned by base, R_i of that by
// the coat's inner face, across the coat and back each time, and leaves across it
// series = coat_tint * sum_k (base * R_i * coat_tint^2)^k * (1 - R_i) * coat_tint, k = 0 -> inf
// => series = coat_tint^2 * (1 - R_i) / (1 - coat_tint^2 * base * R_i)
[ForceInline] func coatSeries(coat_frame: CoatFrame, material: Material, base: float3) -> float3 {
    let tint2: float3 = material.coat_tint * material.coat_tint;
    return tint2 * (1.0f - coat_frame.inner) / (1.0f - tint2 * base * coat_frame.inner);
}

[CudaDeviceExport] public func coatBSDF(w: Weights) -> float3 {
    // BSDF = material.coat * D_c * G1_c_v * G1_c_l * F_c / (4 * n_dot_v * n_dot_l)
    // => BSDF * n_dot_l = material.coat * D_c * G1_c_v * G1_c_l * F_c / (4 * n_dot_v)

    // throughput = BSDF * n_dot_l / PDF
    //            = material.coat * D_c * G1_c_v * G1_c_l * F_c / (4 * n_dot_v) / p_coat / G1_c_v / D_c * (4 * n_dot_v)
    //            = material.coat * G1_c_l * F_c / p_coat

    // coat holds material.coat * F_c * G1_c_l * scale, * coat_tint^2 behind
    // => throughput = coat / p_coat
    return w.coat / w.p_coat;
}

// Coat case of sampleBSDF: the mirror about the coat's microfacet coat_h
[CudaDeviceExport] public func coatSample(in_dir: float3, v: float3, coat_h: float3, coat_frame: CoatFrame,
    w: Weights, random_state: uint) -> SampleBSDF {
    return SampleBSDF(normalize(reflect(in_dir, coat_h)), coatBSDF(w), random_state, false, LOBE_COAT,
        coatPDF(v, coat_h, coat_frame, w));
}

[CudaDeviceExport] public func coatPDF(v: float3, coat_h: float3, coat_frame: CoatFrame, w: Weights) -> float {
    // PDF_VNDF = G1_c_v * v_dot_h_c * D_c / n_dot_v
    // JACOBIAN = 1 / (4 * v_dot_h_c)
    // PDF_COAT = PDF_VNDF * JACOBIAN
    // => PDF_COAT = G1_c_v * D_c / (4 * n_dot_v)
    // => PDF = p_coat * PDF_COAT
    let alpha_c: float = coat_frame.alpha;
    // A smooth coat's mirror: a delta lobe
    if (!(alpha_c > 0.0f)) {
        return 0.0f;
    }
    let n_dot_v: float = dot(coat_frame.normal, v);
    // No facet leans to the normal's other side
    return select(0.0f, w.p_coat * (smithG1(alpha_c, n_dot_v) * trowbridgeReitz(alpha_c, coat_frame.normal, coat_h)
        / (4.0f * n_dot_v)), dot(coat_frame.normal, coat_h) > 0.0f);
}

[CudaDeviceExport] public func refractBSDF(G1_l: float, material: Material, w: Weights) -> float3 {
    // Microfacet term
    // BSDF = refract_weight * v_dot_h / n_dot_v / n_dot_l * D * G * JACOBIAN * sqrt(albedo), refract_weight holding
    // (1 - F), sqrt(albedo) per crossing
    // => BSDF * n_dot_l = refract_weight * v_dot_h / n_dot_v * D * G * JACOBIAN * sqrt(albedo)

    // throughput = BSDF * n_dot_l / PDF
    //            = refract_weight * v_dot_h / n_dot_v * D * G * JACOBIAN * sqrt(albedo) / G1_v / v_dot_h / D * n_dot_v
    //              / JACOBIAN
    //            = refract_weight * G * sqrt(albedo) / G1_v

    // G = G1_v * G1_l
    // => throughput = refract_weight * G1_l * sqrt(albedo)
    // ior = 1 => G1_l = 1
    // thin => the density of what leaves, all of it: throughput = refract_weight * sqrt(albedo)
    var masking: float = select(G1_l, 1.0f, material.ior == 1.0f);
    if (isThin(material)) masking = 1.0f;
    return w.refract_weight * masking * sqrt(material.albedo) / w.p_refract;
}

// A sheet of no thickness (thin): its refraction is the GGX reflection mirrored through it, what the reflection sends
// into the sheet left there, so that all of it leaves behind
[ForceInline] public func isThin(material: Material) -> bool {
    return thinUsed() && material.dispersion < 0.0f;
}
// The refraction's half vector of out_dir, a thin sheet's the reflection's toward out_dir mirrored
[ForceInline] public func crossedHalf(v: float3, out_dir: float3, n_i: float3, eta_i: float, eta_o: float,
    material: Material) -> float3 {
    if (isThin(material)) {
        return normalize(v + out_dir - 2.0f * dot(out_dir, n_i) * n_i);
    }
    return refractedHalf(v, out_dir, n_i, eta_i, eta_o);
}
// l behind n_i's sheet, on whichever side of it: l - (n_i_dot_l + |n_i_dot_l|) * n_i
[ForceInline] func thinned(l: float3, n_i: float3) -> float3 {
    return l - (dot(l, n_i) + abs(dot(l, n_i))) * n_i;
}
// PDF = p_refract * (PDF_REFLECT(l mirrored) + PDF_REFLECT(l)), the reflection's densities of both that leave as l
[CudaDeviceExport] public func thinPDF(v: float3, l: float3, n_i: float3, alpha: float, frame: AnisotropicFrame,
    w: Weights) -> float {
    if (!(dot(l, n_i) < 0.0f)) {
        return 0.0f;
    }
    return w.p_refract * (reflectedPDF(v, l - 2.0f * dot(l, n_i) * n_i, n_i, alpha, frame)
        + reflectedPDF(v, l, n_i, alpha, frame));
}
// PDF_VNDF(h) / (4 * v_dot_h), h the half vector of v and l, 0 where it lies below n_i's plane
[ForceInline] func reflectedPDF(v: float3, l: float3, n_i: float3, alpha: float, frame: AnisotropicFrame) -> float {
    let h: float3 = normalize(v + l);
    let v_dot_h: float = dot(v, h);
    let pdf_h: float = vndfPDF(v, h, n_i, dot(n_i, v), alpha, frame, v_dot_h);
    return select(0.0f, pdf_h / (4.0f * v_dot_h), pdf_h > 0.0f);
}

// Refractive case of sampleBSDF, through its half vector ggx_n
[CudaDeviceExport] public func refractSample(ggx_n: float3, n_i: float3, alpha: float, frame: AnisotropicFrame,
    material: Material, w: Weights, pdf_h: float, eta_i: float, eta_o: float, random_state: uint) -> SampleBSDF {
    // Refraction is valid
    return SampleBSDF(w.refracted, refractBSDF(maskingG1(w.refracted, n_i, -1.0f, alpha, frame), material, w),
        random_state, true, LOBE_REFRACT, refractPDF(dot(w.refracted, ggx_n), pdf_h, w, eta_i, eta_o));
}

// pdf_h holds PDF_VNDF
[CudaDeviceExport] public func refractPDF(l_dot_h: float, pdf_h: float, w: Weights, eta_i: float, eta_o: float)
    -> float {
    // JACOBIAN = eta_o^2 * |l_dot_h| / (eta_i * v_dot_h + eta_o * l_dot_h)^2

    // PDF_VNDF = G1_v * v_dot_h * D / n_dot_v
    // PDF_REFRACT = PDF_VNDF * JACOBIAN
    //             = G1_v * v_dot_h * D / n_dot_v * JACOBIAN

    // PDF = PDF_REFRACT
    //     = G1_v * v_dot_h * D / n_dot_v * JACOBIAN
    let denom: float = eta_i * w.v_dot_h + eta_o * l_dot_h;
    return select(0.0f, w.p_refract * pdf_h * eta_o * eta_o * abs(l_dot_h) / (denom * denom),
        eta_i != eta_o && l_dot_h < 0.0f);
}

[CudaDeviceExport] public func reflectBSDF(G1_l: float, w: Weights) -> float3 {
    // Torrance-Sparrow
    // BSDF = reflect_weight * D * G * F / (4 * n_dot_v * n_dot_l)
    // => BSDF * n_dot_l = reflect_weight * D * G * F / (4 * n_dot_v)

    // throughput = BSDF * n_dot_l / PDF
    //            = reflect_weight * D * G * F / (4 * n_dot_v) / G1_v / D * (4 * n_dot_v)
    //            = reflect_weight * G * F / G1_v

    // G = G1_v * G1_l
    // => throughput = reflect_weight * G1_l * F, 0 where p_reflect = 0 (a black metal's F 0 there): the select
    // guards the 0 / 0 NaN
    return select(float3(0.0f), w.reflect_weight * G1_l * w.F / w.p_reflect, w.p_reflect > 0.0f);
}

// Reflective case of sampleBSDF, off its half vector ggx_n
[CudaDeviceExport] public func reflectSample(in_dir: float3, ggx_n: float3, n_i: float3, alpha: float,
    frame: AnisotropicFrame, w: Weights, pdf_h: float, random_state: uint) -> SampleBSDF {
    let dir: float3 = normalize(reflect(in_dir, ggx_n));
    return SampleBSDF(dir, reflectBSDF(maskingG1(dir, n_i, 1.0f, alpha, frame), w), random_state, false,
        LOBE_REFLECT, reflectPDF(pdf_h, w));
}

// pdf_h holds PDF_VNDF
[CudaDeviceExport] public func reflectPDF(pdf_h: float, w: Weights) -> float {
    // PDF_VNDF = G1_v * v_dot_h * D / n_dot_v
    // JACOBIAN = 1 / (4 * v_dot_h)
    // PDF_REFLECT = PDF_VNDF * JACOBIAN
    // => PDF_REFLECT = G1_v * D / (4 * n_dot_v)

    // PDF = PDF_REFLECT
    // => PDF = G1_v * D / (4 * v_dot_n)
    return select(0.0f, w.p_reflect * pdf_h / (4.0f * w.v_dot_h), pdf_h > 0.0f);
}

// SampleBSDF takes in incoming direction, surface normal, material and random state and returns an outgoing direction with throughput according to the BSDF for global illumination

[CudaDeviceExport] public func sampleBSDF(in_dir: float3, n: float3, HELD_MAT material: Material, eta_i: float, eta_o: float, facets: Facets, random_init: uint, screen_space: float2) -> SampleBSDF {
    var none: Toward = Toward(float3(0.0f), 0.0f, false, false, float3(0.0f));
    return sampleToward(in_dir, n, material, eta_i, eta_o, facets, random_init, none);
}

// sampleBSDF, and what it sends toward a light sample past the first bounce
[ForceInline] func sampleToward(in_dir: float3, n: float3, HELD_MAT material: Material, eta_i: float, eta_o: float, facets: Facets,
    random_init: uint, inout toward: Toward) -> SampleBSDF {
    var random_state: uint = random_init;
    // Basic dot products
    let v: float3 = negate(in_dir);
    let n_dot_v: float = dot(n, v);
    let n_i: float3 = facing(n, v);
    let n_i_dot_v: float = abs(n_dot_v);
    // Material constants
    let alpha: float = material.roughness * material.roughness;
    // Sample using GGX importance sampling for potential refractive or reflective case
    let frame: AnisotropicFrame = anisotropicFrame(material, n_i);
    let sheen_profile: SheenProfile = sheenProfile(v, n_i, material);
    let coat_frame: CoatFrame = coatFrame(material, n_i);
    let ggx_n: float3 = facets.h;
    // Coat: its microfacet over the base lobes
    let coat_h: float3 = facets.coat_h;
    // The lobes' weights of ggx_n
    let w: Weights = lobeWeights(in_dir, v, n_i, facets, ggx_n, coat_h, frame, sheen_profile, coat_frame,
        material, eta_i, eta_o);

    let random_p: Random = draw(random_state, NOISE_LOBE);
    random_state = random_p.state;
    // Sheen case
    if (random_p.value < w.p_sheen_velvet) {
        return sheenVelvetSample(v, n_i, n_i_dot_v, material, w, random_state);
    }
    // Coat case
    if (coatUsed() && material.coat > 0.0f && random_p.value - w.p_sheen_velvet < w.p_coat) {
        return coatSample(in_dir, v, coat_h, coat_frame, w, random_state);
    }
    // The base lobes over the rest
    let u: float = random_p.value - w.p_sheen_velvet - w.p_coat;
    // Diffuse case
    if (u < w.p_diffuse) {
        return diffuseSample(u, v, n_i, n_i_dot_v, material, w, random_state);
    }
#ifdef FK_TOON
    // Toon case
    if (isToon(material) && u < w.p_diffuse + w.p_toon) {
        return toonSample(n_i, toonProfile(v, n_i, material), w, random_state);
    }
    let toon_share: float = w.p_toon;
#else
    let toon_share: float = 0.0f;
#endif
    // The VNDF's density of ggx_n, the refraction's and the reflection's
    let pdf_h: float = vndfPDF(v, ggx_n, n_i, n_i_dot_v, alpha, frame, w.v_dot_h);
    // Rough glass and stretched metals, whose light another facet may stop
    if (bouncesOn(material, eta_i, eta_o)) {
        let refracts: bool = u - toon_share < w.p_diffuse + w.p_refract;
        var sampled: SampleBSDF;
        if (refracts) sampled = refractSample(ggx_n, n_i, alpha, frame, material, w, pdf_h, eta_i, eta_o, random_state);
        else sampled = reflectSample(in_dir, ggx_n, n_i, alpha, frame, w, pdf_h, random_state);
        var carried: float3;
        let leaves: float = glassLeaving(w, random_init, v, sampled.unit_direction, n_i, alpha, frame, refracts, carried);
        let random_g: Random = pcg(stream(random_state, STREAM_FACETS));
        let stopped: bool = random_g.value >= leaves;
        sampled.pdf *= leaves;
        // Stopped, it goes on as a stretched metal's or as glass's by their shares of onward, a round metal's part ends
        let share: float = rgb_to_greyscale(w.brushed) / max(rgb_to_greyscale(w.onward), LEAST_NORMAL);
        let metal: bool = !refracts && pcg(stream(random_state, STREAM_FACETS + 3u)).value < share;
        let onward: float3 = select((w.onward - w.brushed) / (1.0f - share), w.brushed / share, metal);
        sampled.throughput = select(select(w.F * carried, onward, stopped) / w.p_reflect, refractBSDF(1.0f, material, w),
            refracts);
        if (!stopped) {
            if (!refracts && metalLayered(material, w.gloss < 0.0f))
                sampled.throughput += w.brushed
                    * ((metalUnder(v, sampled.unit_direction, n_i, w.mean, coldCopy(material)) - 1.0f) / w.p_reflect);
            return sampled;
        }
        let height: float = facetHeight(random_init, maskingG1(v, n_i, 1.0f, alpha, frame), refracts);
        if (metal) {
            // What layers pass of it where it leaves, and of what it sends the light sample
            let before: float3 = toward.lit;
            sampled = bounceOn<true>(sampled, height, random_g, n_i, alpha, frame, coldCopy(material), eta_i, eta_o, toward);
            if (metalLayered(material, w.gloss < 0.0f)) {
                sampled.throughput *= metalUnder(v, sampled.unit_direction, n_i, w.mean, coldCopy(material));
                if (toward.density > 0.0f) toward.lit = before + (toward.lit - before) * metalUnder(v, toward.l, n_i, w.mean, coldCopy(material));
            }
            return sampled;
        }
        return bounceOn<false>(sampled, height, random_g, n_i, alpha, frame, coldCopy(material), eta_i, eta_o, toward);
    }
    // Refractive case
    if (u - toon_share < w.p_diffuse + w.p_refract) {
        var sampled: SampleBSDF = refractSample(ggx_n, n_i, alpha, frame, material, w, pdf_h, eta_i, eta_o, random_state);
        if (isThin(material)) sampled.pdf = thinPDF(v, sampled.unit_direction, n_i, alpha, frame, w);
        return sampled;
    }
    // Otherwise assume reflective case.
    return reflectSample(in_dir, ggx_n, n_i, alpha, frame, w, pdf_h, random_state);
}

// Rough glass and stretched metals: a bounce that another facet stops bounces on there, not lost: Smith's microsurface
static const uint STREAM_FACETS = 640u;
static const uint STREAM_ASKED = 648u; // One for each of a mix's closures
[CudaDeviceExport] public func bouncesOn(material: Material, eta_i: float, eta_o: float) -> bool {
    return roughGlassUsed() && ((material.transmission * (1.0f - material.metallic) > 0.0f && material.roughness > 0.0f
        && eta_i != eta_o && !isThin(material)) || brushedMetal(material));
}
// Whether anisotropicFrame stretches a metal's facets
[ForceInline] func brushedMetal(material: Material) -> bool {
    return anisotropyUsed() && material.metallic > 0.0f && material.anisotropy != 0.0f && material.roughness > 0.0f;
}

// The chance by which a light sample asks for rough glass's further bounces. Of a ray leaving at cosine mu a share of about
// Lambda = alpha^2 tan^2 / 4 is stopped by another facet: 64 times that of the mirrored and of the refracted way, 1 once they
// are frequent, so that one asked for weighs at most 1 / 64 of the light more in the variance. Of a stretched metal always
[CudaDeviceExport] public func bouncesAsked(material: Material, eta_i: float, eta_o: float, mu: float) -> float {
    if (brushedMetal(material) || (anisotropyUsed() && material.anisotropy != 0.0f)) return 1.0f;
    let alpha: float = material.roughness * material.roughness;
    let sine: float = max(1.0f - mu * mu, 0.0f);
    let bent: float = eta_i * eta_i / (eta_o * eta_o) * sine;
    return min(16.0f * alpha * alpha * (1.0f + sine / max(mu * mu, LEAST_NORMAL) + bent / max(abs(1.0f - bent), LEAST_NORMAL)), 1.0f);
}

// Smith's facets stand at heights C, uniform from 0 at the bottom to 1 on top (Heitz et al. 2016), and turn toward w the
// area sigma(w) = (n.w + |(alpha_x * w.x, alpha_y * w.y, n.w)|) / 2. With Lambda = sigma(-w) / |n.w| a ray going up along
// w from C leaves with the chance C^Lambda, else meets a facet at C * u^(-1 / Lambda), u the number that said so; one
// going down meets one at C * u^(1 / Lambda), the first ray, from 1, at u^G1_v. Beyond the face C is 1 - C
func facetArea(w: float3, n: float3, alpha: float, frame: AnisotropicFrame) -> float {
    let mu: float = dot(n, w);
    let across: float3 = anisotropicLocal(w, frame.tangent, n) * float3(frame.alphas, 0.0f);
    let spread: float = select(alpha * alpha * max(1.0f - mu * mu, 0.0f), dot(across, across), frame.alphas.x > 0.0f);
    let root: float = sqrt(mu * mu + spread);
    // sigma for mu < 0 without the difference of near equal numbers
    return 0.5f * select(mu + root, spread / max(root - mu, LEAST_NORMAL), mu < 0.0f);
}

// The chance that a ray along w leaves from height, above n's side of the face
[CudaDeviceExport] public func leavingChance(height: float, w: float3, n: float3, alpha: float, frame: AnisotropicFrame)
    -> float {
    let mu: float = dot(n, w);
    return select(0.0f, pow(height, facetArea(negate(w), n, alpha, frame) / max(mu, LEAST_NORMAL)), mu > 0.0f);
}

// The height, above the side of the face light then is on, of the facet it first meets, by a number of the vertex's own
public func facetHeight(random_state: uint, G1_v: float, refracted: bool) -> float {
    let height: float = pow(pcg(stream(random_state, STREAM_FACETS + 2u)).value, G1_v);
    return select(height, 1.0f - height, refracted);
}

// The chance that light leaves rough glass toward l from its facet, and what it then carries of its lobe: glass's part and
// a stretched metal's whole, a round metal's masked by G1_l on average over the heights, as its rebounces give back the
// rest:
// G1_l / E[C^Lambda] = 1 - (1 - G1_v) * (1 - G1_l)
[CudaDeviceExport] public func glassLeaving(w: Weights, random_state: uint, v: float3, l: float3, n_i: float3,
    alpha: float, frame: AnisotropicFrame, refracted: bool, out carried: float3) -> float {
    let metal: float3 = select(1.0f - w.onward / w.F, float3(0.0f), refracted || w.F == float3(0.0f));
    let G1_v: float = maskingG1(v, n_i, 1.0f, alpha, frame);
    carried = 1.0f - metal * ((1.0f - G1_v) * (1.0f - maskingG1(l, n_i, 1.0f, alpha, frame)));
    return leavingChance(facetHeight(random_state, G1_v, refracted), l, select(n_i, negate(n_i), refracted), alpha, frame);
}

// Density of a way l off the facet h that v sees, reflected or refracted: v_dot_h * D(h) / sigma(v), times 1 / (4 *
// v_dot_h) or eta_b^2 * |l_dot_h| / (eta_a * v_dot_h + eta_b * l_dot_h)^2
func facetPDF(v: float3, h: float3, l: float3, n: float3, alpha: float, frame: AnisotropicFrame, eta_a: float,
    eta_b: float) -> float {
    let v_dot_h: float = dot(v, h);
    let l_dot_h: float = dot(l, h);
    let denom: float = eta_a * v_dot_h + eta_b * l_dot_h;
    return select(trowbridgeReitz(alpha, n, h), anisotropicD(anisotropicLocal(h, frame.tangent, n), frame.alphas),
        frame.alphas.x > 0.0f) / max(facetArea(v, n, alpha, frame), LEAST_NORMAL)
        * select(0.25f, v_dot_h * eta_b * eta_b * -l_dot_h / max(denom * denom, LEAST_NORMAL), l_dot_h < 0.0f);
}

// A light sample toward l of PDF density, a sky's or a lamp's, and what rough glass's further bounces send there, each
// weighed as lobeSum weighs a lobe or, sky, skyLobes
struct Toward {
    float3 l;
    float density;
    bool competing;
    bool sky;
    float3 lit;
}

// What a facet of glass, or METAL, mirrors or passes, and glass's chance to draw it
[ForceInline] func facetFresnel<let METAL: bool>(material: Material, half: HalfTerms, passes: bool) -> float3 {
    if (METAL) return metalFresnel(material, half.v_dot_h);
    return select(half.F_dielectric, 1.0f - half.F_dielectric, passes);
}
[ForceInline] func facetShare<let METAL: bool>(F: float3) -> float {
    if (METAL) return 1.0f;
    return rgb_to_greyscale(F);
}

// A ray off a facet of rough glass, or METAL, that another one stops from height by the number stopped, bounced on until it
// leaves.
// Its pdf is minus the last bounce's density, for its weight against a light sample alone: BSDF() holds the first bounce
[noinline] func bounceOn<let METAL: bool>(first: SampleBSDF, start: float, stopped: Random, n_i: float3, alpha: float,
    frame: AnisotropicFrame, material: Material, eta_i: float, eta_o: float, inout toward: Toward) -> SampleBSDF {
    let r: float = glossR(material, eta_i, eta_o);
    let eta_level: float = (1.0f + r) / (1.0f - r);
    var ray: SampleBSDF = first;
    var height: float = start;
    var random_g: Random = stopped;
    for (var bounce: uint = 0u; bounce < 128u; bounce++) {
        let n: float3 = select(n_i, negate(n_i), ray.refracted);
        let eta_a: float = select(eta_i, eta_o, ray.refracted);
        let eta_b: float = select(eta_o, eta_i, ray.refracted);
        let v: float3 = negate(ray.unit_direction);
        // Up from height it leaves or, as down, meets the next facet
        let chance: float = leavingChance(height, ray.unit_direction, n, alpha, frame);
        if (bounce > 0u && random_g.value < chance) {
            ray.pdf = min(ray.pdf * chance, -LEAST_NORMAL);
            ray.lobe = select(LOBE_REFLECT, LOBE_REFRACT, ray.refracted);
            return ray;
        }
        height = min(height * pow(random_g.value, dot(n, ray.unit_direction)
            / -max(facetArea(v, n, alpha, frame), LEAST_NORMAL)), 1.0f);
        if (toward.density > 0.0f) {
            let beyond: bool = dot(n, toward.l) < 0.0f;
            var h: float3 = select(reflectedHalf(ray.unit_direction, toward.l), refractedHalf(v, toward.l, n, eta_a, eta_b), beyond);
            h *= sign(dot(h, n));
            let half: HalfTerms = halfTerms(ray.unit_direction, v, n, h, frame, material, eta_a, eta_b, r * r, eta_level, float3(1.0f), false);
            if (half.v_dot_h > 0.0f && beyond == (dot(toward.l, h) < 0.0f) && !(METAL && beyond)) {
                let F: float3 = facetFresnel<METAL>(material, half, beyond);
                let pdf: float = facetPDF(v, h, toward.l, n, alpha, frame, eta_a, eta_b)
                    * leavingChance(select(height, 1.0f - height, beyond), toward.l, select(n, negate(n), beyond), alpha, frame);
                let ratio: float = select(0.0f, pdf * facetShare<METAL>(F) / toward.density, toward.competing);
                toward.lit += ray.throughput * F * select(float3(1.0f), sqrt(material.albedo), beyond)
                    * (pdf / select(1.0f + ratio * ratio, toward.density * (1.0f + ratio), toward.sky));
            }
        }
        let random_1: Random = pcg(random_g.state);
        let random_2: Random = pcg(random_1.state);
        let random_f: Random = pcg(random_2.state);
        random_g = pcg(random_f.state);
        let h: float3 = halfVector(v, n, alpha, frame, float2(random_1.value, random_2.value));
        let half: HalfTerms = halfTerms(ray.unit_direction, v, n, h, frame, material, eta_a, eta_b, r * r, eta_level, float3(1.0f), false);
        // Glass mirrors by the chance F, a metal always
        let F: float = facetShare<METAL>(half.F_dielectric);
        let passes: bool = random_f.value >= F;
        ray.throughput *= select(float3(1.0f), sqrt(material.albedo), passes) * facetFresnel<METAL>(material, half, passes)
            / select(F, 1.0f - F, passes);
        ray.unit_direction = select(normalize(reflect(ray.unit_direction, h)), half.refracted, passes);
        ray.pdf = -select(F, 1.0f - F, passes) * facetPDF(v, h, ray.unit_direction, n, alpha, frame, eta_a, eta_b);
        ray.refracted = ray.refracted != passes;
        height = select(height, 1.0f - height, passes);
    }
    ray.throughput = float3(0.0f);
    return ray;
}

// What rough glass's further bounces send toward a light sample, over its density: sampleBSDF's own by numbers apart
[noinline] [CudaDeviceExport] public func glassToward(in_dir: float3, l: float3, n: float3, HELD_MAT material: Material,
    eta_i: float, eta_o: float, refracted: bool, facets: Facets, random_init: uint, density: float, competing: bool,
    sky: bool) -> float3 {
    var toward: Toward = Toward(l, density, competing, sky, float3(0.0f));
    if (refracted != (dot(n, l) * dot(n, in_dir) > 0.0f)) return float3(0.0f);
    sampleToward(in_dir, n, material, eta_i, eta_o, facets, stream(random_init, STREAM_FACETS + 1u), toward);
    return toward.lit;
}

[CudaDeviceExport] public func drawFacets(in_dir: float3, n: float3, HELD_MAT material: Material, random_state: uint) -> Facets {
    return pathFacets(in_dir, n, material, random_state, 0.0f);
}
// Of a path at a wavelength: what layers pass by its index there, as all else at the face
[CudaDeviceExport] public func pathFacets(in_dir: float3, n: float3, HELD_MAT material: Material, random_state: uint,
    wavelength: float) -> Facets {
    let v: float3 = negate(in_dir);
    let n_i: float3 = facing(n, v);
    var state: uint = random_state;
    let coat_frame: CoatFrame = coatFace(material, n_i);
    var facets: Facets = facetsAt(in_dir, n_i, sampleHalfVector(v, n_i, material.roughness * material.roughness,
        anisotropicFrame(material, n_i), state, NOISE_HALF_1), coatHalf(v, coat_frame, random_state), material, coat_frame);
    // The gloss between material.ior and 1, as vertexEta's; a metal whole has none
    let whole: bool = material.metallic >= 1.0f;
    if (layeredBy(material, coat_frame) && (whole || material.transmission < 1.0f))
        facets.mean = layersMean(select(glossR(material, 1.0f, wavelengthIor(material, wavelength)), 0.0f, whole), n_i,
            coldCopy(material), coat_frame);
    return facets;
}

// sampleBSDF's coat microfacet, drawn from random_state as sampleBSDF draws it: the VNDF's of alpha_c about n_c, 0
// without coat or where v lies below it
[CudaDeviceExport] public func coatHalf(v: float3, coat_frame: CoatFrame, random_state: uint) -> float3 {
    if (!(dot(coat_frame.normal, v) > 0.0f)) {
        return float3(0.0f);
    }
    var state: uint = random_state;
    return sampleHalfVector(v, coat_frame.normal, coat_frame.alpha, AnisotropicFrame(float3(0.0f), float2(0.0f)), state,
        NOISE_COAT_1);
}

// The reflection's and the sheen's half vector of out_dir
// A half vector of the sum of its two directions, 0 where they cancel, to which no lobe has a density
[ForceInline] func halfOf(sum: float3) -> float3 { return sum * rsqrt(max(dot(sum, sum), LEAST_NORMAL)); }
[CudaDeviceExport] public func reflectedHalf(in_dir: float3, out_dir: float3) -> float3 {
    // Reflective half-vector
    return halfOf(negate(in_dir) + out_dir);
}

// The refraction's half vector of out_dir, facing n_i
[CudaDeviceExport] public func refractedHalf(v: float3, out_dir: float3, n_i: float3, eta_i: float, eta_o: float)
    -> float3 {
    // Refractive half-vector (eq. 16)
    return facing(halfOf(negate(eta_i * v + eta_o * out_dir)), n_i);
}

// I = L * PI * radius^2, the sphere's projected area
// => L = color * intensity / (PI * radius^2)
[CudaDeviceExport] public func pointLightRadiance(color: float3, intensity: float, radius: float) -> float3 {
    return color * intensity / (PI * radius * radius);
}

// If the ray is inside a medium, apply Beer's law for absorption.
[CudaDeviceExport] public func beerLambert(distance: float, absorption: float3) -> float3 {
    // The amount of light transmitted is T = exp(-sigma_a * d).
    // sigma_a = -ln(absorption)
    let absorption_coefficient: float3 = max(absorption, float3(BIAS));
    return exp(distance * log(absorption_coefficient));
}

[CudaDeviceExport] public func vertexEta(material: Material, n_dot_v: float) -> float2 {
    // Seen from behind only where light passes: an opaque closure, in a mix that transmits or under a smooth normal tilted
    // away, is met from the air on either side
    let is_entering: bool = n_dot_v < 0.0f && material.transmission > 0.0f;
    // Incident side is air, outgoing side is material (entering)
    let eta_i: float = select(1.0f, material.ior, is_entering);
    // Incident side is material, outgoing side is air (exiting)
    let eta_o: float = select(material.ior, 1.0f, is_entering);
    return float2(eta_i, eta_o);
}

// Light parts by wavelength only through a dispersive material's refraction
[CudaDeviceExport] public func dispersive(material: Material) -> bool {
    return material.dispersion > 0.0f && material.ior != 1.0f;
}

// Cauchy n(λ) = A + B / λ^2 through n_d = ior with Abbe number V = (n_d - 1) / (n_F - n_C) = 1 / dispersion, λ in um
// n_F - n_C = B (1 / λ_F^2 - 1 / λ_C^2) = (n_d - 1) dispersion
// => n(λ) = n_d + (n_d - 1) dispersion (1 / λ^2 - 1 / λ_d^2) / (1 / λ_F^2 - 1 / λ_C^2)
[CudaDeviceExport] public func dispersedIor(ior: float, dispersion: float, wavelength: float) -> float {
    // From 1 on flat: the colour of its part past the point, met by every index as at the d line, as Bidirectional takes it off
    if (!(dispersion > 0.0f) || wavelength >= 1.0f) {
        return ior;
    }
    let b: float = (ior - 1.0f) * dispersion / (1.0f / (LINE_F * LINE_F) - 1.0f / (LINE_C * LINE_C));
    let n: float = ior + b * (1.0f / (wavelength * wavelength) - 1.0f / (LINE_D * LINE_D));
    // Cauchy's curve falls below 1, and below 0, at Abbe numbers under 0.66
    return select(n, max(n, 1.0f), ior >= 1.0f);
}

// w(λ), linear between the nodes
[CudaDeviceExport] public func wavelengthWeights(wavelength: float) -> float3 {
    let x: float = clamp((wavelength - WAVELENGTH_LEAST) / WAVELENGTH_STEP, 0.0f, 80.0f);
    let i: uint = min(uint(x), 79u);
    let k: uint = 3u * i;
    let a: float3 = float3(WAVELENGTH_WEIGHTS[k], WAVELENGTH_WEIGHTS[k + 1u], WAVELENGTH_WEIGHTS[k + 2u]);
    let b: float3 = float3(WAVELENGTH_WEIGHTS[k + 3u], WAVELENGTH_WEIGHTS[k + 4u], WAVELENGTH_WEIGHTS[k + 5u]);
    return a + (b - a) * (x - float(i));
}

// u in bin i, CDF_i <= u < CDF_i+1: λ = λ_i + Δ (u - CDF_i) / (CDF_i+1 - CDF_i), p(λ) = (CDF_i+1 - CDF_i) / Δ
// => (λ, p(λ))
[CudaDeviceExport] public func sampleWavelength(u: float) -> float2 {
    var low: uint = 0u;
    var high: uint = 79u;
    while (low < high) {
        let middle: uint = (low + high + 1u) / 2u;
        if (WAVELENGTH_CDF[middle] <= u) {
            low = middle;
        } else {
            high = middle - 1u;
        }
    }
    let mass: float = WAVELENGTH_CDF[low + 1u] - WAVELENGTH_CDF[low];
    return float2(WAVELENGTH_LEAST + WAVELENGTH_STEP * (float(low) + (u - WAVELENGTH_CDF[low]) / mass),
        mass / WAVELENGTH_STEP);
}

// Wavelength at the first dispersive hit
public static const uint STREAM_WAVELENGTH = 512u;

// Wavelength stratum of a pixel's sample n of 128 over all frames: n * 2^32 / golden ratio from a fixed offset per
// pixel, its top 7 bits
[CudaDeviceExport] public func wavelengthStratum(pixel: uint, n: uint) -> uint {
    return (stream(pixel, STREAM_WAVELENGTH) + n * 2654435769u) >> 25u;
}

// u within that stratum: (stratum + u) / 128
[CudaDeviceExport] public func stratifiedWavelengthU(pixel: uint, n: uint, u: float) -> float {
    return (float(wavelengthStratum(pixel, n)) + u) / 128.0f;
}

// integral w_c(λ) r(λ) dλ = rgb_c, 0 <= r(λ) <= max(rgb) for rgb >= 0
// r(λ) = dot(rgb, S_i + (S_i+1 - S_i) * (x - i)), x = (λ - 0.38) / 0.005
TABLED() [CudaDeviceExport] public func upsample(rgb: float3, wavelength: float) -> float {
    let x: float = clamp((frac(wavelength) - WAVELENGTH_LEAST) / WAVELENGTH_STEP, 0.0f, 80.0f);
    let i: uint = min(uint(x), 79u);
    let k: uint = 3u * i;
    let a: float3 = float3(SPECTRAL_PRIMARIES[k], SPECTRAL_PRIMARIES[k + 1u], SPECTRAL_PRIMARIES[k + 2u]);
    let b: float3 = float3(SPECTRAL_PRIMARIES[k + 3u], SPECTRAL_PRIMARIES[k + 4u], SPECTRAL_PRIMARIES[k + 5u]);
    return dot(rgb, a + (b - a) * (x - float(i)));
}

// Indices at the path's wavelength past its first dispersive hit, at the material's IOR before (wavelength 0)
func wavelengthIor(HELD_MAT material: Material, wavelength: float) -> float {
    if (wavelength > 0.0f) return dispersedIor(material.ior, material.dispersion, wavelength);
    return material.ior;
}
[CudaDeviceExport] public func wavelengthEta(material: Material, n_dot_v: float, wavelength: float) -> float2 {
    var refractive: Material = material;
    refractive.ior = wavelengthIor(material, wavelength);
    return vertexEta(refractive, n_dot_v);
}

// Colour at accumulation: f_c = w_c(λ) / p(λ) * upsample(f, λ), f the light a path of λ's indices brings by the scene's
// three colours: E_λ[f_c] = f_c, so that tints and media multiply as on any path; of wavelength 0 unchanged
[CudaDeviceExport] public func pathColor(f: float3, weight: float3, wavelength: float) -> float3 {
    if (wavelength > 0.0f) {
        return weight * upsample(f, wavelength);
    }
    return f;
}

// Decide between next event estimation and emission on the next hit, as the path tracer does
[CudaDeviceExport] public func neeDecision(material: Material, n_dot_v: float, eta_i: float, eta_o: float) -> bool {
    // Calculate fresnel term
    let F_n: float3 = mix(float3(fresnel(abs(n_dot_v), eta_i, eta_o)), material.albedo, material.metallic);
    let F_n_greyscale: float = rgb_to_greyscale(F_n);
    let diffuse_factor_estimate: float = max((1.0f - F_n_greyscale) * (1.0f - material.metallic) * (1.0f - material.transmission), 0.0f);
    return diffuse_factor_estimate > 0.04f || material.roughness > 0.1f;
}

// eta_i = eta_o => F = 0, l = -v, G1_l = 1
// => throughput = transmission * (1 - metallic) * sqrt(albedo), a pane's two crossings tinted by the albedo once
[CudaDeviceExport] public func straightThrough(material: Material) -> float3 {
    return material.transmission * (1.0f - material.metallic) * sqrt(material.albedo);
}

#ifdef FK_HAIR
// Hair, baked per lobe p (R, TT, TRT, rest) in nt rows of theta and np columns of phi
[CudaDeviceExport] public func hairRow(in_dir: float3, t: float3, out_dir: float3, p: uint, w: float, alpha: float, nt: uint) -> float {
    let width: float = w * HAIR_WIDTHS[p % 4u];
    let cone: float = asin(clamp(dot(out_dir, t), -1.0f, 1.0f)) - asin(clamp(dot(in_dir, t), -1.0f, 1.0f)) - HAIR_TILTS[p % 4u] * alpha;
    return (asinh(cone / width) / asinh(PI / width) + 1.0f) * 0.5f * float(nt);
}
// Column of out_dir's azimuth about t, relative to the reversed view
[CudaDeviceExport] public func hairColumn(in_dir: float3, t: float3, out_dir: float3, np: uint) -> float {
    let o: float3 = worldToTangent(out_dir, t);
    let v: float3 = worldToTangent(in_dir, t);
    return frac((atan2(o.z, o.x + LEAST_NORMAL) - atan2(- v.z, LEAST_NORMAL - v.x)) / (2.0f * PI) + 0.5f) * float(np);
}
[CudaDeviceExport] public func hairDirection(in_dir: float3, t: float3, p: uint, row: float, column: float, w: float, alpha: float, nt: uint, np: uint) -> float3 {
    let v: float3 = worldToTangent(in_dir, t);
    let width: float = w * HAIR_WIDTHS[p % 4u];
    let theta: float = asin(clamp(dot(in_dir, t), -1.0f, 1.0f)) + HAIR_TILTS[p % 4u] * alpha + width * sinh((row * 2.0f / float(nt) - 1.0f) * asinh(PI / width));
    let phi: float = column * 2.0f * PI / float(np) - PI + atan2(- v.z, LEAST_NORMAL - v.x);
    return tangentToWorld(float3(cos(theta) * cos(phi), sin(theta), cos(theta) * sin(phi)), t);
}
#ifdef FK_RESTIR
// Baked hair: a level's record, its sums and their search, a slice's f cos and PDF, connected and sampled
// The record of hair's level, hair's length the level + 1: the lobes' width, R's factor of it (its coat), offset,
// its rows' image; its slices, rows, columns; its lobes' weights
func hairLevel<S: IScene>(scene: S, hair: float3) -> float4[3] {
    let first: uint = 3u * (uint(length(hair) + 0.5f) - 1u);
    return { scene.hairRecord(first), scene.hairRecord(first + 1u), scene.hairRecord(first + 2u) };
}
// Running sums of a level's rows (image 0) or columns (1), RGBA by lobe, filtered at x and y
func hairSums<S: IScene>(scene: S, record: float4[3], image: uint, x: float, y: float) -> float4 {
    return scene.hairTexel(2u * uint(record[0].w) + 2u * image + 1u, float2(x / select(record[1].y + 1.0f,
        record[1].z + 2.0f, image != 0u), y / select(record[1].x, 16.0f * record[1].x, image != 0u)));
}
func hairSearch<S: IScene>(scene: S, record: float4[3], image: uint, y: float, p: uint, q: float, count: uint) -> uint {
    var low: uint = 0u;
    var high: uint = count - 1u;
    while (low < high) {
        let middle: uint = (low + high + 1u) / 2u;
        if (hairSums(scene, record, image, float(middle) + 0.5f, y)[p] <= q) low = middle; else high = middle - 1u;
    }
    return low;
}
// Rows of lobe p's poles for the viewer at in_angle
func hairPoles(record: float4[3], p: uint, w: float, a: float, in_angle: float) -> float2 {
    let nt: float = record[1].y;
    let tilt: float = in_angle + HAIR_TILTS[p] * record[0].z;
    return float2(clamp((asinh((- PI / 2.0f - tilt) / w) / a + 1.0f) * nt / 2.0f, 0.0f, nt),
        clamp((asinh((PI / 2.0f - tilt) / w) / a + 1.0f) * nt / 2.0f, 0.0f, nt));
}
// Baked hair at slice o: per lobe its weight times the densities of its row y[p] and of column x, lobe R tinted by
// the Specular Tint, an artistic extension: a tint <= 1 adds nothing
func hairSlice<S: IScene>(scene: S, record: float4[3], o: float, y: float4, x: float, u: float3, tint: float3,
    binned: bool, out density: float, in_angle: float) -> float3 {
    let nt: float = record[1].y;
    let np: float = record[1].z;
    let c: float = select(x - 0.5f - np * floor((x - 0.5f) / np), floor(x), binned);
    var n: float4[3];
    var total: float4 = float4(0.0f);
    var all: float4 = total;
    for (var k: uint = 0u; k < 3u; k++) {
        let level: float = o * 16.0f + saturate(u[k]) * 15.0f + 0.5f;
        n[k] = hairSums(scene, record, 1u, c + 1.5f, level) - hairSums(scene, record, 1u, c + 0.5f, level);
        if (binned) total = total + hairSums(scene, record, 1u, np + 0.5f, level);
    }
    if (binned) all = record[2] * hairSums(scene, record, 0u, nt + 0.5f, o + 0.5f);
    var f: float3 = float3(0.0f);
    density = 0.0f;
    for (var p: uint = 0u; p < 4u; p++) {
        let w: float = record[0].x * select(1.0f, record[0].y, p == 0u) * HAIR_WIDTHS[p];
        let a: float = asinh(PI / w);
        let r: float = select(clamp(y[p] - 0.5f, 0.0f, nt - 1.0f), floor(y[p]), binned);
        // A branch, not a select: the sums are read only for a row on the table
        var m: float = 0.0f;
        if (y[p] >= 0.0f && y[p] < nt) m = (record[2] * (hairSums(scene, record, 0u, r + 1.5f, o + 0.5f)
            - hairSums(scene, record, 0u, r + 0.5f, o + 0.5f)))[p] / (w * cosh((2.0f * y[p] / nt - 1.0f) * a) * a
            * 2.0f / nt) * np / (2.0f * PI);
        let pole: float2 = hairPoles(record, p, w, a, in_angle); // The lobe whole between the poles
        let scale: float = hairSums(scene, record, 0u, nt + 0.5f, o + 0.5f)[p] / max((hairSums(scene, record, 0u,
            pole.y + 0.5f, o + 0.5f) - hairSums(scene, record, 0u, pole.x + 0.5f, o + 0.5f))[p], 1e-30f);
        f = f + m * scale * float3(n[0][p], n[1][p], n[2][p]) * select(float3(1.0f), tint, p == 0u);
        density += m * scale * (n[0][p] + n[1][p] + n[2][p]) / max(all.x * total.x + all.y * total.y
            + all.z * total.z + all.w * total.w, 1e-30f);
    }
    return f;
}
// f cos toward out_dir and its density, blended between the slices about the viewer's sine
func connectBakedHair<S: IScene>(scene: S, hair: float3, albedo: float3, tint: float3, in_dir: float3,
    out_dir: float3) -> SampleBSDF {
    let t: float3 = normalize(hair);
    let record: float4[3] = hairLevel(scene, hair);
    let no: float = record[1].x;
    // Its slices even in the viewer's angle from pole to pole
    let s: float = clamp((asin(clamp(- dot(in_dir, t), -1.0f, 1.0f)) / PI + 0.5f) * (no - 1.0f), 0.0f, no - 1.0f);
    let o: float = min(floor(s), no - 2.0f);
    var y: float4;
    for (var p: uint = 0u; p < 4u; p++)
        y[p] = hairRow(in_dir, t, out_dir, p, record[0].x * select(1.0f, record[0].y, p == 0u), record[0].z,
            uint(record[1].y));
    let x: float = hairColumn(in_dir, t, out_dir, uint(record[1].z));
    let cosine: float = max(length(cross(out_dir, t)), BIAS); // cos theta, off 0 along the fiber by BIAS
    let in_angle: float = asin(clamp(dot(in_dir, t), -1.0f, 1.0f));
    var near: float;
    var far: float;
    var unused: float;
    let f: float3 = hairSlice(scene, record, o, y, x, albedo, tint, false, unused, in_angle) * (1.0f - (s - o))
        + hairSlice(scene, record, o + 1.0f, y, x, albedo, tint, false, unused, in_angle) * (s - o);
    hairSlice(scene, record, o, y, x, albedo, tint, true, near, in_angle);
    hairSlice(scene, record, o + 1.0f, y, x, albedo, tint, true, far, in_angle);
    let density: float = near * (1.0f - (s - o)) + far * (s - o);
    return SampleBSDF(out_dir, select(float3(0.0f), f / density, density > 0.0f), 0u, false, select(LOBE_REFRACT,
        LOBE_REFLECT, dot(out_dir, - in_dir) > dot(out_dir, t) * dot(- in_dir, t)), density / cosine);
}
// Direction sampled by slice, lobe, row and column, each by its running sums
func sampleBakedHair<S: IScene>(scene: S, hair: float3, albedo: float3, tint: float3, in_dir: float3,
    state: uint) -> SampleBSDF {
    let t: float3 = normalize(hair);
    let record: float4[3] = hairLevel(scene, hair);
    let no: float = record[1].x;
    let nt: float = record[1].y;
    let np: float = record[1].z;
    let s: float = clamp((asin(clamp(- dot(in_dir, t), -1.0f, 1.0f)) / PI + 0.5f) * (no - 1.0f), 0.0f, no - 1.0f);
    var r: Random = pcg(state);
    let o: float = min(floor(s), no - 2.0f) + float(r.value < s - min(floor(s), no - 2.0f));
    let all: float4 = record[2] * hairSums(scene, record, 0u, nt + 0.5f, o + 0.5f);
    var n: float4[3];
    var mass: float4 = float4(0.0f);
    for (var k: uint = 0u; k < 3u; k++) {
        n[k] = all * hairSums(scene, record, 1u, np + 0.5f, o * 16.0f + saturate(albedo[k]) * 15.0f + 0.5f);
        mass = mass + n[k];
    }
    r = pcg(r.state);
    var q: float = r.value * (mass.x + mass.y + mass.z + mass.w);
    var p: uint = 0u;
    var k: uint = 0u;
    for (; p < 3u && q >= mass[p]; p++) q -= mass[p];
    r = pcg(r.state);
    for (q = r.value * mass[p]; k < 2u && q >= n[k][p]; k++) q -= n[k][p];
    // Its row between the poles, by the sums' linear inverse there: no draw crosses a pole
    let w: float = record[0].x * select(1.0f, record[0].y, p == 0u) * HAIR_WIDTHS[p];
    let pole: float2 = hairPoles(record, p, w, asinh(PI / w), asin(clamp(dot(in_dir, t), -1.0f, 1.0f)));
    let low: float = hairSums(scene, record, 0u, pole.x + 0.5f, o + 0.5f)[p];
    r = pcg(r.state);
    let row_q: float = low + r.value * (hairSums(scene, record, 0u, pole.y + 0.5f, o + 0.5f)[p] - low);
    let row: uint = hairSearch(scene, record, 0u, o + 0.5f, p, row_q, uint(nt));
    let s0: float = hairSums(scene, record, 0u, float(row) + 0.5f, o + 0.5f)[p];
    let y: float = float(row) + (row_q - s0) / max(hairSums(scene, record, 0u, float(row) + 1.5f, o + 0.5f)[p] - s0,
        1e-30f);
    r = pcg(r.state);
    r = pcg(r.state);
    var x: float = float(hairSearch(scene, record, 1u, o * 16.0f + saturate(albedo[k]) * 15.0f + 0.5f, p, r.value
        * n[k][p] / all[p], uint(np)));
    r = pcg(r.state);
    x += r.value;
    var sampled: SampleBSDF = connectBakedHair(scene, hair, albedo, tint, in_dir, hairDirection(in_dir, t, p, y, x,
        record[0].x * select(1.0f, record[0].y, p == 0u), record[0].z, uint(nt), uint(np)));
    sampled.random_state = r.state;
    return sampled;
}
#endif
#endif

// A relative 1e-4 short of the end
[CudaDeviceExport] public func shadowLength(shadow: float3) -> float {
    return length(shadow) * (1.0f - 1e-4f);
}

// Covered share straight through at IOR 1, else blocked; the uncovered rest passes
// A coat crossed once: through *= mix(1, (1 - F(|n_c . toward|, 1, n)) * coat_tint, coat), n = max(coat_ior, 1.01),
// the smooth coat's Fresnel in place of the refracted lobe's E_VNDF[f_c]
// The sheen and the toon over it take lobeWeights' scale off it, as off the refraction the walk passes straight:
// through *= 1 - sheen * min(albedo(v), 1), v = -toward; through *= 1 - min(|w|, 1)
[CudaDeviceExport] public func occluderTransmittance(toward: float3, n: float3, material: Material, coverage: float) -> float3 {
    var through: float3 = float3(0.0f);
    if (material.ior == 1.0f) {
        through = straightThrough(material);
        let v: float3 = negate(toward);
        let sheen_profile: SheenProfile = sheenProfile(v, facing(n, v), material);
        if (sheen_profile.on) {
            through *= 1.0f - material.sheen * sheen_profile.albedo;
        }
#ifdef FK_TOON
        if (isToon(material)) {
            through *= 1.0f - min(abs(material.toon.x), 1.0f);
        }
#endif
        let coat_frame: CoatFrame = coatFrame(material, n);
        if (coat_frame.ior > 0.0f) {
            // As coatLayer's through, over the coat's facets
            let coat: float2 = glossReturn(coatR(coat_frame), coat_frame.alpha, abs(dot(coat_frame.normal, toward)));
            through *= mix(float3(1.0f), (1.0f - coat.x) * material.coat_tint, material.coat);
            if (sheenUsed()) through *= layerAgain(float3(material.coat * coat.x), sheenPass(coat.y, sheenRow(material), material));
        }
    }
    return through * coverage + (1.0f - coverage);
}

// Whether the material is a thin surface transmitting diffusely
func isTranslucent(HELD_MAT material: Material) -> bool {
    return translucencyUsed() && rgb_to_greyscale(material.translucent) > 0.0f;
}
// Whether light from below the shading normal may reach a material: what passes light, or a coat of its own normal
func takesAround(HELD_MAT material: Material) -> bool {
    return isTranslucent(material) || material.transmission > 0.0f
        || (coatUsed() && material.coat > 0.0f && dot(material.coat_normal, material.coat_normal) > 0.0f);
}

// A surface's closures as Cycles keeps them, its Mix and Add Shaders flattened: count materials and their weights,
// closure k the consumer's fkClosureMaterial(offset, k) and fkClosureWeight(offset, k). Producers give count >= 2
// closures, each of weight > 0, each refracting by its own IOR
#ifndef FK_NO_CLOSURES
#ifdef FK_NOISE_LINKED
// On SPIR-V the consumer's, linked in from the module importing this one's module build, as its blue-noise tensor
extern public Material fkClosureMaterial(uint offset, uint k);
extern public float fkClosureWeight(uint offset, uint k);
#endif
public func closureMaterial(offset: uint, k: uint) -> Material {
    __target_switch {
    case cpp:
        // The tests' hooks, set where a test mixes closures
        __requirePrelude("struct Material;\nstatic Material (*fkClosureMaterial)(uint32_t, uint32_t);\n"
            "static float (*fkClosureWeight)(uint32_t, uint32_t);\n");
        __intrinsic_asm "fkClosureMaterial($0, $1)";
    case cuda:
    case glsl:
        __intrinsic_asm "fkClosureMaterial($0, $1)";
    case wgsl: __intrinsic_asm "Material()";
#ifdef FK_NOISE_LINKED
    case spirv: return fkClosureMaterial(offset, k);
#endif
    }
}
public func closureWeight(offset: uint, k: uint) -> float {
    __target_switch {
    case cpp:
    case cuda:
    case glsl:
        __intrinsic_asm "fkClosureWeight($0, $1)";
    case wgsl: return 0.0f;
#ifdef FK_NOISE_LINKED
    case spirv: return fkClosureWeight(offset, k);
#endif
    }
}

// Every closure's BSDF toward out_dir, weighted, as Cycles evaluates its closures at a light sample, and the density
// MIS weighs sampleClosures' directions by, the same toward a light and toward a sampled direction: each closure's
// lobes as BSDF weighs them by the microfacets sampleBSDF draws for it from random_state, as a material's light sample
// weighs its own, so a light sample's terms match what sampling the closure reaches
// => f = sum_k w_k sum_i throughput_ki PDF_ki, density = sum_k w_k / W sum_i PDF_ki, W = sum_k w_k
// rough: whether any one's facets bounce on (bouncesOn)
[ForceInline] func closuresLobes<let TERMS: bool = true>(in_dir: float3, out_dir: float3, n: float3, offset: uint, count: uint,
    wavelength: float, refracted: bool, random_state: uint, out terms: float3[6], out pdfs: float[6],
    out density: float, out rough: bool) {
    terms = {};
    pdfs = {};
    density = 0.0f;
    rough = false;
    var total: float = 0.0f;
    for (var k: uint = 0u; k < count; k++) {
        total += closureWeight(offset, k);
    }
    if (!(total > 0.0f)) {
        return;
    }
    var coat: float = 0.0f; // The coats' mean weight
    var drawn: float = 0.0f;
    for (var k: uint = 0u; k < count; k++) {
        let material: Material = closureMaterial(offset, k);
        let eta: float2 = wavelengthEta(material, dot(n, negate(in_dir)), wavelength); // Its own IOR's
        float3 throughputs[6];
        float lp[6];
        BSDF(in_dir, out_dir, n, material, eta.x, eta.y, refracted,
            pathFacets(in_dir, n, material, random_state, wavelength), random_state, throughputs, lp);
        if (TERMS && bouncesOn(material, eta.x, eta.y)) rough = true;
        let weight: float = closureWeight(offset, k);
        if (mixedMetalUsed() && coatUsed()) coat += weight / total * material.coat;
        // The facet drawn made a mirrored ray's direction and has nothing to do with a light sample's: a metal's broad lobe
        // counts by the view alone, so that both weigh alike, by what its facets lose toward it on average, 0.064 + 0.32 r^3
        // at cosine 0, and 0.2 r^2 more, for under an even sky, where every path brings the same, noise falls as paths weigh more
        if (mixedMetalUsed() && diffuseLobe(material) == LOBE_METAL) {
            let r: float = max(material.roughness, 0.01f);
            density += weight / total * max(dot(facing(n, negate(in_dir)), out_dir), 0.0f) * INV_PI
                * ((0.064f + 0.32f * r * r * r) * metalLoss(r, abs(dot(n, in_dir))) + 0.2f * r * r);
        }
        [ForceUnroll] for (var i: uint = 0u; i < 6u; i++) {
            if (lp[i] > 0.0f) {
                // As metalGlossy; by fixed indices, which leave the arrays in registers
                let glossy: bool = i == 0u && diffuseLobe(material) == LOBE_METAL;
                if (TERMS) { if (glossy) terms[2] += weight * throughputs[i] * lp[i]; else terms[i] += weight * throughputs[i] * lp[i]; }
                let p: float = weight / total * lp[i];
                if (TERMS) { if (glossy) pdfs[2] += p; else pdfs[i] += p; }
                if (!(mixedMetalUsed() && glossy)) density += p;
                if (mixedMetalUsed()) drawn += p;
            }
        }
    }
    // Under a coat a light sample gains noise by the view's: from a mean weight of 0.1 on metals count by the facets drawn,
    // below it by both, so that the light changes with the coat by degrees
    if (mixedMetalUsed() && coatUsed()) {
        let bare: float = max(1.0f - 10.0f * coat, 0.0f);
        density = density * bare + drawn * (1.0f - bare);
    }
}

// Mixture density of a surface's closures toward out_dir for MIS, out of line for walk_0
[noinline] func closuresDensity(in_dir: float3, out_dir: float3, n: float3, offset: uint, count: uint,
    wavelength: float, refracted: bool, random_state: uint) -> float {
    var terms: float3[6];
    var pdfs: float[6];
    var density: float;
    var rough: bool;
    closuresLobes<false>(in_dir, out_dir, n, offset, count, wavelength, refracted, random_state, terms, pdfs, density,
        rough);
    return density;
}

struct ClosurePick {
    Material material;
    Facets facets;
    float total;
#ifdef FK_BDPT
    uint index;
#endif
    float2 eta; // Its own IOR's
}

// The closure the vertex's own number picks by weight (one closureWeight load per step)
[ForceInline] func closurePicked(offset: uint, count: uint, random_state: uint, total: float) -> uint {
    var u: float = draw(random_state, NOISE_LOBE | NOISE_SECOND).value * total;
    var pick: uint = 0u;
    while (pick + 1u < count) {
        let w: float = closureWeight(offset, pick);
        if (!(u >= w)) {
            break;
        }
        u -= w;
        pick++;
    }
    return pick;
}
// Its share of their weights' total
[noinline] func closureShare(offset: uint, count: uint, random_state: uint, total: float) -> float {
    return closureWeight(offset, closurePicked(offset, count, random_state, total)) / total;
}

// Deterministically pick one closure by weight and draw its facets
[noinline] func closuresPick(in_dir: float3, smooth_n: float3, offset: uint, count: uint, wavelength: float,
    random_state: uint) -> ClosurePick {
    var total: float = 0.0f;
    for (var k: uint = 0u; k < count; k++) {
        total += closureWeight(offset, k);
    }
    var picked: ClosurePick = {};
    picked.total = total;
    if (!(total > 0.0f)) {
        return picked;
    }
    let pick: uint = closurePicked(offset, count, random_state, total);
#ifdef FK_BDPT
    picked.index = pick;
#endif
    picked.material = closureMaterial(offset, pick);
    picked.eta = wavelengthEta(picked.material, dot(smooth_n, negate(in_dir)), wavelength);
    picked.facets = pathFacets(in_dir, smooth_n, picked.material, random_state, wavelength);
    return picked;
}

// Light sampling where any closure takes it: a rough closure's lobe is too wide for BSDF sampling alone to find small
// lights, whatever the others. around: also where any takes light from below its shading normal (takesAround)
[CudaDeviceExport] public func closuresNEE(offset: uint, count: uint, wavelength: float, n_dot_v: float, inout around: bool)
    -> bool {
    var nee: bool = false;
    for (var k: uint = 0u; k < count; k++) {
        let closure: Material = closureMaterial(offset, k);
        let eta: float2 = wavelengthEta(closure, n_dot_v, wavelength);
        nee = nee || neeDecision(closure, n_dot_v, eta.x, eta.y);
        around = around || takesAround(closure);
    }
    return nee;
}
#endif

__include walk;
#ifdef FK_BDPT
__include bdpt;
#endif
