//
// Secret keys from node:crypto: createSecretKey, generateKeySync, export in
// buffer and JWK forms, equals, and a secret key used as an HMAC key.
//

import crypto from "node:crypto"
import { types } from "node:util"

const key = crypto.createSecretKey(Buffer.from("secretkey123456"))
console.log(key.type, key.symmetricKeySize, key.export().toString())
console.log(JSON.stringify(key.export({ format: "jwk" })))
console.log(types.isKeyObject(key), types.isKeyObject(Buffer.from("x")))
console.log(key.equals(crypto.createSecretKey("secretkey123456")))
console.log(key.equals(crypto.createSecretKey("other")))
console.log(crypto.createSecretKey("68656c6c6f", "hex").export().toString())
console.log(crypto.createHmac("sha256", key).update("message").digest("hex"))
const generated = crypto.generateKeySync("hmac", { length: 256 })
console.log(generated.type, generated.symmetricKeySize)
console.log(crypto.generateKeySync("aes", { length: 128 }).symmetricKeySize)
crypto.generateKey("aes", { length: 256 }, (error, made) => {
  console.log(error, made.symmetricKeySize)
})
try {
  crypto.generateKeySync("bogus", { length: 128 })
} catch (error) {
  console.log(error.code)
}
console.log(Object.keys(crypto).length, typeof crypto.createHash)
console.log(crypto.constants.RSA_PKCS1_PADDING, crypto.getFips())
console.log(crypto.secureHeapUsed().total)
