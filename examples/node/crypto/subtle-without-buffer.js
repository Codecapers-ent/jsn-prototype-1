//
// The crypto global's subtle methods in a program that never names the Buffer global:
// generating, using and exporting a key reads node's Buffer, so the program holds the module
// that defines it.
//

const lines = []
const key = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, true, ["encrypt", "decrypt"])
lines.push(`${key.type} ${key.algorithm.name} ${key.algorithm.length}`)
const iv = new Uint8Array(12)
const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, new TextEncoder().encode("hello"))
const opened = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, sealed)
lines.push(`${sealed.byteLength} ${new TextDecoder().decode(opened)}`)
const raw = await crypto.subtle.exportKey("raw", key)
lines.push(`${raw.byteLength}`)
console.log(lines.join("\n"))
