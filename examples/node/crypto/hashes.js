//
// Hashes and HMACs from node:crypto: createHash with several algorithms,
// update in pieces, copy, digest encodings, the one-shot hash function and
// createHmac. Every digest printed is a known value, the same on every
// system.
//

import crypto from "node:crypto"

console.log(crypto.createHash("sha256").update("abc").digest("hex"))
console.log(crypto.createHash("sha1").update("a").update("bc").digest("base64"))
console.log(crypto.createHash("md5").update("abc").digest("hex"))
console.log(crypto.createHash("sha512").update(Buffer.from("abc")).digest("hex"))
console.log(crypto.createHash("sha3-256").update("abc").digest("hex"))
console.log(crypto.createHash("blake2b512").update("abc").digest("hex"))
console.log(crypto.createHash("ripemd160").update("abc").digest("hex"))
console.log(crypto.createHash("shake128", { outputLength: 16 }).update("abc").digest("hex"))
const hash = crypto.createHash("sha256")
hash.update("ab")
const copied = hash.copy()
console.log(hash.update("c").digest("hex"))
console.log(copied.update("d").digest("hex"))
console.log(crypto.hash("sha256", "abc"))
console.log(crypto.hash("sha256", "abc", "buffer").length)
console.log(crypto.createHmac("sha256", "key").update("message").digest("hex"))
console.log(crypto.createHmac("sha1", Buffer.from("key")).update("message").digest("hex"))
console.log(crypto.getHashes().includes("sha256"), crypto.getHashes().length)
try {
  crypto.createHash("bogus")
} catch (error) {
  console.log(error.message)
}
const digest = crypto.createHash("sha256").update("abc")
console.log(digest.digest("hex"))
try {
  digest.digest("hex")
} catch (error) {
  console.log(error.code, error.message)
}
