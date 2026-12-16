// A CommonJS program: require of CommonJS, JSON, a folder's index, a built-in module and an ES
// module, module.exports and exports, a cycle of requires, and the module's own names.
const path = require("node:path");
const counter = require("./counter.js");
const settings = require("./settings.json");
const shapes = require("./shapes");
const esm = require("./tools.mjs");

counter.increment();
counter.increment();
console.log("count", counter.count(), require("./counter").count());
console.log("settings", settings.name, settings.sizes.length);
console.log("shapes", Object.keys(shapes), shapes.area({ width: 2, height: 3 }));
console.log("esm", typeof esm, esm.double(21), esm.default, Object.keys(esm).sort());
console.log("names", path.basename(__filename), path.basename(__dirname), module.id, typeof require.resolve);
console.log("main", require.main === module, module.loaded, this === module.exports);
console.log("cycle", require("./cycle-a.js").done, require("./cycle-b.js").done);
console.log("cache", Object.keys(require.cache).map((file) => path.basename(file)).sort());
console.log("children", module.children.map((child) => path.basename(child.id)));
