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
// Round metal: k1 = exp(x + y * a), k2 = exp(z + w * a), sc = exp(SCALE.x * a), ke = SCALE.y * r
static const float4 METAL_BOUNCE = float4(1.281077f, -8.560611f, -0.3451531f, 18.29126f);
static const float2 METAL_SCALE = float2(-2.147576f, 1.1666935f);
static const float METAL_SHARE[23] = { 269.5727f, -181.9228f, -243.2845f, 218.334f, -72.51069f, -5.724374f, -77.94293f,
    84.11612f, 50.11812f, -186.1344f, -47.97117f, 7.540958f, 1.490703f, 6.248928f, -3.655757f, 2.136866f, -56.70274f,
    172.8611f, -4.476784f, -2.263223f, -5.795716f, -30.85387f, 226.3838f };

public static const uint LOBE_DIFFUSE = 0u;
public static const uint LOBE_REFRACT = 1u;
public static const uint LOBE_REFLECT = 2u;
// 3 is the walk's LOBE_NONE of camera rays
// The sheen or velvet lobe, which Light Path reads as a diffuse reflection
public static const uint LOBE_SHEEN_VELVET = 4u;
public static const uint LOBE_COAT = 5u;  // The coat's, a glossy reflection
public static const uint LOBE_TOON = 6u;  // The diffuse toon lobe, which Light Path reads as a diffuse reflection
// A translucent diffuse lobe leaving through the surface, which Light Path reads as a diffuse transmission
public static const uint LOBE_DIFFUSE_TRANSMISSION = 7u;
// Flagging the lobe an escape leaves by where the scene asks, for a renderer's denoising guides, which take its sky
public static const uint LOBE_ESCAPE = 8u;
// Flagging the lobe shadowTransmittanceIn is asked with for light passing surfaces as a path's ray, not as a shadow ray
public static const uint LOBE_PASSING = 32u;
// A metal's light that met more than one facet, drawn as the diffuse, for a renderer a glossy reflection (lobeRead)
public static const uint LOBE_METAL = 64u;
// A glossy toon lobe, drawn in slot 4 as LOBE_TOON (low 3 bits = LOBE_TOON), for a renderer a glossy reflection (lobeRead)
public static const uint LOBE_TOON_GLOSSY = 70u;
static const uint STREAM_COAT = 720u;  // Whether a coat covers, and from 1 on its crossings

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
    __extern_cpp public float film = 0.0f;
    __extern_cpp public float film_ior = 1.0f;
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
    __extern_cpp public float translucent_share;
    // A round metal's even bounce: its view-weighted albedo, and (r, S(v, r))
    __extern_cpp public float3 rebound;
    __extern_cpp public float2 round;
    // diffuse_weight of the light leaving behind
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
// half vector h; what the sheen above the gloss passes toward h's reflection, and the mean
// of what all leave a diffuse under it, 0 without: neither depends on a light
__extern_cpp public struct Facets {
    __extern_cpp public float3 h;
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

// Tangent and roughness along tangent and bitangent, 0 when isotropic
__extern_cpp public struct AnisotropicFrame {
    __extern_cpp public float3 tangent;
    __extern_cpp public float2 alphas;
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
#define SHEEN_ALBEDO_DATA(F4) \
    F4(0u, 0.6209f, 0.4945f, 0.3808f, 0.2844f) F4(1u, 0.2001f, 0.1258f, 0.0599f, 0.0011f) F4(2u, -0.0516f, -0.0989f, -0.1416f, -0.1801f) \
    F4(3u, -0.2151f, -0.2469f, -0.2759f, -0.3023f) F4(4u, -0.3265f, -0.3486f, -0.3689f, -0.3876f) F4(5u, -0.4048f, -0.4207f, -0.4344f, -0.4493f) \
    F4(6u, 0.5924f, 0.4705f, 0.3590f, 0.2644f) F4(7u, 0.1815f, 0.1083f, 0.0433f, -0.0147f) F4(8u, -0.0666f, -0.1134f, -0.1555f, -0.1937f) \
    F4(9u, -0.2282f, -0.2597f, -0.2883f, -0.3145f) F4(10u, -0.3384f, -0.3604f, -0.3805f, -0.3990f) F4(11u, -0.4161f, -0.4318f, -0.4454f, -0.4607f) \
    F4(12u, 0.5228f, 0.4060f, 0.3026f, 0.2125f) F4(13u, 0.1333f, 0.0632f, 0.0007f, -0.0551f) F4(14u, -0.1052f, -0.1504f, -0.1912f, -0.2281f) \
    F4(15u, -0.2617f, -0.2922f, -0.3200f, -0.3455f) F4(16u, -0.3687f, -0.3901f, -0.4097f, -0.4277f) F4(17u, -0.4444f, -0.4597f, -0.4739f, -0.4880f) \
    F4(18u, 0.4357f, 0.3277f, 0.2316f, 0.1473f) F4(19u, 0.0728f, 0.0066f, -0.0526f, -0.1056f) F4(20u, -0.1534f, -0.1965f, -0.2355f, -0.2709f) \
    F4(21u, -0.3031f, -0.3324f, -0.3592f, -0.3836f) F4(22u, -0.4060f, -0.4266f, -0.4455f, -0.4629f) F4(23u, -0.4790f, -0.4938f, -0.5075f, -0.5209f) \
    F4(24u, 0.3313f, 0.2346f, 0.1474f, 0.0701f) F4(25u, 0.0014f, -0.0601f, -0.1152f, -0.1649f) F4(26u, -0.2097f, -0.2503f, -0.2872f, -0.3206f) \
    F4(27u, -0.3511f, -0.3790f, -0.4044f, -0.4277f) F4(28u, -0.4490f, -0.4687f, -0.4867f, -0.5033f) F4(29u, -0.5187f, -0.5329f, -0.5460f, -0.5586f) \
    F4(30u, 0.2111f, 0.1279f, 0.0511f, -0.0177f) F4(31u, -0.0797f, -0.1355f, -0.1860f, -0.2316f) F4(32u, -0.2730f, -0.3107f, -0.3449f, -0.3762f) \
    F4(33u, -0.4047f, -0.4307f, -0.4546f, -0.4765f) F4(34u, -0.4966f, -0.5151f, -0.5321f, -0.5478f) F4(35u, -0.5623f, -0.5758f, -0.5882f, -0.6001f) \
    F4(36u, 0.0755f, 0.0080f, -0.0565f, -0.1157f) F4(37u, -0.1698f, -0.2192f, -0.2642f, -0.3052f) F4(38u, -0.3427f, -0.3769f, -0.4082f, -0.4368f) \
    F4(39u, -0.4630f, -0.4871f, -0.5091f, -0.5294f) F4(40u, -0.5481f, -0.5653f, -0.5811f, -0.5957f) F4(41u, -0.6093f, -0.6218f, -0.6334f, -0.6445f) \
    F4(42u, -0.0757f, -0.1249f, -0.1757f, -0.2238f) F4(43u, -0.2689f, -0.3108f, -0.3496f, -0.3854f) F4(44u, -0.4184f, -0.4487f, -0.4766f, -0.5023f) \
    F4(45u, -0.5259f, -0.5476f, -0.5676f, -0.5860f) F4(46u, -0.6030f, -0.6187f, -0.6333f, -0.6467f) F4(47u, -0.6591f, -0.6706f, -0.6813f, -0.6916f) \
    F4(48u, -0.2432f, -0.2712f, -0.3064f, -0.3421f) F4(49u, -0.3770f, -0.4106f, -0.4423f, -0.4722f) F4(50u, -0.5001f, -0.5260f, -0.5501f, -0.5724f) \
    F4(51u, -0.5931f, -0.6122f, -0.6299f, -0.6462f) F4(52u, -0.6614f, -0.6754f, -0.6884f, -0.7004f) F4(53u, -0.7116f, -0.7220f, -0.7316f, -0.7409f) \
    F4(54u, -0.4281f, -0.4315f, -0.4492f, -0.4710f) F4(55u, -0.4946f, -0.5188f, -0.5427f, -0.5658f) F4(56u, -0.5880f, -0.6090f, -0.6287f, -0.6473f) \
    F4(57u, -0.6647f, -0.6808f, -0.6959f, -0.7100f) F4(58u, -0.7230f, -0.7351f, -0.7464f, -0.7569f) F4(59u, -0.7667f, -0.7758f, -0.7843f, -0.7925f) \
    F4(60u, -0.6323f, -0.6076f, -0.6052f, -0.6112f) F4(61u, -0.6221f, -0.6358f, -0.6509f, -0.6666f) F4(62u, -0.6824f, -0.6979f, -0.7129f, -0.7272f) \
    F4(63u, -0.7409f, -0.7538f, -0.7659f, -0.7774f) F4(64u, -0.7881f, -0.7981f, -0.8075f, -0.8163f) F4(65u, -0.8245f, -0.8321f, -0.8393f, -0.8463f) \
    F4(66u, -0.8579f, -0.8012f, -0.7760f, -0.7641f) F4(67u, -0.7606f, -0.7624f, -0.7677f, -0.7751f) F4(68u, -0.7838f, -0.7931f, -0.8028f, -0.8125f) \
    F4(69u, -0.8220f, -0.8312f, -0.8401f, -0.8486f) F4(70u, -0.8567f, -0.8644f, -0.8717f, -0.8785f) F4(71u, -0.8850f, -0.8910f, -0.8967f, -0.9024f) \
    F4(72u, -1.1077f, -1.0143f, -0.9633f, -0.9311f) F4(73u, -0.9114f, -0.8999f, -0.8941f, -0.8922f) F4(74u, -0.8929f, -0.8954f, -0.8991f, -0.9035f) \
    F4(75u, -0.9085f, -0.9136f, -0.9189f, -0.9242f) F4(76u, -0.9294f, -0.9344f, -0.9393f, -0.9440f) F4(77u, -0.9485f, -0.9527f, -0.9568f, -0.9610f) \
    F4(78u, -1.3850f, -1.2495f, -1.1692f, -1.1141f) F4(79u, -1.0760f, -1.0495f, -1.0313f, -1.0188f) F4(80u, -1.0106f, -1.0054f, -1.0024f, -1.0011f) \
    F4(81u, -1.0009f, -1.0015f, -1.0028f, -1.0044f) F4(82u, -1.0064f, -1.0085f, -1.0107f, -1.0130f) F4(83u, -1.0153f, -1.0175f, -1.0198f, -1.0223f) \
    F4(84u, -1.6942f, -1.5102f, -1.3965f, -1.3154f) F4(85u, -1.2565f, -1.2131f, -1.1808f, -1.1565f) F4(86u, -1.1382f, -1.1244f, -1.1139f, -1.1060f) \
    F4(87u, -1.1001f, -1.0956f, -1.0923f, -1.0900f) F4(88u, -1.0883f, -1.0871f, -1.0864f, -1.0860f) F4(89u, -1.0858f, -1.0858f, -1.0860f, -1.0867f) \
    F4(90u, -2.0409f, -1.8008f, -1.6487f, -1.5379f) F4(91u, -1.4554f, -1.3928f, -1.3446f, -1.3070f) F4(92u, -1.2773f, -1.2538f, -1.2349f, -1.2196f) \
    F4(93u, -1.2072f, -1.1970f, -1.1886f, -1.1817f) F4(94u, -1.1759f, -1.1710f, -1.1669f, -1.1635f) F4(95u, -1.1606f, -1.1581f, -1.1560f, -1.1547f) \
    F4(96u, -2.4327f, -2.1270f, -1.9306f, -1.7857f) F4(97u, -1.6761f, -1.5916f, -1.5253f, -1.4725f) F4(98u, -1.4300f, -1.3954f, -1.3669f, -1.3433f) \
    F4(99u, -1.3235f, -1.3068f, -1.2927f, -1.2806f) F4(100u, -1.2701f, -1.2611f, -1.2533f, -1.2464f) F4(101u, -1.2404f, -1.2350f, -1.2303f, -1.2267f) \
    F4(102u, -2.8799f, -2.4966f, -2.2486f, -2.0641f) F4(103u, -1.9233f, -1.8135f, -1.7264f, -1.6562f) F4(104u, -1.5990f, -1.5517f, -1.5123f, -1.4791f) \
    F4(105u, -1.4510f, -1.4269f, -1.4061f, -1.3881f) F4(106u, -1.3724f, -1.3586f, -1.3464f, -1.3357f) F4(107u, -1.3261f, -1.3175f, -1.3098f, -1.3036f) \
    F4(108u, -3.3975f, -2.9209f, -2.6120f, -2.3810f) F4(109u, -2.2036f, -2.0643f, -1.9529f, -1.8625f) F4(110u, -1.7882f, -1.7262f, -1.6741f, -1.6299f) \
    F4(111u, -1.5920f, -1.5593f, -1.5309f, -1.5061f) F4(112u, -1.4843f, -1.4650f, -1.4479f, -1.4326f) F4(113u, -1.4189f, -1.4065f, -1.3954f, -1.3863f) \
    F4(114u, -4.0081f, -3.4164f, -3.0342f, -2.7475f) F4(115u, -2.5265f, -2.3521f, -2.2121f, -2.0978f) F4(116u, -2.0031f, -1.9239f, -1.8568f, -1.7995f) \
    F4(117u, -1.7502f, -1.7074f, -1.6700f, -1.6372f) F4(118u, -1.6082f, -1.5824f, -1.5595f, -1.5389f) F4(119u, -1.5204f, -1.5037f, -1.4886f, -1.4761f) \
    F4(120u, -4.7491f, -4.0092f, -3.5364f, -3.1814f) F4(121u, -2.9070f, -2.6900f, -2.5150f, -2.3715f) F4(122u, -2.2523f, -2.1520f, -2.0668f, -1.9937f) \
    F4(123u, -1.9306f, -1.8756f, -1.8274f, -1.7849f) F4(124u, -1.7473f, -1.7138f, -1.6839f, -1.6570f) F4(125u, -1.6328f, -1.6110f, -1.5911f, -1.5747f) \
    F4(126u, -5.6876f, -4.7403f, -4.1526f, -3.7111f) F4(127u, -3.3695f, -3.0986f, -2.8796f, -2.6994f) F4(128u, -2.5492f, -2.4224f, -2.3144f, -2.2214f) \
    F4(129u, -2.1409f, -2.0707f, -2.0090f, -1.9546f) F4(130u, -1.9063f, -1.8633f, -1.8248f, -1.7903f) F4(131u, -1.7592f, -1.7310f, -1.7055f, -1.6843f) \
    F4(132u, -6.6894f, -5.3435f, -4.8626f, -4.3441f) F4(133u, -3.9339f, -3.6027f, -3.3310f, -3.1051f) F4(134u, -2.9151f, -2.7539f, -2.6159f, -2.4969f) \
    F4(135u, -2.3936f, -2.3034f, -2.2242f, -2.1544f) F4(136u, -2.0924f, -2.0373f, -1.9880f, -1.9437f) F4(137u, -1.9039f, -1.8679f, -1.8348f, -1.8078f) \
    F4(138u, -9.6955f, -7.6249f, -6.6107f, -5.7233f) F4(139u, -5.0483f, -4.5213f, -4.1012f, -3.7605f) F4(140u, -3.4801f, -3.2464f, -3.0496f, -2.8823f) \
    F4(141u, -2.7388f, -2.6148f, -2.5070f, -2.4127f) F4(142u, -2.3296f, -2.2562f, -2.1909f, -2.1327f) F4(143u, -2.0805f, -2.0335f, -1.9905f, -1.9537f)
#ifdef FK_NOISE_LINKED
#define TABLE_BSEARCH2(q, r, p, a, b) \
    if ((q) < (b)) { (r) = p##a; } else { (r) = p##b; }
#define TABLE_BSEARCH4(q, r, p, a, b, c, d) \
    if ((q) < (c)) { TABLE_BSEARCH2(q, r, p, a, b) } else { TABLE_BSEARCH2(q, r, p, c, d) }
#define TABLE_BSEARCH8(q, r, p, a, b, c, d, e, f, g, h) \
    if ((q) < (e)) { TABLE_BSEARCH4(q, r, p, a, b, c, d) } else { TABLE_BSEARCH4(q, r, p, e, f, g, h) }
#define TABLE_BSEARCH16(q, r, p, a0, a1, a2, a3, a4, a5, a6, a7, b0, b1, b2, b3, b4, b5, b6, b7) \
    if ((q) < (b0)) { TABLE_BSEARCH8(q, r, p, a0, a1, a2, a3, a4, a5, a6, a7) } \
    else { TABLE_BSEARCH8(q, r, p, b0, b1, b2, b3, b4, b5, b6, b7) }
#define TABLE_BSEARCH144(q, r, p) \
    if ((q) < 72u) { \
        if ((q) < 32u) { \
            if ((q) < 16u) { TABLE_BSEARCH16(q, r, p, 0u, 1u, 2u, 3u, 4u, 5u, 6u, 7u, 8u, 9u, 10u, 11u, 12u, 13u, 14u, 15u) } \
            else { TABLE_BSEARCH16(q, r, p, 16u, 17u, 18u, 19u, 20u, 21u, 22u, 23u, 24u, 25u, 26u, 27u, 28u, 29u, 30u, 31u) } \
        } else if ((q) < 48u) { TABLE_BSEARCH16(q, r, p, 32u, 33u, 34u, 35u, 36u, 37u, 38u, 39u, 40u, 41u, 42u, 43u, 44u, 45u, 46u, 47u) } \
        else if ((q) < 64u) { TABLE_BSEARCH16(q, r, p, 48u, 49u, 50u, 51u, 52u, 53u, 54u, 55u, 56u, 57u, 58u, 59u, 60u, 61u, 62u, 63u) } \
        else { TABLE_BSEARCH8(q, r, p, 64u, 65u, 66u, 67u, 68u, 69u, 70u, 71u) } \
    } else if ((q) < 104u) { \
        if ((q) < 88u) { TABLE_BSEARCH16(q, r, p, 72u, 73u, 74u, 75u, 76u, 77u, 78u, 79u, 80u, 81u, 82u, 83u, 84u, 85u, 86u, 87u) } \
        else { TABLE_BSEARCH16(q, r, p, 88u, 89u, 90u, 91u, 92u, 93u, 94u, 95u, 96u, 97u, 98u, 99u, 100u, 101u, 102u, 103u) } \
    } else if ((q) < 120u) { TABLE_BSEARCH16(q, r, p, 104u, 105u, 106u, 107u, 108u, 109u, 110u, 111u, 112u, 113u, 114u, 115u, 116u, 117u, 118u, 119u) } \
    else if ((q) < 136u) { TABLE_BSEARCH16(q, r, p, 120u, 121u, 122u, 123u, 124u, 125u, 126u, 127u, 128u, 129u, 130u, 131u, 132u, 133u, 134u, 135u) } \
    else if ((q) < 144u) { TABLE_BSEARCH8(q, r, p, 136u, 137u, 138u, 139u, 140u, 141u, 142u, 143u) } \
    else { (r) = float4(0.0f); }
#define TABLE_F4(i, a, b, c, d) let s_##i: float4 = float4(a, b, c, d);
[noinline] func sheenBlock(q: uint) -> float4 {
    SHEEN_ALBEDO_DATA(TABLE_F4)
    var r: float4;
    TABLE_BSEARCH144(q, r, s_)
    return r;
}
[ForceInline] func sheenAt(idx: uint) -> float {
    let v: float4 = sheenBlock(idx >> 2u);
    let c: uint = idx & 3u;
    return select(select(v.x, v.y, c == 1u), select(v.z, v.w, c == 3u), c >= 2u);
}
#else
#define TABLE_F4(i, a, b, c, d) a, b, c, d,
public static const float SHEEN_ALBEDO[576] = {
    SHEEN_ALBEDO_DATA(TABLE_F4)
};
[ForceInline] func sheenAt(idx: uint) -> float { return SHEEN_ALBEDO[idx]; }
#endif
#undef TABLE_F4

// albedo = integral f * n_dot_l dl over the hemisphere, f of the velvet lobe
// VELVET_ALBEDO[i * SHEEN_NODES + j] = albedo at
// sqrt(n_dot_v) = i / (SHEEN_NODES - 1)
// sqrt(sheen_roughness) = sqrt(VELVET_LEAST) + j / (SHEEN_NODES - 1) * (1 - sqrt(VELVET_LEAST))
// bilinear VELVET_ALBEDO >= albedo
public static const float VELVET_LEAST = 0.01f;
#define VELVET_ALBEDO_DATA(F4) \
    F4(0u, 1.03604f, 1.04969f, 1.0247f, 1.01461f) F4(1u, 1.00961f, 1.0068f, 1.00505f, 1.0039f) F4(2u, 1.00313f, 1.00258f, 1.00213f, 1.00174f) \
    F4(3u, 1.00139f, 1.00113f, 1.00097f, 1.00093f) F4(4u, 1.00098f, 1.00108f, 1.00119f, 1.00128f) F4(5u, 1.00132f, 1.00134f, 1.00133f, 1.00131f) \
    F4(6u, 0.907341f, 0.982758f, 0.983867f, 0.987145f) F4(7u, 0.989889f, 0.991949f, 0.993481f, 0.99464f) F4(8u, 0.995514f, 0.996202f, 0.996783f, 0.997259f) \
    F4(9u, 0.997621f, 0.997881f, 0.998069f, 0.99823f) F4(10u, 0.998401f, 0.998602f, 0.998829f, 0.999051f) F4(11u, 0.999248f, 0.999416f, 0.999554f, 0.999666f) \
    F4(12u, 0.4705f, 0.720479f, 0.825413f, 0.880248f) F4(13u, 0.913171f, 0.934224f, 0.948453f, 0.958545f) F4(14u, 0.965972f, 0.971619f, 0.975998f, 0.979463f) \
    F4(15u, 0.982253f, 0.984537f, 0.986437f, 0.988039f) F4(16u, 0.989404f, 0.990578f, 0.991595f, 0.992474f) F4(17u, 0.993232f, 0.993946f, 0.994618f, 0.995143f) \
    F4(18u, 0.103391f, 0.376527f, 0.589906f, 0.716831f) F4(19u, 0.793741f, 0.843842f, 0.877875f, 0.901892f) F4(20u, 0.919514f, 0.932841f, 0.943174f, 0.951355f) \
    F4(21u, 0.95795f, 0.963352f, 0.967837f, 0.971608f) F4(22u, 0.974813f, 0.97756f, 0.97993f, 0.981985f) F4(23u, 0.983773f, 0.98533f, 0.986689f, 0.987881f) \
    F4(24u, 0.00549575f, 0.121308f, 0.330383f, 0.509574f) F4(25u, 0.635823f, 0.721304f, 0.780631f, 0.823377f) F4(26u, 0.855f, 0.878958f, 0.897554f, 0.912288f) \
    F4(27u, 0.92417f, 0.933904f, 0.94199f, 0.948788f) F4(28u, 0.954564f, 0.959515f, 0.963786f, 0.96749f) F4(29u, 0.970712f, 0.973521f, 0.975974f, 0.978117f) \
    F4(30u, 6.61684e-05f, 0.0197857f, 0.134809f, 0.304415f) F4(31u, 0.456845f, 0.574617f, 0.661371f, 0.725478f) F4(32u, 0.773616f, 0.810615f, 0.839515f, 0.862483f) \
    F4(33u, 0.881046f, 0.896275f, 0.908938f, 0.919593f) F4(34u, 0.928652f, 0.936419f, 0.943122f, 0.948936f) F4(35u, 0.953994f, 0.958404f, 0.962256f, 0.965621f) \
    F4(36u, 6.08604e-08f, 0.00167625f, 0.0368659f, 0.144052f) F4(37u, 0.286438f, 0.418522f, 0.526809f, 0.611797f) F4(38u, 0.677611f, 0.728972f, 0.769568f, 0.802119f) \
    F4(39u, 0.828613f, 0.85042f, 0.868594f, 0.883912f) F4(40u, 0.896951f, 0.908142f, 0.917807f, 0.926193f) F4(41u, 0.933494f, 0.939862f, 0.945423f, 0.950285f) \
    F4(42u, 1.25723e-12f, 5.34419e-05f, 0.00689807f, 0.0529875f) F4(43u, 0.151352f, 0.273795f, 0.389782f, 0.489247f) F4(44u, 0.570689f, 0.636345f, 0.689308f, 0.732306f) \
    F4(45u, 0.767559f, 0.796797f, 0.82128f, 0.841979f) F4(46u, 0.859637f, 0.874817f, 0.887945f, 0.899347f) F4(47u, 0.90928f, 0.917949f, 0.925524f, 0.932147f) \
    F4(48u, 1.3243e-19f, 4.34399e-07f, 0.000783197f, 0.0150598f) F4(49u, 0.0670014f, 0.156855f, 0.264148f, 0.367524f) F4(50u, 0.458924f, 0.536339f, 0.600868f, 0.654321f) \
    F4(51u, 0.698765f, 0.735947f, 0.767304f, 0.793975f) F4(52u, 0.81681f, 0.836493f, 0.853549f, 0.868387f) F4(53u, 0.881328f, 0.892632f, 0.902517f, 0.911163f) \
    F4(54u, 1.21215e-29f, 5.61858e-10f, 4.58034e-05f, 0.00315008f) F4(55u, 0.0245591f, 0.0787702f, 0.161048f, 0.256356f) F4(56u, 0.349499f, 0.43383f, 0.507297f, 0.570105f) \
    F4(57u, 0.623414f, 0.668656f, 0.70719f, 0.740185f) F4(58u, 0.768629f, 0.793246f, 0.814644f, 0.8333f) F4(59u, 0.849601f, 0.863861f, 0.876341f, 0.887267f) \
    F4(60u, 1.18e-43f, 6.58941e-14f, 1.12095e-06f, 0.000447875f) F4(61u, 0.00728175f, 0.0341812f, 0.0884685f, 0.164118f) F4(62u, 0.249804f, 0.334535f, 0.412717f, 0.482445f) \
    F4(63u, 0.543312f, 0.596086f, 0.641678f, 0.681142f) F4(64u, 0.715394f, 0.745232f, 0.771299f, 0.794104f) F4(65u, 0.81408f, 0.831588f, 0.846935f, 0.860384f) \
    F4(66u, 0.0f, 3.57222e-19f, 8.93677e-09f, 3.87386e-05f) F4(67u, 0.0016727f, 0.0126485f, 0.0432065f, 0.0963084f) F4(68u, 0.166104f, 0.243926f, 0.321657f, 0.39457f) \
    F4(69u, 0.46081f, 0.519763f, 0.571757f, 0.617429f) F4(70u, 0.657506f, 0.692694f, 0.723625f, 0.750828f) F4(71u, 0.774739f, 0.795752f, 0.814208f, 0.830406f) \
    F4(72u, 0.0f, 3.95293e-26f, 1.71185e-11f, 1.77652e-06f) F4(73u, 0.000278371f, 0.00388712f, 0.0185851f, 0.051246f) F4(74u, 0.102469f, 0.167095f, 0.23838f, 0.31022f) \
    F4(75u, 0.378577f, 0.441685f, 0.498804f, 0.549939f) F4(76u, 0.595501f, 0.63594f, 0.671776f, 0.703496f) F4(77u, 0.731528f, 0.756251f, 0.778023f, 0.797168f) \
    F4(78u, 0.0f, 3.24832e-35f, 5.40527e-15f, 3.64183e-08f) F4(79u, 3.07466e-05f, 0.000948591f, 0.00691073f, 0.0245214f) F4(80u, 0.0580932f, 0.107074f, 0.167111f, 0.232879f) \
    F4(81u, 0.299713f, 0.364121f, 0.424437f, 0.479848f) F4(82u, 0.530119f, 0.575395f, 0.615977f, 0.652184f) F4(83u, 0.684402f, 0.712959f, 0.738198f, 0.760445f) \
    F4(84u, 0.0f, 0.0f, 1.74471e-19f, 2.68698e-10f) F4(85u, 2.01521e-06f, 0.00017266f, 0.00214895f, 0.0103928f) F4(86u, 0.0300239f, 0.06363f, 0.11019f, 0.166118f) \
    F4(87u, 0.227146f, 0.289683f, 0.35066f, 0.408507f) F4(88u, 0.462324f, 0.51169f, 0.556544f, 0.597014f) F4(89u, 0.633331f, 0.66572f, 0.694487f, 0.719913f) \
    F4(90u, 0.0f, 0.0f, 3.08186e-25f, 5.37352e-13f) F4(91u, 6.7686e-08f, 2.15671e-05f, 0.000531871f, 0.0037964f) F4(92u, 0.0139498f, 0.034771f, 0.0677712f, 0.111826f) \
    F4(93u, 0.164029f, 0.220927f, 0.279718f, 0.337675f) F4(94u, 0.393289f, 0.445565f, 0.493927f, 0.538158f) F4(95u, 0.578278f, 0.614346f, 0.64653f, 0.675068f) \
    F4(96u, 0.0f, 0.0f, 1.27566e-32f, 1.98236e-16f) F4(97u, 9.54645e-10f, 1.65077e-06f, 9.77844e-05f, 0.00114505f) F4(98u, 0.00568278f, 0.0172268f, 0.0385165f, 0.0704336f) \
    F4(99u, 0.111939f, 0.16071f, 0.213977f, 0.269376f) F4(100u, 0.324579f, 0.378065f, 0.428723f, 0.475863f) F4(101u, 0.519157f, 0.558469f, 0.593769f, 0.625195f) \
    F4(102u, 0.0f, 0.0f, 3.71e-42f, 7.81385e-21f) F4(103u, 4.26179e-12f, 6.59225e-08f, 1.21035e-05f, 0.000267655f) F4(104u, 0.00194808f, 0.00754345f, 0.019913f, 0.0410557f) \
    F4(105u, 0.0715148f, 0.110424f, 0.155951f, 0.205847f) F4(106u, 0.258068f, 0.310556f, 0.361781f, 0.410492f) F4(107u, 0.455929f, 0.497659f, 0.535512f, 0.569487f) \
    F4(108u, 0.0f, 0.0f, 0.0f, 1.45017e-26f) F4(109u, 3.94085e-15f, 1.07907e-09f, 8.70304e-07f, 4.40725e-05f) F4(110u, 0.000526944f, 0.00279516f, 0.00910075f, 0.0217338f) \
    F4(111u, 0.0421972f, 0.0708745f, 0.107093f, 0.149399f) F4(112u, 0.195912f, 0.244817f, 0.294247f, 0.342617f) F4(113u, 0.388693f, 0.431747f, 0.471393f, 0.507518f) \
    F4(114u, 0.0f, 0.0f, 0.0f, 3.37723e-34f) F4(115u, 3.80886e-19f, 4.90657e-12f, 2.86603e-08f, 4.38328e-06f) F4(116u, 0.000101341f, 0.000814766f, 0.00349242f, 0.0100821f) \
    F4(117u, 0.0224322f, 0.0417282f, 0.0682778f, 0.101541f) F4(118u, 0.1403f, 0.18293f, 0.22785f, 0.27341f) F4(119u, 0.318203f, 0.361181f, 0.401751f, 0.439621f) \
    F4(120u, 0.0f, 0.0f, 0.0f, 1e-44f) F4(121u, 1.13511e-24f, 3.09601e-15f, 2.829e-10f, 2.00208e-07f) F4(122u, 1.15122e-05f, 0.000164009f, 0.00102415f, 0.00382522f) \
    F4(123u, 0.0102177f, 0.0217333f, 0.039361f, 0.0633666f) F4(124u, 0.0933079f, 0.128186f, 0.166681f, 0.207392f) F4(125u, 0.249039f, 0.290635f, 0.331344f, 0.370641f) \
    F4(126u, 0.0f, 0.0f, 0.0f, 0.0f) F4(127u, 8.14998e-33f, 6.36955e-20f, 3.45818e-13f, 2.37366e-09f) F4(128u, 5.25425e-07f, 1.73998e-05f, 0.000188743f, 0.00102674f) \
    F4(129u, 0.00357492f, 0.00922096f, 0.019297f, 0.0347333f) F4(130u, 0.0558823f, 0.0825094f, 0.11391f, 0.149101f) F4(131u, 0.187013f, 0.226641f, 0.267131f, 0.307802f) \
    F4(132u, 0.0f, 0.0f, 0.0f, 0.0f) F4(133u, 0.0f, 7.3833e-28f, 4.41417e-18f, 1.48474e-12f) F4(134u, 3.29402e-09f, 4.59631e-07f, 1.27394e-05f, 0.000130862f) \
    F4(135u, 0.000711395f, 0.00253174f, 0.00673074f, 0.0145471f) F4(136u, 0.0270257f, 0.0448186f, 0.0681154f, 0.09668f) F4(137u, 0.129946f, 0.16713f, 0.207334f, 0.249632f) \
    F4(138u, 0.0f, 0.0f, 0.0f, 0.0f) F4(139u, 0.0f, 0.0f, 3.35173e-37f, 1.16604e-24f) F4(140u, 3.3994e-17f, 1.6423e-12f, 1.93988e-09f, 2.40242e-07f) \
    F4(141u, 7.14224e-06f, 8.33758e-05f, 0.00051761f, 0.00207299f) F4(142u, 0.00607771f, 0.0141988f, 0.0280109f, 0.0485893f) F4(143u, 0.0762827f, 0.110697f, 0.150843f, 0.195364f)
#ifdef FK_NOISE_LINKED
#define TABLE_F4(i, a, b, c, d) let v_##i: float4 = float4(a, b, c, d);
[noinline] func velvetBlock(q: uint) -> float4 {
    VELVET_ALBEDO_DATA(TABLE_F4)
    var r: float4;
    TABLE_BSEARCH144(q, r, v_)
    return r;
}
#undef TABLE_BSEARCH144
#undef TABLE_BSEARCH16
#undef TABLE_BSEARCH8
#undef TABLE_BSEARCH4
#undef TABLE_BSEARCH2
[ForceInline] func velvetAt(idx: uint) -> float {
    let v: float4 = velvetBlock(idx >> 2u);
    let c: uint = idx & 3u;
    return select(select(v.x, v.y, c == 1u), select(v.z, v.w, c == 3u), c >= 2u);
}
#else
#define TABLE_F4(i, a, b, c, d) a, b, c, d,
public static const float VELVET_ALBEDO[576] = {
    VELVET_ALBEDO_DATA(TABLE_F4)
};
[ForceInline] func velvetAt(idx: uint) -> float { return VELVET_ALBEDO[idx]; }
#endif
#undef TABLE_F4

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
#define FEATURE(USED, DEFAULT, BODY) [ForceInline] public bool USED() { \
    __target_switch { BODY default: return DEFAULT; } }
#define ON_GLSL(NAME) case glsl: __intrinsic_asm NAME;
// A macro before the generated text, whose PRELUDE makes it true where the consumer defines none
#define ON_HOST(PRELUDE, NAME) case cuda: case cpp: __requirePrelude(PRELUDE); __intrinsic_asm NAME;
#ifdef FK_RESTIR_PASSES
#define ON_WGSL(NAME) case wgsl: __intrinsic_asm NAME;
#define ON_FCPT_HOST(CALL) case cuda: case cpp: __intrinsic_asm CALL;
#define ON_FCPT_CUDA(CALL) case cuda: __intrinsic_asm CALL;
#else
#define ON_WGSL(NAME)
#define ON_FCPT_HOST(CALL)
#define ON_FCPT_CUDA(CALL)
#endif
// On SPIR-V the importing module says so by its pipeline's constants: true alone would compile the sheen's table
// into every scene, over half of a plain one's walk
#ifdef FK_NOISE_LINKED
extern public bool fkSheenUsed();
extern public bool fkVelvetUsed();
extern public bool fkAnisotropyUsed();
extern public bool fkTranslucencyUsed();
extern public bool fkCoatUsed();
extern public bool fkMixedMetalUsed();
extern public bool fkRoughGlassUsed();
extern public bool fkThinUsed();
extern public bool fkPortalUsed();
#ifdef FK_TOON
extern public bool fkRoughDiffuseUsed();
extern public bool fkFilmUsed();
#endif
#define ON_SPIRV(NAME) case spirv: return NAME();
#else
#define ON_SPIRV(NAME)
#endif
FEATURE(sheenUsed, true, ON_SPIRV(fkSheenUsed) ON_GLSL("(SHEEN)") ON_HOST("#ifndef FK_SHEEN\n#define FK_SHEEN true\n#endif\n", "(FK_SHEEN)") ON_WGSL("(SHEEN)"))
FEATURE(velvetUsed, true, ON_SPIRV(fkVelvetUsed) ON_GLSL("(VELVET)") ON_HOST("#ifndef FK_VELVET\n#define FK_VELVET true\n#endif\n", "(FK_VELVET)"))
FEATURE(anisotropyUsed, true, ON_SPIRV(fkAnisotropyUsed) ON_GLSL("(ANISOTROPY)") ON_HOST("#ifndef FK_ANISOTROPY\n#define FK_ANISOTROPY true\n#endif\n", "(FK_ANISOTROPY)") ON_WGSL("(ANISOTROPY)"))
FEATURE(translucencyUsed, true, ON_SPIRV(fkTranslucencyUsed) ON_GLSL("(TRANSLUCENT)") ON_HOST("#ifndef FK_TRANSLUCENT\n#define FK_TRANSLUCENT true\n#endif\n", "(FK_TRANSLUCENT)") ON_WGSL("(TRANSLUCENT)"))
FEATURE(coatUsed, true, ON_SPIRV(fkCoatUsed) ON_GLSL("(COAT)") ON_HOST("#ifndef FK_COAT\n#define FK_COAT true\n#endif\n", "(FK_COAT)") ON_WGSL("(COAT)"))
// Whether a surface of several closures has a whole metal among them, which a mix's density then counts by the view
// (closuresLobes): no, where the consumer doesn't say so, as a scene without one pays for the text that never runs in it
FEATURE(mixedMetalUsed, false, ON_SPIRV(fkMixedMetalUsed) ON_HOST("#ifndef FK_MIXED_METAL\n#define FK_MIXED_METAL false\n#endif\n", "(FK_MIXED_METAL)"))
FEATURE(dispersiveUsed, true, ON_WGSL("(DISPERSION)"))
FEATURE(lampsFeature, true, ON_WGSL("(LAMPS)"))  // Point lights and lamps of an area
FEATURE(flatLampsFeature, true, ON_WGSL("(FLAT_LAMPS)"))  // Lamps of an area or soft ones; without them all are balls
// Bumps lit as the relief they stand for: a constant on wgsl, elsewhere the scene's own word (reliefUsed)
FEATURE(reliefFeature, false, ON_WGSL("(RELIEF)"))
// Whether some surface is rough and clear or a metal of anisotropy: a walk's consumer without any leaves out what their
// facets bounce on, so that a wrong no loses that light
FEATURE(roughGlassUsed, true, ON_SPIRV(fkRoughGlassUsed) ON_FCPT_HOST("fcptRoughGlassUsed()") ON_GLSL("(ROUGH_GLASS)") case wgsl: __intrinsic_asm "(ROUGH_GLASS)";)
#ifdef FK_TOON
// Whether any surface's diffuse is rough; on CUDA the consumer's FK_ROUGH_DIFFUSE, true where it defines none, before the
// PTX, in which a roughness that is 0 everywhere still leaves the term
FEATURE(roughDiffuseUsed, true, ON_SPIRV(fkRoughDiffuseUsed) case cuda: __requirePrelude("#ifndef FK_ROUGH_DIFFUSE\n#define FK_ROUGH_DIFFUSE true\n#endif\n"); __intrinsic_asm "(FK_ROUGH_DIFFUSE)";)
FEATURE(filmUsed, false, ON_SPIRV(fkFilmUsed) case cuda: __requirePrelude("#ifndef FK_FILM\n#define FK_FILM false\n#endif\n"); __intrinsic_asm "(FK_FILM)"; case cpp: return true;)
#endif
// Whether some surface is a sheet of no thickness (isThin)
FEATURE(thinUsed, false, ON_SPIRV(fkThinUsed) ON_FCPT_CUDA("fcptThinUsed()") case cpp: return true;)
// Whether some surface is a Ray Portal BSDF (isPortal)
FEATURE(portalUsed, false, ON_SPIRV(fkPortalUsed) ON_FCPT_CUDA("fcptPortalUsed()") case cpp: return true;)
// Whether glass absorbs by its material all the way through it; not on CUDA, whose media absorb by their extinction
FEATURE(absorptiveUsed, false, ON_WGSL("(ABSORPTION)") case cpp: return true;)
#define WGSL_OP(SIG, ASM, BODY) public SIG { __target_switch { case wgsl: __intrinsic_asm ASM; default: return BODY; } }
WGSL_OP(float unshared(float x), "$0", x)
WGSL_OP(float3 negate(float3 x), "(-$0)", -x)
WGSL_OP(float3 mix(float3 e1, float3 e2, float e3), "mix($0, $1, $2)", e1 * (1.0f - e3) + e2 * e3)
WGSL_OP(float sign(float e), "sign($0)", select(select(0.0f, -1.0f, e < 0.0f), 1.0f, e > 0.0f))
// n on w's side of the face, n itself where w runs along it
[ForceInline] public func facing(n: float3, w: float3) -> float3 { return select(n, negate(n), dot(n, w) < 0.0f); }
WGSL_OP(uint insertBits(uint e, uint newbits, uint offset, uint count), "insertBits($0, $1, $2, $3)", (e & ~(((1u << count) - 1u) << offset)) | ((newbits & ((1u << count) - 1u)) << offset))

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
    if (eta_i == eta_o) return 0.0f;
    // Compute sini using Snell's law
    let sin_theta = sqrt(max(0.0f, 1.0f - cos_theta * cos_theta));
    let sin_psi = (eta_i / eta_o) * sin_theta;
    // Total internal reflection
    var kr: float = 1.0f;
    if (sin_psi < 1.0f) {
        let cos_psi = sqrt(max(0.0f, 1.0f - sin_psi * sin_psi));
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
    let stretched: float3 = float3(alpha * Ve.x, alpha * Ve.y, Ve.z);
    let seen: bool = dot(stretched, stretched) > 0.0f;
    let Vh: float3 = normalize(select(float3(0.0f, 0.0f, 1.0f), stretched, seen));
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
    return select(float3(0.0f, 0.0f, 1.0f), normalize(float3(alpha * Nh.x, alpha * Nh.y, max(0.0, Nh.z))), seen);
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
    if (dot(projected, projected) > 0.0f) return normalize(projected);
    return tangentOf(n);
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
// slots (coat left 0 here, drawn in coatOn), PDF_lobe = 0 where it doesn't reach out_dir
// out_dir across the face (refracted): the refraction, and the diffuse where translucent through the shading normal
// otherwise: the diffuse, but where translucent through the shading normal, the reflection, the sheen and the toon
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
    if (isPortal(material)) return;
    // Refracted, the refraction and the diffuse of a translucent surface alone leave
    if (refracted && !(translucent && through) && !(material.transmission > 0.0f)) {
        return;
    }
    let alpha: float = material.roughness * material.roughness;
    let frame: AnisotropicFrame = anisotropicFrame(material, n);
    let sheen_profile: SheenProfile = sheenProfile(v, n_i, material);
#ifdef FK_TOON
    let toon: bool = isToon(material);
#else
    let toon: bool = false;
#endif
    // The lobes reaching out_dir
    let diffuse_on: bool = (translucent && through) == refracted;
    let toon_on: bool = !refracted && toon;
    // out_dir's half vector, facing n_i: refractive half-vector (eq. 16) refracted, else reflective half-vector
    var ggx_n: float3 = float3(0.0f);
    if (refracted) {
        ggx_n = crossedHalf(v, out_dir, n_i, eta_i, eta_o, material);
    } else {
        ggx_n = reflectedHalf(in_dir, out_dir);
    }
    let behind: bool = sideBehind(n, v, material, eta_i, eta_o);
    let w: Weights = lobeWeightsSide(in_dir, v, n_i, facets, ggx_n, frame, sheen_profile, material, eta_i, eta_o, behind);
    // Diffuse
    if (diffuse_on && w.p_diffuse > 0.0f) {
        pdfs[0] = diffusePDF(n_i_dot_l, abs(n_dot_v), material, w);
        throughputs[0] = diffuseOf(out_dir, v, n_i, n, material, w);
    }
    // The VNDF's density of the half vector for the refraction and the reflection alone, where its lobe has a share
    if (select(w.p_reflect, w.p_refract, refracted) > 0.0f) {
        let pdf_h: float = vndfPDF(v, ggx_n, n_i, abs(n_dot_v), alpha, frame, w.v_dot_h);
        if (refracted) {
            // Refraction
            pdfs[1] = refractPDF(dot(out_dir, ggx_n), pdf_h, w, eta_i, eta_o);
            throughputs[1] = refractBSDF(select(maskingG1(out_dir, n_i, -1.0f, alpha, frame), 1.0f, eta_i == eta_o), material, w);
            if (isThin(material)) {
                pdfs[1] = thinPDF(v, out_dir, n_i, alpha, frame, material, w);
                if (thinRound(material)) throughputs[1] = thinThroughput(v, out_dir, n_i, alpha, frame, material, w, pdfs[1]);
            }
        } else {
            // Reflection at out_dir's reflective half vector
            pdfs[2] = reflectPDF(pdf_h, w);
            throughputs[2] = reflectBSDF(maskingG1(out_dir, n_i, 1.0f, alpha, frame), w);
        }
        if (bouncesOn(material, eta_i, eta_o)) {
            // The chance to leave from the facet's height is in the density, as sampleBSDF draws it
            var carried: float3 = float3(1.0f);
            var leaves: float;
            if (refracted && thinBrushed(material)) {
                leaves = leavingChance(facetHeight(random_state, maskingG1(v, n_i, 1.0f, alpha, frame), false),
                    thinMirror(out_dir, n_i), n_i, alpha, frame);
            } else {
                leaves = glassLeaving(w, random_state, v, out_dir, n_i, alpha, frame, refracted, carried);
            }
            pdfs[1] *= leaves;
            pdfs[2] *= leaves;
            if (w.p_refract > 0.0f) throughputs[1] = refractBSDF(1.0f, material, w);
            if (refracted && w.p_refract > 0.0f && thinBrushed(material) && thinLayered(material))
                throughputs[1] *= metalUnder(v, thinMirror(out_dir, n_i), n_i, n, coldCopy(material));
            throughputs[2] = reflectBSDF(1.0f, w) * carried;
            if (!refracted && w.p_reflect > 0.0f && metalLayered(material, w.gloss < 0.0f))
                throughputs[2] += w.brushed * ((metalUnder(v, out_dir, n_i, n, coldCopy(material)) - 1.0f) / w.p_reflect);
            // Exterior sheen over rough thick glass when leaving into air (matches sampleToward's sheen exit)
            if (sheen_profile.on && !isThin(material) && material.transmission > 0.0f && eta_i != eta_o && refracted == behind) {
                let r: float4 = sheenExitLobe(dot(select(n_i, negate(n_i), behind), out_dir), sheen_profile.row.velvet,
                    sheen_profile.row.j, float2(sheen_profile.row.t, sheen_profile.row.most), material.sheen,
                    select(throughputs[2], throughputs[1], refracted), select(pdfs[2], pdfs[1], refracted),
                    w.onward - w.brushed, w.F, w.p_reflect, refracted);
                throughputs[1] = select(throughputs[1], r.xyz, refracted); pdfs[1] = select(pdfs[1], r.w, refracted);
                throughputs[2] = select(r.xyz, throughputs[2], refracted); pdfs[2] = select(r.w, pdfs[2], refracted);
            }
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
    if (glossy) axis = normalize(2.0f * dot(n_i, v) * n_i - v);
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
    let c: float = min(t, a);
    let half: float = sin(c / 2.0f);
    var integral: float = select(sin(c) * sin(c) / 2.0f, 2.0f * half * half, glossy);
    if (t > a && s > 0.0f) {
        let k: float = select(2.0f, 1.0f, glossy);
        let ka: float = k * a;
        let kt: float = k * t;
        integral += ((1.0f + a / s) * (cos(ka) - cos(kt))
            - ((sin(kt) - kt * cos(kt)) - (sin(ka) - ka * cos(ka))) / (k * s)) / (k * k);
    }
    return integral;
}
#endif

// The coat's normal on n's side, n where coat_normal is 0
[ForceInline] func coatNormal(HELD_MAT material: Material, n: float3) -> float3 {
    return facing(select(n, normalize(material.coat_normal), dot(material.coat_normal, material.coat_normal) > 0.0f), n);
}

// A layer returns r of the light on it, of which what lies above passes o and sends the rest back to it:
// out = r * o * A, below = (1 - r) * A, A = sum_k (r * (1 - o))^k = 1 / (1 - r * (1 - o)), out + below = 1
[ForceInline] func layerAgain(r: float3, o: float3) -> float3 {
    return 1.0f / max(1.0f - r * saturate(1.0f - o), float3(BIAS));
}

#ifdef FK_TOON
static const float FILM_U[6] = {2.04198f, 2.14687f, 1.64753f, 1.77584f, 1.90185f, 2.26970f};
static const float FILM_S[6] = {0.64118f, 0.26131f, 0.33304f, 0.46174f, 0.30096f, 0.35821f};
static const float3 FILM_A[6] = {float3(-0.26098f, 0.23432f, 0.26989f), float3(0.04037f, -0.05845f, 0.27821f), float3(1.34012f, -0.32448f, 0.00915f),
    float3(0.04034f, 0.99545f, -0.14839f), float3(-0.26449f, 0.26815f, -0.08235f), float3(0.10464f, -0.11499f, 0.67348f)};
[ForceInline] func filmFace(c: float, eta: float) -> float3 {
    let e2: float = eta * eta; let t: float = sqrt(max(e2 - 1.0f + c * c, 0.0f));
    return float3((c - t) / max(c + t, 1e-30f), (e2 * c - t) / max(e2 * c + t, 1e-30f), t / eta);
}
[noinline] func filmFresnel(c: float, nm: float, n_film: float, n_out: float, n: float3, k: float3, g: float3) -> float3 {
    let x: float = min(nm, 1.0f); let e: float = 1.0f + (n_film / n_out - 1.0f) * x * x * (3.0f - 2.0f * x);
    let top: float3 = filmFace(max(c, 1e-4f), e); let c2: float = top.z;
    var as_re: float3; var as_im: float3; var ap_re: float3; var ap_im: float3;
    if (g.x < 0.0f) {
        let lo: float3 = filmFace(c2, n.x / e);
        as_re = float3(lo.x); as_im = float3(0.0f); ap_re = float3(lo.y); ap_im = float3(0.0f);
    } else {
        let k2: float3 = k * k; let n2: float3 = n * n; let w: float = e * c2;
        let f0: float3 = ((n - e) * (n - e) + k2) / ((n + e) * (n + e) + k2); let size: float3 = sqrt(metalFresnelOf(f0, g / metalEdge(f0), c2));
        let t1: float3 = n2 - k2 - e * e * (1.0f - c2 * c2); let t2: float3 = sqrt(t1 * t1 + 4.0f * n2 * k2);
        let u: float3 = sqrt(max((t2 + t1) * 0.5f, float3(0.0f))); let v: float3 = sqrt(max((t2 - t1) * 0.5f, float3(0.0f)));
        let sr: float3 = w * w - t2 + 1e-12f; let si: float3 = -2.0f * w * v; let sl: float3 = max(sqrt(sr * sr + si * si), float3(1e-30f));
        let pr: float3 = ((n2 + k2) * c2) * ((n2 + k2) * c2) - e * e * t2 + 1e-12f; let pi: float3 = 2.0f * w * (2.0f * n * k * u - (n2 - k2) * v);
        let pl: float3 = max(sqrt(pr * pr + pi * pi), float3(1e-30f));
        as_re = size * sr / sl; as_im = size * si / sl; ap_re = size * pr / pl; ap_im = size * pi / pl;
    }
    let r2s: float = top.x * top.x; let r2p: float = top.y * top.y; let D: float = 2.0f * e * n_out * nm * c2 * 1e-3f;
    let Rs: float3 = as_re * as_re + as_im * as_im; let Rp: float3 = ap_re * ap_re + ap_im * ap_im;
    let c0s: float3 = (1.0f - r2s) * (1.0f - Rs) / max(1.0f - r2s * Rs, float3(1e-7f)); let c0p: float3 = (1.0f - r2p) * (1.0f - Rp) / max(1.0f - r2p * Rp, float3(1e-7f));
    let qsr: float3 = -top.x * as_re; let qsi: float3 = -top.x * as_im; let qpr: float3 = -top.y * ap_re; let qpi: float3 = -top.y * ap_im;
    var zsr: float3 = qsr; var zsi: float3 = qsi; var zpr: float3 = qpr; var zpi: float3 = qpi; var ts: float3 = float3(1.0f); var tp: float3 = float3(1.0f);
    for (var m: int = 1; m <= 3; m++) {
        let md: float = float(m) * D; var s_re: float3 = float3(0.0f); var s_im: float3 = float3(0.0f);
        for (var j: int = 0; j < 6; j++) {
            let env: float = exp(-(FILM_S[j] * md) * (FILM_S[j] * md)); let ang: float = 2.0f * PI * FILM_U[j] * md;
            s_re += FILM_A[j] * (env * cos(ang)); s_im += FILM_A[j] * (env * sin(ang));
        }
        ts += 2.0f * (zsr * s_re - zsi * s_im); tp += 2.0f * (zpr * s_re - zpi * s_im);
        let nsr: float3 = zsr * qsr - zsi * qsi; zsi = zsr * qsi + zsi * qsr; zsr = nsr;
        let npr: float3 = zpr * qpr - zpi * qpi; zpi = zpr * qpi + zpi * qpr; zpr = npr;
    }
    return saturate(1.0f - 0.5f * (c0s * ts + c0p * tp));
}
[ForceInline] func metalFilm(material: Material, v_dot_h: float) -> float3 {
    let g: float3 = metalFresnelOf(material.albedo, material.specular_tint, 1.0f / 7.0f); let r: float3 = min(material.albedo, float3(0.999f)); let q: float3 = sqrt(r);
    let n: float3 = lerp((1.0f + q) / (1.0f - q), (1.0f - r) / (1.0f + r), g); let k: float3 = sqrt(max((r * (n + 1.0f) * (n + 1.0f) - (n - 1.0f) * (n - 1.0f)) / (1.0f - r), float3(0.0f)));
    return filmFresnel(abs(v_dot_h), material.film, material.film_ior, 1.0f, n, k, g);
}
#endif

// One half vector ggx_n's dielectric terms
[ForceInline] func halfTerms(in_dir: float3, v: float3, n_i: float3, ggx_n: float3, frame: AnisotropicFrame,
    material: Material, eta_i: float, eta_o: float, f0: float, eta_level: float, over: float3, layered: bool) -> HalfTerms {
    // Calculate shared half vector dot products
    let v_dot_h: float = dot(ggx_n, v);
    // F_dielectric = specular_tint * F0 + (1 - specular_tint * F0) * (F(eta_level) - F0) / (1 - F0)
    // F_dielectric = 1 past total internal reflection: eta_i^2 * (1 - v_dot_h^2) >= eta_o^2
    let total: bool = eta_i * eta_i * (1.0f - v_dot_h * v_dot_h) >= eta_o * eta_o;
    var F_dielectric: float3 = float3(1.0f);
    var refracted: float3 = float3(0.0f);
    if (!total) {
        // From the denser side by the angle the light has outside, as F is the same both ways along a path:
        // cos_outside = sqrt(1 - (eta_i / eta_o)^2 * (1 - v_dot_h^2))
        var cosine: float = abs(v_dot_h);
        if (eta_i > eta_o) cosine = sqrt(max(1.0f - eta_i * eta_i / (eta_o * eta_o) * (1.0f - v_dot_h * v_dot_h), 0.0f));
        let F_level: float = fresnel(cosine, 1.0f, eta_level);
        F_dielectric = material.specular_tint * f0 + (1.0f - material.specular_tint * f0)
            * (F_level - f0) / (1.0f - f0);
#ifdef FK_TOON
        if (filmUsed() && material.film > 0.1f) {
            let F: float3 = filmFresnel(cosine, material.film, material.film_ior, min(eta_i, eta_o), float3(eta_level), float3(0.0f), float3(-1.0f));
            F_dielectric = F * (1.0f + (material.specular_tint - 1.0f) * saturate((1.0f - F) / max(1.0f - f0, 1e-7f)));
        }
#endif
        // Try refraction through the properly oriented half vector, where the material transmits short of total internal
        // reflection
        if (material.transmission > 0.0f) {
            let eta: float = eta_i / eta_o;
            refracted = normalize(refract(in_dir, ggx_n, eta));
        }
    }
    if (material.specular_level < 0.0f) F_dielectric = float3(0.0f);
    // The reflection returns F_dielectric * G1_l, G1_l its masking toward reflect(in_dir, ggx_n): the diffuse's, the layers'
    // and a round metal's G2 denominator
    var G1_l: float = 0.0f;
    if (layered || material.metallic > 0.0f || material.transmission < 1.0f) {
        G1_l = maskingG1(reflect(in_dir, ggx_n), n_i, 1.0f, material.roughness * material.roughness, frame);
    }
    // A thin sheet's reflection is a closure of its own beside it
    // l behind n_i's sheet, on whichever side of it: l - (n_i_dot_l + |n_i_dot_l|) * n_i
    if (isThin(material)) {
        let mirrored: float3 = reflect(in_dir, ggx_n);
        return HalfTerms(v_dot_h, select(in_dir, mirrored - (dot(mirrored, n_i) + abs(dot(mirrored, n_i))) * n_i, eta_i != eta_o),
            float3(0.0f), G1_l, over);
    }
    return HalfTerms(v_dot_h, refracted, F_dielectric, G1_l, over);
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
[ForceInline] func metalEdge(albedo: float3) -> float3 {
    return albedo + (1.0f - albedo) * (7776.0f / 16807.0f);
}
[ForceInline] func metalFresnelOf(albedo: float3, tint: float3, v_dot_h: float) -> float3 {
    let mu_h: float = min(abs(v_dot_h), 1.0f);
    let grazing: float = (1.0f - mu_h) * (1.0f - mu_h);
    return clamp(albedo + (1.0f - albedo) * grazing * grazing * (1.0f - mu_h)
        - (1.0f - tint) * metalEdge(albedo) * mu_h * grazing * grazing * grazing * (823543.0f / 46656.0f),
        float3(0.0f), float3(1.0f));
}

struct LayeredTerms { float3 again; float3 F_gloss; float3 F_clear; float3 T_clear; }
[noinline] func sheenLayerTerms(F_d: float3, G1_l: float, over: float3, behind: bool, rough_glass: bool,
    transmission: float, albedo: float3) -> LayeredTerms {
    var again: float3 = float3(1.0f); var F_clear: float3 = F_d; var T_clear: float3 = 1.0f - F_d;
    if (!behind) again = layerAgain(F_d * G1_l, over);
    if (!rough_glass && transmission > 0.0f) {
        let clear: float3 = layerAgain(F_d, over); let t0: float3 = 1.0f - F_d;
        T_clear = t0 * select(float3(1.0f), over, behind) * clear;
        F_clear = select(F_d * over * clear, F_d + t0 * t0 * saturate(1.0f - over) * clear * albedo, behind);
    }
    return LayeredTerms(again, mix(F_d * select(over * again, float3(1.0f), behind), F_clear, transmission), F_clear, T_clear);
}
[noinline] func sheenRoughGlass(tr: float, met: float, r: float, aniso: float, disp: float, eta_i: float, eta_o: float) -> bool {
    return roughGlassUsed() && !(thinUsed() && disp < 0.0f) && ((tr * (1.0f - met) > 0.0f && r > 0.0f && eta_i != eta_o)
        || (anisotropyUsed() && met > 0.0f && aniso != 0.0f && r > 0.0f));
}

// The lobes' weights and shares of one half vector's terms, over lobeWeights' terms free of it
[ForceInline] func facetWeights(half: HalfTerms, layered: bool, behind: bool, rough_glass: bool, material: Material,
    scale: float3, sheen_component: float, toon_component: float, rebound: float3, sheen: float3, toon: float3,
    lit: float3, F_metal: float3) -> Weights {
    // A dielectric's under what lies above it: out and below of layerAgain, r = F_dielectric * G1_l, glass's own r
    // F_dielectric, as what its facets stop bounces on (bounceOn); rough thick glass applies exterior sheen on air exit
    var again: float3 = float3(1.0f);
    var F_gloss: float3 = half.F_dielectric;
    var F_clear: float3 = half.F_dielectric;
    var T_clear: float3 = 1.0f - half.F_dielectric;
    if (layered) {
        let lt: LayeredTerms = sheenLayerTerms(half.F_dielectric, half.G1_l, half.over, behind, rough_glass,
            material.transmission, material.albedo);
        again = lt.again; F_gloss = lt.F_gloss; F_clear = lt.F_clear; T_clear = lt.T_clear;
    }
    let F: float3 = mix(F_gloss, F_metal * lit, material.metallic) * scale;
    let brushed: float3 = select(0.0f, material.metallic, brushedMetal(material)) * F_metal * scale;
    // BSDF weights (these are artistic choices to balance the lobes)
    // => diffuse_weight = 1 - F_dielectric * G1_l, the rest of what it receives
    let diffuse_weight: float3 = (1.0f - material.transmission) * (1.0f - material.metallic)
        * (1.0f - half.F_dielectric * half.G1_l) * again * scale;
    let refract_weight: float3 = material.transmission * (1.0f - material.metallic) * T_clear * scale;
    // Round metal's even bounce carries rebound; reflect_component weights by F * G1_l (glass by F, as stopped facets bounce on)
    let rebound_weight: float3 = rebound * scale;
    let round: bool = material.metallic > 0.0f && !(material.transmission * (1.0f - material.metallic) > 0.0f)
        && !brushedMetal(material);
    // Add fresnel term for improved sampling performance
    let reflect_component: float = max(rgb_to_greyscale(F) * select(1.0f, half.G1_l, round), 0.0f);
    let diffuse_grey: float = max(rgb_to_greyscale(diffuse_weight), 0.0f);
    var diffuse_component: float = diffuse_grey + rgb_to_greyscale(rebound_weight);
    var share: float = select(0.0f, translucentShare(material), translucencyUsed());
    let translucent_weight: float3 = select(float3(0.0f), diffuse_weight, share > 0.0f);
    if (share > 0.0f) {
        // Its two sides' weights by translucentShare, a round metal's rebounces in front alone
        let back: float = diffuse_grey * share;
        diffuse_component = diffuse_grey * (1.0f - share) + rgb_to_greyscale(rebound_weight) + back;
        share = select(1.0f, back / diffuse_component, diffuse_component > 0.0f);
    }
    let refract_component: float = max(rgb_to_greyscale(refract_weight) * sign(length(half.refracted)), 0.0f);
    // p_sheen_velvet = min(sheen_component, 1), 1 without base lobes
    // p_lobe = lobe_component / base_component * (1 - p_sheen_velvet)
    let base_component: float = reflect_component + diffuse_component + refract_component + toon_component;
    let hdr_sheen: bool = material.sheen.x > 1.0f || material.sheen.y > 1.0f || material.sheen.z > 1.0f;
    let p_sheen_velvet: float = select(select(sheen_component,
        sheen_component / max(sheen_component + base_component, LEAST_NORMAL),
        sheen_component >= 1.0f - BIAS || hdr_sheen), 1.0f,
        sheen_component > 0.0f && !(base_component > 0.0f));
    let base_inv: float = (1.0f - p_sheen_velvet) / max(base_component, LEAST_NORMAL);
    return Weights(half.v_dot_h, half.refracted, F, 1.0f, diffuse_weight, refract_weight,
        diffuse_component * base_inv, reflect_component * base_inv, refract_component * base_inv,
        p_sheen_velvet, toon_component * base_inv, sheen, toon, float3(0.0f),
        share, rebound_weight, float2(0.0f), translucent_weight,
        F_clear * (material.transmission * (1.0f - material.metallic)) * scale + brushed, brushed, 0.0f, half.over, float3(0.0f));
}

// The lobes' weights seen from in_dir with every half vector the normal's: each lobe's albedo, as
// a renderer's denoising guides take them (Cycles' closure albedos): diffuse_weight * albedo, F, refract_weight *
// albedo, sheen, coat
[CudaDeviceExport] public func normalWeights(in_dir: float3, n: float3, material: Material, eta_i: float, eta_o: float)
    -> Weights {
    let v: float3 = negate(in_dir);
    let n_i: float3 = facing(n, v);
    var w: Weights = lobeWeightsOf<false>(in_dir, v, n_i, facetsAt(in_dir, n_i, n_i, material), n_i,
        anisotropicFrame(material, n), sheenProfile(v, n_i, material), material, eta_i, eta_o,
        sideBehind(n, v, material, eta_i, eta_o));
    if (coatUsed() && material.coat > 0.0f) {
        let f: float = material.coat * fresnel(max(dot(coatNormal(material, n_i), v), 0.0f), 1.0f, max(material.coat_ior, 1.0f));
        w.coat = float3(f);
        w.diffuse_weight *= 1.0f - f;
        w.F *= 1.0f - f;
        w.refract_weight *= 1.0f - f;
    }
    return w;
}

// What a gloss or a coat of sqrt(F0) r and alpha a returns of the light at cosine mu, from either side as its lobe is
// reciprocal, F * G1 averaged over the visible normals, and the cosine c its facets meet that light at, at which a layer
// above it sees what it returns: E = F(c) * G
// x = mu / a
// c^2 = mu^2 + a^2 (1 + (0.3297 + 3.7907 a) mu) / (0.1896 + 2.1265 a + 1.5245 a^2) - a mu^2 (1.6685 - 0.9795 mu) / (1 - 0.5452 a)
// G = 1 - (0.1053 + 0.2322 a + 0.0545 a^2 + (0.0294 - 0.0554 a + 0.4664 a^2) x)
//       / (1 + (-0.3404 + 0.1926 a + 0.1521 a^2) x + (0.5999 - 0.1771 a)^2 x^2)
// c^2 = m^2 + bent / width
// Fresnel's by cos_t = p / (1 + r), p^2 = 4 r + (1 - r)^2 c^2: F = (s.x^2 t.y^2 + t.x^2 s.y^2) / (2 s.y^2 t.y^2),
//    s = (1 + r)^2 c -+ (1 - r) p, t = (1 - r) c -+ p
// G = open / all, both times a^2; returns (returned, lit, c) with E = returned / lit
// A fit of the integral, within 0.008 for indices of 1.2 to 2.4 at cosines from 0.035, 0.05 at 1.02
[ForceInline] func glossTerms(r: float, alpha: float, mu: float) -> float3 {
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
    return float3((less.x * more.y + less.y * more.x) * open, max(2.0f * more.x * more.y * all, LEAST_NORMAL), c);
}
[ForceInline] func glossReturn(r: float, alpha: float, mu: float) -> float2 {
    let g: float3 = glossTerms(r, alpha, mu);
    return float2(g.x / g.y, g.z);
}
// Its cosine mean, 2 * integral_0^1 mu * E(mu) dmu, of the fit, not of the integral it stands for: only then is an even
// sky returned whole. Within 0.0012 for r from 0.07 to 0.43
// glossMean = kept / whole
[ForceInline] func glossMeanTerms(r: float, a: float) -> float2 {
    let kept: float = max(0.00839f + r * (0.38094f - 0.34247f * r) + a * (- 0.08315f + r * (0.00065f + 2.64851f * r)
        + a * (0.08274f - r * (0.33346f + 0.58610f * r))), 0.0f);
    return float2(kept, 1.0f - 1.18564f * r + a * (1.18445f + 2.18221f * a + 1.83207f * r));
}
[ForceInline] func glossMean(r: float, a: float) -> float {
    let m: float2 = glossMeanTerms(r, a);
    return clamp(m.x / m.y, 0.0f, 1.0f);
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

// The light at cosine mu that a sheen or a velvet passes
[ForceInline] func sheenPass(mu: float, HELD row: SheenRow, HELD_MAT material: Material) -> float3 {
    return saturate(1.0f - max(material.sheen, float3(0.0f)) * sheenAlbedo(mu, row));
}
[noinline] func sheenExitAtten(mu: float, velvet: bool, j: uint, tm: float2, sheen: float3) -> float4 {
    var pass: float3; let exit_p: float = max(1.0f - sheenPick(sheen, sheenAlbedoOf(mu, velvet, j, tm), pass), 0.0f); return float4(pass, exit_p);
}
[noinline] func sheenExitLobe(mu: float, velvet: bool, j: uint, tm: float2, sheen: float3, throughput: float3,
    pdf: float, onward_glass: float3, F: float3, p_reflect: float, refracted: bool) -> float4 {
    var pass: float3; let p_back: float = sheenPick(sheen, sheenAlbedoOf(mu, velvet, j, tm), pass);
    var out_t: float3 = throughput; var out_p: float = pdf;
    if (refracted) {
        out_t = select(float3(0.0f), throughput * pass / max(1.0f - p_back, LEAST_NORMAL), p_back < 1.0f);
        out_p = pdf * (1.0f - p_back);
    } else if (p_reflect > 0.0f) {
        let p_gb: float = p_back * min(rgb_to_greyscale(onward_glass) / max(rgb_to_greyscale(F), LEAST_NORMAL), 1.0f);
        out_t = select(float3(0.0f), (throughput - onward_glass * ((1.0f - pass) / p_reflect)) / max(1.0f - p_gb, LEAST_NORMAL), p_gb < 1.0f);
        out_p = pdf * (1.0f - p_gb);
    }
    return float4(out_t, out_p);
}
[ForceInline] func sheenPick(sheen: float3, albedo: float, out pass: float3) -> float {
    let s: float3 = max(sheen, float3(0.0f));
    pass = saturate(1.0f - s * albedo);
    let p_raw: float = rgb_to_greyscale(s) * albedo;
    let p_pass: float = rgb_to_greyscale(pass);
    return select(select(p_raw, p_raw / max(p_raw + p_pass, LEAST_NORMAL),
        p_raw >= 1.0f - BIAS || s.x > 1.0f || s.y > 1.0f || s.z > 1.0f), 1.0f, p_raw > 0.0f && !(p_pass > 0.0f));
}

// What a surface's own coat and sheen pass of its emission toward v, for a host to weigh it by before mixing it with others':
// past the coat once, (1 - w) + w * (1 - R) * coat_tint^(1 / (2 cos_t)), then past the sheen, with what goes back and forth
// Emission is what shows bare: what the coat's inner face returns isn't added to it
[CudaDeviceExport] public func emissionPass(v: float3, n: float3, material: Material) -> float3 {
    let row: SheenRow = sheenRow(material);
    var pass: float3 = select(float3(1.0f), sheenPass(max(dot(n, v), 0.0f), row, material), row.on);
    if (coatUsed() && material.coat > 0.0f) {
        let n_c: float3 = coatNormal(material, n);
        pass *= coatPass(v, n, n_c, dot(n_c, v), row, material);
    }
    return pass;
}
// What a coat passes once at cosine mu_c to its normal n_c, and back-and-forth with an overlying sheen
[ForceInline] func coatPass(v: float3, n: float3, n_c: float3, mu_c: float, HELD row: SheenRow, HELD_MAT material: Material) -> float3 {
    if (!(mu_c > 0.0f)) return float3(1.0f);
    let ior: float = max(material.coat_ior, 1.0f);
    let coat: float2 = glossReturn((ior - 1.0f) / (ior + 1.0f), material.coat_roughness * material.coat_roughness, mu_c);
    let cos_t: float = sqrt(max(1.0f - (1.0f - mu_c * mu_c) / (ior * ior), 0.0f));
    var pass: float3 = mix(float3(1.0f), (1.0f - coat.x) * coatTint(material, cos_t), material.coat);
    if (row.on) pass *= layerAgain(float3(material.coat * coat.x), sheenPass(dot(n, reflect(negate(v), n_c)) + coat.y - mu_c, row, material));
    return pass;
}

// What the sheen and gloss leave the diffuse of the light at cosine mu
[ForceInline] func layersLeave(past: float3, mu: float, r: float, alpha: float, HELD row: SheenRow, HELD material: Material) -> float3 {
    var left: float3 = past;
    if (r > 0.0f) {
        let gloss: float2 = glossReturn(min(r, 1.0f - BIAS), alpha, mu);
        var leave: float = 1.0f - gloss.x;
        var below: float = 0.0f;
        if (r >= 1.0f) {
            let q: float = r - 1.0f;
            let tir: float2 = glossTirLeave(glossR(material, 1.0f, q), q, alpha, mu);
            leave = tir.x;
            below = min((0.25f + 0.5f * mu) * tir.y, leave);
        }
        let s: float3 = select(float3(1.0f), sheenPass(gloss.y, row, material), row.on);
        left *= below + (leave - below) * layerAgain(float3((1.0f - leave) / max(1.0f - below, BIAS)), s);
    }
    return left;
}

// A stretched gloss's alphas for a mean over the azimuth, by the two of Gauss and Chebyshev, cos^2 = (1 +- sqrt(1/2)) / 2,
// at a cosine of 0.5; an even one's own
[ForceInline] func evenAlphas(alphas: float2, alpha: float) -> float2 {
    if (!(alphas.x > 0.0f)) return float2(alpha);
    return float2(stretchedAlpha(alphas, 0.8535534f, 0.5f), stretchedAlpha(alphas, 0.1464466f, 0.5f));
}

// A white diffuse under a gloss takes what it leaves of the light coming in, a(l) = 1 - E(l), as of that going out, a(v), which
// lobeWeights draws: BSDF = a(v) * a(l) / (PI * A), A = 2 * integral_0^1 mu * a(mu) dmu
// => toward v integral BSDF * n_dot_l dl = a(v), and of one light from l a(l) leaves: with what the gloss returns, 1 each
// layersLight = a(l) / A, A the mean of the very a(l) above, not of what it fits
// Under a sheen or a velvet, whose tables bend at every node, four points of their own: as near to A as can be and never below
static const float LAYER_NODES[4] = {0.065009f, 0.225064f, 0.511959f, 0.864545f};
static const float LAYER_WEIGHTS[4] = {0.013621f, 0.100178f, 0.349875f, 0.536326f};
static const float TIR_GL4_X[4] = {0.0694318442f, 0.3300094782f, 0.6699905218f, 0.9305681558f};
static const float TIR_GL4_W[4] = {0.1739274226f, 0.3260725774f, 0.3260725774f, 0.1739274226f};
// What a subunit-IOR (eta_i > eta_o, q = eta_o / eta_i < 1) gloss with TIR leaves the diffuse at cosine mu:
// returns (E[1 - F_tir(v.h) * G1(r)], E[1 - G1(r)]); second term integrates (1 - F_tir) * G1(r) over [0, th_c]
[noinline] func glossTirLeave(r: float, q: float, alpha: float, mu: float) -> float2 {
    let qc: float = clamp(q, BIAS, 1.0f - BIAS);
    let q2: float = qc * qc;
    let m: float = clamp(mu, 1e-4f, 1.0f);
    let eta_level: float = (1.0f + r) / (1.0f - r);
    if (!(alpha > 1e-6f)) {
        let s2: float = 1.0f - m * m;
        return float2(select(1.0f - fresnel(sqrt(max(1.0f - s2 / q2, 0.0f)), 1.0f, eta_level), 0.0f, s2 >= q2), 0.0f);
    }
    let a2: float = alpha * alpha;
    let mn: float = a2 * (0.08053f + alpha * (0.04596f + 0.29388f * alpha))
        + alpha * m * (0.00003f + alpha * (0.05880f + 0.69617f * alpha)) + m * m * a2 * (0.01456f + 0.34355f * alpha);
    let md: float = a2 + alpha * m * (-0.44536f + alpha * (0.08296f + 1.22219f * alpha))
        + m * m * (0.17976f + alpha * (0.87923f - 0.75158f * alpha));
    let masked: float = clamp(mn / max(md, LEAST_NORMAL), 0.0f, 1.0f);
    var val: float = masked;
    let sin_v: float = sqrt(max(1.0f - m * m, 0.0f));
    let g1v: float = smithG1(alpha, m);
    let th_v: float = acos(m);
    let ua: float = atan(-th_v / alpha);
    let du: float = atan((acos(sqrt(max(1.0f - q2, 0.0f))) - th_v) / alpha) - ua;
    for (var i: uint = 0u; i < 4u; i++) {
        let tu: float = tan(ua + du * TIR_GL4_X[i]);
        let dt: float = alpha * tu;
        let th: float = th_v + dt;
        let hdt: float = sin(0.5f * dt);
        let w_th: float = du * TIR_GL4_W[i] * alpha * (1.0f + tu * tu);
        let c: float = cos(th);
        let s: float = sin(th);
        let pass_f: float = 1.0f - fresnel(sqrt(max(1.0f - (1.0f - c * c) / q2, 0.0f)), 1.0f, eta_level);
        let sv: float = s * sin_v;
        let phi_r: float = acos(clamp(m * (1.0f - 2.0f * c * c) / max(2.0f * c * sv, LEAST_NORMAL), -1.0f, 1.0f));
        if (phi_r < 1e-7f) continue;
        let w_scale: float = max(sqrt((a2 + dt * dt) / max(sv, 1e-12f)), 1e-6f);
        let upb: float = atan(phi_r / w_scale);
        for (var j: uint = 0u; j < 4u; j++) {
            let tp: float = tan(upb * TIR_GL4_X[j]);
            let hdp: float = sin(0.5f * w_scale * tp);
            let omh: float = 2.0f * (hdt * hdt + sv * hdp * hdp);
            let hz: float = 1.0f - omh;
            let d: float = hz * hz * a2 + omh * (2.0f - omh);
            let jac: float = g1v * c * s * (a2 / (PI * max(d * d, LEAST_NORMAL))) / m * w_th * (2.0f * upb * TIR_GL4_W[j] * w_scale * (1.0f + tp * tp));
            val += jac * pass_f * smithG1(alpha, max(2.0f * c * hz - m, 0.0f));
        }
    }
    return float2(min(val, 1.0f), masked);
}
[noinline] func glossTirMean(r: float, q: float, alpha: float) -> float {
    let qc: float = clamp(q, BIAS, 1.0f - BIAS);
    let tc: float = max(1.0f - qc * qc, 0.0f);
    let span: float = 1.0f - tc;
    var mean: float = 0.0f;
    for (var k: uint = 0u; k < 8u; k++) {
        let i: uint = k & 3u;
        let hi: bool = k >= 4u;
        let x: float = TIR_GL4_X[i];
        let wt: float = select(tc, 2.0f * span * x, hi) * TIR_GL4_W[i];
        if (wt > 1e-7f) mean += wt * glossTirLeave(r, qc, alpha, sqrt(max(select(tc * x, tc + span * x * x, hi), 1e-8f))).x;
    }
    return max(mean, BIAS);
}
[noinline] func layersMean(r: float, alphas: float2, material: Material) -> float3 {
    let row: SheenRow = sheenRow(material);
    let even: float2 = evenAlphas(alphas, material.roughness * material.roughness);
    let tir: bool = r >= 1.0f;
    let qc: float = clamp(r - 1.0f, BIAS, 1.0f - BIAS);
    let tc: float = max(1.0f - qc * qc, 0.0f);
    let span: float = 1.0f - tc;
    let count: uint = select(4u, 8u, tir);
    var mean: float3 = float3(0.0f);
    for (var k: uint = 0u; k < count; k++) {
        let i: uint = k & 3u;
        let hi: bool = k >= 4u;
        let x: float = TIR_GL4_X[i];
        let mu: float = select(LAYER_NODES[i], sqrt(max(select(tc * x, tc + span * x * x, hi), 1e-8f)), tir);
        let wt: float = select(LAYER_WEIGHTS[i], select(tc, 2.0f * span * x, hi) * TIR_GL4_W[i], tir);
        if (wt > 1e-7f) mean += wt * layersLeave(sheenPass(mu, row, material), mu, r,
            select(even.x, even.y, (i & 1u) != 0u), row, material);
    }
    return max(mean, float3(0.0f));
}
// Cosine mean of what a gloss leaves, 2 * integral_0^1 mu * (1 - glossReturn(r, a, mu)) dmu, over LAYER_NODES[4],
// blended from 1 - glossMean over r in (0.43, 0.46] so r <= 0.43 stays continuous with the fast rational fit
func glossLeaveMean(r: float, even: float2) -> float {
    var mean: float = 0.0f;
    let aniso: bool = even.x != even.y;
    for (var i: uint = 0u; i < 4u; i++) {
        let node: float = LAYER_NODES[i];
        var ret: float = glossReturn(r, even.x, node).x;
        if (aniso) ret = 0.5f * (ret + glossReturn(r, even.y, node).x);
        mean += LAYER_WEIGHTS[i] * (1.0f - ret);
    }
    if (r < 0.46f) {
        var fit: float = glossMean(r, even.x);
        if (aniso) fit = 0.5f * (fit + glossMean(r, even.y));
        mean = lerp(1.0f - fit, mean, saturate((r - 0.43f) * (1.0f / 0.03f)));
    }
    return max(mean, BIAS);
}
// (1 - glossReturn) / (1 - glossMean) of a round gloss alone, in two divisions for their nine, by each quotient's own two terms:
// => (1 - F G) / (1 - glossMean) = (lit - returned) * whole / (lit * (whole - kept))
[ForceInline] func glossLight(r: float, alpha: float, mu: float) -> float {
    let g: float3 = glossTerms(r, alpha, mu);
    let m: float2 = glossMeanTerms(min(r, 0.6f), alpha);  // glossMean's, whose fit goes on past 1 from 0.76
    return (g.y - g.x) * m.y / (g.y * (m.y - m.x));
}
[ForceInline] func safeLayerRatio(num: float3, den: float3) -> float3 {
    return select(float3(0.0f), num / max(den, float3(BIAS)), den > float3(BIAS));
}
// (1 - glossReturn) / glossLeaveMean of a round gloss alone for high IOR (r > 0.43)
[noinline] func layersLight(r: float, alpha: float, mu: float) -> float {
    return (1.0f - glossReturn(r, alpha, mu).x) / glossLeaveMean(r, float2(alpha));
}
[ForceInline] func layersLightOf(HELD w: Weights, l: float3, n_i: float3, n: float3, mu: float, HELD material: Material) -> float3 {
    let r: float = max(w.gloss, 0.0f);
    let layered: bool = sheenUsed() && any(w.mean > float3(0.0f));
    let alpha: float = material.roughness * material.roughness;
    if (!layered && (!anisotropyUsed() || material.anisotropy == 0.0f || !(alpha > 0.0f))) {
        if (w.gloss >= 1.0f) {
            let q: float = w.gloss - 1.0f;
            let gr: float = glossR(material, 1.0f, q);
            return float3(glossTirLeave(gr, q, alpha, mu).x / glossTirMean(gr, q, alpha));
        }
        if (r > 0.43f) return float3(layersLight(r, alpha, mu));
        return float3(glossLight(r, alpha, mu));
    }
    return layersLightSlow(w, l, n_i, n, mu, r, layered, alpha, coldCopy(material));
}
[noinline] func layersLightSlow(w: Weights, l: float3, n_i: float3, n: float3, mu: float, r: float, layered: bool, alpha: float, material: Material) -> float3 {
    if (layered && !(r > 0.0f) && !(w.gloss < 0.0f)) return safeLayerRatio(w.over, w.mean);
    let frame: AnisotropicFrame = anisotropicFrame(material, n);
    if (!layered && !(w.gloss >= 1.0f) && !(frame.alphas.x > 0.0f)) {
        if (r > 0.43f) return float3(layersLight(r, alpha, mu));
        return float3(glossLight(r, alpha, mu));
    }
    if (!layered && !(w.gloss >= 1.0f)) {
        let local: float3 = anisotropicLocal(l, frame.tangent, n_i);
        let even: float2 = evenAlphas(frame.alphas, alpha);
        let left: float = 1.0f - glossAnisoReturn(local, frame.alphas, r);
        if (r > 0.43f) return float3(left / glossLeaveMean(r, even));
        return float3(left / (1.0f - 0.5f * (glossMean(r, even.x) + glossMean(r, even.y))));
    }
    var toward: float = alpha;
    if (frame.alphas.x > 0.0f) {
        // Stretched: its alpha toward l
        let local: float3 = anisotropicLocal(l, frame.tangent, n_i);
        let x2: float = local.x * local.x;
        toward = stretchedAlpha(frame.alphas, x2 / max(x2 + local.y * local.y, LEAST_NORMAL), mu);
    }
    if (!layered) {
        let q: float = w.gloss - 1.0f;
        let gr: float = glossR(material, 1.0f, q);
        let even: float2 = evenAlphas(frame.alphas, alpha);
        var tir_mean: float = glossTirMean(gr, q, even.x);
        if (even.x != even.y) tir_mean = 0.5f * (tir_mean + glossTirMean(gr, q, even.y));
        return float3(glossTirLeave(gr, q, toward, mu).x / tir_mean);
    }
    let row: SheenRow = sheenRow(material);
    if (w.gloss < 0.0f) return safeLayerRatio(sheenPass(mu, row, material), layersMean(0.0f, frame.alphas, material));
    return safeLayerRatio(layersLeave(w.over, mu, r, toward, row, material), w.mean);
}

// A metal under a sheen or velvet sends their light out by its lobe K, whose own integral is 1: alike from both sides,
// BSDF = K * p(v) * p(l) / (u(v) * u(l)), where u(w) = integral K(w, l) * p(l) / u(l) * n_dot_l dl is the Sinkhorn fixed
// point solved in registers on METAL_N[4] from the tabulated round-metal transition rows METAL_K, with an azimuthal
// contrast factor for brushed anisotropy
static const float4 METAL_N = float4(0.04f, 0.22f, 0.55f, 0.96f);
struct MetalK {
    float4 k0;
    float4 k1;
    float4 k2;
    float4 k3;
};
TABLED() func metalK(idx: uint) -> MetalK {
    var r: MetalK;
    if (idx < 4u) {
        if (idx < 2u) {
            if (idx < 1u) {
                r = MetalK(
                    float4(1.0f, 0.0f, 0.0f, 0.0f),
                    float4(0.0f, 1.0f, 0.0f, 0.0f),
                    float4(0.0f, 0.0f, 1.0f, 0.0f),
                    float4(0.0f, 0.0f, 0.0f, 1.0f));
            } else {
                r = MetalK(
                    float4(0.90077f, 0.08758f, 0.00893f, 0.00272f),
                    float4(0.04461f, 0.92245f, 0.03219f, 0.00075f),
                    float4(0.00021f, 0.02392f, 0.95592f, 0.01995f),
                    float4(0.00004f, 0.00013f, 0.00842f, 0.99141f));
            }
        } else if (idx < 3u) {
            r = MetalK(
                float4(0.52510f, 0.34846f, 0.09499f, 0.03145f),
                float4(0.11089f, 0.74262f, 0.13438f, 0.01211f),
                float4(0.00289f, 0.08213f, 0.84055f, 0.07443f),
                float4(0.00062f, 0.00262f, 0.04319f, 0.95356f));
        } else {
            r = MetalK(
                float4(0.22124f, 0.43804f, 0.24887f, 0.09185f),
                float4(0.11290f, 0.55292f, 0.27951f, 0.05467f),
                float4(0.00980f, 0.14209f, 0.69920f, 0.14891f),
                float4(0.00249f, 0.01154f, 0.11104f, 0.87493f));
        }
    } else if (idx < 6u) {
        if (idx < 5u) {
            r = MetalK(
                float4(0.07622f, 0.31310f, 0.40693f, 0.20375f),
                float4(0.05778f, 0.32344f, 0.43583f, 0.18295f),
                float4(0.02053f, 0.17614f, 0.53771f, 0.26562f),
                float4(0.00728f, 0.04442f, 0.24714f, 0.70116f));
        } else {
            r = MetalK(
                float4(0.05271f, 0.20559f, 0.42200f, 0.31971f),
                float4(0.03080f, 0.18020f, 0.43813f, 0.35087f),
                float4(0.02073f, 0.14787f, 0.43947f, 0.39194f),
                float4(0.01440f, 0.10993f, 0.39978f, 0.47590f));
        }
    } else {
        r = MetalK(
            float4(0.07907f, 0.23839f, 0.39857f, 0.28397f),
            float4(0.03485f, 0.17934f, 0.42549f, 0.36032f),
            float4(0.01978f, 0.13970f, 0.42860f, 0.41192f),
            float4(0.01402f, 0.12017f, 0.42522f, 0.44059f));
    }
    return r;
}
// 28-point rank-1 lattice Dupuy-Benyoub VNDF quadrature of anisotropic gloss directional albedo E (abs(z) for two-sided translucent)
func glossAnisoReturn(w_loc: float3, alphas: float2, r: float) -> float {
    let w_abs: float3 = float3(w_loc.x, w_loc.y, abs(w_loc.z));
    let al: float2 = max(alphas, float2(1e-4f));
    let v0: float3 = float3(al.x * w_abs.x, al.y * w_abs.y, w_abs.z);
    let vh: float3 = v0 * rsqrt(max(dot(v0, v0), LEAST_NORMAL));
    let rxy: float = sqrt(vh.x * vh.x + vh.y * vh.y);
    let ca: float = select(1.0f, vh.x / max(rxy, 1e-6f), rxy > 1e-6f);
    let sa: float = select(0.0f, vh.y / max(rxy, 1e-6f), rxy > 1e-6f);
    var cp: float = 0.99371219f * ca - 0.11196448f * sa;
    var sp: float = 0.99371219f * sa + 0.11196448f * ca;
    var e_sum: float = 0.0f;
    for (var i: uint = 0u; i < 28u; i++) {
        let t: float = (float(i) + 0.5f) * (1.0f / 28.0f);
        let z: float = -vh.z + t * t * (1.0f + vh.z);
        let rad: float = sqrt(max(1.0f - z * z, 0.0f));
        let h0: float3 = float3(al.x * (rad * cp + vh.x), al.y * (rad * sp + vh.y), max(z + vh.z, 0.0f));
        let h: float3 = h0 * rsqrt(max(dot(h0, h0), LEAST_NORMAL));
        let l: float3 = 2.0f * max(dot(w_abs, h), 0.0f) * h - w_abs;
        if (l.z > 0.0f) {
            let wh: float = sqrt(max(0.5f * (1.0f + dot(w_abs, l)), 0.0f));
            e_sum += t * fresnel(wh, 1.0f - r, 1.0f + r) * anisotropicG1(l, al);
        }
        let ncp: float = cp * 0.43388373f - sp * 0.90096885f;
        sp = cp * 0.90096885f + sp * 0.43388373f;
        cp = ncp;
    }
    return clamp(e_sum * (2.0f / 28.0f), 0.0f, 1.0f - BIAS);
}
[ForceInline] func metalLayered(HELD_MAT material: Material, behind: bool) -> bool {
    return !behind && material.metallic > 0.0f && sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f;
}
[ForceInline] func thinLayered(HELD_MAT material: Material) -> bool {
    return sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f;
}
[ForceInline] func metalHat4(mu: float, out t: float) -> uint {
    if (mu >= METAL_N.z) { t = saturate((mu - METAL_N.z) / (METAL_N.w - METAL_N.z)); return 2u; }
    if (mu >= METAL_N.y) { t = saturate((mu - METAL_N.y) / (METAL_N.z - METAL_N.y)); return 1u; }
    t = saturate((mu - METAL_N.x) / (METAL_N.y - METAL_N.x));
    return 0u;
}
func metalKernel(r: float) -> float4x4 {
    let rc: float = clamp(r, 0.0f, 1.0f);
    var idx: uint = 0u;
    var r0: float = 0.0f;
    var r1: float = 0.10f;
    if (rc >= 0.70f) { idx = 5u; r0 = 0.70f; r1 = 1.0f; }
    else if (rc >= 0.45f) { idx = 4u; r0 = 0.45f; r1 = 0.70f; }
    else if (rc >= 0.30f) { idx = 3u; r0 = 0.30f; r1 = 0.45f; }
    else if (rc >= 0.20f) { idx = 2u; r0 = 0.20f; r1 = 0.30f; }
    else if (rc >= 0.10f) { idx = 1u; r0 = 0.10f; r1 = 0.20f; }
    let rt: float = saturate((rc - r0) / (r1 - r0));
    let m0: MetalK = metalK(idx);
    let m1: MetalK = metalK(idx + 1u);
    return float4x4(lerp(m0.k0, m1.k0, rt), lerp(m0.k1, m1.k1, rt),
        lerp(m0.k2, m1.k2, rt), lerp(m0.k3, m1.k3, rt));
}
func metalResidual(s: float, a_n: float4, K: float4x4) -> float4 {
    let p: float4 = max(float4(1.0f) - s * a_n, float4(LEAST_NORMAL));
    let sq: float4 = sqrt(p);
    var u: float4 = max(mul(K, sq), float4(1e-4f));
    for (var it: uint = 0u; it < 2u; it++) u = max(0.5f * (u + mul(K, p / u)), float4(1e-4f));
    return u - sq;
}
[ForceInline] func metalEvalHat(r: float4, k: uint, t: float) -> float {
    let r0: float = select(select(r.x, r.y, k == 1u), r.z, k == 2u);
    let r1: float = select(select(r.y, r.z, k == 1u), r.w, k == 2u);
    return r0 + (r1 - r0) * t;
}
// 64-point symmetric (8 polar x 8 Gauss-Chebyshev azimuth) VNDF quadrature of u(w) = E_{l ~ K_aniso(w)}[p(l) / u_0(l)]
[noinline] func metalBrushedU(w_loc: float3, al: float2, HELD row: SheenRow, sheen: float3,
    rx: float4, ry: float4, rz: float4, sx: float4, sy: float4, sz: float4, u_multi: float3) -> float3 {
    let a: float2 = max(al, float2(1e-4f));
    let r_hi: float = sqrt(max(a.x, a.y));
    let r_lo: float = sqrt(min(a.x, a.y));
    let inv_dr: float = 1.0f / max(r_hi - r_lo, 1e-4f);
    let w_abs: float3 = float3(abs(w_loc.x), abs(w_loc.y), max(w_loc.z, 0.0f));
    let gv: float = anisotropicG1(w_abs, a);
    let v0: float3 = float3(a.x * w_abs.x, a.y * w_abs.y, w_abs.z);
    let vh: float3 = v0 * rsqrt(max(dot(v0, v0), LEAST_NORMAL));
    var e_sum: float = 0.0f;
    var u_sum: float3 = float3(0.0f);
    for (var iu: uint = 0u; iu < 8u; iu++) {
        let u1: float = (float(iu) + 0.5f) * (1.0f / 8.0f);
        let z: float = -vh.z + u1 * (1.0f + vh.z);
        let rad: float = sqrt(max(1.0f - z * z, 0.0f));
        // 8 Gauss-Chebyshev azimuths pi/8 + k*pi/4 -> axis-swap invariant (phi <-> pi/2 - phi) on every polar tier
        var cp: float = 0.92387953f;
        var sp: float = 0.38268343f;
        for (var ip: uint = 0u; ip < 8u; ip++) {
            let h0: float3 = float3(a.x * (rad * cp + vh.x), a.y * (rad * sp + vh.y), max(z + vh.z, 0.0f));
            let h: float3 = h0 * rsqrt(max(dot(h0, h0), LEAST_NORMAL));
            let l: float3 = 2.0f * max(dot(w_abs, h), 0.0f) * h - w_abs;
            if (l.z > 0.0f) {
                let gl: float = anisotropicG1(l, a);
                let g: float = gl / max(gv + gl * (1.0f - gv), LEAST_NORMAL);
                let al_i: float = sheenAlbedo(l.z, row);
                var tl: float; let kl: uint = metalHat4(l.z, tl);
                let lx2: float = l.x * l.x; let ly2: float = l.y * l.y;
                let a_l: float = sqrt((a.x * a.x * lx2 + a.y * a.y * ly2) / max(lx2 + ly2, LEAST_NORMAL));
                let c_rough: float = saturate((sqrt(a_l) - r_lo) * inv_dr);
                let p: float3 = max(float3(1.0f) - sheen * al_i, float3(LEAST_NORMAL));
                let ur: float3 = float3(metalEvalHat(rx, kl, tl), metalEvalHat(ry, kl, tl), metalEvalHat(rz, kl, tl));
                let us: float3 = float3(metalEvalHat(sx, kl, tl), metalEvalHat(sy, kl, tl), metalEvalHat(sz, kl, tl));
                let u0: float3 = clamp(sqrt(p) + lerp(us, ur, c_rough), float3(1e-4f), float3(1.0f));
                e_sum += g;
                u_sum += g * (p / u0);
            }
            let ncp: float = (cp - sp) * 0.70710678f;
            sp = (cp + sp) * 0.70710678f;
            cp = ncp;
        }
    }
    let e1: float = clamp(e_sum * (1.0f / 64.0f), 0.0f, 1.0f);
    return max(u_sum * (1.0f / 64.0f) + (1.0f - e1) * u_multi, float3(1e-4f));
}
// p(l) / (u(v) * u(l)) for a metal under a sheen or velvet, whose weights already hold p(v)
[noinline] func metalUnder(v: float3, l: float3, n_i: float3, n: float3, material: Material) -> float3 {
    let row: SheenRow = sheenRow(material);
    let frame: AnisotropicFrame = anisotropicFrame(material, n);
    let brushed: bool = frame.alphas.x > 0.0f;
    let al: float2 = select(float2(material.roughness * material.roughness), frame.alphas, brushed);
    let ac: float2 = max(al, float2(1e-4f));
    let delta: float = abs(ac.x - ac.y) / (ac.x + ac.y);
    let aniso: bool = brushed && delta > 1e-5f;
    let K: float4x4 = metalKernel(select(material.roughness, sqrt(max(al.x, al.y)), aniso));
    let a_n: float4 = float4(sheenAlbedo(METAL_N.x, row), sheenAlbedo(METAL_N.y, row),
        sheenAlbedo(METAL_N.z, row), sheenAlbedo(METAL_N.w, row));
    let mv: float = clamp(dot(n_i, v), 0.0f, 1.0f); let ml: float = clamp(dot(n_i, l), 0.0f, 1.0f);
    let sheen: float3 = max(material.sheen, float3(0.0f));
    let rx: float4 = metalResidual(sheen.x, a_n, K);
    var ry: float4 = rx; var rz: float4 = rx;
    let colored: bool = sheen.x != sheen.y || sheen.x != sheen.z;
    if (colored) {
        ry = metalResidual(sheen.y, a_n, K);
        rz = metalResidual(sheen.z, a_n, K);
    }
    let pv_raw: float3 = float3(1.0f) - sheen * sheenAlbedo(mv, row);
    let pl_raw: float3 = float3(1.0f) - sheen * sheenAlbedo(ml, row);
    var tv: float; let kv: uint = metalHat4(mv, tv);
    var tl: float; let kl: uint = metalHat4(ml, tl);
    let pv: float3 = max(pv_raw, float3(LEAST_NORMAL));
    let pl: float3 = max(pl_raw, float3(0.0f));
    let ps: float3 = max(pl_raw, float3(LEAST_NORMAL));
    let rv: float3 = float3(metalEvalHat(rx, kv, tv), metalEvalHat(ry, kv, tv), metalEvalHat(rz, kv, tv));
    let rl: float3 = float3(metalEvalHat(rx, kl, tl), metalEvalHat(ry, kl, tl), metalEvalHat(rz, kl, tl));
    if (aniso) {
        let J: float4x4 = metalKernel(sqrt(min(al.x, al.y)));
        let sx: float4 = metalResidual(sheen.x, a_n, J);
        var sy: float4 = sx; var sz: float4 = sx;
        if (colored) {
            sy = metalResidual(sheen.y, a_n, J);
            sz = metalResidual(sheen.z, a_n, J);
        }
        // Multi-bounce exit mean of p / u_0 weighted by Smith G1 masking over the cosine hemisphere
        var u_multi: float3 = float3(0.0f);
        var w_multi: float = 0.0f;
        for (var i: uint = 0u; i < 4u; i++) {
            let mu: float = LAYER_NODES[i];
            var ti: float; let ki: uint = metalHat4(mu, ti);
            let pi: float3 = max(float3(1.0f) - sheen * sheenAlbedo(mu, row), float3(LEAST_NORMAL));
            let ui: float3 = clamp(sqrt(pi) + 0.5f * (float3(metalEvalHat(rx, ki, ti), metalEvalHat(ry, ki, ti), metalEvalHat(rz, ki, ti))
                + float3(metalEvalHat(sx, ki, ti), metalEvalHat(sy, ki, ti), metalEvalHat(sz, ki, ti))), float3(1e-4f), float3(1.0f));
            let gi: float = 0.5f * (smithG1(al.x, mu) + smithG1(al.y, mu));
            let wi: float = LAYER_WEIGHTS[i] * gi * gi;
            w_multi += wi;
            u_multi += wi * (pi / ui);
        }
        u_multi /= max(w_multi, LEAST_NORMAL);
        let sv: float3 = float3(metalEvalHat(sx, kv, tv), metalEvalHat(sy, kv, tv), metalEvalHat(sz, kv, tv));
        let sl: float3 = float3(metalEvalHat(sx, kl, tl), metalEvalHat(sy, kl, tl), metalEvalHat(sz, kl, tl));
        let uv_iso: float3 = max(sqrt(pv) + 0.5f * (rv + sv), float3(1e-4f));
        let ul_iso: float3 = max(sqrt(ps) + 0.5f * (rl + sl), float3(1e-4f));
        let t_a: float = saturate(delta * 5.0f);
        let w_a: float = t_a * t_a * (3.0f - 2.0f * t_a);
        let uv: float3 = lerp(uv_iso, metalBrushedU(anisotropicLocal(v, frame.tangent, n_i), al, row, sheen, rx, ry, rz, sx, sy, sz, u_multi), w_a);
        let ul: float3 = lerp(ul_iso, metalBrushedU(anisotropicLocal(l, frame.tangent, n_i), al, row, sheen, rx, ry, rz, sx, sy, sz, u_multi), w_a);
        return select(float3(0.0f), select(float3(0.0f), pl / (uv * ul), pl_raw > float3(0.0f)), pv_raw > float3(0.0f));
    }
    let uv: float3 = max(sqrt(pv) + rv, float3(1e-4f));
    let ul: float3 = max(sqrt(ps) + rl, float3(1e-4f));
    return select(float3(0.0f), select(float3(0.0f), pl / (uv * ul), pl_raw > float3(0.0f)), pv_raw > float3(0.0f));
}

// Facets of half vector h with what the layers pass toward h's reflection, without their mean,
// which a light on the diffuse alone reads
[ForceInline] func facetsAt(in_dir: float3, n_i: float3, h: float3, HELD_MAT material: Material) -> Facets {
    var over: float3 = float3(1.0f);
    if (sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f && (glossR(material, 1.0f, material.ior) > 0.0f || material.ior < 1.0f))
        over = sheenPass(max(dot(n_i, reflect(in_dir, h)), 0.0f), sheenRow(material), material);
    return Facets(h, over, float3(0.0f));
}

// r = sqrt(specular_level) * |eta_i - eta_o| / (eta_i + eta_o)
[ForceInline] func glossR(HELD_MAT material: Material, eta_i: float, eta_o: float) -> float {
    return min(sqrt(max(material.specular_level, 0.0f)) * abs(eta_i - eta_o) / (eta_i + eta_o), 1.0f - BIAS);
}

// The weights and shares of the lobes at a vertex, each by the facets reaching out_dir through it
// facets: sampleBSDF's half vector h, the diffuse's, the sheen's and the toon's
// ggx_n: out_dir's half vector, the refraction's and the reflection's
// sampleBSDF, before its lobe: ggx_n = h
// Interior side of a thick transmissive surface: exiting material -> air when one side is air,
// else geometric normal side when both or neither side is air (e.g. index-matched or under a coat)
[ForceInline] func sideBehind(n: float3, v: float3, HELD_MAT material: Material, eta_i: float, eta_o: float) -> bool {
    return !isThin(material) && select(material.transmission > 0.0f && dot(n, v) < 0.0f,
        eta_o == 1.0f, (eta_i == 1.0f) != (eta_o == 1.0f));
}
[ForceInline] func lobeWeightsOf<let BOUNCE: bool, let SAME_H: bool = false>(in_dir: float3, v: float3, n_i: float3, facets: Facets,
    ggx_n: float3, frame: AnisotropicFrame, sheen_profile: SheenProfile,
    HELD_MAT material: Material, eta_i: float, eta_o: float, behind: bool) -> Weights {
    let h: float3 = facets.h;
    // r = glossR
    // F0 = r^2
    // F0 = ((eta_level - 1) / (eta_level + 1))^2
    // => eta_level = (1 + r) / (1 - r)
    let r: float = glossR(material, eta_i, eta_o);
    let f0: float = r * r;
    let eta_level: float = (1.0f + r) / (1.0f - r);
    // Sheen: albedo, sheen_profile's; BSDF = sheen * f, sheen = material.sheen * most
    // => integral BSDF * n_dot_l dl = material.sheen * albedo, scale = 1 - material.sheen * albedo (exterior side only on thick glass)
    let layered: bool = sheen_profile.on;
    let sheen_behind: bool = behind && eta_i != eta_o;
    let rough_glass: bool = BOUNCE && layered && sheenRoughGlass(material.transmission, material.metallic,
        material.roughness, material.anisotropy, material.dispersion, eta_i, eta_o);
    var scale: float3 = float3(1.0f);
    var sheen_component: float = 0.0f;
    var sheen: float3 = float3(0.0f);
    if (layered && !sheen_behind) {
        let s: float3 = max(material.sheen, float3(0.0f));
        scale = saturate(1.0f - s * sheen_profile.albedo);
        sheen_component = rgb_to_greyscale(s) * sheen_profile.albedo;
        sheen = s * sheen_profile.most;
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
    // Round metal: G2 single + second bounce + S(v) * S(l) * F(half)^2 on GGX, and even S(v) * S(l) * ke * col(F, r) / PI
    // with col(F, r) = F^2 * (1 - 0.64 * r^2 * (1 - F)), ke = METAL_SCALE.y * r, F = metalMean
    var rebound: float3 = float3(0.0f);
    var round: float2 = float2(0.0f);
    let vn: float = dot(n_i, v);
    if (BOUNCE && material.metallic > 0.0f && !brushedMetal(material) && material.roughness > 0.0f) {
        let F: float3 = metalMean(material);
        round = float2(material.roughness, metalShare(material.roughness, vn));
        rebound = material.metallic * round.y * METAL_SCALE.y * round.x * F * F * (1.0f - 0.64f * round.x * round.x * (1.0f - F));
    }
    let under: bool = metalLayered(material, behind) && !brushedMetal(material);
    var drawn: Weights = {};
    var leaving: Weights = {};
    var over: float3 = facets.over;
    for (var k: uint = 0u; k < 2u; k++) {
        let half_v: float3 = select(h, ggx_n, k == 1u);
        if (k == 1u && layered && !behind) over = sheenPass(max(dot(n_i, reflect(in_dir, half_v)), 0.0f), sheen_profile.row, material);
        var ht: HalfTerms = halfTerms(in_dir, v, n_i, half_v, frame, material, eta_i, eta_o, f0, eta_level,
            select(over, float3(1.0f), behind), layered);
        if (layered && sheen_behind && !rough_glass && length(ht.refracted) > 0.0f)
            ht.over = sheenExitAtten(max(-dot(n_i, ht.refracted), 0.0f), sheen_profile.row.velvet, sheen_profile.row.j, float2(sheen_profile.row.t, sheen_profile.row.most), material.sheen).xyz;
        var lit: float3 = float3(1.0f);
        if (under) lit = metalUnder(v, reflect(in_dir, half_v), n_i, n_i, coldCopy(material));
        var F_metal: float3 = float3(0.0f);
        if (material.metallic > 0.0f) {
            if (BOUNCE && round.x > 0.0f) {
                F_metal = metalReflected(vn, dot(n_i, half_v), ht.v_dot_h, ht.G1_l, material.albedo,
                    material.specular_tint, round);
#ifdef FK_TOON
                if (filmUsed() && material.film > 0.1f) {
                    let gv: float = smithG1(round.x * round.x, max(vn, 1e-6f));
                    F_metal += (metalFilm(material, ht.v_dot_h) - metalFresnelOf(material.albedo, material.specular_tint, ht.v_dot_h))
                        / max(gv + ht.G1_l - gv * ht.G1_l, LEAST_NORMAL);
                }
#endif
            } else {
                F_metal = metalFresnelOf(material.albedo, material.specular_tint, ht.v_dot_h);
#ifdef FK_TOON
                if (filmUsed() && material.film > 0.1f) F_metal = metalFilm(material, ht.v_dot_h);
#endif
            }
        }
        leaving = facetWeights(ht, layered, sheen_behind, rough_glass, material, scale, sheen_component, toon_component,
            rebound, sheen, toon, lit, F_metal);
        if (k == 0u) {
            drawn = leaving;
            if (SAME_H || !any(ggx_n != h)) break;
        }
    }
    let gloss: float = select(select(r, 1.0f + eta_o / max(eta_i, LEAST_NORMAL), eta_i > eta_o),
        -1.0f, behind);
    return Weights(leaving.v_dot_h, leaving.refracted, leaving.F, leaving.reflect_weight, drawn.diffuse_weight,
        leaving.refract_weight, drawn.p_diffuse, leaving.p_reflect, leaving.p_refract, drawn.p_sheen_velvet, drawn.p_toon,
        sheen, toon, float3(0.0f), drawn.translucent_share, drawn.rebound, round,
        drawn.translucent_weight, leaving.onward, leaving.brushed, gloss, over, facets.mean);
}
func lobeWeightsSide(in_dir: float3, v: float3, n_i: float3, facets: Facets,
    ggx_n: float3, frame: AnisotropicFrame, sheen_profile: SheenProfile,
    HELD_MAT material: Material, eta_i: float, eta_o: float, behind: bool) -> Weights {
    return lobeWeightsOf<true>(in_dir, v, n_i, facets, ggx_n, frame, sheen_profile, material,
        eta_i, eta_o, behind);
}
[CudaDeviceExport] public func lobeWeights(in_dir: float3, v: float3, n_i: float3, facets: Facets,
    ggx_n: float3, frame: AnisotropicFrame, sheen_profile: SheenProfile,
    HELD_MAT material: Material, eta_i: float, eta_o: float) -> Weights {
    return lobeWeightsSide(in_dir, v, n_i, facets, ggx_n, frame, sheen_profile, material,
        eta_i, eta_o, !isThin(material) && eta_o == 1.0f && eta_i != 1.0f);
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
[CudaDeviceExport] public func anisotropicFrame(HELD_MAT material: Material, n: float3) -> AnisotropicFrame {
    let alpha: float = material.roughness * material.roughness;
    if (!anisotropyUsed() || material.anisotropy == 0.0f || !(alpha > 0.0f)) {
        return AnisotropicFrame(float3(0.0f), float2(0.0f));
    }
    let t: float3 = perpendicular(material.tangent, n);
    let angle: float = 2.0f * PI * material.anisotropic_rotation;
    let aspect: float = sqrt(1.0f - 0.9f * abs(material.anisotropy));
    let ratio: float = select(aspect, 1.0f / aspect, material.anisotropy < 0.0f);
    return AnisotropicFrame(t * cos(angle) + cross(n, t) * sin(angle), min(float2(alpha / ratio, alpha * ratio), 1.0f));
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
    let z: float = max(w.z, 0.0f);
    return 2.0f * z / max(z + length(float3(alphas.x * w.x, alphas.y * w.y, z)), LEAST_NORMAL);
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

// Microfacet NDF D(h), anisotropic where frame is set else isotropic GGX
[ForceInline] func microfacetD(h: float3, n: float3, alpha: float, frame: AnisotropicFrame) -> float {
    if (frame.alphas.x > 0.0f) return anisotropicD(anisotropicLocal(h, frame.tangent, n), frame.alphas);
    return trowbridgeReitz(alpha, n, h);
}

// Each lobe by three functions under each other: XBSDF, its throughput toward l, XSample, sampleBSDF's case drawing
// it, and XPDF, its solid angle PDF, 0 for delta lobes; all three on the weights of one half vector

// PDF_VNDF of the half vector h, the refraction's and the reflection's
[CudaDeviceExport] public func vndfPDF(v: float3, h: float3, n_i: float3, n_i_dot_v: float, alpha: float,
    frame: AnisotropicFrame, v_dot_h: float) -> float {
    // visible = G1_v * D
    // => PDF_VNDF = visible * v_dot_h / n_dot_v
    let aniso: bool = frame.alphas.x > 0.0f;
    if (!((aniso || alpha > 0.0f) && v_dot_h > 0.0f && dot(n_i, h) > 0.0f && n_i_dot_v > 0.0f)) return 0.0f;
    // PDF_VNDF = G1_v * v_dot_h * D / n_dot_v
    var g1: float;
    // Anisotropic G1_v * D, the VNDF's numerator
    if (aniso) g1 = anisotropicG1(anisotropicLocal(v, frame.tangent, n_i), frame.alphas);
    else g1 = smithG1(alpha, n_i_dot_v);
    return g1 * microfacetD(h, n_i, alpha, frame) * v_dot_h / n_i_dot_v;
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

[ForceInline] func roughExcess(x: float3) -> float3 { return max(x * select(float3(0.1f), float3(0.43f), x > float3(0.0f)), float3(-0.5f)); }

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
// where > 0, else 0.1, a fit from below: under 99 mixes of a gloss and a sheen white of roughness 1 returns 0.0001
// to 0.022 less than a smooth one, 0.01 on average
[ForceInline] func roughDiffuse(l: float3, v: float3, n_i: float3, albedo: float3, r: float, uneven: float3) -> float3 {
    let mu_l: float = max(dot(n_i, l), 0.0f);
    let mu_v: float = max(dot(n_i, v), 0.0f);
    let t: float = dot(v, l) - mu_v * mu_l;
    let a: float = 1.0f / (1.0f + 0.2877934f * r);
    // lost of roughDiffuse
    let lost: float = 0.2153052f * r * a;
    let single: float = a * (1.0f + r * select(t, t / max(max(mu_v, mu_l), LEAST_NORMAL), t > 0.0f));
    let loss: float2 = float2(roughLoss(mu_v), roughLoss(mu_l));
    let seen: float3 = roughExcess(a * r * uneven * (loss.x - 1.0f));
    let lit: float3 = roughExcess(a * r * uneven * (loss.y - 1.0f));
    return (single + albedo * ((1.0f - lost) * lost * loss.x * loss.y) / (1.0f - albedo * lost)) / ((1.0f + seen) * (1.0f + lit));
}
#endif

func diffuseOf(l: float3, v: float3, n_i: float3, n: float3, HELD_MAT material: Material, w: Weights)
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
    let layered_mean: bool = sheenUsed() && any(w.mean > float3(0.0f));
    if ((!through || behind) && material.metallic < 1.0f && (w.gloss > 0.0f || layered_mean)) {
        var at_l: Weights = w;
        if (behind && layered_mean) at_l.over = sheenPass(abs(dot(n_i, l)), sheenRow(material), material);
        f *= layersLightOf(at_l, l, n_i, n, abs(dot(n_i, l)), material);
    }
#ifdef FK_TOON
    // Rough: * its BSDF over Lambert's, in front
    if (!through && roughDiffuseUsed() && material.diffuse_roughness > 0.0f) {
        var uneven: float3 = float3(0.0f);
        if (w.gloss > 0.0f || layered_mean) {
            var straight: Weights = w;
            if (layered_mean) straight.over = sheenPass(1.0f, sheenRow(material), material);
            uneven = layersLightOf(straight, n_i, n_i, n, 1.0f, material) - 1.0f;
            if (w.gloss >= 1.0f) uneven = min(uneven, float3(0.35f));
        }
        // What a rough face's facets return of the light they send one another: of a leaf's what it passes too, as a share of a
        // white face is no darker colour
        f *= roughDiffuse(l, v, n_i, min(material.albedo + material.translucent, float3(1.0f)),
            material.diffuse_roughness, uneven);
    }
#endif
    // A round metal's even bounce in front: + rebound * S(l, r)
    if (!through && w.round.x > 0.0f) {
        var lit: float3 = float3(1.0f);
        if (metalLayered(material, w.gloss < 0.0f)) lit = metalUnder(v, l, n_i, n, coldCopy(material));
        f += w.rebound * lit * (metalShare(w.round.x, dot(n_i, l)) / side);
    }
    return f / w.p_diffuse;
}
[CudaDeviceExport] public func diffuseBSDF(l: float3, v: float3, n_i: float3, HELD_MAT material: Material, w: Weights)
    -> float3 {
    return diffuseOf(l, v, n_i, n_i, material, w);
}

// The lobe of the diffuse's draw in front: a metal alone has no diffuse, a blend's counts as its diffuse
[ForceInline] public func diffuseLobe(material: Material) -> uint {
    return select(LOBE_DIFFUSE, LOBE_METAL, material.metallic >= 1.0f);
}
// The lobe of the toon's draw: glossy for toon.x < 0, diffuse else
[ForceInline] public func toonLobe(material: Material) -> uint {
#ifdef FK_TOON
    return select(LOBE_TOON, LOBE_TOON_GLOSSY, material.toon.x < 0.0f);
#else
    return LOBE_TOON;
#endif
}

// BSDF()'s lobes, terms = throughput * PDF, for those who read them by kind: LOBE_METAL's and glossy toon's join the reflection
[ForceInline] public func metalGlossy(HELD_MAT material: Material, inout terms: float3[6], inout pdfs: float[6]) {
    if (diffuseLobe(material) == LOBE_METAL) {
        terms[2] = select(float3(0.0f), terms[2], pdfs[2] > 0.0f) + select(float3(0.0f), terms[0], pdfs[0] > 0.0f);
        pdfs[2] += pdfs[0];
        pdfs[0] = 0.0f;
    }
#ifdef FK_TOON
    if (material.toon.x < 0.0f) {
        terms[2] = select(float3(0.0f), terms[2], pdfs[2] > 0.0f) + select(float3(0.0f), terms[4], pdfs[4] > 0.0f);
        pdfs[2] += pdfs[4];
        pdfs[4] = 0.0f;
    }
#endif
}

// Diffuse case of sampleBSDF, u its draw over the base lobes
func diffuseSampleOf(u: float, v: float3, n_i: float3, n_i_dot_v: float, n: float3, HELD_MAT material: Material,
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
    if (sheenUsed() && any(w.mean > float3(0.0f)) && !through) toward_dir.over = sheenPass(max(dot(n_i, dir), 0.0f), sheenRow(material), material);
    return SampleBSDF(dir, diffuseOf(dir, v, n_i, n, material, toward_dir), random_state, through,
        select(diffuseLobe(material), LOBE_DIFFUSE_TRANSMISSION, through),
        diffusePDF(toward, n_i_dot_v, material, w));
}
[CudaDeviceExport] public func diffuseSample(u: float, v: float3, n_i: float3, n_i_dot_v: float, material: Material,
    w: Weights, random_state: uint) -> SampleBSDF {
    return diffuseSampleOf(u, v, n_i, n_i_dot_v, n_i, material, w, random_state);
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
        if (velvet) { let v0: float = velvetAt(j); most = 1.0f / max(v0 + (velvetAt(j + 1u) - v0) * t, 1.0f); }
        else { let s0: float = sheenAt(j); most = - max(s0 + (sheenAt(j + 1u) - s0) * t, 0.0f); }
        row = SheenRow(true, velvet, j, t, most);
    }
    return row;
}

// The albedo at cosine mu of the row's sheen, 0 without
[ForceInline] func sheenAlbedoOf(mu: float, velvet: bool, j: uint, tm: float2) -> float {
    let x: float = clamp(sqrt(max(mu, 0.0f)), 0.0f, 1.0f) * float(SHEEN_NODES - 1u);
    let i: uint = min(uint(x), SHEEN_NODES - 2u);
    let k: uint = i * SHEEN_NODES + j;
    let u: float = x - float(i);
    if (velvet) {
        let v00: float = velvetAt(k);
        let v01: float = velvetAt(k + 1u);
        let a: float = v00 + (velvetAt(k + SHEEN_NODES) - v00) * u;
        let b: float = v01 + (velvetAt(k + SHEEN_NODES + 1u) - v01) * u;
        return (a + (b - a) * tm.x) * tm.y;
    }
    let s00: float = sheenAt(k);
    let s01: float = sheenAt(k + 1u);
    let a: float = s00 + (sheenAt(k + SHEEN_NODES) - s00) * u;
    let b: float = s01 + (sheenAt(k + SHEEN_NODES + 1u) - s01) * u;
    return exp(a + (b - a) * tm.x + tm.y);
}
TABLED([ForceInline]) func sheenAlbedo(mu: float, row: SheenRow) -> float {
    if (!row.on) return 0.0f;
    return sheenAlbedoOf(mu, row.velvet, row.j, float2(row.t, row.most));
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
    return sheenVelvetEval(l, v, h, n_i, isVelvet(material), material.sheen_roughness, w.sheen, w.p_sheen_velvet);
}
[ForceInline] func sheenVelvetEval(l: float3, v: float3, h: float3, n_i: float3, velvet: bool, sheen_roughness: float,
    sheen: float3, p_sheen_velvet: float) -> float3 {
    let n_dot_h: float = dot(n_i, h);
    let n_dot_l: float = max(dot(n_i, l), 0.0f);
    let n_dot_v: float = max(dot(n_i, v), 0.0f);
    var f: float = 0.0f;
    if (velvet) {
        let s2: float = max(sheen_roughness, 0.01f) * max(sheen_roughness, 0.01f);
        let sin2: float = max(1.0f - n_dot_h * n_dot_h, BIAS);
        f = exp(- n_dot_h * n_dot_h / (sin2 * s2)) / (PI * s2 * sin2 * sin2)
            * min(1.0f, 2.0f * n_dot_h * min(n_dot_l, n_dot_v) / max(abs(dot(h, v)), BIAS))
            / max(4.0f * n_dot_l * n_dot_v, BIAS);
    } else {
        let inv_r: float = 1.0f / max(sheen_roughness, SHEEN_LEAST);
        f = (2.0f + inv_r) * pow(max(1.0f - n_dot_h * n_dot_h, 0.0f), 0.5f * inv_r) * 0.5f * INV_PI
            / max(4.0f * (n_dot_l + n_dot_v - n_dot_l * n_dot_v), BIAS);
    }
    return sheen * (f * n_dot_l * 2.0f * PI / p_sheen_velvet);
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
    var core: float;
    if (profile.glossy) core = acos(clamp(1.0f - target, -1.0f, 1.0f));
    else core = asin(min(sqrt(2.0f * target), 1.0f));
    var t: float = select((a + profile.b) / 2.0f, core, core < a);
    for (var k: int = 0; k < 8; k++) {
        let slope: float = toonP(t, a, profile.s) * sin(t) * select(cos(t), 1.0f, profile.glossy);
        t = clamp(t - select(0.0f, (toonIntegral(t, a, profile.s, profile.glossy) - target) / slope, slope > 0.0f),
            0.0f, profile.b);
    }
    let phi: float = 2.0f * PI * random_t.y;
    let dir: float3 = tangentToWorld(float3(sin(t) * cos(phi), cos(t), sin(t) * sin(phi)), profile.axis);
    return SampleBSDF(dir, toonBSDF(dir, n_i, profile, w), random_state, dot(n_i, dir) < 0.0f,
        select(LOBE_TOON, LOBE_TOON_GLOSSY, profile.glossy), toonPDF(dir, n_i, profile, w));
}

[CudaDeviceExport] public func toonPDF(l: float3, n_i: float3, profile: ToonProfile, w: Weights) -> float {
    // PDF_TOON = P(theta_l) * n_dot_l / K
    // norm holds K, W glossy
    // => PDF = p_toon * P(theta_l) * n_dot_l / K
    // Glossy: PDF = p_toon * P(alpha) / W, cos(alpha) = l . axis
    let n_i_dot_l: float = dot(n_i, l);
    let t: float = angleTo(l, select(n_i, profile.axis, profile.glossy));
    return select(0.0f, w.p_toon * toonP(t, profile.a, profile.s) * select(n_i_dot_l, 1.0f, profile.glossy)
        / profile.norm, t <= profile.b && (profile.glossy || n_i_dot_l > 0.0f));
}
#endif

// A metal's F averaged over the cosine-weighted hemisphere, F_metal as facetWeights reflects it
// F = 2 * integral_0^1 mu * F_metal(mu) dmu, 2 * integral_0^1 mu * (1 - mu)^5 dmu = 2 * B(2, 6) = 1 / 21
// 2 * integral_0^1 mu * g(mu) dmu = 2 * B(3, 7) * 7^7 / 6^6 = 823543 / 5878656
// F_metal unclamped: F = albedo + (1 - albedo) / 21 - (1 - specular_tint) * edge * 823543 / 5878656
// clamp(F, 0, 1) within 0.0164 of F_metal's own mean for specular_tint in [0, 1], at near black zero-tint metal
// => F = clamp(albedo + (1 - albedo) / 21 - (1 - specular_tint) * edge * 823543 / 5878656, 0, 1)
[ForceInline] func metalMean(material: Material) -> float3 {
    return clamp(material.albedo + (1.0f - material.albedo) / 21.0f - (1.0f - material.specular_tint)
        * metalEdge(material.albedo) * (823543.0f / 5878656.0f), float3(0.0f), float3(1.0f));
}

// Share S(mu, r) of a round metal's bounce toward mu and of its even part:
// m = clamp(mu, 0, 1), a = r^2, u = (m^2 + a^2 * (1 - m^2))^(-1/2),
// t = m * u, w = a * u, v = 1 / (1 + 16 * m); S = t * w * P(r, t, w, v)
[noinline] func metalShare(r: float, mu: float) -> float {
    let m: float = clamp(mu, 0.0f, 1.0f);
    let a: float = r * r;
    let u: float = rsqrt(max(m * m + a * a * (1.0f - m * m), LEAST_NORMAL));
    let t: float = m * u;
    let w: float = a * u;
    let v: float = 1.0f / (1.0f + 16.0f * m);
    let t2: float = t * t;
    let w2: float = w * w;
    let r4: float = a * a;
    return t * w * (v * r4 * a * r * (w * (METAL_SHARE[0] * r + METAL_SHARE[1]) + METAL_SHARE[2] * r + METAL_SHARE[3]
        + v * v * (METAL_SHARE[6] * r + METAL_SHARE[7])) + w * v * v
        * ((METAL_SHARE[8] * a * r + METAL_SHARE[9]) * a + METAL_SHARE[10]) * a * r
        + t2 * w2 * v * v * (METAL_SHARE[4] * a + METAL_SHARE[5])
        + t2 * t2 * v * (METAL_SHARE[11] * r + t * w * METAL_SHARE[14]) + METAL_SHARE[12] * r
        + t * w * v * (METAL_SHARE[13] + t2 * (v * v * METAL_SHARE[15] + METAL_SHARE[20] * r))
        + w2 * v * (METAL_SHARE[16] * r4 * r4 + w * v * METAL_SHARE[17] * r4 + t * v * METAL_SHARE[19])
        + t * v * (v * v * METAL_SHARE[18] * r + METAL_SHARE[21] * a * r + t * w * v * METAL_SHARE[22] * r4));
}
// G2 / (G1_v * G1_l) => (F(v.h) + sc * Q^2 / (2 - G1(a, c1)) * lo / c1 * F(st) * F(min(c1, 1))
//     + s_v * S(l, r) * F(half)^2) / (G1_v + G1_l - G1_v * G1_l)
[noinline] func metalReflected(vn: float, nh: float, v_dot_h: float, G1_l: float,
    albedo: float3, tint: float3, round: float2) -> float3 {
    let a: float = round.x * round.x;
    let a2: float = a * a;
    let ln: float = max(2.0f * v_dot_h * nh - vn, 0.0f);
    let lo: float = max(min(vn, ln), 1e-6f);
    let s2: float = max(1.0f - nh * nh, 0.0f);
    let t2: float = 4.0f * v_dot_h * v_dot_h * s2;
    let d2: float = (vn - ln) * (vn - ln);
    let c1: float = sqrt(lo * lo + exp(METAL_BOUNCE.x + METAL_BOUNCE.y * a) * a2);
    let T2: float = t2 + exp(METAL_BOUNCE.z + METAL_BOUNCE.w * a) * a2;
    let gv: float = smithG1(a, max(vn, 1e-6f));
    let Q: float = (nh * nh * a2 + s2) * (d2 + T2) / max(d2 * a2 + T2, LEAST_NORMAL);
    let f_half: float3 = metalFresnelOf(albedo, tint, sqrt(0.5f * (1.0f - sqrt(max(1.0f - v_dot_h * v_dot_h, 0.0f)))));
    return (metalFresnelOf(albedo, tint, v_dot_h) + exp(METAL_SCALE.x * a) * Q * Q / (2.0f - smithG1(a, c1)) * lo / c1
        * metalFresnelOf(albedo, tint, 0.5f * sqrt(t2 + d2)) * metalFresnelOf(albedo, tint, min(c1, 1.0f))
        + round.y * metalShare(round.x, ln) * f_half * f_half) / max(gv + G1_l - gv * G1_l, LEAST_NORMAL);
}

// A coat of weight w covers the share w of the surface: at a vertex by that chance
[ForceInline] public func coatCovers(HELD_MAT material: Material, random_state: uint) -> bool {
    return coatUsed() && material.coat > 0.0f && pcg(stream(random_state, STREAM_COAT)).value < material.coat;
}
// tint^(1 / (2 cos)) a way
[ForceInline] func coatTint(HELD_MAT material: Material, cosine: float) -> float3 {
    return pow(material.coat_tint, float3(0.5f / max(abs(cosine), BIAS)));
}
// A coat's surface met by one facet h of those seen from w, the way light comes from, about the normal m on w's side:
// o = reflect(-w, h), t = refract(-w, h), F = fresnel(w.h); v, x the ends outside and within, o_v = reflect(-v, h)
// from outside: mirrored F G1(o), passed (1 - F G1(o)) min(1, G1(x) / G1(v))
// from within:  passed (1 - F G1(o_v)) min(1, G1(v) / G1(x)), mirrored F G1(o_v) G1(v) G1(o), past critical angle G1(o)
// the little left off m. Flux through h, n^2 |x.h| dx = |v.h| dv => alike from both ends, and all sum to 1
[ForceInline] func coatMeets(w: float3, m: float3, alpha: float, eta_i: float, eta_o: float, random_h: float2, u: float,
    out share: float, out passed: bool, out smooth: bool) -> float3 {
    if (eta_i == eta_o) {
        share = 1.0f;
        passed = true;
        smooth = false;
        return negate(w);
    }
    var h: float3 = m;
    if (alpha > 0.0f) h = halfVector(w, m, alpha, AnisotropicFrame(float3(0.0f), float2(0.0f)), random_h);
    let c: float = min(dot(w, h), 1.0f);
    let F: float = fresnel(c, eta_i, eta_o);
    let e: float = eta_i / eta_o;
    let o: float3 = 2.0f * c * h - w;
    let t: float3 = (e * c - sqrt(max(1.0f - e * e * (1.0f - c * c), 0.0f))) * h - e * w;
    let G_w: float = smithG1(alpha, dot(m, w));
    let G_o: float = select(0.0f, smithG1(alpha, dot(m, o)), dot(m, o) > 0.0f);
    let G_t: float = select(0.0f, smithG1(alpha, - dot(m, t)), dot(m, t) < 0.0f && F < 1.0f);
    var mirrored: float = F * G_o;
    if (eta_i > eta_o) {
        let o_v: float = dot(m, 2.0f * dot(t, h) * h - t);
        let G_v: float = select(0.0f, smithG1(alpha, - o_v), o_v < 0.0f);
        share = (1.0f - F * G_v) * min(G_t / max(G_w, LEAST_NORMAL), 1.0f);
        mirrored = select(G_o, F * G_v * G_t * G_o, F < 1.0f);
    } else share = (1.0f - mirrored) * min(G_t / max(G_w, LEAST_NORMAL), 1.0f);
    passed = u < share;
    smooth = !passed && !(u < share + mirrored);
    return normalize(select(select(2.0f * dot(m, w) * m - w, o, !smooth), t, passed));
}
// Its mirror toward l, F D G1(v) G1(l) / (4 m.v), the density too by which coatMeets draws l
[ForceInline] func coatMirror(v: float3, l: float3, m: float3, alpha: float, ior: float) -> float {
    if (!(alpha > 0.0f && dot(m, l) > 0.0f && dot(m, v) > 0.0f)) return 0.0f;
    let h: float3 = normalize(v + l);
    if (!(dot(m, h) > 0.0f)) return 0.0f;
    return fresnel(min(dot(v, h), 1.0f), 1.0f, ior) * smithG1(alpha, dot(m, l)) * smithG1(alpha, dot(m, v)) * trowbridgeReitz(alpha, m, h)
        / (4.0f * dot(m, v));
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
    let masking: float = select(G1_l, 1.0f, material.ior == 1.0f || isThin(material));
    return w.refract_weight * masking * sqrt(material.albedo) / w.p_refract;
}

// A sheet of no thickness (thin): isotropic rough sheets mirror the reciprocal round-metal multiscatter lobe across the
// plane; anisotropic rough sheets mirror a lossless Smith microsurface walk (bounceOn)
[ForceInline] public func isThin(material: Material) -> bool {
    return thinUsed() && material.dispersion < 0.0f;
}
// Ray Portal BSDF: ior < 0, coat_tint carries target position and coat_normal target direction (0 => incoming)
[ForceInline] public func isPortal(material: Material) -> bool {
    return portalUsed() && material.ior < 0.0f;
}
[ForceInline] func thinMirror(l: float3, n_i: float3) -> float3 { return l - 2.0f * dot(l, n_i) * n_i; }
[ForceInline] func thinCosShare(r: float, vn: float) -> float {
    return clamp(metalShare(r, vn) * METAL_SCALE.y * r, 0.0f, 0.99f);
}
[ForceInline] func thinRound(HELD_MAT material: Material) -> bool {
    return isThin(material) && material.transmission > 0.0f && material.roughness > 0.0f && material.ior != 1.0f
        && !(anisotropyUsed() && material.anisotropy != 0.0f);
}
[ForceInline] func thinBrushed(HELD_MAT material: Material) -> bool {
    return isThin(material) && material.transmission > 0.0f && material.roughness > 0.0f && material.ior != 1.0f
        && anisotropyUsed() && material.anisotropy != 0.0f;
}
// The refraction's half vector of out_dir, a thin sheet's the reflection's toward out_dir mirrored
[ForceInline] public func crossedHalf(v: float3, out_dir: float3, n_i: float3, eta_i: float, eta_o: float,
    material: Material) -> float3 {
    return select(refractedHalf(v, out_dir, n_i, eta_i, eta_o), normalize(v + thinMirror(out_dir, n_i)), isThin(material));
}
// Sampling PDF of a thin sheet behind n_i: defensive mixture of folded GGX + view-only cosine for round, mirrored GGX for brushed
[CudaDeviceExport] public func thinPDF(v: float3, l: float3, n_i: float3, alpha: float, frame: AnisotropicFrame,
    material: Material, w: Weights) -> float {
    if (!(dot(l, n_i) < 0.0f)) return 0.0f;
    let l_m: float3 = thinMirror(l, n_i);
    if (thinRound(material)) {
        let q_cos: float = thinCosShare(material.roughness, dot(n_i, v));
        let p_ggx: float = reflectedPDF(v, l_m, n_i, alpha, frame) + reflectedPDF(v, l, n_i, alpha, frame);
        return w.p_refract * ((1.0f - q_cos) * p_ggx + q_cos * (-dot(l, n_i)) * INV_PI);
    }
    if (thinBrushed(material)) return w.p_refract * reflectedPDF(v, l_m, n_i, alpha, frame);
    return 0.0f;
}
// Reciprocal throughput f_thin(v, l) * |n_i.l| / pdf for isotropic rough thin glass, mirroring white round-metal GGX + rebound
[ForceInline] func thinThroughput(v: float3, l: float3, n_i: float3, alpha: float, frame: AnisotropicFrame,
    HELD_MAT material: Material, w: Weights, pdf: float) -> float3 {
    if (!(pdf > 0.0f) || !(dot(l, n_i) < 0.0f)) return float3(0.0f);
    let vn: float = dot(n_i, v);
    let ln: float = -dot(n_i, l);
    let l_m: float3 = l + 2.0f * ln * n_i;
    let h: float3 = normalize(v + l_m);
    let r: float = material.roughness;
    let s_v: float = metalShare(r, vn);
    let s_l: float = metalShare(r, ln);
    let G1_l: float = smithG1(alpha, ln);
    let k: float = metalReflected(vn, dot(n_i, h), dot(v, h), G1_l, float3(1.0f), float3(1.0f), float2(r, s_v)).x;
    let f_nl: float = k * G1_l * reflectedPDF(v, l_m, n_i, alpha, frame) + s_v * s_l * METAL_SCALE.y * r * ln * INV_PI;
    var lit: float3 = float3(1.0f);
    if (thinLayered(material)) lit = metalUnder(v, l_m, n_i, n_i, coldCopy(material));
    return w.refract_weight * lit * sqrt(material.albedo) * (f_nl / pdf);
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
    return SampleBSDF(w.refracted, refractBSDF(select(maskingG1(w.refracted, n_i, -1.0f, alpha, frame), 1.0f, eta_i == eta_o), material, w),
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

// Exterior sheen on a rough thick-glass ray leaving into air along dir (normal n_air):
// back=true if scattered back down into the glass microsurface (dir/throughput updated), else attenuates exit
struct SheenExit { float3 dir; float3 throughput; float pdf; uint state; float val; bool back; }
[noinline] func sheenGlassExit(dir: float3, throughput: float3, pdf: float, n_air: float3, velvet: bool, j: uint,
    tm: float2, sheen: float3, sheen_roughness: float, r_state: uint, r_val: float, glass_frac: float,
    onward_glass: float3, p_reflect: float, refracts: bool, first: bool) -> SheenExit {
    let s: float3 = max(sheen, float3(0.0f)); var pass: float3;
    let p_back: float = sheenPick(s, sheenAlbedoOf(dot(n_air, dir), velvet, j, tm), pass);
    let p_gb: float = p_back * glass_frac;
    var out_dir: float3 = dir; var out_t: float3 = throughput; var out_pdf: float = pdf;
    var out_state: uint = r_state; var out_val: float = r_val; var back: bool = false;
    if (r_val < p_gb) {
        let u1: Random = pcg(r_state); let u2: Random = pcg(u1.state);
        let s_dir: float3 = sheenDirection(float2(u1.value, u2.value), n_air);
        let base_t: float3 = select(throughput, onward_glass / max(glass_frac * p_reflect, LEAST_NORMAL), first && !refracts);
        out_t = base_t * sheenVelvetEval(s_dir, dir, normalize(s_dir + dir), n_air, velvet, sheen_roughness,
            s * select(exp(tm.y), tm.y, velvet), max(p_back, LEAST_NORMAL));
        out_dir = negate(s_dir); out_pdf = -LEAST_NORMAL; back = true;
        let ng: Random = pcg(u2.state); out_state = ng.state; out_val = ng.value;
    } else {
        out_pdf = pdf * (1.0f - p_gb);
        out_t = select(throughput * pass / max(1.0f - p_back, LEAST_NORMAL),
            (throughput - onward_glass * ((1.0f - pass) / max(p_reflect, LEAST_NORMAL))) / max(1.0f - p_gb, LEAST_NORMAL), first && !refracts);
    }
    return SheenExit(out_dir, out_t, out_pdf, out_state, out_val, back);
}

// SampleBSDF takes in incoming direction, surface normal, material and random state and returns an outgoing direction with throughput according to the BSDF for global illumination

[CudaDeviceExport] public func sampleBSDF(in_dir: float3, n: float3, HELD_MAT material: Material, eta_i: float, eta_o: float, facets: Facets, random_init: uint, screen_space: float2) -> SampleBSDF {
    var none: Toward = Toward(float3(0.0f), 0.0f, false, false, float3(0.0f));
    return sampleToward(in_dir, n, material, eta_i, eta_o, facets, random_init, none);
}

// sampleBSDF, and what it sends toward a light sample past the first bounce
[ForceInline] func sampleToward(in_dir: float3, n: float3, HELD_MAT material: Material, eta_i: float, eta_o: float, facets: Facets,
    random_init: uint, inout toward: Toward) -> SampleBSDF {
    if (isPortal(material)) {
        var out_dir: float3 = in_dir;
        if (dot(material.coat_normal, material.coat_normal) > 0.0f) out_dir = normalize(material.coat_normal);
        return SampleBSDF(out_dir, material.albedo, random_init, true, LOBE_REFRACT, 0.0f);
    }
    var random_state: uint = random_init;
    // Basic dot products
    let v: float3 = negate(in_dir);
    let n_dot_v: float = dot(n, v);
    let n_i: float3 = facing(n, v);
    let n_i_dot_v: float = abs(n_dot_v);
    // Material constants
    let alpha: float = material.roughness * material.roughness;
    // Sample using GGX importance sampling for potential refractive or reflective case
    let frame: AnisotropicFrame = anisotropicFrame(material, n);
    let sheen_profile: SheenProfile = sheenProfile(v, n_i, material);
    let ggx_n: float3 = facets.h;
    let behind: bool = sideBehind(n, v, material, eta_i, eta_o);
    // The lobes' weights of ggx_n
    let w: Weights = lobeWeightsOf<true, true>(in_dir, v, n_i, facets, ggx_n, frame, sheen_profile, material, eta_i, eta_o,
        behind);

    let random_p: Random = draw(random_state, NOISE_LOBE);
    random_state = random_p.state;
    // Sheen case
    if (random_p.value < w.p_sheen_velvet) {
        return sheenVelvetSample(v, n_i, n_i_dot_v, material, w, random_state);
    }
    // The base lobes over the rest
    let u: float = random_p.value - w.p_sheen_velvet;
    // Diffuse case
    if (u < w.p_diffuse) {
        return diffuseSampleOf(u, v, n_i, n_i_dot_v, n, material, w, random_state);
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
    if (w.p_reflect + w.p_refract == 0.0f) return SampleBSDF(in_dir, float3(0.0f), random_state, false, LOBE_REFLECT, 0.0f);
    // The VNDF's density of ggx_n, the refraction's and the reflection's
    let pdf_h: float = vndfPDF(v, ggx_n, n_i, n_i_dot_v, alpha, frame, w.v_dot_h);
    // Rough glass and stretched metals, whose light another facet may stop
    let refracts: bool = u - toon_share < w.p_diffuse + w.p_refract;
    if (bouncesOn(material, eta_i, eta_o) && (!refracts || eta_i != eta_o || thinBrushed(material))) {
        if (refracts && thinBrushed(material)) {
            let r_dir: float3 = normalize(reflect(in_dir, ggx_n));
            let height: float = facetHeight(random_init, maskingG1(v, n_i, 1.0f, alpha, frame), false);
            let leaves: float = leavingChance(height, r_dir, n_i, alpha, frame);
            let random_g: Random = pcg(stream(random_state, STREAM_FACETS));
            let base_pdf: float = w.p_refract * reflectedPDF(v, r_dir, n_i, alpha, frame);
            let base_w: float3 = refractBSDF(1.0f, material, w);
            if (random_g.value < leaves) {
                var w_out: float3 = base_w;
                if (thinLayered(material)) w_out *= metalUnder(v, r_dir, n_i, n, coldCopy(material));
                return SampleBSDF(thinMirror(r_dir, n_i), w_out, random_state, true, LOBE_REFRACT,
                    base_pdf * leaves);
            }
            var white: Material = coldCopy(material);
            white.albedo = float3(1.0f); white.specular_tint = float3(1.0f);
            var up_to: Toward = toward;
            if (up_to.density > 0.0f) up_to.l = thinMirror(up_to.l, n_i);
            var first_up: SampleBSDF = SampleBSDF(r_dir, base_w, random_state, false, LOBE_REFLECT, -base_pdf);
            let before: float3 = up_to.lit;
            var out_s: SampleBSDF = bounceOn<true>(first_up, height, random_g, n_i, alpha, frame, white, eta_i, eta_o, false, 0u, float2(0.0f), up_to);
            if (thinLayered(material)) {
                out_s.throughput *= metalUnder(v, out_s.unit_direction, n_i, n, coldCopy(material));
                if (up_to.density > 0.0f)
                    up_to.lit = before + (up_to.lit - before) * metalUnder(v, up_to.l, n_i, n, coldCopy(material));
            }
            out_s.unit_direction = thinMirror(out_s.unit_direction, n_i);
            out_s.refracted = true; out_s.lobe = LOBE_REFRACT;
            toward.lit = up_to.lit;
            return out_s;
        }
        var sampled: SampleBSDF;
        if (refracts) sampled = refractSample(ggx_n, n_i, alpha, frame, material, w, pdf_h, eta_i, eta_o, random_state);
        else sampled = reflectSample(in_dir, ggx_n, n_i, alpha, frame, w, pdf_h, random_state);
        var carried: float3;
        let leaves: float = glassLeaving(w, random_init, v, sampled.unit_direction, n_i, alpha, frame, refracts, carried);
        var random_g: Random = pcg(stream(random_state, STREAM_FACETS));
        let stopped: bool = random_g.value >= leaves;
        sampled.pdf *= leaves;
        // Stopped, it goes on as a stretched metal's or as glass's by their shares of onward, a round metal's part ends
        let share: float = rgb_to_greyscale(w.brushed) / max(rgb_to_greyscale(w.onward), LEAST_NORMAL);
        var metal: bool = !refracts && pcg(stream(random_state, STREAM_FACETS + 3u)).value < share;
        let onward: float3 = select((w.onward - w.brushed) / (1.0f - share), w.brushed / share, metal);
        sampled.throughput = select(select(w.F * carried, onward, stopped) / w.p_reflect, refractBSDF(1.0f, material, w),
            refracts);
        var sheen_back: bool = false;
        if (!stopped) {
            if (!refracts && metalLayered(material, w.gloss < 0.0f))
                sampled.throughput += w.brushed
                    * ((metalUnder(v, sampled.unit_direction, n_i, n, coldCopy(material)) - 1.0f) / w.p_reflect);
            // Exterior sheen over rough thick glass when leaving into air: exit or scatter back down into bounceOn
            if (sheen_profile.on && !isThin(material) && material.transmission > 0.0f && eta_i != eta_o && refracts == behind) {
                let n_air: float3 = select(n_i, negate(n_i), behind);
                let onward_glass: float3 = w.onward - w.brushed;
                let glass_frac: float = select(min(rgb_to_greyscale(onward_glass) / max(rgb_to_greyscale(w.F), LEAST_NORMAL), 1.0f), 1.0f, refracts);
                let r_s: Random = pcg(stream(random_state, STREAM_FACETS + 5u));
                let se: SheenExit = sheenGlassExit(sampled.unit_direction, sampled.throughput, sampled.pdf, n_air, sheen_profile.row.velvet, sheen_profile.row.j, float2(sheen_profile.row.t, sheen_profile.row.most), material.sheen, material.sheen_roughness, r_s.state, r_s.value, glass_frac, onward_glass, w.p_reflect, refracts, true);
                sampled.unit_direction = se.dir; sampled.throughput = se.throughput; sampled.pdf = se.pdf;
                if (se.back) { sampled.refracted = behind; random_g = Random(se.state, se.val); metal = false; sheen_back = true; }
            }
        }
        if (!stopped && !sheen_back) return sampled;
        var height: float = 1.0f;
        if (stopped) height = facetHeight(random_init, maskingG1(v, n_i, 1.0f, alpha, frame), refracts);
        if (metal) {
            // What layers pass of it where it leaves, and of what it sends the light sample
            let before: float3 = toward.lit;
            sampled = bounceOn<true>(sampled, height, random_g, n_i, alpha, frame, coldCopy(material), eta_i, eta_o, false, 0u, float2(0.0f), toward);
            if (metalLayered(material, w.gloss < 0.0f)) {
                sampled.throughput *= metalUnder(v, sampled.unit_direction, n_i, n, coldCopy(material));
                if (toward.density > 0.0f) toward.lit = before + (toward.lit - before) * metalUnder(v, toward.l, n_i, n, coldCopy(material));
            }
            return sampled;
        }
        return bounceOn<false>(sampled, height, random_g, n_i, alpha, frame, coldCopy(material), eta_i, eta_o, sheen_profile.row.velvet, sheen_profile.row.j, float2(sheen_profile.row.t, sheen_profile.row.most), toward);
    }
    // Refractive case
    if (u - toon_share < w.p_diffuse + w.p_refract) {
        if (thinRound(material)) {
            let pick_t: Random = pcg(stream(random_state, STREAM_FACETS + 4u));
            var dir: float3 = w.refracted;
            if (pick_t.value < thinCosShare(material.roughness, n_i_dot_v)) {
                let r1: Random = pcg(pick_t.state);
                let r2: Random = pcg(r1.state);
                let c: float3 = sampleCosWeightedHemisphere(r1.value, r2.value);
                dir = tangentToWorld(float3(c.x, -c.y, c.z), n_i);
            }
            let pdf: float = thinPDF(v, dir, n_i, alpha, frame, material, w);
            return SampleBSDF(dir, thinThroughput(v, dir, n_i, alpha, frame, material, w, pdf),
                random_state, true, LOBE_REFRACT, pdf);
        }
        var sampled: SampleBSDF = refractSample(ggx_n, n_i, alpha, frame, material, w, pdf_h, eta_i, eta_o, random_state);
        if (isThin(material)) sampled.pdf = thinPDF(v, sampled.unit_direction, n_i, alpha, frame, material, w);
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
        && ((eta_i != eta_o && !isThin(material)) || thinBrushed(material))) || brushedMetal(material));
}
// Whether anisotropicFrame stretches a metal's facets
[ForceInline] func brushedMetal(material: Material) -> bool {
    return anisotropyUsed() && material.metallic > 0.0f && material.anisotropy != 0.0f && material.roughness > 0.0f;
}

// The chance by which a light sample asks for rough glass's further bounces. Of a ray leaving at cosine mu a share of about
// Lambda = alpha^2 tan^2 / 4 is stopped by another facet: 64 times that of the mirrored and of the refracted way, 1 once they
// are frequent, so that one asked for weighs at most 1 / 64 of the light more in the variance. Of a stretched metal always
[CudaDeviceExport] public func bouncesAsked(material: Material, eta_i: float, eta_o: float, mu: float) -> float {
    if (brushedMetal(material) || (anisotropyUsed() && material.anisotropy != 0.0f)
        || (sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f && !isThin(material) && material.transmission > 0.0f)) return 1.0f;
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
    return microfacetD(h, n, alpha, frame) / max(facetArea(v, n, alpha, frame), LEAST_NORMAL)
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

// What a facet of glass, or METAL, mirrors or passes
[ForceInline] func facetFresnel<let METAL: bool>(material: Material, half: HalfTerms, passes: bool) -> float3 {
#ifdef FK_TOON
    if (METAL && filmUsed() && material.film > 0.1f) return metalFilm(material, half.v_dot_h);
#endif
    if (METAL) return metalFresnelOf(material.albedo, material.specular_tint, half.v_dot_h);
    return select(half.F_dielectric, 1.0f - half.F_dielectric, passes);
}

// A ray off a facet of rough glass, or METAL, that another one stops from height by the number stopped, bounced on until it
// leaves.
// Its pdf is minus the last bounce's density, for its weight against a light sample alone: BSDF() holds the first bounce
[noinline] func bounceOn<let METAL: bool>(first: SampleBSDF, start: float, stopped: Random, n_i: float3, alpha: float,
    frame: AnisotropicFrame, material: Material, eta_i: float, eta_o: float, sheen_velvet: bool, sheen_j: uint, sheen_tm: float2, inout toward: Toward) -> SampleBSDF {
    let r: float = glossR(material, eta_i, eta_o);
    let eta_level: float = (1.0f + r) / (1.0f - r);
    let behind: bool = eta_o == 1.0f && eta_i != 1.0f;
    let sheened: bool = !METAL && sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f && !isThin(material);
    var ray: SampleBSDF = first;
    var height: float = start;
    var random_g: Random = stopped;
    for (var bounce: uint = 0u; bounce < 128u; bounce++) {
        let n: float3 = select(n_i, negate(n_i), ray.refracted);
        let eta_a: float = select(eta_i, eta_o, ray.refracted);
        let eta_b: float = select(eta_o, eta_i, ray.refracted);
        let v: float3 = negate(ray.unit_direction);
        let in_air: bool = ray.refracted == behind;
        // Up from height it leaves or, as down, meets the next facet
        let chance: float = leavingChance(height, ray.unit_direction, n, alpha, frame);
        if (bounce > 0u && random_g.value < chance) {
            ray.pdf = min(ray.pdf * chance, -LEAST_NORMAL);
            if (sheened && in_air) {
                let r_s: Random = pcg(random_g.state);
                let se: SheenExit = sheenGlassExit(ray.unit_direction, ray.throughput, ray.pdf, n, sheen_velvet, sheen_j, sheen_tm, material.sheen, material.sheen_roughness, r_s.state, r_s.value, 1.0f, float3(0.0f), 1.0f, true, false);
                ray.unit_direction = se.dir; ray.throughput = se.throughput; ray.pdf = se.pdf;
                if (se.back) { height = 1.0f; random_g = Random(se.state, se.val); continue; }
                ray.pdf = min(ray.pdf, -LEAST_NORMAL);
            }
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
                var exit_atten: float4 = float4(1.0f);
                if (sheened && (in_air != beyond)) exit_atten = sheenExitAtten(dot(select(n, negate(n), beyond), toward.l), sheen_velvet, sheen_j, sheen_tm, material.sheen);
                let ratio: float = select(0.0f, pdf * exit_atten.w * select(rgb_to_greyscale(F), 1.0f, METAL) / toward.density, toward.competing);
                toward.lit += ray.throughput * F * select(float3(1.0f), sqrt(material.albedo), beyond) * exit_atten.xyz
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
        let F: float = select(rgb_to_greyscale(half.F_dielectric), 1.0f, METAL);
        let passes: bool = random_f.value >= F;
        if (!METAL && passes && all(half.refracted == float3(0.0f))) break;
        let pick_f: float = select(F, 1.0f - F, passes);
        ray.throughput *= select(float3(1.0f), sqrt(material.albedo), passes) * facetFresnel<METAL>(material, half, passes)
            / pick_f;
        ray.unit_direction = select(normalize(reflect(ray.unit_direction, h)), half.refracted, passes);
        ray.pdf = -pick_f * facetPDF(v, h, ray.unit_direction, n, alpha, frame, eta_a, eta_b);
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
    let frame: AnisotropicFrame = anisotropicFrame(material, n);
    var state: uint = random_state;
    var facets: Facets = facetsAt(in_dir, n_i, sampleHalfVector(v, n_i, material.roughness * material.roughness,
        frame, state, NOISE_HALF_1), material);
    // The gloss between material.ior and 1, as vertexEta's; a metal whole has none
    let whole: bool = material.metallic >= 1.0f;
    if (sheenUsed() && rgb_to_greyscale(material.sheen) > 0.0f && (whole || material.transmission < 1.0f)) {
        let ior: float = wavelengthIor(material, wavelength);
        let gr: float = glossR(material, 1.0f, ior);
        facets.mean = layersMean(select(select(gr, 1.0f + ior, ior < 1.0f), 0.0f, whole), frame.alphas,
            coldCopy(material));
    }
    return facets;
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
    if (!(dispersion > 0.0f) || wavelength >= 1.0f) return max(ior, BIAS);
    let b: float = (ior - 1.0f) * dispersion / (1.0f / (LINE_F * LINE_F) - 1.0f / (LINE_C * LINE_C));
    let n: float = ior + b * (1.0f / (wavelength * wavelength) - 1.0f / (LINE_D * LINE_D));
    // Cauchy's curve falls below 1, and below 0, at Abbe numbers under 0.66; keep each side of 1 in its positive domain
    return select(clamp(n, BIAS, 1.0f), max(n, 1.0f), ior >= 1.0f);
}

// Base offset and fraction into a 3-channel spectral table over [WAVELENGTH_LEAST, +80 steps]
[ForceInline] func spectralIndex(wavelength: float, out t: float) -> uint {
    let x: float = clamp((wavelength - WAVELENGTH_LEAST) / WAVELENGTH_STEP, 0.0f, 80.0f);
    let i: uint = min(uint(x), 79u);
    t = x - float(i);
    return 3u * i;
}

// w(λ), linear between the nodes
[CudaDeviceExport] public func wavelengthWeights(wavelength: float) -> float3 {
    var t: float;
    let k: uint = spectralIndex(wavelength, t);
    return mix(float3(WAVELENGTH_WEIGHTS[k], WAVELENGTH_WEIGHTS[k + 1u], WAVELENGTH_WEIGHTS[k + 2u]),
        float3(WAVELENGTH_WEIGHTS[k + 3u], WAVELENGTH_WEIGHTS[k + 4u], WAVELENGTH_WEIGHTS[k + 5u]), t);
}

// u in bin i, CDF_i <= u < CDF_i+1: λ = λ_i + Δ (u - CDF_i) / (CDF_i+1 - CDF_i), p(λ) = (CDF_i+1 - CDF_i) / Δ
// => (λ, p(λ))
[CudaDeviceExport] public func sampleWavelength(u: float) -> float2 {
    var low: uint = 0u;
    var high: uint = 79u;
    while (low < high) {
        let middle: uint = (low + high + 1u) / 2u;
        if (WAVELENGTH_CDF[middle] <= u) low = middle; else high = middle - 1u;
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
    var t: float;
    let k: uint = spectralIndex(frac(wavelength), t);
    return dot(rgb, mix(float3(SPECTRAL_PRIMARIES[k], SPECTRAL_PRIMARIES[k + 1u], SPECTRAL_PRIMARIES[k + 2u]),
        float3(SPECTRAL_PRIMARIES[k + 3u], SPECTRAL_PRIMARIES[k + 4u], SPECTRAL_PRIMARIES[k + 5u]), t));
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
    if (wavelength > 0.0f) return weight * upsample(f, wavelength);
    return f;
}

// Decide between next event estimation and emission on the next hit, as the path tracer does
[CudaDeviceExport] public func neeDecision(material: Material, n_dot_v: float, eta_i: float, eta_o: float) -> bool {
    if (isPortal(material)) return false;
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
[ForceInline] func hairDiff<S: IScene>(scene: S, record: float4[3], image: uint, x: float, y: float) -> float4 {
    return hairSums(scene, record, image, x + 1.5f, y) - hairSums(scene, record, image, x + 0.5f, y);
}
[ForceInline] func hairWidth(record: float4[3], p: uint) -> float {
    return record[0].x * select(1.0f, record[0].y, p == 0u) * HAIR_WIDTHS[p];
}
[ForceInline] func hairInAngle(record: float4[3], o: float) -> float {
    return PI * (0.5f - o / max(record[1].x - 1.0f, 1.0f));
}
[ForceInline] func hairColY(o: float, channel: float) -> float { return o * 16.0f + saturate(channel) * 15.0f + 0.5f; }
[ForceInline] func hairSliceS(in_dir: float3, t: float3, no: float) -> float {
    return clamp((asin(clamp(- dot(in_dir, t), -1.0f, 1.0f)) / PI + 0.5f) * (no - 1.0f), 0.0f, no - 1.0f);
}
[ForceInline] func hairPoleSpan<S: IScene>(scene: S, record: float4[3], p: uint, o: float, in_angle: float,
    out w: float, out a: float, out pole: float2) -> float2 {
    w = hairWidth(record, p); a = asinh(PI / w);
    pole = hairPoles(record, p, w, a, in_angle);
    let low: float = hairSums(scene, record, 0u, pole.x + 0.5f, o + 0.5f)[p];
    return float2(low, hairSums(scene, record, 0u, pole.y + 0.5f, o + 0.5f)[p] - low);
}
// Baked hair at slice o in that slice's own pole coordinates: per lobe its weight times the binned row and column
// densities, normalized over the slice's pole span so f and density share exact support; lobe R tinted by Specular Tint
func hairSlice<S: IScene>(scene: S, record: float4[3], o: float, out_angle: float, x: float, u: float3, tint: float3)
    -> float4 {
    let nt: float = record[1].y; let np: float = record[1].z;
    let in_angle: float = hairInAngle(record, o);
    let c: float = min(floor(x), np - 1.0f);
    var n: float4[3]; var total: float4 = float4(0.0f);
    for (var k: uint = 0u; k < 3u; k++) {
        let level: float = hairColY(o, u[k]);
        n[k] = hairDiff(scene, record, 1u, c, level);
        total = total + hairSums(scene, record, 1u, np + 0.5f, level);
    }
    var all: float4 = float4(0.0f); var m_lobe: float4 = float4(0.0f);
    for (var p: uint = 0u; p < 4u; p++) {
        var w: float; var a: float; var pole: float2;
        let span: float = hairPoleSpan(scene, record, p, o, in_angle, w, a, pole).y;
        if (span > 1e-30f) {
            all[p] = record[2][p];
            let y: float = clamp((asinh((out_angle - in_angle - HAIR_TILTS[p] * record[0].z) / w) / a + 1.0f) * 0.5f * nt, pole.x, pole.y);
            let r: float = clamp(floor(y), floor(pole.x), min(max(ceil(pole.y) - 1.0f, floor(pole.x)), nt - 1.0f));
            let dm: float = hairDiff(scene, record, 0u, r, o + 0.5f)[p];
            m_lobe[p] = record[2][p] * (dm / span) / (w * cosh((2.0f * y / nt - 1.0f) * a) * a * 2.0f / nt) * np / (2.0f * PI);
        }
    }
    let norm: float = max(dot(all, total), 1e-30f);
    var f: float3 = float3(0.0f); var density: float = 0.0f;
    for (var p: uint = 0u; p < 4u; p++) {
        f = f + m_lobe[p] * float3(n[0][p], n[1][p], n[2][p]) * select(float3(1.0f), tint, p == 0u);
        density += m_lobe[p] * (n[0][p] + n[1][p] + n[2][p]) / norm;
    }
    return float4(f, density);
}
// f cos toward out_dir and its density, blended between the slices about the viewer's angle
func connectBakedHair<S: IScene>(scene: S, hair: float3, albedo: float3, tint: float3, in_dir: float3,
    out_dir: float3) -> SampleBSDF {
    let t: float3 = normalize(hair); let record: float4[3] = hairLevel(scene, hair);
    // Its slices even in the viewer's angle from pole to pole
    let s: float = hairSliceS(in_dir, t, record[1].x); let o: float = min(floor(s), record[1].x - 2.0f);
    let out_angle: float = asin(clamp(dot(out_dir, t), -1.0f, 1.0f));
    let x: float = hairColumn(in_dir, t, out_dir, uint(record[1].z));
    let cosine: float = max(length(cross(out_dir, t)), BIAS); // cos theta, off 0 along the fiber by BIAS
    let blend: float = s - o;
    let fd: float4 = hairSlice(scene, record, o, out_angle, x, albedo, tint) * (1.0f - blend)
        + hairSlice(scene, record, o + 1.0f, out_angle, x, albedo, tint) * blend;
    return SampleBSDF(out_dir, select(float3(0.0f), fd.xyz / fd.w, fd.w > 0.0f), 0u, false, select(LOBE_REFRACT,
        LOBE_REFLECT, dot(out_dir, - in_dir) > dot(out_dir, t) * dot(- in_dir, t)), fd.w / cosine);
}
// Direction sampled by slice, lobe, row and column, each in the chosen slice's own pole coordinates
func sampleBakedHair<S: IScene>(scene: S, hair: float3, albedo: float3, tint: float3, in_dir: float3,
    state: uint) -> SampleBSDF {
    let t: float3 = normalize(hair); let record: float4[3] = hairLevel(scene, hair);
    let nt: float = record[1].y; let np: float = record[1].z;
    let s: float = hairSliceS(in_dir, t, record[1].x); let base: float = min(floor(s), record[1].x - 2.0f);
    var r: Random = pcg(state);
    let o: float = base + float(r.value < s - base);
    let in_angle: float = hairInAngle(record, o);
    var poles: float2[4]; var row_low: float4; var row_span: float4; var all: float4;
    for (var i: uint = 0u; i < 4u; i++) {
        var wi: float; var ai: float;
        let ls: float2 = hairPoleSpan(scene, record, i, o, in_angle, wi, ai, poles[i]);
        row_low[i] = ls.x; row_span[i] = max(ls.y, 0.0f);
        all[i] = select(0.0f, record[2][i], row_span[i] > 1e-30f);
    }
    var n: float4[3]; var mass: float4 = float4(0.0f);
    for (var k: uint = 0u; k < 3u; k++) {
        n[k] = all * hairSums(scene, record, 1u, np + 0.5f, hairColY(o, albedo[k]));
        mass = mass + n[k];
    }
    let total_mass: float = dot(mass, float4(1.0f));
    if (!(total_mass > 0.0f)) return SampleBSDF(float3(0.0f), float3(0.0f), r.state, false, LOBE_REFLECT, 0.0f);
    r = pcg(r.state); var q: float = r.value * total_mass; var p: uint = 0u; var k: uint = 0u;
    for (; p < 3u && q >= mass[p]; p++) q -= mass[p];
    r = pcg(r.state);
    for (q = r.value * mass[p]; k < 2u && q >= n[k][p]; k++) q -= n[k][p];
    // Its row between the slice's poles, by the sums' linear inverse there: no draw crosses a pole
    r = pcg(r.state);
    let row_q: float = row_low[p] + r.value * row_span[p];
    let row: uint = hairSearch(scene, record, 0u, o + 0.5f, p, row_q, uint(nt));
    let s0: float = hairSums(scene, record, 0u, float(row) + 0.5f, o + 0.5f)[p];
    let y: float = clamp(float(row) + (row_q - s0) / max(hairSums(scene, record, 0u, float(row) + 1.5f, o + 0.5f)[p] - s0, 1e-30f), poles[p].x, poles[p].y);
    r = pcg(pcg(r.state).state);
    var x: float = float(hairSearch(scene, record, 1u, hairColY(o, albedo[k]), p, r.value * n[k][p] / max(all[p], 1e-30f), uint(np)));
    r = pcg(r.state); x += r.value;
    let v_loc: float3 = worldToTangent(in_dir, t); let width: float = hairWidth(record, p);
    let theta: float = clamp(in_angle + HAIR_TILTS[p] * record[0].z + width * sinh((y * 2.0f / nt - 1.0f) * asinh(PI / width)), -0.5f * PI, 0.5f * PI);
    let phi: float = x * 2.0f * PI / np - PI + atan2(- v_loc.z, LEAST_NORMAL - v_loc.x);
    var sampled: SampleBSDF = connectBakedHair(scene, hair, albedo, tint, in_dir, tangentToWorld(float3(cos(theta) * cos(phi), sin(theta), cos(theta) * sin(phi)), t));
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
// A coat's covered share is walked across its own crossings (coatOn), not passed straight: only 1 - coat passes
// The sheen and the toon over it take lobeWeights' scale off it, as off the refraction the walk passes straight:
// through *= 1 - sheen * min(albedo(v), 1), v = -toward; through *= 1 - min(|w|, 1)
[CudaDeviceExport] public func occluderTransmittance(toward: float3, n: float3, material: Material, coverage: float) -> float3 {
    var through: float3 = float3(0.0f);
    if (material.ior == 1.0f) {
        let v: float3 = negate(toward);
        let n_i: float3 = facing(n, v);
        let row: SheenRow = sheenRow(material);
        through = straightThrough(material);
        if (row.on) through *= sheenPass(max(dot(n_i, v), 0.0f), row, material);
#ifdef FK_TOON
        if (isToon(material)) through *= 1.0f - min(abs(material.toon.x), 1.0f);
#endif
        if (coatUsed() && material.coat > 0.0f) {
            through *= max(1.0f - material.coat, 0.0f);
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
// Bit 31 of a closure count marks that the caller negated smooth_n, so closures flip anisotropic_rotation to match
static const uint CLOSURE_FLIP = 0x80000000u;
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
    case cuda: case glsl: __intrinsic_asm "fkClosureMaterial($0, $1)";
    case wgsl: __intrinsic_asm "Material()";
#ifdef FK_NOISE_LINKED
    case spirv: return fkClosureMaterial(offset, k);
#endif
    }
}
public func closureWeight(offset: uint, k: uint) -> float {
    __target_switch {
    case cpp: case cuda: case glsl: __intrinsic_asm "fkClosureWeight($0, $1)";
    case wgsl: return 0.0f;
#ifdef FK_NOISE_LINKED
    case spirv: return fkClosureWeight(offset, k);
#endif
    }
}
[ForceInline] func closureTotal(offset: uint, count: uint) -> float {
    var total: float = 0.0f;
    for (var k: uint = 0u; k < count; k++) total += closureWeight(offset, k);
    return total;
}

[ForceInline] func closureAt(offset: uint, k: uint, flipped: bool) -> Material {
    var m: Material = closureMaterial(offset, k);
    if (flipped) m.anisotropic_rotation = - m.anisotropic_rotation;
    return m;
}

// Every closure's BSDF toward out_dir, weighted, as Cycles evaluates its closures at a light sample, and the density
// MIS weighs sampleClosures' directions by, the same toward a light and toward a sampled direction: each closure's
// lobes as BSDF weighs them by the microfacets sampleBSDF draws for it from random_state, as a material's light sample
// weighs its own, so a light sample's terms match what sampling the closure reaches
// => f = sum_k w_k sum_i throughput_ki PDF_ki, density = sum_k w_k / W sum_i PDF_ki, W = sum_k w_k
[ForceInline] func clearGlass(HELD_MAT m: Material, refracted: bool, clear_r: float) -> bool {
    return clear_r >= 0.0f && refracted && m.transmission > 0.0f && m.roughness <= clear_r;
}
// rough: whether any one's facets bounce on (bouncesOn)
[ForceInline] func closuresLobes<let TERMS: bool = true>(in_dir: float3, out_dir: float3, n: float3, offset: uint, count: uint,
    wavelength: float, refracted: bool, random_state: uint, out terms: float3[6], out pdfs: float[6],
    out density: float, out rough: bool, clear_r: float = -1.0f) {
    let flipped: bool = (count & CLOSURE_FLIP) != 0u;
    let n_count: uint = count & ~CLOSURE_FLIP;
    terms = {};
    pdfs = {};
    density = 0.0f;
    rough = false;
    let total: float = closureTotal(offset, n_count);
    if (!(total > 0.0f)) return;
    let v: float3 = negate(in_dir);
    let n_dot_v: float = dot(n, v);
    let n_i: float3 = facing(n, v);
    for (var k: uint = 0u; k < n_count; k++) {
        let material: Material = closureAt(offset, k, flipped);
        if (coatCovers(material, random_state)) continue;
        let eta: float2 = wavelengthEta(material, n_dot_v, wavelength); // Its own IOR's
        float3 throughputs[6];
        float lp[6];
        BSDF(in_dir, out_dir, n, material, eta.x, eta.y, refracted,
            pathFacets(in_dir, n, material, random_state, wavelength), random_state, throughputs, lp);
        let clear_hit: bool = clearGlass(material, refracted, clear_r);
        if (clear_hit) throughputs[1] = float3(0.0f);
        if (TERMS && !clear_hit && bouncesOn(material, eta.x, eta.y)) rough = true;
        let weight: float = closureWeight(offset, k);
        // The facet drawn made a mirrored ray's direction and has nothing to do with a light sample's: a round metal's
        // diffuse and rebound lobe counts by the view alone, so that both weigh alike for any Metallic above 0
        let round_metal: bool = mixedMetalUsed() && material.metallic > 0.0f && !brushedMetal(material)
            && material.roughness > 0.0f;
        if (round_metal) {
            let share: float = select(0.0f, translucentShare(material), translucencyUsed());
            let cos_l: float = max(select(dot(n_i, out_dir), - dot(n_i, out_dir), refracted), 0.0f);
            let even: float = select((1.0f - material.metallic) * (1.0f - material.transmission) * (1.0f - share)
                + material.metallic * metalShare(material.roughness, abs(n_dot_v)) * METAL_SCALE.y * material.roughness,
                (1.0f - material.metallic) * (1.0f - material.transmission) * share, refracted);
            density += weight / total * cos_l * INV_PI * even;
        }
        [ForceUnroll] for (var i: uint = 0u; i < 6u; i++) {
            if (lp[i] > 0.0f) {
                // As metalGlossy; by fixed indices, which leave the arrays in registers
                let glossy: bool = (i == 0u && diffuseLobe(material) == LOBE_METAL)
                    || (i == 4u && toonLobe(material) == LOBE_TOON_GLOSSY);
                if (TERMS) { if (glossy) terms[2] += weight * throughputs[i] * lp[i]; else terms[i] += weight * throughputs[i] * lp[i]; }
                let p: float = weight / total * lp[i];
                if (TERMS && !(clear_hit && i == 1u)) { if (glossy) pdfs[2] += p; else pdfs[i] += p; }
                if (!(round_metal && i == 0u)) density += p;
            }
        }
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
        if (!(u >= w)) break;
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
    let flipped: bool = (count & CLOSURE_FLIP) != 0u;
    let n_count: uint = count & ~CLOSURE_FLIP;
    var picked: ClosurePick = {};
    picked.total = closureTotal(offset, n_count);
    if (!(picked.total > 0.0f)) return picked;
    let pick: uint = closurePicked(offset, n_count, random_state, picked.total);
#ifdef FK_BDPT
    picked.index = pick;
#endif
    picked.material = closureAt(offset, pick, flipped);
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
