//
// os.constants, printed as what stays the same on every system. The errno and signal values
// belong to the operating system, so this prints their names being there, their types and the
// few values Linux, macOS and Windows share. The priority table and UV_UDP_REUSEADDR hold the
// same values everywhere. dlopen is there on Linux and macOS and absent on Windows.
//

import os from "node:os"

const constants = os.constants
console.log(typeof constants, Object.getPrototypeOf(constants))
console.log(Object.keys(constants).filter(name => name !== "dlopen").join(" "))
console.log((os.platform() === "win32") === (constants.dlopen === undefined))
console.log(constants.UV_UDP_REUSEADDR)

const priority = constants.priority
console.log(Object.getPrototypeOf(priority), Object.keys(priority).join(" "))
console.log(priority.PRIORITY_LOW, priority.PRIORITY_BELOW_NORMAL, priority.PRIORITY_NORMAL)
console.log(priority.PRIORITY_ABOVE_NORMAL, priority.PRIORITY_HIGH, priority.PRIORITY_HIGHEST)

const errno = constants.errno
console.log(Object.getPrototypeOf(errno), Object.keys(errno).length > 50)
console.log(Object.values(errno).every(value => Number.isInteger(value) && value > 0))
console.log(Object.keys(errno).every(name => /^[A-Z][A-Z0-9_]*$/.test(name)))
console.log(["EPERM", "ENOENT", "EACCES", "EEXIST", "EINVAL", "EPIPE", "EADDRINUSE", "ECONNREFUSED", "ETIMEDOUT"].every(name => name in errno))
console.log(errno.EPERM, errno.ENOENT, errno.EACCES, errno.EEXIST, errno.EINVAL)

const signals = constants.signals
console.log(Object.getPrototypeOf(signals), Object.keys(signals).length >= 6)
console.log(Object.values(signals).every(value => Number.isInteger(value) && value > 0))
console.log(["SIGABRT", "SIGFPE", "SIGILL", "SIGINT", "SIGSEGV", "SIGTERM"].every(name => name in signals))
console.log(signals.SIGINT)

if (constants.dlopen !== undefined) {
  const dlopen = constants.dlopen
  console.log(Object.getPrototypeOf(dlopen), typeof dlopen.RTLD_LAZY, typeof dlopen.RTLD_NOW)
  console.log(Object.values(dlopen).every(value => Number.isInteger(value) && value >= 0))
} else {
  console.log(null, "number", "number")
  console.log(true)
}
