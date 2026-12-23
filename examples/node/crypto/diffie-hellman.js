//
// Diffie-Hellman from node:crypto: two parties on node's modp14 group agree on a secret, with
// keys set from fixed numbers so every value printed is the same on every system, then the
// errors and checks node gives for parameters, keys and group names.
//

import crypto from "node:crypto"

const alice = crypto.getDiffieHellman("modp14")
const bob = crypto.createDiffieHellman(alice.getPrime(), alice.getGenerator())
console.log(`verifyError: ${alice.verifyError} ${bob.verifyError}`)
console.log(`prime: ${alice.getPrime().length} bytes, generator ${alice.getGenerator("hex")}`)

alice.setPrivateKey ?? console.log("a group has no setPrivateKey")
bob.setPrivateKey(Buffer.from("0123456789abcdef", "hex"))
const bobPublic = bob.generateKeys("hex")
console.log(`bob's public key starts ${bobPublic.slice(0, 16)}`)

const carol = crypto.createDiffieHellman(alice.getPrime(), 2)
carol.setPrivateKey("fedcba9876543210", "hex")
carol.generateKeys()
const one = bob.computeSecret(carol.getPublicKey(), null, "hex")
const two = carol.computeSecret(bobPublic, "hex", "hex")
console.log(`the secrets agree: ${one === two}, ${one.length / 2} bytes, ending ${one.slice(-16)}`)

const generated = alice.generateKeys()
const secret = crypto.createDiffieHellman(alice.getPrime()).computeSecret
console.log(`a group makes keys: ${generated.length > 0}, ${typeof secret}`)

for (const make of [
  () => crypto.createDiffieHellman(1),
  () => crypto.createDiffieHellman(512, 1),
  () => crypto.createDiffieHellman(100),
  () => crypto.createDiffieHellman(Buffer.from([11]), Buffer.from([1])),
  () => crypto.getDiffieHellman("modp99"),
  () => alice.computeSecret(Buffer.from([1])),
  () => alice.computeSecret(alice.getPrime()),
  () => crypto.createDiffieHellman(Buffer.from([11])).getPublicKey(),
]) {
  try {
    make()
    console.log("never printed")
  } catch (error) {
    console.log(`${error.name} ${error.code}: ${error.message}`)
  }
}
console.log(`a small prime's verifyError: ${crypto.createDiffieHellman(Buffer.from([11])).verifyError}`)
console.log(`an even prime's verifyError: ${crypto.createDiffieHellman(Buffer.from([12])).verifyError}`)
