// Behaviour: crypto hashes and HMACs
//
// Hashes and signs text with SHA-256, SHA-1 and MD5.
//

import crypto from "node:crypto"

console.log(crypto.createHash("sha256").update("abc").digest("hex"))
console.log(crypto.createHash("sha1").update("abc").digest("base64"))
console.log(crypto.createHash("md5").update("a").update("bc").digest("hex"))
console.log(crypto.createHmac("sha256", "key").update("message").digest("hex"))
console.log(crypto.getHashes().includes("sha512"))
