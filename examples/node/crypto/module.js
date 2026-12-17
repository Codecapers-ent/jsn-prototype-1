//
// The node:crypto module object: its keys in node's order, the classes, the
// webcrypto and subtle getters, and a hash used as a stream.
//

import crypto, { createHash, randomUUID } from "node:crypto"
import { Transform } from "node:stream"

console.log(Object.keys(crypto).join(" "))
console.log(createHash === crypto.createHash, typeof randomUUID)
console.log(crypto.webcrypto === globalThis.crypto)
console.log(crypto.subtle === globalThis.crypto.subtle)
console.log(crypto.getRandomValues === globalThis.crypto.getRandomValues)
console.log(crypto.createHash("sha256") instanceof Transform)
console.log(crypto.Hash.name, crypto.Hash.length, crypto.KeyObject.name)
const hash = crypto.createHash("sha256")
hash.write("ab")
hash.end("c")
console.log(hash.read().toString("hex"))
console.log(crypto.getCurves().length, crypto.getMacs().join(" "))
console.log(typeof crypto.createSign, typeof crypto.X509Certificate)
