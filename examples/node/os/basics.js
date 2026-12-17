//
// The identity functions of node:os, EOL and devNull, printed as what stays the same on every
// system: the export names and their types, the relations between platform, type, EOL and
// devNull, and coercion through Symbol.toPrimitive. The values themselves differ per system,
// so no value of the machine is printed.
//

import os, { arch, platform, type, endianness, release, version, machine, constants, EOL, devNull } from "node:os"
import osBare from "os"

console.log(os === osBare, arch === os.arch, platform === os.platform, constants === os.constants, EOL === os.EOL, devNull === os.devNull)
console.log(Object.keys(os).join(" "))
console.log(Object.keys(os).map(name => typeof os[name]).join(" "))
console.log(Object.keys(os).map(name => {
  if (typeof os[name] === "function") {
    return os[name].length
  }
  return "-"
}).join(" "))
console.log(Object.getPrototypeOf(os) === Object.prototype)

console.log(["linux", "darwin", "win32"].includes(platform()), ["x64", "arm64"].includes(arch()))
console.log(platform() === process.platform, arch() === process.arch)

let expectedType = type()
if (platform() === "linux") {
  expectedType = "Linux"
} else {
  if (platform() === "darwin") {
    expectedType = "Darwin"
  } else {
    if (platform() === "win32") {
      expectedType = "Windows_NT"
    }
  }
}
console.log(type() === expectedType)

let expectedMachines = [machine()]
if (arch() === "x64") {
  expectedMachines = ["x86_64", "AMD64"]
} else {
  if (arch() === "arm64") {
    expectedMachines = ["arm64", "aarch64"]
  }
}
console.log(typeof machine(), machine().length > 0, expectedMachines.includes(machine()))
console.log(typeof release(), release().length > 0, typeof version(), version().length > 0)

const bytes = new Uint8Array(new Uint16Array([0x0102]).buffer)
let expectedEndianness = "BE"
if (bytes[0] === 0x02) {
  expectedEndianness = "LE"
}
console.log(endianness() === expectedEndianness)

console.log(typeof EOL, (platform() === "win32") === (EOL === "\r\n"), (platform() === "win32") === (EOL.length === 2))
console.log(typeof devNull, devNull.endsWith("null") || devNull.endsWith("nul"), (platform() === "win32") === devNull.endsWith("nul"))

console.log(Object.keys(os).filter(name => {
  if (typeof os[name] !== "function") {
    return false
  }
  return typeof os[name][Symbol.toPrimitive] === "function"
}).join(" "))
console.log(String(os.arch) === arch(), `${os.platform}` === platform(), String(os.type) === type())
console.log(String(os.endianness) === endianness(), String(os.release) === release(), String(os.version) === version(), String(os.machine) === machine())
console.log(os.totalmem + 0 === os.totalmem(), typeof (os.freemem + 0), os.uptime + 0 > 0, os.availableParallelism + 0 === os.availableParallelism())
console.log(String(os.homedir) === os.homedir(), String(os.hostname) === os.hostname(), String(os.tmpdir) === os.tmpdir())

const constantsDescriptor = Object.getOwnPropertyDescriptor(os, "constants")
console.log(constantsDescriptor.writable, constantsDescriptor.enumerable, constantsDescriptor.configurable)
for (const name of ["EOL", "devNull"]) {
  const descriptor = Object.getOwnPropertyDescriptor(os, name)
  console.log(name, descriptor.writable, descriptor.enumerable, descriptor.configurable)
}
console.log(Object.keys(os).every(name => {
  if (typeof os[name] !== "function") {
    return true
  }
  const descriptor = Object.getOwnPropertyDescriptor(os, name)
  return descriptor.writable && descriptor.enumerable && descriptor.configurable
}))
