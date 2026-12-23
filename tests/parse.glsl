#version 300 es
// What FlexLight declares before the kernels, whose GLSL follows this file
precision highp float;
precision highp int;
const bool TRANSLUCENT = true, SHEEN = true, VELVET = true, ANISOTROPY = true, COAT = true, DISPERSION = true;
uint fkBlueNoise(uint x, uint y, uint t) { return 4294967295u; }
uint fkBlueNoiseSize() { return 512u; }
out vec4 color;
void main() { color = vec4(1.0); }
