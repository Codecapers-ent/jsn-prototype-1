// A require or getBuiltinModule of a name the program works out as it runs loads any built-in
// module, as in node: jsn compiles every built-in module into a program that does this.
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const names = ["fs", "node:path", "os"];
for (const name of names) {
  console.log(name, typeof require(name));
}
console.log(typeof require("node:" + "zlib").gzipSync);
console.log(typeof process.getBuiltinModule(names[2]).platform);
