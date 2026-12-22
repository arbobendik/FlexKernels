#version 300 es
// glsl-restir's path tracer as a consumer assembles it: its switches, its own Ray and Light, the walk's structs, the
// hooks they type, its functions, then the entry point; the hooks stubs only, compiled, never run
precision highp float;
precision highp int;
const bool SHEEN = true, VELVET = true, ANISOTROPY = true, TRANSLUCENT = true;
struct Ray { vec3 origin; vec3 unit_direction; };
struct Light { vec3 position; float is_area_light; vec3 color; float intensity; float variance; };
#include "types.glsl"
uniform struct {
    uvec2 render_size; uint frame; uint samples; uint max_bounces; uvec2 environment_map_size;
} uniforms_uint;
uniform struct { vec3 ambient; } uniforms_float;
out vec4 color;
uint fkBlueNoise(uint x, uint y, uint t) { return 0xFFFFFFFFu; }
uint fkBlueNoiseSize() { return 512u; }
Hit traverseInstanceBVH(Ray ray, bool consider_point_lights, float max_len, Hit left) { Hit h; return h; }
vec3 shadowTransmittance(Ray ray, float l) { return vec3(1.0); }
Surface surfaceAt(Hit hit, vec3 origin, uint init_random_state) { Surface s; return s; }
vec3 hitPosition(Hit hit) { return vec3(0.0); }
mat3 worldTriangle(uint instance_index, uint triangle_index) { return mat3(1.0); }
LightBounds lightBounds(uint n) { LightBounds b; return b; }
uvec4 access_light_tree(uint index) { return uvec4(0u); }
uint lightSlot(Hit hit) { return 0u; }
Light light(uint index) { Light l; return l; }
uint triangleOffset(uint instance_index) { return 0u; }
vec3 calculatePointLightContrib(uint index) { return vec3(0.0); }
vec3 lightEmission(uint light, vec2 uv, bool back) { return vec3(0.0); }
vec3 env_map_sample(vec3 dir) { return vec3(0.0); }
vec4 environmentCdf(uvec2 cell) { return vec4(0.0); }
uvec2 environmentCdfSize() { return uvec2(1u); }
bool currentDomain(ivec2 p, out Domain dom) { return false; }
vec3 missed(ivec2 p, Domain dom, float scale) { return vec3(0.0); }
void addColor(ivec2 p, vec4 c) { color = c; }
#include "pathtracer.glsl"
void main() { pt_initial_hook(uvec3(uvec2(gl_FragCoord.xy), 0u)); }
