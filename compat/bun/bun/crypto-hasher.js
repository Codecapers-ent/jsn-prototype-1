// Behaviour: Bun.CryptoHasher and the hash classes
//
// Hashes in parts, with a key and as a copy, with each algorithm.
//

for (const algorithm of Bun.CryptoHasher.algorithms) {
  const hasher = new Bun.CryptoHasher(algorithm)
  hasher.update("hello ").update("world")
  console.log(algorithm, hasher.byteLength, hasher.digest("hex"))
}
console.log(new Bun.CryptoHasher("sha256", "key").update("data").digest("base64"))
console.log(Bun.CryptoHasher.hash("md5", "data", "hex"))
const hasher = new Bun.CryptoHasher("sha1").update("a")
const copy = hasher.copy()
console.log(hasher.update("b").digest("hex"), copy.digest("hex"))
for (const name of ["MD4", "MD5", "SHA1", "SHA224", "SHA256", "SHA384", "SHA512", "SHA512_256"]) {
  console.log(name, Bun[name].byteLength, Bun[name].hash("abc", "hex"))
}
console.log(Bun.sha("abc", "hex"))
try {
  new Bun.CryptoHasher("nope")
} catch (error) {
  console.log(error.constructor.name)
}
