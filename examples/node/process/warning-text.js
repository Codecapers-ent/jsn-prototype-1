//
// The warning text process.emitWarning writes on standard error when nothing listens for
// the 'warning' event: node's line with the process id, the code and type, the detail, and
// the hint after the first warning. console.error is replaced to capture the lines and
// write the process id as <pid>, since it differs from run to run.
//

const write = console.error;
console.error = (...args) => {
  write(args.join(" ").replace(/\(node:\d+\)/, "(node:<pid>)"));
};
process.emitWarning("something odd");
process.emitWarning("old thing", "DeprecationWarning", "DEP9999");
process.emitWarning("with detail", { type: "CustomWarning", code: "C1", detail: "more" });
console.log("after emitting");
