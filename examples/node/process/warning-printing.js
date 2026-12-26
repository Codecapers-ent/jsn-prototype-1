//
// How node's own 'warning' listener prints each kind of warning: the code in brackets, the
// detail on its own line, the hint on how to trace only after the first one, a deprecation
// warned once per code by util.deprecate, and nothing under process.noDeprecation.
// console.error is replaced before the first warning, which node's listener then uses, so the
// process id can be hidden.
//
import util from "node:util";

console.error = (message) => console.log(String(message).replace(/node:\d+/, "node:PID"));
process.emitWarning("plain");
process.emitWarning("typed", "MyWarning", "MY01");
process.emitWarning("with detail", { type: "Det", code: "D1", detail: "the detail" });
const custom = new Error("an error");
custom.name = "CustomWarning";
process.emitWarning(custom);
for (const bad of [[5], ["x", 5], ["x", "T", 5]]) {
  try {
    process.emitWarning(...bad);
  } catch (error) {
    console.log(error.code, error.message);
  }
}
const old = util.deprecate(function old() { return 1; }, "old() is deprecated", "DEP_X");
old();
old();
const again = util.deprecate(function again() { return 2; }, "again() too", "DEP_X");
again();
const noCode = util.deprecate(() => 3, "no code");
noCode();
noCode();
process.noDeprecation = true;
process.emitWarning("hidden", "DeprecationWarning");
process.noDeprecation = false;
const noString = new Error("toString gone");
noString.toString = 1;
process.emitWarning(noString);
process.emitWarning("from a constructor", { ctor: function made() {} });
process.on("warning", (warning) => console.log("heard", warning.name, Object.keys(warning)));
console.log("end of the first turn");
