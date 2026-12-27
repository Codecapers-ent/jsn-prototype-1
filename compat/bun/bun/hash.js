// Behaviour: Bun.hash and its algorithms
//
// Hashes one text with every non-cryptographic hash Bun has.
//

const text = "hello world"
console.log(Bun.hash(text), Bun.hash(text, 1234))
for (const name of ["wyhash", "adler32", "crc32", "cityHash32", "cityHash64", "xxHash32",
  "xxHash64", "xxHash3", "murmur32v3", "murmur32v2", "murmur64v2", "rapidhash"]) {
  console.log(name, Bun.hash[name](text), Bun.hash[name](new Uint8Array(0)))
}
