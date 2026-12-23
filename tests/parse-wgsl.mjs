// Each generated WGSL file through Dawn's compiler over its consumer's declarations, without which Dawn stops at the names
// it misses and checks no type: any error fails, and so does a function returning a value whose last statement is a loop,
// which naga, Firefox's compiler, refuses without a return after it
import { readFileSync } from "node:fs";
import { create, globals } from "webgpu";

Object.assign(globalThis, globals);
// Kept referenced: the device is torn down with the GPU object
const gpu = create([]);
const device = await (await gpu.requestAdapter()).requestDevice();
// What FlexLight declares: every name and type its hooks hand over
const CONSUMER = /* wgsl */ `
struct Ray { origin: vec3<f32>, unit_direction: vec3<f32> }
struct Light { position: vec3<f32>, is_area_light: f32, color: vec3<f32>, intensity: f32, variance: f32 }
struct UniformFloat { ambient: vec3<f32> }
struct UniformUint { render_size: vec2<u32>, samples: u32, max_bounces: u32, environment_map_size: vec2<u32>, frame: u32,
    restir_decorrelation: u32, restir_neighbours: u32 }
struct ShiftQueue { dispatch: array<u32, 3>, counts: array<atomic<u32>, 40>, cursors: array<atomic<u32>, 40>,
    jobs: array<u32> }
override TRANSLUCENT: bool = false; override SHEEN: bool = false; override ANISOTROPY: bool = false;
override COAT: bool = false; override DISPERSION: bool = false; override RESTIR_USED: bool = true;
const TRIANGLE_SIZE = 6u; const INSTANCE_UINT_SIZE = 9u;
@group(0) @binding(0) var reservoir_initial: texture_2d_array<u32>;
@group(0) @binding(1) var reservoir_temp: texture_2d_array<u32>;
@group(0) @binding(2) var reservoir_prev: texture_2d_array<u32>;
@group(0) @binding(3) var reservoir_prev_out: texture_storage_2d_array<rgba32uint, write>;
@group(0) @binding(4) var shift_data: texture_2d_array<u32>;
@group(0) @binding(5) var shift_data_out: texture_storage_2d_array<rgba32uint, write>;
@group(0) @binding(6) var temporal_shifts: texture_2d_array<u32>;
@group(0) @binding(7) var temporal_shifts_out: texture_storage_2d_array<rgba32uint, write>;
@group(0) @binding(8) var duplication: texture_2d_array<u32>;
@group(0) @binding(9) var duplication_out: texture_storage_2d_array<rgba32uint, write>;
@group(0) @binding(10) var pairing: texture_2d_array<i32>;
@group(0) @binding(11) var environment_cdf: texture_2d<f32>;
@group(0) @binding(12) var<storage, read_write> shift_queue: ShiftQueue;
@group(0) @binding(13) var<storage, read> queued_shifts: array<u32>;
@group(0) @binding(14) var<storage, read> lights: array<Light>;
@group(0) @binding(15) var<storage, read> instance_uint: array<u32>;
@group(0) @binding(16) var<uniform> uniforms_float: UniformFloat;
@group(0) @binding(17) var<uniform> uniforms_uint: UniformUint;
fn traverseInstanceBVH(ray: Ray, consider_point_lights: bool, max_len: f32, skip: Hit) -> Hit { return skip; }
fn shadowTransmittance(ray: Ray, l: f32) -> vec3<f32> { return ray.origin * l; }
fn access_light_tree(index: u32) -> vec4<u32> { return vec4<u32>(index); }
fn lightBounds(n: u32) -> LightBounds { var bounds: LightBounds; return bounds; }
fn worldTriangle(instance_index: u32, triangle_index: u32) -> mat3x3<f32> { return mat3x3<f32>(); }
fn lightSlot(hit: Hit) -> u32 { return hit.triangle_index; }
fn lightEmission(light: u32, uv: vec2<f32>, back: bool) -> vec3<f32> { return vec3<f32>(uv, f32(light)); }
fn calculatePointLightContrib(point_light_index: u32) -> vec3<f32> { return lights[point_light_index].color; }
fn surfaceAt(hit: Hit, origin: vec3<f32>, random_state: u32) -> Surface { var surface: Surface; return surface; }
fn env_map_sample(dir: vec3<f32>) -> vec3<f32> { return dir; }
fn hitPosition(hit: Hit) -> vec3<f32> { return vec3<f32>(hit.uv, hit.distance); }
fn loadReservoir(source: texture_2d_array<u32>, p: vec2<i32>) -> Reservoir { var r: Reservoir; return r; }
fn storeReservoirInitial(p: vec2<i32>, r: Reservoir, x1: Hit) {}
fn storeReservoirTemporal(p: vec2<i32>, r: Reservoir, x1: Hit) {}
fn storeReservoirPrevious(p: vec2<i32>, r: Reservoir, x1: Hit) {}
fn storedDomain(source: texture_2d_array<u32>, p: vec2<i32>, dom: ptr<function, Domain>) -> bool { return p.x > 0; }
fn currentDomain(p: vec2<i32>, dom: ptr<function, Domain>) -> bool { return p.x > 0; }
fn previousDomain(q: vec2<i32>) -> Domain { var dom: Domain; return dom; }
fn pixelOf(position: vec3<f32>, previous: bool) -> vec2<f32> { return position.xy; }
fn missed(p: vec2<i32>, dom: Domain, scale: f32) -> vec3<f32> { return dom.x1 * scale; }
fn addColor(p: vec2<i32>, color: vec4<f32>) {}
`;
const NOISE = "fn fkBlueNoise(x: u32, y: u32, t: u32) -> u32 { return x; } fn fkBlueNoiseSize() -> u32 { return 512u; }\n";
let failed = 0;
for (const file of process.argv.slice(2)) {
  const kernels = readFileSync(file, "utf8"), code = kernels + NOISE + (/^struct Hit\b/m.test(kernels) ? CONSUMER : "");
  const info = await device.createShaderModule({ code }).getCompilationInfo();
  const errors = info.messages.filter((m) => m.type === "error");
  for (const m of errors) console.log(`${file}:${m.lineNum}:${m.linePos}: ${m.message}`);
  const endless = [...code.matchAll(/^fn (\w+)\(.*->.*\n\{\n([^]*?)^\}/gm)]
    .filter(([, , body]) => body.match(/^ {4}[^\s{}].*$/gm)?.at(-1) === "    loop");
  for (const [, name] of endless) console.log(`${file}: ${name} ends in a loop without a return`);
  failed += errors.length + endless.length > 0;
  console.log(`${file}: ${errors.length + endless.length > 0 ? "FAILED" : "parses"}`);
}
process.exit(failed > 0 ? 1 : 0);
