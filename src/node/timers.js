//
// node:timers, node's timer functions. They are the same functions as the globals setTimeout,
// setInterval, setImmediate and their clear functions, which jsn's runtime gives natively, and
// `promises` is node:timers/promises. Node's deprecated active, enroll, unenroll and
// _unrefActive (DEP0095, DEP0096, DEP0126, DEP0127) are left out. docs/node-modules.md explains
// how built-in modules work.
//

import promises from "node:timers/promises";

const {
  setTimeout,
  clearTimeout,
  setInterval,
  clearInterval,
  setImmediate,
  clearImmediate,
} = globalThis;

export { setTimeout, clearTimeout, setInterval, clearInterval, setImmediate, clearImmediate, promises };

export default {
  setTimeout,
  clearTimeout,
  setImmediate,
  clearImmediate,
  setInterval,
  clearInterval,
  promises,
};
