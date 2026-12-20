// Behaviour: v8.serialize and v8.deserialize
//
// Writes values in V8's wire format, byte for byte as node does, and reads them back.
//

import v8 from "node:v8"

const value = { n: 1, d: 1.5, s: "caf\u00e9", list: [1, , "x"], map: new Map([[1, new Set([2n])]]), when: new Date(0), bytes: Buffer.from("hi") }
const bytes = v8.serialize(value)
console.log(bytes.toString("hex"))
console.log(v8.deserialize(bytes))
