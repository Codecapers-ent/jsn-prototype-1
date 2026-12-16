// What require does when a module is missing or throws: the error's code and message, the
// failed module dropped from the cache and from module.children, and require.resolve.
const path = require("node:path");
try {
  require("./missing.js");
} catch (error) {
  console.log("missing", error.code, error.message.split("\n")[0].replace(__dirname, "<dir>"));
}
try {
  require("node:no-such-module");
} catch (error) {
  console.log("unknown built-in", error.code, error.message);
}
try {
  require("./throws.js");
} catch (error) {
  console.log("threw", error.message);
}
try {
  require("./throws.js");
} catch (error) {
  console.log("threw again", error.message);
}
console.log("cache", Object.keys(require.cache).map((file) => path.basename(file)));
console.log("children", module.children.length);
console.log("resolve", path.basename(require.resolve("./throws")), require.resolve("node:path"), require.resolve("path"));
