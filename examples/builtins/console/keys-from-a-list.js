// A method named by a key that can only be one of a few strings: a conditional, `||`, `??`, a
// binding only ever given strings and a for-of loop over an array literal of strings. jsn keeps
// just the methods those strings name, so each call below must find its method.

const loud = process.argv.length > 99;
console[loud ? "error" : "log"]("from a conditional");
const level = loud ? undefined : "info";
console[level || "log"]("from ||");
console[level ?? "warn"]("from ??");
console[`log`]("from a template without substitutions");

let method = "log";
if (loud) method = "debug";
console[method]("from a binding only given strings");

for (const name of ["log", "info"]) console[name]("from a for-of over", name);

let other = "log";
for (other of ["info", "log"]) {}
console[other]("from a for-of name that is not declared in the loop");

// Strings and numbers mixed: a number names an index, never a method.
const parts = ["x", "y"];
for (const index of [0, 1]) console.log("part", index, parts[index]);
