// A CommonJS program of plain console output: jsn leaves out the prototypes of the primitives and
// the JSON the console's %j writes for it, as for an ES module (docs/tree-shaking.md), and its
// loader must still run it exactly as node does.
console.log("Hello from CommonJS");
console.error("on standard error", 2, false, null);
