//
// node:internal/warnings, how node's built-in modules print a warning, as node's
// process.emitWarning does when nothing listens for the process's 'warning' event: one line on
// standard error, "(node:<pid>) [<code>] <type>: <message>", with node's hint on how to trace it
// after the first warning a program prints, once the code that warned has finished. The
// process global's emitWarning writes its warnings with writeWarning. docs/node-modules.md explains how built-in modules work.
//

const native = import.meta.jsn;

let hintShown = false;

// The text of a warning, with node's hint after the first one.
function warningText(message, type, code, detail) {
  const prefix = code === undefined ? "" : `[${code}] `;
  let text = `(node:${native.pid()}) ${prefix}${type}: ${message}`;
  if (detail !== undefined) text += `\n${detail}`;
  if (!hintShown) {
    hintShown = true;
    const flag = type === "DeprecationWarning" ? "--trace-deprecation" : "--trace-warnings";
    text += `\n(Use \`node ${flag} ...\` to show where the warning was created)`;
  }
  return text;
}

export function emitWarning(message, type = "Warning", code = undefined) {
  const text = warningText(message, type, code, undefined);
  // node prints it on the next tick, once the code that warned has run.
  queueMicrotask(() => console.error(text));
}

// Writes a warning the process global's emitWarning made, an Error, on standard error now.
export function writeWarning(warning) {
  console.error(warningText(warning.message, warning.name, warning.code, warning.detail));
}
