// node:process as an ES module: the process is the default export and its own enumerable
// keys are the named exports, so the EventEmitter methods the process inherits are not.
// The memory limit the system puts on the process comes from the cgroup and the rlimits.
import * as namespace from "node:process";

console.log(namespace.default === process);
console.log(namespace.cwd === process.cwd, namespace.nextTick === process.nextTick);
for (const name of ["on", "once", "off", "emit", "addListener", "listeners", "eventNames"]) {
  console.log(name, name in namespace, Object.hasOwn(process, name));
}
console.log(typeof process.constrainedMemory(), process.constrainedMemory() >= 0);
console.log(process.availableMemory() > 0);
