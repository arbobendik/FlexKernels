// Every hook of the scene as a test finds it that says nothing else, from the prototypes in the generated kernels given and
// hooks.h: 0, but a key none and what any scene needs true. build/%/hooks.o holds them weak: a test's own go before them
import { readFileSync } from "node:fs";
const NONE = ["outsideAlone", "outsideFills", "takeItem"];
const TRUE = ["MediaUsed", "CameraMediaUsed", "ShadowFirst", "ReservoirsKept", "RoughGlassUsed", "FogSkyUsed", "LampWidth", "NarrowUsed"];
console.log('#include "pathtracer.cpp"');
for (const [, result, call, name] of readFileSync(process.argv[2], "utf8").matchAll(/^(\S.*?) +(HookScene_(\w+)_0\(.*\));$/gm))
  console.log(`${result} ${call} { ${result === "void" ? "" : `return ${NONE.includes(name) ? "0xFFFFFFFFu" : "{}"};`} }`);
for (const [, name, given] of readFileSync("tests/hooks.h", "utf8").matchAll(/fcpt(\w+)\((.*?)\)/g))
  console.log(`${name === "LampWidth" ? "float" : "bool"} fcpt${name}(${given}) { return ${TRUE.includes(name)}; }`);
