// Behaviour: crypto ciphers, key derivation and Web Crypto digests
//
// Encrypts and decrypts with AES-256-GCM, derives a key with scrypt and PBKDF2, and digests with
// crypto.subtle.
//

import crypto from "node:crypto"

const key = crypto.scryptSync("password", "salt", 32)
const iv = Buffer.alloc(12, 1)
const cipher = crypto.createCipheriv("aes-256-gcm", key, iv)
const encrypted = Buffer.concat([cipher.update("secret text", "utf8"), cipher.final()])
const tag = cipher.getAuthTag()
const decipher = crypto.createDecipheriv("aes-256-gcm", key, iv)
decipher.setAuthTag(tag)
console.log(encrypted.toString("hex"), Buffer.concat([decipher.update(encrypted),
  decipher.final()]).toString())
console.log(crypto.pbkdf2Sync("pw", "salt", 1000, 16, "sha256").toString("hex"))
const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode("abc"))
console.log(Buffer.from(digest).toString("hex"))
