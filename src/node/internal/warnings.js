//
// node:internal/warnings, how node's built-in modules print a warning, as node's
// process.emitWarning does when nothing listens for the process's 'warning' event: one line on
// standard error, "(node:<pid>) [<code>] <type>: <message>", with node's hint on how to trace it
// after the first warning a program prints, once the code that warned has finished. jsn has no process object yet, so a program cannot
// listen for warnings or turn them off. docs/node-modules.md explains how built-in modules work.
//

const native = import.meta.jsn;

let hintShown = false;

export function emitWarning(message, type = "Warning", code = undefined) {
  const prefix = code === undefined ? "" : `[${code}] `;
  let text = `(node:${native.pid()}) ${prefix}${type}: ${message}`;
  if (!hintShown) {
    hintShown = true;
    const flag = type === "DeprecationWarning" ? "--trace-deprecation" : "--trace-warnings";
    text += `\n(Use \`node ${flag} ...\` to show where the warning was created)`;
  }
  // node prints it on the next tick, once the code that warned has run.
  queueMicrotask(() => console.error(text));
}
