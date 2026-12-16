//
// node:process: the process global as a module, its default export, with its methods and
// properties as named exports, as node's CommonJS module gives them to an ES module. The process
// itself is made in node:internal/globals/process; docs/node-modules.md explains it.
//

import process from "node:internal/globals/process";

export default process;

export const {
  arch,
  cwd,
  emitWarning,
  execArgv,
  exit,
  features,
  hrtime,
  memoryUsage,
  nextTick,
  pid,
  platform,
  release,
  stderr,
  stdout,
  title,
  uptime,
  version,
  versions,
} = process;

// The EventEmitter methods, bound to the process as node's named exports are not: node's
// exports are the same functions, called on the module namespace; these call them on process.
export const addListener = (...args) => process.addListener(...args);
export const emit = (...args) => process.emit(...args);
export const eventNames = () => process.eventNames();
export const getMaxListeners = () => process.getMaxListeners();
export const listenerCount = (...args) => process.listenerCount(...args);
export const listeners = (...args) => process.listeners(...args);
export const off = (...args) => process.off(...args);
export const on = (...args) => process.on(...args);
export const once = (...args) => process.once(...args);
export const prependListener = (...args) => process.prependListener(...args);
export const prependOnceListener = (...args) => process.prependOnceListener(...args);
export const rawListeners = (...args) => process.rawListeners(...args);
export const removeAllListeners = (...args) => process.removeAllListeners(...args);
export const removeListener = (...args) => process.removeListener(...args);
export const setMaxListeners = (...args) => process.setMaxListeners(...args);
