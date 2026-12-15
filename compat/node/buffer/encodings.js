// Behaviour: Buffer encodings
//
// Converts between strings and bytes in UTF-8, hex, base64 and latin1.
//

import { Buffer } from "node:buffer"

const buffer = Buffer.from("héllo", "utf8")
console.log(buffer.length, buffer.toString("hex"), buffer.toString("base64"))
console.log(Buffer.from("68656c6c6f", "hex").toString(), Buffer.from("aGk=", "base64").toString())
console.log(Buffer.byteLength("€"), Buffer.from([0xe9]).toString("latin1"))
console.log(buffer)
