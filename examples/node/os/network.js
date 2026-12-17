//
// networkInterfaces from node:os, printed as what stays the same on every system: key orders
// and the relations each address keeps to its family, its cidr and its internal flag. No
// interface name or address of the machine is printed.
//

import os from "node:os"

const interfaces = os.networkInterfaces()
console.log(typeof interfaces, Object.getPrototypeOf(interfaces) === Object.prototype)
console.log(Object.keys(interfaces).every(name => name.length > 0))
console.log(Object.values(interfaces).every(addresses => Array.isArray(addresses) && addresses.length > 0))

const entries = []
for (const addresses of Object.values(interfaces)) {
  for (const entry of addresses) {
    entries.push(entry)
  }
}

console.log(entries.every(entry => Object.getPrototypeOf(entry) === Object.prototype))
console.log(entries.every(entry => entry.family === "IPv4" || entry.family === "IPv6"))
console.log(entries.every(entry => {
  if (entry.family === "IPv6") {
    return Object.keys(entry).join(",") === "address,netmask,family,mac,internal,cidr,scopeid"
  }
  return Object.keys(entry).join(",") === "address,netmask,family,mac,internal,cidr"
}))
console.log(entries.every(entry => typeof entry.address === "string" && entry.address.length > 0))
console.log(entries.every(entry => typeof entry.netmask === "string" && entry.netmask.length > 0))
console.log(entries.every(entry => /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/i.test(entry.mac)))
console.log(entries.every(entry => typeof entry.internal === "boolean"))
console.log(entries.every(entry => entry.cidr === null || entry.cidr.startsWith(entry.address + "/")))
console.log(entries.every(entry => {
  if (entry.family === "IPv6") {
    return entry.address.includes(":") && Number.isInteger(entry.scopeid) && entry.scopeid >= 0
  }
  return /^(\d{1,3}\.){3}\d{1,3}$/.test(entry.address) && /^(\d{1,3}\.){3}\d{1,3}$/.test(entry.netmask)
}))
console.log(entries.every(entry => {
  if (!entry.internal) {
    return true
  }
  return entry.address.startsWith("127.") || entry.address === "::1"
}))
