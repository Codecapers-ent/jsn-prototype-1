//
// Ciphers from node:crypto: AES in CBC, CTR and GCM modes, ChaCha20-Poly1305,
// padding, associated data and authentication tags, with fixed keys and
// initial vectors so every value printed is the same on every system.
//

import crypto from "node:crypto"

const key = Buffer.alloc(32, 7)
const iv = Buffer.alloc(16, 3)
const cipher = crypto.createCipheriv("aes-256-cbc", key, iv)
const encrypted = Buffer.concat([cipher.update("secret text", "utf8"), cipher.final()])
console.log(encrypted.toString("hex"))
const decipher = crypto.createDecipheriv("aes-256-cbc", key, iv)
console.log(Buffer.concat([decipher.update(encrypted), decipher.final()]).toString())

const ctr = crypto.createCipheriv("aes-256-ctr", key, iv)
console.log(Buffer.concat([ctr.update("hello world"), ctr.final()]).toString("hex"))

const gcmIv = Buffer.alloc(12, 1)
const gcm = crypto.createCipheriv("aes-256-gcm", key, gcmIv)
gcm.setAAD(Buffer.from("header"))
const sealed = Buffer.concat([gcm.update("secret text", "utf8"), gcm.final()])
const tag = gcm.getAuthTag()
console.log(sealed.toString("hex"), tag.toString("hex"))
const opened = crypto.createDecipheriv("aes-256-gcm", key, gcmIv)
opened.setAAD(Buffer.from("header"))
opened.setAuthTag(tag)
console.log(Buffer.concat([opened.update(sealed), opened.final()]).toString())

const chacha = crypto.createCipheriv("chacha20-poly1305", key, gcmIv)
const chachaSealed = Buffer.concat([chacha.update("secret text", "utf8"), chacha.final()])
console.log(chachaSealed.toString("hex"), chacha.getAuthTag().toString("hex"))

const noPadding = crypto.createCipheriv("aes-128-ecb", Buffer.alloc(16, 1), null)
noPadding.setAutoPadding(false)
console.log(Buffer.concat([noPadding.update(Buffer.alloc(16, 2)), noPadding.final()])
  .toString("hex"))
console.log(crypto.getCiphers().includes("aes-256-gcm"), crypto.getCiphers().length)
console.log(crypto.getCipherInfo("aes-256-gcm").keyLength)
try {
  crypto.createCipheriv("aes-256-cbc", Buffer.alloc(3), iv)
} catch (error) {
  console.log(error.code, error.message)
}
