// util.types tells built-in objects apart, also when they come from another module.
import { types } from "node:util";
import typesModule from "node:util/types";

console.log(types === typesModule);
function argumentsObject() {
  return arguments;
}
const checks = [
  ["isPromise", Promise.resolve()],
  ["isRegExp", /a/],
  ["isDate", new Date(0)],
  ["isMap", new Map()],
  ["isSet", new Set()],
  ["isWeakMap", new WeakMap()],
  ["isMapIterator", new Map().keys()],
  ["isSetIterator", new Set().values()],
  ["isAsyncFunction", async () => {}],
  ["isGeneratorFunction", function* () {}],
  ["isGeneratorObject", (function* () {})()],
  ["isUint8Array", new Uint8Array(2)],
  ["isTypedArray", new Float64Array(2)],
  ["isTypedArray", new DataView(new ArrayBuffer(1))],
  ["isDataView", new DataView(new ArrayBuffer(1))],
  ["isArrayBuffer", new ArrayBuffer(1)],
  ["isSharedArrayBuffer", new SharedArrayBuffer(1)],
  ["isAnyArrayBuffer", new SharedArrayBuffer(1)],
  ["isArrayBufferView", new Int8Array(1)],
  ["isBoxedPrimitive", Object(1n)],
  ["isNumberObject", 1],
  ["isStringObject", new String("s")],
  ["isSymbolObject", Object(Symbol("s"))],
  ["isProxy", new Proxy({}, {})],
  ["isArgumentsObject", argumentsObject()],
  ["isArgumentsObject", [1]],
];
for (const [name, value] of checks) console.log(name, types[name](value));
console.log(types.isModuleNamespaceObject(await import("node:util")), types.isModuleNamespaceObject({}));
