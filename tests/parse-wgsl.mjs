// Each generated WGSL file through Dawn's compiler: any error but a name its consumer declares fails, and so does a function
// returning a value whose last statement is a loop, which naga, Firefox's compiler, refuses without a return after it
import { readFileSync } from "node:fs";
import { create, globals } from "webgpu";

Object.assign(globalThis, globals);
// Kept referenced: the device is torn down with the GPU object
const gpu = create([]);
const device = await (await gpu.requestAdapter()).requestDevice();
let failed = 0;
for (const file of process.argv.slice(2)) {
  const code = readFileSync(file, "utf8"), info = await device.createShaderModule({ code }).getCompilationInfo();
  const errors = info.messages.filter((m) => m.type === "error" && !/unresolved/.test(m.message));
  for (const m of errors) console.log(`${file}:${m.lineNum}:${m.linePos}: ${m.message}`);
  const endless = [...code.matchAll(/^fn (\w+)\(.*->.*\n\{\n([^]*?)^\}/gm)]
    .filter(([, , body]) => body.match(/^ {4}[^\s{}].*$/gm)?.at(-1) === "    loop");
  for (const [, name] of endless) console.log(`${file}: ${name} ends in a loop without a return`);
  failed += errors.length + endless.length > 0;
  console.log(`${file}: ${errors.length + endless.length > 0 ? "FAILED" : "parses"}`);
}
process.exit(failed > 0 ? 1 : 0);
