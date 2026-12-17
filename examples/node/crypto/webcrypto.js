//
// The Web Crypto API: the crypto global, subtle.digest, HMAC sign and
// verify, AES-GCM encrypt and decrypt, PBKDF2 and HKDF derivation, and key
// import and export. Fixed keys and initial vectors keep every value
// printed the same on every system.
//

const lines = []
const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode("abc"))
lines.push(Buffer.from(digest).toString("hex"))
lines.push(`${typeof crypto.getRandomValues} ${crypto.randomUUID().length}`)
lines.push(crypto.subtle === globalThis.crypto.subtle)

const hmacKey = await crypto.subtle.importKey(
  "raw",
  new TextEncoder().encode("key"),
  { name: "HMAC", hash: "SHA-256" },
  true,
  ["sign", "verify"],
)
lines.push(`${hmacKey.type} ${hmacKey.algorithm.name} ${hmacKey.algorithm.length} ` +
  `[ '${hmacKey.usages.join("', '")}' ]`)
const signature = await crypto.subtle.sign("HMAC", hmacKey, new TextEncoder().encode("message"))
lines.push(Buffer.from(signature).toString("hex"))
lines.push(await crypto.subtle.verify(
  "HMAC", hmacKey, signature, new TextEncoder().encode("message")))
lines.push(await crypto.subtle.verify(
  "HMAC", hmacKey, signature, new TextEncoder().encode("other")))
const exported = await crypto.subtle.exportKey("jwk", hmacKey)
lines.push(`${exported.kty} ${exported.alg} ${exported.k}`)

const aesKey = await crypto.subtle.importKey(
  "raw",
  new Uint8Array(32).fill(7),
  { name: "AES-GCM" },
  true,
  ["encrypt", "decrypt"],
)
const sealed = await crypto.subtle.encrypt(
  { name: "AES-GCM", iv: new Uint8Array(12).fill(1) },
  aesKey,
  new TextEncoder().encode("secret text"),
)
lines.push(Buffer.from(sealed).toString("hex"))
const opened = await crypto.subtle.decrypt(
  { name: "AES-GCM", iv: new Uint8Array(12).fill(1) },
  aesKey,
  sealed,
)
lines.push(new TextDecoder().decode(opened))

const password = await crypto.subtle.importKey(
  "raw",
  new TextEncoder().encode("password"),
  "PBKDF2",
  false,
  ["deriveBits"],
)
const derived = await crypto.subtle.deriveBits(
  {
    name: "PBKDF2",
    salt: new TextEncoder().encode("salt"),
    iterations: 1000,
    hash: "SHA-256",
  },
  password,
  256,
)
lines.push(Buffer.from(derived).toString("hex"))
try {
  await crypto.subtle.digest("MD5", new Uint8Array(1))
} catch (error) {
  lines.push(`${error.name} ${error.message}`)
}
lines.push(`${SubtleCrypto.supports("digest", "SHA-256")} ` +
  `${SubtleCrypto.supports("digest", "MD5")}`)
console.log(lines.join("\n"))
