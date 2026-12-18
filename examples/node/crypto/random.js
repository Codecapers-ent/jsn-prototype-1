//
// Random values and key derivation from node:crypto: randomBytes, randomInt,
// randomUUID, getRandomValues, timingSafeEqual, pbkdf2, scrypt and hkdf.
// Random values print as lengths and patterns only, so the output is the
// same on every system; derived keys print as known values.
//

import crypto from "node:crypto"

console.log(crypto.randomBytes(16).length, Buffer.isBuffer(crypto.randomBytes(0)))
console.log(crypto.randomInt(5, 6), crypto.randomInt(1))
console.log(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  .test(crypto.randomUUID()))
console.log(/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  .test(crypto.randomUUIDv7()))
const array = crypto.getRandomValues(new Uint32Array(4))
console.log(array.length, array instanceof Uint32Array)
const filled = Buffer.alloc(8)
console.log(crypto.randomFillSync(filled, 2, 4) === filled, filled[0], filled[1])
console.log(crypto.timingSafeEqual(Buffer.from("ab"), Buffer.from("ab")))
console.log(crypto.timingSafeEqual(Buffer.from("ab"), Buffer.from("ac")))
try {
  crypto.timingSafeEqual(Buffer.from("a"), Buffer.from("ab"))
} catch (error) {
  console.log(error.code)
}
console.log(crypto.pbkdf2Sync("password", "salt", 1000, 32, "sha256").toString("hex"))
console.log(crypto.scryptSync("password", "salt", 32).toString("hex"))
console.log(Buffer.from(crypto.hkdfSync("sha256", "ikm", "salt", "info", 32)).toString("hex"))
// node runs both on its thread pool, so either can finish first; the second starts in the
// first's callback to keep the order the same on every run.
crypto.randomBytes(8, (error, bytes) => {
  console.log(error, bytes.length)
  crypto.pbkdf2("password", "salt", 1000, 16, "sha256", (error, derived) => {
    console.log(error, derived.toString("hex"))
  })
})
