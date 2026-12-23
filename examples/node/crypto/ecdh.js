//
// ECDH from node:crypto: two parties agree on a secret on prime256v1, with keys set from fixed
// numbers so every value printed is the same on every system, the public key in each of its
// three forms and ECDH.convertKey between them, the same on a binary curve, then the errors node
// gives for curve names, keys, points and formats.
//

import crypto from "node:crypto"

const alice = crypto.createECDH("prime256v1")
alice.setPrivateKey("8f6a2bdef972cbf7c6c0eb8470e5befc78c8cc63abb48fdbf0575a8594631219", "hex")
const bob = new crypto.ECDH("prime256v1")
bob.setPrivateKey(Buffer.from("0123456789abcdef", "hex"))
console.log(`alice's private key: ${alice.getPrivateKey("hex")}`)
console.log(`alice's public key: ${alice.getPublicKey("hex")}`)
console.log(`compressed: ${alice.getPublicKey("hex", "compressed")}`)
console.log(`hybrid: ${alice.getPublicKey("hex", "hybrid")}`)
const one = alice.computeSecret(bob.getPublicKey(), null, "hex")
const two = bob.computeSecret(alice.getPublicKey("hex", "compressed"), "hex", "hex")
console.log(`the secrets agree: ${one === two}: ${one}`)

const compressed = crypto.ECDH.convertKey(alice.getPublicKey(), "prime256v1", null, "hex", "compressed")
console.log(`converted: ${compressed === alice.getPublicKey("hex", "compressed")}`)
console.log(`back again: ${crypto.ECDH.convertKey(compressed, "prime256v1", "hex", "hex") === alice.getPublicKey("hex")}`)
console.log(`the point at infinity: ${crypto.ECDH.convertKey(Buffer.from([0]), "prime256v1", null, "hex")}`)

const carol = crypto.createECDH("sect163k1")
carol.setPrivateKey(Buffer.from([7]))
const dave = crypto.createECDH("sect163k1")
dave.setPrivateKey(Buffer.from([11]))
console.log(`sect163k1: ${carol.getPublicKey("hex", "compressed")}`)
console.log(`sect163k1 secret: ${carol.computeSecret(dave.getPublicKey()).toString("hex")}`)

const generated = crypto.createECDH("secp384r1")
const key = generated.generateKeys("base64", "compressed")
const other = crypto.createECDH("secp384r1")
other.generateKeys()
console.log(`generated: ${Buffer.from(key, "base64").length} bytes, secrets agree: ${generated.computeSecret(other.getPublicKey()).equals(other.computeSecret(key, "base64"))}`)
console.log(`curves: ${crypto.getCurves().length}`)
const methods = ["computeSecret", "setPrivateKey", "getPrivateKey", "generateKeys", "getPublicKey"]
console.log(`shape: ${crypto.ECDH.length} ${crypto.ECDH.convertKey.length} ${methods.every((name) => typeof crypto.ECDH.prototype[name] === "function")}`)
console.log(`shared methods: ${crypto.ECDH.prototype.computeSecret === crypto.DiffieHellman.prototype.computeSecret}`)
console.log(`without new: ${crypto.ECDH("secp256k1") instanceof crypto.ECDH}`)

for (const attempt of [
  () => crypto.createECDH(),
  () => crypto.createECDH("nope"),
  () => crypto.createECDH("SHA256"),
  () => crypto.createECDH("prime256v1").getPublicKey(),
  () => crypto.createECDH("prime256v1").getPrivateKey(),
  () => crypto.createECDH("prime256v1").getPublicKey(null, "sideways"),
  () => crypto.createECDH("prime256v1").setPrivateKey(Buffer.alloc(32, 0xff)),
  () => crypto.createECDH("prime256v1").computeSecret(bob.getPublicKey()),
  () => alice.computeSecret(Buffer.from([4, 1, 2, 3])),
  () => alice.computeSecret(Buffer.from([0])),
  () => crypto.createECDH("SM2").computeSecret(bob.getPublicKey()),
  () => crypto.ECDH.convertKey(Buffer.from([4]), "prime256v1"),
  () => crypto.ECDH.convertKey(Buffer.from([4]), "SHA256"),
  () => crypto.ECDH.convertKey(Buffer.from([4]), "sha256"),
]) {
  try {
    attempt()
    console.log("no error")
  } catch (error) {
    console.log(`${error.name} ${error.code}: ${error.message}`)
  }
}
